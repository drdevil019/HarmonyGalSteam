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

// Same-directory temp file. A short write, cancellation or failed check must
// leave the previous destination intact.
export class AtomicFileWriter {
  private static nextId: number = 0;
  private readonly destination: string;
  private readonly temporary: string;
  private readonly file: fileIo.File;
  private closed: boolean = false;
  private committed: boolean = false;

  constructor(destination: string) {
    this.destination = destination;
    const slash = destination.lastIndexOf('/');
    if (slash > 0) {
      FileUtils.ensureDir(destination.substring(0, slash));
    }
    this.temporary = `${destination}.tmp_${Date.now()}_${AtomicFileWriter.nextId++}`;
    this.file = fileIo.openSync(this.temporary, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY |
      fileIo.OpenMode.TRUNC);
  }

  append(data: Uint8Array): void {
    if (this.closed) throw new Error('File already closed');
    let offset = 0;
    while (offset < data.length) {
      const chunk = offset === 0 && data.byteOffset === 0 && data.byteLength === data.buffer.byteLength
        ? data.buffer : data.buffer.slice(data.byteOffset + offset, data.byteOffset + data.byteLength);
      const written = fileIo.writeSync(this.file.fd, chunk);
      if (written <= 0) throw new Error('File write made no progress');
      offset += written;
    }
  }

  private close(): void {
    if (!this.closed) {
      this.closed = true;
      fileIo.closeSync(this.file);
    }
  }

  commit(): void {
    fileIo.fsyncSync(this.file.fd);
    this.close();
    fileIo.renameSync(this.temporary, this.destination);
    this.committed = true;
  }

  dispose(): void {
    if (!this.committed) {
      try {
        this.close();
      } finally {
        fileIo.unlinkSync(this.temporary);
      }
    }
  }
}

export class FileUtils {
  static ensureDir(dirPath: string): void {
    const normalized = dirPath.replace(/\\/g, '/').replace(/\/+$/, '');
    if (normalized.length === 0) {
      return;
    }
    const parts = normalized.split('/');
    let current = '';
    for (let i = 0; i < parts.length; i++) {
      if (parts[i].length === 0) {
        continue;
      }
      current = i === 0 ? parts[i] : current + '/' + parts[i];
      if (!fileIo.accessSync(current)) {
        try {
          fileIo.mkdirSync(current);
        } catch (err) {
          // Concurrent directory creation race is harmless
          if (!fileIo.accessSync(current)) {
            throw new Error(`Failed mkdir ${current}: ${String(err)}`);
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
    const writer = new AtomicFileWriter(filePath);
    try {
      writer.append(data);
      writer.commit();
    } finally {
      writer.dispose();
    }
  }

  static writeTextAtomic(filePath: string, text: string): void {
    FileUtils.writeBytesAtomic(filePath, Utf8Codec.encode(text));
  }

  static readBytes(filePath: string): Uint8Array {
    const stat = fileIo.statSync(filePath);
    const buf = new ArrayBuffer(stat.size);
    const file = fileIo.openSync(filePath, fileIo.OpenMode.READ_ONLY);
    try {
      let offset = 0;
      while (offset < buf.byteLength) {
        const block = offset === 0 ? buf : new ArrayBuffer(buf.byteLength - offset);
        const count = fileIo.readSync(file.fd, block);
        if (count <= 0) throw new Error(`Unexpected EOF: ${filePath}`);
        if (offset > 0) new Uint8Array(buf).set(new Uint8Array(block, 0, count), offset);
        offset += count;
      }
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
    const md = cryptoFramework.createMd('SHA1');
    const buffer = new ArrayBuffer(256 * 1024);
    const file = fileIo.openSync(filePath, fileIo.OpenMode.READ_ONLY);
    try {
      let count = fileIo.readSync(file.fd, buffer);
      while (count > 0) {
        await md.update({ data: new Uint8Array(buffer, 0, count) });
        count = fileIo.readSync(file.fd, buffer);
      }
      const result = await md.digest();
      return HexCodec.encode(result.data);
    } finally {
      fileIo.closeSync(file);
    }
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
