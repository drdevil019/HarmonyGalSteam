// Strongly-typed Steam Protocol, Library, Depot, and Cloud UFS Models

export interface SteamSession {
  steamId64: string;
  accountName: string;
  personaName: string;
  avatarUrl: string;
  refreshToken: string;
  accessToken: string;
  webApiKey: string;
  loggedInAt: number;
  isDemoMode: boolean;
}

export interface SteamQrChallenge {
  clientId: string;
  requestIdBase64: string;
  challengeUrl: string;
  intervalSeconds: number;
}

export interface SteamCredentialChallenge {
  clientId: string;
  requestIdBase64: string;
  steamId64: string;
  requiresGuardCode: boolean;
  guardType: number; // 2=Email, 3=DeviceCode, 4=DeviceConfirmation
  guardMessage: string;
}

export interface SteamAchievement {
  apiName: string;
  displayName: string;
  description: string;
  achieved: boolean;
  unlockTime: number;
}

export interface SteamGame {
  appId: number;
  name: string;
  zhName: string;
  developer: string;
  playtimeMinutes: number;
  lastPlayedTimestamp: number;
  headerImageUrl: string;
  isVisualNovel: boolean;
  engineType: string;
  installedOnPhone: boolean;
  installPath: string;
  installedSizeBytes: number;
  cloudEnabled: boolean;
  cloudSyncStatus: string; // 'synced' | 'pending_upload' | 'pending_download' | 'conflict' | 'unknown'
  lastCloudSyncAt: number;
  ufsRules: UfsSaveRule[];
}

export interface SteamDepotInfo {
  depotId: number;
  name: string;
  osList: string;
  manifestGid: string;
  maxSizeBytes: number;
  language: string;
  sharedFromAppId?: number;
  dlcAppId?: number;
}

export interface SteamAppDepotPreview {
  appId: number;
  branch: string;
  availableBranches: string[];
  depots: SteamDepotInfo[];
  totalEstimatedBytes: number;
  sourceNote: string;
}

export interface VerifyGameResult {
  totalFiles: number;
  intactFiles: number;
  damagedOrMissingFiles: number;
  summary: string;
}

export interface ExecMemProbeResult {
  anonRwx: boolean;
  anonRwToRx: boolean;
  anonExecExecuted: boolean;
  forkSupported: boolean;
  errnoRwx: number;
  errnoRwToRx: number;
  errnoFork: number;
  arch: string;
  summary: string;
}

export interface ManifestChunk {
  chunkSha1Hex: string;
  checksumAdler32: number;
  offset: number;
  uncompressedSize: number;
  compressedSize: number;
}

export interface ManifestFileEntry {
  filename: string;
  size: number;
  flags: number;
  fileSha1Hex: string;
  chunks: ManifestChunk[];
  linkTarget: string;
}

export interface DepotManifest {
  depotId: number;
  manifestGid: string;
  creationTime: number;
  totalUncompressedSize: number;
  totalCompressedSize: number;
  filenamesEncrypted: boolean;
  files: ManifestFileEntry[];
}

export interface DownloadTask {
  taskId: string;
  appId: number;
  gameName: string;
  depotId: number;
  manifestGid: string;
  status: string; // 'queued' | 'fetching_manifest' | 'downloading' | 'verifying' | 'paused' | 'completed' | 'failed'
  totalBytes: number;
  downloadedBytes: number;
  totalChunks: number;
  completedChunks: number;
  speedBytesPerSec: number;
  targetDir: string;
  errorMessage: string;
  startedAt: number;
}

export interface UfsSaveRule {
  root: string;
  path: string;
  pattern: string;
  recursive: boolean;
  platforms: string[];
}

export interface CloudFileMeta {
  appId: number;
  filename: string;
  rootName: string;
  relativePath: string;
  size: number;
  timestampSec: number;
  sha1Hex: string;
  urlHost: string;
  urlPath: string;
  persisted: boolean;
}

export interface LocalSaveSnapshot {
  relativePath: string;
  rootName: string;
  cloudFilename: string;
  absolutePath: string;
  size: number;
  timestampSec: number;
  sha1Hex: string;
}

export interface CloudConflict {
  cloudFilename: string;
  localFile: LocalSaveSnapshot;
  remoteFile: CloudFileMeta;
  resolution: string; // 'unresolved' | 'use_cloud' | 'use_local' | 'keep_both'
}

export interface CloudSyncPlan {
  appId: number;
  toDownload: CloudFileMeta[];
  toUpload: LocalSaveSnapshot[];
  conflicts: CloudConflict[];
  upToDateCount: number;
  localFiles: LocalSaveSnapshot[];
  remoteFiles: CloudFileMeta[];
  matchingFiles: LocalSaveSnapshot[];
  accountKey: string;
}

export interface CloudSyncResult {
  appId: number;
  downloadedCount: number;
  uploadedCount: number;
  conflictCount: number;
  backupSnapshotDir: string;
  completedAt: number;
  errors: string[];
}
