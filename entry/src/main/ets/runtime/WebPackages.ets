import { fileIo } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { FileUtils } from '../common/FileUtils';
import { HexCodec } from '../common/ProtobufCodec';
import galEngine from 'libgalengine.so';

export const TIDE_URL: string = 'https://raw.githubusercontent.com/drdevil019/HarmonyGalSteam/main/games/tide-1.zip';
export const TIDE_SHA: string = 'e36eb7c223b0f6c5d04a5c333b6dc4f9f60d5e591b37a41a1809746326214b93';
const MAX_BYTES: number = 1024 * 1024 * 1024;

export interface WebBook {
  digest: string;
  title: string;
  entry: string;
  size: number;
}

export function safeAsset(p: string): boolean {
  return p.length > 0 && p.length < 1024 && !/[\x00-\x1f\x7f\\:]/.test(p) &&
    p.split('/').every((s: string) => s.length > 0 && s !== '.' && s !== '..');
}

export class WebPackages {
  private static installing: boolean = false;

  static catalog(base: string): WebBook[] {
    const books: WebBook[] = [];
    if (!FileUtils.exists(base)) return books;
    const ids = fileIo.listFileSync(base);
    for (let i=0; i<ids.length; i++) {
      const id = ids[i];
      if (!/^[a-f0-9]{64}$/.test(id)) continue;
      try {
        const book = JSON.parse(FileUtils.readText(base+'/'+id+'/record.json')) as WebBook;
        if (book.digest === id && safeAsset(book.entry) &&
          FileUtils.safeFileSize(base+'/'+id+'/web/'+book.entry) > 0) books.push(book);
      } catch (_) {
        // An invalid installation must not prevent opening the other games.
      }
    }
    return books;
  }

  private static async receive(url: string, file: fileIo.File, progress: (s: string) => void): Promise<void> {
    if (!/^https:\/\/[a-zA-Z0-9.-]+(:[0-9]+)?\/[^\s#]+$/.test(url)) throw new Error('需要 HTTPS 游戏 ZIP 直链');
    const req = http.createHttp();
    let total = 0;
    let last = 0;
    let ended = false;
    try {
      await new Promise<void>((resolve, reject) => {
        let accepted = false;
        let done = false;
        const finish = (message: string): void => {
          if (done) return;
          done = true;
          if (message) reject(new Error(message));
          else resolve();
        };
        req.on('dataReceive', (buffer: ArrayBuffer) => {
          if (done) return;
          total += buffer.byteLength;
          if (total > MAX_BYTES) { finish('压缩包超过 1 GiB'); return; }
          try {
            if (fileIo.writeSync(file.fd, buffer) !== buffer.byteLength) { finish('写入不完整'); return; }
            if (Date.now() - last > 250) {
              progress('已下载 '+FileUtils.formatBytes(total));
              last = Date.now();
            }
          } catch (_) { finish('写入失败，请检查剩余空间'); }
        });
        req.on('dataEnd', () => {
          ended = true;
          if (accepted) finish('');
        });
        req.requestInStream(url, {
          method: http.RequestMethod.GET, usingCache: false, connectTimeout: 15000, readTimeout: 60000
        }).then((code: number) => {
          if (code !== 200) { finish('下载失败，HTTP '+code); return; }
          accepted = true;
          if (ended) finish('');
        }).catch(() => finish('连接失败，请检查网络或改用本地导入'));
      });
    } finally { req.destroy(); }
  }

  static async installTide(base:string, progress:(s:string)=>void): Promise<WebBook> {
    const saved = WebPackages.catalog(base).find((b: WebBook) => b.digest===TIDE_SHA);
    if (saved!==undefined) return saved;
    if (WebPackages.installing) throw new Error('已有安装任务');
    try {
      return await WebPackages.install(base,TIDE_URL,true,'潮汐末班车',TIDE_SHA,progress);
    } catch (_) {
      progress('主源未完成，正在校验备用源…');
      return WebPackages.install(base,'https://cdn.jsdelivr.net/gh/drdevil019/HarmonyGalSteam@main/games/tide-1.zip',
        true,'潮汐末班车',TIDE_SHA,progress);
    }
  }

  static async install(base: string, source: string, online: boolean, title: string,
    expected: string, progress: (s: string) => void): Promise<WebBook> {
    if (WebPackages.installing) throw new Error('已有安装任务');
    WebPackages.installing = true;
    const stage = base+'/.incoming';
    const zip = stage+'/input.zip';
    try {
      FileUtils.ensureDir(base);
      if (FileUtils.exists(stage)) FileUtils.deleteRecursive(stage);
      FileUtils.ensureDir(stage);
      const out = FileUtils.openRandomWriteFile(zip);
      try {
        if (online) await WebPackages.receive(source, out, progress);
        else {
          const src = fileIo.openSync(source, fileIo.OpenMode.READ_ONLY);
          try {
            const length = fileIo.statSync(src.fd).size;
            if (length < 22 || length > MAX_BYTES) throw new Error('请选择不超过 1 GiB 的 ZIP');
            await fileIo.copyFile(src.fd, out.fd);
          } finally { fileIo.closeSync(src); }
        }
      } finally { fileIo.closeSync(out); }
      const size = FileUtils.safeFileSize(zip);
      if (size < 22 || size > MAX_BYTES) throw new Error('包体大小异常');
      progress('正在核对游戏包…');
      const md = cryptoFramework.createMd('SHA256');
      const buf = new ArrayBuffer(524288);
      const input = fileIo.openSync(zip,fileIo.OpenMode.READ_ONLY);
      try {
        let read = 0;
        while (read < size) {
          const n = fileIo.readSync(input.fd,buf);
          if (n <= 0) throw new Error('读取中断');
          await md.update({data:new Uint8Array(buf,0,n)});
          read += n;
        }
      } finally { fileIo.closeSync(input); }
      const digest = HexCodec.encode((await md.digest()).data).toLowerCase();
      if (expected && expected !== digest) throw new Error('游戏包校验失败，已取消安装');
      const installed = WebPackages.catalog(base).find((b: WebBook) => b.digest === digest);
      if (installed !== undefined) return installed;
      progress('正在后台解压和验证资源…');
      const entry = await galEngine.expandWebPackage(zip, stage+'/web');
      if (entry.startsWith('!') || !safeAsset(entry) || FileUtils.safeFileSize(stage+'/web/'+entry)<=0) {
        throw new Error(entry==='!entry' ? '需要唯一的顶层 index.html 入口' : 'ZIP 校验失败或格式不支持 '+entry);
      }
      const book: WebBook = {digest:digest, title:digest===TIDE_SHA?'潮汐末班车':title.trim().slice(0,60)||'游戏 '+digest.substring(0,8), entry:entry, size:size};
      fileIo.unlinkSync(zip);
      FileUtils.writeTextAtomic(stage+'/record.json',JSON.stringify(book));
      fileIo.renameSync(stage,base+'/'+digest);
      return book;
    } finally {
      try { if (FileUtils.exists(stage)) FileUtils.deleteRecursive(stage); }
      finally { WebPackages.installing=false; }
    }
  }
}
