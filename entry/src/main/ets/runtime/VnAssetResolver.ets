// Visual Novel Asset, Audio, Video & Script Resolver for HarmonyOS NEXT
// Resolves real game images (.png/.jpg/.webp/.bmp/.tlg), audio (.ogg/.wav/.mp3/.m4a/.opus),
// videos (.mp4/.webm), and scripts (.ks/.rpy/0.txt/nscript.dat/.scn/.psb) from:
// 1. Downloaded Steam game sandbox directory
// 2. Native C++17 .xp3 / .rpa / .nsa archives (multi-segment extraction, TLG5->BMP, PSB/MDF->KAG3, UTF-16 auto-decode)
// 3. Built-in high-resolution anime visual novel rawfile artwork & audio pack

import { fileUri } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { FileUtils, LocalFileDescriptor } from '../common/FileUtils';
import { Logger } from '../common/Logger';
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

export interface GalleryAssetItem {
  id: string;
  label: string;
  source: string | Resource;
}

const IMAGE_EXTS: string[] = ['.png', '.jpg', '.jpeg', '.webp', '.bmp', '.tlg'];
const AUDIO_EXTS: string[] = ['.ogg', '.wav', '.mp3', '.m4a', '.opus', '.flac'];
const VIDEO_EXTS: string[] = ['.mp4', '.webm', '.mkv'];
const SCRIPT_EXTS: string[] = ['.ks', '.rpy', '.rpyc', '.ast', '.ons', '.scn', '.psb'];
const MAX_CACHE_BYTES: number = 200 * 1024 * 1024; // 200 MB bounded disk cache to prevent mobile storage/OOM crashes

export class VnAssetResolver {
  private readonly appId: number;
  private readonly installPath: string;
  private readonly cacheDir: string;
  private looseImages: Map<string, string> = new Map<string, string>();
  private looseAudio: Map<string, string> = new Map<string, string>();
  private looseVideos: Map<string, string> = new Map<string, string>();
  private looseScripts: LocalFileDescriptor[] = [];
  private archiveImages: Map<string, IndexedArchiveFile> = new Map<string, IndexedArchiveFile>();
  private archiveAudio: Map<string, IndexedArchiveFile> = new Map<string, IndexedArchiveFile>();
  private archiveVideos: Map<string, IndexedArchiveFile> = new Map<string, IndexedArchiveFile>();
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
    if (lower.endsWith('/0.txt') || lower === '0.txt' || lower.endsWith('/nscript.dat') || lower === 'nscript.dat') {
      return true;
    }
    return this.hasExtension(lower, SCRIPT_EXTS);
  }

  private indexMapLoose(map: Map<string, string>, normRel: string, absPath: string): void {
    const base = this.basename(normRel);
    const stem = this.stripExt(base);
    map.set(normRel, absPath);
    if (!map.has(base)) {
      map.set(base, absPath);
    }
    if (!map.has(stem)) {
      map.set(stem, absPath);
    }
  }

  private indexMapArchive(map: Map<string, IndexedArchiveFile>, norm: string, ref: IndexedArchiveFile): void {
    const base = this.basename(norm);
    const stem = this.stripExt(base);
    map.set(norm, ref);
    if (!map.has(base)) {
      map.set(base, ref);
    }
    if (!map.has(stem)) {
      map.set(stem, ref);
    }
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

      if (this.hasExtension(normRel, IMAGE_EXTS)) {
        this.indexMapLoose(this.looseImages, normRel, f.absolutePath);
        this.realAssetCount++;
      } else if (this.hasExtension(normRel, AUDIO_EXTS)) {
        this.indexMapLoose(this.looseAudio, normRel, f.absolutePath);
      } else if (this.hasExtension(normRel, VIDEO_EXTS)) {
        this.indexMapLoose(this.looseVideos, normRel, f.absolutePath);
      } else if (this.isScriptFile(normRel)) {
        this.looseScripts.push(f);
      } else if (
        normRel.endsWith('.xp3') ||
        normRel.endsWith('.rpa') ||
        normRel.endsWith('.nsa') ||
        normRel.endsWith('.sar') ||
        normRel.endsWith('.pfs') ||
        normRel.endsWith('.arc')
      ) {
        this.indexSingleArchive(f.absolutePath);
      }
    }
    Logger.info(
      'VnAssetResolver',
      `Indexed AppID=${this.appId}: imgs=${this.realAssetCount}, audio=${this.looseAudio.size + this.archiveAudio.size}, scripts=${this.looseScripts.length + this.archiveScripts.length}`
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
        const ref: IndexedArchiveFile = {
          archiveAbsPath: archiveAbsPath,
          entryPath: entryPath
        };
        if (this.hasExtension(norm, IMAGE_EXTS)) {
          this.indexMapArchive(this.archiveImages, norm, ref);
          this.realAssetCount++;
        } else if (this.hasExtension(norm, AUDIO_EXTS)) {
          this.indexMapArchive(this.archiveAudio, norm, ref);
        } else if (this.hasExtension(norm, VIDEO_EXTS)) {
          this.indexMapArchive(this.archiveVideos, norm, ref);
        } else if (this.isScriptFile(norm)) {
          this.archiveScripts.push(ref);
        }
      }
    } catch (err) {
      Logger.warn('VnAssetResolver', `Failed indexing archive ${archiveAbsPath}: ${Logger.formatError(err)}`);
    }
  }

  private decodeScriptBytes(filename: string, rawBytes: Uint8Array): string {
    if (rawBytes.byteLength === 0) {
      return '';
    }
    const lower = this.normalizeKey(filename);
    const ab = rawBytes.buffer.slice(rawBytes.byteOffset, rawBytes.byteOffset + rawBytes.byteLength);
    try {
      if (lower.endsWith('.scn') || lower.endsWith('.psb')) {
        return galEngine.parsePsbScenario(ab);
      }
      if (lower.endsWith('.rpyc')) {
        return galEngine.parseRpycScenario(ab);
      }
      if (lower.endsWith('nscript.dat')) {
        return galEngine.decodeNscriptDat(ab);
      }
    } catch (err) {
      Logger.warn('VnAssetResolver', `Binary scenario decode error (${filename}): ${Logger.formatError(err)}`);
      return '';
    }
    const utf8Text = galEngine.decodeTextAuto(ab);
    // If UTF-8 decoding produced replacement characters, auto-decode Japanese Shift-JIS (CP932) or Chinese GBK (CP936)
    if (utf8Text.includes('\uFFFD')) {
      try {
        const sjisDecoder = util.TextDecoder.create('shift_jis', { ignoreBOM: true });
        const sjisText = sjisDecoder.decodeToString(rawBytes);
        if (!sjisText.includes('\uFFFD')) {
          return sjisText;
        }
      } catch (_e) {
        // fallback to GBK
      }
      try {
        const gbkDecoder = util.TextDecoder.create('gbk', { ignoreBOM: true });
        return gbkDecoder.decodeToString(rawBytes);
      } catch (_e) {
        // return UTF-8 best effort
      }
    }
    return utf8Text;
  }

  loadNamedScript(storageName: string): string | null {
    const norm = this.normalizeKey(storageName);
    const base = this.basename(norm);
    for (let i = 0; i < this.looseScripts.length; i++) {
      const rel = this.normalizeKey(this.looseScripts[i].relativePath);
      if (rel === norm || this.basename(rel) === base) {
        const bytes = FileUtils.readBytes(this.looseScripts[i].absolutePath);
        const txt = this.decodeScriptBytes(rel, bytes);
        if (txt.trim().length > 0) {
          return txt;
        }
      }
    }
    for (let i = 0; i < this.archiveScripts.length; i++) {
      const ep = this.normalizeKey(this.archiveScripts[i].entryPath);
      if (ep === norm || this.basename(ep) === base) {
        const buf = galEngine.extractArchiveEntry(this.archiveScripts[i].archiveAbsPath, this.archiveScripts[i].entryPath);
        if (buf.byteLength > 0) {
          const txt = this.decodeScriptBytes(ep, new Uint8Array(buf));
          if (txt.trim().length > 0) {
            return txt;
          }
        }
      }
    }
    return null;
  }

  discoverEntryScript(preferredEntryFile: string, gameTitle: string): DiscoveredScenario | null {
    // 1. Preferred loose script file
    if (preferredEntryFile.length > 0 && !this.installPath.startsWith('rawfile://')) {
      const fullPath = `${this.installPath}/${preferredEntryFile}`;
      if (FileUtils.exists(fullPath) && this.isScriptFile(preferredEntryFile)) {
        const txt = this.decodeScriptBytes(preferredEntryFile, FileUtils.readBytes(fullPath));
        if (txt.trim().length > 0) {
          return {
            scriptName: preferredEntryFile,
            scriptText: txt,
            sourceLabel: preferredEntryFile.toLowerCase().endsWith('.scn') ? 'KirikiriZ PSB 原生解码' : '本地沙盒剧本',
            realAssetCount: this.realAssetCount
          };
        }
      }
    }

    // 2. Loose script files (prefer first.ks / script.rpy / 0.txt / nscript.dat / prologue.scn)
    if (this.looseScripts.length > 0) {
      let chosen = this.looseScripts[0];
      for (let i = 0; i < this.looseScripts.length; i++) {
        const bn = this.basename(this.looseScripts[i].relativePath);
        if (bn === 'first.ks' || bn === 'script.rpy' || bn === 'script.rpyc' || bn === '0.txt' || bn === 'nscript.dat') {
          chosen = this.looseScripts[i];
          break;
        }
      }
      const txt = this.decodeScriptBytes(chosen.relativePath, FileUtils.readBytes(chosen.absolutePath));
      if (txt.trim().length > 0) {
        return {
          scriptName: chosen.relativePath,
          scriptText: txt,
          sourceLabel: '本地游戏目录',
          realAssetCount: this.realAssetCount
        };
      }
    }

    // 3. Extract script from indexed .xp3 / .rpa / .nsa archives (including KrkrZ .scn PSB binaries!)
    if (this.archiveScripts.length > 0) {
      let chosen = this.archiveScripts[0];
      for (let i = 0; i < this.archiveScripts.length; i++) {
        const bn = this.basename(this.archiveScripts[i].entryPath);
        if (bn === 'first.ks' || bn === 'script.rpy' || bn === 'script.rpyc' || bn === '0.txt' || bn === 'nscript.dat') {
          chosen = this.archiveScripts[i];
          break;
        }
      }
      const buf = galEngine.extractArchiveEntry(chosen.archiveAbsPath, chosen.entryPath);
      if (buf.byteLength > 0) {
        const txt = this.decodeScriptBytes(chosen.entryPath, new Uint8Array(buf));
        if (txt.trim().length > 0) {
          const lp = chosen.entryPath.toLowerCase();
          const isPsb = lp.endsWith('.scn') || lp.endsWith('.psb');
          const isRpyc = lp.endsWith('.rpyc');
          const isAst = lp.endsWith('.ast');
          return {
            scriptName: chosen.entryPath,
            scriptText: txt,
            sourceLabel: isPsb ? 'KirikiriZ PSB 原生解码' : (isRpyc ? "Ren'Py RPYC AST 原生反编译" : (isAst ? 'Artemis AST 原生内核' : '原生档案解包')),
            realAssetCount: this.realAssetCount
          };
        }
      }
    }

    // 4. Real-CG interactive gallery fallback if scripts are encrypted with custom DRM
    if (this.realAssetCount > 0) {
      const sampleKeys: string[] = [];
      const looseKeys = Array.from(this.looseImages.keys());
      for (let i = 0; i < looseKeys.length && sampleKeys.length < 8; i++) {
        if (looseKeys[i].includes('.')) {
          sampleKeys.push(looseKeys[i]);
        }
      }
      const archKeys = Array.from(this.archiveImages.keys());
      for (let i = 0; i < archKeys.length && sampleKeys.length < 8; i++) {
        if (archKeys[i].includes('.')) {
          sampleKeys.push(archKeys[i]);
        }
      }
      const lines: string[] = ['*start'];
      for (let i = 0; i < sampleKeys.length; i++) {
        lines.push(`[bg storage="${sampleKeys[i]}"]`);
        lines.push(`【系统】「已从《${gameTitle}》真实游戏档案中解码原版 CG (${i + 1}/${sampleKeys.length})：${sampleKeys[i]}。点击右侧“鉴赏”可浏览全部已解包原版图片，或连接 PC Companion 串流运行专有加密可执行体。」[p]`);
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

  private pruneExtractedCacheIfNeeded(subFolder: string): void {
    try {
      const dir = `${this.cacheDir}/${subFolder}/${this.appId}`;
      if (!FileUtils.exists(dir)) {
        return;
      }
      const files = FileUtils.listFilesRecursive(dir);
      let total = 0;
      for (let i = 0; i < files.length; i++) {
        total += files[i].size;
      }
      if (total <= MAX_CACHE_BYTES) {
        return;
      }
      // Sort oldest first and evict until below 60% of cap
      files.sort((a: LocalFileDescriptor, b: LocalFileDescriptor) => a.mtimeMs - b.mtimeMs);
      const target = Math.floor(MAX_CACHE_BYTES * 0.6);
      for (let i = 0; i < files.length && total > target; i++) {
        FileUtils.deleteRecursive(files[i].absolutePath);
        total -= files[i].size;
      }
      Logger.info('VnAssetResolver', `Pruned ${subFolder} cache to ${FileUtils.formatBytes(total)}`);
    } catch (_e) {
      // non-fatal
    }
  }

  private extractArchiveAssetToFile(ref: IndexedArchiveFile, subFolder: string): string | null {
    const cacheId = `${subFolder}::${ref.archiveAbsPath}::${ref.entryPath}`;
    const cached = this.extractedCache.get(cacheId);
    if (cached !== undefined && FileUtils.exists(cached)) {
      return cached;
    }
    try {
      const buf = galEngine.extractArchiveEntry(ref.archiveAbsPath, ref.entryPath);
      if (buf.byteLength === 0) {
        return null;
      }
      const safeName = ref.entryPath.replace(/[^a-zA-Z0-9._-]/g, '_');
      const destPath = `${this.cacheDir}/${subFolder}/${this.appId}/${safeName}`;
      FileUtils.writeBytesAtomic(destPath, new Uint8Array(buf));
      this.extractedCache.set(cacheId, destPath);
      if (this.extractedCache.size % 25 === 0) {
        this.pruneExtractedCacheIfNeeded(subFolder);
      }
      return destPath;
    } catch (err) {
      Logger.warn('VnAssetResolver', `Safe extract skip (${ref.entryPath}): ${Logger.formatError(err)}`);
      return null;
    }
  }

  private lookupRealImage(assetKey: string): string | null {
    const norm = this.normalizeKey(assetKey);
    const base = this.basename(norm);
    const stem = this.stripExt(base);
    const candidates: string[] = [norm, base, stem];

    for (let i = 0; i < candidates.length; i++) {
      const abs = this.looseImages.get(candidates[i]);
      if (abs !== undefined && FileUtils.exists(abs)) {
        if (abs.toLowerCase().endsWith('.tlg')) {
          return this.decodeTlgIfNeeded(FileUtils.readBytes(abs), stem.replace(/[^a-z0-9_-]/g, '_'));
        }
        return this.toArkImageUri(abs);
      }
    }

    for (let i = 0; i < candidates.length; i++) {
      const ref = this.archiveImages.get(candidates[i]);
      if (ref !== undefined) {
        if (ref.entryPath.toLowerCase().endsWith('.tlg')) {
          const buf = galEngine.extractArchiveEntry(ref.archiveAbsPath, ref.entryPath);
          if (buf.byteLength > 0) {
            return this.decodeTlgIfNeeded(new Uint8Array(buf), ref.entryPath.replace(/[^a-zA-Z0-9._-]/g, '_'));
          }
        } else {
          const destPath = this.extractArchiveAssetToFile(ref, 'vn_extracted');
          if (destPath !== null) {
            return this.toArkImageUri(destPath);
          }
        }
      }
    }
    return null;
  }

  resolveAudio(audioKey: string, channel: string): string | null {
    if (audioKey.trim().length === 0) {
      return null;
    }
    const norm = this.normalizeKey(audioKey);
    const base = this.basename(norm);
    const stem = this.stripExt(base);
    const candidates: string[] = [norm, base, stem];

    for (let i = 0; i < candidates.length; i++) {
      const abs = this.looseAudio.get(candidates[i]);
      if (abs !== undefined && FileUtils.exists(abs)) {
        return abs;
      }
    }
    for (let i = 0; i < candidates.length; i++) {
      const ref = this.archiveAudio.get(candidates[i]);
      if (ref !== undefined) {
        return this.extractArchiveAssetToFile(ref, 'vn_audio_cache');
      }
    }

    // Built-in bundled rawfile audio fallback for demo / ambient BGM & UI SE
    if (channel === 'bgm') {
      if (norm.includes('shrine') || norm.includes('autumn') || norm.includes('senren') || norm.includes('koto')) {
        return 'rawfile://vn_audio/bgm_shrine_autumn.wav';
      }
      return 'rawfile://vn_audio/bgm_sakura_evening.wav';
    }
    if (channel === 'se') {
      return 'rawfile://vn_audio/se_chime.wav';
    }
    return null;
  }

  resolveVideo(videoKey: string): string | null {
    if (videoKey.trim().length === 0) {
      return null;
    }
    const norm = this.normalizeKey(videoKey);
    const base = this.basename(norm);
    const stem = this.stripExt(base);
    const candidates: string[] = [norm, base, stem];
    for (let i = 0; i < candidates.length; i++) {
      const abs = this.looseVideos.get(candidates[i]);
      if (abs !== undefined && FileUtils.exists(abs)) {
        return this.toArkImageUri(abs);
      }
    }
    for (let i = 0; i < candidates.length; i++) {
      const ref = this.archiveVideos.get(candidates[i]);
      if (ref !== undefined) {
        const extracted = this.extractArchiveAssetToFile(ref, 'vn_video_cache');
        return extracted !== null ? this.toArkImageUri(extracted) : null;
      }
    }
    return null;
  }

  listGalleryAssets(): GalleryAssetItem[] {
    const items: GalleryAssetItem[] = [];
    const seen = new Set<string>();
    const addReal = (key: string): void => {
      if (seen.has(key) || items.length >= 24) {
        return;
      }
      const uri = this.lookupRealImage(key);
      if (uri !== null) {
        seen.add(key);
        items.push({ id: `real_${items.length}`, label: this.basename(key), source: uri });
      }
    };
    const looseKeys = Array.from(this.looseImages.keys());
    for (let i = 0; i < looseKeys.length; i++) {
      if (looseKeys[i].includes('.')) {
        addReal(looseKeys[i]);
      }
    }
    const archKeys = Array.from(this.archiveImages.keys());
    for (let i = 0; i < archKeys.length; i++) {
      if (archKeys[i].includes('.')) {
        addReal(archKeys[i]);
      }
    }
    if (items.length === 0) {
      items.push({ id: 'cg_shrine', label: '穗织神社 · 红叶鸟居', source: $rawfile('vn_assets/bg_shrine_autumn.png') });
      items.push({ id: 'cg_sakura', label: '樱花坡道 · 黄昏时刻', source: $rawfile('vn_assets/bg_sakura_evening.png') });
      items.push({ id: 'cg_school', label: '教学楼 · 晨光走廊', source: $rawfile('vn_assets/bg_school_morning.png') });
      items.push({ id: 'cg_starlight', label: '星光夜空 · 观测台', source: $rawfile('vn_assets/bg_starlight_night.png') });
      items.push({ id: 'cg_cafe', label: '星光咖啡馆 · 室内', source: $rawfile('vn_assets/bg_cafe_interior.png') });
    }
    return items;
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
