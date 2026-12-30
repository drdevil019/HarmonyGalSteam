// Fullscreen ArkWeb Runtime Page for TyranoBuilder, RPG Maker MV/MZ, WebGAL & HTML5 Steam Galgames

import { promptAction, router, window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { AppStorageKeys } from '../common/Constants';
import { RuntimePreferences } from '../model/GalgameModels';
import { SteamGame } from '../model/SteamModels';
import { VIRTUAL_GAME_ORIGIN, WebRuntimeBridge } from '../runtime/WebRuntimeBridge';
import { SteamAuthService } from '../steam/SteamAuthService';
import { SteamCloudSyncService } from '../steam/SteamCloudSyncService';

interface WebPlayerParams {
  gameJson?: string;
  entryFile?: string;
}

@Entry
@Component
struct WebPlayerPage {
  private webController: webview.WebviewController = new webview.WebviewController();
  private bridge: WebRuntimeBridge | null = null;

  @StorageLink(AppStorageKeys.RUNTIME_PREFS) prefs: RuntimePreferences | null = null;
  @State syncing: boolean = false;
  @State game: SteamGame | null = null;
  @State launchUrl: string | Resource = $rawfile('sample_vn/9999002/index.html');
  @State toolbarExpanded: boolean = true;
  @State isLandscape: boolean = true;

  aboutToAppear(): void {
    this.setOrientation(true);
    const params = router.getParams() as WebPlayerParams | undefined;
    if (params !== undefined && params.gameJson !== undefined) {
      this.game = JSON.parse(params.gameJson) as SteamGame;
      const entryFile = params.entryFile && params.entryFile.length > 0 ? params.entryFile : 'index.html';
      const ufsRoot = this.game.ufsRules.length > 0 ? this.game.ufsRules[0].root : 'GameInstall';

      this.bridge = new WebRuntimeBridge(
        this.game.appId,
        this.game.installPath,
        ufsRoot,
        this.game.ufsRules,
        SteamAuthService.getInstance().getSession(),
        (msg: string) => {
          promptAction.showToast({ message: msg });
        },
        this.game.cloudEnabled && (this.prefs?.autoCloudSyncOnSave ?? true)
      );

      if (this.game.installPath.startsWith('rawfile://') || this.game.appId === 9999002) {
        this.launchUrl = $rawfile('sample_vn/9999002/index.html');
      } else {
        this.launchUrl = `${VIRTUAL_GAME_ORIGIN}/${this.game.appId}/${entryFile}`;
      }
    }
  }

  aboutToDisappear(): void {
    this.setOrientation(false);
  }

  private setOrientation(landscape: boolean): void {
    this.isLandscape = landscape;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      window.getLastWindow(ctx).then((win: window.Window) => {
        win.setPreferredOrientation(
          landscape ? window.Orientation.AUTO_ROTATION_LANDSCAPE : window.Orientation.AUTO_ROTATION_UNSPECIFIED
        ).catch(() => {});
        win.setWindowSystemBarEnable(landscape ? [] : ['status', 'navigation']).catch(() => {});
      }).catch(() => {});
    } catch (_e) {
      // Ignore outside real ability
    }
  }

  private async triggerManualCloudSync(): Promise<void> {
    if (this.game === null) {
      return;
    }
    const session = SteamAuthService.getInstance().getSession();
    if (session === null) {
      promptAction.showToast({ message: '未登录 Steam 账号，仅本地保存' });
      return;
    }
    if (this.syncing) return;
    this.syncing = true;
    try {
      const cloud = SteamCloudSyncService.getInstance();
      const plan = await cloud.planSync(session, this.game.appId, this.game.ufsRules);
      const res = await cloud.executeSyncPlan(session, plan);
      if (res.conflictCount > 0) {
        promptAction.showToast({ message: '请先到云存档页处理冲突' });
      } else if (res.errors.length > 0) {
        promptAction.showToast({ message: `有 ${res.errors.length} 个文件同步失败` });
      } else {
        promptAction.showToast({ message: `同步完成：↓${res.downloadedCount} ↑${res.uploadedCount}` });
      }
    } catch (_err) {
      promptAction.showToast({ message: '同步失败，请在云存档页重新扫描' });
    } finally {
      this.syncing = false;
    }
  }

  build() {
    Stack({ alignContent: Alignment.TopEnd }) {
      Web({ src: this.launchUrl, controller: this.webController })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .fileAccess(false)
        .mediaPlayGestureAccess(false)
        .onControllerAttached(() => {
          if (this.bridge !== null) {
            this.bridge.registerOnController(this.webController);
          }
        })
        .onInterceptRequest((event) => {
          if (this.bridge !== null && event !== undefined) {
            return this.bridge.handleInterceptRequest(event.request.getRequestUrl());
          }
          return null;
        })
        .width('100%')
        .height('100%')

      // Collapsible HarmonyOS Floating Control Bar
      Row({ space: 6 }) {
        if (this.toolbarExpanded) {
          Button('☁ 同步存档')
            .height(30)
            .fontSize(11)
            .backgroundColor('#CC23A872')
            .fontColor('#FFFFFF')
            .enabled(!this.syncing)
            .onClick(() => this.triggerManualCloudSync())

          Button(this.isLandscape ? '竖屏' : '横屏')
            .height(30)
            .fontSize(11)
            .backgroundColor('#CC2B3352')
            .fontColor('#FFFFFF')
            .onClick(() => this.setOrientation(!this.isLandscape))

          Button('退出')
            .height(30)
            .fontSize(11)
            .backgroundColor('#CC5E243C')
            .fontColor('#FFFFFF')
            .onClick(() => router.back())
        }

        Button(this.toolbarExpanded ? '»' : '⚙')
          .height(30)
          .width(34)
          .fontSize(12)
          .backgroundColor('#CC181C2B')
          .fontColor('#FFFFFF')
          .onClick(() => {
            this.toolbarExpanded = !this.toolbarExpanded;
          })
      }
      .margin({ top: 10, right: 12 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0F111A')
  }
}
