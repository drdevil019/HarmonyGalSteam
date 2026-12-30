// Unified Multi-Dialect Visual Novel Script Compiler & Runtime VM (Pure Strict ArkTS)
// Supports Kirikiri KAG3 (.ks), Ren'Py (.rpy), and ONScripter (0.txt) script subsets
// with full dialogue, backgrounds, sprites, BGM/voice, choices, variables, branching, backlog, and instant save/load.

import {
  VnBacklogEntry,
  VnChoiceOption,
  VnCommandType,
  VnSceneState,
  VnScriptCommand
} from '../model/GalgameModels';

export class VnScriptCompiler {
  static detectDialect(scriptText: string, filename: string = ''): string {
    const lowerName = filename.toLowerCase();
    if (lowerName.endsWith('.rpy')) {
      return 'renpy';
    }
    if (lowerName.endsWith('0.txt') || lowerName.endsWith('.ons')) {
      return 'onscripter';
    }
    if (lowerName.endsWith('.ks') || scriptText.includes('[bg ') || scriptText.includes('[p]')) {
      return 'kirikiri';
    }
    if (/^\s*label\s+\w+\s*:/m.test(scriptText)) {
      return 'renpy';
    }
    if (/^\s*(bg|ld|select|goto)\s+/m.test(scriptText)) {
      return 'onscripter';
    }
    return 'kirikiri';
  }

  static compile(scriptText: string, filename: string = ''): VnScriptCommand[] {
    const dialect = VnScriptCompiler.detectDialect(scriptText, filename);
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

  // Kirikiri KAG3 (.ks) compiler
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

      if (line.startsWith('[') && line.endsWith(']')) {
        const inner = line.substring(1, line.length - 1).trim();
        const spaceIdx = inner.indexOf(' ');
        const tag = (spaceIdx >= 0 ? inner.substring(0, spaceIdx) : inner).toLowerCase();
        const attrs = spaceIdx >= 0 ? VnScriptCompiler.parseTagAttrs(inner.substring(spaceIdx + 1)) : new Map<string, string>();

        if (tag === 'choice' || tag === 'link') {
          pendingChoices.push({
            text: attrs.get('text') ?? '继续',
            targetLabel: (attrs.get('target') ?? '').replace(/^\*/, ''),
            conditionVar: attrs.get('cond') ?? ''
          });
          continue;
        }
        if (tag === 's') {
          flushChoices();
          continue;
        }

        flushChoices();
        if (tag === 'bg' || tag === 'image') {
          const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.BACKGROUND);
          cmd.asset = attrs.get('storage') ?? '';
          commands.push(cmd);
        } else if (tag === 'chara_show' || tag === 'fg') {
          const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.SPRITE);
          cmd.speaker = attrs.get('name') ?? '';
          cmd.slot = attrs.get('slot') ?? 'center';
          cmd.asset = attrs.get('storage') ?? '';
          commands.push(cmd);
        } else if (tag === 'chara_hide_all' || tag === 'cl') {
          commands.push(VnScriptCompiler.makeCmd(commands.length, VnCommandType.CLEAR_SPRITES));
        } else if (tag === 'bgm' || tag === 'playbgm') {
          const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.BGM);
          cmd.asset = attrs.get('storage') ?? '';
          commands.push(cmd);
        } else if (tag === 'stopbgm') {
          commands.push(VnScriptCompiler.makeCmd(commands.length, VnCommandType.STOP_BGM));
        } else if (tag === 'voice' || tag === 'playse') {
          const cmd = VnScriptCompiler.makeCmd(
            commands.length,
            tag === 'voice' ? VnCommandType.VOICE : VnCommandType.SE
          );
          cmd.asset = attrs.get('storage') ?? '';
          commands.push(cmd);
        } else if (tag === 'jump') {
          const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.JUMP);
          cmd.targetLabel = (attrs.get('target') ?? '').replace(/^\*/, '');
          commands.push(cmd);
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
        continue;
      }

      // Dialogue line: optional 【Speaker】「Text」[p] or plain narration
      flushChoices();
      const cleaned = line.replace(/\[p\]|\[l\]|\[r\]/gi, '').trim();
      const speakerMatch = /^【([^】]+)】(.*)$/.exec(cleaned);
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

  // Ren'Py (.rpy) script compiler
  static compileRenPy(scriptText: string): VnScriptCommand[] {
    const commands: VnScriptCommand[] = [];
    const lines = scriptText.split(/\r?\n/);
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

      if (inMenu) {
        const choiceHeader = /^"([^"]+)"\s*:$/.exec(line);
        if (choiceHeader !== null) {
          // Look ahead for jump statement on next non-empty line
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

      const sceneM = /^scene\s+([\w-]+)/.exec(line);
      if (sceneM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.BACKGROUND);
        cmd.asset = sceneM[1];
        commands.push(cmd);
        continue;
      }

      const showM = /^show\s+([\w-]+)(?:\s+at\s+(left|center|right))?/.exec(line);
      if (showM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.SPRITE);
        cmd.asset = showM[1];
        cmd.slot = showM[2] ?? 'center';
        commands.push(cmd);
        continue;
      }

      const musicM = /^play\s+music\s+"([^"]+)"/.exec(line);
      if (musicM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.BGM);
        cmd.asset = musicM[1];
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

      const setM = /^\$\s*(\w+)\s*=\s*"?([^"]+)"?/.exec(line);
      if (setM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.SET_VAR);
        cmd.varName = setM[1];
        cmd.varValue = setM[2].trim();
        commands.push(cmd);
        continue;
      }

      if (line === 'return') {
        commands.push(VnScriptCompiler.makeCmd(commands.length, VnCommandType.END));
        continue;
      }

      // Speaker "Dialogue" or "Narration"
      const spkM = /^([\w\u4e00-\u9fa5]+)\s+"([^"]+)"/.exec(line);
      if (spkM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.DIALOGUE);
        cmd.speaker = spkM[1];
        cmd.text = spkM[2];
        commands.push(cmd);
        continue;
      }

      const narM = /^"([^"]+)"/.exec(line);
      if (narM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.DIALOGUE);
        cmd.text = narM[1];
        commands.push(cmd);
      }
    }
    flushMenu();
    return commands;
  }

  // ONScripter (0.txt) script compiler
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
      const bgmM = /^bgm\s+"([^"]+)"/i.exec(line);
      if (bgmM !== null) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.BGM);
        cmd.asset = bgmM[1];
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
      // Dialogue line ending with \ or @
      const text = line.replace(/[\\@]$/, '').trim();
      if (text.length > 0) {
        const cmd = VnScriptCompiler.makeCmd(commands.length, VnCommandType.DIALOGUE);
        cmd.text = text;
        commands.push(cmd);
      }
    }
    return commands;
  }
}

export class VnRuntimeVm {
  private commands: VnScriptCommand[] = [];
  private labelIndex: Map<string, number> = new Map<string, number>();
  private state: VnSceneState;
  private onAchievement?: (achId: string) => void;

  constructor(appId: number, scriptName: string, scriptText: string, onAchievement?: (achId: string) => void) {
    this.onAchievement = onAchievement;
    this.commands = VnScriptCompiler.compile(scriptText, scriptName);
    for (let i = 0; i < this.commands.length; i++) {
      if (this.commands[i].type === VnCommandType.LABEL) {
        this.labelIndex.set(this.commands[i].targetLabel, i);
      }
    }
    this.state = {
      appId: appId,
      scriptName: scriptName,
      commandIndex: 0,
      backgroundAsset: 'bg_sakura_evening',
      leftSprite: '',
      centerSprite: '',
      rightSprite: '',
      bgmAsset: '',
      speaker: '',
      dialogueText: '',
      activeChoices: [],
      variables: {},
      backlog: [],
      finished: false
    };
  }

  getState(): VnSceneState {
    return this.state;
  }

  getCommandCount(): number {
    return this.commands.length;
  }

  // Advance until next interactive pause (Dialogue, Choice, or End)
  step(): VnSceneState {
    if (this.state.finished || this.state.activeChoices.length > 0) {
      return this.state;
    }

    let safetyGuard = 0;
    while (this.state.commandIndex < this.commands.length && safetyGuard < 200) {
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
      } else if (cmd.type === VnCommandType.SET_VAR) {
        this.state.variables[cmd.varName] = cmd.varValue;
      } else if (cmd.type === VnCommandType.JUMP) {
        const target = this.labelIndex.get(cmd.targetLabel);
        if (target !== undefined) {
          this.state.commandIndex = target;
        }
      } else if (cmd.type === VnCommandType.IF_JUMP) {
        const actual = this.state.variables[cmd.varName] ?? '';
        if (actual === cmd.varValue) {
          const target = this.labelIndex.get(cmd.targetLabel);
          if (target !== undefined) {
            this.state.commandIndex = target;
          }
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
          voiceAsset: ''
        };
        this.state.backlog.push(logEntry);
        if (this.state.backlog.length > 120) {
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
    this.state = JSON.parse(JSON.stringify(snapshot)) as VnSceneState;
    return this.state;
  }
}
