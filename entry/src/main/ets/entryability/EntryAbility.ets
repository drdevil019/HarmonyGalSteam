import { AbilityConstant, errorManager, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { AppStorageKeys } from '../common/Constants';
import { FileUtils } from '../common/FileUtils';
import { Logger } from '../common/Logger';
import { OsCompat } from '../common/OsCompat';
import { RuntimePreferences } from '../model/GalgameModels';
import { ExecMemProbeResult } from '../model/SteamModels';
import { SaveBridgeManager } from '../runtime/SaveBridgeManager';
import { WinePrefixManager } from '../runtime/WinePrefixManager';
import { SteamAuthService } from '../steam/SteamAuthService';
import { SteamCloudSyncService } from '../steam/SteamCloudSyncService';
import { SteamCmClient } from '../steam/SteamCmClient';
import { SteamDepotDownloader } from '../steam/SteamDepotDownloader';
import { SteamLibraryService } from '../steam/SteamLibraryService';
import galEngine from 'libgalengine.so';

export default class EntryAbility extends UIAbility {
  private errorObserverId: number = -1;

  onCreate(_want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    const filesDir = this.context.filesDir;
    FileUtils.ensureDir(`${filesDir}/games`);
    FileUtils.ensureDir(`${filesDir}/saves`);
    FileUtils.ensureDir(`${filesDir}/snapshots`);
    FileUtils.ensureDir(`${filesDir}/plugins`);

    // 1. Install Native C++17 CrashGuard + Seccomp ENOSYS guard (learned from cocolinfff/HSL)
    try {
      galEngine.installCrashGuard(filesDir);
    } catch (err) {
      Logger.warn('EntryAbility', `Native CrashGuard init skipped: ${Logger.formatError(err)}`);
    }

    // 2. Register Global ArkTS ErrorManager observer to prevent uncaught script/UI crashes
    try {
      this.errorObserverId = errorManager.on('error', {
        onUnhandledException: (errMsg: string) => {
          Logger.error('CrashGuard', `Caught unhandled ArkTS exception: ${errMsg}`);
        },
        onException: (errObj: Error) => {
          Logger.error('CrashGuard', `Caught ArkTS error: ${errObj.name}: ${errObj.message}`);
        }
      });
    } catch (err) {
      Logger.warn('EntryAbility', `ErrorManager register skipped: ${Logger.formatError(err)}`);
    }

    // 3. Run safe Hardware ExecMem & Fork capability probe on this exact HarmonyOS device
    try {
      const probeJson = galEngine.probeExecMemCapability();
      const probe = JSON.parse(probeJson) as ExecMemProbeResult;
      AppStorage.setOrCreate(AppStorageKeys.EXEC_MEM_PROBE, probe);
      Logger.info('EntryAbility', `ExecMemProbe: rwx=${probe.anonRwx}, rw2rx=${probe.anonRwToRx}, exec=${probe.anonExecExecuted}, fork=${probe.forkSupported}`);
    } catch (err) {
      Logger.warn('EntryAbility', `ExecMemProbe failed: ${Logger.formatError(err)}`);
    }

    AppStorage.setOrCreate(AppStorageKeys.DOWNLOAD_CELL_ID, 0);

    SteamLibraryService.getInstance().setSandboxDir(filesDir);
    SteamDepotDownloader.getInstance().setSandboxDir(filesDir);
    SteamCloudSyncService.getInstance().setSandboxDir(filesDir);
    SaveBridgeManager.getInstance().setSandboxDir(filesDir);
    WinePrefixManager.getInstance().init(filesDir);

    const defaultPrefs: RuntimePreferences = {
      textSpeedCharsPerSec: 45,
      autoReadDelayMs: 2400,
      bgmVolume: 0.8,
      voiceVolume: 1.0,
      seVolume: 0.85,
      autoCloudSyncOnSave: true,
      autoCloudSyncOnExit: true,
      landscapeLock: true,
      preferExternalSoPlugin: false,
      externalPluginPath: `${filesDir}/plugins/libkrkrsdl3.so`
    };
    AppStorage.setOrCreate(AppStorageKeys.RUNTIME_PREFS, defaultPrefs);
    AppStorage.setOrCreate(AppStorageKeys.ACTIVE_DOWNLOADS, []);

    Logger.info('EntryAbility', `Started HarmonyGalSteam on ${OsCompat.summaryText()}`);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.getMainWindow().then((win: window.Window) => {
      win.setWindowSystemBarProperties({
        statusBarColor: '#0F111A',
        statusBarContentColor: '#FFFFFF',
        navigationBarColor: '#0F111A',
        navigationBarContentColor: '#FFFFFF'
      }).catch(() => {});
    }).catch(() => {});

    SteamAuthService.getInstance().init(this.context).then((session) => {
      if (session !== null) {
        AppStorage.setOrCreate(AppStorageKeys.SESSION, session);
      }
      windowStage.loadContent('pages/Index', (err) => {
        if (err.code) {
          Logger.error('EntryAbility', `Failed to load Index page: ${JSON.stringify(err)}`);
        }
      });
    }).catch(() => {
      windowStage.loadContent('pages/Index');
    });
  }

  onBackground(): void {
    Logger.info('EntryAbility', 'App moved to background');
  }

  onDestroy(): void {
    if (this.errorObserverId >= 0) {
      try {
        errorManager.off('error', this.errorObserverId);
      } catch (_e) {
        // ignore
      }
      this.errorObserverId = -1;
    }
    try {
      galEngine.clearArchiveCache();
    } catch (_e) {
      // ignore
    }
    SteamCmClient.getInstance().disconnect();
    Logger.info('EntryAbility', 'EntryAbility destroyed cleanly');
  }
}
