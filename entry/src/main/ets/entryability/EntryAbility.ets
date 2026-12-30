import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { AppStorageKeys } from '../common/Constants';
import { FileUtils } from '../common/FileUtils';
import { Logger } from '../common/Logger';
import { OsCompat } from '../common/OsCompat';
import { RuntimePreferences } from '../model/GalgameModels';
import { SaveBridgeManager } from '../runtime/SaveBridgeManager';
import { WinePrefixManager } from '../runtime/WinePrefixManager';
import { SteamAuthService } from '../steam/SteamAuthService';
import { SteamCloudSyncService } from '../steam/SteamCloudSyncService';
import { SteamCmClient } from '../steam/SteamCmClient';
import { SteamDepotDownloader } from '../steam/SteamDepotDownloader';
import { SteamLibraryService } from '../steam/SteamLibraryService';

export default class EntryAbility extends UIAbility {
  onCreate(_want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    const filesDir = this.context.filesDir;
    FileUtils.ensureDir(`${filesDir}/games`);
    FileUtils.ensureDir(`${filesDir}/saves`);
    FileUtils.ensureDir(`${filesDir}/snapshots`);
    FileUtils.ensureDir(`${filesDir}/plugins`);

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
    SteamCmClient.getInstance().disconnect();
    Logger.info('EntryAbility', 'EntryAbility destroyed cleanly');
  }
}
