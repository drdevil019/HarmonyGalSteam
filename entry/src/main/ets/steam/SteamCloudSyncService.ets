// Steam Cloud (UFS) Bi-Directional Synchronization Service for HarmonyOS NEXT
// Implements ICloudService/EnumerateUserFiles, ClientFileDownload, ClientBeginFileUpload -> HTTP PUT -> ClientCommitFileUpload
// with automatic pre-sync local snapshots and 3-way conflict resolution.

import { http } from '@kit.NetworkKit';
import { SteamEndpoints, SteamUfsRoot } from '../common/Constants';
import { FileUtils } from '../common/FileUtils';
import { Logger } from '../common/Logger';
import { Base64Codec, HexCodec, ProtobufReader, ProtobufWriter } from '../common/ProtobufCodec';
import {
  CloudConflict,
  CloudFileMeta,
  CloudSyncPlan,
  CloudSyncResult,
  LocalSaveSnapshot,
  SteamSession,
  UfsSaveRule
} from '../model/SteamModels';
import { SteamAuthService } from './SteamAuthService';
import { SteamCloudPlanner, SyncBaselineRecord } from './SteamCloudPlanner';

interface UploadHttpHeader {
  name: string;
  value: string;
}

interface UploadBlockInstruction {
  urlHost: string;
  urlPath: string;
  useHttps: boolean;
  httpMethod: number; // 1=GET, 2=HEAD, 3=POST, 4=PUT, 5=DELETE
  headers: UploadHttpHeader[];
  blockOffset: number;
  blockLength: number;
}

interface BeginUploadResponse {
  encryptFile: boolean;
  blocks: UploadBlockInstruction[];
}

export class SteamCloudSyncService {
  private static instance: SteamCloudSyncService | null = null;
  private sandboxFilesDir: string = '';

  static getInstance(): SteamCloudSyncService {
    if (SteamCloudSyncService.instance === null) {
      SteamCloudSyncService.instance = new SteamCloudSyncService();
    }
    return SteamCloudSyncService.instance;
  }

  setSandboxDir(filesDir: string): void {
    this.sandboxFilesDir = filesDir;
  }

  private getBaselinePath(appId: number): string {
    return `${this.sandboxFilesDir}/saves/${appId}/.harmonygal_sync_baseline.json`;
  }

  private loadBaseline(appId: number): Map<string, SyncBaselineRecord> {
    const map = new Map<string, SyncBaselineRecord>();
    const path = this.getBaselinePath(appId);
    if (!FileUtils.exists(path)) {
      return map;
    }
    try {
      const records: SyncBaselineRecord[] = JSON.parse(FileUtils.readText(path)) as SyncBaselineRecord[];
      for (let i = 0; i < records.length; i++) {
        map.set(records[i].cloudFilename.toLowerCase(), records[i]);
      }
    } catch (err) {
      Logger.warn('SteamCloud', `Corrupted baseline ignored for ${appId}: ${String(err)}`);
    }
    return map;
  }

  private saveBaseline(appId: number, baseline: Map<string, SyncBaselineRecord>): void {
    const list: SyncBaselineRecord[] = Array.from(baseline.values());
    FileUtils.writeTextAtomic(this.getBaselinePath(appId), JSON.stringify(list, null, 2));
  }

  private async callCloudProtobuf(
    endpoint: string,
    accessToken: string,
    payload: Uint8Array,
    isGet: boolean = false
  ): Promise<Uint8Array> {
    const req = http.createHttp();
    try {
      const b64 = encodeURIComponent(Base64Codec.encode(payload));
      const tokenParam = `access_token=${encodeURIComponent(accessToken)}`;
      const fullUrl = isGet
        ? `${endpoint}?${tokenParam}&input_protobuf_encoded=${b64}`
        : `${endpoint}?${tokenParam}`;
      const resp = await req.request(fullUrl, {
        method: isGet ? http.RequestMethod.GET : http.RequestMethod.POST,
        header: {
          'Content-Type': 'application/x-www-form-urlencoded',
          'Accept': 'application/octet-stream'
        },
        extraData: isGet ? undefined : `input_protobuf_encoded=${b64}`,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 15000,
        readTimeout: 25000
      });
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        throw new Error(`ICloudService HTTP ${resp.responseCode} on ${endpoint}`);
      }
      return new Uint8Array(resp.result as ArrayBuffer);
    } finally {
      req.destroy();
    }
  }

  // Enumerate all Steam Cloud files for an AppID
  async enumerateCloudFiles(session: SteamSession, appId: number): Promise<CloudFileMeta[]> {
    if (session.isDemoMode) {
      return this.loadDemoCloudRegistry(appId);
    }

    const reqWriter = new ProtobufWriter();
    reqWriter.writeUint32(1, appId);
    reqWriter.writeBool(2, true);   // extended_details
    reqWriter.writeUint32(3, 500);  // count
    reqWriter.writeUint32(4, 0);    // start_index

    const token = await SteamAuthService.getInstance().ensureValidAccessToken(session);
    const respBytes = await this.callCloudProtobuf(
      SteamEndpoints.CLOUD_ENUMERATE_FILES,
      token,
      reqWriter.finish(),
      true
    );
    const fields = new ProtobufReader(respBytes).readAllFields();
    const fileFields = ProtobufReader.findAll(fields, 1); // repeated CCloud_UserFile files = 1
    const files: CloudFileMeta[] = [];

    // CCloud_UserFile exact Valve proto:
    // 1=appid, 2=ugcid, 3=filename, 4=timestamp(uint64), 5=file_size(uint32), 6=url(string), 10=file_sha(string)
    for (let i = 0; i < fileFields.length; i++) {
      const ff = new ProtobufReader(fileFields[i].asBytes()).readAllFields();
      const rawFilename = ProtobufReader.findFirst(ff, 3)?.asString() ?? '';
      const timestamp = ProtobufReader.findFirst(ff, 4)?.asNumber() ?? 0;
      const fileSize = ProtobufReader.findFirst(ff, 5)?.asNumber() ?? 0;
      const url = ProtobufReader.findFirst(ff, 6)?.asString() ?? '';
      const shaField = ProtobufReader.findFirst(ff, 10);
      const sha1Hex = shaField !== null ? shaField.asString().toLowerCase() : '';

      const parsedUrl = this.splitUrl(url);
      files.push({
        appId: appId,
        filename: rawFilename,
        rootName: this.inferRootFromCloudName(rawFilename),
        relativePath: this.stripRootPrefix(rawFilename),
        size: fileSize,
        timestampSec: timestamp,
        sha1Hex: sha1Hex,
        urlHost: parsedUrl[0],
        urlPath: parsedUrl[1],
        persisted: true
      });
    }
    return files;
  }

  private splitUrl(url: string): [string, string] {
    if (url.length === 0) {
      return ['', ''];
    }
    const clean = url.replace(/^https?:\/\//i, '');
    const slash = clean.indexOf('/');
    if (slash < 0) {
      return [clean, '/'];
    }
    return [clean.substring(0, slash), clean.substring(slash)];
  }

  private inferRootFromCloudName(filename: string): string {
    const match = /^%([^%]+)%[\\/]/.exec(filename);
    if (match !== null) {
      return match[1];
    }
    return 'GameInstall';
  }

  private stripRootPrefix(filename: string): string {
    return filename.replace(/^%[^%]+%[\\/]/, '').replace(/\\/g, '/');
  }

  // Scan local HarmonyOS sandbox save directories for an AppID
  async scanLocalSaves(appId: number, rules: UfsSaveRule[]): Promise<LocalSaveSnapshot[]> {
    const baseSaveDir = `${this.sandboxFilesDir}/saves/${appId}`;
    FileUtils.ensureDir(baseSaveDir);

    const snapshots: LocalSaveSnapshot[] = [];
    const seen = new Set<string>();

    const allFiles = FileUtils.listFilesRecursive(baseSaveDir);
    for (let i = 0; i < allFiles.length; i++) {
      const f = allFiles[i];
      if (f.relativePath.startsWith('.harmonygal_')) {
        continue;
      }
      const slash = f.relativePath.indexOf('/');
      const rootDir = slash > 0 ? f.relativePath.substring(0, slash) : 'gameinstall';
      const innerRel = slash > 0 ? f.relativePath.substring(slash + 1) : f.relativePath;

      // Match against configured UFS rules (or accept all under sandbox saves folder)
      let matchedRule: UfsSaveRule | null = null;
      for (let r = 0; r < rules.length; r++) {
        if (SteamUfsRoot.toSandboxSubdir(rules[r].root) === rootDir) {
          matchedRule = rules[r];
          break;
        }
      }

      const rootName = matchedRule !== null ? matchedRule.root : 'GameInstall';
      const cloudFilename = rootName.toLowerCase() === 'gameinstall'
        ? innerRel
        : `%${rootName}%/${innerRel}`;

      if (seen.has(cloudFilename.toLowerCase())) {
        continue;
      }
      seen.add(cloudFilename.toLowerCase());

      const sha1 = await FileUtils.computeFileSha1Hex(f.absolutePath);
      snapshots.push({
        relativePath: innerRel,
        rootName: rootName,
        cloudFilename: cloudFilename,
        absolutePath: f.absolutePath,
        size: f.size,
        timestampSec: Math.floor(f.mtimeMs / 1000),
        sha1Hex: sha1
      });
    }
    return snapshots;
  }

  // Create an immutable local safety snapshot before overwriting or resolving conflicts
  createLocalBackupSnapshot(appId: number): string {
    const saveDir = `${this.sandboxFilesDir}/saves/${appId}`;
    const snapDir = `${this.sandboxFilesDir}/snapshots/${appId}/${Date.now()}`;
    FileUtils.ensureDir(snapDir);

    const files = FileUtils.listFilesRecursive(saveDir);
    for (let i = 0; i < files.length; i++) {
      if (files[i].relativePath.startsWith('.harmonygal_')) {
        continue;
      }
      const bytes = FileUtils.readBytes(files[i].absolutePath);
      FileUtils.writeBytesAtomic(`${snapDir}/${files[i].relativePath}`, bytes);
    }
    Logger.info('SteamCloud', `Created local save backup snapshot at ${snapDir} (${files.length} files)`);
    return snapDir;
  }

  // Compute 3-way sync plan (without modifying any files yet)
  async planSync(session: SteamSession, appId: number, rules: UfsSaveRule[]): Promise<CloudSyncPlan> {
    const localFiles = await this.scanLocalSaves(appId, rules);
    const remoteFiles = await this.enumerateCloudFiles(session, appId);
    const baseline = this.loadBaseline(appId);
    return SteamCloudPlanner.buildSyncPlan(appId, localFiles, remoteFiles, baseline);
  }

  // Execute sync plan (downloads, uploads, and resolved conflicts)
  async executeSyncPlan(
    session: SteamSession,
    plan: CloudSyncPlan,
    resolvedConflicts: CloudConflict[] = []
  ): Promise<CloudSyncResult> {
    const result: CloudSyncResult = {
      appId: plan.appId,
      downloadedCount: 0,
      uploadedCount: 0,
      conflictCount: 0,
      backupSnapshotDir: '',
      completedAt: Date.now(),
      errors: []
    };

    const baseline = this.loadBaseline(plan.appId);
    const hasChanges = plan.toDownload.length > 0 || plan.toUpload.length > 0 || resolvedConflicts.length > 0;
    if (hasChanges) {
      result.backupSnapshotDir = this.createLocalBackupSnapshot(plan.appId);
    }

    // Apply conflict resolutions into download/upload queues
    const downloadQueue: CloudFileMeta[] = plan.toDownload.slice();
    const uploadQueue: LocalSaveSnapshot[] = plan.toUpload.slice();

    for (let i = 0; i < resolvedConflicts.length; i++) {
      const c = resolvedConflicts[i];
      if (c.resolution === 'use_cloud') {
        downloadQueue.push(c.remoteFile);
      } else if (c.resolution === 'use_local') {
        uploadQueue.push(c.localFile);
      } else if (c.resolution === 'keep_both') {
        // Rename local file with conflict suffix before pulling cloud version
        const dupPath = `${c.localFile.absolutePath}.phone_backup_${Date.now()}`;
        FileUtils.writeBytesAtomic(dupPath, FileUtils.readBytes(c.localFile.absolutePath));
        downloadQueue.push(c.remoteFile);
      } else {
        result.conflictCount++;
      }
    }

    // 1. Download remote Steam Cloud files
    for (let i = 0; i < downloadQueue.length; i++) {
      const remote = downloadQueue[i];
      try {
        await this.downloadSingleCloudFile(session, remote);
        baseline.set(remote.filename.toLowerCase(), {
          cloudFilename: remote.filename,
          sha1Hex: remote.sha1Hex,
          syncedAtSec: Math.floor(Date.now() / 1000)
        });
        result.downloadedCount++;
      } catch (err) {
        result.errors.push(`Download ${remote.filename}: ${String(err)}`);
      }
    }

    // 2. Upload local phone saves to Steam Cloud
    for (let i = 0; i < uploadQueue.length; i++) {
      const local = uploadQueue[i];
      try {
        await this.uploadSingleSaveFile(session, plan.appId, local);
        baseline.set(local.cloudFilename.toLowerCase(), {
          cloudFilename: local.cloudFilename,
          sha1Hex: local.sha1Hex,
          syncedAtSec: Math.floor(Date.now() / 1000)
        });
        result.uploadedCount++;
      } catch (err) {
        result.errors.push(`Upload ${local.cloudFilename}: ${String(err)}`);
      }
    }

    this.saveBaseline(plan.appId, baseline);
    result.completedAt = Date.now();
    Logger.info(
      'SteamCloud',
      `Sync complete for AppID ${plan.appId}: ↓${result.downloadedCount} ↑${result.uploadedCount} conflicts=${result.conflictCount}`
    );
    return result;
  }

  private async downloadSingleCloudFile(session: SteamSession, remote: CloudFileMeta): Promise<void> {
    const destPath = SteamCloudPlanner.mapCloudPathToHarmonySandbox(
      this.sandboxFilesDir,
      remote.appId,
      remote.rootName,
      remote.relativePath
    );

    if (session.isDemoMode) {
      const demoCloudPath = `${this.sandboxFilesDir}/demo_steam_cloud/${remote.appId}/${remote.relativePath}`;
      if (FileUtils.exists(demoCloudPath)) {
        FileUtils.writeBytesAtomic(destPath, FileUtils.readBytes(demoCloudPath));
      }
      return;
    }

    // Request pre-authenticated download URL via ICloudService/ClientFileDownload
    const token = await SteamAuthService.getInstance().ensureValidAccessToken(session);
    const reqWriter = new ProtobufWriter();
    reqWriter.writeUint32(1, remote.appId);
    reqWriter.writeString(2, remote.filename);
    reqWriter.writeUint32(3, 1); // realm = SteamGlobal

    const respBytes = await this.callCloudProtobuf(
      SteamEndpoints.CLOUD_CLIENT_DOWNLOAD,
      token,
      reqWriter.finish(),
      false
    );
    // CCloud_ClientFileDownload_Response exact Valve proto:
    // 7=url_host, 8=url_path, 9=use_https, 10=repeated HTTPHeaders request_headers
    const fields = new ProtobufReader(respBytes).readAllFields();
    const urlHost = ProtobufReader.findFirst(fields, 7)?.asString() ?? remote.urlHost;
    const urlPath = ProtobufReader.findFirst(fields, 8)?.asString() ?? remote.urlPath;
    const useHttps = ProtobufReader.findFirst(fields, 9)?.asBool() ?? true;
    const reqHeaders: Record<string, string> = {};
    const headerFields = ProtobufReader.findAll(fields, 10);
    for (let i = 0; i < headerFields.length; i++) {
      const hf = new ProtobufReader(headerFields[i].asBytes()).readAllFields();
      const name = ProtobufReader.findFirst(hf, 1)?.asString() ?? '';
      const value = ProtobufReader.findFirst(hf, 2)?.asString() ?? '';
      if (name.length > 0) {
        reqHeaders[name] = value;
      }
    }

    if (urlHost.length === 0) {
      throw new Error(`No download host returned for cloud file ${remote.filename}`);
    }
    const downloadUrl = `${useHttps ? 'https' : 'http'}://${urlHost}${urlPath}`;

    const httpReq = http.createHttp();
    try {
      const resp = await httpReq.request(downloadUrl, {
        method: http.RequestMethod.GET,
        header: reqHeaders,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 15000,
        readTimeout: 30000
      });
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        throw new Error(`Cloud CDN GET failed HTTP ${resp.responseCode}`);
      }
      const bytes = new Uint8Array(resp.result as ArrayBuffer);
      FileUtils.writeBytesAtomic(destPath, bytes);
    } finally {
      httpReq.destroy();
    }
  }

  private async uploadSingleSaveFile(
    session: SteamSession,
    appId: number,
    local: LocalSaveSnapshot
  ): Promise<void> {
    const fileBytes = FileUtils.readBytes(local.absolutePath);

    if (session.isDemoMode) {
      const demoCloudPath = `${this.sandboxFilesDir}/demo_steam_cloud/${appId}/${local.relativePath}`;
      FileUtils.writeBytesAtomic(demoCloudPath, fileBytes);
      this.upsertDemoCloudRegistry(appId, local);
      return;
    }

    const token = await SteamAuthService.getInstance().ensureValidAccessToken(session);

    // Step 1: ClientBeginFileUpload (platforms_to_sync = 0xFFFFFFFF = All platforms)
    const shaBytes = HexCodec.decode(local.sha1Hex);
    const beginReq = new ProtobufWriter();
    beginReq.writeUint32(1, appId);
    beginReq.writeUint32(2, fileBytes.length); // file_size
    beginReq.writeUint32(3, fileBytes.length); // raw_file_size
    beginReq.writeBytes(4, shaBytes);          // file_sha
    beginReq.writeUint64(5, BigInt(local.timestampSec));
    beginReq.writeString(6, local.cloudFilename);
    beginReq.writeUint32(7, 0xFFFFFFFF);       // platforms_to_sync = All

    const beginRespBytes = await this.callCloudProtobuf(
      SteamEndpoints.CLOUD_BEGIN_UPLOAD,
      token,
      beginReq.finish(),
      false
    );
    const beginResp = this.parseBeginUploadResponse(beginRespBytes);

    // Step 2: Upload each ClientCloudFileUploadBlockDetails block to Valve/S3 presigned URL
    let transferSucceeded = true;
    for (let bIdx = 0; bIdx < beginResp.blocks.length; bIdx++) {
      const blk = beginResp.blocks[bIdx];
      if (blk.urlHost.length === 0) {
        continue;
      }
      const putUrl = `${blk.useHttps ? 'https' : 'http'}://${blk.urlHost}${blk.urlPath}`;
      const putHeaders: Record<string, string> = {};
      for (let i = 0; i < blk.headers.length; i++) {
        putHeaders[blk.headers[i].name] = blk.headers[i].value;
      }
      const startOff = Math.max(0, blk.blockOffset);
      const endOff = blk.blockLength > 0
        ? Math.min(fileBytes.length, startOff + blk.blockLength)
        : fileBytes.length;
      const slice = fileBytes.slice(startOff, endOff);
      const method = blk.httpMethod === 3 ? http.RequestMethod.POST : http.RequestMethod.PUT;

      const putReq = http.createHttp();
      try {
        const putResp = await putReq.request(putUrl, {
          method: method,
          header: putHeaders,
          extraData: slice.buffer.slice(slice.byteOffset, slice.byteOffset + slice.byteLength),
          connectTimeout: 20000,
          readTimeout: 45000
        });
        if (putResp.responseCode < 200 || putResp.responseCode >= 300) {
          transferSucceeded = false;
          throw new Error(`Cloud block PUT failed HTTP ${putResp.responseCode}`);
        }
      } finally {
        putReq.destroy();
      }
    }

    // Step 3: ClientCommitFileUpload
    const commitReq = new ProtobufWriter();
    commitReq.writeBool(1, transferSucceeded);
    commitReq.writeUint32(2, appId);
    commitReq.writeBytes(3, shaBytes);
    commitReq.writeString(4, local.cloudFilename);

    await this.callCloudProtobuf(
      SteamEndpoints.CLOUD_COMMIT_UPLOAD,
      token,
      commitReq.finish(),
      false
    );
  }

  // CCloud_ClientBeginFileUpload_Response exact Valve proto:
  // 1=encrypt_file, 2=repeated ClientCloudFileUploadBlockDetails block_requests
  private parseBeginUploadResponse(bytes: Uint8Array): BeginUploadResponse {
    const fields = new ProtobufReader(bytes).readAllFields();
    const encryptFile = ProtobufReader.findFirst(fields, 1)?.asBool() ?? false;
    const blocks: UploadBlockInstruction[] = [];
    const blockFields = ProtobufReader.findAll(fields, 2);

    for (let i = 0; i < blockFields.length; i++) {
      const bf = new ProtobufReader(blockFields[i].asBytes()).readAllFields();
      const headers: UploadHttpHeader[] = [];
      const headerFields = ProtobufReader.findAll(bf, 5);
      for (let j = 0; j < headerFields.length; j++) {
        const hf = new ProtobufReader(headerFields[j].asBytes()).readAllFields();
        const name = ProtobufReader.findFirst(hf, 1)?.asString() ?? '';
        const value = ProtobufReader.findFirst(hf, 2)?.asString() ?? '';
        if (name.length > 0) {
          headers.push({ name: name, value: value });
        }
      }
      blocks.push({
        urlHost: ProtobufReader.findFirst(bf, 1)?.asString() ?? '',
        urlPath: ProtobufReader.findFirst(bf, 2)?.asString() ?? '',
        useHttps: ProtobufReader.findFirst(bf, 3)?.asBool() ?? true,
        httpMethod: ProtobufReader.findFirst(bf, 4)?.asNumber() ?? 4,
        headers: headers,
        blockOffset: ProtobufReader.findFirst(bf, 6)?.asNumber() ?? 0,
        blockLength: ProtobufReader.findFirst(bf, 7)?.asNumber() ?? 0
      });
    }
    return {
      encryptFile: encryptFile,
      blocks: blocks
    };
  }

  private getDemoCloudRegistryPath(appId: number): string {
    return `${this.sandboxFilesDir}/demo_steam_cloud/${appId}/.registry.json`;
  }

  private loadDemoCloudRegistry(appId: number): CloudFileMeta[] {
    const path = this.getDemoCloudRegistryPath(appId);
    if (!FileUtils.exists(path)) {
      return [];
    }
    try {
      return JSON.parse(FileUtils.readText(path)) as CloudFileMeta[];
    } catch (_e) {
      return [];
    }
  }

  private upsertDemoCloudRegistry(appId: number, local: LocalSaveSnapshot): void {
    const list = this.loadDemoCloudRegistry(appId);
    const updated: CloudFileMeta = {
      appId: appId,
      filename: local.cloudFilename,
      rootName: local.rootName,
      relativePath: local.relativePath,
      size: local.size,
      timestampSec: local.timestampSec,
      sha1Hex: local.sha1Hex,
      urlHost: 'demo-cloud.local',
      urlPath: `/${appId}/${local.relativePath}`,
      persisted: true
    };
    let found = false;
    for (let i = 0; i < list.length; i++) {
      if (list[i].filename.toLowerCase() === updated.filename.toLowerCase()) {
        list[i] = updated;
        found = true;
        break;
      }
    }
    if (!found) {
      list.push(updated);
    }
    FileUtils.writeTextAtomic(this.getDemoCloudRegistryPath(appId), JSON.stringify(list, null, 2));
  }
}
