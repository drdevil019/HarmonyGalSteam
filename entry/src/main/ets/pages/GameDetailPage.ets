import { promptAction, router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { AppStorageKeys } from '../common/Constants';
import { FileUtils } from '../common/FileUtils';
import { Logger } from '../common/Logger';
import { DetectedEngineInfo, GalEngineType, RuntimePreferences } from '../model/GalgameModels';
import {
  DownloadTask,
  SteamAchievement,
  SteamAppDepotPreview,
  SteamDepotInfo,
  SteamGame,
  SteamSession,
  UfsSaveRule
} from '../model/SteamModels';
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
  @State depotPreview: SteamAppDepotPreview | null = null;
  @State inspectingDepots: boolean = false;
  @State busy: boolean = false;
  @State statusNotice: string = '';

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
        : (this.game.engineType === 'artemis'
          ? ['script/01.ast']
          : (this.game.engineType === 'bgi'
            ? ['sysgrp.arc']
            : (this.game.engineType === 'siglus'
              ? ['SiglusEngine.exe']
              : (this.game.engineType === 'unity'
                ? ['UnityPlayer.dll']
                : (this.game.engineType === 'web_html5' ? ['index.html'] : ['data.xp3'])))));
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

  private syncGameInstalledIntoStore(updatedGame: SteamGame): void {
    const existing = AppStorage.get<SteamGame[]>(AppStorageKeys.LIBRARY);
    if (existing !== undefined) {
      const nextList = existing.slice();
      for (let i = 0; i < nextList.length; i++) {
        if (nextList[i].appId === updatedGame.appId) {
          nextList[i] = updatedGame;
          break;
        }
      }
      AppStorage.setOrCreate(AppStorageKeys.LIBRARY, nextList);
    }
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
    this.statusNotice = session.isDemoMode
      ? '正在将内置视觉小说测试包写入手机沙盒...'
      : '正在连接 Steam CM 服务器、校验 PICS 令牌并拉取 Depot 清单...';
    const targetGame = this.game;
    const downloader = SteamDepotDownloader.getInstance();
    const task = await downloader.downloadGameToPhone(session, targetGame.appId, targetGame.zhName, (updated: DownloadTask) => {
      this.currentTask = updated;
      if (updated.status === 'fetching_manifest') {
        this.statusNotice = '正在向 Steam 请求加密 Manifest 与 Depot 密钥...';
      } else if (updated.status === 'downloading') {
        this.statusNotice = `正在下载分片 ${updated.completedChunks}/${Math.max(1, updated.totalChunks)} · ${FileUtils.formatBytes(updated.downloadedBytes)} / ${FileUtils.formatBytes(updated.totalBytes)}`;
      }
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
      targetGame.installedSizeBytes = Math.max(task.downloadedBytes, 65536);
      this.game = targetGame;
      this.statusNotice = `✅ 已下载到手机沙盒（${FileUtils.formatBytes(targetGame.installedSizeBytes)}），点击「立即游玩」即可进入全屏画面！`;
      this.syncGameInstalledIntoStore(targetGame);
      this.analyzeInstalledEngine();
      promptAction.showToast({ message: `《${targetGame.zhName}》已下载到手机，可点击立即游玩！` });
    } else {
      this.statusNotice = `❌ Steam 下载失败：${task.errorMessage || task.status}\n提示：若当前 Steam 账号未购买此游戏或网络受限，可点击下方「安装离线剧情测试包」或通过「PC Companion」从电脑同步。`;
      promptAction.showToast({ message: `下载未完成：${task.errorMessage || task.status}` });
    }
  }

  private async installOfflineDemoPackage(): Promise<void> {
    if (this.game === null || this.busy) {
      return;
    }
    this.busy = true;
    this.statusNotice = `正在为《${this.game.zhName}》写入高清和风/校园视觉小说测试包...`;
    const targetGame = this.game;
    const task = await SteamDepotDownloader.getInstance().stageOfflineDemoPackage(
      targetGame.appId,
      targetGame.zhName,
      (updated: DownloadTask) => {
        this.currentTask = updated;
      }
    );
    this.busy = false;
    if (task.status === 'completed') {
      targetGame.installedOnPhone = true;
      targetGame.installPath = task.targetDir;
      targetGame.installedSizeBytes = Math.max(task.downloadedBytes, 65536);
      this.game = targetGame;
      this.statusNotice = '✅ 离线高清测试包已就绪，点击「立即游玩」体验完整立绘与场景画面！';
      this.syncGameInstalledIntoStore(targetGame);
      this.analyzeInstalledEngine();
      promptAction.showToast({ message: `《${targetGame.zhName}》测试包已安装！` });
    }
  }

  private async pullFromCompanion(): Promise<void> {
    if (this.game === null || this.busy) {
      return;
    }
    this.busy = true;
    const targetDir = this.game.installPath.length > 0 && !this.game.installPath.startsWith('rawfile://')
      ? this.game.installPath
      : SteamDepotDownloader.getInstance().getGameDir(this.game.appId);
    this.statusNotice = '正在从 PC Companion 局域网伴侣拉取游戏脚本与资产...';
    const ok = await CompatLayerAdapter.getInstance().pullCompanionScenarioBundle(
      this.game.appId,
      targetDir
    );
    this.busy = false;
    if (ok) {
      this.game.installedOnPhone = true;
      this.game.installPath = targetDir;
      this.statusNotice = '✅ 已通过 PC Companion 成功同步到手机沙盒！';
      this.syncGameInstalledIntoStore(this.game);
      this.analyzeInstalledEngine();
      promptAction.showToast({ message: '已从 PC Companion 同步成功！' });
    } else {
      this.statusNotice = '⚠ 未连接到 PC Companion，请先在「设置」中配置电脑端局域网 IP 并启动 companion/harmony_gal_companion.py。';
      promptAction.showToast({ message: 'PC Companion 连接失败' });
    }
  }

  private async importLocalGameFiles(): Promise<void> {
    if (this.game === null || this.busy) {
      return;
    }
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const docPicker = new picker.DocumentViewPicker(ctx);
      const opts = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 50;
      const uris: string[] = await docPicker.select(opts);
      if (uris.length === 0) {
        return;
      }
      this.busy = true;
      const targetGame = this.game;
      const targetDir = targetGame.installPath.length > 0 && !targetGame.installPath.startsWith('rawfile://')
        ? targetGame.installPath
        : SteamDepotDownloader.getInstance().getGameDir(targetGame.appId);
      FileUtils.ensureDir(targetDir);

      let totalCopied = 0;
      let copiedFiles = 0;
      const chunkBuf = new ArrayBuffer(1024 * 1024);
      for (let i = 0; i < uris.length; i++) {
        const uri = uris[i];
        const decoded = decodeURIComponent(uri);
        const slash = decoded.lastIndexOf('/');
        const baseName = slash >= 0 ? decoded.substring(slash + 1) : `asset_${i}.bin`;
        const destPath = `${targetDir}/${baseName}`;
        this.statusNotice = `正在导入本地 PC 游戏文件 (${i + 1}/${uris.length})：${baseName}...`;
        const srcFile = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
        const dstFile = fileIo.openSync(
          destPath,
          fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC
        );
        try {
          while (true) {
            const readLen = fileIo.readSync(srcFile.fd, chunkBuf);
            if (readLen <= 0) {
              break;
            }
            fileIo.writeSync(dstFile.fd, chunkBuf, { length: readLen });
            totalCopied += readLen;
          }
          copiedFiles++;
        } finally {
          fileIo.closeSync(srcFile);
          fileIo.closeSync(dstFile);
        }
      }

      targetGame.installedOnPhone = true;
      targetGame.installPath = targetDir;
      targetGame.installedSizeBytes = Math.max(targetGame.installedSizeBytes, totalCopied);
      this.game = targetGame;
      this.busy = false;
      this.statusNotice = `✅ 已导入 ${copiedFiles} 个 PC 原版游戏文件（${FileUtils.formatBytes(totalCopied)}），点击「立即游玩」即可用原生内核运行！`;
      this.syncGameInstalledIntoStore(targetGame);
      this.analyzeInstalledEngine();
      promptAction.showToast({ message: `成功导入 ${copiedFiles} 个游戏文件！` });
    } catch (err) {
      this.busy = false;
      this.statusNotice = `⚠ 本地导入未完成：${Logger.formatError(err)}`;
      promptAction.showToast({ message: '导入取消或权限受限' });
    }
  }

  private async inspectOfficialDepots(): Promise<void> {
    if (this.game === null || this.inspectingDepots) {
      return;
    }
    let session = SteamAuthService.getInstance().getSession();
    if (session === null) {
      session = await SteamAuthService.getInstance().createDemoSession();
      AppStorage.setOrCreate(AppStorageKeys.SESSION, session);
    }
    this.inspectingDepots = true;
    try {
      this.depotPreview = await SteamDepotDownloader.getInstance().inspectAppDepots(session, this.game.appId, 'public');
      this.statusNotice = this.depotPreview.sourceNote;
    } catch (err) {
      this.statusNotice = `⚠ 正版 Depot 探测失败：${Logger.formatError(err)}`;
    } finally {
      this.inspectingDepots = false;
    }
  }

  private async verifyLocalFiles(): Promise<void> {
    if (this.game === null || this.busy) {
      return;
    }
    this.busy = true;
    this.statusNotice = '正在使用 64 位原生校验器检查本地游戏完整性...';
    try {
      const res = await SteamDepotDownloader.getInstance().verifyInstalledGame(this.game.appId);
      this.statusNotice = res.summary;
      promptAction.showToast({ message: res.summary });
    } finally {
      this.busy = false;
    }
  }

  private uninstallLocalGame(): void {
    if (this.game === null || this.busy || this.game.installPath.startsWith('rawfile://')) {
      return;
    }
    if (this.game.installPath.length > 0 && FileUtils.exists(this.game.installPath)) {
      FileUtils.deleteRecursive(this.game.installPath);
    }
    const targetGame = this.game;
    targetGame.installedOnPhone = false;
    targetGame.installPath = '';
    targetGame.installedSizeBytes = 0;
    this.game = targetGame;
    this.statusNotice = '已清理手机沙盒本地文件，可重新下载。';
    this.syncGameInstalledIntoStore(targetGame);
    this.analyzeInstalledEngine();
    promptAction.showToast({ message: `已清理《${targetGame.zhName}》本地缓存` });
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
              .linearGradient({
                angle: 180,
                colors: [['#000F111A', 0.0], ['#EE0F111A', 0.42], ['#FA0F111A', 1.0]]
              })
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

            if (this.currentTask !== null && (this.currentTask.status === 'downloading' || this.currentTask.status === 'fetching_manifest')) {
              Progress({
                value: this.currentTask.downloadedBytes,
                total: Math.max(1, this.currentTask.totalBytes),
                type: ProgressType.Linear
              })
                .width('100%')
                .color('#7C5CFF')
            }

            if (this.statusNotice.length > 0) {
              Text(this.statusNotice)
                .width('100%')
                .fontSize(12)
                .lineHeight(18)
                .fontColor(this.statusNotice.startsWith('❌') ? '#FF8EA8' : '#C9D5FF')
                .padding(12)
                .backgroundColor('#181C2B')
                .borderRadius(12)
                .border({ width: 1, color: this.statusNotice.startsWith('❌') ? '#66FF5E7E' : '#2D3554' })
            }

            // Secondary management row: offline test package / Steam re-download / PC Companion / uninstall
            if (!this.game.installPath.startsWith('rawfile://')) {
              Row({ space: 8 }) {
                if (this.game.installedOnPhone) {
                  Button('⬇ 重下')
                    .layoutWeight(1)
                    .height(34)
                    .fontSize(11)
                    .padding({ left: 4, right: 4 })
                    .backgroundColor('#2B2654')
                    .fontColor('#D9CEFF')
                    .borderRadius(10)
                    .onClick(() => this.startDownloadToPhone())

                  Button('✅ 校验')
                    .layoutWeight(1)
                    .height(34)
                    .fontSize(11)
                    .padding({ left: 4, right: 4 })
                    .backgroundColor('#1A3A2E')
                    .fontColor('#9EF0D0')
                    .borderRadius(10)
                    .onClick(() => this.verifyLocalFiles())
                } else {
                  Button(this.inspectingDepots ? '探测中' : '🔍 查源')
                    .layoutWeight(1)
                    .height(34)
                    .fontSize(11)
                    .padding({ left: 4, right: 4 })
                    .backgroundColor('#2B2654')
                    .fontColor('#D9CEFF')
                    .borderRadius(10)
                    .onClick(() => this.inspectOfficialDepots())
                }

                Button('🎭 测试')
                  .layoutWeight(1)
                  .height(34)
                  .fontSize(11)
                  .padding({ left: 4, right: 4 })
                  .backgroundColor('#252C48')
                  .fontColor('#E4E8F7')
                  .borderRadius(10)
                  .onClick(() => this.installOfflineDemoPackage())

                Button('📂 导入')
                  .layoutWeight(1)
                  .height(34)
                  .fontSize(11)
                  .padding({ left: 4, right: 4 })
                  .backgroundColor('#1E3A3A')
                  .fontColor('#9EF0D0')
                  .borderRadius(10)
                  .onClick(() => this.importLocalGameFiles())

                Button('🖥 容器')
                  .layoutWeight(1)
                  .height(34)
                  .fontSize(11)
                  .padding({ left: 4, right: 4 })
                  .backgroundColor('#1E2A44')
                  .fontColor('#9EC0FF')
                  .borderRadius(10)
                  .onClick(() => {
                    router.pushUrl({
                      url: 'pages/WinContainerPage',
                      params: {
                        appId: this.game?.appId ?? 0,
                        gameName: this.game?.zhName ?? '',
                        installPath: this.game?.installPath ?? ''
                      }
                    });
                  })

                if (this.game.installedOnPhone) {
                  Button('🗑')
                    .width(42)
                    .height(34)
                    .fontSize(12)
                    .backgroundColor('#3A1E2E')
                    .fontColor('#FF8EA8')
                    .borderRadius(10)
                    .onClick(() => this.uninstallLocalGame())
                }
              }
              .width('100%')
            }

            // Live Steam PICS Depot Preview Card
            if (this.depotPreview !== null) {
              Column({ space: 6 }) {
                Text(`📦 Steam 正版源 Depot 清单（分支：${this.depotPreview.branch}）`)
                  .fontSize(13)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#2EE59D')
                Text(`可用分支：${this.depotPreview.availableBranches.join(', ')} · 预估体积：${FileUtils.formatBytes(this.depotPreview.totalEstimatedBytes)}`)
                  .fontSize(11)
                  .fontColor('#9AA3C2')
                ForEach(this.depotPreview.depots, (d: SteamDepotInfo) => {
                  Text(`• Depot ${d.depotId} (${d.osList || 'all'}) · ${FileUtils.formatBytes(d.maxSizeBytes)} · GID ${d.manifestGid.substring(0, 12)}...`)
                    .fontSize(11)
                    .fontColor('#C9D5FF')
                }, (d: SteamDepotInfo) => `${d.depotId}`)
              }
              .width('100%')
              .padding(12)
              .backgroundColor('#141E2B')
              .borderRadius(12)
              .border({ width: 1, color: '#2B4B5C' })
              .alignItems(HorizontalAlign.Start)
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
