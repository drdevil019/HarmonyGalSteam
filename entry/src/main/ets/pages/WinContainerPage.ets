// Winlator / Wine-Style Windows Galgame Container & Interactive Desktop Stream Page
// Provides:
// 1. Virtual Windows Prefix (drive_c, Program Files, AppData/Roaming, Locale Emulator CP932/CP936)
// 2. Native C++17 PE32/PE32+ (.exe) Scanner & DLL Dependency Analyzer
// 3. Fullscreen Landscape Interactive Windows/Wine .exe Desktop Mode with Winlator-style Virtual PC Controls
//    (Touch-as-Mouse, Right-Click Menu, Ctrl Skip, Space Hide UI, Wheel-Up Backlog, Esc, Enter)

import { promptAction, router, window } from '@kit.ArkUI';
import { common, Want } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { AppStorageKeys } from '../common/Constants';
import { FileUtils } from '../common/FileUtils';
import { Logger } from '../common/Logger';
import { ExecMemProbeResult } from '../model/SteamModels';
import { DriveCSummary, PeInspectionResult, WineContainerConfig, WinePrefixManager } from '../runtime/WinePrefixManager';
import { SteamDepotDownloader } from '../steam/SteamDepotDownloader';
import galEngine from 'libgalengine.so';

interface WinContainerParams {
  appId?: number;
  gameName?: string;
  installPath?: string;
  autoLaunchDesktop?: boolean;
}

@Entry
@Component
struct WinContainerPage {
  private webController: webview.WebviewController = new webview.WebviewController();

  @StorageLink(AppStorageKeys.EXEC_MEM_PROBE) execProbe: ExecMemProbeResult | null = null;
  @State cfg: WineContainerConfig = WinePrefixManager.getInstance().getConfig();
  @State winVersion: string = 'Windows 10 (x64)';
  @State winLocale: string = 'ja_JP.CP932';
  @State winRes: string = '1280x720';
  @State hostUrlText: string = 'http://127.0.0.1:8765';
  @State summary: DriveCSummary = WinePrefixManager.getInstance().getSummary();
  @State scannedExes: PeInspectionResult[] = [];
  @State targetAppId: number = 0;
  @State targetGameName: string = '';
  @State targetInstallPath: string = '';
  @State desktopActive: boolean = false;
  @State desktopUrl: string = '';
  @State ctrlHold: boolean = false;
  @State statusMsg: string = '';

  aboutToAppear(): void {
    this.cfg = WinePrefixManager.getInstance().getConfig();
    this.winVersion = this.cfg.windowsVersion;
    this.winLocale = this.cfg.locale;
    this.winRes = this.cfg.resolution;
    this.hostUrlText = this.cfg.wineHostUrl;
    this.summary = WinePrefixManager.getInstance().getSummary();
    const params = router.getParams() as WinContainerParams | undefined;
    if (params !== undefined) {
      this.targetAppId = params.appId ?? 0;
      this.targetGameName = params.gameName ?? '';
      this.targetInstallPath = params.installPath ?? '';
    }
    this.scanAllWindowsExes();
    if (params !== undefined && params.autoLaunchDesktop) {
      this.launchWindowsDesktop();
    }
  }

  aboutToDisappear(): void {
    if (this.desktopActive) {
      this.setLandscape(false);
    }
  }

  private setLandscape(enable: boolean): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      window.getLastWindow(ctx).then((win: window.Window) => {
        win.setPreferredOrientation(
          enable ? window.Orientation.AUTO_ROTATION_LANDSCAPE : window.Orientation.PORTRAIT
        ).catch(() => {});
        win.setWindowSystemBarEnable(enable ? [] : ['status', 'navigation']).catch(() => {});
      }).catch(() => {});
    } catch (_e) {
      // ignore
    }
  }

  private scanAllWindowsExes(): void {
    const mgr = WinePrefixManager.getInstance();
    const found: PeInspectionResult[] = mgr.scanExecutables(mgr.getDriveCPath());
    if (this.targetInstallPath.length > 0 && !this.targetInstallPath.startsWith('rawfile://')) {
      const gameExes = mgr.scanExecutables(this.targetInstallPath);
      for (let i = 0; i < gameExes.length; i++) {
        found.push(gameExes[i]);
      }
    } else if (this.targetAppId > 0) {
      const dir = SteamDepotDownloader.getInstance().getGameDir(this.targetAppId);
      const gameExes = mgr.scanExecutables(dir);
      for (let i = 0; i < gameExes.length; i++) {
        found.push(gameExes[i]);
      }
    }
    this.scannedExes = found;
    this.summary = mgr.getSummary();
  }

  private saveContainerSettings(): void {
    this.cfg.windowsVersion = this.winVersion;
    this.cfg.locale = this.winLocale;
    this.cfg.resolution = this.winRes;
    this.cfg.wineHostUrl = this.hostUrlText.trim();
    WinePrefixManager.getInstance().saveConfig(this.cfg);
    this.statusMsg = `✅ 容器配置已写入 system.reg（${this.winVersion} · ${this.winLocale} · ${this.winRes}）`;
    promptAction.showToast({ message: 'Windows 容器配置已保存' });
  }

  private launchWindowsDesktop(): void {
    const host = this.hostUrlText.trim().replace(/\/+$/, '');
    if (host.length === 0) {
      promptAction.showToast({ message: '请先填写 Windows / Linux-Wine 宿主地址' });
      return;
    }
    this.cfg.windowsVersion = this.winVersion;
    this.cfg.locale = this.winLocale;
    this.cfg.resolution = this.winRes;
    this.cfg.wineHostUrl = host;
    WinePrefixManager.getInstance().saveConfig(this.cfg);
    const query = this.targetAppId > 0 ? `?appId=${this.targetAppId}&locale=${encodeURIComponent(this.winLocale)}` : `?locale=${encodeURIComponent(this.winLocale)}`;
    this.desktopUrl = `${host}/stream/view${query}`;
    this.desktopActive = true;
    this.setLandscape(true);
  }

  private runLiveExecMemProbe(): void {
    try {
      const parsed = JSON.parse(galEngine.probeExecMemCapability()) as ExecMemProbeResult;
      this.execProbe = parsed;
      AppStorage.setOrCreate(AppStorageKeys.EXEC_MEM_PROBE, parsed);
      this.statusMsg = parsed.summary;
    } catch (err) {
      this.statusMsg = `探针执行异常：${Logger.formatError(err)}`;
    }
  }

  private async launchInstalledWineHua(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const want: Want = {
        bundleName: 'app.hackeris.winehua',
        abilityName: 'EntryAbility'
      };
      await ctx.startAbility(want);
      this.statusMsg = '✅ 已唤起本机 WineHua (Box64+Wine) 容器！';
    } catch (_err) {
      this.statusMsg = 'ℹ 本机尚未安装 WineHua（app.hackeris.winehua）。可从 GitHub winehua/WineHua 侧载安装，或直接使用下方原生 Galgame 内核 / 容器桌面模式。';
      promptAction.showToast({ message: '未检测到本机 WineHua，可使用原生内核或容器桌面' });
    }
  }

  private tryLocalBox64Launch(exePath: string): void {
    if (this.execProbe !== null && !this.execProbe.anonExecExecuted) {
      this.statusMsg = `⚠ 当前鸿蒙手机内核拒绝匿名页 PROT_EXEC（errno=${this.execProbe.errnoRwToRx}），无法本地 JIT 执行 x86 .exe；请直接点击「立即游玩」走零 JIT 原生 Galgame 内核，或点击「▶ 启动容器桌面」。`;
      promptAction.showToast({ message: '当前内核禁用 JIT，请使用原生引擎或容器桌面' });
      return;
    }
    const rootfs = WinePrefixManager.getInstance().getRootfsPath();
    const box64So = `${rootfs}/libbox64.so`;
    const wineBin = `${rootfs}/wine/bin/wine64`;
    if (!FileUtils.exists(box64So) || !FileUtils.exists(wineBin)) {
      this.statusMsg = `ℹ 本机内核已支持 RW→RX！请将 ARM64 libbox64.so 与 musl wine 放入 ${rootfs} 后即可一键本机直跑 ${exePath}。`;
      promptAction.showToast({ message: '请先导入 ARM64 Box64+Wine 运行时包' });
      return;
    }
    const envLines = [
      `WINEPREFIX=${WinePrefixManager.getInstance().getPrefixRoot()}`,
      `LANG=${this.winLocale}`,
      `LC_ALL=${this.winLocale}`,
      'BOX64_NOBANNER=1',
      'BOX64_SAFEFLAGS=1'
    ].join('\n');
    const res = galEngine.launchBox64ForkChild(box64So, wineBin, exePath, envLines, WinePrefixManager.getInstance().getDriveCPath());
    this.statusMsg = `⚡ Box64 子进程返回：${res}`;
  }

  private exitWindowsDesktop(): void {
    this.desktopActive = false;
    this.ctrlHold = false;
    this.setLandscape(false);
  }

  private sendVirtualPcKey(keyName: string, action: string = 'tap'): void {
    try {
      this.webController.runJavaScript(
        `window.__harmonySendKey && window.__harmonySendKey(${JSON.stringify(keyName)}, ${JSON.stringify(action)});`
      ).catch(() => {});
    } catch (err) {
      Logger.warn('WinContainer', `sendVirtualPcKey failed: ${Logger.formatError(err)}`);
    }
  }

  build() {
    if (this.desktopActive) {
      // Fullscreen Landscape Winlator-Style Interactive Windows / Wine Desktop Viewport
      Stack({ alignContent: Alignment.Bottom }) {
        Web({ src: this.desktopUrl, controller: this.webController })
          .javaScriptAccess(true)
          .domStorageAccess(true)
          .mediaPlayGestureAccess(false)
          .width('100%')
          .height('100%')

        // Top-Left Exit & Container Status Pill
        Row({ space: 8 }) {
          Button('← 退出容器')
            .height(28)
            .fontSize(11)
            .backgroundColor('#CC181C2B')
            .fontColor('#FFFFFF')
            .onClick(() => this.exitWindowsDesktop())
          Text(`🖥 ${this.targetGameName || this.cfg.containerName} · ${this.cfg.locale}`)
            .fontSize(11)
            .fontColor('#DCE3FF')
            .backgroundColor('#AA121626')
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(8)
        }
        .position({ x: 14, y: 10 })

        // Bottom Winlator-Style Virtual PC Galgame Control Bar
        Row({ space: 8 }) {
          this.pcKeyBtn('🖱 右键菜单', false, () => this.sendVirtualPcKey('MOUSE_RIGHT', 'tap'))
          this.pcKeyBtn(this.ctrlHold ? 'Ctrl 快进 ●' : 'Ctrl 快进', this.ctrlHold, () => {
            this.ctrlHold = !this.ctrlHold;
            this.sendVirtualPcKey('CTRL', this.ctrlHold ? 'down' : 'up');
          })
          this.pcKeyBtn('Space 隐藏UI', false, () => this.sendVirtualPcKey('SPACE', 'tap'))
          this.pcKeyBtn('↑ 滚轮回看', false, () => this.sendVirtualPcKey('WHEEL_UP', 'tap'))
          this.pcKeyBtn('Enter', false, () => this.sendVirtualPcKey('ENTER', 'tap'))
          this.pcKeyBtn('Esc', false, () => this.sendVirtualPcKey('ESC', 'tap'))
        }
        .padding({ left: 12, right: 12, top: 6, bottom: 6 })
        .margin({ bottom: 10 })
        .backgroundColor('#CC101320')
        .borderRadius(12)
        .border({ width: 1, color: '#33FFFFFF' })
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#000000')
    } else {
      // Portrait Winlator-Style Container Manager Dashboard
      Column() {
        Row() {
          Button('← 返回')
            .height(34)
            .fontSize(12)
            .backgroundColor('#1E2338')
            .fontColor('#FFFFFF')
            .onClick(() => router.back())
          Text('🖥 Windows / Wine 兼容容器')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .margin({ left: 12 })
            .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 14, bottom: 10 })

        Scroll() {
          Column({ space: 14 }) {
            // Real-Device Hardware ExecMem / Box64 Capability Probe Card
            Column({ space: 6 }) {
              Row() {
                Text('🔬 本机硬件内核能力实测 (GameHub / WineHua 标准)')
                  .fontSize(13)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#2EE59D')
                  .layoutWeight(1)
                Button('重测')
                  .height(26)
                  .fontSize(11)
                  .backgroundColor('#252C48')
                  .fontColor('#FFFFFF')
                  .onClick(() => this.runLiveExecMemProbe())
              }
              .width('100%')

              if (this.execProbe !== null) {
                Text(`架构：${this.execProbe.arch} | 匿名 RWX：${this.execProbe.anonRwx ? '✅ 允许' : '❌ 拒绝(' + this.execProbe.errnoRwx + ')'} | RW→RX 执行：${this.execProbe.anonExecExecuted ? '✅ 通过' : '❌ 拒绝(' + this.execProbe.errnoRwToRx + ')'} | fork：${this.execProbe.forkSupported ? '✅' : '❌'}`)
                  .fontSize(11)
                  .fontColor(this.execProbe.anonExecExecuted ? '#2EE59D' : '#FFB703')
                Text(this.execProbe.summary)
                  .fontSize(11)
                  .lineHeight(17)
                  .fontColor('#C4CBE3')
              } else {
                Text('点击右侧「重测」实时探测当前纯血鸿蒙设备内核对匿名可执行内存与 fork 的支持状态。')
                  .fontSize(11)
                  .fontColor('#9AA3C2')
              }

              Row({ space: 8 }) {
                Button('🍷 唤起本机 WineHua')
                  .layoutWeight(1)
                  .height(34)
                  .fontSize(11)
                  .backgroundColor('#2B2654')
                  .fontColor('#E4DCFF')
                  .borderRadius(8)
                  .onClick(() => this.launchInstalledWineHua())
                Button('⚡ 探测本地 Box64')
                  .layoutWeight(1)
                  .height(34)
                  .fontSize(11)
                  .backgroundColor('#1E3A3A')
                  .fontColor('#9EF0D0')
                  .borderRadius(8)
                  .onClick(() => this.tryLocalBox64Launch(this.scannedExes.length > 0 ? this.scannedExes[0].exePath : 'explorer.exe'))
              }
              .width('100%')
              .margin({ top: 4 })
            }
            .width('100%')
            .padding(14)
            .backgroundColor('#141E2B')
            .borderRadius(14)
            .border({ width: 1, color: '#2B4B5C' })
            .alignItems(HorizontalAlign.Start)

            // Architecture Clarity Banner
            Column({ space: 6 }) {
              Text('WinGal 本地双引擎容器（纯血鸿蒙 Galgame 专精）')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor('#FFFFFF')
              Text('• 第一层（100% 手机本地离线零闪退）：C++17 原生解包 + 缓存式索引 + TLG5/6 + KrkrZ PSB(.scn) + Ren\'Py .rpyc AST + Artemis .ast + ONScripter + ArkWeb，支持 Steam 正版直下本地直接游玩。\n• 第二层（闭源 Windows .exe 兼容）：支持本机 Box64+Wine（在允许 RW→RX 的平板/PC/Debug 机型）或一键对接 WineHua / USB+局域网 WinContainer 桌面。')
                .fontSize(12)
                .lineHeight(18)
                .fontColor('#C4CBE3')
            }
            .width('100%')
            .padding(14)
            .backgroundColor('#181C2B')
            .borderRadius(14)
            .border({ width: 1, color: '#2D365C' })
            .alignItems(HorizontalAlign.Start)

            // Virtual C:\ Prefix Status
            Column({ space: 6 }) {
              Text('📂 虚拟 Windows C:\\ 前缀 (Wine Prefix)')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor('#FFFFFF')
              Text(`C:\\ -> ${this.summary.driveCPath}`)
                .fontSize(11)
                .fontColor('#9EC0FF')
              Text(`Steam 目录：C:\\Program Files (x86)\\Steam\\steamapps\\common`)
                .fontSize(11)
                .fontColor('#9AA3C2')
              Text(`云存档映射：C:\\users\\steamuser\\AppData\\Roaming (1:1 UFS)`)
                .fontSize(11)
                .fontColor('#2EE59D')
              Text(`外部 ARM64 Rootfs / .so 挂载点：${this.summary.rootfsReady ? '已就绪' : '未挂载（可选）'}`)
                .fontSize(11)
                .fontColor('#8A93B2')
            }
            .width('100%')
            .padding(14)
            .backgroundColor('#181C2B')
            .borderRadius(14)
            .alignItems(HorizontalAlign.Start)

            // Container Configuration (Windows Version, Locale Emulator, Resolution)
            Column({ space: 10 }) {
              Text('⚙ 容器环境配置 (Locale Emulator & 显示)')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor('#FFFFFF')

              Row({ space: 8 }) {
                Text('系统版本：').fontSize(12).fontColor('#9AA3C2')
                this.optPill('Win10 x64', this.winVersion === 'Windows 10 (x64)', () => {
                  this.winVersion = 'Windows 10 (x64)';
                })
                this.optPill('Win11 x64', this.winVersion === 'Windows 11 (x64)', () => {
                  this.winVersion = 'Windows 11 (x64)';
                })
                this.optPill('Win7 x86', this.winVersion === 'Windows 7 (x86)', () => {
                  this.winVersion = 'Windows 7 (x86)';
                })
              }
              .width('100%')

              Row({ space: 8 }) {
                Text('转区编码：').fontSize(12).fontColor('#9AA3C2')
                this.optPill('日区 Shift-JIS', this.winLocale === 'ja_JP.CP932', () => {
                  this.winLocale = 'ja_JP.CP932';
                })
                this.optPill('简中 GBK', this.winLocale === 'zh_CN.CP936', () => {
                  this.winLocale = 'zh_CN.CP936';
                })
                this.optPill('UTF-8', this.winLocale === 'en_US.UTF-8', () => {
                  this.winLocale = 'en_US.UTF-8';
                })
              }
              .width('100%')

              Row({ space: 8 }) {
                Text('分辨率：').fontSize(12).fontColor('#9AA3C2')
                this.optPill('1280×720', this.winRes === '1280x720', () => {
                  this.winRes = '1280x720';
                })
                this.optPill('1920×1080', this.winRes === '1920x1080', () => {
                  this.winRes = '1920x1080';
                })
              }
              .width('100%')

              Row({ space: 8 }) {
                Text('Windows / Linux-Wine 宿主地址：')
                  .fontSize(12)
                  .fontColor('#9AA3C2')
                  .layoutWeight(1)
                this.optPill('USB 直连', this.hostUrlText === 'http://127.0.0.1:8765', () => {
                  this.hostUrlText = 'http://127.0.0.1:8765';
                })
                this.optPill('局域网', this.hostUrlText !== 'http://127.0.0.1:8765', () => {
                  this.hostUrlText = 'http://192.168.1.100:8765';
                })
              }
              .width('100%')
              TextInput({ text: this.hostUrlText, placeholder: 'http://192.168.1.50:8765' })
                .height(40)
                .fontSize(13)
                .fontColor('#FFFFFF')
                .backgroundColor('#101320')
                .borderRadius(8)
                .onChange((v: string) => {
                  this.hostUrlText = v;
                })

              Row({ space: 10 }) {
                Button('💾 保存配置')
                  .layoutWeight(1)
                  .height(40)
                  .fontSize(13)
                  .backgroundColor('#252C48')
                  .fontColor('#FFFFFF')
                  .borderRadius(10)
                  .onClick(() => this.saveContainerSettings())

                Button('▶ 启动容器桌面')
                  .layoutWeight(1.2)
                  .height(40)
                  .fontSize(13)
                  .fontWeight(FontWeight.Bold)
                  .backgroundColor('#7C5CFF')
                  .fontColor('#FFFFFF')
                  .borderRadius(10)
                  .onClick(() => this.launchWindowsDesktop())
              }
              .width('100%')

              if (this.statusMsg.length > 0) {
                Text(this.statusMsg)
                  .fontSize(11)
                  .fontColor('#2EE59D')
              }
            }
            .width('100%')
            .padding(14)
            .backgroundColor('#181C2B')
            .borderRadius(14)
            .alignItems(HorizontalAlign.Start)

            // C++17 Windows PE (.exe) Binary Analyzer
            Column({ space: 8 }) {
              Row() {
                Text(`🔍 Windows PE (.exe) 二进制扫描 (${this.scannedExes.length})`)
                  .fontSize(14)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#FFFFFF')
                  .layoutWeight(1)
                Button('重新扫描')
                  .height(28)
                  .fontSize(11)
                  .backgroundColor('#252C48')
                  .onClick(() => this.scanAllWindowsExes())
              }
              .width('100%')

              if (this.scannedExes.length === 0) {
                Text('当前沙盒与 C:\\ 中尚未发现 .exe 可执行体。从 Steam 下载或点击「📂 导入本地」拷贝 PC 游戏后，这里会自动解析 PE 架构与所需 DirectX / 引擎 DLL。')
                  .fontSize(12)
                  .fontColor('#8A93B2')
              } else {
                ForEach(this.scannedExes, (pe: PeInspectionResult) => {
                  Column({ space: 4 }) {
                    Row() {
                      Text(pe.exeName)
                        .fontSize(13)
                        .fontWeight(FontWeight.Bold)
                        .fontColor('#FFFFFF')
                        .layoutWeight(1)
                      Text(`${pe.arch} · ${FileUtils.formatBytes(pe.fileSize)}`)
                        .fontSize(11)
                        .fontColor('#7CA6FF')
                    }
                    .width('100%')
                    Text(`子系统：${pe.subsystem} · 推荐后端：${pe.recommendedBackend}`)
                      .fontSize(11)
                      .fontColor('#2EE59D')
                    if (pe.detectedHints.length > 0) {
                      Text(`依赖特征：${pe.detectedHints.join(', ')}`)
                        .fontSize(11)
                        .fontColor('#9AA3C2')
                    }
                  }
                  .width('100%')
                  .padding(10)
                  .backgroundColor('#121626')
                  .borderRadius(10)
                  .alignItems(HorizontalAlign.Start)
                }, (pe: PeInspectionResult) => pe.exePath)
              }
            }
            .width('100%')
            .padding(14)
            .backgroundColor('#181C2B')
            .borderRadius(14)
            .alignItems(HorizontalAlign.Start)
          }
          .padding({ left: 16, right: 16, bottom: 24 })
        }
        .layoutWeight(1)
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#0F111A')
    }
  }

  @Builder
  private optPill(label: string, active: boolean, onTap: () => void) {
    Text(label)
      .fontSize(11)
      .fontColor(active ? '#FFFFFF' : '#9AA3C2')
      .backgroundColor(active ? '#7C5CFF' : '#101320')
      .padding({ left: 10, right: 10, top: 5, bottom: 5 })
      .borderRadius(8)
      .onClick(onTap)
  }

  @Builder
  private pcKeyBtn(label: string, active: boolean, onTap: () => void) {
    Button(label)
      .height(30)
      .fontSize(11)
      .padding({ left: 10, right: 10 })
      .backgroundColor(active ? '#FF6B9E' : '#252B46')
      .fontColor('#FFFFFF')
      .borderRadius(8)
      .onClick(onTap)
  }
}
