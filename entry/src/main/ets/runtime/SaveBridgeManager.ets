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

  private resolveSlotPath(appId: number, slotId: number, rootName: string = 'GameInstall',
    session: SteamSession | null = null): string {
    const account = SteamCloudPlanner.accountKey(session,appId);
    const base = SteamCloudPlanner.accountBase(this.sandboxFilesDir,account);
    return SteamCloudPlanner.mapCloudPathToHarmonySandbox(
      account==='demo' ? base : base+'/player',
      appId,
      rootName,
      `savedata/slot_${slotId}.json`
    );
  }

  saveVnSlot(appId: number, slot: VnSaveSlot, rootName: string = 'GameInstall',
    session: SteamSession | null = null): string {
    const target = this.resolveSlotPath(appId, slot.slotId, rootName, session);
    FileUtils.writeTextAtomic(target, JSON.stringify(slot, null, 2));
    Logger.info('SaveBridge', `Saved AppID=${appId} slot=${slot.slotId} -> ${target}`);
    return target;
  }

  loadVnSlot(appId: number, slotId: number, rootName: string = 'GameInstall',
    session: SteamSession | null = null): VnSaveSlot | null {
    const target = this.resolveSlotPath(appId, slotId, rootName, session);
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

  listVnSlots(appId: number, rootName: string = 'GameInstall', maxSlots: number = 12,
    session: SteamSession | null = null): VnSaveSlot[] {
    const slots: VnSaveSlot[] = [];
    for (let id = 0; id < maxSlots; id++) {
      const slot = this.loadVnSlot(appId, id, rootName, session);
      if (slot !== null) {
        slots.push(slot);
      }
    }
    return slots;
  }

  saveWebStoragePayload(appId: number, key: string, content: string, rootName: string = 'GameInstall',
    session: SteamSession | null = null): string {
    const safeKey = key.replace(/[^a-zA-Z0-9._-]/g, '_');
    const target = SteamCloudPlanner.mapCloudPathToHarmonySandbox(
      SteamCloudPlanner.accountBase(this.sandboxFilesDir, SteamCloudPlanner.accountKey(session, appId)),
      appId,
      rootName,
      `saves/${safeKey}.json`
    );
    FileUtils.writeTextAtomic(target, content);
    return target;
  }

  loadWebStoragePayload(appId: number, key: string, rootName: string = 'GameInstall',
    session: SteamSession | null = null): string {
    const safeKey = key.replace(/[^a-zA-Z0-9._-]/g, '_');
    const target = SteamCloudPlanner.mapCloudPathToHarmonySandbox(
      SteamCloudPlanner.accountBase(this.sandboxFilesDir, SteamCloudPlanner.accountKey(session, appId)),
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
      if (plan.conflicts.length > 0) return false;
      const result = await cloud.executeSyncPlan(session, plan);
      return result.errors.length === 0 && result.conflictCount === 0;
    } catch (err) {
      Logger.warn('SaveBridge', `Background auto-sync deferred for ${appId}: ${String(err)}`);
      return false;
    }
  }
}
