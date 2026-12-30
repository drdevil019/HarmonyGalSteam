// SaveBridgeManager - Unifies Native VN saves & ArkWeb saves into Steam UFS Sandbox + Auto Steam Cloud Sync

import { FileUtils } from '../common/FileUtils';
import { Logger } from '../common/Logger';
import { VnSaveSlot } from '../model/GalgameModels';
import { SteamSession, UfsSaveRule } from '../model/SteamModels';
import { SteamCloudPlanner } from '../steam/SteamCloudPlanner';
import { SteamCloudSyncService } from '../steam/SteamCloudSyncService';

export class SaveBridgeManager {
  private static instance: SaveBridgeManager | null = null;
  private sandboxFilesDir: string = '';

  static getInstance(): SaveBridgeManager {
    if (SaveBridgeManager.instance === null) {
      SaveBridgeManager.instance = new SaveBridgeManager();
    }
    return SaveBridgeManager.instance;
  }

  setSandboxDir(filesDir: string): void {
    this.sandboxFilesDir = filesDir;
  }

  private resolveSlotPath(appId: number, slotId: number, rootName: string = 'GameInstall'): string {
    return SteamCloudPlanner.mapCloudPathToHarmonySandbox(
      this.sandboxFilesDir,
      appId,
      rootName,
      `savedata/slot_${slotId}.json`
    );
  }

  saveVnSlot(appId: number, slot: VnSaveSlot, rootName: string = 'GameInstall'): string {
    const target = this.resolveSlotPath(appId, slot.slotId, rootName);
    FileUtils.writeTextAtomic(target, JSON.stringify(slot, null, 2));
    Logger.info('SaveBridge', `Saved AppID=${appId} slot=${slot.slotId} -> ${target}`);
    return target;
  }

  loadVnSlot(appId: number, slotId: number, rootName: string = 'GameInstall'): VnSaveSlot | null {
    const target = this.resolveSlotPath(appId, slotId, rootName);
    if (!FileUtils.exists(target)) {
      return null;
    }
    try {
      return JSON.parse(FileUtils.readText(target)) as VnSaveSlot;
    } catch (err) {
      Logger.error('SaveBridge', `Failed reading slot ${slotId}: ${String(err)}`);
      return null;
    }
  }

  listVnSlots(appId: number, rootName: string = 'GameInstall', maxSlots: number = 12): VnSaveSlot[] {
    const slots: VnSaveSlot[] = [];
    for (let id = 0; id < maxSlots; id++) {
      const slot = this.loadVnSlot(appId, id, rootName);
      if (slot !== null) {
        slots.push(slot);
      }
    }
    return slots;
  }

  saveWebStoragePayload(appId: number, key: string, content: string, rootName: string = 'GameInstall'): string {
    const safeKey = key.replace(/[^a-zA-Z0-9._-]/g, '_');
    const target = SteamCloudPlanner.mapCloudPathToHarmonySandbox(
      this.sandboxFilesDir,
      appId,
      rootName,
      `saves/${safeKey}.json`
    );
    FileUtils.writeTextAtomic(target, content);
    return target;
  }

  loadWebStoragePayload(appId: number, key: string, rootName: string = 'GameInstall'): string {
    const safeKey = key.replace(/[^a-zA-Z0-9._-]/g, '_');
    const target = SteamCloudPlanner.mapCloudPathToHarmonySandbox(
      this.sandboxFilesDir,
      appId,
      rootName,
      `saves/${safeKey}.json`
    );
    if (!FileUtils.exists(target)) {
      return '';
    }
    return FileUtils.readText(target);
  }

  async syncNowIfEnabled(
    session: SteamSession | null,
    appId: number,
    rules: UfsSaveRule[],
    autoSync: boolean
  ): Promise<boolean> {
    if (!autoSync || session === null) {
      return false;
    }
    try {
      const cloud = SteamCloudSyncService.getInstance();
      const plan = await cloud.planSync(session, appId, rules);
      if (plan.conflicts.length === 0 && (plan.toUpload.length > 0 || plan.toDownload.length > 0)) {
        await cloud.executeSyncPlan(session, plan);
        return true;
      }
      return plan.conflicts.length === 0;
    } catch (err) {
      Logger.warn('SaveBridge', `Background auto-sync deferred for ${appId}: ${Logger.formatError(err)}`);
      return false;
    }
  }
}
