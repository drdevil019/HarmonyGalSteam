// SteamPipe Depot Downloader for HarmonyOS NEXT
// Downloads Steam game depots directly into HarmonyOS phone sandbox with AES-256-CBC decryption,
// chunk decompression (via native libgalengine.so), SHA-1 verification, resume checkpoints, and Companion LAN fallback.

import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { http } from '@kit.NetworkKit';
import { SteamEndpoints } from '../common/Constants';
import { AtomicFileWriter, FileUtils } from '../common/FileUtils';
import { Logger } from '../common/Logger';
import { OsCompat } from '../common/OsCompat';
import { HexCodec } from '../common/ProtobufCodec';
import { VdfNode, VdfParser } from '../common/VdfParser';
import {
  DepotManifest,
  DownloadTask,
  ManifestChunk,
  ManifestFileEntry,
  SteamDepotInfo,
  SteamSession
} from '../model/SteamModels';
import { LocalInstall } from './LocalInstall';
import { SteamCmClient } from './SteamCmClient';
import { SteamManifestParser } from './SteamManifestParser';
import galEngine from 'libgalengine.so';

interface SteamContentServerItem {
  host: string;
  vhost: string;
  https_support: string;
  type: string;
  weighted_load: number;
}

interface ContentServersResponse {
  response?: {
    servers?: SteamContentServerItem[];
  };
}

interface ManifestCodeResponse {
  response?: {
    manifest_request_code?: string;
  };
}

export type DownloadProgressCallback = (task: DownloadTask) => void;

export class SteamDepotDownloader {
  private static instance: SteamDepotDownloader | null = null;
  private sandboxFilesDir: string = '';
  private activeApps: Set<number> = new Set<number>();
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

  pauseTask(taskId: string): void {
    this.pausedTasks.add(taskId);
  }

  async resolveCdnBaseUrl(): Promise<string> {
    const req = http.createHttp();
    try {
      const url = `${SteamEndpoints.CONTENT_SERVERS}?cell_id=0&max_servers=8`;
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
          const scheme = s.https_support === 'unavailable' ? 'http' : 'https';
          return `${scheme}://${s.vhost || s.host}`;
        }
      }
      return SteamEndpoints.CDN_FALLBACK_HOST;
    } catch (_err) {
      return SteamEndpoints.CDN_FALLBACK_HOST;
    } finally {
      req.destroy();
    }
  }

  async fetchManifestRequestCode(appId: number, depotId: number, manifestGid: string): Promise<string> {
    const req = http.createHttp();
    try {
      const url =
        `${SteamEndpoints.MANIFEST_REQUEST_CODE}?app_id=${appId}&depot_id=${depotId}` +
        `&manifest_id=${manifestGid}&app_branch=public`;
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 10000,
        readTimeout: 10000
      });
      const parsed: ManifestCodeResponse = JSON.parse(resp.result as string) as ManifestCodeResponse;
      return parsed.response?.manifest_request_code ?? '0';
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

  // Full end-to-end download of a Steam game onto the HarmonyOS phone sandbox
  async downloadGameToPhone(
    session: SteamSession,
    appId: number,
    gameName: string,
    onProgress: DownloadProgressCallback
  ): Promise<DownloadTask> {
    const targetDir = LocalInstall.directory(this.sandboxFilesDir, appId, session.isDemoMode);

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
    if (this.activeApps.has(appId)) {
      task.status = 'failed';
      task.errorMessage = '该游戏已有下载任务';
      onProgress(task);
      return task;
    }
    this.activeApps.add(appId);
    try {
      onProgress(task);
      if (session.isDemoMode) {
        LocalInstall.record(targetDir, false, 0);
        return await this.stageDemoDownload(task, onProgress);
      }

      const cm = SteamCmClient.getInstance();
      if (!cm.isLoggedOn()) {
        await cm.connectAndLogon(session);
      }

      const appInfos = await cm.requestAppInfo([appId]);
      if (appInfos.length === 0) {
        throw new Error(`No PICSProductInfo returned for AppID ${appId}`);
      }
      const depots = this.extractDepotsFromAppInfo(appId, appInfos[0].vdfText);
      if (depots.length === 0) {
        throw new Error(`No downloadable public depots found for AppID ${appId}`);
      }

      LocalInstall.record(targetDir, false, 0);
      // Persist raw appinfo VDF inside game directory for UFS cloud rule extraction
      FileUtils.writeTextAtomic(`${targetDir}/.harmonygal_appinfo.vdf`, appInfos[0].vdfText);

      const cdnBase = await this.resolveCdnBaseUrl();
      const concurrency = OsCompat.detect().maxRecommendedChunkConcurrency;
      Logger.info('SteamDepot', `Downloading ${depots.length} depot(s) via ${cdnBase} (concurrency=${concurrency})`);

      let skippedDepots = 0;
      for (let dIdx = 0; dIdx < depots.length; dIdx++) {
        const depot = depots[dIdx];
        task.depotId = depot.depotId;
        task.manifestGid = depot.manifestGid;
        onProgress(task);

        const keyResp = await cm.requestDepotDecryptionKey(depot.depotId, appId);
        if (keyResp.eresult !== 1 || keyResp.depotId !== depot.depotId || keyResp.depotKey.length !== 32) {
          skippedDepots++;
          Logger.warn('SteamDepot', `Skip depot ${depot.depotId}: no decryption key (EResult=${keyResp.eresult})`);
          continue;
        }
        const depotKeyBuf = keyResp.depotKey.buffer.slice(
          keyResp.depotKey.byteOffset,
          keyResp.depotKey.byteOffset + keyResp.depotKey.byteLength
        );

        const reqCode = await this.fetchManifestRequestCode(appId, depot.depotId, depot.manifestGid);
        const manifestUrl = reqCode !== '0'
          ? `${cdnBase}/depot/${depot.depotId}/manifest/${depot.manifestGid}/5/${reqCode}`
          : `${cdnBase}/depot/${depot.depotId}/manifest/${depot.manifestGid}/5`;

        const rawManifestBytes = await this.httpGetBytes(manifestUrl);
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

        if (manifest.depotId !== depot.depotId || manifest.manifestGid !== depot.manifestGid) {
          throw new Error('Returned manifest does not match the requested depot and version');
        }
        task.status = 'downloading';
        for (let fi = 0; fi < manifest.files.length; fi++) {
          task.totalBytes += manifest.files[fi].size;
          task.totalChunks += manifest.files[fi].chunks.length;
        }
        onProgress(task);

        await this.downloadManifestFiles(task, cdnBase, depot.depotId, depotKeyBuf, manifest, concurrency, onProgress);
        if (this.pausedTasks.has(task.taskId)) {
          task.status = 'paused';
          onProgress(task);
          return task;
        }
      }

      if (task.totalBytes === 0 || task.downloadedBytes !== task.totalBytes || skippedDepots > 0) {
        throw new Error(`下载不完整，跳过 ${skippedDepots} 个 Depot，已校验文件可在重试时复用`);
      }
      LocalInstall.record(targetDir, true, task.downloadedBytes);
      task.status = 'completed';
      onProgress(task);
      Logger.info('SteamDepot', `Completed download of AppID ${appId} into ${targetDir}`);
      return task;
    } catch (err) {
      task.status = 'failed';
      task.errorMessage = String(err);
      onProgress(task);
      Logger.error('SteamDepot', `Download failed for ${appId}: ${String(err)}`);
      return task;
    } finally {
      this.pausedTasks.delete(task.taskId);
      this.activeApps.delete(appId);
    }
  }

  private async fetchChunk(
    cdnBase: string, depotId: number, key: ArrayBuffer, chunk: ManifestChunk
  ): Promise<Uint8Array> {
    const encrypted = await this.httpGetBytes(`${cdnBase}/depot/${depotId}/chunk/${chunk.chunkSha1Hex}`);
    const plain = new Uint8Array(galEngine.decryptAndDecompressSteamChunk(
      encrypted.buffer, key, chunk.uncompressedSize
    ));
    if (plain.length !== chunk.uncompressedSize || (await FileUtils.computeSha1Hex(plain)) !== chunk.chunkSha1Hex) {
      throw new Error(`Invalid chunk at offset ${chunk.offset}`);
    }
    return plain;
  }

  private async downloadManifestFiles(
    task: DownloadTask,
    cdnBase: string,
    depotId: number,
    depotKeyBuf: ArrayBuffer,
    manifest: DepotManifest,
    concurrency: number,
    onProgress: DownloadProgressCallback
  ): Promise<void> {
    const startMs = Date.now();
    let received = 0;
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
      // Resume support: skip files already verified by exact SHA-1
      if (FileUtils.exists(destPath) && entry.fileSha1Hex.length === 40) {
        const existingSha1 = await FileUtils.computeFileSha1Hex(destPath);
        if (existingSha1.toLowerCase() === entry.fileSha1Hex.toLowerCase()) {
          task.downloadedBytes += entry.size;
          task.completedChunks += entry.chunks.length;
          onProgress(task);
          continue;
        }
      }

      const md = cryptoFramework.createMd('SHA1');
      const writer = new AtomicFileWriter(destPath);
      try {
        // A bounded batch keeps memory independent of total file size. Promise.all
        // preserves manifest order even when CDN responses arrive out of order.
        for (let start = 0; start < entry.chunks.length; start += concurrency) {
          if (this.pausedTasks.has(task.taskId)) return;
          const pending: Promise<Uint8Array>[] = [];
          const end = Math.min(start + concurrency, entry.chunks.length);
          for (let i = start; i < end; i++) {
            pending.push(this.fetchChunk(cdnBase, depotId, depotKeyBuf, entry.chunks[i]));
          }
          const blocks = await Promise.all(pending);
          for (let i = 0; i < blocks.length; i++) {
            if (this.pausedTasks.has(task.taskId)) return;
            const bytes = blocks[i];
            writer.append(bytes);
            await md.update({ data: bytes });
            received += bytes.length;
            task.downloadedBytes += bytes.length;
            task.completedChunks++;
            task.speedBytesPerSec = Math.floor(received * 1000 / Math.max(100, Date.now() - startMs));
            onProgress(task);
          }
        }
        const digest = await md.digest();
        if (HexCodec.encode(digest.data) !== entry.fileSha1Hex) {
          throw new Error(`File checksum mismatch: ${entry.filename}`);
        }
        if (this.pausedTasks.has(task.taskId)) return;
        writer.commit();
      } finally {
        writer.dispose();
      }
    }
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
      await new Promise<void>((resolve) => setTimeout(resolve, 180));
      task.completedChunks = i;
      task.downloadedBytes = i * 81920;
      task.speedBytesPerSec = 420 * 1024;
      onProgress(task);
    }

    if (this.pausedTasks.has(task.taskId)) {
      task.status = 'paused';
      onProgress(task);
      return task;
    }

    // Write a real playable KAG3 script into the phone sandbox directory so the game launches immediately!
    const sampleKs = [
      '; HarmonyGalSteam Downloaded Demo Scenario',
      `*start`,
      `[bg storage="bg_sakura_evening"]`,
      `[bgm storage="bgm_nostalgia"]`,
      `[chara_show name="rin" slot="center" storage="rin_smile"]`,
      `【凛】「欢迎来到纯血鸿蒙手机端！《${task.gameName}》已通过 Steam Depot 沙盒下载完成。」[p]`,
      `【凛】「点击下方的存档按钮，进度会自动按 Steam UFS 目录规则保存并同步至 Steam Cloud 哦。」[p]`,
      `[choice text="测试云存档同步分支" target="*branch_cloud"]`,
      `[choice text="查看多引擎自适应特性" target="*branch_engine"]`,
      `[s]`,
      `*branch_cloud`,
      `[set var="route" value="cloud"]`,
      `【凛】「已记录分支变量 route=cloud！你随时可以在 PC 与鸿蒙手机之间无缝接力游玩。」[p]`,
      `[jump target="*ending"]`,
      `*branch_engine`,
      `[set var="route" value="engine"]`,
      `【凛】「本应用原生适配 Kirikiri(.xp3)、Ren'Py(.rpa)、ONScripter(.nsa) 与 ArkWeb(Tyrano/RPGM/WebGAL)。」[p]`,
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

    LocalInstall.record(task.targetDir, true, task.downloadedBytes);
    task.status = 'completed';
    onProgress(task);
    return task;
  }
}
