import { validateDepot, safeDepotPath, ReceiptFile } from './InstallCheck';
// SteamPipe Depot Downloader for HarmonyOS NEXT
// Downloads Steam game depots directly into HarmonyOS phone sandbox with AES-256-CBC decryption,
// chunk decompression (via native libgalengine.so), SHA-1 verification, resume checkpoints, and Companion LAN fallback.

import { http } from '@kit.NetworkKit';
import { SteamEndpoints } from '../common/Constants';
import { FileUtils } from '../common/FileUtils';
import { Logger } from '../common/Logger';
import { OsCompat } from '../common/OsCompat';
import { HexCodec } from '../common/ProtobufCodec';
import { VdfNode, VdfParser } from '../common/VdfParser';
import {
  DepotManifest,
  DownloadTask,
  ManifestChunk,
  ManifestFileEntry,
  SteamAppDepotPreview,
  SteamDepotInfo,
  SteamSession,
  VerifyGameResult
} from '../model/SteamModels';
import { SteamAuthService } from './SteamAuthService';
import { SteamCmClient } from './SteamCmClient';
import { SteamCmFramer } from './SteamCmFramer';
import { SteamManifestParser } from './SteamManifestParser';
import { Base64Codec, ProtobufReader } from '../common/ProtobufCodec';
import galEngine from 'libgalengine.so';

interface SteamContentServerItem {
  host: string;
  vhost: string;
  https_support: string;
  type: string;
  weighted_load: number;
}

interface ContentServersPayload {
  servers?: SteamContentServerItem[];
}

interface ContentServersResponse {
  response?: ContentServersPayload;
}

interface ManifestCodePayload {
  manifest_request_code?: string;
}

interface ManifestCodeResponse {
  response?: ManifestCodePayload;
}

interface ResumeCheckpointData {
  appId: number;
  depotId: number;
  manifestGid: string;
  completedFiles: string[];
  updatedAt: number;
}

export type DownloadProgressCallback = (task: DownloadTask) => void;

export class SteamDepotDownloader {
  private static instance: SteamDepotDownloader | null = null;
  private sandboxFilesDir: string = '';
  private activeApps: Set<number> = new Set<number>();
  private pausedTasks: Set<string> = new Set<string>();
  private preferredCellId: number = 0;
  private hostCooldownUntil: Map<string, number> = new Map<string, number>();

  static getInstance(): SteamDepotDownloader {
    if (SteamDepotDownloader.instance === null) {
      SteamDepotDownloader.instance = new SteamDepotDownloader();
    }
    return SteamDepotDownloader.instance;
  }

  setSandboxDir(filesDir: string): void {
    this.sandboxFilesDir = filesDir;
  }

  setPreferredCellId(cellId: number): void {
    this.preferredCellId = cellId;
  }

  getPreferredCellId(): number {
    return this.preferredCellId;
  }

  getGameDir(appId: number): string {
    return `${this.sandboxFilesDir}/games/${appId}`;
  }

  pauseTask(taskId: string): void {
    this.pausedTasks.add(taskId);
  }

  private async fetchServersForCell(cellId: number, maxServers: number): Promise<string[]> {
    const req = http.createHttp();
    const urls: string[] = [];
    try {
      const url = `${SteamEndpoints.CONTENT_SERVERS}?cell_id=${cellId}&max_servers=${maxServers}`;
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        header: {
          'User-Agent': SteamEndpoints.CDN_USER_AGENT,
          'Accept-Encoding': 'identity'
        },
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 8000,
        readTimeout: 8000
      });
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        return urls;
      }
      const parsed: ContentServersResponse = JSON.parse(resp.result as string) as ContentServersResponse;
      const servers = parsed.response?.servers ?? [];
      servers.sort((a: SteamContentServerItem, b: SteamContentServerItem) => (a.weighted_load || 999) - (b.weighted_load || 999));
      for (let i = 0; i < servers.length; i++) {
        const s = servers[i];
        if (s.type === 'SteamCache' || s.type === 'CDN') {
          const host = s.vhost || s.host;
          if (host.length === 0) {
            continue;
          }
          const scheme = s.https_support === 'unavailable' ? 'http' : 'https';
          const candidate = `${scheme}://${host}`;
          if (!urls.includes(candidate)) {
            urls.push(candidate);
          }
        }
      }
    } catch (_err) {
      // ignore cell failure
    } finally {
      req.destroy();
    }
    return urls;
  }

  // Adaptive multi-cell CDN resolver modeled on SteamCdnPool (supports China Shanghai/Beijing/HK/Tokyo widening)
  async resolveCdnBaseUrls(overrideCellId: number = -1): Promise<string[]> {
    const primaryCell = overrideCellId >= 0 ? overrideCellId : this.preferredCellId;
    const urls: string[] = await this.fetchServersForCell(primaryCell, 20);

    // Cross-cell widening if primary cell returned fewer than 4 mirrors (resilient for Mainland China & global networks)
    if (urls.length < 4) {
      const widenCells: number[] = primaryCell === 0 ? [32, 108, 52] : [0, 108, 52];
      for (let i = 0; i < widenCells.length && urls.length < 8; i++) {
        const extra = await this.fetchServersForCell(widenCells[i], 8);
        for (let j = 0; j < extra.length; j++) {
          if (!urls.includes(extra[j])) {
            urls.push(extra[j]);
          }
        }
      }
    }

    if (!urls.includes(SteamEndpoints.CDN_FALLBACK_HOST)) {
      urls.push(SteamEndpoints.CDN_FALLBACK_HOST);
    }
    if (!urls.includes('https://fastly.cdn.steampipe.steamcontent.com')) {
      urls.push('https://fastly.cdn.steampipe.steamcontent.com');
    }
    return urls;
  }

  async resolveCdnBaseUrl(): Promise<string> {
    const urls = await this.resolveCdnBaseUrls();
    return urls[0];
  }

  async fetchManifestRequestCode(
    session: SteamSession,
    appId: number,
    depotId: number,
    manifestGid: string
  ): Promise<string> {
    // Primary path: Authenticated Steam CM ServiceMethod ContentServerDirectory.GetManifestRequestCode#1
    try {
      const cm = SteamCmClient.getInstance();
      if (cm.isLoggedOn()) {
        const cmCode = await cm.requestManifestRequestCode(appId, depotId, manifestGid, 'public');
        if (cmCode !== '0' && cmCode.length > 0) {
          Logger.info('SteamDepot', `Got ManifestRequestCode via CM for depot ${depotId}`);
          return cmCode;
        }
      }
    } catch (cmErr) {
      Logger.warn('SteamDepot', `CM GetManifestRequestCode fallback to Web API: ${String(cmErr)}`);
    }

    // Secondary path: Authenticated IContentServerDirectoryService/GetManifestRequestCode/v1 with protobuf + access_token
    const req = http.createHttp();
    try {
      const token = await SteamAuthService.getInstance().ensureValidAccessToken(session);
      const bodyBytes = SteamCmFramer.buildManifestRequestCodeBody(appId, depotId, manifestGid, 'public');
      const b64 = encodeURIComponent(Base64Codec.encode(bodyBytes));
      const url =
        `${SteamEndpoints.MANIFEST_REQUEST_CODE}?access_token=${encodeURIComponent(token)}` +
        `&input_protobuf_encoded=${b64}`;
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        header: { 'Accept': 'application/octet-stream' },
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 10000,
        readTimeout: 12000
      });
      if (resp.responseCode >= 200 && resp.responseCode < 300) {
        const fields = new ProtobufReader(new Uint8Array(resp.result as ArrayBuffer)).readAllFields();
        const codeField = ProtobufReader.findFirst(fields, 1);
        if (codeField !== null) {
          return codeField.asBigInt().toString();
        }
      }
      return '0';
    } catch (_e) {
      return '0';
    } finally {
      req.destroy();
    }
  }

  private resolveAppInfoRoot(root: VdfNode, appId: number): VdfNode {
    // Live Steam PICSProductInfo VDF wraps everything under top-level `"appinfo" { ... }`
    const appInfoNode = root.getChild('appinfo');
    if (appInfoNode !== null && appInfoNode.isObject()) {
      return appInfoNode;
    }
    const byId = root.getChild(String(appId));
    if (byId !== null && byId.isObject()) {
      return byId;
    }
    // Generic single top-level wrapper fallback
    const topChildren = root.childList();
    if (topChildren.length === 1 && topChildren[0].isObject() && topChildren[0].getChild('depots') !== null) {
      return topChildren[0];
    }
    return root;
  }

  // Extract downloadable depots from PICSProductInfo VDF (supports `"appinfo"` wrapper, branch selection, DLC & depotfromapp)
  extractDepotsFromAppInfo(appId: number, vdfText: string, branch: string = 'public'): SteamDepotInfo[] {
    const root = VdfParser.parseText(vdfText);
    const appRoot = this.resolveAppInfoRoot(root, appId);
    let depotsNode: VdfNode | null = appRoot.getChild('depots');
    if (depotsNode === null) {
      depotsNode = root.getPath(['appinfo', 'depots']);
    }
    if (depotsNode === null) {
      depotsNode = root.getPath([String(appId), 'depots']);
    }
    const result: SteamDepotInfo[] = [];
    if (depotsNode === null) {
      const topKeys: string[] = [];
      const tc = root.childList();
      for (let k = 0; k < tc.length; k++) {
        topKeys.push(tc[k].key);
      }
      Logger.warn('SteamDepot', `AppID ${appId} VDF has no depots node (len=${vdfText.length}, topKeys=${topKeys.join(',')})`);
      return result;
    }
    const children = depotsNode.childList();
    for (let i = 0; i < children.length; i++) {
      const child = children[i];
      const depotId = parseInt(child.key, 10);
      if (isNaN(depotId) || depotId <= 0) {
        continue;
      }
      let targetManifest = child.getPath(['manifests', branch]);
      if (targetManifest === null && branch !== 'public') {
        targetManifest = child.getPath(['manifests', 'public']);
      }
      let gid = '';
      let sizeFromManifest = 0;
      if (targetManifest !== null) {
        gid = targetManifest.stringValue !== null ? targetManifest.stringValue : targetManifest.getString('gid', '');
        const ms = parseInt(targetManifest.getString('size', '0'), 10);
        if (!isNaN(ms) && ms > 0) {
          sizeFromManifest = ms;
        }
      }
      const depotFromApp = parseInt(child.getString('depotfromapp', '0'), 10);
      const dlcAppId = parseInt(child.getString('dlcappid', '0'), 10);
      if (gid.length === 0) {
        continue;
      }
      const configNode = child.getChild('config');
      const osList = configNode !== null ? configNode.getString('oslist', 'windows') : 'windows';
      const lang = configNode !== null ? configNode.getString('language', '') : '';
      const maxSize = parseInt(child.getString('maxsize', '0'), 10);
      const estSize = sizeFromManifest > 0 ? sizeFromManifest : (isNaN(maxSize) ? 0 : maxSize);
      const defaultName = !isNaN(dlcAppId) && dlcAppId > 0
        ? `Depot ${depotId} (DLC ${dlcAppId})`
        : `Depot ${depotId}`;

      result.push({
        depotId: depotId,
        name: child.getString('name', defaultName),
        osList: osList,
        manifestGid: gid,
        maxSizeBytes: estSize,
        language: lang,
        sharedFromAppId: !isNaN(depotFromApp) && depotFromApp > 0 ? depotFromApp : undefined,
        dlcAppId: !isNaN(dlcAppId) && dlcAppId > 0 ? dlcAppId : undefined
      });
    }
    // Always prioritize base game depots before optional DLC depots
    result.sort((a: SteamDepotInfo, b: SteamDepotInfo) => {
      const aDlc = a.dlcAppId !== undefined ? 1 : 0;
      const bDlc = b.dlcAppId !== undefined ? 1 : 0;
      if (aDlc !== bDlc) {
        return aDlc - bDlc;
      }
      return b.maxSizeBytes - a.maxSizeBytes;
    });
    Logger.info('SteamDepot', `Extracted ${result.length} depot(s) from PICS for AppID ${appId} (branch=${branch})`);
    return result;
  }

  extractBranchesFromAppInfo(appId: number, vdfText: string): string[] {
    const root = VdfParser.parseText(vdfText);
    const appRoot = this.resolveAppInfoRoot(root, appId);
    let branchesNode: VdfNode | null = appRoot.getPath(['depots', 'branches']);
    if (branchesNode === null) {
      branchesNode = root.getPath(['appinfo', 'depots', 'branches']);
    }
    if (branchesNode === null) {
      branchesNode = root.getPath([String(appId), 'depots', 'branches']);
    }
    const list: string[] = ['public'];
    if (branchesNode !== null) {
      const children = branchesNode.childList();
      for (let i = 0; i < children.length; i++) {
        const k = children[i].key;
        if (k.length > 0 && !list.includes(k)) {
          list.push(k);
        }
      }
    }
    return list;
  }

  // Live Steam PICS Depot & Branch Inspector (modeled on Ziqi-Yang/steam-depot-android)
  async inspectAppDepots(session: SteamSession, appId: number, branch: string = 'public'): Promise<SteamAppDepotPreview> {
    if (session.isDemoMode) throw new Error('查源需要登录 Steam');
    const cm = SteamCmClient.getInstance();
    if (!cm.isLoggedOn()) {
      await cm.connectAndLogon(session);
    }
    let accessToken = 0n;
    try {
      const tokenMap = await cm.requestPicsAccessTokens([appId]);
      const found = tokenMap.get(appId);
      if (found !== undefined) {
        accessToken = found;
      }
    } catch (_e) {
      // continue with 0n
    }
    const appInfos = await cm.requestAppInfo([appId], accessToken);
    if (appInfos.length === 0 || appInfos[0].vdfText.length === 0) {
      throw new Error(`未获取到 AppID ${appId} 的 Steam PICS 元数据`);
    }
    const vdf = appInfos[0].vdfText;
    const branches = this.extractBranchesFromAppInfo(appId, vdf);
    const depots = this.selectTargetDepots(this.extractDepotsFromAppInfo(appId, vdf, branch));
    let totalBytes = 0;
    for (let i = 0; i < depots.length; i++) {
      totalBytes += depots[i].maxSizeBytes;
    }
    return {
      appId: appId,
      branch: branch,
      availableBranches: branches,
      depots: depots,
      totalEstimatedBytes: totalBytes,
      sourceNote: `已连接官方 Steam3 PICS（共 ${depots.length} 个 Windows/通用 Depot，支持 Zstd/LZMA/ZIP 全量解密校验）`
    };
  }

  private async httpGetBytes(url: string, timeoutMs: number = 30000): Promise<Uint8Array> {
    const req = http.createHttp();
    try {
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        header: {
          'User-Agent': SteamEndpoints.CDN_USER_AGENT,
          'Accept-Encoding': 'identity'
        },
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 12000,
        readTimeout: timeoutMs
      });
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        throw new Error(`CDN HTTP ${resp.responseCode} for ${url}`);
      }
      return new Uint8Array(resp.result as ArrayBuffer);
    } finally {
      req.destroy();
    }
  }

  private pickOrderedMirrors(cdnUrls: string[], startOffset: number): string[] {
    const now = Date.now();
    const healthy: string[] = [];
    const cooling: string[] = [];
    for (let i = 0; i < cdnUrls.length; i++) {
      const host = cdnUrls[(startOffset + i) % cdnUrls.length];
      const coolUntil = this.hostCooldownUntil.get(host) ?? 0;
      if (coolUntil > now) {
        cooling.push(host);
      } else {
        healthy.push(host);
      }
    }
    return healthy.length > 0 ? healthy.concat(cooling) : cdnUrls;
  }

  private async httpGetBytesWithFailover(cdnUrls: string[], relativePath: string, seedIndex: number = 0): Promise<Uint8Array> {
    let lastErr: Error = new Error(`All CDN mirrors failed for ${relativePath}`);
    const ordered = this.pickOrderedMirrors(cdnUrls, seedIndex);
    const attempts = Math.min(5, ordered.length);
    for (let i = 0; i < attempts; i++) {
      const base = ordered[i];
      const fullUrl = `${base}${relativePath}`;
      try {
        return await this.httpGetBytes(fullUrl, 30000);
      } catch (err) {
        lastErr = err instanceof Error ? err : new Error(String(err));
        this.hostCooldownUntil.set(base, Date.now() + 60000);
        Logger.warn('SteamDepot', `CDN mirror ${i + 1}/${attempts} cooldown 60s (${base}): ${lastErr.message}`);
      }
    }
    throw lastErr;
  }

  private selectTargetDepots(depots: SteamDepotInfo[]): SteamDepotInfo[] {
    const filtered: SteamDepotInfo[] = [];
    const preferredLangs: string[] = ['', 'schinese', 'tchinese', 'japanese', 'english'];
    for (let i = 0; i < depots.length; i++) {
      const d = depots[i];
      const os = d.osList.toLowerCase();
      if (os.length > 0 && !os.includes('windows')) {
        continue;
      }
      const lang = d.language.toLowerCase();
      if (lang.length > 0 && !preferredLangs.includes(lang)) {
        continue;
      }
      filtered.push(d);
    }
    return filtered;
  }

  // Full end-to-end download of a Steam game onto the HarmonyOS phone sandbox
  async downloadGameToPhone(
    session: SteamSession,
    appId: number,
    gameName: string,
    onProgress: DownloadProgressCallback
  ): Promise<DownloadTask> {
    const finalDir = this.getGameDir(appId);
    const targetDir = finalDir+'.incoming';

    const task: DownloadTask = {
      taskId: `dl_${appId}_${Date.now()}`,
      appId: appId,
      gameName: gameName,
      depotId: 0,
      manifestGid: '',
      status: 'fetching_manifest',
      totalBytes: 0,
      downloadedBytes: 0,
      totalChunks: 0,
      completedChunks: 0,
      speedBytesPerSec: 0,
      targetDir: targetDir,
      errorMessage: '',
      startedAt: Date.now()
    };
    this.pausedTasks.delete(task.taskId);
    onProgress(task);

    if (session.isDemoMode || this.activeApps.has(appId) || !Number.isSafeInteger(appId) || appId<=0) {
      task.status='failed';
      task.errorMessage=session.isDemoMode?'体验账号不能下载 Steam 游戏':'无效或重复的下载任务';
      onProgress(task);
      return task;
    }
    this.activeApps.add(appId);
    try {
      const receipt = new Map<string, ReceiptFile>();
      const cm = SteamCmClient.getInstance();
      if (!cm.isLoggedOn()) {
        await cm.connectAndLogon(session);
      }

      // Step 1: Request PICS Access Token first (required for paid/protected Steam apps)
      let accessToken = 0n;
      try {
        const tokenMap = await cm.requestPicsAccessTokens([appId]);
        const foundToken = tokenMap.get(appId);
        if (foundToken !== undefined) {
          accessToken = foundToken;
        }
      } catch (tokErr) {
        Logger.warn('SteamDepot', `PICS access token request skipped: ${String(tokErr)}`);
      }

      // Step 2: Fetch PICSProductInfo with access_token
      const appInfos = await cm.requestAppInfo([appId], accessToken);
      if (appInfos.length === 0 || appInfos[0].vdfText.length === 0) {
        throw new Error(`未获取到 AppID ${appId} 的 Steam PICS 信息（请确认账号已拥有此游戏且网络正常）`);
      }
      const allDepots = this.extractDepotsFromAppInfo(appId, appInfos[0].vdfText);
      const depots = this.selectTargetDepots(allDepots);
      if (depots.length === 0) {
        throw new Error(`AppID ${appId} 未发现公开可下载的 Steam Depot`);
      }

      const revision = depots.map((d: SteamDepotInfo) => d.depotId+'-'+d.manifestGid).join(',');
      const revisionFile = targetDir+'/.harmonygal_revision';
      if (FileUtils.exists(targetDir) && (!FileUtils.exists(revisionFile) || FileUtils.readText(revisionFile)!==revision)) {
        FileUtils.deleteRecursive(targetDir);
      }
      FileUtils.ensureDir(targetDir);
      FileUtils.writeTextAtomic(revisionFile,revision);
      // Persist raw appinfo VDF inside game directory for UFS cloud rule extraction
      FileUtils.writeTextAtomic(`${targetDir}/.harmonygal_appinfo.vdf`, appInfos[0].vdfText);

      const cdnUrls = await this.resolveCdnBaseUrls();
      const concurrency = OsCompat.detect().maxRecommendedChunkConcurrency;
      Logger.info('SteamDepot', `Downloading ${depots.length} depot(s) via ${cdnUrls[0]} (mirrors=${cdnUrls.length}, concurrency=${concurrency})`);

      let downloadedDepotsCount = 0;
      for (let dIdx = 0; dIdx < depots.length; dIdx++) {
        const depot = depots[dIdx];
        task.depotId = depot.depotId;
        task.manifestGid = depot.manifestGid;
        onProgress(task);

        let keyResp = await cm.requestDepotDecryptionKey(depot.depotId, appId);
        if ((keyResp.eresult !== 1 || keyResp.depotKey.length !== 32) && depot.dlcAppId !== undefined) {
          keyResp = await cm.requestDepotDecryptionKey(depot.depotId, depot.dlcAppId);
        }
        if ((keyResp.eresult !== 1 || keyResp.depotKey.length !== 32) && depot.sharedFromAppId !== undefined) {
          keyResp = await cm.requestDepotDecryptionKey(depot.depotId, depot.sharedFromAppId);
        }
        if (keyResp.eresult !== 1 || keyResp.depotKey.length !== 32) {
          throw new Error('缺少 Depot '+depot.depotId+' 授权，未发布不完整安装');
        }
        const depotKeyBuf = keyResp.depotKey.buffer.slice(
          keyResp.depotKey.byteOffset,
          keyResp.depotKey.byteOffset + keyResp.depotKey.byteLength
        );

        const reqCode = await this.fetchManifestRequestCode(session, appId, depot.depotId, depot.manifestGid);
        const manifestRelPath = reqCode !== '0'
          ? `/depot/${depot.depotId}/manifest/${depot.manifestGid}/5/${reqCode}`
          : `/depot/${depot.depotId}/manifest/${depot.manifestGid}/5`;

        const rawManifestBytes = await this.httpGetBytesWithFailover(cdnUrls, manifestRelPath);
        // Steam CDN wraps manifest binary inside a ZIP container; native layer unpacks it cleanly
        const manifestPayloadBuf = galEngine.unpackSteamManifestContainer(
          rawManifestBytes.buffer.slice(rawManifestBytes.byteOffset, rawManifestBytes.byteOffset + rawManifestBytes.byteLength)
        );
        // Cache decrypted manifest payload locally for instant in-place Verify/Repair later
        FileUtils.writeBytesAtomic(`${targetDir}/.harmonygal_manifest_${depot.depotId}.bin`, new Uint8Array(manifestPayloadBuf));

        const manifest: DepotManifest = SteamManifestParser.parse(
          new Uint8Array(manifestPayloadBuf),
          (encNameBytes: Uint8Array): Uint8Array => {
            const plainBuf = galEngine.decryptSteamChunk(
              encNameBytes.buffer.slice(encNameBytes.byteOffset, encNameBytes.byteOffset + encNameBytes.byteLength),
              depotKeyBuf
            );
            return new Uint8Array(plainBuf);
          }
        );

        const entries = validateDepot(manifest,depot.depotId,depot.manifestGid);
        for (let j=0;j<entries.length;j++) receipt.set(entries[j].name,entries[j]);
        task.status = 'downloading';
        task.totalBytes += manifest.totalUncompressedSize;
        for (let fi = 0; fi < manifest.files.length; fi++) {
          task.totalChunks += manifest.files[fi].chunks.length;
        }
        onProgress(task);

        await this.downloadManifestFiles(task, cdnUrls, depot.depotId, depotKeyBuf, manifest, onProgress);
        downloadedDepotsCount++;
        if (this.pausedTasks.has(task.taskId)) {
          task.status = 'paused';
          onProgress(task);
          return task;
        }
      }

      if (downloadedDepotsCount!==depots.length || receipt.size===0) throw new Error('没有完整的游戏文件');
      FileUtils.writeTextAtomic(targetDir+'/.harmonygal_receipt.json',JSON.stringify(Array.from(receipt.values())));
      const backup=finalDir+'.previous-'+Date.now();
      const replacing=FileUtils.exists(finalDir);
      if (replacing) FileUtils.renameFile(finalDir,backup);
      try { FileUtils.renameFile(targetDir,finalDir); }
      catch (err) {
        if (replacing) FileUtils.renameFile(backup,finalDir);
        throw new Error('无法提交安装目录');
      }
      task.targetDir=finalDir;
      task.status = 'completed';
      onProgress(task);
      Logger.info('SteamDepot', `Completed download of AppID ${appId} into ${targetDir}`);
      return task;
    } catch (err) {
      task.status = 'failed';
      task.errorMessage = Logger.formatError(err);
      onProgress(task);
      Logger.error('SteamDepot', `Download failed for ${appId}: ${task.errorMessage}`);
      return task;
    } finally { this.activeApps.delete(appId); }
  }

  private loadResumeSet(targetDir: string, depotId: number, manifestGid: string): Set<string> {
    const ckPath = `${targetDir}/.harmonygal_resume_${depotId}.json`;
    const set = new Set<string>();
    if (!FileUtils.exists(ckPath)) {
      return set;
    }
    try {
      const data = JSON.parse(FileUtils.readText(ckPath)) as ResumeCheckpointData;
      if (data.manifestGid === manifestGid && data.completedFiles !== undefined) {
        for (let i = 0; i < data.completedFiles.length; i++) {
          set.add(data.completedFiles[i]);
        }
      }
    } catch (_e) {
      // ignore corrupted checkpoint
    }
    return set;
  }

  private saveResumeSet(targetDir: string, appId: number, depotId: number, manifestGid: string, set: Set<string>): void {
    const ckPath = `${targetDir}/.harmonygal_resume_${depotId}.json`;
    const payload: ResumeCheckpointData = {
      appId: appId,
      depotId: depotId,
      manifestGid: manifestGid,
      completedFiles: Array.from(set),
      updatedAt: Date.now()
    };
    try {
      FileUtils.writeTextAtomic(ckPath, JSON.stringify(payload));
    } catch (_e) {
      // non-fatal
    }
  }

  private async fetchAndDecodeChunkWithRetry(
    cdnUrls: string[],
    depotId: number,
    depotKeyBuf: ArrayBuffer,
    chunk: ManifestChunk,
    filename: string,
    seedIndex: number
  ): Promise<Uint8Array> {
    const chunkRelPath = `/depot/${depotId}/chunk/${chunk.chunkSha1Hex}`;
    let lastErr: Error = new Error(`Chunk ${chunk.chunkSha1Hex} failed`);
    for (let attempt = 0; attempt < 5; attempt++) {
      try {
        const encryptedChunk = await this.httpGetBytesWithFailover(cdnUrls, chunkRelPath, seedIndex + attempt);
        const plainBuf = galEngine.decryptAndDecompressSteamChunk(
          encryptedChunk.buffer.slice(encryptedChunk.byteOffset, encryptedChunk.byteOffset + encryptedChunk.byteLength),
          depotKeyBuf,
          chunk.uncompressedSize
        );
        const plainBytes = new Uint8Array(plainBuf);
        if (plainBytes.length !== chunk.uncompressedSize) {
          throw new Error(`Unexpected chunk size ${chunk.chunkSha1Hex}`);
        }
        // Verify Steam's 0-seeded Adler32 checksum to instantly catch corrupted CDN edge responses
        if (chunk.checksumAdler32 !== 0 && plainBytes.length > 0) {
          const actualAdler = galEngine.computeSteamAdler32(plainBuf) >>> 0;
          const expectedAdler = chunk.checksumAdler32 >>> 0;
          if (actualAdler !== expectedAdler) {
            throw new Error(`Adler32 mismatch on ${filename} chunk ${chunk.chunkSha1Hex}: expected ${expectedAdler}, got ${actualAdler}`);
          }
        }
        return plainBytes;
      } catch (err) {
        lastErr = err instanceof Error ? err : new Error(String(err));
        Logger.warn('SteamDepot', `Chunk retry ${attempt + 1}/5 (${filename}): ${lastErr.message}`);
      }
    }
    throw lastErr;
  }

  private async downloadManifestFiles(
    task: DownloadTask,
    cdnUrls: string[],
    depotId: number,
    depotKeyBuf: ArrayBuffer,
    manifest: DepotManifest,
    onProgress: DownloadProgressCallback
  ): Promise<void> {
    const startMs = Date.now();
    const batchConcurrency = Math.max(2, Math.min(4, OsCompat.detect().maxRecommendedChunkConcurrency));
    const completedSet = this.loadResumeSet(task.targetDir, depotId, manifest.manifestGid);

    for (let fIdx = 0; fIdx < manifest.files.length; fIdx++) {
      const entry: ManifestFileEntry = manifest.files[fIdx];
      if (this.pausedTasks.has(task.taskId)) {
        this.saveResumeSet(task.targetDir, task.appId, depotId, manifest.manifestGid, completedSet);
        return;
      }
      // Flag 64 = Directory entry
      if ((entry.flags & 64) !== 0) {
        FileUtils.ensureDir(`${task.targetDir}/${entry.filename}`);
        continue;
      }
      const destPath = `${task.targetDir}/${entry.filename}`;
      // Full SHA-1 resume check if file exists from a prior partial session
      if (FileUtils.exists(destPath) && entry.fileSha1Hex.length === 40 && FileUtils.safeFileSize(destPath) === entry.size) {
        const existingSha1 = await FileUtils.computeFileSha1Hex(destPath);
        if (existingSha1.toLowerCase() === entry.fileSha1Hex.toLowerCase()) {
          completedSet.add(entry.filename);
          task.downloadedBytes += entry.size;
          task.completedChunks += entry.chunks.length;
          onProgress(task);
          continue;
        }
      }

      // Stream chunks directly to temp file on disk in bounded concurrent batches (zero mobile OOM!)
      const tmpPath = `${destPath}.dlpart`;
      const outFile = FileUtils.openRandomWriteFile(tmpPath);
      try {
        for (let cIdx = 0; cIdx < entry.chunks.length; cIdx += batchConcurrency) {
          if (this.pausedTasks.has(task.taskId)) {
            this.saveResumeSet(task.targetDir, task.appId, depotId, manifest.manifestGid, completedSet);
            return;
          }
          const batchEnd = Math.min(entry.chunks.length, cIdx + batchConcurrency);
          const promises: Promise<Uint8Array>[] = [];
          for (let b = cIdx; b < batchEnd; b++) {
            promises.push(
              this.fetchAndDecodeChunkWithRetry(cdnUrls, depotId, depotKeyBuf, entry.chunks[b], entry.filename, b)
            );
          }
          const decodedBatch = await Promise.all(promises);
          for (let b = 0; b < decodedBatch.length; b++) {
            const chunk = entry.chunks[cIdx + b];
            const plainBytes = decodedBatch[b];
            FileUtils.writeChunkAtOffset(outFile, chunk.offset, plainBytes);
            task.completedChunks++;
            task.downloadedBytes += plainBytes.length;
          }
          const elapsedSec = Math.max(0.1, (Date.now() - startMs) / 1000);
          task.speedBytesPerSec = Math.floor(task.downloadedBytes / elapsedSec);
          onProgress(task);
        }
      } finally {
        FileUtils.closeFileQuietly(outFile);
      }

      // Streaming SHA-1 verification before atomic rename commit
      if (FileUtils.safeFileSize(tmpPath)!==entry.size) throw new Error('文件长度错误 '+entry.filename);
      if (entry.fileSha1Hex.length === 40) {
        const actualSha1 = await FileUtils.computeFileSha1Hex(tmpPath);
        if (actualSha1.toLowerCase() !== entry.fileSha1Hex.toLowerCase()) {
          FileUtils.deleteRecursive(tmpPath);
          throw new Error(
            `SHA-1 mismatch on ${entry.filename}: expected ${entry.fileSha1Hex}, got ${actualSha1}`
          );
        }
      }
      FileUtils.renameFile(tmpPath, destPath);
      completedSet.add(entry.filename);
      if (completedSet.size % 10 === 0) {
        this.saveResumeSet(task.targetDir, task.appId, depotId, manifest.manifestGid, completedSet);
      }
    }
    this.saveResumeSet(task.targetDir, task.appId, depotId, manifest.manifestGid, completedSet);
  }

  // In-place integrity verifier for downloaded Steam games (modeled on Steam & StS2 Launcher)
  async verifyInstalledGame(appId: number): Promise<VerifyGameResult> {
    const targetDir = this.getGameDir(appId);
    const record=targetDir+'/.harmonygal_receipt.json';
    if (!FileUtils.exists(record)) throw new Error('没有 Steam 校验清单，不能确认完整性');
    const files=JSON.parse(FileUtils.readText(record)) as ReceiptFile[];
    if (!files.length) throw new Error('安装清单为空');
    let damaged=0;
    for (let i=0;i<files.length;i++) {
      const entry=files[i];
      const path=targetDir+'/'+entry.name;
      if (!safeDepotPath(entry.name) || FileUtils.safeFileSize(path)!==entry.size ||
        await FileUtils.computeFileSha1Hex(path)!==entry.sha) damaged++;
    }
    return { totalFiles:files.length, intactFiles:files.length-damaged, damagedOrMissingFiles:damaged,
      summary:damaged ? '缺失或损坏 '+damaged+' 个文件，请重新下载' : files.length+' 个文件的长度及 SHA-1 均匹配' };
  }
}
