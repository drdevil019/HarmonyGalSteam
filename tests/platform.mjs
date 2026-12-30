// Host adapters for the HarmonyOS APIs used by service tests. No Steam or device access.
import fs from 'node:fs';
import { createHash } from 'node:crypto';

export const fileIo = {
  OpenMode: { READ_ONLY: 0, WRITE_ONLY: 1, CREATE: 2, TRUNC: 4 },
  accessSync: fs.existsSync,
  copyFile: async (a,b) => fs.writeFileSync(b,fs.readFileSync(a)),
  mkdirSync: fs.mkdirSync,
  statSync(path) {
    const st = typeof path==='number'?fs.fstatSync(path):fs.statSync(path);
    return { isFile: () => st.isFile(), isDirectory: () => st.isDirectory(), size: st.size, mtime: st.mtimeMs / 1000 };
  },
  listFileSync: fs.readdirSync,
  openSync: (path, flags) => ({ fd: fs.openSync(path, flags === 0 ? 'r' : 'w') }),
  readSync: (fd, data) => fs.readSync(fd, new Uint8Array(data)),
  writeSync: (fd, data) => fs.writeSync(fd, new Uint8Array(data)),
  closeSync: file => fs.closeSync(file.fd),
  fsyncSync: fs.fsyncSync,
  renameSync: fs.renameSync,
  unlinkSync: fs.unlinkSync,
  rmdirSync: fs.rmdirSync
};

export const cryptoFramework = {
  createMd(algorithm) {
    const hash = createHash(algorithm);
    return {
      async update(blob) { hash.update(blob.data); },
      async digest() { return { data: hash.digest() }; }
    };
  }
};

export const deviceInfo = { sdkApiVersion: 12, distributionOSVersion: '5.0.0' };
export const hilog = { info() {}, warn() {}, error() {}, debug() {} };
export const http = {
  RequestMethod: { GET: 'GET', POST: 'POST', PUT: 'PUT' },
  HttpDataType: { ARRAY_BUFFER: 0, STRING: 1 },
  async request() { throw new Error('Unexpected network request'); },
  createHttp() { return { request: http.request, destroy() {} }; }
};
export const SteamCmClient = { getInstance() { throw new Error('Unexpected CM request'); } };
// Depot fixtures supply already unpacked manifests and plaintext chunks.
export default {
  unpackSteamManifestContainer: bytes => bytes,
  decryptAndDecompressSteamChunk: bytes => bytes
};
export const SteamAuthService = { getInstance: () => ({ getSession: () => ({steamId64:'12345'}), ensureValidAccessToken: async s=>s.accessToken }) };
export const webview = {};
