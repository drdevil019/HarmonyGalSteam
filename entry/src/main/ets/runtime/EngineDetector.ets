// Multi-Engine Galgame Auto-Detector for HarmonyOS NEXT (Pure Strict ArkTS)
// Identifies Kirikiri, Ren'Py, ONScripter, Tyrano, RPG Maker MV/MZ, WebGAL/HTML5, Siglus, Unity, and Windows PE

import { DetectedEngineInfo, GalEngineType } from '../model/GalgameModels';

export class EngineDetector {
  static detectFromFileList(relativeFilePaths: string[], saveDir: string = ''): DetectedEngineInfo {
    const lowerFiles: string[] = [];
    for (let i = 0; i < relativeFilePaths.length; i++) {
      lowerFiles.push(relativeFilePaths[i].replace(/\\/g, '/').toLowerCase());
    }

    const findMatching = (pred: (p: string) => boolean): string[] => {
      const matched: string[] = [];
      for (let i = 0; i < relativeFilePaths.length; i++) {
        if (pred(lowerFiles[i])) {
          matched.push(relativeFilePaths[i].replace(/\\/g, '/'));
        }
      }
      return matched;
    };

    const hasAny = (pred: (p: string) => boolean): boolean => {
      for (let i = 0; i < lowerFiles.length; i++) {
        if (pred(lowerFiles[i])) {
          return true;
        }
      }
      return false;
    };

    // 1. TyranoBuilder / TyranoScript (HTML5 native via ArkWeb)
    if (hasAny((p: string) => p.includes('tyrano/') || p.endsWith('tyrano.js'))) {
      const entry = findMatching((p: string) => p.endsWith('index.html'))[0] ?? 'index.html';
      return {
        engineType: GalEngineType.TYRANO,
        engineLabel: 'TyranoScript / TyranoBuilder',
        executionMode: 'arkweb_native',
        entryFile: entry,
        archiveFiles: [],
        saveDirectory: saveDir,
        compatibilityScore: 98,
        notes: '纯血鸿蒙 ArkWeb 原生满帧运行，已自动挂载 Steam Cloud 存档桥接。'
      };
    }

    // 2. RPG Maker MV / MZ (HTML5 native via ArkWeb)
    if (hasAny((p: string) => p.includes('js/rmmz_core.js') || p.includes('js/rpg_core.js') || p.includes('www/js/rpg_core.js'))) {
      const entry = findMatching((p: string) => p.endsWith('www/index.html') || p === 'index.html')[0] ?? 'index.html';
      return {
        engineType: GalEngineType.RPGMAKER_MV_MZ,
        engineLabel: 'RPG Maker MV / MZ',
        executionMode: 'arkweb_native',
        entryFile: entry,
        archiveFiles: [],
        saveDirectory: saveDir,
        compatibilityScore: 96,
        notes: '通过 ArkWeb 沙盒拦截器本地满帧运行，支持虚拟触摸按键与云存档。'
      };
    }

    // 3. WebGAL / Monogatari / Pure HTML5 Visual Novel
    const htmlEntries = findMatching((p: string) => p === 'index.html' || p.endsWith('/index.html'));
    if (htmlEntries.length > 0 && !hasAny((p: string) => p.endsWith('.xp3') || p.endsWith('.rpa'))) {
      return {
        engineType: GalEngineType.WEB_HTML5,
        engineLabel: 'WebGAL / HTML5 VN',
        executionMode: 'arkweb_native',
        entryFile: htmlEntries[0],
        archiveFiles: [],
        saveDirectory: saveDir,
        compatibilityScore: 99,
        notes: 'ArkWeb 硬件加速原生渲染，完整兼容 Steam Cloud 双向同步。'
      };
    }

    // 4. Kirikiri2 / KirikiriZ (.xp3, .ks, .scn/.psb)
    const xp3Archives = findMatching((p: string) => p.endsWith('.xp3'));
    const ksScripts = findMatching((p: string) => p.endsWith('.ks') || p.endsWith('.scn') || p.endsWith('.psb'));
    if (xp3Archives.length > 0 || ksScripts.length > 0) {
      const firstScript = ksScripts.find((s: string) => s.toLowerCase().endsWith('first.ks')) ?? (ksScripts[0] ?? '');
      return {
        engineType: GalEngineType.KIRIKIRI,
        engineLabel: 'Kirikiri2 / KirikiriZ (吉里吉里)',
        executionMode: 'native_vn',
        entryFile: firstScript.length > 0 ? firstScript : (xp3Archives[0] ?? ''),
        archiveFiles: xp3Archives,
        saveDirectory: saveDir,
        compatibilityScore: 92,
        notes: '内置 C++17 缓存式 XP3 解包 + TLG5/TLG6 图像解码 + KrkrZ PSB(.scn) & KAG3 原生本地运行，零 JIT 永不闪退。'
      };
    }

    // 5. Ren'Py (.rpa archives or renpy/ folder or .rpy/.rpyc scripts)
    const rpaArchives = findMatching((p: string) => p.endsWith('.rpa'));
    const rpyScripts = findMatching((p: string) => p.endsWith('.rpy') || p.endsWith('.rpyc'));
    if (rpaArchives.length > 0 || rpyScripts.length > 0 || hasAny((p: string) => p.startsWith('renpy/'))) {
      const entry = rpyScripts.find((s: string) => s.toLowerCase().endsWith('script.rpy') || s.toLowerCase().endsWith('script.rpyc')) ?? (rpyScripts[0] ?? (rpaArchives[0] ?? ''));
      return {
        engineType: GalEngineType.RENPY,
        engineLabel: "Ren'Py Visual Novel Engine",
        executionMode: 'native_vn',
        entryFile: entry,
        archiveFiles: rpaArchives,
        saveDirectory: saveDir,
        compatibilityScore: 92,
        notes: "内置 C++17 RPA-2.0/3.0 解包器 + 编译版 .rpyc AST 原生反编译核心，Steam 正版直下本地可玩。"
      };
    }

    // 5B. Artemis Engine (.pfs archives / .ast Lua scenarios — ATRI, GINKA, 9-nine-)
    const pfsArchives = findMatching((p: string) => p.endsWith('.pfs'));
    const astScripts = findMatching((p: string) => p.endsWith('.ast'));
    if (pfsArchives.length > 0 || astScripts.length > 0) {
      return {
        engineType: GalEngineType.ARTEMIS,
        engineLabel: 'Artemis Engine (ATRI / GINKA / 9-nine-)',
        executionMode: 'native_vn',
        entryFile: astScripts[0] ?? (pfsArchives[0] ?? ''),
        archiveFiles: pfsArchives,
        saveDirectory: saveDir,
        compatibilityScore: 90,
        notes: '内置 C++17 PFS(pf8 SHA-1/pf6) 解包器 + Artemis .ast 剧本原生内核，支持本地离线游玩与多语切换。'
      };
    }

    // 5C. BGI / Ethornell (.arc)
    const bgiArchives = findMatching((p: string) => p.endsWith('.arc'));
    if (bgiArchives.length > 0 && hasAny((p: string) => p.includes('bgi') || p.includes('ethornell') || p.endsWith('sysgrp.arc') || p.endsWith('data01000.arc'))) {
      return {
        engineType: GalEngineType.BGI,
        engineLabel: 'BGI / Ethornell Engine',
        executionMode: 'native_vn',
        entryFile: bgiArchives[0],
        archiveFiles: bgiArchives,
        saveDirectory: saveDir,
        compatibilityScore: 84,
        notes: '内置 C++17 BURIKO ARC20 / PackFile 解包核心，支持本地资源解码与容器运行。'
      };
    }

    // 6. ONScripter (nscript.dat, 0.txt, .nsa, .sar)
    const nsaArchives = findMatching((p: string) => p.endsWith('.nsa') || p.endsWith('.sar'));
    const onsScripts = findMatching((p: string) => p.endsWith('0.txt') || p.endsWith('nscript.dat') || p.endsWith('nscript.___'));
    if (nsaArchives.length > 0 || onsScripts.length > 0) {
      return {
        engineType: GalEngineType.ONSCRIPTER,
        engineLabel: 'ONScripter / NScripter',
        executionMode: 'native_vn',
        entryFile: onsScripts[0] ?? (nsaArchives[0] ?? ''),
        archiveFiles: nsaArchives,
        saveDirectory: saveDir,
        compatibilityScore: 90,
        notes: '内置 C++ NSA/LZSS 解包与 ONScripter 脚本解析核心，完整支持移动端触控手势。'
      };
    }

    // 7. Key / VisualArts SiglusEngine
    if (hasAny((p: string) => p.includes('siglusengine') || p.endsWith('scene.pck') || p.endsWith('.g00'))) {
      return {
        engineType: GalEngineType.SIGLUS,
        engineLabel: 'Key / VisualArts SiglusEngine',
        executionMode: 'companion_bridge',
        entryFile: findMatching((p: string) => p.endsWith('.exe'))[0] ?? 'SiglusEngine.exe',
        archiveFiles: findMatching((p: string) => p.endsWith('.pck')),
        saveDirectory: saveDir,
        compatibilityScore: 65,
        notes: '闭源 Windows PE 引擎：支持通过 PC Companion 局域网转码包/低延迟串流游玩，或外接 Box64/Wine-OHOS 插件；Steam Cloud 云存档仍由本机直连同步。'
      };
    }

    // 8. Unity Windows Build
    if (hasAny((p: string) => p.endsWith('unityplayer.dll') || p.includes('_data/globalgamemanagers'))) {
      return {
        engineType: GalEngineType.UNITY,
        engineLabel: 'Unity Engine (Windows x86/x64)',
        executionMode: 'companion_bridge',
        entryFile: findMatching((p: string) => p.endsWith('.exe'))[0] ?? '',
        archiveFiles: [],
        saveDirectory: saveDir,
        compatibilityScore: 60,
        notes: 'Windows Unity 作品：支持 PC Companion 伴侣桥接游玩或外部兼容层，云存档自动同步。'
      };
    }

    // 9. Generic Windows Executable (.exe)
    const exeFiles = findMatching((p: string) => p.endsWith('.exe'));
    if (exeFiles.length > 0) {
      return {
        engineType: GalEngineType.WINDOWS_PE,
        engineLabel: 'Windows Native Galgame (x86/x64)',
        executionMode: 'companion_bridge',
        entryFile: exeFiles[0],
        archiveFiles: [],
        saveDirectory: saveDir,
        compatibilityScore: 55,
        notes: '检测到通用 Windows .exe 引擎，可使用 PC Companion 解包转码为移动脚本包，或启用外部兼容层。'
      };
    }

    return {
      engineType: GalEngineType.UNKNOWN,
      engineLabel: '未识别引擎 (自定义包)',
      executionMode: 'native_vn',
      entryFile: '',
      archiveFiles: [],
      saveDirectory: saveDir,
      compatibilityScore: 50,
      notes: '未匹配常见特征文件，可在设置中手动指定脚本入口或外部 .so 引擎插件。'
    };
  }
}
