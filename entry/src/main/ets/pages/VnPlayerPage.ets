// Fullscreen Landscape Native Galgame Player (XComponent C++ GLES3 + VnRuntimeVm + Steam Cloud Save Bridge)

import { promptAction, router, window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { AppStorageKeys } from '../common/Constants';
import { FileUtils } from '../common/FileUtils';
import { Logger } from '../common/Logger';
import { Utf8Codec } from '../common/ProtobufCodec';
import { RuntimePreferences, VnBacklogEntry, VnChoiceOption, VnSaveSlot, VnSceneState } from '../model/GalgameModels';
import { SteamGame } from '../model/SteamModels';
import { SaveBridgeManager } from '../runtime/SaveBridgeManager';
import { VnRuntimeVm } from '../runtime/VnScriptEngine';
import { SteamAuthService } from '../steam/SteamAuthService';
import galEngine from 'libgalengine.so';

interface VnPlayerParams {
  gameJson?: string;
  entryFile?: string;
}

@Entry
@Component
struct VnPlayerPage {
  @StorageLink(AppStorageKeys.RUNTIME_PREFS) prefs: RuntimePreferences | null = null;

  @State game: SteamGame | null = null;
  @State scene: VnSceneState | null = null;
  @State autoMode: boolean = false;
  @State skipMode: boolean = false;
  @State hideHud: boolean = false;
  @State showBacklog: boolean = false;
  @State showSaveModal: boolean = false;
  @State saveModalMode: string = 'save'; // 'save' | 'load'
  @State saveSlots: VnSaveSlot[] = [];
  @State cloudSyncBadge: string = '☁ 就绪';

  private vm: VnRuntimeVm | null = null;
  private autoTimer: number = -1;
  private startedAtMs: number = Date.now();

  aboutToAppear(): void {
    this.startedAtMs = Date.now();
    this.applyLandscape(true);
    const params = router.getParams() as VnPlayerParams | undefined;
    if (params !== undefined && params.gameJson !== undefined) {
      this.game = JSON.parse(params.gameJson) as SteamGame;
      this.loadAndBootScenario(params.entryFile ?? '');
    }
  }

  aboutToDisappear(): void {
    this.stopAutoSkip();
    this.applyLandscape(false);
    // Auto-flush Steam Cloud on exit if enabled
    if (this.game !== null && this.game.cloudEnabled && this.prefs !== null && this.prefs.autoCloudSyncOnExit) {
      const session = SteamAuthService.getInstance().getSession();
      SaveBridgeManager.getInstance().syncNowIfEnabled(session, this.game.appId, this.game.ufsRules, true);
    }
  }

  private applyLandscape(enable: boolean): void {
    if (this.prefs !== null && !this.prefs.landscapeLock && enable) {
      return;
    }
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      window.getLastWindow(ctx).then((win: window.Window) => {
        win.setPreferredOrientation(
          enable ? window.Orientation.AUTO_ROTATION_LANDSCAPE : window.Orientation.AUTO_ROTATION_UNSPECIFIED
        ).catch(() => {});
        win.setWindowSystemBarEnable(enable ? [] : ['status', 'navigation']).catch(() => {});
      }).catch(() => {});
    } catch (_e) {
      // Ignore in previewer
    }
  }

  private loadAndBootScenario(entryFile: string): void {
    if (this.game === null) {
      return;
    }
    let scriptText = '';
    let scriptName = 'first.ks';

    // 1. Check local sandbox downloaded script file
    if (entryFile.length > 0 && !this.game.installPath.startsWith('rawfile://')) {
      const fullPath = `${this.game.installPath}/${entryFile}`;
      if (FileUtils.exists(fullPath)) {
        if (entryFile.toLowerCase().endsWith('.xp3') || entryFile.toLowerCase().endsWith('.rpa') || entryFile.toLowerCase().endsWith('.nsa')) {
          // Inspect archive via native C++17 NAPI reader and extract first script
          const idxJson = galEngine.inspectArchive(fullPath);
          Logger.info('VnPlayer', `Native archive inspect: ${idxJson.substring(0, 180)}`);
          const firstBuf = galEngine.extractArchiveEntry(fullPath, 'first.ks');
          if (firstBuf.byteLength > 0) {
            scriptText = Utf8Codec.decode(new Uint8Array(firstBuf));
          }
        } else {
          scriptText = FileUtils.readText(fullPath);
          scriptName = entryFile;
        }
      }
    }

    // 2. Load built-in rawfile Kirikiri KAG3 scenario if sandbox script absent
    if (scriptText.trim().length === 0) {
      try {
        const ctx = getContext(this) as common.UIAbilityContext;
        const rawBytes = ctx.resourceManager.getRawFileContentSync('sample_vn/9999001/first.ks');
        scriptText = Utf8Codec.decode(rawBytes);
        scriptName = 'first.ks';
      } catch (err) {
        Logger.warn('VnPlayer', `Rawfile load fallback: ${String(err)}`);
        scriptText = `*start\n[bg storage="bg_sakura_evening"]\n【系统】「《${this.game.zhName}》已启动。请确认游戏目录包含 .ks / .rpy / 0.txt 或有效 .xp3/.rpa 档案。」[p]\n[end]`;
      }
    }

    this.vm = new VnRuntimeVm(this.game.appId, scriptName, scriptText, (achId: string) => {
      promptAction.showToast({ message: `🏆 Steam 成就解锁：${achId}` });
    });
    this.advanceScene();
    this.refreshSlots();
  }

  private advanceScene(): void {
    if (this.vm === null) {
      return;
    }
    const next = this.vm.step();
    this.scene = this.vm.exportSnapshot();
    galEngine.setVnSceneVisual(
      next.backgroundAsset,
      next.leftSprite,
      next.centerSprite,
      next.rightSprite
    );
    if (next.finished || next.activeChoices.length > 0) {
      this.stopAutoSkip();
    }
  }

  private chooseOption(index: number): void {
    if (this.vm === null) {
      return;
    }
    const next = this.vm.selectChoice(index);
    this.scene = this.vm.exportSnapshot();
    galEngine.setVnSceneVisual(
      next.backgroundAsset,
      next.leftSprite,
      next.centerSprite,
      next.rightSprite
    );
  }

  private toggleAuto(): void {
    this.skipMode = false;
    this.autoMode = !this.autoMode;
    this.restartAutoTimer();
  }

  private toggleSkip(): void {
    this.autoMode = false;
    this.skipMode = !this.skipMode;
    this.restartAutoTimer();
  }

  private stopAutoSkip(): void {
    this.autoMode = false;
    this.skipMode = false;
    if (this.autoTimer >= 0) {
      clearInterval(this.autoTimer);
      this.autoTimer = -1;
    }
  }

  private restartAutoTimer(): void {
    if (this.autoTimer >= 0) {
      clearInterval(this.autoTimer);
      this.autoTimer = -1;
    }
    if (!this.autoMode && !this.skipMode) {
      return;
    }
    const delay = this.skipMode ? 140 : (this.prefs?.autoReadDelayMs ?? 2400);
    this.autoTimer = setInterval(() => {
      this.advanceScene();
    }, delay);
  }

  private getPrimaryUfsRoot(): string {
    if (this.game !== null && this.game.ufsRules.length > 0) {
      return this.game.ufsRules[0].root;
    }
    return 'GameInstall';
  }

  private refreshSlots(): void {
    if (this.game === null) {
      return;
    }
    this.saveSlots = SaveBridgeManager.getInstance().listVnSlots(this.game.appId, this.getPrimaryUfsRoot(), 12,
      SteamAuthService.getInstance().getSession());
  }

  private async saveToSlot(slotId: number): Promise<void> {
    if (this.game === null || this.vm === null || this.scene === null) {
      return;
    }
    const slot: VnSaveSlot = {
      slotId: slotId,
      appId: this.game.appId,
      title: `Slot ${slotId + 1} · ${this.scene.speaker || '旁白'}`,
      previewText: this.scene.dialogueText.substring(0, 48),
      speaker: this.scene.speaker,
      savedAt: Date.now(),
      playtimeSeconds: Math.floor((Date.now() - this.startedAtMs) / 1000),
      sceneState: this.vm.exportSnapshot()
    };
    try {
      SaveBridgeManager.getInstance().saveVnSlot(this.game.appId, slot, this.getPrimaryUfsRoot(),
        SteamAuthService.getInstance().getSession());
    } catch (_err) {
      this.cloudSyncBadge = '本地保存失败';
      promptAction.showToast({ message: '本地保存失败，请检查剩余存储空间后重试' });
      return;
    }
    this.refreshSlots();
    this.cloudSyncBadge = '☁ 同步中...';
    const ok = await SaveBridgeManager.getInstance().syncNowIfEnabled(
      SteamAuthService.getInstance().getSession(),
      this.game.appId,
      this.game.ufsRules,
      this.game.cloudEnabled && (this.prefs?.autoCloudSyncOnSave ?? true)
    );
    this.cloudSyncBadge = ok ? '☁ 已同步' : '☁ 已本地保存';
    promptAction.showToast({ message: `已保存至槽位 ${slotId + 1}${ok ? ' 并同步 Steam Cloud' : ''}` });
  }

  private loadFromSlot(slotId: number): void {
    if (this.game === null || this.vm === null) {
      return;
    }
    const loaded = SaveBridgeManager.getInstance().loadVnSlot(this.game.appId, slotId, this.getPrimaryUfsRoot(),
      SteamAuthService.getInstance().getSession());
    if (loaded === null) {
      promptAction.showToast({ message: `槽位 ${slotId + 1} 为空` });
      return;
    }
    const restored = this.vm.restoreSnapshot(loaded.sceneState);
    this.scene = this.vm.exportSnapshot();
    galEngine.setVnSceneVisual(
      restored.backgroundAsset,
      restored.leftSprite,
      restored.centerSprite,
      restored.rightSprite
    );
    this.showSaveModal = false;
    promptAction.showToast({ message: `已读取槽位 ${slotId + 1}` });
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      // Layer 1: Native C++17 OpenGL ES 3.0 Visual Novel Canvas
      XComponent({
        id: 'vn_surface',
        type: XComponentType.SURFACE,
        libraryname: 'galengine'
      })
        .width('100%')
        .height('100%')
        .onTouch((event: TouchEvent) => {
          if (event.touches.length > 0 && event.type === TouchType.Down) {
            const t = event.touches[0];
            galEngine.triggerVnTouch(t.x / 1280.0, t.y / 720.0, 0);
            if (this.hideHud) {
              this.hideHud = false;
            } else if (!this.showBacklog && !this.showSaveModal) {
              this.advanceScene();
            }
          }
        })

      // Layer 2: Character Sprite Presence Overlay (when active in script)
      if (this.scene !== null && this.scene.centerSprite.length > 0) {
        Column({ space: 6 }) {
          Text('✦')
            .fontSize(42)
            .fontColor('#FFE2F0')
          Text(this.scene.speaker || this.scene.centerSprite)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .backgroundColor('#660F111A')
            .padding({ left: 12, right: 12, top: 4, bottom: 4 })
            .borderRadius(999)
        }
        .margin({ bottom: 170 })
        .hitTestBehavior(HitTestMode.None)
      }

      // Layer 3: Interactive Branch Choice Overlay
      if (this.scene !== null && this.scene.activeChoices.length > 0) {
        Column({ space: 12 }) {
          ForEach(this.scene.activeChoices, (choice: VnChoiceOption, idx: number) => {
            Button(choice.text)
              .width('62%')
              .height(44)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .backgroundColor('#DD1B2038')
              .fontColor('#FFFFFF')
              .border({ width: 1.5, color: '#FF6B9E' })
              .borderRadius(12)
              .onClick(() => this.chooseOption(idx))
          }, (c: VnChoiceOption, idx: number) => `${c.targetLabel}_${idx}`)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      }

      // Layer 4: Top Status Strip
      if (!this.hideHud) {
        Row({ space: 8 }) {
          Button('← 退出')
            .height(30)
            .fontSize(11)
            .backgroundColor('#AA131726')
            .fontColor('#FFFFFF')
            .onClick(() => router.back())

          Text(`${this.game?.zhName ?? 'Galgame'} · ${this.scene?.backgroundAsset ?? ''}`)
            .fontSize(12)
            .fontColor('#DCE3FF')
            .backgroundColor('#88131726')
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(8)

          Blank()

          Text(this.cloudSyncBadge)
            .fontSize(11)
            .fontColor('#2EE59D')
            .backgroundColor('#AA131726')
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(8)
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 10 })
        .position({ x: 0, y: 0 })
      }

      // Layer 5: Visual Novel Dialogue Box & Quick Action Bar
      if (!this.hideHud && this.scene !== null) {
        Column({ space: 8 }) {
          if (this.scene.speaker.length > 0) {
            Text(this.scene.speaker)
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
              .padding({ left: 14, right: 14, top: 4, bottom: 4 })
              .borderRadius(8)
              .linearGradient({
                angle: 90,
                colors: [['#7C5CFF', 0.0], ['#FF6B9E', 1.0]]
              })
          }

          Text(this.scene.finished ? '（本章节已结束 — 点击读档或左上角返回）' : this.scene.dialogueText)
            .fontSize(16)
            .lineHeight(24)
            .fontColor('#F5F7FF')
            .width('100%')
            .constraintSize({ minHeight: 54 })
            .onClick(() => this.advanceScene())

          Row({ space: 8 }) {
            this.hudButton(this.autoMode ? 'Auto ●' : 'Auto', this.autoMode, () => this.toggleAuto())
            this.hudButton(this.skipMode ? 'Skip ●' : 'Skip', this.skipMode, () => this.toggleSkip())
            this.hudButton('回看 Log', this.showBacklog, () => {
              this.showBacklog = !this.showBacklog;
            })
            this.hudButton('Q.Save', false, () => this.saveToSlot(0))
            this.hudButton('Q.Load', false, () => this.loadFromSlot(0))
            this.hudButton('存档位', false, () => {
              this.saveModalMode = 'save';
              this.showSaveModal = true;
            })
            this.hudButton('读档位', false, () => {
              this.saveModalMode = 'load';
              this.showSaveModal = true;
            })
            this.hudButton('隐藏', false, () => {
              this.hideHud = true;
            })
          }
          .width('100%')
          .justifyContent(FlexAlign.End)
        }
        .width('94%')
        .padding(14)
        .margin({ bottom: 14 })
        .backgroundColor('#D8121626')
        .borderRadius(16)
        .border({ width: 1, color: '#44FFFFFF' })
        .alignItems(HorizontalAlign.Start)
      }

      // Layer 6: Backlog Overlay
      if (this.showBacklog && this.scene !== null) {
        Column({ space: 10 }) {
          Row() {
            Text('📜 对话回看 (Backlog)')
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
              .layoutWeight(1)
            Button('关闭')
              .height(30)
              .fontSize(12)
              .backgroundColor('#7C5CFF')
              .onClick(() => {
                this.showBacklog = false;
              })
          }
          .width('100%')

          List({ space: 8 }) {
            ForEach(this.scene.backlog, (item: VnBacklogEntry, idx: number) => {
              ListItem() {
                Column({ space: 2 }) {
                  if (item.speaker.length > 0) {
                    Text(item.speaker)
                      .fontSize(12)
                      .fontWeight(FontWeight.Bold)
                      .fontColor('#FF6B9E')
                  }
                  Text(item.text)
                    .fontSize(14)
                    .fontColor('#E4E8F7')
                }
                .width('100%')
                .padding(8)
                .backgroundColor('#181C2B')
                .borderRadius(8)
                .alignItems(HorizontalAlign.Start)
              }
            }, (item: VnBacklogEntry, idx: number) => `${item.commandIndex}_${idx}`)
          }
          .layoutWeight(1)
        }
        .width('84%')
        .height('80%')
        .padding(16)
        .backgroundColor('#F0101320')
        .borderRadius(16)
        .margin({ bottom: 36 })
      }

      // Layer 7: Save / Load Slots Overlay
      if (this.showSaveModal) {
        Column({ space: 10 }) {
          Row() {
            Text(this.saveModalMode === 'save' ? '💾 选择存档槽位 (自动同步 Steam Cloud)' : '📂 选择要读取的存档')
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
              .layoutWeight(1)
            Button('关闭')
              .height(30)
              .fontSize(12)
              .backgroundColor('#2C334E')
              .onClick(() => {
                this.showSaveModal = false;
              })
          }
          .width('100%')

          Grid() {
            ForEach([0, 1, 2, 3, 4, 5], (slotId: number) => {
              GridItem() {
                this.buildSlotTile(slotId)
              }
            }, (slotId: number) => `slot_${slotId}_${this.saveSlots.length}`)
          }
          .columnsTemplate('1fr 1fr 1fr')
          .rowsGap(10)
          .columnsGap(10)
          .layoutWeight(1)
        }
        .width('86%')
        .height('76%')
        .padding(16)
        .backgroundColor('#F2101320')
        .borderRadius(16)
        .margin({ bottom: 36 })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0A0C14')
  }

  @Builder
  private hudButton(label: string, active: boolean, onTap: () => void) {
    Button(label)
      .height(28)
      .fontSize(11)
      .padding({ left: 10, right: 10 })
      .backgroundColor(active ? '#7C5CFF' : '#252B46')
      .fontColor('#FFFFFF')
      .borderRadius(8)
      .onClick(onTap)
  }

  @Builder
  private buildSlotTile(slotId: number) {
    Column({ space: 4 }) {
      Text(`槽位 ${slotId + 1}`)
        .fontSize(13)
        .fontWeight(FontWeight.Bold)
        .fontColor('#7CA6FF')
      Text(this.findSlotPreview(slotId))
        .fontSize(11)
        .fontColor('#D1D7EC')
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(92)
    .padding(10)
    .backgroundColor('#1A1F33')
    .borderRadius(10)
    .border({ width: 1, color: '#313A5E' })
    .alignItems(HorizontalAlign.Start)
    .onClick(() => {
      if (this.saveModalMode === 'save') {
        this.saveToSlot(slotId);
      } else {
        this.loadFromSlot(slotId);
      }
    })
  }

  private findSlotPreview(slotId: number): string {
    for (let i = 0; i < this.saveSlots.length; i++) {
      if (this.saveSlots[i].slotId === slotId) {
        return this.saveSlots[i].previewText || this.saveSlots[i].title;
      }
    }
    return '（空槽位）';
  }
}
