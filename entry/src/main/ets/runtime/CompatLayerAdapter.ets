// Compatibility Layer & PC Companion Bridge Adapter
// Bridges closed-source Windows-only Galgames (Siglus / Unity / Encrypted PE) via:
// 1) Optional native ARM64 .so engine plugins (libkrkrsdl3.so, librenpy_ohos.so, libbox64_wine.so)
// 2) HarmonyGalSteam PC Companion LAN server for one-click Wi-Fi asset transfer or remote play + local Cloud Sync

import { http } from '@kit.NetworkKit';
import { FileUtils } from '../common/FileUtils';
import { Logger } from '../common/Logger';
import { CompanionConfig } from '../model/GalgameModels';
import galEngine from 'libgalengine.so';

export interface CompanionGameEntry {
  appId: number;
  name: string;
  engine: string;
  sizeBytes: number;
  hasPhoneBundle: boolean;
  streamUrl: string;
}

interface CompanionStatusResponse {
  ok: boolean;
  serverName?: string;
  version?: string;
  games?: CompanionGameEntry[];
}

export class CompatLayerAdapter {
  private static instance: CompatLayerAdapter | null = null;
  private config: CompanionConfig = {
    enabled: false,
    hostUrl: 'http://192.168.1.100:8765',
    pairingToken: '',
    lastConnectedAt: 0
  };

  static getInstance(): CompatLayerAdapter {
    if (CompatLayerAdapter.instance === null) {
      CompatLayerAdapter.instance = new CompatLayerAdapter();
    }
    return CompatLayerAdapter.instance;
  }

  getConfig(): CompanionConfig {
    return this.config;
  }

  updateConfig(next: CompanionConfig): void {
    this.config = next;
  }

  // Attempt to load an external native .so engine core inside HarmonyOS sandbox
  tryLaunchExternalSo(soPath: string, gameDir: string): boolean {
    if (soPath.trim().length === 0 || !FileUtils.exists(soPath)) {
      Logger.warn('CompatLayer', `External .so plugin not found at ${soPath}`);
      return false;
    }
    const ok = galEngine.loadExternalEnginePlugin(soPath, gameDir);
    Logger.info('CompatLayer', `External .so launch (${soPath}) => ${ok}`);
    return ok;
  }

  // Ping HarmonyGalSteam PC Companion over Wi-Fi / LAN
  async probeCompanion(): Promise<CompanionGameEntry[]> {
    const req = http.createHttp();
    try {
      const url = `${this.config.hostUrl.replace(/\/+$/, '')}/api/status`;
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        header: {
          'X-HarmonyGal-Token': this.config.pairingToken
        },
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 5000,
        readTimeout: 8000
      });
      if (resp.responseCode !== 200) {
        throw new Error(`Companion HTTP ${resp.responseCode}`);
      }
      const parsed: CompanionStatusResponse = JSON.parse(resp.result as string) as CompanionStatusResponse;
      if (parsed.ok) {
        this.config.lastConnectedAt = Date.now();
        return parsed.games ?? [];
      }
      return [];
    } catch (err) {
      Logger.warn('CompatLayer', `Companion probe failed: ${String(err)}`);
      return [];
    } finally {
      req.destroy();
    }
  }

  // Pull converted phone-ready scenario & asset JSON manifest from PC Companion into sandbox
  async pullCompanionScenarioBundle(appId: number, targetGameDir: string): Promise<boolean> {
    const req = http.createHttp();
    try {
      const url = `${this.config.hostUrl.replace(/\/+$/, '')}/api/export/${appId}/first.ks`;
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        header: {
          'X-HarmonyGal-Token': this.config.pairingToken
        },
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 8000,
        readTimeout: 20000
      });
      if (resp.responseCode !== 200) {
        return false;
      }
      FileUtils.writeTextAtomic(`${targetGameDir}/data/scenario/first.ks`, resp.result as string);
      return true;
    } catch (err) {
      Logger.error('CompatLayer', `Failed pulling companion bundle for ${appId}: ${String(err)}`);
      return false;
    } finally {
      req.destroy();
    }
  }
}
