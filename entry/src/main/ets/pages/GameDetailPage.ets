import { promptAction, router } from '@kit.ArkUI';
import { AppStorageKeys } from '../common/Constants';
import { FileUtils } from '../common/FileUtils';
import { Logger } from '../common/Logger';
import { DetectedEngineInfo, GalEngineType, RuntimePreferences } from '../model/GalgameModels';
import { DownloadTask, SteamAchievement, SteamGame, SteamSession, UfsSaveRule } from '../model/SteamModels';
import { CompatLayerAdapter } from '../runtime/CompatLayerAdapter';
import { EngineDetector } from '../runtime/EngineDetector';
import { SteamAuthService } from '../steam/SteamAuthService';
import { SteamDepotDownloader } from '../steam/SteamDepotDownloader';
import { SteamLibraryService } from '../steam/SteamLibraryService';

interface GameDetailParams {
  gameJson?: string;
}

@Entry
@Component
struct GameDetailPage {
  @StorageLink(AppStorageKeys.ACTIVE_DOWNLOADS) downloads: DownloadTask[] = [];
  @StorageLink(AppStorageKeys.RUNTIME_PREFS) prefs: RuntimePreferences | null = null;

  @State game: SteamGame | null = null;
  @State detected: DetectedEngineInfo | null = null;
  @State achievements: SteamAchievement[] = [];
  @State currentTask: DownloadTask | null = null;
  @State busy: boolean = false;

  aboutToAppear(): void {
    const params = router.getParams() as GameDetailParams | undefined;
    if (params !== undefined && params.gameJson !== undefined) {
      this.game = JSON.parse(params.gameJson) as SteamGame;
      this.analyzeInstalledEngine();
      this.loadAchievements();
    }
  }

  private analyzeInstalledEngine(): void {
    if (this.game === null) {
      return;
    }
    if (this.game.appId === 9999002) {
      this.detected = EngineDetector.detectFromFileList(['index.html'], 'saves');
      return;
    }
    if (this.game.appId === 9999001) {
      this.detected = EngineDetector.detectFromFileList(['data/scenario/first.ks'], 'savedata');
      return;
    }
    if (this.game.installedOnPhone && this.game.installPath.length > 0 && !this.game.installPath.startsWith('rawfile://')) {
      const files = FileUtils.listFilesRecursive(this.game.installPath);
      const relPaths: string[] = [];
      for (let i = 0; i < files.length; i++) {
        relPaths.push(files[i].relativePath);
      }
      this.detected = EngineDetector.detectFromFileList(relPaths, this.game.installPath);
      this.game.engineType = this.detected.engineType;
    } else {
      // Pre-download engine hint
      const hintFiles: string[] = this.game.engineType === 'renpy'
        ? ['game/script.rpy']
        : (this.game.engineType === 'siglus'
          ? ['SiglusEngine.exe']
          : (this.game.engineType === 'unity'
            ? ['UnityPlayer.dll']
            : (this.game.engineType === 'web_html5' ? ['index.html'] : ['data.xp3'])));
      this.detected = EngineDetector.detectFromFileList(hintFiles);
    }
  }

  private async loadAchievements(): Promise<void> {
    if (this.game === null) {
      return;
    }
    const session: SteamSession | null = SteamAuthService.getInstance().getSession();
    if (session === null) {
      return;
    }
    this.achievements = await SteamLibraryService.getInstance().fetchAchievements(session, this.game.appId);
  }

  private async startDownloadToPhone(): Promise<void> {
    if (this.game === null || this.busy) {
      return;
    }
    let session = SteamAuthService.getInstance().getSession();
    if (session === null) {
      session = await SteamAuthService.getInstance().createDemoSession();
      AppStorage.setOrCreate(AppStorageKeys.SESSION, session);
    }
    this.busy = true;
    const targetGame = this.game;
    const downloader = SteamDepotDownloader.getInstance();
    const task = await downloader.downloadGameToPhone(session, targetGame.appId, targetGame.zhName, (updated: DownloadTask) => {
      this.currentTask = updated;
      const list = this.downloads.slice();
      const idx = list.findIndex((t: DownloadTask) => t.taskId === updated.taskId);
      if (idx >= 0) {
        list[idx] = updated;
      } else {
        list.unshift(updated);
      }
      this.downloads = list;
    });
    this.busy = false;

    if (task.status === 'completed') {
      targetGame.installedOnPhone = true;
      targetGame.installPath = task.targetDir;
      targetGame.installedSizeBytes = task.downloadedBytes;
      this.game = targetGame;
      this.analyzeInstalledEngine();
      const library = AppStorage.get<SteamGame[]>(AppStorageKeys.LIBRARY);
      if (library !== undefined) {
        const next = library.slice();
        const index = next.findIndex((game: SteamGame) => game.appId === targetGame.appId);
        if (index >= 0) {
          next[index] = targetGame;
          AppStorage.set(AppStorageKeys.LIBRARY, next);
        }
      }
      promptAction.showToast({ message: session.isDemoMode ? '已准备离线示例剧本' : '游戏文件下载并校验完成' });
    } else {
      promptAction.showToast({ message: `下载未完成：${task.errorMessage || task.status}` });
    }
  }

  private launchGame(): void {
    if (this.game === null) {
      return;
    }
    if (!this.game.installedOnPhone) {
      promptAction.showToast({ message: '请先将游戏下载到手机沙盒' });
      return;
    }

    const mode = this.detected?.executionMode ?? 'native_vn';
    if (mode === 'arkweb_native' || this.game.appId === 9999002) {
      router.pushUrl({
        url: 'pages/WebPlayerPage',
        params: {
          gameJson: JSON.stringify(this.game),
          entryFile: this.detected?.entryFile ?? 'index.html'
        }
      });
      return;
    }

    if (mode === 'companion_bridge') {
      // Try external .so plugin first if configured, otherwise inform user / try Companion scenario pull
      if (this.prefs !== null && this.prefs.preferExternalSoPlugin) {
        const ok = CompatLayerAdapter.getInstance().tryLaunchExternalSo(
          this.prefs.externalPluginPath,
          this.game.installPath
        );
        if (ok) {
          promptAction.showToast({ message: '已通过外部 .so 引擎核心启动' });
          return;
        }
      }
      Logger.info('GameDetail', `Launching companion/native hybrid fallback for AppID=${this.game.appId}`);
    }

    router.pushUrl({
      url: 'pages/VnPlayerPage',
      params: {
        gameJson: JSON.stringify(this.game),
        entryFile: this.detected?.entryFile ?? ''
      }
    });
  }

  build() {
    Column() {
      Row() {
        Button('← 返回')
          .height(34)
          .fontSize(12)
          .backgroundColor('#1E2338')
          .fontColor('#FFFFFF')
          .onClick(() => router.back())
        Text(this.game?.zhName ?? '游戏详情')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
          .margin({ left: 12 })
          .maxLines(1)
          .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 10 })

      if (this.game !== null) {
        Scroll() {
          Column({ space: 14 }) {
            // Header Banner
            Stack({ alignContent: Alignment.BottomStart }) {
              if (this.game.headerImageUrl.length > 0) {
                Image(this.game.headerImageUrl)
                  .width('100%')
                  .height(170)
                  .borderRadius(16)
                  .objectFit(ImageFit.Cover)
              } else {
                Column() {
                  Text(this.game.zhName)
                    .fontSize(22)
                    .fontWeight(FontWeight.Bold)
                    .fontColor('#FFFFFF')
                }
                .width('100%')
                .height(170)
                .borderRadius(16)
                .justifyContent(FlexAlign.Center)
                .linearGradient({
                  angle: 135,
                  colors: [['#5E3BFF', 0.0], ['#FF6B9E', 1.0]]
                })
              }

              Column({ space: 2 }) {
                Text(this.game.name)
                  .fontSize(13)
                  .fontColor('#E4E8F7')
                Text(`${this.game.developer} · Steam AppID ${this.game.appId}`)
                  .fontSize(11)
                  .fontColor('#B8C0DC')
              }
              .width('100%')
              .padding(12)
              .backgroundColor('#AA0F111A')
              .borderRadius({ bottomLeft: 16, bottomRight: 16 })
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')

            // Primary Action Row
            Row({ space: 10 }) {
              if (this.game.installedOnPhone) {
                Button('▶ 立即游玩')
                  .layoutWeight(2)
                  .height(44)
                  .fontSize(15)
                  .fontWeight(FontWeight.Bold)
                  .backgroundColor('#23A872')
                  .borderRadius(12)
                  .onClick(() => this.launchGame())
              } else {
                Button(this.busy ? '下载中...' : '⬇ 下载到手机沙盒')
                  .layoutWeight(2)
                  .height(44)
                  .fontSize(15)
                  .fontWeight(FontWeight.Bold)
                  .backgroundColor('#7C5CFF')
                  .borderRadius(12)
                  .enabled(!this.busy)
                  .onClick(() => this.startDownloadToPhone())
              }

              Button('☁ 云存档')
                .layoutWeight(1)
                .height(44)
                .fontSize(13)
                .backgroundColor('#243056')
                .fontColor('#9EC0FF')
                .borderRadius(12)
                .onClick(() => {
                  router.pushUrl({
                    url: 'pages/CloudSyncPage',
                    params: { gameJson: JSON.stringify(this.game) }
                  });
                })
            }
            .width('100%')

            if (this.currentTask !== null && this.currentTask.status === 'downloading') {
              Progress({
                value: this.currentTask.downloadedBytes,
                total: Math.max(1, this.currentTask.totalBytes),
                type: ProgressType.Linear
              })
                .width('100%')
                .color('#7C5CFF')
            }

            // Engine Compatibility Report Card
            if (this.detected !== null) {
              Column({ space: 6 }) {
                Row() {
                  Text(`⚙ 引擎适配：${this.detected.engineLabel}`)
                    .fontSize(14)
                    .fontWeight(FontWeight.Bold)
                    .fontColor('#FFFFFF')
                    .layoutWeight(1)
                  Text(`兼容度 ${this.detected.compatibilityScore}%`)
                    .fontSize(12)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.detected.compatibilityScore >= 85 ? '#2EE59D' : '#FFB703')
                }
                .width('100%')

                Text(`运行模式：${this.detected.executionMode} · 入口：${this.detected.entryFile || '自动探测'}`)
                  .fontSize(11)
                  .fontColor('#9AA3C2')
                Text(this.detected.notes)
                  .fontSize(12)
                  .fontColor('#C4CBE3')
              }
              .width('100%')
              .padding(14)
              .backgroundColor('#181C2B')
              .borderRadius(14)
              .alignItems(HorizontalAlign.Start)
            }

            // Steam Cloud UFS Rules Card
            Column({ space: 6 }) {
              Text('☁ Steam Cloud (UFS) 存档映射规则')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor('#FFFFFF')
              ForEach(this.game.ufsRules, (rule: UfsSaveRule) => {
                Text(`• Root: ${rule.root} | Path: ${rule.path || '(根目录)'} | Pattern: ${rule.pattern}`)
                  .fontSize(11)
                  .fontColor('#9EC0FF')
              }, (r: UfsSaveRule, idx: number) => `${r.root}_${idx}`)
              if (this.game.installedOnPhone) {
                Text(`手机本地占用：${FileUtils.formatBytes(this.game.installedSizeBytes)}`)
                  .fontSize(11)
                  .fontColor('#8A93B2')
              }
            }
            .width('100%')
            .padding(14)
            .backgroundColor('#181C2B')
            .borderRadius(14)
            .alignItems(HorizontalAlign.Start)

            // Achievements
            if (this.achievements.length > 0) {
              Column({ space: 8 }) {
                Text(`🏆 Steam 成就 (${this.achievements.filter((a: SteamAchievement) => a.achieved).length}/${this.achievements.length})`)
                  .fontSize(14)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#FFFFFF')
                ForEach(this.achievements, (ach: SteamAchievement) => {
                  Row({ space: 10 }) {
                    Text(ach.achieved ? '✅' : '🔒')
                      .fontSize(16)
                    Column({ space: 2 }) {
                      Text(ach.displayName)
                        .fontSize(13)
                        .fontColor(ach.achieved ? '#2EE59D' : '#C4CBE3')
                      Text(ach.description)
                        .fontSize(11)
                        .fontColor('#8A93B2')
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                  }
                  .width('100%')
                }, (a: SteamAchievement) => a.apiName)
              }
              .width('100%')
              .padding(14)
              .backgroundColor('#181C2B')
              .borderRadius(14)
              .alignItems(HorizontalAlign.Start)
            }
          }
          .padding({ left: 16, right: 16, bottom: 24 })
        }
        .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0F111A')
  }
}
