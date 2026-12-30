// Wine-Style Windows Virtual Container Prefix Manager (C:\ drive_c, Locale, Registry, PE Analyzer & Rootfs)
// Maps Windows PC Galgame directories (Program Files, AppData/Roaming, Documents, Saved Games)
// directly onto HarmonyOS NEXT sandbox with 1:1 Steam Cloud UFS parity.

import { FileUtils, LocalFileDescriptor } from '../common/FileUtils';
import { Logger } from '../common/Logger';
import galEngine from 'libgalengine.so';

export interface PeInspectionResult {
  valid: boolean;
  exeName: string;
  exePath: string;
  arch: string;
  peFormat: string;
  subsystem: string;
  sections: number;
  fileSize: number;
  recommendedBackend: string;
  detectedHints: string[];
  error: string;
}

export interface WineContainerConfig {
  containerName: string;
  windowsVersion: string; // 'Windows 10 (x64)' | 'Windows 11 (x64)' | 'Windows 7 (x86)'
  locale: string;         // 'ja_JP.CP932' | 'zh_CN.CP936' | 'en_US.UTF-8'
  resolution: string;     // '1280x720' | '1920x1080' | '1600x900'
  graphicsBackend: string; // 'GLES3 / Vulkan (DXVK-Compat)' | 'ArkWeb WebGL2'
  executionPolicy: string; // 'auto_hybrid' | 'native_core_only' | 'remote_wine_desktop'
  wineHostUrl: string;    // Optional LAN Windows/Linux+Wine Companion host e.g. http://192.168.1.50:8765
  enableVirtualMouse: boolean;
}

export interface DriveCSummary {
  prefixRoot: string;
  driveCPath: string;
  steamCommonPath: string;
  appDataRoamingPath: string;
  rootfsPath: string;
  installedExeCount: number;
  rootfsReady: boolean;
}

export class WinePrefixManager {
  private static instance: WinePrefixManager | null = null;
  private baseFilesDir: string = '';
  private config: WineContainerConfig = {
    containerName: 'WinGal-Default (PC 兼容容器)',
    windowsVersion: 'Windows 10 (x64)',
    locale: 'ja_JP.CP932',
    resolution: '1280x720',
    graphicsBackend: 'GLES3 / Vulkan (DXVK-Compat)',
    executionPolicy: 'auto_hybrid',
    wineHostUrl: 'http://192.168.1.100:8765',
    enableVirtualMouse: true
  };

  static getInstance(): WinePrefixManager {
    if (WinePrefixManager.instance === null) {
      WinePrefixManager.instance = new WinePrefixManager();
    }
    return WinePrefixManager.instance;
  }

  init(filesDir: string): void {
    this.baseFilesDir = filesDir;
    this.ensurePrefixStructure();
    this.loadConfig();
  }

  getPrefixRoot(): string {
    return `${this.baseFilesDir}/wineprefix`;
  }

  getDriveCPath(): string {
    return `${this.getPrefixRoot()}/drive_c`;
  }

  getSteamCommonPath(): string {
    return `${this.getDriveCPath()}/Program Files (x86)/Steam/steamapps/common`;
  }

  getAppDataRoamingPath(): string {
    return `${this.getDriveCPath()}/users/steamuser/AppData/Roaming`;
  }

  getRootfsPath(): string {
    return `${this.baseFilesDir}/wine_rootfs`;
  }

  ensurePrefixStructure(): void {
    if (this.baseFilesDir.length === 0) {
      return;
    }
    const dirs: string[] = [
      this.getSteamCommonPath(),
      this.getAppDataRoamingPath(),
      `${this.getDriveCPath()}/users/steamuser/AppData/Local`,
      `${this.getDriveCPath()}/users/steamuser/Documents`,
      `${this.getDriveCPath()}/users/steamuser/Saved Games`,
      `${this.getDriveCPath()}/windows/system32`,
      this.getRootfsPath()
    ];
    for (let i = 0; i < dirs.length; i++) {
      FileUtils.ensureDir(dirs[i]);
    }
    const regPath = `${this.getPrefixRoot()}/system.reg`;
    if (!FileUtils.exists(regPath)) {
      const regText = [
        'WINE REGISTRY Version 2',
        '; HarmonyGalSteam Virtual Windows Prefix (Locale Emulator Enabled)',
        '[Software\\\\HarmonyGalSteam\\\\Container]',
        `"WindowsVersion"="${this.config.windowsVersion}"`,
        `"Locale"="${this.config.locale}"`,
        `"CodePage"="${this.config.locale.includes('CP932') ? '932' : '936'}"`,
        `"Resolution"="${this.config.resolution}"`
      ].join('\n');
      FileUtils.writeTextAtomic(regPath, regText);
    }
  }

  getConfig(): WineContainerConfig {
    return {
      containerName: this.config.containerName,
      windowsVersion: this.config.windowsVersion,
      locale: this.config.locale,
      resolution: this.config.resolution,
      graphicsBackend: this.config.graphicsBackend,
      executionPolicy: this.config.executionPolicy,
      wineHostUrl: this.config.wineHostUrl,
      enableVirtualMouse: this.config.enableVirtualMouse
    };
  }

  saveConfig(next: WineContainerConfig): void {
    this.config = next;
    if (this.baseFilesDir.length === 0) {
      return;
    }
    try {
      FileUtils.writeTextAtomic(`${this.getPrefixRoot()}/container_config.json`, JSON.stringify(next, null, 2));
      const regText = [
        'WINE REGISTRY Version 2',
        '[Software\\\\HarmonyGalSteam\\\\Container]',
        `"WindowsVersion"="${next.windowsVersion}"`,
        `"Locale"="${next.locale}"`,
        `"CodePage"="${next.locale.includes('CP932') ? '932' : '936'}"`,
        `"Resolution"="${next.resolution}"`
      ].join('\n');
      FileUtils.writeTextAtomic(`${this.getPrefixRoot()}/system.reg`, regText);
    } catch (err) {
      Logger.warn('WinePrefix', `Failed saving container config: ${Logger.formatError(err)}`);
    }
  }

  private loadConfig(): void {
    const cfgPath = `${this.getPrefixRoot()}/container_config.json`;
    if (!FileUtils.exists(cfgPath)) {
      return;
    }
    try {
      const parsed = JSON.parse(FileUtils.readText(cfgPath)) as WineContainerConfig;
      if (parsed.containerName) {
        this.config = parsed;
      }
    } catch (_e) {
      // keep defaults
    }
  }

  inspectExecutable(exeAbsPath: string): PeInspectionResult {
    const slash = exeAbsPath.lastIndexOf('/');
    const base = slash >= 0 ? exeAbsPath.substring(slash + 1) : exeAbsPath;
    try {
      const raw = galEngine.inspectPeExecutable(exeAbsPath);
      const parsed = JSON.parse(raw) as PeInspectionResult;
      return {
        valid: parsed.valid ?? false,
        exeName: base,
        exePath: exeAbsPath,
        arch: parsed.arch ?? 'unknown',
        peFormat: parsed.peFormat ?? '',
        subsystem: parsed.subsystem ?? '',
        sections: parsed.sections ?? 0,
        fileSize: parsed.fileSize ?? 0,
        recommendedBackend: parsed.recommendedBackend ?? 'wine_container',
        detectedHints: parsed.detectedHints ?? [],
        error: parsed.error ?? ''
      };
    } catch (err) {
      return {
        valid: false,
        exeName: base,
        exePath: exeAbsPath,
        arch: 'unknown',
        peFormat: '',
        subsystem: '',
        sections: 0,
        fileSize: 0,
        recommendedBackend: 'wine_container',
        detectedHints: [],
        error: Logger.formatError(err)
      };
    }
  }

  scanExecutables(rootDir: string): PeInspectionResult[] {
    const results: PeInspectionResult[] = [];
    if (!FileUtils.exists(rootDir)) {
      return results;
    }
    const files: LocalFileDescriptor[] = FileUtils.listFilesRecursive(rootDir);
    for (let i = 0; i < files.length; i++) {
      if (files[i].relativePath.toLowerCase().endsWith('.exe')) {
        results.push(this.inspectExecutable(files[i].absolutePath));
      }
    }
    return results;
  }

  getSummary(): DriveCSummary {
    const exes = this.scanExecutables(this.getDriveCPath());
    const rootfsFiles = FileUtils.exists(this.getRootfsPath())
      ? FileUtils.listFilesRecursive(this.getRootfsPath())
      : [];
    return {
      prefixRoot: this.getPrefixRoot(),
      driveCPath: this.getDriveCPath(),
      steamCommonPath: this.getSteamCommonPath(),
      appDataRoamingPath: this.getAppDataRoamingPath(),
      rootfsPath: this.getRootfsPath(),
      installedExeCount: exes.length,
      rootfsReady: rootfsFiles.length > 0
    };
  }
}
