// Steam Cloud (UFS) Rule Extractor & 3-Way Bi-Directional Sync Planner
// Pure ArkTS - handles UFS VDF rules, HarmonyOS sandbox path virtualization, glob matching & conflict detection

import { KNOWN_STEAM_GALGAMES, SteamUfsRoot } from '../common/Constants';
import { VdfNode, VdfParser } from '../common/VdfParser';
import {
  CloudConflict,
  CloudFileMeta,
  CloudSyncPlan,
  LocalSaveSnapshot,
  UfsSaveRule
} from '../model/SteamModels';

export interface SyncBaselineRecord {
  cloudFilename: string;
  sha1Hex: string;
  syncedAtSec: number;
}

export class SteamCloudPlanner {
  // Parse Steam PICSProductInfo VDF and extract all ufs.savefiles rules
  static extractUfsRulesFromVdf(appId: number, vdfText: string): UfsSaveRule[] {
    const rules: UfsSaveRule[] = [];
    if (vdfText.trim().length > 0) {
      const root = VdfParser.parseText(vdfText);
      // Real Steam PICS AppInfo VDF wraps everything under `"appinfo" -> "ufs" -> "savefiles"`
      let ufsNode: VdfNode | null = root.getPath(['appinfo', 'ufs', 'savefiles']);
      if (ufsNode === null) {
        ufsNode = root.getPath(['ufs', 'savefiles']);
      }
      if (ufsNode === null) {
        ufsNode = root.getPath([String(appId), 'ufs', 'savefiles']);
      }
      if (ufsNode !== null) {
        const entries = ufsNode.childList();
        for (let i = 0; i < entries.length; i++) {
          const entry = entries[i];
          const rootName = entry.getString('root', 'GameInstall');
          const path = entry.getString('path', '').replace(/\\/g, '/');
          const pattern = entry.getString('pattern', '*');
          const recursiveStr = entry.getString('recursive', '0');
          const platforms: string[] = [];
          const platNode = entry.getChild('platforms');
          if (platNode !== null) {
            const pList = platNode.childList();
            for (let j = 0; j < pList.length; j++) {
              if (pList[j].stringValue !== null) {
                platforms.push(pList[j].stringValue!.toLowerCase());
              }
            }
          }
          rules.push({
            root: rootName,
            path: path,
            pattern: pattern,
            recursive: recursiveStr === '1' || recursiveStr.toLowerCase() === 'true',
            platforms: platforms.length > 0 ? platforms : ['windows']
          });
        }
      }
    }

    if (rules.length === 0) {
      // Fallback to curated Galgame UFS rules database
      for (let i = 0; i < KNOWN_STEAM_GALGAMES.length; i++) {
        const known = KNOWN_STEAM_GALGAMES[i];
        if (known.appId === appId) {
          const slashIdx = known.defaultSavePattern.lastIndexOf('/');
          const dirPart = slashIdx >= 0 ? known.defaultSavePattern.substring(0, slashIdx) : '';
          const patPart = slashIdx >= 0 ? known.defaultSavePattern.substring(slashIdx + 1) : known.defaultSavePattern;
          rules.push({
            root: known.defaultUfsRoot,
            path: dirPart,
            pattern: patPart,
            recursive: true,
            platforms: ['windows', 'linux', 'macos']
          });
          break;
        }
      }
    }

    if (rules.length === 0) {
      // Universal generic fallback so non-catalog Galgames can still sync under GameInstall/savedata
      rules.push({
        root: 'GameInstall',
        path: 'savedata',
        pattern: '*',
        recursive: true,
        platforms: ['windows', 'linux', 'macos']
      });
    }

    return rules;
  }

  // Convert a Steam UFS root + relative filename into a HarmonyOS sandbox absolute path
  static mapCloudPathToHarmonySandbox(
    sandboxBaseDir: string,
    appId: number,
    rootName: string,
    relativePath: string
  ): string {
    const cleanBase = sandboxBaseDir.replace(/\\/g, '/').replace(/\/+$/, '');
    const subdir = SteamUfsRoot.toSandboxSubdir(rootName);
    const cleanRel = relativePath
      .replace(/\\/g, '/')
      .replace(/^\/+/, '')
      .replace(/\.\.\//g, '');
    return `${cleanBase}/saves/${appId}/${subdir}/${cleanRel}`;
  }

  // Canonical Steam Cloud filename key (preserves root tag for multi-root games)
  static buildCloudKey(rootName: string, relativePath: string): string {
    const normRoot = SteamUfsRoot.toSandboxSubdir(rootName);
    const normRel = relativePath.replace(/\\/g, '/').replace(/^\/+/, '');
    return `${normRoot}::${normRel}`;
  }

  static matchGlob(filename: string, pattern: string): boolean {
    if (pattern === '*' || pattern === '*.*' || pattern === '**') {
      return true;
    }
    const escaped = pattern
      .replace(/[.+^${}()|[\]\\]/g, '\\$&')
      .replace(/\*\*/g, '.*')
      .replace(/\*/g, '[^/]*')
      .replace(/\?/g, '.');
    const regex = new RegExp(`^${escaped}$`, 'i');
    return regex.test(filename);
  }

  // 3-Way Sync Planner: compares Local Phone Saves vs Steam Cloud Files against Last Synced Baseline
  static buildSyncPlan(
    appId: number,
    localFiles: LocalSaveSnapshot[],
    remoteFiles: CloudFileMeta[],
    baseline: Map<string, SyncBaselineRecord>
  ): CloudSyncPlan {
    const localMap = new Map<string, LocalSaveSnapshot>();
    for (let i = 0; i < localFiles.length; i++) {
      const lf = localFiles[i];
      localMap.set(lf.cloudFilename.toLowerCase(), lf);
    }

    const remoteMap = new Map<string, CloudFileMeta>();
    for (let i = 0; i < remoteFiles.length; i++) {
      const rf = remoteFiles[i];
      remoteMap.set(rf.filename.toLowerCase(), rf);
    }

    const toDownload: CloudFileMeta[] = [];
    const toUpload: LocalSaveSnapshot[] = [];
    const conflicts: CloudConflict[] = [];
    let upToDateCount = 0;

    const allKeys = new Set<string>();
    localMap.forEach((_v: LocalSaveSnapshot, k: string) => allKeys.add(k));
    remoteMap.forEach((_v: CloudFileMeta, k: string) => allKeys.add(k));

    allKeys.forEach((key: string) => {
      const local = localMap.get(key);
      const remote = remoteMap.get(key);
      const base = baseline.get(key);

      if (local !== undefined && remote === undefined) {
        // Exists only on HarmonyOS phone -> upload to Steam Cloud
        toUpload.push(local);
      } else if (local === undefined && remote !== undefined) {
        // Exists only on Steam Cloud -> download to phone
        toDownload.push(remote);
      } else if (local !== undefined && remote !== undefined) {
        const localSha = local.sha1Hex.toLowerCase();
        const remoteSha = remote.sha1Hex.toLowerCase();

        if (localSha === remoteSha) {
          upToDateCount++;
          return;
        }

        if (base !== undefined) {
          const baseSha = base.sha1Hex.toLowerCase();
          const localChanged = localSha !== baseSha;
          const remoteChanged = remoteSha !== baseSha;

          if (localChanged && !remoteChanged) {
            toUpload.push(local);
          } else if (!localChanged && remoteChanged) {
            toDownload.push(remote);
          } else {
            // Both phone and PC modified since last sync -> surface conflict!
            conflicts.push({
              cloudFilename: remote.filename,
              localFile: local,
              remoteFile: remote,
              resolution: 'unresolved'
            });
          }
        } else {
          // No prior baseline and content differs -> surface conflict unless timestamps are identical
          conflicts.push({
            cloudFilename: remote.filename,
            localFile: local,
            remoteFile: remote,
            resolution: 'unresolved'
          });
        }
      }
    });

    return {
      appId: appId,
      toDownload: toDownload,
      toUpload: toUpload,
      conflicts: conflicts,
      upToDateCount: upToDateCount
    };
  }
}
