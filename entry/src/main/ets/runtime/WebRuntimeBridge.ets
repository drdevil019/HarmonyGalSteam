// ArkWeb Virtual Local Host & JS Steam Cloud Bridge for HTML5 / Tyrano / RPGM / WebGAL Galgames

import { webview } from '@kit.ArkWeb';
import { FileUtils } from '../common/FileUtils';
import { Logger } from '../common/Logger';
import { SteamSession, UfsSaveRule } from '../model/SteamModels';
import { SaveBridgeManager } from './SaveBridgeManager';

import { fileIo } from '@kit.CoreFileKit';
import { safeAsset } from './WebPackages';

export class WebRuntimeBridge {
  private readonly appId: number;
  private readonly gameDir: string;
  private readonly ufsRoot: string;
  private readonly rules: UfsSaveRule[];
  private readonly session: SteamSession | null;
  private readonly onToast: (msg: string) => void;

  constructor(
    appId: number,
    gameDir: string,
    ufsRoot: string,
    rules: UfsSaveRule[],
    session: SteamSession | null,
    onToast: (msg: string) => void
  ) {
    this.appId = appId;
    this.gameDir = gameDir;
    this.ufsRoot = ufsRoot;
    this.rules = rules;
    this.session = session;
    this.onToast = onToast;
  }

  static guessMimeType(filePath: string): string {
    const lower = filePath.toLowerCase();
    if (lower.endsWith('.html') || lower.endsWith('.htm')) return 'text/html';
    if (lower.endsWith('.js') || lower.endsWith('.mjs')) return 'application/javascript';
    if (lower.endsWith('.css')) return 'text/css';
    if (lower.endsWith('.json')) return 'application/json';
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.svg')) return 'image/svg+xml';
    if (lower.endsWith('.ogg')) return 'audio/ogg';
    if (lower.endsWith('.mp3')) return 'audio/mpeg';
    if (lower.endsWith('.wav')) return 'audio/wav';
    if (lower.endsWith('.mp4')) return 'video/mp4';
    if (lower.endsWith('.webm')) return 'video/webm';
    if (lower.endsWith('.woff2')) return 'font/woff2';
    if (lower.endsWith('.wasm')) return 'application/wasm';
    if (lower.endsWith('.m4a')) return 'audio/mp4';
    if (lower.endsWith('.ttf')) return 'font/ttf';
    if (lower.endsWith('.avif')) return 'image/avif';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.txt') || lower.endsWith('.ks')) return 'text/plain';
    return 'application/octet-stream';
  }

  private origin: string = '';
  private launchRoot: string = '';

  configure(origin: string, entry: string): string {
    if (!safeAsset(entry) || !/^https:\/\/[a-z0-9-]+\.harmonygal\.invalid$/.test(origin)) {
      throw new Error('无效的本地游戏入口');
    }
    const offset = entry.lastIndexOf('/')+1;
    this.origin = origin+'/';
    this.launchRoot = this.gameDir+'/'+entry.substring(0,offset);
    if (!FileUtils.exists(this.gameDir+'/'+entry)) throw new Error('游戏入口缺失');
    return this.origin+encodeURIComponent(entry.substring(offset));
  }

  private missing(code: number): WebResourceResponse {
    const r = new WebResourceResponse();
    r.setResponseCode(code);
    r.setReasonMessage(code===404?'Not Found':'Forbidden');
    r.setResponseMimeType('text/plain');
    r.setResponseEncoding('utf-8');
    r.setResponseData('Local resource unavailable');
    r.setResponseIsReady(true);
    return r;
  }

  handleInterceptRequest(requestUrl: string): WebResourceResponse | null {
    if (!this.origin || requestUrl.startsWith('data:') || requestUrl.startsWith('blob:')) return null;
    if (!requestUrl.startsWith(this.origin)) return this.missing(403);
    try {
      const raw = requestUrl.substring(this.origin.length).split('?')[0].split('#')[0];
      let rel = "";
      try { rel = decodeURIComponent(raw || "index.html"); } catch (_) { return this.missing(403); }
      if (!safeAsset(rel) || rel.startsWith('.harmonygal_')) return this.missing(403);
      const path = this.launchRoot+rel;
      if (!FileUtils.exists(path) || !fileIo.statSync(path).isFile()) return this.missing(404);
      const r = new WebResourceResponse();
      const mime = WebRuntimeBridge.guessMimeType(path);
      r.setResponseCode(200);
      r.setReasonMessage('OK');
      r.setResponseMimeType(mime);
      if (mime.startsWith('text/') || mime==='application/javascript') r.setResponseEncoding('utf-8');
      r.setResponseHeader([
        {headerKey:'Content-Type',headerValue:mime},
        {headerKey:'Cache-Control',headerValue:'no-store'},
        {headerKey:'Content-Security-Policy',headerValue:"default-src 'self' data: blob:; script-src 'self' 'unsafe-inline' 'wasm-unsafe-eval' blob:; style-src 'self' 'unsafe-inline'; object-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'self'"}
      ]);
      // Web owns and closes an fd passed to setResponseData.
      const file = fileIo.openSync(path,fileIo.OpenMode.READ_ONLY);
      try { r.setResponseData(file.fd); }
      catch (_) { fileIo.closeSync(file); return this.missing(404); }
      r.setResponseIsReady(true);
      return r;
    } catch (_) { return this.missing(404); }
  }

  // Methods exposed to JS inside ArkWeb via controller.registerJavaScriptProxy(..., 'HarmonySteamBridge', ...)
  saveCloudSlot(slotKey: string, jsonPayload: string): boolean {
    try {
      SaveBridgeManager.getInstance().saveWebStoragePayload(this.appId, slotKey, jsonPayload, this.ufsRoot);
      SaveBridgeManager.getInstance().syncNowIfEnabled(this.session, this.appId, this.rules, true);
      this.onToast('已写入本地存档');
      return true;
    } catch (err) {
      Logger.error('WebRuntime', `saveCloudSlot failed: ${String(err)}`);
      return false;
    }
  }

  loadCloudSlot(slotKey: string): string {
    return SaveBridgeManager.getInstance().loadWebStoragePayload(this.appId, slotKey, this.ufsRoot);
  }

  unlockAchievement(achievementId: string): boolean {
    Logger.info('WebRuntime', `Web Galgame unlocked achievement ${achievementId} for AppID=${this.appId}`);
    this.onToast(`🏆 解锁 Steam 成就：${achievementId}`);
    return true;
  }

  getBridgeInfo(): string {
    return JSON.stringify({
      platform: 'HarmonyOS_NEXT',
      appId: this.appId,
      steamUser: this.session?.personaName ?? 'Guest',
      cloudSyncReady: this.session !== null
    });
  }

  registerOnController(controller: webview.WebviewController): void {
    controller.registerJavaScriptProxy(
      this,
      'HarmonySteamBridge',
      ['saveCloudSlot', 'loadCloudSlot', 'unlockAchievement', 'getBridgeInfo']
    );
  }
}
