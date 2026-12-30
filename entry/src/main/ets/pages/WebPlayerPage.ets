import { MvChange, MvSave } from '../runtime/MvSave';
import { FileUtils } from '../common/FileUtils';
import { SteamAuthService } from '../steam/SteamAuthService';
import { SteamCloudSyncService } from '../steam/SteamCloudSyncService';
// Fullscreen ArkWeb Runtime Page for TyranoBuilder, RPG Maker MV/MZ, WebGAL & HTML5 Steam Galgames

import { promptAction, router, window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { SteamGame } from '../model/SteamModels';
import { WebRuntimeBridge } from '../runtime/WebRuntimeBridge';
import { WebPackages, WebBook } from '../runtime/WebPackages';


interface WebPlayerParams {
  packageId?: string;
  gameJson?: string;
  entryFile?: string;
}

@Entry
@Component
struct WebPlayerPage {
  private webController: webview.WebviewController = new webview.WebviewController();
  private bridge: WebRuntimeBridge | null = null;

  @State game: SteamGame | null = null;
  @State launchUrl: string | Resource = 'about:blank';
  @State toolbarExpanded: boolean = true;
  @State isLandscape: boolean = true;

  @State problem: string = '';
  private builtin: boolean = false;

  @State mvAvailable: boolean = false;
  @State copying: boolean = false;
  private playerAccount: string = '';

  private async stageMv(): Promise<void> {
    const game=this.game;
    const session=SteamAuthService.getInstance().getSession();
    if (!game || !this.mvAvailable || !session || session.isDemoMode || this.copying ||
      session.steamId64!==this.playerAccount) return;
    this.copying=true;
    try {
      const sync=SteamCloudSyncService.getInstance();
      const plan=await sync.planSync(session,game.appId,game.ufsRules);
      const changes=await MvSave.collect(plan,async(key:string):Promise<string>=>{
        return this.webController.runJavaScript(`(() => {
          const s=localStorage.getItem('${key}');
          if (!s) return '';
          if (s.length>2097152 || typeof LZString==='undefined') return 'invalid';
          try {
            const state=JSON.parse(LZString.decompressFromBase64(s));
            return state && state.system && state.map && state.party ? s : 'invalid';
          } catch (_) { return 'invalid'; }
        })()`);
      });
      const names=changes.map((c:MvChange)=>c.target.relativePath).join('\n');
      const decision=await promptAction.showDialog({
        title:'用本机进度替换这些槽位的本地副本？',
        message:game.zhName+' · AppID '+game.appId+'\n'+names+'\n将先备份。确认后请在云存档页核对并手动同步。仅适用原版 MV，不支持自定义存档插件。',
        buttons:[{text:'取消',color:'#777777'},{text:'备份并导入',color:'#335AE8'}]
      });
      if (decision.index!==1) return;
      await sync.stageMvCopies(session,plan,changes);
      router.pushUrl({url:'pages/CloudSyncPage',params:{gameJson:JSON.stringify(game)}});
    } catch (err) {
      promptAction.showToast({message:(err as Error).message || '未导入，原网页存档仍然保留'});
    } finally { this.copying=false; }
  }

  aboutToAppear(): void {
    this.setOrientation(true);
    try {
      const params = router.getParams() as WebPlayerParams;
      if (params.packageId !== undefined) {
        const base = (getContext(this) as common.UIAbilityContext).filesDir+'/webgames';
        const book = WebPackages.catalog(base).find((b: WebBook) => b.digest === params.packageId);
        if (book===undefined) throw new Error('游戏包不完整');
        this.bridge = new WebRuntimeBridge(0,base+'/'+book.digest+'/web','',[],null,(_m:string)=>{});
        this.launchUrl = this.bridge.configure('https://g'+book.digest.substring(0,40)+'.harmonygal.invalid',book.entry);
        this.toolbarExpanded=false;
        return;
      }
      if (!params.gameJson) throw new Error('缺少安装信息');
      const game = JSON.parse(params.gameJson) as SteamGame;
      this.game=game;
      this.builtin=game.appId===9999002 && game.installPath==='rawfile://sample_vn/9999002';
      const root = (getContext(this) as common.UIAbilityContext).filesDir;
      if (!this.builtin && (game.installPath!==root+'/games/'+game.appId || !Number.isSafeInteger(game.appId))) {
        throw new Error('安装目录不正确');
      }
      this.bridge = new WebRuntimeBridge(game.appId,game.installPath,
        game.ufsRules.length>0 ? game.ufsRules[0].root : 'GameInstall',game.ufsRules,null,
        (msg: string) => { promptAction.showToast({message:msg}); });
      if (this.builtin) this.launchUrl=$rawfile('sample_vn/9999002/index.html');
      else {
        const session=SteamAuthService.getInstance().getSession();
        const entry=params.entryFile || 'index.html';
        this.playerAccount=session && !session.isDemoMode?session.steamId64:'guest';
        const dir=game.installPath+'/'+entry.substring(0,entry.lastIndexOf('/')+1);
        this.mvAvailable=this.playerAccount!=='guest' && game.engineType==='rpgmaker' &&
          FileUtils.exists(dir+'js/rpg_core.js') && FileUtils.exists(game.installPath+'/.harmonygal_receipt.json');
        this.launchUrl=this.bridge.configure('https://steam-'+game.appId+'-'+this.playerAccount+'.harmonygal.invalid',entry);
      }
    } catch (err) { this.problem=(err as Error).message || '游戏入口不可用'; }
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

  build() {
    Stack({ alignContent: Alignment.TopEnd }) {
      if (this.problem.length > 0) {
        Column({space:18}) {
          Text(this.problem).fontColor('#FFFFFF')
          Button('返回游戏库').onClick(()=>router.back())
        }.width('100%').height('100%').justifyContent(FlexAlign.Center)
      } else {
      Web({ src: this.launchUrl, controller: this.webController })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .fileAccess(false)
        .onRenderExited(() => { this.problem='网页渲染进程退出，请返回后从最近一次存档继续。'; })
        .onErrorReceive((event) => {
          if (event && event.request.isMainFrame()) this.problem='未能读取本地游戏入口，请检查安装包。';
        })
        .mediaPlayGestureAccess(false)
        .onControllerAttached(() => {
          if (this.builtin && this.bridge !== null) {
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
          if (this.mvAvailable) {
            Button('导入 MV 进度').fontSize(11).height(30).enabled(!this.copying).onClick(()=>this.stageMv())
          }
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
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0F111A')
  }
}
