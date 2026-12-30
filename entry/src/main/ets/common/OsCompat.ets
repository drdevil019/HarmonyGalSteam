import { deviceInfo } from '@kit.BasicServicesKit';

export enum HarmonyOsGeneration {
  HARMONYOS_5 = 'HarmonyOS 5.x (API 12-17)',
  HARMONYOS_6 = 'HarmonyOS 6.x (API 18-20)',
  HARMONYOS_7 = 'HarmonyOS 7.x (API 26+)',
  UNKNOWN = 'HarmonyOS NEXT'
}

export interface OsFeatureCapabilities {
  generation: HarmonyOsGeneration;
  sdkApiVersion: number;
  distributionOsVersion: string;
  supportsHighRefreshXComponent: boolean;
  supportsArkWebHardwareComposite: boolean;
  supportsEnhancedBackgroundTransfer: boolean;
  maxRecommendedChunkConcurrency: number;
  recommendedTextureCacheMb: number;
}

export class OsCompat {
  private static cached: OsFeatureCapabilities | null = null;

  static detect(): OsFeatureCapabilities {
    if (OsCompat.cached !== null) {
      return OsCompat.cached;
    }
    let apiVersion = 12;
    let distVersion = '5.0.0';
    try {
      apiVersion = deviceInfo.sdkApiVersion;
      distVersion = deviceInfo.distributionOSVersion || deviceInfo.osFullName || '5.0.0';
    } catch (_e) {
      apiVersion = 12;
      distVersion = '5.0.0';
    }

    let generation = HarmonyOsGeneration.HARMONYOS_5;
    if (apiVersion >= 26 || distVersion.startsWith('7.')) {
      generation = HarmonyOsGeneration.HARMONYOS_7;
    } else if (apiVersion >= 18 || distVersion.startsWith('6.')) {
      generation = HarmonyOsGeneration.HARMONYOS_6;
    } else if (apiVersion >= 12 || distVersion.startsWith('5.')) {
      generation = HarmonyOsGeneration.HARMONYOS_5;
    } else {
      generation = HarmonyOsGeneration.UNKNOWN;
    }

    const caps: OsFeatureCapabilities = {
      generation: generation,
      sdkApiVersion: apiVersion,
      distributionOsVersion: distVersion,
      supportsHighRefreshXComponent: apiVersion >= 18,
      supportsArkWebHardwareComposite: apiVersion >= 12,
      supportsEnhancedBackgroundTransfer: apiVersion >= 20,
      maxRecommendedChunkConcurrency: apiVersion >= 26 ? 8 : (apiVersion >= 20 ? 6 : 4),
      recommendedTextureCacheMb: apiVersion >= 26 ? 512 : (apiVersion >= 20 ? 384 : 256)
    };
    OsCompat.cached = caps;
    return caps;
  }

  static summaryText(): string {
    const c = OsCompat.detect();
    return `${c.generation} · API ${c.sdkApiVersion} (${c.distributionOsVersion})`;
  }
}
