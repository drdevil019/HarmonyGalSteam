import { fileIo } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { HexCodec, Utf8Codec } from './ProtobufCodec';
import { Logger } from './Logger';

export interface LocalFileDescriptor {
  relativePath: string;
  absolutePath: string;
  size: number;
  mtimeMs: number;
}

export class FileUtils {
  static ensureDir(dirPath: string): void {
    const normalized = dirPath.replace(/\\/g, '/').replace(/\/+$/, '');
    if (normalized.length === 0) {
      return;
    }
    const parts = normalized.split('/');
    let current = normalized.startsWith('/') ? '' : parts[0];
    const startIdx = normalized.startsWith('/') ? 1 : 1;
    for (let i = startIdx; i < parts.length; i++) {
      if (parts[i].length === 0) {
        continue;
      }
      current = current + '/' + parts[i];
      if (!fileIo.accessSync(current)) {
        try {
          fileIo.mkdirSync(current);
        } catch (err) {
          // Concurrent directory creation race is harmless
          if (!fileIo.accessSync(current)) {
            Logger.error('FileUtils', `Failed mkdir ${current}: ${String(err)}`);
          }
        }
      }
    }
  }

  static exists(filePath: string): boolean {
    try {
      return fileIo.accessSync(filePath);
    } catch (_e) {
      return false;
    }
  }

  static writeBytesAtomic(filePath: string, data: Uint8Array): void {
    const lastSlash = filePath.lastIndexOf('/');
    if (lastSlash > 0) {
      FileUtils.ensureDir(filePath.substring(0, lastSlash));
    }
    const tmpPath = `${filePath}.tmp_${Date.now()}`;
    const file = fileIo.openSync(tmpPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength));
    } finally {
      fileIo.closeSync(file);
    }
    fileIo.renameSync(tmpPath, filePath);
  }

  static writeTextAtomic(filePath: string, text: string): void {
    FileUtils.writeBytesAtomic(filePath, Utf8Codec.encode(text));
  }

  static readBytes(filePath: string): Uint8Array {
    const stat = fileIo.statSync(filePath);
    const buf = new ArrayBuffer(stat.size);
    const file = fileIo.openSync(filePath, fileIo.OpenMode.READ_ONLY);
    try {
      fileIo.readSync(file.fd, buf);
    } finally {
      fileIo.closeSync(file);
    }
    return new Uint8Array(buf);
  }

  static readText(filePath: string): string {
    return Utf8Codec.decode(FileUtils.readBytes(filePath));
  }

  static listFilesRecursive(rootDir: string, prefix: string = ''): LocalFileDescriptor[] {
    const results: LocalFileDescriptor[] = [];
    if (!FileUtils.exists(rootDir)) {
      return results;
    }
    const entries = fileIo.listFileSync(rootDir);
    for (let i = 0; i < entries.length; i++) {
      const name = entries[i];
      const absPath = `${rootDir}/${name}`;
      const relPath = prefix.length > 0 ? `${prefix}/${name}` : name;
      try {
        const stat = fileIo.statSync(absPath);
        if (stat.isDirectory()) {
          const nested = FileUtils.listFilesRecursive(absPath, relPath);
          for (let j = 0; j < nested.length; j++) {
            results.push(nested[j]);
          }
        } else {
          results.push({
            relativePath: relPath,
            absolutePath: absPath,
            size: stat.size,
            mtimeMs: stat.mtime * 1000
          });
        }
      } catch (err) {
        Logger.warn('FileUtils', `Skip unreadable path ${absPath}: ${String(err)}`);
      }
    }
    return results;
  }

  static deleteRecursive(targetPath: string): void {
    if (!FileUtils.exists(targetPath)) {
      return;
    }
    const stat = fileIo.statSync(targetPath);
    if (stat.isDirectory()) {
      const entries = fileIo.listFileSync(targetPath);
      for (let i = 0; i < entries.length; i++) {
        FileUtils.deleteRecursive(`${targetPath}/${entries[i]}`);
      }
      fileIo.rmdirSync(targetPath);
    } else {
      fileIo.unlinkSync(targetPath);
    }
  }

  static async computeSha1Hex(data: Uint8Array): Promise<string> {
    const md = cryptoFramework.createMd('SHA1');
    await md.update({ data: data });
    const digest = await md.digest();
    return HexCodec.encode(digest.data);
  }

  static async computeFileSha1Hex(filePath: string): Promise<string> {
    const bytes = FileUtils.readBytes(filePath);
    return FileUtils.computeSha1Hex(bytes);
  }

  static formatBytes(bytes: number): string {
    if (bytes < 1024) {
      return `${bytes} B`;
    }
    if (bytes < 1024 * 1024) {
      return `${(bytes / 1024).toFixed(1)} KB`;
    }
    if (bytes < 1024 * 1024 * 1024) {
      return `${(bytes / (1024 * 1024)).toFixed(2)} MB`;
    }
    return `${(bytes / (1024 * 1024 * 1024)).toFixed(2)} GB`;
  }
}
