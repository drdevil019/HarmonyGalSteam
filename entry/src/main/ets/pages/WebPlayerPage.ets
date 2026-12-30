// Fullscreen ArkWeb Runtime Page for TyranoBuilder, RPG Maker MV/MZ, WebGAL & HTML5 Steam Galgames

import { promptAction, router, window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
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
        }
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
          landscape ? window.Orientation.AUTO_ROTATION_LANDSCAPE : window.Orientation.PORTRAIT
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
    const cloud = SteamCloudSyncService.getInstance();
    const plan = await cloud.planSync(session, this.game.appId, this.game.ufsRules);
    const res = await cloud.executeSyncPlan(session, plan);
    promptAction.showToast({
      message: `云同步完成：↓${res.downloadedCount} ↑${res.uploadedCount}`
    });
  }

  build() {
    Stack({ alignContent: Alignment.TopEnd }) {
      Web({ src: this.launchUrl, controller: this.webController })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .fileAccess(true)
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

        Button(this.toolbarExpanded ? '收起' : '菜单')
          .height(30)
          .fontSize(11)
          .padding({ left: 10, right: 10 })
          .backgroundColor('#DD2B3352')
          .fontColor('#FFFFFF')
          .onClick(() => {
            this.toolbarExpanded = !this.toolbarExpanded;
          })
      }
      .margin({ top: 12, right: 20 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0F111A')
  }
}
