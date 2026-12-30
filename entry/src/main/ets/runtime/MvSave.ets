import { CloudSyncPlan, LocalSaveSnapshot } from '../model/SteamModels';

export interface MvChange {
  target: LocalSaveSnapshot;
  content: string;
}

// Vanilla MV uses the same LZString Base64 payload in localStorage and .rpgsave.
// Only match already synced, unique slot names. Never guess a Steam root or AppID.
export class MvSave {
  static async collect(plan: CloudSyncPlan, read: (key: string)=>Promise<string>): Promise<MvChange[]> {
    if (plan.accountKey==='demo' || plan.toUpload.length || plan.toDownload.length || plan.conflicts.length) {
      throw new Error('请先在云存档页同步并处理冲突');
    }
    const changes: MvChange[]=[];
    const seen = new Set<string>();
    let sum=0;
    for (let i=0;i<plan.matchingFiles.length;i++) {
      const f=plan.matchingFiles[i];
      const m=/(?:^|\/)file([1-9][0-9]?)\.rpgsave$/i.exec(f.relativePath);
      if (!m) continue;
      if (seen.has(m[1])) throw new Error('同一槽位对应多个目录，无法确定原版存档');
      seen.add(m[1]);
      const raw=await read('RPG File'+m[1]);
      if (!raw || raw==='null') continue;
      const data=raw.startsWith('"') ? JSON.parse(raw) as string : raw;
      sum+=data.length;
      if (sum>8388608 || data.length<16 || data.length%4!==0 || !/^[a-zA-Z0-9+/]+=*$/.test(data)) {
        throw new Error('存档大小或格式不符合标准 MV 格式');
      }
      changes.push({target:f,content:data});
    }
    if (!changes.length) throw new Error('未找到已同步且有手机进度的标准 MV 槽位');
    return changes;
  }
}
