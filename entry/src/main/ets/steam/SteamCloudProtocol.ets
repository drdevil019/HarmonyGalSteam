// Wire layout: SteamTracking/Protobufs, steam/steammessages_cloud.steamclient.proto.
// ClientBeginFileUpload uses block_requests, unlike the separate BeginHTTPUpload RPC.
import { HexCodec, ProtobufField, ProtobufReader } from '../common/ProtobufCodec';
import { SandboxPath } from '../common/SandboxPath';
import { CloudFileMeta } from '../model/SteamModels';

export interface CloudPage {
  files: CloudFileMeta[];
  total: number;
}

export interface CloudTransfer {
  url: string;
  headers: Record<string, string>;
}

export interface CloudUploadBlock extends CloudTransfer {
  method: number;
  offset: number;
  length: number;
  explicitBody: Uint8Array | null;
}

export class SteamCloudProtocol {
  static parsePage(appId: number, bytes: Uint8Array): CloudPage {
    const fields = new ProtobufReader(bytes).readAllFields();
    const entries = ProtobufReader.findAll(fields, 1);
    const total = ProtobufReader.findFirst(fields, 2)?.asNumber() ?? -1;
    if (!Number.isSafeInteger(total) || total < entries.length || total > 0xFFFFFFFF) {
      throw new Error('Invalid or missing cloud file count');
    }
    const files: CloudFileMeta[] = [];
    for (let i = 0; i < entries.length; i++) {
      const file = new ProtobufReader(entries[i].asBytes()).readAllFields();
      const id = ProtobufReader.findFirst(file, 1)?.asNumber() ?? appId;
      const name = ProtobufReader.findFirst(file, 3)?.asString() ?? '';
      const prefix = /^%([^%]+)%[\\/]/.exec(name);
      const relative = SandboxPath.relative(prefix === null ? name : name.substring(prefix[0].length));
      const size = ProtobufReader.findFirst(file, 5)?.asNumber() ?? -1;
      const sha = ProtobufReader.findFirst(file, 10)?.asString().toLowerCase() ?? '';
      if (id !== appId || !Number.isSafeInteger(size) || size < 0 || !/^[a-f0-9]{40}$/.test(sha)) {
        throw new Error('Invalid cloud file metadata');
      }
      files.push({
        appId: appId,
        filename: name,
        rootName: prefix === null ? 'GameInstall' : prefix[1],
        relativePath: relative,
        timestampSec: ProtobufReader.findFirst(file, 4)?.asNumber() ?? 0,
        size: size,
        sha1Hex: sha,
        // Request a fresh URL at transfer time. Do not store signed URLs in UI state.
        urlHost: '',
        urlPath: '',
        persisted: true
      });
    }
    return { files: files, total: total };
  }

  private static transfer(fields: ProtobufField[], hostTag: number, headerTag: number): CloudTransfer {
    const host = ProtobufReader.findFirst(fields, hostTag)?.asString() ?? '';
    const path = ProtobufReader.findFirst(fields, hostTag + 1)?.asString() ?? '';
    const https = ProtobufReader.findFirst(fields, hostTag + 2)?.asBool() ?? false;
    if (!https || !/^[a-z0-9.-]+(:\d+)?$/i.test(host) || !path.startsWith('/') || /[\r\n\\]/.test(path)) {
      throw new Error('Expected a valid HTTPS cloud transfer URL');
    }
    const headers: Record<string, string> = {};
    const entries = ProtobufReader.findAll(fields, headerTag);
    for (let i = 0; i < entries.length; i++) {
      const pair = new ProtobufReader(entries[i].asBytes()).readAllFields();
      const name = ProtobufReader.findFirst(pair, 1)?.asString() ?? '';
      const value = ProtobufReader.findFirst(pair, 2)?.asString() ?? '';
      if (!/^[a-z0-9_-]+$/i.test(name) || name === '__proto__' || /[\r\n]/.test(value)) {
        throw new Error('Invalid cloud transfer header');
      }
      headers[name] = value;
    }
    return { url: `https://${host}${path}`, headers: headers };
  }

  static parseDownload(bytes: Uint8Array, remote: CloudFileMeta): CloudTransfer {
    const fields = new ProtobufReader(bytes).readAllFields();
    if (ProtobufReader.findFirst(fields, 6)?.asBool() || ProtobufReader.findFirst(fields, 11)?.asBool()) {
      throw new Error('Cloud file deleted or encrypted');
    }
    const sha = ProtobufReader.findFirst(fields, 4);
    if ((ProtobufReader.findFirst(fields, 1)?.asNumber() ?? remote.appId) !== remote.appId ||
      (ProtobufReader.findFirst(fields, 3)?.asNumber() ?? remote.size) !== remote.size ||
      (sha !== null && HexCodec.encode(sha.asBytes()) !== remote.sha1Hex)) {
      throw new Error('Cloud file changed since scan');
    }
    return SteamCloudProtocol.transfer(fields, 7, 10);
  }

  static parseUpload(bytes: Uint8Array, size: number): CloudUploadBlock[] {
    const fields = new ProtobufReader(bytes).readAllFields();
    if (ProtobufReader.findFirst(fields, 1)?.asBool()) {
      throw new Error('Encrypted cloud upload is not supported');
    }
    const requests = ProtobufReader.findAll(fields, 2);
    const blocks: CloudUploadBlock[] = [];
    let next = 0;
    for (let i = 0; i < requests.length; i++) {
      const block = new ProtobufReader(requests[i].asBytes()).readAllFields();
      const transfer = SteamCloudProtocol.transfer(block, 1, 5);
      const method = ProtobufReader.findFirst(block, 4)?.asNumber() ?? 4;
      const offset = ProtobufReader.findFirst(block, 6)?.asNumber() ?? 0;
      const length = ProtobufReader.findFirst(block, 7)?.asNumber() ?? 0;
      const explicit = ProtobufReader.findFirst(block, 8)?.asBytes() ?? null;
      // Preserve server order, including any explicit control requests.
      if (method !== 3 && method !== 4) throw new Error('Unsupported cloud HTTP method');
      if (explicit === null) {
        if (offset !== next || length > size - next) throw new Error('Invalid cloud block range');
        next += length;
      }
      blocks.push({
        url: transfer.url, headers: transfer.headers, method: method,
        offset: offset, length: length, explicitBody: explicit
      });
    }
    if (blocks.length === 0 || next !== size) throw new Error('Incomplete cloud upload plan');
    return blocks;
  }

  static requireCommitted(bytes: Uint8Array): void {
    const fields = new ProtobufReader(bytes).readAllFields();
    if (ProtobufReader.findFirst(fields, 1)?.asBool() !== true) {
      throw new Error('Steam did not confirm file commit');
    }
  }
}
