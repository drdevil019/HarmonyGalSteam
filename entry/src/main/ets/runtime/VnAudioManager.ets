// Multi-Channel Visual Novel Audio Engine (HarmonyOS @kit.MediaKit AVPlayer)
// Supports independent BGM (looping), Voice (CV with replay), and SE channels
// for both extracted Steam game audio (.ogg/.wav/.mp3/.m4a) and bundled rawfile audio.

import { media } from '@kit.MediaKit';
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { Logger } from '../common/Logger';

interface ChannelPlayer {
  player: media.AVPlayer | null;
  currentKey: string;
  openFd: number;
  isRawFd: boolean;
  rawPath: string;
  loop: boolean;
  volume: number;
}

export class VnAudioManager {
  private ctx: common.UIAbilityContext;
  private bgm: ChannelPlayer = { player: null, currentKey: '', openFd: -1, isRawFd: false, rawPath: '', loop: true, volume: 0.72 };
  private voice: ChannelPlayer = { player: null, currentKey: '', openFd: -1, isRawFd: false, rawPath: '', loop: false, volume: 0.95 };
  private se: ChannelPlayer = { player: null, currentKey: '', openFd: -1, isRawFd: false, rawPath: '', loop: false, volume: 0.80 };
  private lastVoiceSource: string = '';

  constructor(ctx: common.UIAbilityContext) {
    this.ctx = ctx;
  }

  setVolumes(bgmVol: number, voiceVol: number, seVol: number): void {
    this.bgm.volume = Math.max(0, Math.min(1, bgmVol));
    this.voice.volume = Math.max(0, Math.min(1, voiceVol));
    this.se.volume = Math.max(0, Math.min(1, seVol));
    try {
      this.bgm.player?.setVolume(this.bgm.volume);
      this.voice.player?.setVolume(this.voice.volume);
      this.se.player?.setVolume(this.se.volume);
    } catch (_e) {
      // Ignore if player not yet prepared
    }
  }

  async playBgm(sourcePath: string): Promise<void> {
    if (sourcePath.length === 0 || this.bgm.currentKey === sourcePath) {
      return;
    }
    this.bgm.currentKey = sourcePath;
    await this.playOnChannel(this.bgm, sourcePath, true);
  }

  async stopBgm(): Promise<void> {
    this.bgm.currentKey = '';
    await this.stopChannel(this.bgm);
  }

  async playVoice(sourcePath: string): Promise<void> {
    if (sourcePath.length === 0) {
      return;
    }
    this.lastVoiceSource = sourcePath;
    this.voice.currentKey = sourcePath;
    await this.playOnChannel(this.voice, sourcePath, false);
  }

  async replayLastVoice(): Promise<boolean> {
    if (this.lastVoiceSource.length === 0) {
      return false;
    }
    await this.playOnChannel(this.voice, this.lastVoiceSource, false);
    return true;
  }

  hasLastVoice(): boolean {
    return this.lastVoiceSource.length > 0;
  }

  async stopVoice(): Promise<void> {
    this.voice.currentKey = '';
    await this.stopChannel(this.voice);
  }

  async playSe(sourcePath: string): Promise<void> {
    if (sourcePath.length === 0) {
      return;
    }
    this.se.currentKey = sourcePath;
    await this.playOnChannel(this.se, sourcePath, false);
  }

  private closeChannelFd(ch: ChannelPlayer): void {
    if (ch.isRawFd && ch.rawPath.length > 0) {
      try {
        this.ctx.resourceManager.closeRawFdSync(ch.rawPath);
      } catch (_e) {
        // ignore
      }
      ch.isRawFd = false;
      ch.rawPath = '';
      ch.openFd = -1;
    } else if (ch.openFd >= 0) {
      try {
        fileIo.closeSync(ch.openFd);
      } catch (_e) {
        // ignore
      }
      ch.openFd = -1;
    }
  }

  private async stopChannel(ch: ChannelPlayer): Promise<void> {
    if (ch.player !== null) {
      try {
        await ch.player.reset();
      } catch (_e) {
        // ignore
      }
    }
    this.closeChannelFd(ch);
  }

  private async playOnChannel(ch: ChannelPlayer, sourcePath: string, loop: boolean): Promise<void> {
    try {
      ch.loop = loop;
      if (ch.player === null) {
        const av = await media.createAVPlayer();
        av.on('stateChange', (state: string) => {
          if (state === 'initialized') {
            av.prepare().catch((err: Error) => {
              Logger.warn('VnAudio', `prepare failed: ${Logger.formatError(err)}`);
            });
          } else if (state === 'prepared') {
            av.loop = ch.loop;
            av.setVolume(ch.volume);
            av.play().catch((err: Error) => {
              Logger.warn('VnAudio', `play failed: ${Logger.formatError(err)}`);
            });
          }
        });
        av.on('error', (err) => {
          Logger.warn('VnAudio', `AVPlayer error (${sourcePath}): ${Logger.formatError(err)}`);
        });
        ch.player = av;
      } else {
        await ch.player.reset();
      }

      this.closeChannelFd(ch);

      if (sourcePath.startsWith('rawfile://')) {
        const rawRel = sourcePath.substring('rawfile://'.length);
        const rawFd = this.ctx.resourceManager.getRawFdSync(rawRel);
        ch.isRawFd = true;
        ch.rawPath = rawRel;
        ch.openFd = rawFd.fd;
        ch.player.fdSrc = {
          fd: rawFd.fd,
          offset: rawFd.offset,
          length: rawFd.length
        };
      } else {
        const f = fileIo.openSync(sourcePath, fileIo.OpenMode.READ_ONLY);
        const stat = fileIo.statSync(sourcePath);
        ch.isRawFd = false;
        ch.openFd = f.fd;
        ch.player.fdSrc = {
          fd: f.fd,
          offset: 0,
          length: stat.size
        };
      }
    } catch (err) {
      Logger.warn('VnAudio', `Channel play failed (${sourcePath}): ${Logger.formatError(err)}`);
    }
  }

  async releaseAll(): Promise<void> {
    const channels: ChannelPlayer[] = [this.bgm, this.voice, this.se];
    for (let i = 0; i < channels.length; i++) {
      const ch = channels[i];
      if (ch.player !== null) {
        try {
          await ch.player.release();
        } catch (_e) {
          // ignore
        }
        ch.player = null;
      }
      this.closeChannelFd(ch);
    }
  }
}
