// ArkWeb Virtual Local Host & JS Steam Cloud Bridge for HTML5 / Tyrano / RPGM / WebGAL Galgames

import { webview } from '@kit.ArkWeb';
import { SandboxPath } from '../common/SandboxPath';
import { FileUtils } from '../common/FileUtils';
import { Logger } from '../common/Logger';
import { SteamSession, UfsSaveRule } from '../model/SteamModels';
import { SaveBridgeManager } from './SaveBridgeManager';

export const VIRTUAL_GAME_ORIGIN: string = 'https://localgame.harmonygal';

export class WebRuntimeBridge {
  private readonly appId: number;
  private readonly gameDir: string;
  private readonly ufsRoot: string;
  private readonly rules: UfsSaveRule[];
  private readonly session: SteamSession | null;
  private readonly autoSync: boolean;
  private readonly onToast: (msg: string) => void;

  constructor(
    appId: number,
    gameDir: string,
    ufsRoot: string,
    rules: UfsSaveRule[],
    session: SteamSession | null,
    onToast: (msg: string) => void,
    autoSync: boolean = true
  ) {
    this.appId = appId;
    this.gameDir = gameDir;
    this.ufsRoot = ufsRoot;
    this.rules = rules;
    this.session = session;
    this.onToast = onToast;
    this.autoSync = autoSync;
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
    return 'application/octet-stream';
  }

  // Intercepts https://localgame.harmonygal/<appId>/<relPath> and serves directly from phone sandbox!
  handleInterceptRequest(requestUrl: string): WebResourceResponse | null {
    const prefix = `${VIRTUAL_GAME_ORIGIN}/${this.appId}/`;
    if (!requestUrl.startsWith(prefix)) {
      return null;
    }
    const resp = new WebResourceResponse();
    try {
      const relative = SandboxPath.webAsset(requestUrl.substring(prefix.length));
      const bytes = FileUtils.readBytes(`${this.gameDir}/${relative}`);
      resp.setResponseData(bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength));
      resp.setResponseMimeType(WebRuntimeBridge.guessMimeType(relative));
      resp.setResponseCode(200);
      resp.setReasonMessage('OK');
    } catch (_err) {
      // Never let a missing/invalid local URL fall through to a network request.
      resp.setResponseData('');
      resp.setResponseMimeType('text/plain');
      resp.setResponseCode(404);
      resp.setReasonMessage('Not Found');
    }
    resp.setResponseEncoding('utf-8');
    resp.setResponseIsReady(true);
    return resp;
  }

  // Methods exposed to JS inside ArkWeb via controller.registerJavaScriptProxy(..., 'HarmonySteamBridge', ...)
  saveCloudSlot(slotKey: string, jsonPayload: string): boolean {
    try {
      SaveBridgeManager.getInstance().saveWebStoragePayload(this.appId, slotKey, jsonPayload, this.ufsRoot, this.session);
      this.onToast('已保存到手机');
      if (this.autoSync && this.session !== null) {
        SaveBridgeManager.getInstance().syncNowIfEnabled(this.session, this.appId, this.rules, true)
          .then((ok: boolean) => {
            if (!ok) this.onToast('同步未完成，请在云存档页检查');
          });
      }
      return true;
    } catch (err) {
      Logger.error('WebRuntime', `saveCloudSlot failed: ${String(err)}`);
      return false;
    }
  }

  loadCloudSlot(slotKey: string): string {
    return SaveBridgeManager.getInstance().loadWebStoragePayload(this.appId, slotKey, this.ufsRoot, this.session);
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
