import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { http } from './platform.mjs';

const digest = data => createHash('sha1').update(data).digest('hex');
const bytes = text => new TextEncoder().encode(text);
const live = { isDemoMode: false, steamId64: '12345', accessToken: 'test-only' };
const demo = { isDemoMode: true };

export async function runCloudTests(test, loadMod, tmpDir) {
  const { SteamCloudSyncService } = await loadMod('steam/SteamCloudSyncService.ts');
  const { SteamCloudProtocol } = await loadMod('steam/SteamCloudProtocol.ts');
  const { SteamCloudPlanner } = await loadMod('steam/SteamCloudPlanner.ts');
  const { SaveBridgeManager } = await loadMod('runtime/SaveBridgeManager.ts');
  const { ProtobufReader: Reader, ProtobufWriter: Writer } = await loadMod('common/ProtobufCodec.ts');
  const { SteamEndpoints } = await loadMod('common/Constants.ts');
  const { FileUtils } = await loadMod('common/FileUtils.ts');
  const root = path.join(tmpDir, 'cloud');
  const sync = SteamCloudSyncService.getInstance();
  sync.setSandboxDir(root);
  const local = (id, name = 'slot.json', ufs = 'GameInstall') =>
    SteamCloudPlanner.mapCloudPathToHarmonySandbox(root, id, ufs, name);
  const liveFile = id => SteamCloudPlanner.mapCloudPathToHarmonySandbox(
    SteamCloudPlanner.accountBase(root, live.steamId64), id, 'GameInstall', 'slot.json'
  );
  const plan = (id, session = demo) => sync.planSync(session, id, []);

  await test('Demo sync round trip keeps separate roots, snapshots and matching baselines', async () => {
    const id = 9999001;
    const paths = [local(id), local(id, 'slot.json', 'WinMyDocuments')];
    paths.forEach((p, i) => FileUtils.writeTextAtomic(p, 'version' + i));
    // The two built-in IDs must never contact Steam even with a live session.
    const result = await sync.executeSyncPlan(live, await plan(id, live));
    assert.equal(result.uploadedCount, 2);
    assert.deepEqual(result.errors, []);
    assert.equal(fs.readFileSync(path.join(result.backupSnapshotDir, 'gameinstall/slot.json'), 'utf8'), 'version0');
    paths.forEach(p => fs.unlinkSync(p));
    assert.equal((await sync.executeSyncPlan(demo, await plan(id))).downloadedCount, 2);
    assert.deepEqual(paths.map(p => fs.readFileSync(p, 'utf8')), ['version0', 'version1']);
    fs.unlinkSync(sync.getBaselinePath(id, 'demo'));
    const same = await plan(id);
    assert.equal(same.upToDateCount, 2);
    await sync.executeSyncPlan(demo, same);
    FileUtils.writeTextAtomic(paths[0], 'phone v2');
    assert.equal((await plan(id)).toUpload.length, 1);
  });

  await test('Cloud damage and stale scans never replace newer phone saves or advance the baseline', async () => {
    const id = 201;
    FileUtils.writeTextAtomic(local(id), 'first');
    await sync.executeSyncPlan(demo, await plan(id));
    const base = fs.readFileSync(sync.getBaselinePath(id, 'demo'));
    const remote = sync.demoPath(id, 'GameInstall', 'slot.json');
    const registry = sync.getDemoCloudRegistryPath(id);
    const files = JSON.parse(fs.readFileSync(registry));
    files[0].sha1Hex = digest('cloud');
    fs.writeFileSync(registry, JSON.stringify(files));
    const diff = await plan(id);
    assert.equal(diff.toDownload.length, 1);
    for (const corrupt of ['wrong', 'truncated', null]) {
      if (corrupt === null) fs.unlinkSync(remote);
      else fs.writeFileSync(remote, corrupt);
      const result = await sync.executeSyncPlan(demo, diff);
      assert.equal(result.downloadedCount, 0);
      assert.equal(result.errors.length, 1);
      assert.equal(fs.readFileSync(local(id), 'utf8'), 'first');
      assert.deepEqual(fs.readFileSync(sync.getBaselinePath(id, 'demo')), base);
    }
    fs.writeFileSync(remote, 'cloud');
    fs.writeFileSync(local(id), 'newer phone');
    assert.equal((await sync.executeSyncPlan(demo, diff)).errors.length, 1);
    const conflict = await plan(id);
    assert.equal((await sync.executeSyncPlan(demo, conflict)).conflictCount, 1);
    assert.equal(fs.readFileSync(local(id), 'utf8'), 'newer phone');
    conflict.conflicts[0].resolution = 'keep_both';
    const both = await sync.executeSyncPlan(demo, conflict, conflict.conflicts);
    assert.equal(both.downloadedCount, 1);
    assert.equal(fs.readFileSync(local(id), 'utf8'), 'cloud');
    const backup = fs.readdirSync(path.dirname(local(id))).find(n => n.includes('phone_backup'));
    assert.equal(fs.readFileSync(local(id, backup), 'utf8'), 'newer phone');
    assert.equal((await plan(id)).toUpload.length, 0);
  });

  await test('Uploads reject stale local or remote data, concurrent execution and account switches', async () => {
    const id = 202;
    FileUtils.writeTextAtomic(local(id), 'v1');
    const first = await plan(id);
    fs.writeFileSync(local(id), 'v2');
    assert.equal((await sync.executeSyncPlan(demo, first)).uploadedCount, 0);
    const second = await plan(id);
    await assert.rejects(sync.executeSyncPlan(live, second), /账号/);
    const active = sync.executeSyncPlan(demo, second);
    await assert.rejects(sync.executeSyncPlan(demo, second), /同步中/);
    assert.equal((await active).uploadedCount, 1);
    await assert.rejects(sync.executeSyncPlan(demo, first), /云端存档已变化/);
    assert.throws(() => local(id, 'a\\..\\b'));
    assert.throws(() => local(id, '/a'));
  });

  await test('VN and web slots for separate accounts and demo never share upload queues', async () => {
    const bridge = new SaveBridgeManager();
    bridge.setSandboxDir(root);
    const id = 302, other = { ...live, steamId64: '567' };
    bridge.saveVnSlot(id, { slotId: 1, title: 'alice' }, 'GameInstall', live);
    bridge.saveWebStoragePayload(id, 'slot', 'web', 'GameInstall', other);
    assert.equal(bridge.loadVnSlot(id, 1, 'GameInstall', other), null);
    assert.equal(bridge.listVnSlots(id, 'GameInstall', 2, live)[0].title, 'alice');
    assert.equal(bridge.loadWebStoragePayload(id, 'slot', 'GameInstall', live), '');
    assert.equal(bridge.loadWebStoragePayload(id, 'slot', 'GameInstall', other), 'web');
    assert.equal((await plan(id)).toUpload.length, 0);
    assert.equal((await sync.scanLocalSaves(id, [], '567'))[0].cloudFilename, 'saves/slot.json');
    assert.equal((await sync.scanLocalSaves(id, [], '12345'))[0].cloudFilename, 'savedata/slot_1.json');
  });

  // Wire fields from SteamTracking/Protobufs steam/steammessages_cloud.steamclient.proto.
  const listing = (id, name, data, total = 1) => new Writer().writeMessage(1, new Writer()
    .writeUint32(1, id).writeString(3, name).writeUint64(4, 1234567890n)
    .writeUint32(5, data.length).writeFixed64(7, 101n).writeString(10, digest(data)))
    .writeUint32(2, total).finish();
  const header = () => new Writer().writeString(1, 'x-test').writeString(2, 'included');
  const block = (offset, length) => new Writer().writeString(1, 'cdn.invalid')
    .writeString(2, '/save/' + offset).writeBool(3, true).writeUint32(4, 4)
    .writeMessage(5, header()).writeUint64(6, BigInt(offset)).writeUint32(7, length);
  const upload = () => new Writer().writeMessage(2, block(0, 2)).writeMessage(2, block(2, 3)).finish();

  await test('Cloud listing follows start_index and rejects partial, duplicate and ambiguous results', async () => {
    const cloud = new SteamCloudSyncService();
    const starts = [];
    cloud.callCloudProtobuf = async (_, __, payload) => {
      const start = Reader.findFirst(new Reader(payload).readAllFields(), 4).asNumber();
      starts.push(start);
      return listing(80, '%WinMyDocuments%\\slot' + start, 'abc', 2);
    };
    const list = await cloud.enumerateCloudFiles(live, 80);
    assert.deepEqual(starts, [0, 1]);
    assert.equal(list[1].rootName, 'WinMyDocuments');
    assert.equal(list[1].relativePath, 'slot1');
    assert.equal(list[1].timestampSec, 1234567890);
    assert.equal(list[1].size, 3);
    assert.equal(list[1].sha1Hex, digest('abc'));
    cloud.callCloudProtobuf = async () => listing(80, 'duplicate', 'abc', 2);
    await assert.rejects(cloud.enumerateCloudFiles(live, 80), /Duplicate/);
    cloud.callCloudProtobuf = async () => new Writer().writeUint32(2, 1).finish();
    await assert.rejects(cloud.enumerateCloudFiles(live, 80), /incomplete/);
    assert.throws(() => SteamCloudProtocol.parsePage(80, listing(81, 'wrong-app', 'x')));
    assert.throws(() => SteamCloudProtocol.parsePage(80, listing(80, '../out', 'x')));
    assert.throws(() => SteamCloudProtocol.parsePage(80, new Uint8Array()));
    assert.throws(() => SteamCloudProtocol.parseUpload(new Writer().writeMessage(2, block(1, 2)).finish(), 2));
    assert.throws(() => SteamCloudProtocol.parseUpload(new Uint8Array(), 1));
  });

  await test('Simulated HTTPS upload sends exact blocks and reports failure until file_committed', async () => {
    const id = 203;
    FileUtils.writeTextAtomic(liveFile(id), 'abcde');
    const sent = [];
    let committed = false;
    const original = http.request;
    try {
      http.request = async (url, opts) => {
        if (url.startsWith(SteamEndpoints.CLOUD_ENUMERATE_FILES)) {
          return { responseCode: 200, result: new Writer().writeUint32(2, 0).finish().buffer };
        }
        if (url.startsWith(SteamEndpoints.CLOUD_BEGIN_UPLOAD)) return { responseCode: 200, result: upload().buffer };
        if (url.startsWith(SteamEndpoints.CLOUD_COMMIT_UPLOAD)) {
          return { responseCode: 200, result: new Writer().writeBool(1, committed).finish().buffer };
        }
        assert.equal(opts.method, 'PUT');
        assert.equal(opts.header['x-test'], 'included');
        sent.push(Buffer.from(opts.extraData).toString());
        return { responseCode: 200 };
      };
      const bridge = SaveBridgeManager.getInstance();
      assert.equal(await bridge.syncNowIfEnabled(live, id, [], false), false);
      assert.deepEqual(sent, []);
      assert.equal(await bridge.syncNowIfEnabled(live, id, [], true), false);
      assert.deepEqual(sent, ['ab', 'cde']);
      assert.equal(fs.existsSync(sync.getBaselinePath(id, live.steamId64)), false);
      committed = true;
      assert.equal(await bridge.syncNowIfEnabled(live, id, [], true), true);
      assert.ok(fs.existsSync(sync.getBaselinePath(id, live.steamId64)));
    } finally {
      http.request = original;
    }
  });

  await test('Simulated cloud download checks server flags, URL, headers and content hash', async () => {
    const id = 204;
    const data = 'saved';
    const cloud = new SteamCloudSyncService();
    cloud.setSandboxDir(root);
    const transfer = new Writer().writeUint32(1, id).writeUint32(3, data.length)
      .writeBytes(4, Buffer.from(digest(data), 'hex')).writeString(7, 'cdn.invalid')
      .writeString(8, '/file').writeBool(9, true).writeMessage(10, header());
    cloud.callCloudProtobuf = async endpoint => endpoint === SteamEndpoints.CLOUD_ENUMERATE_FILES
      ? listing(id, 'slot.json', data) : transfer.finish();
    const diff = await cloud.planSync(live, id, []);
    const original = http.request;
    try {
      http.request = async (url, opts) => {
        assert.equal(url, 'https://cdn.invalid/file');
        assert.equal(opts.header['x-test'], 'included');
        return { responseCode: 200, result: bytes(data).buffer };
      };
      const result = await cloud.executeSyncPlan(live, diff);
      assert.deepEqual(result.errors, []);
      assert.equal(fs.readFileSync(liveFile(id), 'utf8'), data);
      assert.throws(() => SteamCloudProtocol.parseDownload(transfer.writeBool(11, true).finish(), diff.toDownload[0]));
    } finally {
      http.request = original;
    }
  });
}
