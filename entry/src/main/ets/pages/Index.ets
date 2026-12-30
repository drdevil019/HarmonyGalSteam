import { promptAction, router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { AppStorageKeys, STEAM_DOWNLOAD_REGIONS, SteamDownloadRegionOption } from '../common/Constants';
import { DiagnosticLogEntry, Logger } from '../common/Logger';
import { OsCompat } from '../common/OsCompat';
import { CompanionConfig, RuntimePreferences } from '../model/GalgameModels';
import { DownloadTask, ExecMemProbeResult, SteamGame, SteamSession } from '../model/SteamModels';
import { CompatLayerAdapter } from '../runtime/CompatLayerAdapter';
import { SteamAuthService } from '../steam/SteamAuthService';
import { SteamCloudSyncService } from '../steam/SteamCloudSyncService';
import { SteamDepotDownloader } from '../steam/SteamDepotDownloader';
import { SteamLibraryService } from '../steam/SteamLibraryService';
import { DownloadTaskCard } from '../components/DownloadTaskCard';
import { GameCard } from '../components/GameCard';
import galEngine from 'libgalengine.so';

@Entry
@Component
struct Index {
  @StorageLink(AppStorageKeys.SESSION) session: SteamSession | null = null;
  @StorageLink(AppStorageKeys.ACTIVE_DOWNLOADS) downloads: DownloadTask[] = [];
  @StorageLink(AppStorageKeys.RUNTIME_PREFS) prefs: RuntimePreferences = {
    textSpeedCharsPerSec: 45,
    autoReadDelayMs: 2400,
    bgmVolume: 0.8,
    voiceVolume: 1.0,
    seVolume: 0.85,
    autoCloudSyncOnSave: true,
    autoCloudSyncOnExit: true,
    landscapeLock: true,
    preferExternalSoPlugin: false,
    externalPluginPath: ''
  };

  @StorageLink(AppStorageKeys.DOWNLOAD_CELL_ID) downloadCellId: number = 0;
  @StorageLink(AppStorageKeys.EXEC_MEM_PROBE) execProbe: ExecMemProbeResult | null = null;

  @State currentTab: number = 0;
  @State games: SteamGame[] = [];
  @State filterMode: string = 'all'; // 'all' | 'vn' | 'installed'
  @State searchKeyword: string = '';
  @State lookingUpAppId: boolean = false;
  @State loadingLibrary: boolean = false;
  @State syncingAllCloud: boolean = false;
  @State companionHost: string = 'http://192.168.1.100:8765';
  @State companionToken: string = '';
  @State companionStatusText: string = '未连接 PC Companion';
  @State webApiKeyInput: string = '';
  @State showLogs: boolean = false;
  @State recentLogs: DiagnosticLogEntry[] = [];
  @State lastCrashText: string = '';

  aboutToAppear(): void {
    const savedSession = SteamAuthService.getInstance().getSession();
    if (savedSession !== null) {
      this.session = savedSession;
      this.webApiKeyInput = savedSession.webApiKey;
    }
    const compCfg = CompatLayerAdapter.getInstance().getConfig();
    this.companionHost = compCfg.hostUrl;
    this.companionToken = compCfg.pairingToken;
    this.refreshLibrary();
  }

  onPageShow(): void {
    const latest = SteamAuthService.getInstance().getSession();
    if (latest !== null && (this.session === null || latest.steamId64 !== this.session.steamId64)) {
      this.session = latest;
      this.refreshLibrary();
      return;
    }
    const storedLib = AppStorage.get<SteamGame[]>(AppStorageKeys.LIBRARY);
    if (storedLib !== undefined && storedLib.length > 0) {
      this.games = storedLib.slice();
    }
  }

  private async refreshLibrary(): Promise<void> {
    this.loadingLibrary = true;
    try {
      const lib = SteamLibraryService.getInstance();
      if (this.session === null) {
        this.games = lib.buildDemoLibrary();
      } else {
        this.games = await lib.fetchOwnedGames(this.session);
      }
      AppStorage.setOrCreate(AppStorageKeys.LIBRARY, this.games);
    } catch (err) {
      const msg = Logger.formatError(err);
      Logger.error('Index', `Library refresh failed: ${msg}`);
      promptAction.showToast({ message: `同步游戏库失败：${msg}` });
      this.games = SteamLibraryService.getInstance().buildDemoLibrary();
      AppStorage.setOrCreate(AppStorageKeys.LIBRARY, this.games);
    } finally {
      this.loadingLibrary = false;
    }
  }

  private parseDirectAppId(): number {
    const cleaned = this.searchKeyword.trim().replace(/^#/, '');
    if (/^\d{3,8}$/.test(cleaned)) {
      return parseInt(cleaned, 10);
    }
    return 0;
  }

  private async openDirectAppId(appId: number): Promise<void> {
    if (this.lookingUpAppId || appId <= 0) {
      return;
    }
    this.lookingUpAppId = true;
    try {
      const existing = this.games.find((g: SteamGame) => g.appId === appId);
      const target = existing !== undefined
        ? existing
        : await SteamLibraryService.getInstance().lookupAppById(appId);
      router.pushUrl({
        url: 'pages/GameDetailPage',
        params: { gameJson: JSON.stringify(target) }
      });
    } catch (err) {
      promptAction.showToast({ message: `查询 AppID ${appId} 失败：${Logger.formatError(err)}` });
    } finally {
      this.lookingUpAppId = false;
    }
  }

  private filteredGames(): SteamGame[] {
    const kw = this.searchKeyword.trim().toLowerCase();
    return this.games.filter((g: SteamGame) => {
      if (this.filterMode === 'vn' && !g.isVisualNovel) {
        return false;
      }
      if (this.filterMode === 'installed' && !g.installedOnPhone) {
        return false;
      }
      if (kw.length > 0) {
        const hay = `${g.zhName} ${g.name} ${g.developer} ${g.appId}`.toLowerCase();
        return hay.includes(kw);
      }
      return true;
    });
  }

  private async syncAllInstalledCloudSaves(): Promise<void> {
    if (this.session === null) {
      promptAction.showToast({ message: '请先登录 Steam 账号或启用体验沙盒' });
      return;
    }
    this.syncingAllCloud = true;
    let syncedGames = 0;
    let conflictGames = 0;
    try {
      const cloud = SteamCloudSyncService.getInstance();
      for (let i = 0; i < this.games.length; i++) {
        const g = this.games[i];
        if (!g.installedOnPhone || !g.cloudEnabled) {
          continue;
        }
        const plan = await cloud.planSync(this.session, g.appId, g.ufsRules);
        if (plan.conflicts.length > 0) {
          g.cloudSyncStatus = 'conflict';
          conflictGames++;
        } else {
          const result = await cloud.executeSyncPlan(this.session, plan);
          if (result.errors.length || result.conflictCount) {
            g.cloudSyncStatus = result.conflictCount ? 'conflict' : 'failed';
            conflictGames++;
            continue;
          }
          g.cloudSyncStatus = 'synced';
          g.lastCloudSyncAt = Date.now();
          syncedGames++;
        }
      }
      promptAction.showToast({
        message: `批量云同步完成：成功 ${syncedGames} 款${conflictGames > 0 ? `，冲突或失败 ${conflictGames} 款` : ''}`
      });
    } catch (err) {
      promptAction.showToast({ message: `云同步出错：${String(err)}` });
    } finally {
      this.syncingAllCloud = false;
    }
  }

  @Builder
  private buildLibraryTab() {
    Column({ space: 12 }) {
      // Top Account Banner
      Row({ space: 12 }) {
        Column({ space: 2 }) {
          Text('HarmonyGal Steam')
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          Text(this.session !== null
            ? `${this.session.personaName} · ${this.session.steamId64}`
            : '未绑定 Steam · 内置测试与精选库')
            .fontSize(12)
            .fontColor('#9AA3C2')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Button(this.session !== null ? '切换账号' : '登录 Steam')
          .height(34)
          .fontSize(12)
          .backgroundColor('#7C5CFF')
          .fontColor('#FFFFFF')
          .borderRadius(10)
          .onClick(() => {
            router.pushUrl({ url: 'pages/LoginPage' });
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14 })

      Button('离线游戏库  ·  下载完整版 / 导入 ZIP').height(38).backgroundColor('#315586')
        .onClick(() => { router.pushUrl({ url: 'pages/OfflinePage' }); })

      // Search & Filter Bar
      Row({ space: 8 }) {
        TextInput({ placeholder: '搜索 Galgame 或输入 #AppID 直下', text: this.searchKeyword })
          .layoutWeight(1)
          .height(38)
          .backgroundColor('#181C2B')
          .fontColor('#FFFFFF')
          .placeholderColor('#8A93B2')
          .borderRadius(10)
          .onChange((val: string) => {
            this.searchKeyword = val;
          })

        Button(this.loadingLibrary ? '...' : '刷新')
          .height(38)
          .fontSize(12)
          .backgroundColor('#232942')
          .fontColor('#DDE3FF')
          .borderRadius(10)
          .onClick(() => this.refreshLibrary())
      }
      .width('100%')
      .padding({ left: 16, right: 16 })

      if (this.parseDirectAppId() > 0) {
        Row({ space: 8 }) {
          Text(`🎯 直连 Steam 正版源：AppID ${this.parseDirectAppId()}`)
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .layoutWeight(1)
          Button(this.lookingUpAppId ? '查询中...' : '打开下载 →')
            .height(30)
            .fontSize(11)
            .backgroundColor('#7C5CFF')
            .fontColor('#FFFFFF')
            .borderRadius(8)
            .onClick(() => this.openDirectAppId(this.parseDirectAppId()))
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .margin({ left: 16, right: 16 })
        .backgroundColor('#241F45')
        .borderRadius(10)
        .border({ width: 1, color: '#7C5CFF' })
      }

      Row({ space: 6 }) {
        Text(`全部 (${this.games.length})`)
          .fontSize(11)
          .fontColor(this.filterMode === 'all' ? '#FFFFFF' : '#9AA3C2')
          .backgroundColor(this.filterMode === 'all' ? '#7C5CFF' : '#181C2B')
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .borderRadius(999)
          .onClick(() => {
            this.filterMode = 'all';
          })

        Text('Galgame')
          .fontSize(11)
          .fontColor(this.filterMode === 'vn' ? '#FFFFFF' : '#9AA3C2')
          .backgroundColor(this.filterMode === 'vn' ? '#7C5CFF' : '#181C2B')
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .borderRadius(999)
          .onClick(() => {
            this.filterMode = 'vn';
          })

        Text('已下载')
          .fontSize(11)
          .fontColor(this.filterMode === 'installed' ? '#FFFFFF' : '#9AA3C2')
          .backgroundColor(this.filterMode === 'installed' ? '#7C5CFF' : '#181C2B')
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .borderRadius(999)
          .onClick(() => {
            this.filterMode = 'installed';
          })

        Blank()

        Text('🖥 Win容器')
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor('#9EF0D0')
          .backgroundColor('#1A3238')
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .borderRadius(999)
          .onClick(() => {
            router.pushUrl({ url: 'pages/WinContainerPage' });
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16 })

      // Game List
      List({ space: 10 }) {
        ForEach(this.filteredGames(), (game: SteamGame) => {
          ListItem() {
            GameCard({
              game: game,
              onCardClick: (clicked: SteamGame) => {
                router.pushUrl({
                  url: 'pages/GameDetailPage',
                  params: { gameJson: JSON.stringify(clicked) }
                });
              }
            })
          }
        }, (game: SteamGame) => `${game.appId}_${game.installedOnPhone}_${game.cloudSyncStatus}`)
      }
      .layoutWeight(1)
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 12 })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private filterChip(key: string, label: string) {
    Text(label)
      .fontSize(12)
      .fontColor(this.filterMode === key ? '#FFFFFF' : '#9AA3C2')
      .backgroundColor(this.filterMode === key ? '#7C5CFF' : '#181C2B')
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .borderRadius(999)
      .onClick(() => {
        this.filterMode = key;
      })
  }

  @Builder
  private buildDownloadsTab() {
    Column({ space: 12 }) {
      Text('SteamPipe Depot 下载队列')
        .fontSize(19)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
        .width('100%')
        .padding({ left: 16, right: 16, top: 16 })

      Text('支持直接从 Steam CDN 拉取加密 Depot 分片、本地 AES-256 解密校验并写入手机沙盒。')
        .fontSize(12)
        .fontColor('#8A93B2')
        .width('100%')
        .padding({ left: 16, right: 16 })

      if (this.downloads.length === 0) {
        Column({ space: 10 }) {
          Text('📦 暂无进行中的下载任务')
            .fontSize(15)
            .fontColor('#A8B1CE')
          Text('在「游戏库」中任选一款 Galgame，点击「下载到手机」即可开始。')
            .fontSize(12)
            .fontColor('#6E7796')
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 10 }) {
          ForEach(this.downloads, (task: DownloadTask) => {
            ListItem() {
              DownloadTaskCard({
                task: task,
                onPauseClick: (id: string) => {
                  SteamDepotDownloader.getInstance().pauseTask(id);
                }
              })
            }
          }, (task: DownloadTask) => `${task.taskId}_${task.completedChunks}_${task.status}`)
        }
        .layoutWeight(1)
        .padding({ left: 16, right: 16 })
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private buildCloudTab() {
    Column({ space: 12 }) {
      Row() {
        Column({ space: 2 }) {
          Text('Steam Cloud (UFS) 双向云存档')
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          Text('自动映射 Windows/Linux/macOS 存档路径并留存本地回滚快照')
            .fontSize(11)
            .fontColor('#8A93B2')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Button(this.syncingAllCloud ? '同步中...' : '一键全同步')
          .height(34)
          .fontSize(12)
          .backgroundColor('#23A872')
          .fontColor('#FFFFFF')
          .borderRadius(10)
          .onClick(() => this.syncAllInstalledCloudSaves())
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16 })

      List({ space: 10 }) {
        ForEach(this.games.filter((g: SteamGame) => g.cloudEnabled), (game: SteamGame) => {
          ListItem() {
            Row({ space: 10 }) {
              Column({ space: 4 }) {
                Text(game.zhName)
                  .fontSize(14)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#FFFFFF')
                Text(`UFS 规则：${game.ufsRules.length > 0 ? game.ufsRules[0].root + '/' + game.ufsRules[0].path : 'GameInstall/savedata'}`)
                  .fontSize(11)
                  .fontColor('#8A93B2')
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Button('管理同步')
                .height(30)
                .fontSize(12)
                .backgroundColor('#2B3352')
                .fontColor('#DCE3FF')
                .onClick(() => {
                  router.pushUrl({
                    url: 'pages/CloudSyncPage',
                    params: { gameJson: JSON.stringify(game) }
                  });
                })
            }
            .width('100%')
            .padding(12)
            .backgroundColor('#181C2B')
            .borderRadius(12)
          }
        }, (g: SteamGame) => `cloud_${g.appId}_${g.cloudSyncStatus}`)
      }
      .layoutWeight(1)
      .padding({ left: 16, right: 16 })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private buildSettingsTab() {
    Scroll() {
      Column({ space: 14 }) {
        Text('系统适配与高级设置')
          .fontSize(19)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
          .width('100%')

        // HarmonyOS 5 / 6 / 7 runtime capability & Hardware ExecMem Probe card
        Column({ space: 6 }) {
          Text('🛡 纯血鸿蒙运行时 & 防闪退守护')
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor('#2EE59D')
          Text(OsCompat.summaryText())
            .fontSize(12)
            .fontColor('#E4E8F7')
          Text(`C++17 内核：${galEngine.getEngineVersion()}`)
            .fontSize(11)
            .fontColor('#9AA3C2')
          if (this.execProbe !== null) {
            Text(`硬件内核探针：RWX=${this.execProbe.anonRwx ? '✅' : '❌'} · RW→RX=${this.execProbe.anonExecExecuted ? '✅' : '❌'} · fork=${this.execProbe.forkSupported ? '✅' : '❌'}`)
              .fontSize(11)
              .fontColor(this.execProbe.anonExecExecuted ? '#2EE59D' : '#FFB703')
            Text(this.execProbe.summary)
              .fontSize(11)
              .lineHeight(16)
              .fontColor('#B8C0DC')
          }
          Row({ space: 8 }) {
            Button('检查崩溃报告')
              .height(28)
              .fontSize(11)
              .backgroundColor('#252C48')
              .fontColor('#DCE3FF')
              .onClick(() => {
                const ctx = getContext(this) as common.UIAbilityContext;
                const rep = galEngine.readLastCrashReport(ctx.filesDir);
                this.lastCrashText = rep.length > 0 ? rep : '✅ 暂无原生崩溃记录（CrashGuard 运行正常）';
              })
            Button('释放档案缓存')
              .height(28)
              .fontSize(11)
              .backgroundColor('#252C48')
              .fontColor('#DCE3FF')
              .onClick(() => {
                galEngine.clearArchiveCache();
                promptAction.showToast({ message: '已清理 C++ 档案索引缓存，降低内存占用' });
              })
          }
          .margin({ top: 4 })
          if (this.lastCrashText.length > 0) {
            Text(this.lastCrashText)
              .fontSize(10)
              .fontColor('#C9D5FF')
              .padding(8)
              .backgroundColor('#101320')
              .borderRadius(8)
              .width('100%')
          }
        }
        .width('100%')
        .padding(14)
        .backgroundColor('#181C2B')
        .borderRadius(14)
        .alignItems(HorizontalAlign.Start)

        // Steam CDN Download Region Selector (modeled on SteamDepot Android China edges)
        Column({ space: 8 }) {
          Text('🌐 Steam 正版下载节点（国内高速 SteamCache 优选）')
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          Text('选择就近 CDN 节点可显著提升直连下载速度并减少断连，支持自动跨区容灾与断点续传。')
            .fontSize(11)
            .fontColor('#8A93B2')
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(STEAM_DOWNLOAD_REGIONS, (reg: SteamDownloadRegionOption) => {
              Text(reg.label)
                .fontSize(11)
                .fontColor(this.downloadCellId === reg.cellId ? '#FFFFFF' : '#9AA3C2')
                .backgroundColor(this.downloadCellId === reg.cellId ? '#7C5CFF' : '#101320')
                .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                .margin({ right: 6, bottom: 6 })
                .borderRadius(8)
                .onClick(() => {
                  this.downloadCellId = reg.cellId;
                  SteamDepotDownloader.getInstance().setPreferredCellId(reg.cellId);
                  promptAction.showToast({ message: `已切换 Steam 下载节点：${reg.label}` });
                })
            }, (reg: SteamDownloadRegionOption) => `${reg.cellId}`)
          }
          .width('100%')
        }
        .width('100%')
        .padding(14)
        .backgroundColor('#181C2B')
        .borderRadius(14)
        .alignItems(HorizontalAlign.Start)

        // Cloud Sync Preferences
        Column({ space: 10 }) {
          Text('☁ Steam Cloud 自动同步策略')
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')

          Row() {
            Text('存档时自动上传至 Steam Cloud')
              .fontSize(13)
              .fontColor('#D1D7EC')
              .layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.prefs.autoCloudSyncOnSave })
              .onChange((val: boolean) => {
                this.prefs.autoCloudSyncOnSave = val;
              })
          }
          .width('100%')

          Row() {
            Text('进入游玩页面自动锁定横屏')
              .fontSize(13)
              .fontColor('#D1D7EC')
              .layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.prefs.landscapeLock })
              .onChange((val: boolean) => {
                this.prefs.landscapeLock = val;
              })
          }
          .width('100%')
        }
        .width('100%')
        .padding(14)
        .backgroundColor('#181C2B')
        .borderRadius(14)
        .alignItems(HorizontalAlign.Start)

        // Optional Steam Web API Key
        Column({ space: 8 }) {
          Text('🔑 Steam Web API Key（可选，用于拉取完整成就与头像）')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          TextInput({ placeholder: '可选填入 steamcommunity.com/dev/apikey', text: this.webApiKeyInput })
            .height(38)
            .backgroundColor('#111421')
            .fontColor('#FFFFFF')
            .placeholderColor('#8A93B2')
            .borderRadius(8)
            .onChange((v: string) => {
              this.webApiKeyInput = v;
            })
          Button('保存 API Key')
            .height(34)
            .fontSize(12)
            .backgroundColor('#7C5CFF')
            .onClick(async () => {
              if (this.session !== null) {
                this.session.webApiKey = this.webApiKeyInput.trim();
                await SteamAuthService.getInstance().saveSession(this.session);
                promptAction.showToast({ message: '已保存 Steam Web API Key' });
              }
            })
        }
        .width('100%')
        .padding(14)
        .backgroundColor('#181C2B')
        .borderRadius(14)
        .alignItems(HorizontalAlign.Start)

        // PC Companion LAN Bridge (for Windows-exclusive Siglus / Unity / DRM Galgames)
        Column({ space: 8 }) {
          Text('🖥 PC Companion 局域网伴侣（闭源 Windows 引擎桥接）')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          Text('适用于 SiglusEngine / Unity / 加密 PE 作品：自动从 PC 解包转码或远程游玩。')
            .fontSize(11)
            .fontColor('#8A93B2')
          TextInput({ placeholder: '例如 http://192.168.1.100:8765', text: this.companionHost })
            .height(38)
            .backgroundColor('#111421')
            .fontColor('#FFFFFF')
            .placeholderColor('#8A93B2')
            .borderRadius(8)
            .onChange((v: string) => {
              this.companionHost = v;
            })
          TextInput({ placeholder: '配对令牌 Pairing Token（可选）', text: this.companionToken })
            .height(38)
            .backgroundColor('#111421')
            .fontColor('#FFFFFF')
            .placeholderColor('#8A93B2')
            .borderRadius(8)
            .onChange((v: string) => {
              this.companionToken = v;
            })
          Row({ space: 10 }) {
            Button('测试连接 Companion')
              .height(34)
              .fontSize(12)
              .backgroundColor('#3C64E6')
              .onClick(async () => {
                const cfg: CompanionConfig = {
                  enabled: true,
                  hostUrl: this.companionHost.trim(),
                  pairingToken: this.companionToken.trim(),
                  lastConnectedAt: 0
                };
                CompatLayerAdapter.getInstance().updateConfig(cfg);
                const list = await CompatLayerAdapter.getInstance().probeCompanion();
                this.companionStatusText = list.length > 0
                  ? `已连接：发现 ${list.length} 款可桥接 Galgame`
                  : '未检测到 PC Companion（请确认 PC 端已启动 companion/harmony_gal_companion.py）';
              })
            Text(this.companionStatusText)
              .fontSize(11)
              .fontColor('#9AA3C2')
              .layoutWeight(1)
          }
          .width('100%')
        }
        .width('100%')
        .padding(14)
        .backgroundColor('#181C2B')
        .borderRadius(14)
        .alignItems(HorizontalAlign.Start)

        // Diagnostic Logs
        Column({ space: 8 }) {
          Row() {
            Text('📋 协议与引擎诊断日志')
              .fontSize(13)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
              .layoutWeight(1)
            Button(this.showLogs ? '收起' : '查看')
              .height(28)
              .fontSize(11)
              .backgroundColor('#272D45')
              .onClick(() => {
                this.recentLogs = Logger.getRecentLogs(30);
                this.showLogs = !this.showLogs;
              })
          }
          .width('100%')

          if (this.showLogs) {
            ForEach(this.recentLogs, (entry: DiagnosticLogEntry) => {
              Text(`[${entry.level}][${entry.tag}] ${entry.message}`)
                .fontSize(10)
                .fontColor('#A8B1CE')
                .width('100%')
            }, (e: DiagnosticLogEntry, idx: number) => `${e.timestamp}_${idx}`)
          }
        }
        .width('100%')
        .padding(14)
        .backgroundColor('#181C2B')
        .borderRadius(14)

        if (this.session !== null) {
          Button('退出当前 Steam 账号')
            .width('100%')
            .height(40)
            .backgroundColor('#3B1F2E')
            .fontColor('#FF6B9E')
            .borderRadius(10)
            .onClick(async () => {
              await SteamAuthService.getInstance().logout();
              this.session = null;
              this.refreshLibrary();
              promptAction.showToast({ message: '已退出登录' });
            })
        }
      }
      .padding(16)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private customTabBar(title: string, icon: string, index: number) {
    Column({ space: 2 }) {
      Text(icon)
        .fontSize(16)
      Text(title)
        .fontSize(11)
        .fontWeight(this.currentTab === index ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.currentTab === index ? '#A78BFA' : '#9AA3C2')
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }

  build() {
    Tabs({ barPosition: BarPosition.End, index: this.currentTab }) {
      TabContent() {
        this.buildLibraryTab()
      }
      .tabBar(this.customTabBar('游戏库', '🎮', 0))

      TabContent() {
        this.buildDownloadsTab()
      }
      .tabBar(this.customTabBar('下载', '⬇', 1))

      TabContent() {
        this.buildCloudTab()
      }
      .tabBar(this.customTabBar('云存档', '☁', 2))

      TabContent() {
        this.buildSettingsTab()
      }
      .tabBar(this.customTabBar('设置', '⚙', 3))
    }
    .barBackgroundColor('#131624')
    .backgroundColor('#0F111A')
    .onChange((idx: number) => {
      this.currentTab = idx;
    })
    .width('100%')
    .height('100%')
  }
}
