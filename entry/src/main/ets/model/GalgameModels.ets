// Galgame Multi-Engine Runtime & Visual Novel State Models

export enum GalEngineType {
  KIRIKIRI = 'kirikiri',
  RENPY = 'renpy',
  ARTEMIS = 'artemis',
  BGI = 'bgi',
  ONSCRIPTER = 'onscripter',
  WEB_HTML5 = 'web_html5',
  TYRANO = 'tyrano',
  RPGMAKER_MV_MZ = 'rpgmaker',
  SIGLUS = 'siglus',
  UNITY = 'unity',
  WINDOWS_PE = 'windows_pe',
  UNKNOWN = 'unknown'
}

export interface DetectedEngineInfo {
  engineType: GalEngineType;
  engineLabel: string;
  executionMode: string; // 'native_vn' | 'arkweb_native' | 'native_so_plugin' | 'companion_bridge'
  entryFile: string;
  archiveFiles: string[];
  saveDirectory: string;
  compatibilityScore: number; // 0..100
  notes: string;
}

export enum VnCommandType {
  DIALOGUE = 'dialogue',
  BACKGROUND = 'background',
  SPRITE = 'sprite',
  CLEAR_SPRITES = 'clear_sprites',
  BGM = 'bgm',
  STOP_BGM = 'stop_bgm',
  VOICE = 'voice',
  SE = 'se',
  EFFECT = 'effect',
  VIDEO = 'video',
  CHOICE = 'choice',
  LABEL = 'label',
  JUMP = 'jump',
  CALL = 'call',
  RETURN = 'return',
  SET_VAR = 'set_var',
  IF_JUMP = 'if_jump',
  UNLOCK_ACHIEVEMENT = 'unlock_achievement',
  END = 'end'
}

export interface VnChoiceOption {
  text: string;
  targetLabel: string;
  conditionVar: string;
}

export interface VnScriptCommand {
  index: number;
  type: VnCommandType;
  speaker: string;
  text: string;
  asset: string;
  slot: string; // 'left' | 'center' | 'right'
  targetLabel: string;
  varName: string;
  varValue: string;
  choices: VnChoiceOption[];
}

export interface VnBacklogEntry {
  commandIndex: number;
  speaker: string;
  text: string;
  voiceAsset: string;
}

export interface VnSceneState {
  appId: number;
  scriptName: string;
  commandIndex: number;
  backgroundAsset: string;
  leftSprite: string;
  centerSprite: string;
  rightSprite: string;
  bgmAsset: string;
  voiceAsset: string;
  seAsset: string;
  pendingEffect: string;
  videoAsset: string;
  speaker: string;
  dialogueText: string;
  activeChoices: VnChoiceOption[];
  variables: Record<string, string>;
  backlog: VnBacklogEntry[];
  finished: boolean;
}

export interface VnSaveSlot {
  slotId: number;
  appId: number;
  title: string;
  previewText: string;
  speaker: string;
  savedAt: number;
  playtimeSeconds: number;
  sceneState: VnSceneState;
}

export interface RuntimePreferences {
  textSpeedCharsPerSec: number;
  autoReadDelayMs: number;
  bgmVolume: number;
  voiceVolume: number;
  seVolume: number;
  autoCloudSyncOnSave: boolean;
  autoCloudSyncOnExit: boolean;
  landscapeLock: boolean;
  preferExternalSoPlugin: boolean;
  externalPluginPath: string;
}

export interface CompanionConfig {
  enabled: boolean;
  hostUrl: string; // e.g. http://192.168.1.50:8765
  pairingToken: string;
  lastConnectedAt: number;
}
