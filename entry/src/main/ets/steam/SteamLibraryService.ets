// Steam Account Data, Game Library, Galgame Filter & Achievements Sync Service

import { http } from '@kit.NetworkKit';
import { KNOWN_STEAM_GALGAMES, KnownGalgameEntry, SteamEndpoints, VN_GENRE_KEYWORDS } from '../common/Constants';
import { FileUtils, LocalFileDescriptor } from '../common/FileUtils';
import { Logger } from '../common/Logger';
import { SteamAchievement, SteamGame, SteamSession } from '../model/SteamModels';
import { SteamAuthService } from './SteamAuthService';
import { SteamCloudPlanner } from './SteamCloudPlanner';
import { SteamCmClient } from './SteamCmClient';
import { ParsedOwnedGame } from './SteamCmFramer';

interface OwnedGamesApiGame {
  appid: number;
  name?: string;
  playtime_forever?: number;
  rtime_last_played?: number;
  img_icon_url?: string;
}

interface OwnedGamesPayload {
  game_count?: number;
  games?: OwnedGamesApiGame[];
}

interface OwnedGamesApiResponse {
  response?: OwnedGamesPayload;
}

interface PlayerSummaryItem {
  steamid: string;
  personaname: string;
  avatarfull: string;
}

interface PlayerSummaryPayload {
  players?: PlayerSummaryItem[];
}

interface PlayerSummaryApiResponse {
  response?: PlayerSummaryPayload;
}

interface AchievementApiItem {
  apiname: string;
  achieved: number;
  unlocktime: number;
  name?: string;
  description?: string;
}

interface AchievementsPayload {
  success?: boolean;
  achievements?: AchievementApiItem[];
}

interface AchievementsApiResponse {
  playerstats?: AchievementsPayload;
}

interface StoreAppDetailsData {
  name?: string;
  developers?: string[];
  header_image?: string;
}

interface StoreAppDetailsEnvelope {
  success?: boolean;
  data?: StoreAppDetailsData;
}

export class SteamLibraryService {
  private static instance: SteamLibraryService | null = null;
  private sandboxFilesDir: string = '';

  static getInstance(): SteamLibraryService {
    if (SteamLibraryService.instance === null) {
      SteamLibraryService.instance = new SteamLibraryService();
    }
    return SteamLibraryService.instance;
  }

  setSandboxDir(filesDir: string): void {
    this.sandboxFilesDir = filesDir;
  }

  private findKnownGalgame(appId: number): KnownGalgameEntry | null {
    for (let i = 0; i < KNOWN_STEAM_GALGAMES.length; i++) {
      if (KNOWN_STEAM_GALGAMES[i].appId === appId) {
        return KNOWN_STEAM_GALGAMES[i];
      }
    }
    return null;
  }

  private guessIsVisualNovel(name: string, known: KnownGalgameEntry | null): boolean {
    if (known !== null) {
      return true;
    }
    const lower = name.toLowerCase();
    for (let i = 0; i < VN_GENRE_KEYWORDS.length; i++) {
      if (lower.includes(VN_GENRE_KEYWORDS[i])) {
        return true;
      }
    }
    return false;
  }

  private inspectLocalInstall(appId: number): [boolean, string, number] {
    if (this.sandboxFilesDir.length === 0) {
      return [false, '', 0];
    }
    const gameDir = `${this.sandboxFilesDir}/games/${appId}`;
    if (!FileUtils.exists(gameDir)) {
      return [false, '', 0];
    }
    const files = FileUtils.listFilesRecursive(gameDir);
    if (!FileUtils.exists(gameDir+'/.harmonygal_receipt.json')) {
      // Keep previous user imports, but never advertise metadata or old generated samples.
      if (FileUtils.exists(gameDir+'/.harmonygal_appinfo.vdf') ||
        (FileUtils.exists(gameDir+'/manifest.json') && FileUtils.exists(gameDir+'/data/scenario/first.ks') &&
         files.length<=2)) return [false,'',0];
    }
    if (!files.some((item: LocalFileDescriptor) => !item.relativePath.startsWith('.harmonygal_') && !item.relativePath.endsWith('.dlpart') && item.size>0)) {
      return [false, '', 0];
    }
    let totalSize = 0;
    for (let i = 0; i < files.length; i++) {
      totalSize += files[i].size;
    }
    return [true, gameDir, totalSize];
  }

  // Build built-in playable demo library + curated Steam Galgames for Demo Mode
  buildDemoLibrary(): SteamGame[] {
    const games: SteamGame[] = [];
    for (let i = 0; i < KNOWN_STEAM_GALGAMES.length; i++) {
      const k = KNOWN_STEAM_GALGAMES[i];
      const isBuiltIn = k.appId === 9999001 || k.appId === 9999002;
      const localCheck = this.inspectLocalInstall(k.appId);
      games.push({
        appId: k.appId,
        name: k.title,
        zhName: k.zhTitle,
        developer: k.developer,
        playtimeMinutes: isBuiltIn ? 42 : (i * 135 + 60),
        lastPlayedTimestamp: Math.floor(Date.now() / 1000) - i * 86400,
        headerImageUrl: isBuiltIn
          ? ''
          : `https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/${k.appId}/header.jpg`,
        isVisualNovel: true,
        engineType: k.engineHint,
        installedOnPhone: isBuiltIn || localCheck[0],
        installPath: isBuiltIn ? `rawfile://sample_vn/${k.appId}` : localCheck[1],
        installedSizeBytes: isBuiltIn ? 2457600 : localCheck[2],
        cloudEnabled: k.cloudSupported,
        cloudSyncStatus: isBuiltIn ? 'synced' : 'pending_download',
        lastCloudSyncAt: Date.now() - 3600000,
        ufsRules: SteamCloudPlanner.extractUfsRulesFromVdf(k.appId, '')
      });
    }
    return games;
  }

  // Direct Steam AppID lookup (modeled on Ziqi-Yang/steam-depot-android #ID jump)
  async lookupAppById(appId: number): Promise<SteamGame> {
    const known = this.findKnownGalgame(appId);
    const localCheck = this.inspectLocalInstall(appId);
    let title = known !== null ? known.title : `Steam App ${appId}`;
    let zhTitle = known !== null ? known.zhTitle : `Steam App ${appId}`;
    let dev = known !== null ? known.developer : 'Steam Store';
    let headerImg = `https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/${appId}/header.jpg`;

    if (known === null) {
      const req = http.createHttp();
      try {
        const url = `${SteamEndpoints.STORE_API_BASE}/appdetails?appids=${appId}&l=schinese`;
        const resp = await req.request(url, {
          method: http.RequestMethod.GET,
          expectDataType: http.HttpDataType.STRING,
          connectTimeout: 8000,
          readTimeout: 10000
        });
        if (resp.responseCode === 200) {
          const mapObj = JSON.parse(resp.result as string) as Record<string, StoreAppDetailsEnvelope>;
          const env = mapObj[String(appId)];
          if (env !== undefined && env.success && env.data !== undefined) {
            if (env.data.name !== undefined && env.data.name.length > 0) {
              title = env.data.name;
              zhTitle = env.data.name;
            }
            if (env.data.developers !== undefined && env.data.developers.length > 0) {
              dev = env.data.developers[0];
            }
            if (env.data.header_image !== undefined && env.data.header_image.length > 0) {
              headerImg = env.data.header_image;
            }
          }
        }
      } catch (err) {
        Logger.warn('SteamLibrary', `Store appdetails lookup fallback for ${appId}: ${Logger.formatError(err)}`);
      } finally {
        req.destroy();
      }
    }

    return {
      appId: appId,
      name: title,
      zhName: zhTitle,
      developer: dev,
      playtimeMinutes: 0,
      lastPlayedTimestamp: Math.floor(Date.now() / 1000),
      headerImageUrl: headerImg,
      isVisualNovel: true,
      engineType: known !== null ? known.engineHint : 'unknown',
      installedOnPhone: localCheck[0],
      installPath: localCheck[1],
      installedSizeBytes: localCheck[2],
      cloudEnabled: true,
      cloudSyncStatus: localCheck[0] ? 'synced' : 'pending_download',
      lastCloudSyncAt: 0,
      ufsRules: SteamCloudPlanner.extractUfsRulesFromVdf(appId, '')
    };
  }

  async syncProfile(session: SteamSession): Promise<SteamSession> {
    if (session.isDemoMode || session.webApiKey.length === 0) {
      return session;
    }
    const req = http.createHttp();
    try {
      const url = `${SteamEndpoints.USER_SUMMARIES}?key=${encodeURIComponent(session.webApiKey)}&steamids=${session.steamId64}`;
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 10000,
        readTimeout: 15000
      });
      const parsed: PlayerSummaryApiResponse = JSON.parse(resp.result as string) as PlayerSummaryApiResponse;
      const players = parsed.response?.players ?? [];
      if (players.length > 0) {
        session.personaName = players[0].personaname;
        session.avatarUrl = players[0].avatarfull;
      }
    } catch (err) {
      Logger.warn('SteamLibrary', `Profile summary fetch skipped: ${String(err)}`);
    } finally {
      req.destroy();
    }
    return session;
  }

  private buildGamesFromOwnedEntries(rawEntries: OwnedGamesApiGame[], accountName: string): SteamGame[] {
    const games: SteamGame[] = [];

    // Always prepend the 2 built-in playable test titles so user can verify engine playback anytime
    const builtInDemo = this.buildDemoLibrary().filter(
      (g: SteamGame) => g.appId === 9999001 || g.appId === 9999002
    );
    for (let i = 0; i < builtInDemo.length; i++) {
      games.push(builtInDemo[i]);
    }

    for (let i = 0; i < rawEntries.length; i++) {
      const g = rawEntries[i];
      const known = this.findKnownGalgame(g.appid);
      const localCheck = this.inspectLocalInstall(g.appid);
      const rawName = g.name !== undefined && g.name.length > 0 ? g.name : `Steam App ${g.appid}`;

      games.push({
        appId: g.appid,
        name: rawName,
        zhName: known !== null ? known.zhTitle : rawName,
        developer: known !== null ? known.developer : 'Steam Store',
        playtimeMinutes: g.playtime_forever ?? 0,
        lastPlayedTimestamp: g.rtime_last_played ?? 0,
        headerImageUrl: `https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/${g.appid}/header.jpg`,
        isVisualNovel: this.guessIsVisualNovel(rawName, known),
        engineType: known !== null ? known.engineHint : 'unknown',
        installedOnPhone: localCheck[0],
        installPath: localCheck[1],
        installedSizeBytes: localCheck[2],
        cloudEnabled: known !== null ? known.cloudSupported : true,
        cloudSyncStatus: localCheck[0] ? 'synced' : 'unknown',
        lastCloudSyncAt: 0,
        ufsRules: SteamCloudPlanner.extractUfsRulesFromVdf(g.appid, '')
      });
    }

    // Sort: Visual Novels & Installed games first, then by playtime descending
    games.sort((a: SteamGame, b: SteamGame) => {
      if (a.installedOnPhone !== b.installedOnPhone) {
        return a.installedOnPhone ? -1 : 1;
      }
      if (a.isVisualNovel !== b.isVisualNovel) {
        return a.isVisualNovel ? -1 : 1;
      }
      return b.playtimeMinutes - a.playtimeMinutes;
    });

    Logger.info('SteamLibrary', `Loaded ${games.length} games from Steam account ${accountName}`);
    return games;
  }

  async fetchOwnedGames(session: SteamSession): Promise<SteamGame[]> {
    if (session.isDemoMode) {
      return this.buildDemoLibrary();
    }

    // Primary path: Authenticated Steam CM ServiceMethod Player.GetOwnedGames#1
    // Works without Web API Key, works for private profiles, and routes cleanly over wss://*.steamserver.net!
    try {
      const cm = SteamCmClient.getInstance();
      if (!cm.isLoggedOn()) {
        await cm.connectAndLogon(session);
      }
      const cmGames: ParsedOwnedGame[] = await cm.requestOwnedGames(session.steamId64);
      if (cmGames.length > 0) {
        const converted: OwnedGamesApiGame[] = [];
        for (let i = 0; i < cmGames.length; i++) {
          converted.push({
            appid: cmGames[i].appId,
            name: cmGames[i].name,
            playtime_forever: cmGames[i].playtimeForever,
            rtime_last_played: cmGames[i].lastPlayedTimestamp
          });
        }
        return this.buildGamesFromOwnedEntries(converted, session.accountName);
      }
    } catch (cmErr) {
      Logger.warn('SteamLibrary', `CM Player.GetOwnedGames#1 fallback to HTTPS Web API: ${Logger.formatError(cmErr)}`);
    }

    // Secondary path: HTTPS IPlayerService/GetOwnedGames/v1
    const req = http.createHttp();
    try {
      const validToken = await SteamAuthService.getInstance().ensureValidAccessToken(session);
      const authParam = session.webApiKey.length > 0
        ? `key=${encodeURIComponent(session.webApiKey)}`
        : `access_token=${encodeURIComponent(validToken)}`;
      const url =
        `${SteamEndpoints.PLAYER_OWNED_GAMES}?${authParam}` +
        `&steamid=${session.steamId64}&include_appinfo=1&include_played_free_games=1&format=json`;

      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 20000
      });
      if (resp.responseCode !== 200) {
        throw new Error(`GetOwnedGames HTTP ${resp.responseCode}`);
      }

      const parsed: OwnedGamesApiResponse = JSON.parse(resp.result as string) as OwnedGamesApiResponse;
      const apiGames = parsed.response?.games ?? [];
      return this.buildGamesFromOwnedEntries(apiGames, session.accountName);
    } finally {
      req.destroy();
    }
  }

  async fetchAchievements(session: SteamSession, appId: number): Promise<SteamAchievement[]> {
    if (session.isDemoMode || appId >= 9999000) {
      return [
        {
          apiName: 'ACH_FIRST_LAUNCH',
          displayName: '初次邂逅 · 鸿蒙启程',
          description: '在纯血鸿蒙手机上首次启动视觉小说引擎',
          achieved: true,
          unlockTime: Math.floor(Date.now() / 1000) - 600
        },
        {
          apiName: 'ACH_CLOUD_SYNC',
          displayName: '云端羁绊 · 无缝接力',
          description: '成功完成一次 Steam Cloud 双向存档同步',
          achieved: false,
          unlockTime: 0
        },
        {
          apiName: 'ACH_TRUE_END',
          displayName: '樱色电波 · True End',
          description: '在内置测试篇中抵达最终结局',
          achieved: false,
          unlockTime: 0
        }
      ];
    }

    const req = http.createHttp();
    try {
      const authParam = session.webApiKey.length > 0
        ? `key=${encodeURIComponent(session.webApiKey)}`
        : `access_token=${encodeURIComponent(session.accessToken)}`;
      const url = `${SteamEndpoints.USER_ACHIEVEMENTS}?${authParam}&steamid=${session.steamId64}&appid=${appId}&l=schinese`;
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 10000,
        readTimeout: 15000
      });
      const parsed: AchievementsApiResponse = JSON.parse(resp.result as string) as AchievementsApiResponse;
      const rawList = parsed.playerstats?.achievements ?? [];
      const list: SteamAchievement[] = [];
      for (let i = 0; i < rawList.length; i++) {
        const item = rawList[i];
        list.push({
          apiName: item.apiname,
          displayName: item.name ?? item.apiname,
          description: item.description ?? '',
          achieved: item.achieved === 1,
          unlockTime: item.unlocktime
        });
      }
      return list;
    } catch (err) {
      Logger.warn('SteamLibrary', `Achievements unavailable for ${appId}: ${Logger.formatError(err)}`);
      return [];
    } finally {
      req.destroy();
    }
  }
}
