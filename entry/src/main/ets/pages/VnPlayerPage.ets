// Fullscreen Landscape PC-Grade Native Galgame Player for HarmonyOS NEXT
// Features: C++17 libgalengine.so (XP3/RPA/NSA/TLG5/PSB) + Multi-Channel AVPlayer (BGM/Voice/SE)
// + Typewriter Text Engine + Screen Shake/Flash/Fade + Video Cutscenes + Swipe Gestures
// + 12-Slot Steam Cloud Save/Load + Backlog Voice Replay + In-Game Config + CG Gallery

import { promptAction, router, window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { AppStorageKeys } from '../common/Constants';
import { Logger } from '../common/Logger';
import { Utf8Codec } from '../common/ProtobufCodec';
import { RuntimePreferences, VnBacklogEntry, VnChoiceOption, VnSaveSlot, VnSceneState } from '../model/GalgameModels';
import { SteamGame } from '../model/SteamModels';
import { SaveBridgeManager } from '../runtime/SaveBridgeManager';
import { GalleryAssetItem, VnAssetResolver } from '../runtime/VnAssetResolver';
import { VnAudioManager } from '../runtime/VnAudioManager';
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
  @State displayedText: string = '';
  @State isTyping: boolean = false;
  @State autoMode: boolean = false;
  @State skipMode: boolean = false;
  @State hideHud: boolean = false;
  @State showBacklog: boolean = false;
  @State showSaveModal: boolean = false;
  @State showSettingsModal: boolean = false;
  @State showGalleryModal: boolean = false;
  @State saveModalMode: string = 'save'; // 'save' | 'load'
  @State saveSlots: VnSaveSlot[] = [];
  @State galleryItems: GalleryAssetItem[] = [];
  @State galleryPreviewSrc: string | Resource | null = null;
  @State cloudSyncBadge: string = '☁ 就绪';
  @State bgImageSrc: string | Resource = $rawfile('vn_assets/bg_sakura_evening.png');
  @State leftSpriteSrc: string | Resource | null = null;
  @State centerSpriteSrc: string | Resource | null = null;
  @State rightSpriteSrc: string | Resource | null = null;
  @State visualSourceLabel: string = 'PC 原生内核';
  @State bgFadeOpacity: number = 1.0;
  @State stageOffsetX: number = 0;
  @State stageOffsetY: number = 0;
  @State flashOpacity: number = 0;
  @State flashColor: string = '#FFFFFF';
  @State activeVideoUri: string = '';
  @State coverFitMode: boolean = true; // true = Cover fullscreen, false = Contain 16:9 letterbox
  @State textSpeedCps: number = 48;
  @State autoDelaySec: number = 2.4;
  @State bgmVol: number = 72;
  @State voiceVol: number = 95;
  @State seVol: number = 80;
  @State hasVoiceOnLine: boolean = false;

  private vm: VnRuntimeVm | null = null;
  private resolver: VnAssetResolver | null = null;
  private audio: VnAudioManager | null = null;
  private lastBgKey: string = '';
  private lastBgmKey: string = '';
  private autoTimer: number = -1;
  private typeTimer: number = -1;
  private fullTargetText: string = '';
  private startedAtMs: number = Date.now();

  aboutToAppear(): void {
    this.startedAtMs = Date.now();
    if (this.prefs !== null) {
      this.textSpeedCps = Math.max(15, Math.min(120, this.prefs.textSpeedCharsPerSec || 48));
      this.autoDelaySec = Math.max(1.0, Math.min(5.0, (this.prefs.autoReadDelayMs || 2400) / 1000));
      this.bgmVol = Math.round((this.prefs.bgmVolume ?? 0.72) * 100);
      this.voiceVol = Math.round((this.prefs.voiceVolume ?? 0.95) * 100);
      this.seVol = Math.round((this.prefs.seVolume ?? 0.80) * 100);
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    this.audio = new VnAudioManager(ctx);
    this.audio.setVolumes(this.bgmVol / 100, this.voiceVol / 100, this.seVol / 100);

    this.applyLandscape(true);
    const params = router.getParams() as VnPlayerParams | undefined;
    if (params !== undefined && params.gameJson !== undefined) {
      this.game = JSON.parse(params.gameJson) as SteamGame;
      this.loadAndBootScenario(params.entryFile ?? '');
    }
  }

  aboutToDisappear(): void {
    this.stopAutoSkip();
    this.stopTypewriter();
    this.audio?.releaseAll();
    this.applyLandscape(false);
    if (this.game !== null && this.prefs !== null && this.prefs.autoCloudSyncOnExit) {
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
          enable ? window.Orientation.AUTO_ROTATION_LANDSCAPE : window.Orientation.PORTRAIT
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
    const ctx = getContext(this) as common.UIAbilityContext;
    this.resolver = new VnAssetResolver(this.game.appId, this.game.installPath, ctx.cacheDir);
    this.galleryItems = this.resolver.listGalleryAssets();

    let scriptText = '';
    let scriptName = 'first.ks';

    const discovered = this.resolver.discoverEntryScript(entryFile, this.game.zhName);
    if (discovered !== null) {
      scriptText = discovered.scriptText;
      scriptName = discovered.scriptName;
      this.visualSourceLabel = discovered.sourceLabel;
    }

    if (scriptText.trim().length === 0) {
      try {
        const rawBytes = ctx.resourceManager.getRawFileContentSync('sample_vn/9999001/first.ks');
        scriptText = Utf8Codec.decode(rawBytes);
        scriptName = 'first.ks';
        this.visualSourceLabel = 'PC 原生内核 · 演示章';
      } catch (err) {
        Logger.warn('VnPlayer', `Rawfile load fallback: ${Logger.formatError(err)}`);
        scriptText = `*start\n[bg storage="bg_shrine_autumn"]\n[bgm storage="bgm_shrine_autumn"]\n[chara_show name="murasame" slot="center" storage="chara_murasame"]\n【系统】「《${this.game.zhName}》已启动。」[p]\n[end]`;
      }
    }

    this.vm = new VnRuntimeVm(
      this.game.appId,
      scriptName,
      scriptText,
      (achId: string) => {
        promptAction.showToast({ message: `🏆 Steam 成就解锁：${achId}` });
      },
      (storage: string) => {
        return this.resolver !== null ? this.resolver.loadNamedScript(storage) : null;
      }
    );
    this.advanceScene();
    this.refreshSlots();
  }

  private stopTypewriter(): void {
    if (this.typeTimer >= 0) {
      clearInterval(this.typeTimer);
      this.typeTimer = -1;
    }
    this.isTyping = false;
  }

  private startTypewriter(fullText: string): void {
    this.stopTypewriter();
    this.fullTargetText = fullText;
    if (this.skipMode || this.textSpeedCps >= 115 || fullText.length === 0) {
      this.displayedText = fullText;
      this.isTyping = false;
      return;
    }
    this.displayedText = '';
    this.isTyping = true;
    const intervalMs = Math.max(12, Math.floor(1000 / this.textSpeedCps));
    let cursor = 0;
    this.typeTimer = setInterval(() => {
      cursor += 1;
      if (cursor >= this.fullTargetText.length) {
        this.displayedText = this.fullTargetText;
        this.stopTypewriter();
      } else {
        this.displayedText = this.fullTargetText.substring(0, cursor);
      }
    }, intervalMs);
  }

  private triggerVisualEffect(effect: string): void {
    if (effect.length === 0) {
      return;
    }
    if (effect === 'quake' || effect === 'shake' || effect === 'vpunch' || effect === 'hpunch') {
      const steps: number[] = [14, -12, 10, -8, 5, -3, 0];
      for (let i = 0; i < steps.length; i++) {
        const offset = steps[i];
        setTimeout(() => {
          animateTo({ duration: 45, curve: Curve.Linear }, () => {
            if (effect === 'vpunch') {
              this.stageOffsetY = offset;
            } else {
              this.stageOffsetX = offset;
            }
          });
        }, i * 50);
      }
    } else if (effect === 'flash' || effect === 'fade' || effect === 'fadeout') {
      this.flashColor = effect === 'flash' ? '#FFFFFF' : '#000000';
      this.flashOpacity = 0.85;
      animateTo({ duration: 420, curve: Curve.EaseOut }, () => {
        this.flashOpacity = 0;
      });
    }
  }

  private syncSceneMedia(next: VnSceneState): void {
    if (this.resolver !== null) {
      if (next.backgroundAsset !== this.lastBgKey) {
        this.lastBgKey = next.backgroundAsset;
        this.bgFadeOpacity = 0.45;
        this.bgImageSrc = this.resolver.resolveBackground(next.backgroundAsset);
        animateTo({ duration: 300, curve: Curve.EaseOut }, () => {
          this.bgFadeOpacity = 1.0;
        });
      }
      this.leftSpriteSrc = this.resolver.resolveSprite(next.leftSprite);
      this.centerSpriteSrc = this.resolver.resolveSprite(next.centerSprite);
      this.rightSpriteSrc = this.resolver.resolveSprite(next.rightSprite);

      // Multi-channel audio sync (BGM / Voice / SE)
      if (next.bgmAsset !== this.lastBgmKey) {
        this.lastBgmKey = next.bgmAsset;
        if (next.bgmAsset.length === 0) {
          this.audio?.stopBgm();
        } else {
          const bgmSrc = this.resolver.resolveAudio(next.bgmAsset, 'bgm');
          if (bgmSrc !== null) {
            this.audio?.playBgm(bgmSrc);
          }
        }
      }
      if (next.voiceAsset.length > 0) {
        const vSrc = this.resolver.resolveAudio(next.voiceAsset, 'voice');
        if (vSrc !== null) {
          this.hasVoiceOnLine = true;
          this.audio?.playVoice(vSrc);
        } else {
          this.hasVoiceOnLine = false;
        }
      } else {
        this.hasVoiceOnLine = false;
      }
      if (next.seAsset.length > 0) {
        const seSrc = this.resolver.resolveAudio(next.seAsset, 'se');
        if (seSrc !== null) {
          this.audio?.playSe(seSrc);
        }
      }
      if (next.videoAsset.length > 0) {
        const vidUri = this.resolver.resolveVideo(next.videoAsset);
        if (vidUri !== null) {
          this.activeVideoUri = vidUri;
        }
      }
    }

    if (next.pendingEffect.length > 0) {
      this.triggerVisualEffect(next.pendingEffect);
    }

    galEngine.setVnSceneVisual(
      next.backgroundAsset,
      next.leftSprite,
      next.centerSprite,
      next.rightSprite
    );
  }

  private handlePrimaryTap(): void {
    if (this.activeVideoUri.length > 0) {
      return;
    }
    if (this.hideHud) {
      this.hideHud = false;
      return;
    }
    if (this.showBacklog || this.showSaveModal || this.showSettingsModal || this.showGalleryModal) {
      return;
    }
    if (this.isTyping) {
      this.stopTypewriter();
      this.displayedText = this.fullTargetText;
      return;
    }
    this.advanceScene();
  }

  private advanceScene(): void {
    if (this.vm === null) {
      return;
    }
    const next = this.vm.step();
    this.scene = this.vm.exportSnapshot();
    this.syncSceneMedia(next);
    const body = next.finished ? '（本章节已结束 — 点击读档、鉴赏或左上角返回）' : next.dialogueText;
    this.startTypewriter(body);
    if (next.finished || next.activeChoices.length > 0) {
      this.stopAutoSkip();
    }
  }

  private chooseOption(index: number): void {
    if (this.vm === null) {
      return;
    }
    const clickSe = this.resolver?.resolveAudio('se_chime', 'se');
    if (clickSe !== null && clickSe !== undefined) {
      this.audio?.playSe(clickSe);
    }
    const next = this.vm.selectChoice(index);
    this.scene = this.vm.exportSnapshot();
    this.syncSceneMedia(next);
    this.startTypewriter(next.dialogueText);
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
    const delay = this.skipMode ? 140 : Math.round(this.autoDelaySec * 1000);
    this.autoTimer = setInterval(() => {
      if (this.isTyping && !this.skipMode) {
        return; // wait for typewriter to finish before advancing in Auto mode
      }
      this.advanceScene();
    }, delay);
  }

  private applyLiveAudioVolumes(): void {
    this.audio?.setVolumes(this.bgmVol / 100, this.voiceVol / 100, this.seVol / 100);
    if (this.prefs !== null) {
      this.prefs.textSpeedCharsPerSec = this.textSpeedCps;
      this.prefs.autoReadDelayMs = Math.round(this.autoDelaySec * 1000);
      this.prefs.bgmVolume = this.bgmVol / 100;
      this.prefs.voiceVolume = this.voiceVol / 100;
      this.prefs.seVolume = this.seVol / 100;
    }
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
    this.saveSlots = SaveBridgeManager.getInstance().listVnSlots(this.game.appId, this.getPrimaryUfsRoot(), 12);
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
    SaveBridgeManager.getInstance().saveVnSlot(this.game.appId, slot, this.getPrimaryUfsRoot());
    this.refreshSlots();
    this.cloudSyncBadge = '☁ 同步中...';
    const ok = await SaveBridgeManager.getInstance().syncNowIfEnabled(
      SteamAuthService.getInstance().getSession(),
      this.game.appId,
      this.game.ufsRules,
      this.prefs?.autoCloudSyncOnSave ?? true
    );
    this.cloudSyncBadge = ok ? '☁ 已同步' : '☁ 已本地保存';
    promptAction.showToast({ message: `已保存至槽位 ${slotId + 1}${ok ? ' 并同步 Steam Cloud' : ''}` });
  }

  private loadFromSlot(slotId: number): void {
    if (this.game === null || this.vm === null) {
      return;
    }
    const loaded = SaveBridgeManager.getInstance().loadVnSlot(this.game.appId, slotId, this.getPrimaryUfsRoot());
    if (loaded === null) {
      promptAction.showToast({ message: `槽位 ${slotId + 1} 为空` });
      return;
    }
    const restored = this.vm.restoreSnapshot(loaded.sceneState);
    this.scene = this.vm.exportSnapshot();
    this.syncSceneMedia(restored);
    this.startTypewriter(restored.dialogueText);
    this.showSaveModal = false;
    promptAction.showToast({ message: `已读取槽位 ${slotId + 1}` });
  }

  private spriteOpacityForSlot(slotAsset: string): number {
    if (this.scene === null || this.scene.activeChoices.length > 0) {
      return 0.55;
    }
    const multiCount = (this.leftSpriteSrc !== null ? 1 : 0) +
      (this.centerSpriteSrc !== null ? 1 : 0) +
      (this.rightSpriteSrc !== null ? 1 : 0);
    if (multiCount <= 1 || this.scene.speaker.length === 0) {
      return 1.0;
    }
    const spk = this.scene.speaker.toLowerCase();
    const asset = slotAsset.toLowerCase();
    if (
      (spk.includes('丛雨') && asset.includes('murasame')) ||
      (spk.includes('芳乃') && asset.includes('murasame')) ||
      (spk.includes('空') && asset.includes('sora')) ||
      (spk.includes('美羽') && asset.includes('miu')) ||
      asset.includes(spk)
    ) {
      return 1.0;
    }
    return 0.80;
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      // Layer 1: Native C++17 OpenGL ES 3.0 Atmospheric Shader Backdrop
      XComponent({
        id: 'vn_surface',
        type: XComponentType.SURFACE,
        libraryname: 'galengine'
      })
        .width('100%')
        .height('100%')

      // Layer 2: Fullscreen Visual Novel Background CG (with Shake/Fade & Cover/16:9 Fit toggle)
      Image(this.bgImageSrc)
        .width('100%')
        .height('100%')
        .objectFit(this.coverFitMode ? ImageFit.Cover : ImageFit.Contain)
        .opacity(this.bgFadeOpacity)
        .interpolation(ImageInterpolation.High)
        .translate({ x: this.stageOffsetX, y: this.stageOffsetY })
        .onClick(() => {
          galEngine.triggerVnTouch(0.5, 0.45, 0);
          this.handlePrimaryTap();
        })
        .gesture(
          SwipeGesture({ direction: SwipeDirection.All })
            .onAction((event: GestureEvent) => {
              const angle = event.angle;
              if (angle > -135 && angle < -45) {
                // Swipe Up -> Backlog
                this.showBacklog = true;
              } else if (angle > 45 && angle < 135) {
                // Swipe Down -> Toggle Hide HUD
                this.hideHud = !this.hideHud;
              } else if (Math.abs(angle) > 135) {
                // Swipe Left -> Advance
                this.handlePrimaryTap();
              }
            })
        )

      // Layer 3: Multi-Slot Anime Character Sprite Stage (click-through, spotlight dimming, tucked behind dialogue)
      if (this.scene !== null) {
        Row() {
          Column() {
            if (this.leftSpriteSrc !== null) {
              Image(this.leftSpriteSrc)
                .height('92%')
                .objectFit(ImageFit.Contain)
                .interpolation(ImageInterpolation.High)
                .opacity(this.spriteOpacityForSlot(this.scene.leftSprite))
                .hitTestBehavior(HitTestMode.None)
            }
          }
          .layoutWeight(1)
          .height('100%')
          .justifyContent(FlexAlign.End)
          .alignItems(HorizontalAlign.Center)
          .hitTestBehavior(HitTestMode.None)

          Column() {
            if (this.centerSpriteSrc !== null) {
              Image(this.centerSpriteSrc)
                .height('96%')
                .objectFit(ImageFit.Contain)
                .interpolation(ImageInterpolation.High)
                .opacity(this.spriteOpacityForSlot(this.scene.centerSprite))
                .hitTestBehavior(HitTestMode.None)
            }
          }
          .layoutWeight(1.2)
          .height('100%')
          .justifyContent(FlexAlign.End)
          .alignItems(HorizontalAlign.Center)
          .hitTestBehavior(HitTestMode.None)

          Column() {
            if (this.rightSpriteSrc !== null) {
              Image(this.rightSpriteSrc)
                .height('92%')
                .objectFit(ImageFit.Contain)
                .interpolation(ImageInterpolation.High)
                .opacity(this.spriteOpacityForSlot(this.scene.rightSprite))
                .hitTestBehavior(HitTestMode.None)
            }
          }
          .layoutWeight(1)
          .height('100%')
          .justifyContent(FlexAlign.End)
          .alignItems(HorizontalAlign.Center)
          .hitTestBehavior(HitTestMode.None)
        }
        .width('100%')
        .height('90%')
        .padding({ left: 24, right: 24, bottom: 26 })
        .translate({ x: this.stageOffsetX * 0.6, y: this.stageOffsetY * 0.6 })
        .hitTestBehavior(HitTestMode.None)
      }

      // Layer 3.5: Flash / Fade Screen Transition Overlay
      if (this.flashOpacity > 0.01) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(this.flashColor)
          .opacity(this.flashOpacity)
          .hitTestBehavior(HitTestMode.None)
          .zIndex(15)
      }

      // Layer 3.8: Video Cutscene Player (when script triggers [video])
      if (this.activeVideoUri.length > 0) {
        Stack({ alignContent: Alignment.TopEnd }) {
          Video({ src: this.activeVideoUri })
            .autoPlay(true)
            .controls(false)
            .objectFit(ImageFit.Contain)
            .width('100%')
            .height('100%')
            .onFinish(() => {
              this.activeVideoUri = '';
              this.advanceScene();
            })
          Button('跳过影片 »')
            .height(32)
            .fontSize(12)
            .backgroundColor('#AA131726')
            .fontColor('#FFFFFF')
            .margin({ top: 14, right: 16 })
            .onClick(() => {
              this.activeVideoUri = '';
              this.advanceScene();
            })
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#000000')
        .zIndex(40)
      }

      // Layer 4: Interactive Branch Choice Overlay
      if (this.scene !== null && this.scene.activeChoices.length > 0) {
        Column({ space: 12 }) {
          ForEach(this.scene.activeChoices, (choice: VnChoiceOption, idx: number) => {
            Button(choice.text)
              .width('58%')
              .height(44)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .backgroundColor('#EE181D34')
              .fontColor('#FFFFFF')
              .border({ width: 1.5, color: '#FF6B9E' })
              .borderRadius(12)
              .onClick(() => this.chooseOption(idx))
          }, (c: VnChoiceOption, idx: number) => `${c.targetLabel}_${idx}`)
        }
        .width('100%')
        .height('100%')
        .padding({ top: 48, bottom: 168 })
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .zIndex(20)
      }

      // Layer 5: Top Status Strip
      if (!this.hideHud) {
        Row({ space: 8 }) {
          Button('← 退出')
            .height(30)
            .fontSize(11)
            .backgroundColor('#AA131726')
            .fontColor('#FFFFFF')
            .onClick(() => router.back())

          Text(`${this.game?.zhName ?? 'Galgame'} · ${this.visualSourceLabel}`)
            .fontSize(12)
            .fontColor('#DCE3FF')
            .backgroundColor('#99131726')
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(8)

          Blank()

          Button('🖼 鉴赏')
            .height(28)
            .fontSize(11)
            .backgroundColor('#AA1C2238')
            .fontColor('#DCE3FF')
            .onClick(() => {
              this.showGalleryModal = true;
            })

          Button('⚙ 设置')
            .height(28)
            .fontSize(11)
            .backgroundColor('#AA1C2238')
            .fontColor('#DCE3FF')
            .onClick(() => {
              this.showSettingsModal = true;
            })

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
        .zIndex(12)
      }

      // Layer 6: PC-Style Visual Novel Dialogue Box & Quick Action Bar
      if (!this.hideHud && this.scene !== null) {
        Column({ space: 8 }) {
          Row({ space: 8 }) {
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
            if (this.hasVoiceOnLine) {
              Button('🔊 重播语音')
                .height(24)
                .fontSize(10)
                .backgroundColor('#332EE59D')
                .fontColor('#2EE59D')
                .borderRadius(6)
                .onClick(() => {
                  this.audio?.replayLastVoice();
                })
            }
          }
          .width('100%')

          Text(this.displayedText + (this.isTyping ? '▌' : ''))
            .fontSize(16)
            .lineHeight(24)
            .fontColor('#F5F7FF')
            .width('100%')
            .constraintSize({ minHeight: 54 })
            .onClick(() => this.handlePrimaryTap())

          Row({ space: 6 }) {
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
        .backgroundColor('#DD121626')
        .borderRadius(16)
        .border({ width: 1, color: '#44FFFFFF' })
        .alignItems(HorizontalAlign.Start)
        .zIndex(10)
        .onClick(() => this.handlePrimaryTap())
      }

      // Layer 7: Backlog Overlay (with per-line voice replay)
      if (this.showBacklog && this.scene !== null) {
        Column({ space: 10 }) {
          Row() {
            Text('📜 对话回看 (Backlog · 上滑快速呼出)')
              .fontSize(15)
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
                Row({ space: 8 }) {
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
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)

                  if (item.voiceAsset.length > 0) {
                    Button('🔊')
                      .height(28)
                      .width(36)
                      .fontSize(12)
                      .backgroundColor('#28304F')
                      .onClick(() => {
                        const src = this.resolver?.resolveAudio(item.voiceAsset, 'voice');
                        if (src !== null && src !== undefined) {
                          this.audio?.playVoice(src);
                        }
                      })
                  }
                }
                .width('100%')
                .padding(8)
                .backgroundColor('#181C2B')
                .borderRadius(8)
              }
            }, (item: VnBacklogEntry, idx: number) => `${item.commandIndex}_${idx}`)
          }
          .layoutWeight(1)
        }
        .width('84%')
        .height('80%')
        .padding(16)
        .backgroundColor('#F2101320')
        .borderRadius(16)
        .margin({ bottom: 36 })
        .zIndex(30)
      }

      // Layer 8: 12-Slot Save / Load Modal (opaque scrim prevents dialogue bleed-through)
      if (this.showSaveModal) {
        Stack({ alignContent: Alignment.Center }) {
          Column({ space: 10 }) {
            Row() {
              Text(this.saveModalMode === 'save' ? '💾 存档位 (12 槽位 · 自动同步 Steam Cloud)' : '📂 读取存档 (12 槽位)')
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
              ForEach([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11], (slotId: number) => {
                GridItem() {
                  this.buildSlotTile(slotId)
                }
              }, (slotId: number) => `slot_${slotId}_${this.saveSlots.length}`)
            }
            .columnsTemplate('1fr 1fr 1fr 1fr')
            .rowsGap(8)
            .columnsGap(8)
            .layoutWeight(1)
          }
          .width('88%')
          .height('80%')
          .padding(16)
          .backgroundColor('#FA121626')
          .borderRadius(16)
          .border({ width: 1, color: '#44FFFFFF' })
          .margin({ top: 36 })
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#B8080A12')
        .zIndex(30)
      }

      // Layer 9: In-Game PC Config Modal (opaque scrim + clean top clearance)
      if (this.showSettingsModal) {
        Stack({ alignContent: Alignment.Center }) {
          Column({ space: 8 }) {
            Row() {
              Text('⚙ 游戏内设置 (PC 级体验配置)')
                .fontSize(15)
                .fontWeight(FontWeight.Bold)
                .fontColor('#FFFFFF')
                .layoutWeight(1)
              Button('完成')
                .height(30)
                .fontSize(12)
                .backgroundColor('#7C5CFF')
                .onClick(() => {
                  this.applyLiveAudioVolumes();
                  this.showSettingsModal = false;
                })
            }
            .width('100%')

            Row({ space: 12 }) {
              Text(`文字速度：${this.textSpeedCps >= 115 ? '瞬间' : `${this.textSpeedCps} 字/秒`}`)
                .fontSize(12)
                .fontColor('#DCE3FF')
                .width(140)
              Slider({ value: this.textSpeedCps, min: 15, max: 120, step: 5 })
                .layoutWeight(1)
                .onChange((v: number) => {
                  this.textSpeedCps = Math.round(v);
                })
            }
            .width('100%')

            Row({ space: 12 }) {
              Text(`Auto 间隔：${this.autoDelaySec.toFixed(1)} 秒`)
                .fontSize(12)
                .fontColor('#DCE3FF')
                .width(140)
              Slider({ value: this.autoDelaySec * 10, min: 10, max: 50, step: 2 })
                .layoutWeight(1)
                .onChange((v: number) => {
                  this.autoDelaySec = v / 10;
                })
            }
            .width('100%')

            Row({ space: 12 }) {
              Text(`BGM 音量：${this.bgmVol}%`)
                .fontSize(12)
                .fontColor('#DCE3FF')
                .width(140)
              Slider({ value: this.bgmVol, min: 0, max: 100, step: 2 })
                .layoutWeight(1)
                .onChange((v: number) => {
                  this.bgmVol = Math.round(v);
                  this.applyLiveAudioVolumes();
                })
            }
            .width('100%')

            Row({ space: 12 }) {
              Text(`语音 (CV) 音量：${this.voiceVol}%`)
                .fontSize(12)
                .fontColor('#DCE3FF')
                .width(140)
              Slider({ value: this.voiceVol, min: 0, max: 100, step: 2 })
                .layoutWeight(1)
                .onChange((v: number) => {
                  this.voiceVol = Math.round(v);
                  this.applyLiveAudioVolumes();
                })
            }
            .width('100%')

            Row({ space: 12 }) {
              Text(`音效 (SE) 音量：${this.seVol}%`)
                .fontSize(12)
                .fontColor('#DCE3FF')
                .width(140)
              Slider({ value: this.seVol, min: 0, max: 100, step: 2 })
                .layoutWeight(1)
                .onChange((v: number) => {
                  this.seVol = Math.round(v);
                  this.applyLiveAudioVolumes();
                })
            }
            .width('100%')

            Row({ space: 10 }) {
              Text('画面比例模式：')
                .fontSize(12)
                .fontColor('#DCE3FF')
              Button(this.coverFitMode ? '铺满全面屏 (Cover) ✓' : '铺满全面屏 (Cover)')
                .height(28)
                .fontSize(11)
                .backgroundColor(this.coverFitMode ? '#7C5CFF' : '#252B46')
                .onClick(() => {
                  this.coverFitMode = true;
                })
              Button(!this.coverFitMode ? '原版 16:9 无裁剪 ✓' : '原版 16:9 无裁剪')
                .height(28)
                .fontSize(11)
                .backgroundColor(!this.coverFitMode ? '#7C5CFF' : '#252B46')
                .onClick(() => {
                  this.coverFitMode = false;
                })
            }
            .width('100%')
          }
          .width('78%')
          .padding(16)
          .backgroundColor('#FA121626')
          .borderRadius(16)
          .border({ width: 1, color: '#44FFFFFF' })
          .margin({ top: 38 })
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#B8080A12')
        .zIndex(32)
      }

      // Layer 10: CG Gallery Viewer Modal
      if (this.showGalleryModal) {
        Column({ space: 10 }) {
          Row() {
            Text(`🖼 CG 鉴赏室 (${this.galleryItems.length} 张可用)`)
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
              .layoutWeight(1)
            Button('关闭')
              .height(30)
              .fontSize(12)
              .backgroundColor('#2C334E')
              .onClick(() => {
                this.galleryPreviewSrc = null;
                this.showGalleryModal = false;
              })
          }
          .width('100%')

          if (this.galleryPreviewSrc !== null) {
            Stack({ alignContent: Alignment.BottomEnd }) {
              Image(this.galleryPreviewSrc)
                .width('100%')
                .height('100%')
                .objectFit(ImageFit.Contain)
                .onClick(() => {
                  this.galleryPreviewSrc = null;
                })
              Text('点击图片返回缩略图')
                .fontSize(11)
                .fontColor('#FFFFFF')
                .backgroundColor('#AA000000')
                .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                .borderRadius(6)
                .margin(10)
            }
            .layoutWeight(1)
            .width('100%')
            .backgroundColor('#000000')
            .borderRadius(10)
          } else {
            Grid() {
              ForEach(this.galleryItems, (item: GalleryAssetItem) => {
                GridItem() {
                  Column({ space: 4 }) {
                    Image(item.source)
                      .width('100%')
                      .height(90)
                      .objectFit(ImageFit.Cover)
                      .borderRadius(8)
                    Text(item.label)
                      .fontSize(11)
                      .fontColor('#DCE3FF')
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .padding(6)
                  .backgroundColor('#181C2B')
                  .borderRadius(10)
                  .onClick(() => {
                    this.galleryPreviewSrc = item.source;
                  })
                }
              }, (item: GalleryAssetItem) => item.id)
            }
            .columnsTemplate('1fr 1fr 1fr')
            .rowsGap(10)
            .columnsGap(10)
            .layoutWeight(1)
          }
        }
        .width('88%')
        .height('82%')
        .padding(16)
        .backgroundColor('#F4101320')
        .borderRadius(16)
        .margin({ bottom: 28 })
        .zIndex(34)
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
      .padding({ left: 9, right: 9 })
      .backgroundColor(active ? '#7C5CFF' : '#252B46')
      .fontColor('#FFFFFF')
      .borderRadius(8)
      .onClick(onTap)
  }

  @Builder
  private buildSlotTile(slotId: number) {
    Column({ space: 3 }) {
      Text(`槽位 ${slotId + 1}`)
        .fontSize(12)
        .fontWeight(FontWeight.Bold)
        .fontColor('#7CA6FF')
      Text(this.findSlotPreview(slotId))
        .fontSize(10)
        .fontColor('#D1D7EC')
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(70)
    .padding(8)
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
