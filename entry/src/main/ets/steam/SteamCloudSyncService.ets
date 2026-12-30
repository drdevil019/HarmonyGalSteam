import { MvChange } from '../runtime/MvSave';
// Steam Cloud (UFS) Bi-Directional Synchronization Service for HarmonyOS NEXT
// Implements ICloudService/EnumerateUserFiles, ClientFileDownload, ClientBeginFileUpload -> HTTP PUT -> ClientCommitFileUpload
// with automatic pre-sync local snapshots and 3-way conflict resolution.

import { SteamAuthService } from './SteamAuthService';
import { http } from '@kit.NetworkKit';
import { SteamEndpoints, SteamUfsRoot } from '../common/Constants';
import { FileUtils } from '../common/FileUtils';
import { Logger } from '../common/Logger';
import { Base64Codec, HexCodec, ProtobufWriter } from '../common/ProtobufCodec';
import {
  CloudConflict,
  CloudFileMeta,
  CloudSyncPlan,
  CloudSyncResult,
  LocalSaveSnapshot,
  SteamSession,
  UfsSaveRule
} from '../model/SteamModels';
import { SteamCloudPlanner, SyncBaselineRecord } from './SteamCloudPlanner';
import { SteamCloudProtocol } from './SteamCloudProtocol';

export class SteamCloudSyncService {
  private static instance: SteamCloudSyncService | null = null;
  private sandboxFilesDir: string = '';
  private activeSyncs: Set<number> = new Set<number>();

  private base(account: string): string {
    return SteamCloudPlanner.accountBase(this.sandboxFilesDir, account);
  }

  static getInstance(): SteamCloudSyncService {
    if (SteamCloudSyncService.instance === null) {
      SteamCloudSyncService.instance = new SteamCloudSyncService();
    }
    return SteamCloudSyncService.instance;
  }

  setSandboxDir(filesDir: string): void {
    this.sandboxFilesDir = filesDir;
  }

  private getBaselinePath(appId: number, account: string): string {
    return `${this.base(account)}/saves/${appId}/.harmonygal_sync_baseline.json`;
  }

  private loadBaseline(appId: number, account: string): Map<string, SyncBaselineRecord> {
    const map = new Map<string, SyncBaselineRecord>();
    const path = this.getBaselinePath(appId, account);
    if (!FileUtils.exists(path)) {
      return map;
    }
    try {
      const records: SyncBaselineRecord[] = JSON.parse(FileUtils.readText(path)) as SyncBaselineRecord[];
      for (let i = 0; i < records.length; i++) {
        if (!/^[0-9a-f]{40}$/i.test(records[i].sha1Hex)) continue;
        map.set(SteamCloudPlanner.filenameKey(records[i].cloudFilename), records[i]);
      }
    } catch (err) {
      map.clear();
      Logger.warn('SteamCloud', `Corrupted baseline ignored for ${appId}: ${String(err)}`);
    }
    return map;
  }

  private saveBaseline(appId: number, account: string, baseline: Map<string, SyncBaselineRecord>): void {
    const list: SyncBaselineRecord[] = Array.from(baseline.values());
    FileUtils.writeTextAtomic(this.getBaselinePath(appId, account), JSON.stringify(list, null, 2));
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
    if (SteamCloudPlanner.accountKey(session, appId) === 'demo') {
      return this.loadDemoCloudRegistry(appId);
    }

    const files: CloudFileMeta[] = [];
    const seen = new Set<string>();
    let total = -1;
    do {
      const payload = new ProtobufWriter().writeUint32(1, appId).writeBool(2, true)
        .writeUint32(3, 500).writeUint32(4, files.length).finish();
      const response = await this.callCloudProtobuf(
        SteamEndpoints.CLOUD_ENUMERATE_FILES, await SteamAuthService.getInstance().ensureValidAccessToken(session), payload, true
      );
      const page = SteamCloudProtocol.parsePage(appId, response);
      if ((total >= 0 && page.total !== total) || files.length + page.files.length > page.total ||
        (page.files.length === 0 && files.length < page.total)) {
        throw new Error('Cloud listing changed or incomplete. Scan again.');
      }
      total = page.total;
      for (let i = 0; i < page.files.length; i++) {
        const file = page.files[i];
        const key = SteamCloudPlanner.filenameKey(file.filename);
        if (seen.has(key)) throw new Error('Duplicate file in cloud listing');
        seen.add(key);
        files.push(file);
      }
    } while (files.length < total);
    return files;
  }

  // Scan local HarmonyOS sandbox save directories for an AppID
  async scanLocalSaves(appId: number, rules: UfsSaveRule[], account: string = 'demo'): Promise<LocalSaveSnapshot[]> {
    const baseSaveDir = `${this.base(account)}/saves/${appId}`;
    FileUtils.ensureDir(baseSaveDir);

    const snapshots: LocalSaveSnapshot[] = [];
    const allFiles = FileUtils.listFilesRecursive(baseSaveDir);
    for (let i = 0; i < allFiles.length; i++) {
      const f = allFiles[i];
      if (f.relativePath.startsWith('.harmonygal_') || /\.phone_backup_\d+$|\.tmp_\d+(_\d+)?$/.test(f.relativePath)) {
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

      const rootName = matchedRule !== null ? matchedRule.root : SteamUfsRoot.fromSandboxSubdir(rootDir);
      if (SteamUfsRoot.toSandboxSubdir(rootName) === 'default_root' && rootName.toLowerCase() !== 'default') {
        throw new Error('Unsupported UFS root');
      }
      const cloudFilename = rootName.toLowerCase() === 'gameinstall'
        ? innerRel
        : `%${rootName}%/${innerRel}`;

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
  createLocalBackupSnapshot(appId: number, account: string = 'demo'): string {
    const saveDir = `${this.base(account)}/saves/${appId}`;
    let stamp = Date.now();
    const parent = `${this.base(account)}/snapshots/${appId}`;
    while (FileUtils.exists(`${parent}/${stamp}`)) stamp++;
    const snapDir = `${parent}/${stamp}`;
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
    const account = SteamCloudPlanner.accountKey(session, appId);
    const localFiles = await this.scanLocalSaves(appId, rules, account);
    const remoteFiles = await this.enumerateCloudFiles(session, appId);
    const baseline = this.loadBaseline(appId, account);
    const plan = SteamCloudPlanner.buildSyncPlan(appId, localFiles, remoteFiles, baseline);
    plan.accountKey = account;
    return plan;
  }

  async stageMvCopies(session: SteamSession, plan: CloudSyncPlan, changes: MvChange[]): Promise<void> {
    const id=plan.appId;
    const account=SteamCloudPlanner.accountKey(session,id);
    if (account==='demo' || account!==plan.accountKey || this.activeSyncs.has(id)) throw new Error('账号已变化或游戏正在同步');
    this.activeSyncs.add(id);
    try {
      const remote=await this.enumerateCloudFiles(session,id);
      for (let i=0;i<changes.length;i++) {
        const f=changes[i].target;
        if (!plan.matchingFiles.includes(f) || !remote.some((r:CloudFileMeta)=>r.filename===f.cloudFilename && r.sha1Hex===f.sha1Hex) ||
          await FileUtils.computeFileSha1Hex(f.absolutePath)!==f.sha1Hex) throw new Error('槽位已变化，请先重新同步');
      }
      if (SteamAuthService.getInstance().getSession()?.steamId64!==account) throw new Error('账号已变化');
      const backup=this.createLocalBackupSnapshot(id,account);
      let applied=0;
      try {
        for (let i=0;i<changes.length;i++) {
          FileUtils.writeTextAtomic(changes[i].target.absolutePath,changes[i].content);
          applied++;
        }
      } catch (_) {
        const prefix=this.base(account)+'/saves/'+id;
        for (let i=0;i<applied;i++) {
          const path=changes[i].target.absolutePath;
          FileUtils.writeBytesAtomic(path,FileUtils.readBytes(backup+path.substring(prefix.length)));
        }
        throw new Error('写入失败，已保留原存档快照');
      }
    } finally { this.activeSyncs.delete(id); }
  }

  // Execute sync plan (downloads, uploads, and resolved conflicts)
  async executeSyncPlan(
    session: SteamSession,
    plan: CloudSyncPlan,
    resolvedConflicts: CloudConflict[] = []
  ): Promise<CloudSyncResult> {
    if (plan.accountKey !== SteamCloudPlanner.accountKey(session, plan.appId)) throw new Error('账号已变更，请重新扫描');
    if (this.activeSyncs.has(plan.appId)) throw new Error('该游戏正在同步中');
    this.activeSyncs.add(plan.appId);
    try {
      return await this.applyPlan(session, plan, resolvedConflicts);
    } finally {
      this.activeSyncs.delete(plan.appId);
    }
  }

  private async applyPlan(
    session: SteamSession, plan: CloudSyncPlan, resolvedConflicts: CloudConflict[]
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

    const baseline = this.loadBaseline(plan.appId, plan.accountKey);
    const downloadQueue = plan.toDownload.slice();
    const uploadQueue = plan.toUpload.slice();
    const resolutions = new Map<string, string>();
    for (let i = 0; i < resolvedConflicts.length; i++) {
      resolutions.set(resolvedConflicts[i].cloudFilename, resolvedConflicts[i].resolution);
    }
    const keepBoth: LocalSaveSnapshot[] = [];
    for (let i = 0; i < plan.conflicts.length; i++) {
      const c = plan.conflicts[i];
      const choice = resolutions.get(c.cloudFilename);
      if (choice === 'use_local') {
        uploadQueue.push(c.localFile);
      } else if (choice === 'use_cloud' || choice === 'keep_both') {
        if (choice === 'keep_both') keepBoth.push(c.localFile);
        downloadQueue.push(c.remoteFile);
      } else {
        result.conflictCount++;
      }
    }
    if (result.conflictCount > 0) return result;

    const locals = new Map<string, LocalSaveSnapshot>();
    for (let i = 0; i < plan.localFiles.length; i++) {
      const file = plan.localFiles[i];
      locals.set(SteamCloudPlanner.filenameKey(file.cloudFilename), file);
    }
    if (uploadQueue.length > 0) {
      // A conflict dialog may have stayed open while another PC wrote a save.
      const latest = await this.enumerateCloudFiles(session, plan.appId);
      const before = new Map<string, string>();
      const now = new Map<string, string>();
      plan.remoteFiles.forEach((f: CloudFileMeta) => before.set(SteamCloudPlanner.filenameKey(f.filename), f.sha1Hex));
      latest.forEach((f: CloudFileMeta) => now.set(SteamCloudPlanner.filenameKey(f.filename), f.sha1Hex));
      for (let i = 0; i < uploadQueue.length; i++) {
        const key = SteamCloudPlanner.filenameKey(uploadQueue[i].cloudFilename);
        if (before.get(key) !== now.get(key)) {
          throw new Error('云端存档已变化，请重新扫描');
        }
      }
    }
    if (downloadQueue.length > 0 || uploadQueue.length > 0) {
      result.backupSnapshotDir = this.createLocalBackupSnapshot(plan.appId, plan.accountKey);
    }
    for (let i = 0; i < keepBoth.length; i++) {
      const path = keepBoth[i].absolutePath;
      FileUtils.writeBytesAtomic(`${path}.phone_backup_${Date.now()}`, FileUtils.readBytes(path));
    }
    // Initial equality must establish a baseline, otherwise the next one-sided
    // edit would look like a conflict even after a successful sync.
    let dirty = false;
    for (let i = 0; i < plan.matchingFiles.length; i++) {
      const file = plan.matchingFiles[i];
      const key = SteamCloudPlanner.filenameKey(file.cloudFilename);
      if (baseline.get(key)?.sha1Hex !== file.sha1Hex) {
        baseline.set(key, {
          cloudFilename: file.cloudFilename, sha1Hex: file.sha1Hex, syncedAtSec: Math.floor(Date.now() / 1000)
        });
        dirty = true;
      }
    }

    // 1. Download remote Steam Cloud files
    for (let i = 0; i < downloadQueue.length; i++) {
      const remote = downloadQueue[i];
      try {
        const key = SteamCloudPlanner.filenameKey(remote.filename);
        await this.downloadSingleCloudFile(session, remote, locals.get(key));
        baseline.set(key, {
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
        baseline.set(SteamCloudPlanner.filenameKey(local.cloudFilename), {
          cloudFilename: local.cloudFilename,
          sha1Hex: local.sha1Hex,
          syncedAtSec: Math.floor(Date.now() / 1000)
        });
        result.uploadedCount++;
      } catch (err) {
        result.errors.push(`Upload ${local.cloudFilename}: ${String(err)}`);
      }
    }

    if (dirty || result.uploadedCount > 0 || result.downloadedCount > 0) {
      this.saveBaseline(plan.appId, plan.accountKey, baseline);
    }
    result.completedAt = Date.now();
    Logger.info(
      'SteamCloud',
      `Sync complete for AppID ${plan.appId}: ↓${result.downloadedCount} ↑${result.uploadedCount} conflicts=${result.conflictCount}`
    );
    return result;
  }

  private demoPath(appId: number, root: string, relative: string): string {
    return SteamCloudPlanner.mapCloudPathToHarmonySandbox(
      `${this.sandboxFilesDir}/demo_steam_cloud`, appId, root, relative
    );
  }

  private async downloadSingleCloudFile(
    session: SteamSession, remote: CloudFileMeta, expected: LocalSaveSnapshot | undefined
  ): Promise<void> {
    const mapped = SteamCloudPlanner.mapCloudPathToHarmonySandbox(
      this.base(SteamCloudPlanner.accountKey(session, remote.appId)), remote.appId, remote.rootName, remote.relativePath
    );
    const dest = expected !== undefined ? expected.absolutePath : mapped;
    let bytes: Uint8Array;
    if (SteamCloudPlanner.accountKey(session, remote.appId) === 'demo') {
      const path = this.demoPath(remote.appId, remote.rootName, remote.relativePath);
      // Legacy demo files predate per-root directories. Validate before restoring.
      const oldPath = `${this.sandboxFilesDir}/demo_steam_cloud/${remote.appId}/${remote.relativePath}`;
      bytes = FileUtils.readBytes(FileUtils.exists(path) ? path : oldPath);
    } else {
      bytes = await this.fetchCloudContent(session, remote);
    }
    if (bytes.length !== remote.size || await FileUtils.computeSha1Hex(bytes) !== remote.sha1Hex) {
      throw new Error('云端存档大小或校验值不匹配，已保留本地文件');
    }
    if (expected === undefined ? FileUtils.exists(dest) :
      !FileUtils.exists(dest) || await FileUtils.computeFileSha1Hex(dest) !== expected.sha1Hex) {
      throw new Error('扫描后本地存档已变化，请重新扫描');
    }
    FileUtils.writeBytesAtomic(dest, bytes);
  }

  private async fetchCloudContent(session: SteamSession, remote: CloudFileMeta): Promise<Uint8Array> {
    const payload = new ProtobufWriter().writeUint32(1, remote.appId)
      .writeString(2, remote.filename).writeUint32(3, 1).finish();
    const response = await this.callCloudProtobuf(SteamEndpoints.CLOUD_CLIENT_DOWNLOAD, await SteamAuthService.getInstance().ensureValidAccessToken(session), payload);
    const transfer = SteamCloudProtocol.parseDownload(response, remote);
    const req = http.createHttp();
    try {
      const resp = await req.request(transfer.url, {
        method: http.RequestMethod.GET,
        header: transfer.headers,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 15000,
        readTimeout: 30000
      });
      if (resp.responseCode !== 200) throw new Error(`Cloud GET failed HTTP ${resp.responseCode}`);
      return new Uint8Array(resp.result as ArrayBuffer);
    } finally {
      req.destroy();
    }
  }

  private async uploadSingleSaveFile(
    session: SteamSession, appId: number, local: LocalSaveSnapshot
  ): Promise<void> {
    const bytes = FileUtils.readBytes(local.absolutePath);
    if (bytes.length !== local.size || await FileUtils.computeSha1Hex(bytes) !== local.sha1Hex) {
      throw new Error('扫描后本地存档已变化，请重新扫描');
    }
    if (SteamCloudPlanner.accountKey(session, appId) === 'demo') {
      FileUtils.writeBytesAtomic(this.demoPath(appId, local.rootName, local.relativePath), bytes);
      this.upsertDemoCloudRegistry(appId, local);
      return;
    }

    const sha = HexCodec.decode(local.sha1Hex);
    const start = new ProtobufWriter().writeUint32(1, appId)
      .writeUint32(2, bytes.length).writeUint32(3, bytes.length).writeBytes(4, sha)
      .writeUint64(5, BigInt(local.timestampSec)).writeString(6, local.cloudFilename).finish();
    const response = await this.callCloudProtobuf(SteamEndpoints.CLOUD_BEGIN_UPLOAD, await SteamAuthService.getInstance().ensureValidAccessToken(session), start);
    const blocks = SteamCloudProtocol.parseUpload(response, bytes.length);
    for (let i = 0; i < blocks.length; i++) {
      const block = blocks[i];
      const body = block.explicitBody ?? bytes.subarray(block.offset, block.offset + block.length);
      const req = http.createHttp();
      try {
        const resp = await req.request(block.url, {
          method: block.method === 3 ? http.RequestMethod.POST : http.RequestMethod.PUT,
          header: block.headers,
          extraData: body.buffer.slice(body.byteOffset, body.byteOffset + body.byteLength),
          connectTimeout: 20000,
          readTimeout: 45000
        });
        if (resp.responseCode < 200 || resp.responseCode >= 300) {
          throw new Error(`Cloud upload failed HTTP ${resp.responseCode}`);
        }
      } finally {
        req.destroy();
      }
    }

    const commit = new ProtobufWriter().writeBool(1, true).writeUint32(2, appId)
      .writeBytes(3, sha).writeString(4, local.cloudFilename).finish();
    const ack = await this.callCloudProtobuf(SteamEndpoints.CLOUD_COMMIT_UPLOAD, await SteamAuthService.getInstance().ensureValidAccessToken(session), commit);
    SteamCloudProtocol.requireCommitted(ack);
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
      const list = JSON.parse(FileUtils.readText(path)) as CloudFileMeta[];
      if (!Array.isArray(list)) throw new Error('Invalid registry');
      return list;
    } catch (_e) {
      throw new Error('离线云存档索引损坏，已停止同步');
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
      if (SteamCloudPlanner.filenameKey(list[i].filename) === SteamCloudPlanner.filenameKey(updated.filename)) {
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
