// Automated Node.js v26 Test Suite executing the ACTUAL HarmonyOS NEXT .ets Core Modules!
// Verifies ProtobufCodec, VdfParser, SteamCmFramer, SteamManifestParser, SteamCloudPlanner,
// EngineDetector, VnScriptCompiler (Kirikiri KAG3 + Ren'Py + ONScripter), and VnRuntimeVm.

import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

const ROOT = path.resolve(import.meta.dirname, '..');
const ETS_ROOT = path.join(ROOT, 'entry', 'src', 'main', 'ets');

// Copy pure .ets modules into a temporary staging dir as .ts with explicit .ts relative imports
// so Node v26 native TypeScript loader executes the exact ArkTS source directly!
const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'harmonygal-ts-test-'));
const platform = pathToFileURL(path.join(ROOT,'tests/platform.mjs')).href;
const PURE_MODULES = [
  'common/SandboxPath.ets','common/FileUtils.ets','common/Logger.ets',
  'steam/SteamCloudProtocol.ets','steam/SteamCloudSyncService.ets','steam/InstallCheck.ets',
  'runtime/SaveBridgeManager.ets','runtime/MvSave.ets','runtime/WebPackages.ets','runtime/WebRuntimeBridge.ets',
  'common/Constants.ets',
  'common/ProtobufCodec.ets',
  'common/VdfParser.ets',
  'model/SteamModels.ets',
  'model/GalgameModels.ets',
  'steam/SteamCmFramer.ets',
  'steam/SteamManifestParser.ets',
  'steam/SteamCloudPlanner.ets',
  'runtime/EngineDetector.ets',
  'runtime/VnScriptEngine.ets',
];

for (const rel of PURE_MODULES) {
  const srcPath = path.join(ETS_ROOT, rel);
  const dstPath = path.join(tmpDir, rel.replace(/\.ets$/, '.ts'));
  fs.mkdirSync(path.dirname(dstPath), { recursive: true });
  let code = fs.readFileSync(srcPath, 'utf8');
  // Convert interface-only SteamModels imports to `import type` for Node ESM type-stripping
  code = code.replace(
    /import\s*\{([^}]+)\}\s*from\s*'(\.\.\/model\/SteamModels)'/g,
    "import type {$1} from '$2'"
  );
  // Split GalgameModels imports into runtime enums vs erased interfaces
  code = code.replace(
    /import\s*\{([^}]+)\}\s*from\s*'(\.\.\/model\/GalgameModels)'/g,
    (_m, names, modPath) => {
      const all = names.split(',').map((s) => s.trim()).filter(Boolean);
      const runtimeEnums = all.filter((n) => n === 'GalEngineType' || n === 'VnCommandType');
      const typesOnly = all.filter((n) => n !== 'GalEngineType' && n !== 'VnCommandType');
      const parts = [];
      if (runtimeEnums.length > 0) parts.push(`import { ${runtimeEnums.join(', ')} } from '${modPath}'`);
      if (typesOnly.length > 0) parts.push(`import type { ${typesOnly.join(', ')} } from '${modPath}'`);
      return parts.join(';\n');
    }
  );
  // Convert TypeScript `export enum Name { K = 'v', ... }` to erasable `export const Name = { ... }` for Node strip-types
  code = code.replace(/export\s+enum\s+(\w+)\s*\{([\s\S]*?)\}/g, (_m, enumName, body) => {
    const entries = body
      .split(/\r?\n/)
      .map((l) => l.trim())
      .filter((l) => l && !l.startsWith('//'))
      .map((l) => l.replace(/=\s*/, ': ').replace(/,$/, ''))
      .join(',\n  ');
    return `export const ${enumName} = {\n  ${entries}\n} as const;\nexport type ${enumName} = (typeof ${enumName})[keyof typeof ${enumName}];`;
  });
  // Append .ts extension to relative ESM imports for Node v26 strict ESM resolution
  code = code.replace(/from\s+'(\.[^']+)'/g, "from '$1.ts'");
  code = code.replace(/from '(?:@kit\.\w+|libgalengine\.so|\.\/SteamAuthService\.ts)'/g, `from '${platform}'`)
    .replace('SteamCloudPlanner, SyncBaselineRecord', 'SteamCloudPlanner, type SyncBaselineRecord')
    .replace("import { VnSaveSlot }", "import type { VnSaveSlot }")
    .replace('import { MvChange }', 'import type { MvChange }');
  fs.writeFileSync(dstPath, code, 'utf8');
}

const loadMod = async (relTs) => import(pathToFileURL(path.join(tmpDir, relTs)).href);

let passed = 0, total = 0;
async function test(name, fn) {
  try {
    total++;
    await fn();
    passed++;
    console.log(`  [PASS] ${name}`);
  } catch (err) {
    console.error(`  [FAIL] ${name}:`, err);
    process.exitCode = 1;
  }
}

console.log('=== HarmonyGalSteam ArkTS Core Protocol & Engine Tests ===');

const { ProtobufWriter, ProtobufReader, Utf8Codec, Base64Codec, HexCodec } = await loadMod('common/ProtobufCodec.ts');
const { VdfParser } = await loadMod('common/VdfParser.ts');
const { SteamEMsg, SteamManifestMagic } = await loadMod('common/Constants.ts');
const { SteamCmFramer } = await loadMod('steam/SteamCmFramer.ts');
const { SteamManifestParser } = await loadMod('steam/SteamManifestParser.ts');
const { SteamCloudPlanner } = await loadMod('steam/SteamCloudPlanner.ts');
const { EngineDetector } = await loadMod('runtime/EngineDetector.ts');
const { VnScriptCompiler, VnRuntimeVm } = await loadMod('runtime/VnScriptEngine.ts');
const { GalEngineType } = await loadMod('model/GalgameModels.ts');

await test('ProtobufCodec round-trip (varint, uint64 BigInt, fixed64, UTF-8 CJK/Emoji, nested message)', () => {
  const inner = new ProtobufWriter().writeString(1, '千恋＊万花 🌸').writeUint32(2, 1144400);
  const outer = new ProtobufWriter()
    .writeUint64(1, 76561198123456789n)
    .writeFixed64(2, 0x1122334455667788n)
    .writeFixed32(3, 0x71F617D0)
    .writeBool(4, true)
    .writeString(5, 'HarmonyOS NEXT 纯血鸿蒙')
    .writeMessage(6, inner)
    .finish();

  const fields = new ProtobufReader(outer).readAllFields();
  assert.equal(ProtobufReader.findFirst(fields, 1).asBigInt(), 76561198123456789n);
  assert.equal(ProtobufReader.findFirst(fields, 2).asBigInt(), 0x1122334455667788n);
  assert.equal(ProtobufReader.findFirst(fields, 3).asNumber(), 0x71F617D0);
  assert.equal(ProtobufReader.findFirst(fields, 4).asBool(), true);
  assert.equal(ProtobufReader.findFirst(fields, 5).asString(), 'HarmonyOS NEXT 纯血鸿蒙');

  const sub = new ProtobufReader(ProtobufReader.findFirst(fields, 6).asBytes()).readAllFields();
  assert.equal(ProtobufReader.findFirst(sub, 1).asString(), '千恋＊万花 🌸');
  assert.equal(ProtobufReader.findFirst(sub, 2).asNumber(), 1144400);

  const b64 = Base64Codec.encode(Utf8Codec.encode('SteamCloud同步测试'));
  assert.equal(Utf8Codec.decode(Base64Codec.decode(b64)), 'SteamCloud同步测试');
  assert.equal(HexCodec.encode(HexCodec.decode('deadbeef01')), 'deadbeef01');
});

await test('VdfParser parses Valve Text VDF (PICSProductInfo depots + ufs savefiles) & Binary VDF', () => {
  const sampleVdf = `
  "1144400"
  {
    "common" { "name" "Senren*Banka" }
    "depots" {
      "1144401" {
        "config" { "oslist" "windows" }
        "manifests" { "public" { "gid" "7726190441182290123" } }
      }
    }
    "ufs" {
      "savefiles" {
        "0" {
          "root" "WinAppDataRoaming"
          "path" "yuzusoft/senrenbanka"
          "pattern" "*.ksd"
          "recursive" "1"
        }
      }
    }
  }`;
  const tree = VdfParser.parseText(sampleVdf);
  assert.equal(tree.getPath(['1144400', 'common'])?.getString('name'), 'Senren*Banka');
  assert.equal(
    tree.getPath(['1144400', 'depots', '1144401', 'manifests', 'public'])?.getString('gid'),
    '7726190441182290123'
  );

  const rules = SteamCloudPlanner.extractUfsRulesFromVdf(1144400, sampleVdf);
  assert.equal(rules.length, 1);
  assert.equal(rules[0].root, 'WinAppDataRoaming');
  assert.equal(rules[0].path, 'yuzusoft/senrenbanka');
  assert.equal(rules[0].pattern, '*.ksd');
  assert.equal(rules[0].recursive, true);

  // Binary VDF test: [0 'root'\0 [1 'ver'\0 '6.0'\0 2 'api'\0 20(LE32) 8] 8]
  const binVdf = new Uint8Array([
    0, 0x72, 0x6f, 0x6f, 0x74, 0,
    1, 0x76, 0x65, 0x72, 0, 0x36, 0x2e, 0x30, 0,
    2, 0x61, 0x70, 0x69, 0, 20, 0, 0, 0,
    8, 8
  ]);
  const binNode = VdfParser.parseBinary(binVdf);
  assert.equal(binNode.getPath(['root'])?.getString('ver'), '6.0');
  assert.equal(binNode.getPath(['root'])?.getString('api'), '20');
});

await test('SteamCmFramer encodes/decodes PROTO_MASK (0x80000000) packets & PICS/DepotKey RPCs', () => {
  const logonBody = SteamCmFramer.buildClientLogonBody('galplayer', 'eyJhbGciOiJSUzI1NiJ9.mock', 'HarmonyOS');
  const packet = SteamCmFramer.encodeProtoPacket(
    SteamEMsg.CLIENT_LOGON,
    {
      steamId: 76561198000000042n,
      clientSessionId: 9001,
      jobIdSource: 77n,
      jobIdTarget: 0n,
      targetJobName: '',
      eresult: 1
    },
    logonBody
  );
  const decoded = SteamCmFramer.decodeProtoPacket(packet);
  assert.equal(decoded.isProtobuf, true);
  assert.equal(decoded.emsg, SteamEMsg.CLIENT_LOGON);
  assert.equal(decoded.header.steamId, 76561198000000042n);
  assert.equal(decoded.header.clientSessionId, 9001);
  assert.equal(decoded.header.jobIdSource, 77n);

  // Regression: negative 32-bit signed client_sessionid (10-byte two's-complement varint from live Valve CM)
  const negPacket = SteamCmFramer.encodeProtoPacket(
    SteamEMsg.CLIENT_LOGON_RESPONSE,
    {
      steamId: 76561198000000042n,
      clientSessionId: -1652245957,
      jobIdSource: 0n,
      jobIdTarget: 77n,
      targetJobName: '',
      eresult: 1
    },
    new Uint8Array(0)
  );
  const negDecoded = SteamCmFramer.decodeProtoPacket(negPacket);
  assert.equal(negDecoded.header.clientSessionId, -1652245957);

  // Regression: real Valve PICS `"appinfo" { ... }` VDF wrapper for Senren*Banka (1144400)
  const realSenrenVdf = `"appinfo"
{
  "appid" "1144400"
  "depots"
  {
    "1144401"
    {
      "config" { "oslist" "windows" "language" "" }
      "manifests" { "public" { "gid" "2666301483748955992" "size" "8096774602" "download" "7093029936" } }
    }
    "branches" { "public" { "buildid" "9212004" } }
  }
  "ufs"
  {
    "savefiles"
    {
      "0" { "root" "gameinstall" "path" "savedata" "pattern" "*" "recursive" "1" }
    }
  }
}`;
  const senrenRules = SteamCloudPlanner.extractUfsRulesFromVdf(1144400, realSenrenVdf);
  assert.equal(senrenRules.length, 1);
  assert.equal(senrenRules[0].root, 'gameinstall');
  assert.equal(senrenRules[0].path, 'savedata');
  const senrenTree = VdfParser.parseText(realSenrenVdf);
  assert.equal(senrenTree.getPath(['appinfo', 'depots', '1144401', 'manifests', 'public', 'gid'])?.stringValue, '2666301483748955992');

  // Verify CMsgClientGetDepotDecryptionKeyResponse parsing
  const keyBytes = new Uint8Array(32).fill(0xAB);
  const keyRespBody = new ProtobufWriter()
    .writeInt32(1, 1)
    .writeUint32(2, 1144401)
    .writeBytes(3, keyBytes)
    .finish();
  const parsedKey = SteamCmFramer.parseGetDepotKeyResponse(keyRespBody);
  assert.equal(parsedKey.eresult, 1);
  assert.equal(parsedKey.depotId, 1144401);
  assert.equal(parsedKey.depotKey.length, 32);
  assert.equal(parsedKey.depotKey[0], 0xAB);

  // Verify CMsgClientPICSProductInfoResponse with exact Valve field 5 (buffer) & PICS access tokens (8906)
  const picsApp = new ProtobufWriter()
    .writeUint32(1, 1144400)
    .writeUint32(2, 99999)
    .writeBool(3, false)
    .writeBytes(5, Utf8Codec.encode('"1144400" { "depots" { } }\0'));
  const picsRespBody = new ProtobufWriter().writeMessage(1, picsApp).finish();
  const parsedPics = SteamCmFramer.parsePicsAppInfoResponse(picsRespBody);
  assert.equal(parsedPics.length, 1);
  assert.equal(parsedPics[0].appId, 1144400);
  assert.equal(parsedPics[0].vdfText.includes('"depots"'), true);

  const tokEntry = new ProtobufWriter().writeUint32(1, 1144400).writeUint64(2, 12345678901234n);
  const tokRespBody = new ProtobufWriter().writeMessage(3, tokEntry).finish();
  const parsedToks = SteamCmFramer.parsePicsAccessTokenResponse(tokRespBody);
  assert.equal(parsedToks.length, 1);
  assert.equal(parsedToks[0].accessToken, 12345678901234n);

  const mrcBody = SteamCmFramer.buildManifestRequestCodeBody(1144400, 1144401, '888888888888888', 'public');
  assert.equal(mrcBody.length > 0, true);
  const mrcResp = new ProtobufWriter().writeUint64(1, 987654321098765n).finish();
  assert.equal(SteamCmFramer.parseManifestRequestCodeResponse(mrcResp), '987654321098765');

  // Verify IEEE-754 float decoding (used by BeginAuthSessionViaQR_Response.interval)
  const fBuf = new ArrayBuffer(4);
  new DataView(fBuf).setFloat32(0, 5.0, true);
  const fBits = new DataView(fBuf).getUint32(0, true);
  const floatProto = new ProtobufWriter().writeFixed32(4, fBits).finish();
  const floatFields = new ProtobufReader(floatProto).readAllFields();
  assert.equal(Math.round(ProtobufReader.findFirst(floatFields, 4).asFloat()), 5);
});

await test('SteamManifestParser parses 4-section binary Steam Depot Manifest (0x71F617D0 + 0x1F4812BE)', () => {
  const chunkSha = new Uint8Array(20).fill(0x55);
  const nameSha = new Uint8Array(20).fill(0x33);
  const fileSha = new Uint8Array(20).fill(0x77);
  const chunkMsg = new ProtobufWriter()
    .writeBytes(1, chunkSha)
    .writeFixed32(2, 0x12345678)
    .writeUint32(3, 0)
    .writeUint32(4, 4096)
    .writeUint32(5, 1024);
  // Exact Valve ContentManifestPayload.FileMapping fields:
  // 1=filename, 2=size, 3=flags, 4=sha_filename, 5=sha_content, 6=chunks
  const fileMsg = new ProtobufWriter()
    .writeString(1, 'data\\scenario\\first.ks')
    .writeUint64(2, 4096n)
    .writeUint64(3, 0n)
    .writeBytes(4, nameSha)
    .writeBytes(5, fileSha)
    .writeMessage(6, chunkMsg);
  const payloadBytes = new ProtobufWriter().writeMessage(1, fileMsg).finish();
  const metaBytes = new ProtobufWriter()
    .writeUint32(1, 1144401)
    .writeUint64(2, 888888888888888n)
    .writeUint32(3, 1735500000)
    .writeBool(4, false)
    .writeUint64(5, 4096n)
    .writeUint64(6, 1024n)
    .finish();

  const totalLen = 8 + payloadBytes.length + 8 + metaBytes.length + 4;
  const bin = new Uint8Array(totalLen);
  let off = 0;
  SteamCmFramer.writeUint32LE(bin, off, SteamManifestMagic.PAYLOAD); off += 4;
  SteamCmFramer.writeUint32LE(bin, off, payloadBytes.length); off += 4;
  bin.set(payloadBytes, off); off += payloadBytes.length;
  SteamCmFramer.writeUint32LE(bin, off, SteamManifestMagic.METADATA); off += 4;
  SteamCmFramer.writeUint32LE(bin, off, metaBytes.length); off += 4;
  bin.set(metaBytes, off); off += metaBytes.length;
  SteamCmFramer.writeUint32LE(bin, off, SteamManifestMagic.END_OF_MANIFEST);

  const manifest = SteamManifestParser.parse(bin);
  assert.equal(manifest.depotId, 1144401);
  assert.equal(manifest.manifestGid, '888888888888888');
  assert.equal(manifest.files.length, 1);
  assert.equal(manifest.files[0].filename, 'data/scenario/first.ks');
  assert.equal(manifest.files[0].fileSha1Hex, '77'.repeat(20));
  assert.equal(manifest.files[0].chunks.length, 1);
  assert.equal(manifest.files[0].chunks[0].chunkSha1Hex, '55'.repeat(20));
});

await test('SteamCloudPlanner 3-way sync accurately classifies upload, download, up-to-date, and conflict', () => {
  const local = [
    { relativePath: 'slot0.json', rootName: 'GameInstall', cloudFilename: 'slot0.json', absolutePath: '/a', size: 100, timestampSec: 200, sha1Hex: 'aaaa' },
    { relativePath: 'slot1.json', rootName: 'GameInstall', cloudFilename: 'slot1.json', absolutePath: '/b', size: 100, timestampSec: 200, sha1Hex: 'bbbb_new_local' },
    { relativePath: 'slot2.json', rootName: 'GameInstall', cloudFilename: 'slot2.json', absolutePath: '/c', size: 100, timestampSec: 200, sha1Hex: 'cccc_conflict_local' },
    { relativePath: 'slot3.json', rootName: 'GameInstall', cloudFilename: 'slot3.json', absolutePath: '/d', size: 100, timestampSec: 200, sha1Hex: 'dddd_only_phone' },
  ];
  const remote = [
    { appId: 1, filename: 'slot0.json', rootName: 'GameInstall', relativePath: 'slot0.json', size: 100, timestampSec: 150, sha1Hex: 'aaaa', urlHost: '', urlPath: '', persisted: true },
    { appId: 1, filename: 'slot1.json', rootName: 'GameInstall', relativePath: 'slot1.json', size: 100, timestampSec: 150, sha1Hex: 'bbbb_base', urlHost: '', urlPath: '', persisted: true },
    { appId: 1, filename: 'slot2.json', rootName: 'GameInstall', relativePath: 'slot2.json', size: 100, timestampSec: 250, sha1Hex: 'cccc_conflict_cloud', urlHost: '', urlPath: '', persisted: true },
    { appId: 1, filename: 'slot4.json', rootName: 'GameInstall', relativePath: 'slot4.json', size: 100, timestampSec: 250, sha1Hex: 'eeee_only_cloud', urlHost: '', urlPath: '', persisted: true },
  ];
  const baseline = new Map([
    ['slot0.json', { cloudFilename: 'slot0.json', sha1Hex: 'aaaa', syncedAtSec: 100 }],
    ['slot1.json', { cloudFilename: 'slot1.json', sha1Hex: 'bbbb_base', syncedAtSec: 100 }],
    ['slot2.json', { cloudFilename: 'slot2.json', sha1Hex: 'cccc_base', syncedAtSec: 100 }],
  ]);

  const plan = SteamCloudPlanner.buildSyncPlan(1, local, remote, baseline);
  assert.equal(plan.upToDateCount, 1);
  assert.equal(plan.toUpload.length, 2); // slot1 (local modified) + slot3 (phone only)
  assert.equal(plan.toDownload.length, 1); // slot4 (cloud only)
  assert.equal(plan.conflicts.length, 1); // slot2 (both modified!)
  assert.equal(plan.conflicts[0].cloudFilename, 'slot2.json');

  const mapped = SteamCloudPlanner.mapCloudPathToHarmonySandbox('/data/storage/el2/base/files', 1144400, 'WinAppDataRoaming', 'yuzusoft\\save01.ksd');
  assert.equal(mapped, '/data/storage/el2/base/files/saves/1144400/win_appdata_roaming/yuzusoft/save01.ksd');
});

await test('EngineDetector classifies Kirikiri, RenPy, Artemis, BGI, ONScripter, Tyrano, RPGM, WebGAL, Siglus & Unity', () => {
  assert.equal(EngineDetector.detectFromFileList(['data.xp3', 'senren.exe']).engineType, GalEngineType.KIRIKIRI);
  assert.equal(EngineDetector.detectFromFileList(['game/archive.rpa', 'renpy/main.py']).engineType, GalEngineType.RENPY);
  assert.equal(EngineDetector.detectFromFileList(['game/script.rpyc']).engineType, GalEngineType.RENPY);
  assert.equal(EngineDetector.detectFromFileList(['root.pfs', 'script/01.ast']).engineType, GalEngineType.ARTEMIS);
  assert.equal(EngineDetector.detectFromFileList(['sysgrp.arc', 'bgi.exe']).engineType, GalEngineType.BGI);
  assert.equal(EngineDetector.detectFromFileList(['arc.nsa', 'nscript.dat']).engineType, GalEngineType.ONSCRIPTER);
  assert.equal(EngineDetector.detectFromFileList(['index.html', 'tyrano/tyrano.js']).engineType, GalEngineType.TYRANO);
  assert.equal(EngineDetector.detectFromFileList(['www/index.html', 'www/js/rpg_core.js']).engineType, GalEngineType.RPGMAKER_MV_MZ);
  assert.equal(EngineDetector.detectFromFileList(['index.html', 'assets/bg.png']).engineType, GalEngineType.WEB_HTML5);
  assert.equal(EngineDetector.detectFromFileList(['SiglusEngine.exe', 'Scene.pck']).engineType, GalEngineType.SIGLUS);
  assert.equal(EngineDetector.detectFromFileList(['Fate.exe', 'UnityPlayer.dll']).engineType, GalEngineType.UNITY);
});

await test('VnRuntimeVm executes Kirikiri KAG3, RenPy (.rpy), and ONScripter (0.txt) with choices & save/load', () => {
  // 1. Kirikiri KAG3 with BGM, SE, quake/flash effects, choice, save snapshot & restore
  let unlocked = '';
  const kag = fs.readFileSync(path.join(ROOT, 'entry/src/main/resources/rawfile/sample_vn/9999001/first.ks'), 'utf8');
  const vm = new VnRuntimeVm(9999001, 'first.ks', kag, (id) => { unlocked = id; });
  let s = vm.step();
  assert.equal(s.speaker, '丛雨');
  assert.equal(s.bgmAsset, 'bgm_shrine_autumn');
  s = vm.step();
  assert.equal(s.seAsset, 'se_chime');
  s = vm.step();
  assert.equal(s.pendingEffect, 'quake');
  s = vm.step(); // Choice prompt
  assert.equal(s.activeChoices.length, 3);
  const saveSnap = vm.exportSnapshot();

  s = vm.selectChoice(1); // Night route
  assert.equal(s.backgroundAsset, 'bg_starlight_night');
  assert.equal(s.bgmAsset, 'bgm_sakura_evening');
  vm.step();
  assert.equal(unlocked, 'ACH_STARLIGHT_VOW');

  // Restore snapshot back to choice and take route 0 (sakura dual-sprite route) instead!
  vm.restoreSnapshot(saveSnap);
  s = vm.selectChoice(0);
  assert.equal(s.backgroundAsset, 'bg_sakura_evening');
  assert.equal(s.leftSprite, 'chara_murasame');
  assert.equal(s.rightSprite, 'chara_sora');

  // 2. Ren'Py script with define Character + voice
  const rpy = `
define m = Character("Monika")
label start:
    scene bg_classroom
    show monika at center
    voice "audio/m01.ogg"
    m "Hello HarmonyOS NEXT!"
    menu:
        "Go left":
            jump left_branch
label left_branch:
    $ affinity = "10"
    m "Reached left branch"
    return
`;
  const rpyVm = new VnRuntimeVm(698780, 'script.rpy', rpy);
  let rs = rpyVm.step();
  assert.equal(rs.backgroundAsset, 'bg_classroom');
  assert.equal(rs.speaker, 'Monika');
  assert.equal(rs.voiceAsset, 'audio/m01.ogg');
  rs = rpyVm.step();
  assert.equal(rs.activeChoices.length, 1);
  rs = rpyVm.selectChoice(0);
  assert.equal(rs.variables.affinity, '10');
  assert.equal(rs.dialogueText, 'Reached left branch');

  // 3. ONScripter script
  const ons = `*define\nbg "room.jpg"\nld c,"heroine.png"\nHello ONScripter\\\nselect "Next",*fin\n*fin\nDone!\nend`;
  const onsVm = new VnRuntimeVm(1001, '0.txt', ons);
  let osState = onsVm.step();
  assert.equal(osState.backgroundAsset, 'room.jpg');
  assert.equal(osState.centerSprite, 'heroine.png');
  osState = onsVm.step();
  assert.equal(osState.activeChoices[0].targetLabel, 'fin');
  osState = onsVm.selectChoice(0);
  assert.equal(osState.dialogueText, 'Done!');

  // 4. Artemis Engine .ast Lua scenario (ATRI / GINKA / 9-nine-)
  const ast = `
ast = {
  block_00000 = {
    {"bg", file="bg_sea_station"},
    {"bgm", file="bgm_atri_theme"},
    {"fg", ch="atri", file="atri_smile", mx=0},
    {"vo", file="vo_atri_001"},
    text = {
      cn = {
        name = { "亚托莉" },
        "我是高性能的！纯血鸿蒙本地已原生解析 Artemis .ast 剧本！",
      },
      ja = {
        name = { "アトリ" },
        "高性能ですから！",
      },
    },
  },
}
`;
  const astVm = new VnRuntimeVm(1230140, '01_01.ast', ast);
  const asState = astVm.step();
  assert.equal(asState.backgroundAsset, 'bg_sea_station');
  assert.equal(asState.bgmAsset, 'bgm_atri_theme');
  assert.equal(asState.centerSprite, 'atri_smile');
  assert.equal(asState.voiceAsset, 'vo_atri_001');
  assert.equal(asState.speaker, '亚托莉');
  assert.equal(asState.dialogueText.includes('高性能'), true);
});

const {runCloudTests} = await import('./test_cloud.mjs');
await runCloudTests(test, loadMod, tmpDir);
const {runPackageTests} = await import('./test_packages.mjs');
await runPackageTests(test, loadMod, tmpDir);
fs.rmSync(tmpDir, { recursive: true, force: true });
console.log(`\nTotal passed: ${passed} / ${total} ArkTS test suites`);
