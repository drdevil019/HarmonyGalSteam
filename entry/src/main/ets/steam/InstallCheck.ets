import { DepotManifest } from '../model/SteamModels';

export interface ReceiptFile {
  name: string;
  size: number;
  sha: string;
}

export function safeDepotPath(path:string): boolean {
  return path.length>0 && path.length<=1024 && !/[\\:\x00-\x1f]/.test(path) &&
    !path.startsWith('.harmonygal_') && !path.endsWith('.dlpart') &&
    path.split('/').every((s:string)=>s.length>0 && s!=='.' && s!=='..');
}

// Never let a checkpoint, metadata-only folder or a partial depot count as installed.
export function validateDepot(manifest: DepotManifest, depot: number, gid: string): ReceiptFile[] {
  if (manifest.depotId!==depot || manifest.manifestGid!==gid || !manifest.files.length) {
    throw new Error('Depot 清单为空或标识不匹配');
  }
  const files: ReceiptFile[] = [];
  const names = new Set<string>();
  for (let i=0; i<manifest.files.length; i++) {
    const file = manifest.files[i];
    if (!safeDepotPath(file.filename) || file.linkTarget || (file.flags&512)!==0 || names.has(file.filename)) {
      throw new Error('清单含不安全路径、链接或重复条目');
    }
    names.add(file.filename);
    if ((file.flags&64)!==0) continue;
    let offset=0;
    for (let j=0; j<file.chunks.length; j++) {
      const part = file.chunks[j];
      if (part.offset!==offset || !Number.isSafeInteger(part.uncompressedSize) ||
        part.uncompressedSize<=0 || part.uncompressedSize>16777216 || !/^[0-9a-f]{40}$/i.test(part.chunkSha1Hex)) {
        throw new Error('分块清单异常 '+file.filename);
      }
      offset+=part.uncompressedSize;
    }
    if (offset!==file.size || !/^[0-9a-f]{40}$/i.test(file.fileSha1Hex)) throw new Error('文件清单不完整 '+file.filename);
    files.push({ name:file.filename, size:file.size, sha:file.fileSha1Hex.toLowerCase() });
  }
  return files;
}
