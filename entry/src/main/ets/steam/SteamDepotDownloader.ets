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
  ManifestFileEntry,
  SteamDepotInfo,
  SteamSession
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

export type DownloadProgressCallback = (task: DownloadTask) => void;

export class SteamDepotDownloader {
  private static instance: SteamDepotDownloader | null = null;
  private sandboxFilesDir: string = '';
  private pausedTasks: Set<string> = new Set<string>();

  static getInstance(): SteamDepotDownloader {
    if (SteamDepotDownloader.instance === null) {
      SteamDepotDownloader.instance = new SteamDepotDownloader();
    }
    return SteamDepotDownloader.instance;
  }

  setSandboxDir(filesDir: string): void {
    this.sandboxFilesDir = filesDir;
  }

  getGameDir(appId: number): string {
    return `${this.sandboxFilesDir}/games/${appId}`;
  }

  pauseTask(taskId: string): void {
    this.pausedTasks.add(taskId);
  }

  async resolveCdnBaseUrls(): Promise<string[]> {
    const req = http.createHttp();
    const urls: string[] = [];
    try {
      const url = `${SteamEndpoints.CONTENT_SERVERS}?cell_id=0&max_servers=12`;
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 10000,
        readTimeout: 10000
      });
      const parsed: ContentServersResponse = JSON.parse(resp.result as string) as ContentServersResponse;
      const servers = parsed.response?.servers ?? [];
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
      // Fallback below
    } finally {
      req.destroy();
    }
    if (!urls.includes(SteamEndpoints.CDN_FALLBACK_HOST)) {
      urls.push(SteamEndpoints.CDN_FALLBACK_HOST);
    }
    urls.push('https://fastly.cdn.steampipe.steamcontent.com');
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

  // Extract downloadable depots from PICSProductInfo VDF
  extractDepotsFromAppInfo(appId: number, vdfText: string): SteamDepotInfo[] {
    const root = VdfParser.parseText(vdfText);
    let depotsNode: VdfNode | null = root.getPath(['depots']);
    if (depotsNode === null) {
      depotsNode = root.getPath([String(appId), 'depots']);
    }
    const result: SteamDepotInfo[] = [];
    if (depotsNode === null) {
      return result;
    }
    const children = depotsNode.childList();
    for (let i = 0; i < children.length; i++) {
      const child = children[i];
      const depotId = parseInt(child.key, 10);
      if (isNaN(depotId) || depotId <= 0) {
        continue;
      }
      const pubManifest = child.getPath(['manifests', 'public']);
      let gid = '';
      if (pubManifest !== null) {
        gid = pubManifest.stringValue !== null ? pubManifest.stringValue : pubManifest.getString('gid', '');
      }
      if (gid.length === 0) {
        continue;
      }
      const configNode = child.getChild('config');
      const osList = configNode !== null ? configNode.getString('oslist', 'windows') : 'windows';
      const lang = configNode !== null ? configNode.getString('language', '') : '';
      const maxSize = parseInt(child.getString('maxsize', '0'), 10);

      result.push({
        depotId: depotId,
        name: child.getString('name', `Depot ${depotId}`),
        osList: osList,
        manifestGid: gid,
        maxSizeBytes: isNaN(maxSize) ? 0 : maxSize,
        language: lang
      });
    }
    return result;
  }

  private async httpGetBytes(url: string): Promise<Uint8Array> {
    const req = http.createHttp();
    try {
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 15000,
        readTimeout: 45000
      });
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        throw new Error(`CDN HTTP ${resp.responseCode} for ${url}`);
      }
      return new Uint8Array(resp.result as ArrayBuffer);
    } finally {
      req.destroy();
    }
  }

  private async httpGetBytesWithFailover(cdnUrls: string[], relativePath: string): Promise<Uint8Array> {
    let lastErr: Error = new Error(`All CDN mirrors failed for ${relativePath}`);
    const attempts = Math.min(4, cdnUrls.length);
    for (let i = 0; i < attempts; i++) {
      const fullUrl = `${cdnUrls[i]}${relativePath}`;
      try {
        return await this.httpGetBytes(fullUrl);
      } catch (err) {
        lastErr = err instanceof Error ? err : new Error(String(err));
        Logger.warn('SteamDepot', `CDN mirror ${i + 1}/${attempts} failed (${fullUrl}): ${lastErr.message}`);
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
      if (os.length > 0 && !os.includes('windows') && !os.includes('linux')) {
        continue;
      }
      const lang = d.language.toLowerCase();
      if (lang.length > 0 && !preferredLangs.includes(lang)) {
        continue;
      }
      filtered.push(d);
    }
    return filtered.length > 0 ? filtered : depots;
  }

  // Full end-to-end download of a Steam game onto the HarmonyOS phone sandbox
  async downloadGameToPhone(
    session: SteamSession,
    appId: number,
    gameName: string,
    onProgress: DownloadProgressCallback
  ): Promise<DownloadTask> {
    const targetDir = `${this.sandboxFilesDir}/games/${appId}`;
    FileUtils.ensureDir(targetDir);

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

    // Demo Mode: stage a richly illustrated playable VN package into phone sandbox
    if (session.isDemoMode) {
      return this.stageDemoDownload(task, onProgress);
    }

    try {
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

        const keyResp = await cm.requestDepotDecryptionKey(depot.depotId, appId);
        if (keyResp.eresult !== 1 || keyResp.depotKey.length !== 32) {
          Logger.warn('SteamDepot', `Skip depot ${depot.depotId}: no decryption key (EResult=${keyResp.eresult})`);
          continue;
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

      if (downloadedDepotsCount === 0) {
        throw new Error(`当前 Steam 账号未获得 AppID ${appId} 的 Depot 解密密钥（请确认该游戏已购入当前账号库中，或点击下方离线测试包/PC伴侣同步）`);
      }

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
    }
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
    for (let fIdx = 0; fIdx < manifest.files.length; fIdx++) {
      const entry: ManifestFileEntry = manifest.files[fIdx];
      if (this.pausedTasks.has(task.taskId)) {
        return;
      }
      // Flag 64 = Directory entry
      if ((entry.flags & 64) !== 0) {
        FileUtils.ensureDir(`${task.targetDir}/${entry.filename}`);
        continue;
      }
      const destPath = `${task.targetDir}/${entry.filename}`;
      // Resume support: skip files already verified by exact streaming SHA-1
      if (FileUtils.exists(destPath) && entry.fileSha1Hex.length === 40) {
        const existingSha1 = await FileUtils.computeFileSha1Hex(destPath);
        if (existingSha1.toLowerCase() === entry.fileSha1Hex.toLowerCase()) {
          task.downloadedBytes += entry.size;
          task.completedChunks += entry.chunks.length;
          onProgress(task);
          continue;
        }
      }

      // Stream chunks directly to temp file on disk at chunk.offset (zero multi-GB RAM OOM!)
      const tmpPath = `${destPath}.dlpart`;
      const outFile = FileUtils.openRandomWriteFile(tmpPath);
      try {
        for (let cIdx = 0; cIdx < entry.chunks.length; cIdx++) {
          if (this.pausedTasks.has(task.taskId)) {
            return;
          }
          const chunk = entry.chunks[cIdx];
          const chunkRelPath = `/depot/${depotId}/chunk/${chunk.chunkSha1Hex}`;
          const encryptedChunk = await this.httpGetBytesWithFailover(cdnUrls, chunkRelPath);

          // Native C++ AES-256-CBC decrypt + ZIP/VZ-LZMA/Zlib decompress
          const plainBuf = galEngine.decryptAndDecompressSteamChunk(
            encryptedChunk.buffer.slice(encryptedChunk.byteOffset, encryptedChunk.byteOffset + encryptedChunk.byteLength),
            depotKeyBuf,
            chunk.uncompressedSize
          );
          const plainBytes = new Uint8Array(plainBuf);
          if (plainBytes.length === 0 && chunk.uncompressedSize > 0) {
            throw new Error(`Chunk decrypt/decompress empty: ${chunk.chunkSha1Hex} on ${entry.filename}`);
          }
          FileUtils.writeChunkAtOffset(outFile, chunk.offset, plainBytes);

          task.completedChunks++;
          task.downloadedBytes += plainBytes.length;
          const elapsedSec = Math.max(0.1, (Date.now() - startMs) / 1000);
          task.speedBytesPerSec = Math.floor(task.downloadedBytes / elapsedSec);
          onProgress(task);
        }
      } finally {
        FileUtils.closeFileQuietly(outFile);
      }

      // Streaming SHA-1 verification before atomic rename commit
      if (entry.fileSha1Hex.length === 40 && entry.size > 0) {
        const actualSha1 = await FileUtils.computeFileSha1Hex(tmpPath);
        if (actualSha1.toLowerCase() !== entry.fileSha1Hex.toLowerCase()) {
          FileUtils.deleteRecursive(tmpPath);
          throw new Error(
            `SHA-1 mismatch on ${entry.filename}: expected ${entry.fileSha1Hex}, got ${actualSha1}`
          );
        }
      }
      FileUtils.renameFile(tmpPath, destPath);
    }
  }

  // Stage an offline illustrated demo scenario for immediate sandbox verification
  async stageOfflineDemoPackage(
    appId: number,
    gameName: string,
    onProgress: DownloadProgressCallback
  ): Promise<DownloadTask> {
    const targetDir = `${this.sandboxFilesDir}/games/${appId}`;
    FileUtils.ensureDir(targetDir);
    const task: DownloadTask = {
      taskId: `demo_${appId}_${Date.now()}`,
      appId: appId,
      gameName: gameName,
      depotId: appId + 1,
      manifestGid: '8847291048271649201',
      status: 'downloading',
      totalBytes: 1024 * 640,
      downloadedBytes: 0,
      totalChunks: 8,
      completedChunks: 0,
      speedBytesPerSec: 0,
      targetDir: targetDir,
      errorMessage: '',
      startedAt: Date.now()
    };
    return this.stageDemoDownload(task, onProgress);
  }

  private async stageDemoDownload(
    task: DownloadTask,
    onProgress: DownloadProgressCallback
  ): Promise<DownloadTask> {
    task.depotId = task.appId + 1;
    task.manifestGid = '8847291048271649201';
    task.totalBytes = 1024 * 640;
    task.totalChunks = 8;
    task.status = 'downloading';
    onProgress(task);

    for (let i = 1; i <= 8; i++) {
      if (this.pausedTasks.has(task.taskId)) {
        task.status = 'paused';
        onProgress(task);
        return task;
      }
      await new Promise<void>((resolve) => setTimeout(resolve, 140));
      task.completedChunks = i;
      task.downloadedBytes = i * 81920;
      task.speedBytesPerSec = 520 * 1024;
      onProgress(task);
    }

    const isSenren = task.appId === 1144400 || task.gameName.includes('千恋');
    const heroBg = isSenren ? 'bg_shrine_autumn' : 'bg_sakura_evening';
    const heroSprite = isSenren ? 'chara_murasame' : 'chara_sora';
    const heroName = isSenren ? '丛雨 (Murasame)' : '苍井空音';

    // Write a rich multi-scene visual novel KAG3 script with real background CGs & character sprites
    const sampleKs = isSenren ? [
      '; HarmonyGalSteam 穗织风物体验章 · Kirikiri KAG3 / PSB 兼容脚本',
      `*start`,
      `[bg storage="${heroBg}"]`,
      `[bgm storage="bgm_shrine_autumn"]`,
      `[chara_show name="murasame" slot="center" storage="${heroSprite}"]`,
      `【${heroName}】「主人！傍晚的穗织神社红叶满山，朱红鸟居在夕阳下是不是格外漂亮呀？」[p]`,
      `[playse storage="se_chime"]`,
      `【${heroName}】「《${task.gameName}》完整 PC 级播放引擎已经启动：支持多轨 BGM/语音/音效、逐字打字机、震动闪光转场、16:9 原比例、CG 鉴赏与 12 槽位 Steam Cloud 云存档！」[p]`,
      `[quake]`,
      `【${heroName}】「只要从 Steam 下载或通过「📂 导入本地」拷贝 PC 版的 .xp3 / .scn(PSB) / .rpa / .nsa 档案，就能原生解包运行完整原版内容哦。」[p]`,
      `[choice text="前往石阶下的温泉旅馆庭院（体验双立绘高亮与 BGM 切换）" target="*branch_sakura"]`,
      `[choice text="登上山顶观星台（体验闪光转场与云存档测试）" target="*branch_night"]`,
      `[s]`,
      `*branch_sakura`,
      `[flash]`,
      `[set var="route" value="sakura_inn"]`,
      `[bg storage="bg_sakura_evening"]`,
      `[bgm storage="bgm_sakura_evening"]`,
      `[chara_hide_all]`,
      `[chara_show name="murasame" slot="left" storage="${heroSprite}"]`,
      `[chara_show name="sora" slot="right" storage="chara_sora"]`,
      `【${heroName}】「看呀，暮色樱花坂道的风景和 BGM 都切换过来啦！多角色同屏时，当前发言角色会自动高亮，另一位柔和压暗。」[p]`,
      `【苍井空音】「点击顶部“⚙ 设置”可实时调节打字机速度、BGM/CV/SE 音量和 16:9 原比例；上滑呼出回看，下滑隐藏 UI！」[p]`,
      `[jump target="*ending"]`,
      `*branch_night`,
      `[fadeout]`,
      `[set var="route" value="starlight_shrine"]`,
      `[bg storage="bg_starlight_night"]`,
      `[bgm storage="bgm_sakura_evening"]`,
      `[chara_hide_all]`,
      `[chara_show name="murasame" slot="center" storage="${heroSprite}"]`,
      `【${heroName}】「夜幕降临，满天繁星映照着山下的温泉街灯火……这段剧情分支已经记录进存档变量啦。」[p]`,
      `【${heroName}】「无论在 PC 还是鸿蒙手机上，都能随时读档无缝续玩哦！」[p]`,
      `[jump target="*ending"]`,
      `*ending`,
      `[unlock_achievement id="ACH_SENREN_DEMO"]`,
      `【系统】「《${task.gameName}》PC 级互动体验章节完结！你可以体验 12 槽位读档、CG 鉴赏或导入/下载完整原版游戏档案。」[p]`,
      `[end]`
    ].join('\n') : [
      '; HarmonyGalSteam Downloaded Demo Scenario',
      `*start`,
      `[bg storage="${heroBg}"]`,
      `[bgm storage="bgm_nostalgia"]`,
      `[chara_show name="sora" slot="center" storage="${heroSprite}"]`,
      `【${heroName}】「欢迎来到纯血鸿蒙手机端！《${task.gameName}》已成功载入本地沙盒。」[p]`,
      `[bg storage="bg_school_morning"]`,
      `【${heroName}】「现在已经切换到晨光教室 CG 场景。点击下方的存档按钮，进度会自动按 Steam UFS 目录规则保存并同步至 Steam Cloud。」[p]`,
      `[choice text="测试星空夜景与云存档分支" target="*branch_cloud"]`,
      `[choice text="查看多引擎自适应与双立绘展示" target="*branch_engine"]`,
      `[s]`,
      `*branch_cloud`,
      `[set var="route" value="cloud"]`,
      `[bg storage="bg_starlight_night"]`,
      `【${heroName}】「已记录分支变量 route=cloud！你随时可以在 PC 与鸿蒙手机之间无缝接力游玩。」[p]`,
      `[jump target="*ending"]`,
      `*branch_engine`,
      `[set var="route" value="engine"]`,
      `[bg storage="bg_shrine_autumn"]`,
      `[chara_show name="sora" slot="left" storage="chara_sora"]`,
      `[chara_show name="murasame" slot="right" storage="chara_murasame"]`,
      `【${heroName}】「本应用原生适配 Kirikiri(.xp3/.tlg)、Ren'Py(.rpa)、ONScripter(.nsa) 与 ArkWeb(Tyrano/RPGM/WebGAL)。」[p]`,
      `[jump target="*ending"]`,
      `*ending`,
      `[unlock_achievement id="ACH_TRUE_END"]`,
      `【系统】「体验章节结束！存档已准备同步至 Steam Cloud。」[p]`,
      `[end]`
    ].join('\n');

    FileUtils.writeTextAtomic(`${task.targetDir}/data/scenario/first.ks`, sampleKs);
    FileUtils.writeTextAtomic(
      `${task.targetDir}/manifest.json`,
      JSON.stringify({
        appId: task.appId,
        name: task.gameName,
        engine: 'kirikiri',
        downloadedAt: Date.now()
      })
    );

    task.status = 'completed';
    onProgress(task);
    return task;
  }
}
