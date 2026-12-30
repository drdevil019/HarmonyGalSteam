// HarmonyGalSteam - Steam & Galgame Constants (Strict ArkTS)

export class SteamEndpoints {
  static readonly WEB_API_BASE: string = 'https://api.steampowered.com';
  static readonly STORE_API_BASE: string = 'https://store.steampowered.com/api';
  static readonly CDN_FALLBACK_HOST: string = 'https://cache1-hkg1.steamcontent.com';
  static readonly CDN_USER_AGENT: string = 'Valve/Steam HTTP Client 1.0';

  // Modern IAuthenticationService (Protobuf over HTTPS)
  static readonly AUTH_GET_RSA_KEY: string =
    'https://api.steampowered.com/IAuthenticationService/GetPasswordRSAPublicKey/v1/';
  static readonly AUTH_BEGIN_QR: string =
    'https://api.steampowered.com/IAuthenticationService/BeginAuthSessionViaQR/v1/';
  static readonly AUTH_BEGIN_CREDENTIALS: string =
    'https://api.steampowered.com/IAuthenticationService/BeginAuthSessionViaCredentials/v1/';
  static readonly AUTH_UPDATE_GUARD: string =
    'https://api.steampowered.com/IAuthenticationService/UpdateAuthSessionWithSteamGuardCode/v1/';
  static readonly AUTH_POLL_STATUS: string =
    'https://api.steampowered.com/IAuthenticationService/PollAuthSessionStatus/v1/';
  static readonly AUTH_GENERATE_TOKEN: string =
    'https://api.steampowered.com/IAuthenticationService/GenerateAccessTokenForApp/v1/';

  // Directory & Content Server APIs
  static readonly CM_LIST_CONNECT: string =
    'https://api.steampowered.com/ISteamDirectory/GetCMListForConnect/v1/?cmtype=websockets&realm=1&maxcount=12';
  static readonly CONTENT_SERVERS: string =
    'https://api.steampowered.com/IContentServerDirectoryService/GetServersForSteamPipe/v1/';
  static readonly MANIFEST_REQUEST_CODE: string =
    'https://api.steampowered.com/IContentServerDirectoryService/GetManifestRequestCode/v1/';

  // Player / Library / Stats / Cloud APIs
  static readonly PLAYER_OWNED_GAMES: string =
    'https://api.steampowered.com/IPlayerService/GetOwnedGames/v1/';
  static readonly PLAYER_RECENT_GAMES: string =
    'https://api.steampowered.com/IPlayerService/GetRecentlyPlayedGames/v1/';
  static readonly USER_SUMMARIES: string =
    'https://api.steampowered.com/ISteamUser/GetPlayerSummaries/v2/';
  static readonly USER_ACHIEVEMENTS: string =
    'https://api.steampowered.com/ISteamUserStats/GetPlayerAchievements/v1/';
  static readonly CLOUD_ENUMERATE_FILES: string =
    'https://api.steampowered.com/ICloudService/EnumerateUserFiles/v1/';
  static readonly CLOUD_GET_FILE_LIST_CHANGE: string =
    'https://api.steampowered.com/ICloudService/GetAppFileListChange/v1/';
  static readonly CLOUD_CLIENT_DOWNLOAD: string =
    'https://api.steampowered.com/ICloudService/ClientFileDownload/v1/';
  static readonly CLOUD_BEGIN_UPLOAD: string =
    'https://api.steampowered.com/ICloudService/ClientBeginFileUpload/v1/';
  static readonly CLOUD_COMMIT_UPLOAD: string =
    'https://api.steampowered.com/ICloudService/ClientCommitFileUpload/v1/';
  static readonly CLOUD_DELETE_FILE: string =
    'https://api.steampowered.com/ICloudService/ClientDeleteFile/v1/';
}

export class SteamEMsg {
  static readonly PROTO_MASK: number = 0x80000000;
  static readonly MULTI: number = 1;
  static readonly SERVICE_METHOD_RESPONSE: number = 147;
  static readonly SERVICE_METHOD_CALL_FROM_CLIENT: number = 151;
  static readonly CLIENT_HEARTBEAT: number = 703;
  static readonly CLIENT_LOGON_RESPONSE: number = 751;
  static readonly CLIENT_LOGOFF: number = 706;
  static readonly CLIENT_GET_DEPOT_DECRYPTION_KEY: number = 5438;
  static readonly CLIENT_GET_DEPOT_DECRYPTION_KEY_RESPONSE: number = 5439;
  static readonly CLIENT_LOGON: number = 5514;
  static readonly CLIENT_PICS_PRODUCT_INFO_REQUEST: number = 8903;
  static readonly CLIENT_PICS_PRODUCT_INFO_RESPONSE: number = 8904;
  static readonly CLIENT_PICS_ACCESS_TOKEN_REQUEST: number = 8905;
  static readonly CLIENT_PICS_ACCESS_TOKEN_RESPONSE: number = 8906;
}

export class SteamManifestMagic {
  static readonly PAYLOAD: number = 0x71F617D0;
  static readonly METADATA: number = 0x1F4812BE;
  static readonly SIGNATURE: number = 0x1B81B817;
  static readonly END_OF_MANIFEST: number = 0x32C415AB;
}

export class SteamUfsRoot {
  static readonly DEFAULT: string = 'default';
  static readonly GAME_INSTALL: string = 'gameinstall';
  static readonly WIN_MY_DOCUMENTS: string = 'winmydocuments';
  static readonly WIN_APP_DATA_LOCAL: string = 'winappdatalocal';
  static readonly WIN_APP_DATA_ROAMING: string = 'winappdataroaming';
  static readonly WIN_SAVED_GAMES: string = 'winsavedgames';
  static readonly STEAM_CLOUD_DOCUMENTS: string = 'steamclouddocuments';
  static readonly LINUX_HOME: string = 'linuxhome';
  static readonly LINUX_XDG_DATA_HOME: string = 'linuxxdgdatahome';
  static readonly MAC_HOME: string = 'machome';

  static fromSandboxSubdir(subdir: string): string {
    const names: string[] = ['GameInstall', 'WinMyDocuments', 'WinAppDataLocal', 'WinAppDataRoaming',
      'WinSavedGames', 'SteamCloudDocuments', 'LinuxHome', 'LinuxXdgDataHome', 'MacHome', 'Default'];
    for (let i = 0; i < names.length; i++) {
      if (SteamUfsRoot.toSandboxSubdir(names[i]) === subdir) return names[i];
    }
    throw new Error(`Unknown save directory: ${subdir}`);
  }

  static toSandboxSubdir(rootName: string): string {
    const normalized = rootName.trim().toLowerCase();
    switch (normalized) {
      case 'gameinstall':
      case 'appinstall':
        return 'gameinstall';
      case 'winmydocuments':
        return 'win_documents';
      case 'winappdatalocal':
        return 'win_appdata_local';
      case 'winappdataroaming':
        return 'win_appdata_roaming';
      case 'winsavedgames':
        return 'win_saved_games';
      case 'steamclouddocuments':
        return 'steam_cloud_docs';
      case 'linuxhome':
        return 'linux_home';
      case 'linuxxdgdatahome':
        return 'linux_xdg_data';
      case 'machome':
        return 'mac_home';
      default:
        return 'default_root';
    }
  }
}

export interface KnownGalgameEntry {
  appId: number;
  title: string;
  zhTitle: string;
  developer: string;
  engineHint: string;
  defaultUfsRoot: string;
  defaultSavePattern: string;
  cloudSupported: boolean;
}

// Curated database of popular Steam Galgames / Visual Novels for instant engine hints & UFS fallback rules
export const KNOWN_STEAM_GALGAMES: KnownGalgameEntry[] = [
  {
    appId: 1144400,
    title: 'Senren*Banka',
    zhTitle: '千恋＊万花',
    developer: 'Yuzusoft',
    engineHint: 'kirikiri',
    defaultUfsRoot: 'WinAppDataRoaming',
    defaultSavePattern: 'yuzusoft/senrenbanka/*',
    cloudSupported: true
  },
  {
    appId: 888790,
    title: 'Sabbat of the Witch',
    zhTitle: '魔女的夜宴',
    developer: 'Yuzusoft',
    engineHint: 'kirikiri',
    defaultUfsRoot: 'WinAppDataRoaming',
    defaultSavePattern: 'yuzusoft/sabbat/*',
    cloudSupported: true
  },
  {
    appId: 1277930,
    title: 'RIDDLE JOKER',
    zhTitle: 'RIDDLE JOKER',
    developer: 'Yuzusoft',
    engineHint: 'kirikiri',
    defaultUfsRoot: 'WinAppDataRoaming',
    defaultSavePattern: 'yuzusoft/riddlejoker/*',
    cloudSupported: true
  },
  {
    appId: 1230140,
    title: 'ATRI -My Dear Moments-',
    zhTitle: 'ATRI -My Dear Moments-',
    developer: 'Frontwing / Makura',
    engineHint: 'artemis',
    defaultUfsRoot: 'WinMyDocuments',
    defaultSavePattern: 'ATRI/*',
    cloudSupported: true
  },
  {
    appId: 2536840,
    title: 'GINKA',
    zhTitle: 'GINKA',
    developer: 'Frontwing',
    engineHint: 'artemis',
    defaultUfsRoot: 'WinMyDocuments',
    defaultSavePattern: 'GINKA/*',
    cloudSupported: true
  },
  {
    appId: 897220,
    title: 'Summer Pockets',
    zhTitle: 'Summer Pockets',
    developer: 'Key / VisualArts',
    engineHint: 'siglus',
    defaultUfsRoot: 'WinMyDocuments',
    defaultSavePattern: 'KEY/SummerPockets/*',
    cloudSupported: true
  },
  {
    appId: 324160,
    title: 'CLANNAD',
    zhTitle: 'CLANNAD',
    developer: 'Key / VisualArts',
    engineHint: 'siglus',
    defaultUfsRoot: 'GameInstall',
    defaultSavePattern: 'savedata/*',
    cloudSupported: true
  },
  {
    appId: 412830,
    title: 'STEINS;GATE',
    zhTitle: '命运石之门 (STEINS;GATE)',
    developer: 'MAGES. / 5pb.',
    engineHint: 'windows_pe',
    defaultUfsRoot: 'WinMyDocuments',
    defaultSavePattern: 'My Games/mages_steam/STEINS GATE/*',
    cloudSupported: true
  },
  {
    appId: 333600,
    title: 'NEKOPARA Vol. 1',
    zhTitle: '巧克力与香子兰 Vol.1',
    developer: 'NEKO WORKs',
    engineHint: 'kirikiri',
    defaultUfsRoot: 'GameInstall',
    defaultSavePattern: 'savedata/*',
    cloudSupported: true
  },
  {
    appId: 698780,
    title: 'Doki Doki Literature Club!',
    zhTitle: '心跳文学部',
    developer: 'Team Salvato',
    engineHint: 'renpy',
    defaultUfsRoot: 'WinAppDataRoaming',
    defaultSavePattern: 'RenPy/DDLC-*/*',
    cloudSupported: true
  },
  {
    appId: 3064370,
    title: 'Fate/stay night REMASTERED',
    zhTitle: 'Fate/stay night REMASTERED',
    developer: 'TYPE-MOON',
    engineHint: 'unity',
    defaultUfsRoot: 'WinAppDataLocal',
    defaultSavePattern: 'TYPE-MOON/FateStayNight/*',
    cloudSupported: true
  },
  {
    appId: 1202540,
    title: 'Marco & The Galaxy Dragon',
    zhTitle: '丸子与银河龙',
    developer: 'TOKYOTOON',
    engineHint: 'kirikiri',
    defaultUfsRoot: 'WinMyDocuments',
    defaultSavePattern: 'TOKYOTOON/Marco/*',
    cloudSupported: true
  },
  {
    appId: 447530,
    title: 'VA-11 Hall-A: Cyberpunk Bartender Action',
    zhTitle: '赛博朋克酒保行动',
    developer: 'Sukeban Games',
    engineHint: 'windows_pe',
    defaultUfsRoot: 'WinAppDataLocal',
    defaultSavePattern: 'VA_11_Hall_A/*',
    cloudSupported: true
  },
  {
    appId: 9999001,
    title: 'Sakura Signal: Harmony Demo',
    zhTitle: '樱色电波：鸿蒙原生测试篇 (内置)',
    developer: 'HarmonyGalSteam',
    engineHint: 'kirikiri',
    defaultUfsRoot: 'GameInstall',
    defaultSavePattern: 'savedata/*.json',
    cloudSupported: true
  },
  {
    appId: 9999002,
    title: 'Starlight Cafe (WebGAL Demo)',
    zhTitle: '星光咖啡馆 (ArkWeb HTML5 测试篇)',
    developer: 'HarmonyGalSteam',
    engineHint: 'web_html5',
    defaultUfsRoot: 'GameInstall',
    defaultSavePattern: 'saves/*.json',
    cloudSupported: true
  }
];

export const VN_GENRE_KEYWORDS: string[] = [
  'visual novel',
  'galgame',
  'anime',
  'dating sim',
  'story rich',
  'interactive fiction',
  '视觉小说',
  '文字冒险',
  '恋爱模拟'
];

export interface SteamDownloadRegionOption {
  cellId: number;
  label: string;
}

export const STEAM_DOWNLOAD_REGIONS: SteamDownloadRegionOption[] = [
  { cellId: 0, label: '自动优选' },
  { cellId: 32, label: '中国·上海' },
  { cellId: 33, label: '中国·北京' },
  { cellId: 108, label: '中国·香港' },
  { cellId: 52, label: '日本·东京' },
  { cellId: 1, label: '全球节点' }
];

export class AppStorageKeys {
  static readonly SESSION: string = 'steam_session';
  static readonly LIBRARY: string = 'steam_library';
  static readonly ACTIVE_DOWNLOADS: string = 'active_downloads';
  static readonly CLOUD_STATUS_MAP: string = 'cloud_status_map';
  static readonly RUNTIME_PREFS: string = 'runtime_prefs';
  static readonly COMPANION_CONFIG: string = 'companion_config';
  static readonly DOWNLOAD_CELL_ID: string = 'download_cell_id';
  static readonly EXEC_MEM_PROBE: string = 'exec_mem_probe';
}
