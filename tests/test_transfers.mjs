import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { setTimeout as wait } from 'node:timers/promises';
import { fileIo, SteamCmClient } from './platform.mjs';

const sha = data => createHash('sha1').update(data).digest();
const bytes = text => new TextEncoder().encode(text);

export async function runTransferTests(test, loadMod, tmpDir) {
  const { SteamManifestParser } = await loadMod('steam/SteamManifestParser.ts');
  const { SteamDepotDownloader } = await loadMod('steam/SteamDepotDownloader.ts');
  const { SteamLibraryService } = await loadMod('steam/SteamLibraryService.ts');
  const { SandboxPath } = await loadMod('common/SandboxPath.ts');
  const { FileUtils } = await loadMod('common/FileUtils.ts');
  const { LocalInstall } = await loadMod('steam/LocalInstall.ts');
  const { ProtobufReader, ProtobufWriter: Writer } = await loadMod('common/ProtobufCodec.ts');
  const { SteamManifestMagic: magic } = await loadMod('common/Constants.ts');
  const root = path.join(tmpDir, 'transfer');
  const parts = ['one', 'two', 'three', 'four', 'five', 'six'].map(bytes);
  const full = Buffer.concat(parts);
  // Wire fields from SteamTracking/Protobufs steam/content_manifest.proto.
  function manifest({ name = 'game\\scene.ks', gap = 0, size = full.length, gid = 55n,
    hash = sha(full), encrypted = false } = {}) {
    const file = new Writer().writeString(1, name).writeUint64(2, BigInt(size))
      .writeBytes(4, sha(name)).writeBytes(5, hash);
    let offset = full.length;
    for (const part of parts.slice().reverse()) {
      offset -= part.length;
      file.writeMessage(6, new Writer().writeBytes(1, sha(part)).writeUint32(3, offset + gap)
        .writeUint32(4, part.length).writeUint32(5, part.length));
    }
    const payload = new Writer().writeMessage(1, file).finish();
    const meta = new Writer().writeUint32(1, 42).writeUint64(2, gid).writeBool(4, encrypted).finish();
    function uint32(n) {
      const result = Buffer.alloc(4);
      result.writeUInt32LE(n);
      return result;
    }
    return new Uint8Array(Buffer.concat([
      uint32(magic.PAYLOAD), uint32(payload.length), payload,
      uint32(magic.METADATA), uint32(meta.length), meta,
      uint32(magic.SIGNATURE), uint32(0), uint32(magic.END_OF_MANIFEST)
    ]));
  }

  await test('Manifest rejects truncated, gapped, wrongly sized or undecodable entries', () => {
    assert.throws(() => SteamManifestParser.parse(manifest().slice(0, -4)), /Incomplete/);
    assert.throws(() => SteamManifestParser.parse(manifest({ gap: 1 })), /chunk/);
    assert.throws(() => SteamManifestParser.parse(manifest({ size: full.length + 1 })), /chunk/);
    assert.throws(() => SteamManifestParser.parse(manifest({ encrypted: true })), /decryptor/);
    assert.throws(() => new ProtobufReader(Uint8Array.of(0, 0)).readAllFields(), /tag/);
    assert.throws(() => new ProtobufReader(Uint8Array.of(8, ...Array(9).fill(255), 2)).readAllFields(), /overflow/);
  });

  await test('Sandbox paths stay relative and URL decoding handles encoded separators', () => {
    for (const name of ['../a', 'a/../b', '/tmp/game', 'a\\..\\b', 'C:\\x', 'x//y', 'a\0b', '.']) {
      assert.throws(() => SteamManifestParser.parse(manifest({ name })));
    }
    assert.throws(() => SandboxPath.webAsset('%2e%2e%5cx'));
    assert.throws(() => SandboxPath.webAsset('%xx'));
    assert.equal(SandboxPath.webAsset('a/%E7%8C%AB.png?v=1'), 'a/猫.png');
    assert.equal(SandboxPath.webAsset(''), 'index.html');
  });

  await test('Atomic I/O handles short reads/writes and preserves prior content on failure', async () => {
    const target = path.join(root, 'atomic', 'save');
    const { writeSync, readSync } = fileIo;
    try {
      fileIo.writeSync = (fd, buf) => writeSync(fd, buf.slice(0, 2));
      fileIo.readSync = (fd, buf) => fs.readSync(fd, new Uint8Array(buf), 0, Math.min(buf.byteLength, 3));
      FileUtils.writeBytesAtomic(target, full.subarray(1));
      assert.deepEqual(Buffer.from(FileUtils.readBytes(target)), full.subarray(1));
      assert.equal(await FileUtils.computeFileSha1Hex(target), sha(full.subarray(1)).toString('hex'));
      fileIo.writeSync = () => 0;
      assert.throws(() => FileUtils.writeTextAtomic(target, 'incomplete'), /progress/);
      assert.deepEqual(fs.readFileSync(target), full.subarray(1));
      assert.deepEqual(fs.readdirSync(path.dirname(target)), ['save']);
    } finally {
      Object.assign(fileIo, { writeSync, readSync });
    }
  });

  const session = { isDemoMode: false };
  const cm = {
    isLoggedOn: () => true,
    requestAppInfo: async () => [{ vdfText: '"depots" { "42" { "manifests" { "public" "55" } } }' }],
    requestDepotDecryptionKey: async () => ({ eresult: 1, depotId: 42, depotKey: new Uint8Array(32) })
  };
  SteamCmClient.getInstance = () => cm;
  const lib = new SteamLibraryService();
  lib.setSandboxDir(root);
  const downloader = new SteamDepotDownloader();
  downloader.setSandboxDir(root);
  downloader.resolveCdnBaseUrl = async () => 'https://cdn.invalid';
  downloader.fetchManifestRequestCode = async () => '0';
  const dir = LocalInstall.directory(root, 1, false);
  const dest = path.join(dir, 'game', 'scene.ks');
  const run = (progress = () => {}) => downloader.downloadGameToPhone(session, 1, 'test', progress);

  await test('Depot sorts responses, bounds concurrency, reuses verified files and isolates demo data', async () => {
    let requests = 0, active = 0, peak = 0;
    downloader.httpGetBytes = async url => {
      if (url.includes('/manifest/')) return manifest();
      requests++;
      peak = Math.max(peak, ++active);
      const part = parts.find(p => url.endsWith(sha(p).toString('hex')));
      await wait(part === parts[0] ? 10 : 1);
      active--;
      return part;
    };
    const task = await run();
    assert.equal(task.status, 'completed', task.errorMessage);
    assert.equal(task.downloadedBytes, full.length);
    assert.deepEqual(fs.readFileSync(dest), full);
    assert.equal(peak, 4);
    assert.equal((await run()).status, 'completed');
    assert.equal(requests, parts.length);
    assert.deepEqual(lib.inspectLocalInstall(1, false), [true, dir, full.length]);
    assert.equal(lib.inspectLocalInstall(1, true)[0], false);
  });

  await test('Cancelled or corrupt depots do not replace files or appear installed', async () => {
    fs.writeFileSync(dest, 'previous');
    const paused = await run(t => {
      if (t.completedChunks === 1) downloader.pauseTask(t.taskId);
    });
    assert.equal(paused.status, 'paused');
    assert.equal(lib.inspectLocalInstall(1, false)[0], false);
    downloader.httpGetBytes = async url => url.includes('/manifest/') ? manifest() : bytes('bad');
    assert.match((await run()).errorMessage, /Invalid chunk/);
    downloader.httpGetBytes = async url => url.includes('/manifest/') ? manifest({ hash: sha('wrong') })
      : parts.find(p => url.endsWith(sha(p).toString('hex')));
    assert.match((await run()).errorMessage, /File checksum/);
    downloader.httpGetBytes = async () => manifest({ gid: 56n });
    assert.match((await run()).errorMessage, /does not match/);
    cm.requestDepotDecryptionKey = async () => ({ eresult: 2 });
    assert.equal((await run()).status, 'failed');
    assert.equal(fs.readFileSync(dest, 'utf8'), 'previous');
    assert.deepEqual(fs.readdirSync(path.dirname(dest)), ['scene.ks']);
    assert.equal(lib.inspectLocalInstall(1, false)[0], false);
  });
}
