// Unified Multi-Dialect Visual Novel Script Compiler & Runtime VM (Pure Strict ArkTS)
// Supports Kirikiri KAG3 (.ks & @tag & multi-file jump/call), Ren'Py (.rpy with define/image/voice/with),
// ONScripter (0.txt / nscript.dat), and KirikiriZ PSB-transpiled KAG3 scripts
// with dialogue, backgrounds, sprites, BGM/Voice/SE, visual effects, video cutscenes, choices, variables,
// subroutine call stack, backlog with voice replay, and instant save/load.

import {
  VnBacklogEntry,
  VnChoiceOption,
  VnCommandType,
  VnSceneState,
  VnScriptCommand
} from '../model/GalgameModels';

export interface VnCallFrame {
  scriptName: string;
  commands: VnScriptCommand[];
  labelIndex: Map<string, number>;
  returnIndex: number;
}

export class VnScriptCompiler {
  static detectDialect(scriptText: string, filename: string = ''): string {
    const lowerName = filename.toLowerCase();
    if (lowerName.endsWith('.ast') || /^\s*ast\s*=\s*\{/m.test(scriptText) || /^\s*block_\d+\s*=\s*\{/m.test(scriptText)) {
      return 'artemis';
    }
    if (lowerName.endsWith('.rpy') || lowerName.endsWith('.rpyc')) {
      return 'renpy';
    }
    if (lowerName.endsWith('0.txt') || lowerName.endsWith('.ons') || lowerName.endsWith('nscript.dat')) {
      return 'onscripter';
    }
    if (lowerName.endsWith('.ks') || scriptText.includes('[bg ') || scriptText.includes('[p]') || /^@(bg|playbgm|chara_show|jump)\b/m.test(scriptText)) {
      return 'kirikiri';
    }
    if (/^\s*label\s+\w+\s*:/m.test(scriptText)) {
      return 'renpy';
    }
    if (/^\s*(bg|ld|select|goto|gosub)\s+/m.test(scriptText)) {
      return 'onscripter';
    }
    return 'kirikiri';
  }

  static compile(scriptText: string, filename: string = ''): VnScriptCommand[] {
    const dialect = VnScriptCompiler.detectDialect(scriptText, filename);
    if (dialect === 'artemis') {
      return VnScriptCompiler.compileArtemisAst(scriptText);
    }
    if (dialect === 'renpy') {
      return VnScriptCompiler.compileRenPy(scriptText);
    }
    if (dialect === 'onscripter') {
      return VnScriptCompiler.compileOnscripter(scriptText);
    }
    return VnScriptCompiler.compileKirikiriKag(scriptText);
  }

  private static makeCmd(index: number, type: VnCommandType): VnScriptCommand {
    return {
      index: index,
      type: type,
      speaker: '',
      text: '',
      asset: '',
      slot: 'center',
      targetLabel: '',
      varName: '',
      varValue: '',
      choices: []
    };
  }

  private static parseTagAttrs(attrText: string): Map<string, string> {
    const attrs = new Map<string, string>();
    const regex = /(\w+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s\]]+))/g;
    let m: RegExpExecArray | null = regex.exec(attrText);
    while (m !== null) {
      const key = m[1].toLowerCase();
      const val = m[2] !== undefined ? m[2] : (m[3] !== undefined ? m[3] : (m[4] ?? ''));
      attrs.set(key, val);
      m = regex.exec(attrText);
    }
    return attrs;
  }

  // Kirikiri KAG3 (.ks) compiler (supports both [tag ...] and @tag ... syntax)
  static compileKirikiriKag(scriptText: string): VnScriptCommand[] {
    const commands: VnScriptCommand[] = [];
    const lines = scriptText.split(/\r?\n/);
    let pendingChoices: VnChoiceOption[] = [];

    const flushChoices = (): void => {
      if (pendingChoices.length > 0) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.CHOICE);
        cmd.choices = pendingChoices.slice();
        commands.push(cmd);
        pendingChoices = [];
      }
    };

    const emitKagTag = (tagRaw: string, attrText: string): void => {
      const tag = tagRaw.toLowerCase();
      const attrs = attrText.length > 0 ? VnScriptCompiler.parseTagAttrs(attrText) : new Map<string, string>();

      if (tag === 'choice' || tag === 'link') {
        pendingChoices.push({
          text: attrs.get('text') ?? '继续',
          targetLabel: (attrs.get('target') ?? '').replace(/^\*/, ''),
          conditionVar: attrs.get('cond') ?? ''
        });
        return;
      }
      if (tag === 's') {
        flushChoices();
        return;
      }
      if (tag === 'cm' || tag === 'er' || tag === 'wait' || tag === 'wt' || tag === 'wb' || tag === 'ws' || tag === 'trans') {
        return;
      }

      flushChoices();
      if (tag === 'bg' || tag === 'image' || tag === 'cg') {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.BACKGROUND);
        cmd.asset = attrs.get('storage') ?? attrs.get('file') ?? '';
        commands.push(cmd);
      } else if (tag === 'chara_show' || tag === 'fg' || tag === 'ld' || tag === 'stand') {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.SPRITE);
        cmd.speaker = attrs.get('name') ?? '';
        cmd.slot = attrs.get('slot') ?? attrs.get('pos') ?? 'center';
        cmd.asset = attrs.get('storage') ?? attrs.get('file') ?? '';
        commands.push(cmd);
      } else if (tag === 'chara_hide' || tag === 'chara_hide_all' || tag === 'cl' || tag === 'freeimage') {
        commands.push(VnScriptCompiler.makeCmd(commands.length, VnCommandType.CLEAR_SPRITES));
      } else if (tag === 'bgm' || tag === 'playbgm' || tag === 'fadeinbgm' || tag === 'xchgbgm') {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.BGM);
        cmd.asset = attrs.get('storage') ?? '';
        commands.push(cmd);
      } else if (tag === 'stopbgm' || tag === 'fadeoutbgm') {
        commands.push(VnScriptCompiler.makeCmd(commands.length, VnCommandType.STOP_BGM));
      } else if (tag === 'voice' || tag === 'playvoice' || tag === 'playse' || tag === 'se') {
        const isVoice = tag === 'voice' || tag === 'playvoice';
        const cmd = VnScriptCompiler.makeCmd(
          commands.length,
          isVoice ? VnCommandType.VOICE : VnCommandType.SE
        );
        cmd.asset = attrs.get('storage') ?? attrs.get('file') ?? '';
        commands.push(cmd);
      } else if (tag === 'quake' || tag === 'shake' || tag === 'flash' || tag === 'effect' || tag === 'fadeout') {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.EFFECT);
        cmd.asset = tag === 'effect' ? (attrs.get('type') ?? 'flash') : tag;
        commands.push(cmd);
      } else if (tag === 'video' || tag === 'playvideo') {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.VIDEO);
        cmd.asset = attrs.get('storage') ?? '';
        commands.push(cmd);
      } else if (tag === 'jump') {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.JUMP);
        cmd.targetLabel = (attrs.get('target') ?? '').replace(/^\*/, '');
        cmd.asset = attrs.get('storage') ?? '';
        commands.push(cmd);
      } else if (tag === 'call') {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.CALL);
        cmd.targetLabel = (attrs.get('target') ?? '').replace(/^\*/, '');
        cmd.asset = attrs.get('storage') ?? '';
        commands.push(cmd);
      } else if (tag === 'return') {
        commands.push(VnScriptCompiler.makeCmd(commands.length, VnCommandType.RETURN));
      } else if (tag === 'set' || tag === 'eval') {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.SET_VAR);
        cmd.varName = attrs.get('var') ?? '';
        cmd.varValue = attrs.get('value') ?? '';
        commands.push(cmd);
      } else if (tag === 'if') {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.IF_JUMP);
        cmd.varName = attrs.get('var') ?? '';
        cmd.varValue = attrs.get('eq') ?? '';
        cmd.targetLabel = (attrs.get('target') ?? '').replace(/^\*/, '');
        commands.push(cmd);
      } else if (tag === 'unlock_achievement') {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.UNLOCK_ACHIEVEMENT);
        cmd.asset = attrs.get('id') ?? '';
        commands.push(cmd);
      } else if (tag === 'end') {
        commands.push(VnScriptCompiler.makeCmd(commands.length, VnCommandType.END));
      }
    };

    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].trim();
      if (line.length === 0 || line.startsWith(';') || line.startsWith('//')) {
        continue;
      }

      if (line.startsWith('*')) {
        flushChoices();
        const labelName = line.substring(1).split('|')[0].trim();
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.LABEL);
        cmd.targetLabel = labelName;
        commands.push(cmd);
        continue;
      }

      if (line.startsWith('@')) {
        const inner = line.substring(1).trim();
        const spaceIdx = inner.indexOf(' ');
        const tag = spaceIdx >= 0 ? inner.substring(0, spaceIdx) : inner;
        const rest = spaceIdx >= 0 ? inner.substring(spaceIdx + 1) : '';
        emitKagTag(tag, rest);
        continue;
      }

      if (line.startsWith('[') && line.endsWith(']') && !line.includes('][') && !line.startsWith('[r]')) {
        const inner = line.substring(1, line.length - 1).trim();
        const spaceIdx = inner.indexOf(' ');
        const tag = spaceIdx >= 0 ? inner.substring(0, spaceIdx) : inner;
        const rest = spaceIdx >= 0 ? inner.substring(spaceIdx + 1) : '';
        emitKagTag(tag, rest);
        continue;
      }

      // Dialogue line: strip inline KAG control tags while converting [r] to newline
      flushChoices();
      const cleaned = line
        .replace(/\[r\]/gi, '\n')
        .replace(/\[ruby\s+[^\]]*\]/gi, '')
        .replace(/\[p\]|\[l\]|\[cm\]|\[er\]|\[np\]/gi, '')
        .trim();
      if (cleaned.length === 0) {
        continue;
      }
      const speakerMatch = /^【([^】]+)】(.*)$/s.exec(cleaned);
      const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.DIALOGUE);
      if (speakerMatch !== null) {
        cmd.speaker = speakerMatch[1].trim();
        cmd.text = speakerMatch[2].trim();
      } else {
        cmd.speaker = '';
        cmd.text = cleaned;
      }
      commands.push(cmd);
    }

    flushChoices();
    return commands;
  }

  // Ren'Py (.rpy) script compiler (supports define Character, image aliases, hide, voice, sound, with effects, call/return)
  static compileRenPy(scriptText: string): VnScriptCommand[] {
    const commands: VnScriptCommand[] = [];
    const lines = scriptText.split(/\r?\n/);
    const charDefs: Map<string, string> = new Map<string, string>();
    const imageDefs: Map<string, string> = new Map<string, string>();
    let inMenu = false;
    let menuChoices: VnChoiceOption[] = [];

    const flushMenu = (): void => {
      if (menuChoices.length > 0) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.CHOICE);
        cmd.choices = menuChoices.slice();
        commands.push(cmd);
        menuChoices = [];
      }
      inMenu = false;
    };

    for (let i = 0; i < lines.length; i++) {
      const raw = lines[i];
      const line = raw.trim();
      if (line.length === 0 || line.startsWith('#')) {
        continue;
      }

      // define e = Character("Eileen", ...)
      const defChar = /^define\s+(\w+)\s*=\s*Character\s*\(\s*["']([^"']+)["']/.exec(line);
      if (defChar !== null) {
        charDefs.set(defChar[1], defChar[2]);
        continue;
      }

      // image bg room = "images/bg_room.jpg"
      const defImg = /^image\s+([\w\s-]+?)\s*=\s*["']([^"']+)["']/.exec(line);
      if (defImg !== null) {
        imageDefs.set(defImg[1].trim().replace(/\s+/g, ' '), defImg[2]);
        continue;
      }

      if (inMenu) {
        const choiceHeader = /^"([^"]+)"\s*:$/.exec(line);
        if (choiceHeader !== null) {
          let target = '';
          if (i + 1 < lines.length) {
            const nextTrim = lines[i + 1].trim();
            const jmp = /^jump\s+(\w+)/.exec(nextTrim);
            if (jmp !== null) {
              target = jmp[1];
              i++;
            }
          }
          menuChoices.push({ text: choiceHeader[1], targetLabel: target, conditionVar: '' });
          continue;
        } else {
          flushMenu();
        }
      }

      const labelM = /^label\s+(\w+)\s*:/.exec(line);
      if (labelM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.LABEL);
        cmd.targetLabel = labelM[1];
        commands.push(cmd);
        continue;
      }

      if (line === 'menu:') {
        inMenu = true;
        continue;
      }

      const sceneM = /^scene\s+([\w\s-]+?)(?:\s+with\s+(\w+))?$/.exec(line);
      if (sceneM !== null) {
        const key = sceneM[1].trim().replace(/\s+/g, ' ');
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.BACKGROUND);
        cmd.asset = imageDefs.get(key) ?? key.replace(/^bg\s+/i, '');
        commands.push(cmd);
        commands.push(VnScriptCompiler.makeCmd(commands.length, VnCommandType.CLEAR_SPRITES));
        if (sceneM[2] !== undefined) {
          const fx = VnScriptCompiler.makeCmd(commands.length, VnCommandType.EFFECT);
          fx.asset = sceneM[2].toLowerCase();
          commands.push(fx);
        }
        continue;
      }

      const showM = /^show\s+([\w-]+)(?:\s+([\w-]+))?(?:\s+at\s+(left|center|right))?(?:\s+with\s+(\w+))?/.exec(line);
      if (showM !== null) {
        const fullKey = showM[2] !== undefined && showM[2] !== 'at' && showM[2] !== 'with'
          ? `${showM[1]} ${showM[2]}`
          : showM[1];
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.SPRITE);
        cmd.asset = imageDefs.get(fullKey) ?? imageDefs.get(showM[1]) ?? showM[1];
        cmd.slot = showM[3] ?? 'center';
        commands.push(cmd);
        continue;
      }

      if (/^hide\s+\w+/.test(line)) {
        commands.push(VnScriptCompiler.makeCmd(commands.length, VnCommandType.CLEAR_SPRITES));
        continue;
      }

      const withM = /^with\s+(\w+)/.exec(line);
      if (withM !== null) {
        const fx = VnScriptCompiler.makeCmd(commands.length, VnCommandType.EFFECT);
        fx.asset = withM[1].toLowerCase();
        commands.push(fx);
        continue;
      }

      const musicM = /^play\s+music\s+["']([^"']+)["']/.exec(line);
      if (musicM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.BGM);
        cmd.asset = musicM[1];
        commands.push(cmd);
        continue;
      }

      if (/^stop\s+music\b/.test(line)) {
        commands.push(VnScriptCompiler.makeCmd(commands.length, VnCommandType.STOP_BGM));
        continue;
      }

      const soundM = /^play\s+sound\s+["']([^"']+)["']/.exec(line);
      if (soundM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.SE);
        cmd.asset = soundM[1];
        commands.push(cmd);
        continue;
      }

      const voiceM = /^voice\s+["']([^"']+)["']/.exec(line);
      if (voiceM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.VOICE);
        cmd.asset = voiceM[1];
        commands.push(cmd);
        continue;
      }

      const jumpM = /^jump\s+(\w+)/.exec(line);
      if (jumpM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.JUMP);
        cmd.targetLabel = jumpM[1];
        commands.push(cmd);
        continue;
      }

      const callM = /^call\s+(\w+)/.exec(line);
      if (callM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.CALL);
        cmd.targetLabel = callM[1];
        commands.push(cmd);
        continue;
      }

      const setM = /^\$\s*(\w+)\s*=\s*"?([^"]+)"?/.exec(line);
      if (setM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.SET_VAR);
        cmd.varName = setM[1];
        cmd.varValue = setM[2].trim();
        commands.push(cmd);
        continue;
      }

      if (line === 'return') {
        commands.push(VnScriptCompiler.makeCmd(commands.length, VnCommandType.RETURN));
        continue;
      }

      const spkM = /^([\w\u4e00-\u9fa5]+)\s+"([^"]+)"/.exec(line);
      if (spkM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.DIALOGUE);
        cmd.speaker = charDefs.get(spkM[1]) ?? spkM[1];
        cmd.text = spkM[2].replace(/\\n/g, '\n');
        commands.push(cmd);
        continue;
      }

      const narM = /^"([^"]+)"/.exec(line);
      if (narM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.DIALOGUE);
        cmd.text = narM[1].replace(/\\n/g, '\n');
        commands.push(cmd);
      }
    }
    flushMenu();
    return commands;
  }

  // ONScripter (0.txt / nscript.dat) script compiler
  static compileOnscripter(scriptText: string): VnScriptCommand[] {
    const commands: VnScriptCommand[] = [];
    const lines = scriptText.split(/\r?\n/);

    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].trim();
      if (line.length === 0 || line.startsWith(';')) {
        continue;
      }
      if (line.startsWith('*')) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.LABEL);
        cmd.targetLabel = line.substring(1).trim();
        commands.push(cmd);
        continue;
      }
      const bgM = /^bg\s+"([^"]+)"/i.exec(line);
      if (bgM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.BACKGROUND);
        cmd.asset = bgM[1];
        commands.push(cmd);
        continue;
      }
      const ldM = /^ld\s+([lcr])\s*,\s*"([^"]+)"/i.exec(line);
      if (ldM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.SPRITE);
        const pos = ldM[1].toLowerCase();
        cmd.slot = pos === 'l' ? 'left' : (pos === 'r' ? 'right' : 'center');
        cmd.asset = ldM[2];
        commands.push(cmd);
        continue;
      }
      if (/^(cl\s+[alcr]|csp\b)/i.test(line)) {
        commands.push(VnScriptCompiler.makeCmd(commands.length, VnCommandType.CLEAR_SPRITES));
        continue;
      }
      const bgmM = /^bgm\s+"([^"]+)"/i.exec(line);
      if (bgmM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.BGM);
        cmd.asset = bgmM[1];
        commands.push(cmd);
        continue;
      }
      if (/^bgmstop\b/i.test(line)) {
        commands.push(VnScriptCompiler.makeCmd(commands.length, VnCommandType.STOP_BGM));
        continue;
      }
      const dwaveM = /^dwave\s+\d+\s*,\s*"([^"]+)"/i.exec(line);
      if (dwaveM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.VOICE);
        cmd.asset = dwaveM[1];
        commands.push(cmd);
        continue;
      }
      if (/^quake\b/i.test(line)) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.EFFECT);
        cmd.asset = 'quake';
        commands.push(cmd);
        continue;
      }
      const gotoM = /^goto\s+\*(\w+)/i.exec(line);
      if (gotoM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.JUMP);
        cmd.targetLabel = gotoM[1];
        commands.push(cmd);
        continue;
      }
      const gosubM = /^gosub\s+\*(\w+)/i.exec(line);
      if (gosubM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.CALL);
        cmd.targetLabel = gosubM[1];
        commands.push(cmd);
        continue;
      }
      if (line.toLowerCase() === 'return') {
        commands.push(VnScriptCompiler.makeCmd(commands.length, VnCommandType.RETURN));
        continue;
      }
      if (line.toLowerCase().startsWith('select ')) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.CHOICE);
        const pairRegex = /"([^"]+)"\s*,\s*\*(\w+)/g;
        let m: RegExpExecArray | null = pairRegex.exec(line);
        while (m !== null) {
          cmd.choices.push({ text: m[1], targetLabel: m[2], conditionVar: '' });
          m = pairRegex.exec(line);
        }
        commands.push(cmd);
        continue;
      }
      if (line.toLowerCase() === 'end') {
        commands.push(VnScriptCompiler.makeCmd(commands.length, VnCommandType.END));
        continue;
      }
      // Skip non-dialogue control lines
      if (/^(print|wait|delay|mov|inc|dec|texton|textoff|setwindow|effect)\b/i.test(line)) {
        continue;
      }
      const text = line.replace(/[\\@]$/, '').trim();
      if (text.length > 0) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.DIALOGUE);
        cmd.text = text;
        commands.push(cmd);
      }
    }
    return commands;
  }

  // Artemis Engine (.ast Lua table scenarios — ATRI, GINKA, 9-nine-, ISLAND, Harmonia)
  static compileArtemisAst(scriptText: string): VnScriptCommand[] {
    const commands: VnScriptCommand[] = [];
    const lines = scriptText.split(/\r?\n/);
    let currentSpeaker = '';
    let inCnBlock = false;
    let inJaBlock = false;
    let hasCnInBlock = false;
    let pendingJaLine = '';
    let pendingChoices: VnChoiceOption[] = [];

    const flushPendingJa = (): void => {
      if (!hasCnInBlock && pendingJaLine.length > 0) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.DIALOGUE);
        cmd.speaker = currentSpeaker;
        cmd.text = pendingJaLine;
        commands.push(cmd);
      }
      pendingJaLine = '';
      hasCnInBlock = false;
    };

    const flushChoices = (): void => {
      if (pendingChoices.length > 0) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.CHOICE);
        cmd.choices = pendingChoices.slice();
        commands.push(cmd);
        pendingChoices = [];
      }
    };

    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].trim();
      if (line.length === 0 || line.startsWith('--')) {
        continue;
      }

      const blockM = /^(block_\d+)\s*=\s*\{/.exec(line);
      if (blockM !== null) {
        flushPendingJa();
        flushChoices();
        inCnBlock = false;
        inJaBlock = false;
        currentSpeaker = '';
        const lbl = VnScriptCompiler.makeCmd(commands.length, VnCommandType.LABEL);
        lbl.targetLabel = blockM[1];
        commands.push(lbl);
        continue;
      }

      // Background: {"bg", file="bg01", ...}
      if (line.includes('"bg"') || line.includes("'bg'")) {
        const fileM = /file\s*=\s*"([^"]+)"/.exec(line);
        if (fileM !== null) {
          const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.BACKGROUND);
          cmd.asset = fileM[1];
          commands.push(cmd);
        }
        continue;
      }

      // Character sprite: {"fg", ch="atri", file="atri_01", ...}
      if (line.includes('"fg"') || line.includes("'fg'")) {
        const fileM = /file\s*=\s*"([^"]+)"/.exec(line);
        if (fileM !== null) {
          const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.SPRITE);
          cmd.asset = fileM[1];
          const mxM = /mx\s*=\s*(-?\d+)/.exec(line);
          if (mxM !== null) {
            const mx = parseInt(mxM[1], 10);
            cmd.slot = mx < -100 ? 'left' : (mx > 100 ? 'right' : 'center');
          } else {
            cmd.slot = 'center';
          }
          commands.push(cmd);
        } else if (line.includes('mode=-2') || line.includes('mode = -2')) {
          commands.push(VnScriptCompiler.makeCmd(commands.length, VnCommandType.CLEAR_SPRITES));
        }
        continue;
      }

      // BGM / SE / Voice
      if (line.includes('"bgm"')) {
        const fileM = /file\s*=\s*"([^"]+)"/.exec(line);
        if (fileM !== null) {
          const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.BGM);
          cmd.asset = fileM[1];
          commands.push(cmd);
        } else if (line.includes('stop')) {
          commands.push(VnScriptCompiler.makeCmd(commands.length, VnCommandType.STOP_BGM));
        }
        continue;
      }
      if (line.includes('"se"')) {
        const fileM = /file\s*=\s*"([^"]+)"/.exec(line);
        if (fileM !== null) {
          const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.SE);
          cmd.asset = fileM[1];
          commands.push(cmd);
        }
        continue;
      }
      if (line.includes('"vo"')) {
        const fileM = /file\s*=\s*"([^"]+)"/.exec(line);
        if (fileM !== null) {
          const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.VOICE);
          cmd.asset = fileM[1];
          commands.push(cmd);
        }
        continue;
      }

      // Choices: {"select", ...} or linkback / label choices
      if (line.includes('"select"') && line.includes('text=')) {
        const tM = /text\s*=\s*"([^"]+)"/.exec(line);
        const lM = /label\s*=\s*"([^"]+)"/.exec(line);
        if (tM !== null) {
          pendingChoices.push({
            text: tM[1],
            targetLabel: lM !== null ? lM[1] : '',
            conditionVar: ''
          });
        }
        continue;
      }

      // Language sections inside text = { cn = { ... }, ja = { ... } }
      if (/^(cn|zh|chs)\s*=\s*\{/.test(line)) {
        inCnBlock = true;
        inJaBlock = false;
        continue;
      }
      if (/^(ja|jp|en)\s*=\s*\{/.test(line)) {
        inCnBlock = false;
        inJaBlock = true;
        continue;
      }

      // Speaker name: name = { "亚托莉" } or {"name", name="亚托莉"}
      const nameM = /name\s*=\s*\{\s*"([^"]+)"/.exec(line) ?? /name\s*=\s*"([^"]+)"/.exec(line);
      if (nameM !== null) {
        currentSpeaker = nameM[1];
        continue;
      }

      // Quoted dialogue text string inside cn/ja/en block
      const strM = /^"([^"]{2,})"\s*,?$/.exec(line);
      if (strM !== null) {
        const clean = strM[1].replace(/\\n/g, '\n').trim();
        if (clean.length > 0 && !clean.startsWith('block_') && !clean.startsWith('vo_')) {
          if (inCnBlock) {
            hasCnInBlock = true;
            const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.DIALOGUE);
            cmd.speaker = currentSpeaker;
            cmd.text = clean;
            commands.push(cmd);
          } else if (inJaBlock || (!inCnBlock && !inJaBlock)) {
            pendingJaLine = pendingJaLine.length > 0 ? `${pendingJaLine}\n${clean}` : clean;
          }
        }
      }
    }

    flushPendingJa();
    flushChoices();
    if (commands.length > 0) {
      commands.push(VnScriptCompiler.makeCmd(commands.length, VnCommandType.END));
    }
    return commands;
  }
}

export class VnRuntimeVm {
  private commands: VnScriptCommand[] = [];
  private labelIndex: Map<string, number> = new Map<string, number>();
  private callStack: VnCallFrame[] = [];
  private state: VnSceneState;
  private onAchievement?: (achId: string) => void;
  private scriptLoader?: (storageName: string) => string | null;

  constructor(
    appId: number,
    scriptName: string,
    scriptText: string,
    onAchievement?: (achId: string) => void,
    scriptLoader?: (storageName: string) => string | null
  ) {
    this.onAchievement = onAchievement;
    this.scriptLoader = scriptLoader;
    this.loadCompiledScript(scriptName, scriptText);
    this.state = {
      appId: appId,
      scriptName: scriptName,
      commandIndex: 0,
      backgroundAsset: 'bg_sakura_evening',
      leftSprite: '',
      centerSprite: '',
      rightSprite: '',
      bgmAsset: '',
      voiceAsset: '',
      seAsset: '',
      pendingEffect: '',
      videoAsset: '',
      speaker: '',
      dialogueText: '',
      activeChoices: [],
      variables: {},
      backlog: [],
      finished: false
    };
  }

  private loadCompiledScript(scriptName: string, scriptText: string): void {
    this.commands = VnScriptCompiler.compile(scriptText, scriptName);
    this.labelIndex = new Map<string, number>();
    for (let i = 0; i < this.commands.length; i++) {
      if (this.commands[i].type === VnCommandType.LABEL) {
        this.labelIndex.set(this.commands[i].targetLabel, i);
      }
    }
  }

  private switchScriptIfNeeded(storage: string, targetLabel: string): boolean {
    if (storage.length > 0 && this.scriptLoader !== undefined) {
      const nextText = this.scriptLoader(storage);
      if (nextText !== null && nextText.trim().length > 0) {
        this.state.scriptName = storage;
        this.loadCompiledScript(storage, nextText);
        if (targetLabel.length > 0) {
          const idx = this.labelIndex.get(targetLabel);
          this.state.commandIndex = idx !== undefined ? idx : 0;
        } else {
          this.state.commandIndex = 0;
        }
        return true;
      }
    }
    if (targetLabel.length > 0) {
      const idx = this.labelIndex.get(targetLabel);
      if (idx !== undefined) {
        this.state.commandIndex = idx;
        return true;
      }
    }
    return false;
  }

  getState(): VnSceneState {
    return this.state;
  }

  getCommandCount(): number {
    return this.commands.length;
  }

  // Advance until next interactive pause (Dialogue, Choice, Video, or End)
  step(): VnSceneState {
    if (this.state.finished || this.state.activeChoices.length > 0) {
      return this.state;
    }

    // Clear one-shot triggers from previous line
    this.state.voiceAsset = '';
    this.state.seAsset = '';
    this.state.pendingEffect = '';
    this.state.videoAsset = '';

    let safetyGuard = 0;
    while (this.state.commandIndex < this.commands.length && safetyGuard < 300) {
      safetyGuard++;
      const cmd = this.commands[this.state.commandIndex];
      this.state.commandIndex++;

      if (cmd.type === VnCommandType.LABEL) {
        continue;
      } else if (cmd.type === VnCommandType.BACKGROUND) {
        this.state.backgroundAsset = cmd.asset;
      } else if (cmd.type === VnCommandType.SPRITE) {
        if (cmd.slot === 'left') {
          this.state.leftSprite = cmd.asset;
        } else if (cmd.slot === 'right') {
          this.state.rightSprite = cmd.asset;
        } else {
          this.state.centerSprite = cmd.asset;
        }
      } else if (cmd.type === VnCommandType.CLEAR_SPRITES) {
        this.state.leftSprite = '';
        this.state.centerSprite = '';
        this.state.rightSprite = '';
      } else if (cmd.type === VnCommandType.BGM) {
        this.state.bgmAsset = cmd.asset;
      } else if (cmd.type === VnCommandType.STOP_BGM) {
        this.state.bgmAsset = '';
      } else if (cmd.type === VnCommandType.VOICE) {
        this.state.voiceAsset = cmd.asset;
      } else if (cmd.type === VnCommandType.SE) {
        this.state.seAsset = cmd.asset;
      } else if (cmd.type === VnCommandType.EFFECT) {
        this.state.pendingEffect = cmd.asset;
      } else if (cmd.type === VnCommandType.VIDEO) {
        this.state.videoAsset = cmd.asset;
        return this.state;
      } else if (cmd.type === VnCommandType.SET_VAR) {
        this.state.variables[cmd.varName] = cmd.varValue;
      } else if (cmd.type === VnCommandType.JUMP) {
        this.switchScriptIfNeeded(cmd.asset, cmd.targetLabel);
      } else if (cmd.type === VnCommandType.CALL) {
        this.callStack.push({
          scriptName: this.state.scriptName,
          commands: this.commands,
          labelIndex: this.labelIndex,
          returnIndex: this.state.commandIndex
        });
        this.switchScriptIfNeeded(cmd.asset, cmd.targetLabel);
      } else if (cmd.type === VnCommandType.RETURN) {
        if (this.callStack.length > 0) {
          const frame = this.callStack.pop()!;
          this.state.scriptName = frame.scriptName;
          this.commands = frame.commands;
          this.labelIndex = frame.labelIndex;
          this.state.commandIndex = frame.returnIndex;
        } else {
          this.state.finished = true;
          return this.state;
        }
      } else if (cmd.type === VnCommandType.IF_JUMP) {
        const actual = this.state.variables[cmd.varName] ?? '';
        if (actual === cmd.varValue) {
          this.switchScriptIfNeeded(cmd.asset, cmd.targetLabel);
        }
      } else if (cmd.type === VnCommandType.UNLOCK_ACHIEVEMENT) {
        if (this.onAchievement !== undefined && cmd.asset.length > 0) {
          this.onAchievement(cmd.asset);
        }
      } else if (cmd.type === VnCommandType.CHOICE) {
        this.state.activeChoices = cmd.choices.slice();
        return this.state;
      } else if (cmd.type === VnCommandType.DIALOGUE) {
        this.state.speaker = cmd.speaker;
        this.state.dialogueText = cmd.text;
        const logEntry: VnBacklogEntry = {
          commandIndex: cmd.index,
          speaker: cmd.speaker,
          text: cmd.text,
          voiceAsset: this.state.voiceAsset
        };
        this.state.backlog.push(logEntry);
        if (this.state.backlog.length > 200) {
          this.state.backlog.shift();
        }
        return this.state;
      } else if (cmd.type === VnCommandType.END) {
        this.state.finished = true;
        return this.state;
      }
    }

    if (this.state.commandIndex >= this.commands.length) {
      this.state.finished = true;
    }
    return this.state;
  }

  selectChoice(choiceIndex: number): VnSceneState {
    if (choiceIndex < 0 || choiceIndex >= this.state.activeChoices.length) {
      return this.state;
    }
    const chosen = this.state.activeChoices[choiceIndex];
    this.state.activeChoices = [];
    const targetIdx = this.labelIndex.get(chosen.targetLabel);
    if (targetIdx !== undefined) {
      this.state.commandIndex = targetIdx;
    }
    return this.step();
  }

  exportSnapshot(): VnSceneState {
    return JSON.parse(JSON.stringify(this.state)) as VnSceneState;
  }

  restoreSnapshot(snapshot: VnSceneState): VnSceneState {
    if (snapshot.scriptName !== this.state.scriptName && this.scriptLoader !== undefined) {
      const text = this.scriptLoader(snapshot.scriptName);
      if (text !== null && text.trim().length > 0) {
        this.loadCompiledScript(snapshot.scriptName, text);
      }
    }
    this.state = JSON.parse(JSON.stringify(snapshot)) as VnSceneState;
    return this.state;
  }
}
