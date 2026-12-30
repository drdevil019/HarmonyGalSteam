// Strict TypeScript declarations for native C++ NAPI library libgalengine.so

export const getEngineVersion: () => string;

export const inspectArchive: (archivePath: string) => string;

export const extractArchiveEntry: (archivePath: string, entryName: string) => ArrayBuffer;

export const extractArchiveAll: (archivePath: string, outputDir: string) => number;

export const decompressZlib: (data: ArrayBuffer) => ArrayBuffer;

export const unpackSteamManifestContainer: (rawZipBytes: ArrayBuffer) => ArrayBuffer;

export const decryptSteamChunk: (encryptedBytes: ArrayBuffer, depotKey: ArrayBuffer) => ArrayBuffer;

export const decryptAndDecompressSteamChunk: (
  encryptedBytes: ArrayBuffer,
  depotKey: ArrayBuffer,
  expectedSize: number
) => ArrayBuffer;

export const computeSha1Hex: (data: ArrayBuffer) => string;

export const setVnSceneVisual: (
  bgKey: string,
  leftSprite: string,
  centerSprite: string,
  rightSprite: string
) => void;

export const triggerVnTouch: (x: number, y: number, action: number) => void;

export const playNativeAudio: (
  channel: string,
  filePath: string,
  loop: boolean,
  volume: number
) => boolean;

export const stopNativeAudio: (channel: string) => void;

export const loadExternalEnginePlugin: (soPath: string, gameDir: string) => boolean;

export const decodeTlgToBmp: (tlgBytes: ArrayBuffer) => ArrayBuffer;

export const parsePsbScenario: (psbOrMdfBytes: ArrayBuffer) => string;

export const decodeNscriptDat: (nscriptBytes: ArrayBuffer) => string;

export const decodeTextAuto: (rawTextBytes: ArrayBuffer) => string;

export const inspectPeExecutable: (exePath: string) => string;
