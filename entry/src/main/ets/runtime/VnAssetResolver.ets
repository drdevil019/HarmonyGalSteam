// Visual Novel Asset & Script Resolver for HarmonyOS NEXT
// Resolves real game images (.png/.jpg/.webp/.bmp/.tlg) & scripts (.ks/.rpy/0.txt) from:
// 1. Downloaded Steam game sandbox directory
// 2. Native C++17 .xp3 / .rpa / .nsa archives (on-demand extraction + TLG5 -> BMP decoding)
// 3. Built-in high-resolution anime visual novel rawfile artwork pack

import { fileUri } from '@kit.CoreFileKit';
import { FileUtils, LocalFileDescriptor } from '../common/FileUtils';
import { Logger } from '../common/Logger';
import { Utf8Codec } from '../common/ProtobufCodec';
import galEngine from 'libgalengine.so';

interface ArchiveEntryMeta {
  path: string;
  size: number;
  packed: number;
  compressed: boolean;
}

interface ArchiveInspectResult {
  format: string;
  entryCount: number;
  error: string;
  entries: ArchiveEntryMeta[];
}

interface IndexedArchiveFile {
  archiveAbsPath: string;
  entryPath: string;
}

export interface DiscoveredScenario {
  scriptName: string;
  scriptText: string;
  sourceLabel: string;
  realAssetCount: number;
}

const IMAGE_EXTS: string[] = ['.png', '.jpg', '.jpeg', '.webp', '.bmp', '.tlg'];
const SCRIPT_EXTS: string[] = ['.ks', '.rpy', '.ons'];

export class VnAssetResolver {
  private readonly appId: number;
  private readonly installPath: string;
  private readonly cacheDir: string;
  private looseImages: Map<string, string> = new Map<string, string>();
  private looseScripts: LocalFileDescriptor[] = [];
  private archiveImages: Map<string, IndexedArchiveFile> = new Map<string, IndexedArchiveFile>();
  private archiveScripts: IndexedArchiveFile[] = [];
  private extractedCache: Map<string, string> = new Map<string, string>();
  private realAssetCount: number = 0;

  constructor(appId: number, installPath: string, cacheDir: string) {
    this.appId = appId;
    this.installPath = installPath;
    this.cacheDir = cacheDir;
    this.indexGameDirectory();
  }

  getRealAssetCount(): number {
    return this.realAssetCount;
  }

  private normalizeKey(path: string): string {
    return path.replace(/\\/g, '/').toLowerCase().trim();
  }

  private basename(path: string): string {
    const norm = this.normalizeKey(path);
    const slash = norm.lastIndexOf('/');
    return slash >= 0 ? norm.substring(slash + 1) : norm;
  }

  private stripExt(name: string): string {
    const dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  private hasExtension(path: string, exts: string[]): boolean {
    const lower = this.normalizeKey(path);
    for (let i = 0; i < exts.length; i++) {
      if (lower.endsWith(exts[i])) {
        return true;
      }
    }
    return false;
  }

  private isScriptFile(path: string): boolean {
    const lower = this.normalizeKey(path);
    if (lower.endsWith('/0.txt') || lower === '0.txt') {
      return true;
    }
    return this.hasExtension(lower, SCRIPT_EXTS);
  }

  private indexGameDirectory(): void {
    if (this.installPath.length === 0 || this.installPath.startsWith('rawfile://')) {
      return;
    }
    if (!FileUtils.exists(this.installPath)) {
      return;
    }

    const files = FileUtils.listFilesRecursive(this.installPath);
    for (let i = 0; i < files.length; i++) {
      const f = files[i];
      const normRel = this.normalizeKey(f.relativePath);
      const base = this.basename(normRel);
      const stem = this.stripExt(base);

      if (this.hasExtension(normRel, IMAGE_EXTS)) {
        this.looseImages.set(normRel, f.absolutePath);
        if (!this.looseImages.has(base)) {
          this.looseImages.set(base, f.absolutePath);
        }
        if (!this.looseImages.has(stem)) {
          this.looseImages.set(stem, f.absolutePath);
        }
        this.realAssetCount++;
      } else if (this.isScriptFile(normRel)) {
        this.looseScripts.push(f);
      } else if (normRel.endsWith('.xp3') || normRel.endsWith('.rpa') || normRel.endsWith('.nsa') || normRel.endsWith('.sar')) {
        this.indexSingleArchive(f.absolutePath);
      }
    }
    Logger.info(
      'VnAssetResolver',
      `Indexed AppID=${this.appId}: looseImgs=${this.looseImages.size}, archiveImgs=${this.archiveImages.size}, scripts=${this.looseScripts.length + this.archiveScripts.length}`
    );
  }

  private indexSingleArchive(archiveAbsPath: string): void {
    try {
      const rawJson = galEngine.inspectArchive(archiveAbsPath);
      const parsed: ArchiveInspectResult = JSON.parse(rawJson) as ArchiveInspectResult;
      if (parsed.error && parsed.error.length > 0) {
        Logger.warn('VnAssetResolver', `Archive inspect warning (${archiveAbsPath}): ${parsed.error}`);
        return;
      }
      const entries = parsed.entries ?? [];
      for (let i = 0; i < entries.length; i++) {
        const entryPath = entries[i].path;
        const norm = this.normalizeKey(entryPath);
        const base = this.basename(norm);
        const stem = this.stripExt(base);
        const ref: IndexedArchiveFile = {
          archiveAbsPath: archiveAbsPath,
          entryPath: entryPath
        };
        if (this.hasExtension(norm, IMAGE_EXTS)) {
          this.archiveImages.set(norm, ref);
          if (!this.archiveImages.has(base)) {
            this.archiveImages.set(base, ref);
          }
          if (!this.archiveImages.has(stem)) {
            this.archiveImages.set(stem, ref);
          }
          this.realAssetCount++;
        } else if (this.isScriptFile(norm)) {
          this.archiveScripts.push(ref);
        }
      }
    } catch (err) {
      Logger.warn('VnAssetResolver', `Failed indexing archive ${archiveAbsPath}: ${String(err)}`);
    }
  }

  discoverEntryScript(preferredEntryFile: string, gameTitle: string): DiscoveredScenario | null {
    // 1. Preferred loose script file
    if (preferredEntryFile.length > 0 && !this.installPath.startsWith('rawfile://')) {
      const fullPath = `${this.installPath}/${preferredEntryFile}`;
      if (FileUtils.exists(fullPath) && this.isScriptFile(preferredEntryFile)) {
        const txt = FileUtils.readText(fullPath);
        if (txt.trim().length > 0) {
          return {
            scriptName: preferredEntryFile,
            scriptText: txt,
            sourceLabel: '本地沙盒剧本',
            realAssetCount: this.realAssetCount
          };
        }
      }
    }

    // 2. Any loose script inside game folder (prefer first.ks / script.rpy / 0.txt)
    if (this.looseScripts.length > 0) {
      let chosen = this.looseScripts[0];
      for (let i = 0; i < this.looseScripts.length; i++) {
        const bn = this.basename(this.looseScripts[i].relativePath);
        if (bn === 'first.ks' || bn === 'script.rpy' || bn === '0.txt') {
          chosen = this.looseScripts[i];
          break;
        }
      }
      const txt = FileUtils.readText(chosen.absolutePath);
      if (txt.trim().length > 0) {
        return {
          scriptName: chosen.relativePath,
          scriptText: txt,
          sourceLabel: '本地游戏目录',
          realAssetCount: this.realAssetCount
        };
      }
    }

    // 3. Extract script from indexed .xp3 / .rpa / .nsa archives
    if (this.archiveScripts.length > 0) {
      let chosen = this.archiveScripts[0];
      for (let i = 0; i < this.archiveScripts.length; i++) {
        const bn = this.basename(this.archiveScripts[i].entryPath);
        if (bn === 'first.ks' || bn === 'script.rpy' || bn === '0.txt') {
          chosen = this.archiveScripts[i];
          break;
        }
      }
      const buf = galEngine.extractArchiveEntry(chosen.archiveAbsPath, chosen.entryPath);
      if (buf.byteLength > 0) {
        const txt = Utf8Codec.decode(new Uint8Array(buf));
        if (txt.trim().length > 0) {
          return {
            scriptName: chosen.entryPath,
            scriptText: txt,
            sourceLabel: '原生档案解包',
            realAssetCount: this.realAssetCount
          };
        }
      }
    }

    // 4. If real game CGs/images exist (e.g., encrypted KirikiriZ PSB/SCN game), build an interactive real-CG showcase
    if (this.realAssetCount > 0) {
      const sampleKeys: string[] = [];
      const looseKeys = Array.from(this.looseImages.keys());
      for (let i = 0; i < looseKeys.length && sampleKeys.length < 5; i++) {
        if (looseKeys[i].includes('.')) {
          sampleKeys.push(looseKeys[i]);
        }
      }
      const archKeys = Array.from(this.archiveImages.keys());
      for (let i = 0; i < archKeys.length && sampleKeys.length < 5; i++) {
        if (archKeys[i].includes('.')) {
          sampleKeys.push(archKeys[i]);
        }
      }
      const lines: string[] = ['*start'];
      for (let i = 0; i < sampleKeys.length; i++) {
        lines.push(`[bg storage="${sampleKeys[i]}"]`);
        lines.push(`【系统】「已从《${gameTitle}》真实游戏资源中解码显示原版画面 (${i + 1}/${sampleKeys.length})：${sampleKeys[i]}。如本作使用加密编译脚本(.scn/.psb)，可在设置中挂载外部 libkrkrsdl3.so 或连接 PC Companion 运行完整剧情。」[p]`);
      }
      lines.push('[end]');
      return {
        scriptName: 'cg_preview.ks',
        scriptText: lines.join('\n'),
        sourceLabel: `原版资源解码 (${this.realAssetCount} 张)`,
        realAssetCount: this.realAssetCount
      };
    }

    return null;
  }

  private toArkImageUri(absPath: string): string {
    try {
      return fileUri.getUriFromPath(absPath);
    } catch (_e) {
      return `file://${absPath}`;
    }
  }

  private decodeTlgIfNeeded(rawBytes: Uint8Array, safeCacheKey: string): string | null {
    const outPath = `${this.cacheDir}/vn_tlg/${this.appId}/${safeCacheKey}.bmp`;
    if (FileUtils.exists(outPath)) {
      return this.toArkImageUri(outPath);
    }
    const bmpBuf = galEngine.decodeTlgToBmp(
      rawBytes.buffer.slice(rawBytes.byteOffset, rawBytes.byteOffset + rawBytes.byteLength)
    );
    if (bmpBuf.byteLength > 54) {
      FileUtils.writeBytesAtomic(outPath, new Uint8Array(bmpBuf));
      return this.toArkImageUri(outPath);
    }
    return null;
  }

  private lookupRealImage(assetKey: string): string | null {
    const norm = this.normalizeKey(assetKey);
    const base = this.basename(norm);
    const stem = this.stripExt(base);
    const candidates: string[] = [norm, base, stem];

    // 1. Loose sandbox file
    for (let i = 0; i < candidates.length; i++) {
      const abs = this.looseImages.get(candidates[i]);
      if (abs !== undefined && FileUtils.exists(abs)) {
        if (abs.toLowerCase().endsWith('.tlg')) {
          const bytes = FileUtils.readBytes(abs);
          return this.decodeTlgIfNeeded(bytes, stem.replace(/[^a-z0-9_-]/g, '_'));
        }
        return this.toArkImageUri(abs);
      }
    }

    // 2. Archive entry (.xp3 / .rpa / .nsa)
    for (let i = 0; i < candidates.length; i++) {
      const ref = this.archiveImages.get(candidates[i]);
      if (ref !== undefined) {
        const cacheId = `${ref.archiveAbsPath}::${ref.entryPath}`;
        const cachedUri = this.extractedCache.get(cacheId);
        if (cachedUri !== undefined) {
          return cachedUri;
        }
        const buf = galEngine.extractArchiveEntry(ref.archiveAbsPath, ref.entryPath);
        if (buf.byteLength > 0) {
          const bytes = new Uint8Array(buf);
          const safeName = ref.entryPath.replace(/[^a-zA-Z0-9._-]/g, '_');
          if (ref.entryPath.toLowerCase().endsWith('.tlg')) {
            const uri = this.decodeTlgIfNeeded(bytes, safeName);
            if (uri !== null) {
              this.extractedCache.set(cacheId, uri);
              return uri;
            }
          } else {
            const destPath = `${this.cacheDir}/vn_extracted/${this.appId}/${safeName}`;
            FileUtils.writeBytesAtomic(destPath, bytes);
            const uri = this.toArkImageUri(destPath);
            this.extractedCache.set(cacheId, uri);
            return uri;
          }
        }
      }
    }

    return null;
  }

  resolveBackground(bgKey: string): string | Resource {
    if (bgKey.trim().length > 0) {
      const real = this.lookupRealImage(bgKey);
      if (real !== null) {
        return real;
      }
    }
    const lower = bgKey.toLowerCase();
    if (
      lower.includes('shrine') ||
      lower.includes('senren') ||
      lower.includes('autumn') ||
      lower.includes('maple') ||
      lower.includes('torii') ||
      lower.includes('hoori')
    ) {
      return $rawfile('vn_assets/bg_shrine_autumn.png');
    }
    if (lower.includes('morning') || lower.includes('school') || lower.includes('class')) {
      return $rawfile('vn_assets/bg_school_morning.png');
    }
    if (lower.includes('night') || lower.includes('star') || lower.includes('moon')) {
      return $rawfile('vn_assets/bg_starlight_night.png');
    }
    if (lower.includes('cafe') || lower.includes('coffee') || lower.includes('inn')) {
      return $rawfile('vn_assets/bg_cafe_interior.png');
    }
    return $rawfile('vn_assets/bg_sakura_evening.png');
  }

  resolveSprite(spriteKey: string): string | Resource | null {
    if (spriteKey.trim().length === 0) {
      return null;
    }
    const real = this.lookupRealImage(spriteKey);
    if (real !== null) {
      return real;
    }
    const lower = spriteKey.toLowerCase();
    if (
      lower.includes('murasame') ||
      lower.includes('yoshino') ||
      lower.includes('mako') ||
      lower.includes('lena') ||
      lower.includes('miko') ||
      lower.includes('shrine')
    ) {
      return $rawfile('vn_assets/chara_murasame.png');
    }
    if (lower.includes('miu') || lower.includes('cafe') || lower.includes('maid')) {
      return $rawfile('vn_assets/chara_miu.png');
    }
    return $rawfile('vn_assets/chara_sora.png');
  }
}
