// Steam Connection Manager (CM) WebSocket Binary Packet Framer & Protobuf Builders
// Strictly compliant with Valve CM framing: [EMsg | 0x80000000 (u32LE)][HeaderLen (u32LE)][CMsgProtoBufHeader][Body]

import { SteamEMsg } from '../common/Constants';
import { ProtobufReader, ProtobufWriter, Utf8Codec } from '../common/ProtobufCodec';

export interface SteamProtoHeader {
  steamId: bigint;
  clientSessionId: number;
  jobIdSource: bigint;
  jobIdTarget: bigint;
  targetJobName: string;
  eresult: number;
}

export interface DecodedCmPacket {
  emsg: number;
  isProtobuf: boolean;
  header: SteamProtoHeader;
  body: Uint8Array;
}

export interface ParsedDepotKeyResponse {
  eresult: number;
  depotId: number;
  depotKey: Uint8Array;
}

export interface ParsedPicsAppInfo {
  appId: number;
  changeNumber: number;
  missingToken: boolean;
  vdfText: string;
}

export interface ParsedPicsAccessToken {
  appId: number;
  accessToken: bigint;
}

export interface ParsedOwnedGame {
  appId: number;
  name: string;
  playtimeForever: number;
  lastPlayedTimestamp: number;
}

export class SteamCmFramer {
  static writeUint32LE(target: Uint8Array, offset: number, value: number): void {
    const u = value >>> 0;
    target[offset] = u & 0xFF;
    target[offset + 1] = (u >>> 8) & 0xFF;
    target[offset + 2] = (u >>> 16) & 0xFF;
    target[offset + 3] = (u >>> 24) & 0xFF;
  }

  static readUint32LE(data: Uint8Array, offset: number): number {
    return (
      (data[offset]) |
      (data[offset + 1] << 8) |
      (data[offset + 2] << 16) |
      (data[offset + 3] << 24)
    ) >>> 0;
  }

  static encodeProtoHeader(header: SteamProtoHeader): Uint8Array {
    const writer = new ProtobufWriter();
    if (header.steamId !== 0n) {
      writer.writeFixed64(1, header.steamId);
    }
    if (header.clientSessionId !== 0) {
      writer.writeInt32(2, header.clientSessionId);
    }
    if (header.jobIdSource !== 0n) {
      writer.writeFixed64(10, header.jobIdSource);
    }
    if (header.jobIdTarget !== 0n) {
      writer.writeFixed64(11, header.jobIdTarget);
    }
    if (header.targetJobName.length > 0) {
      writer.writeString(12, header.targetJobName);
    }
    if (header.eresult !== 0) {
      writer.writeInt32(13, header.eresult);
    }
    return writer.finish();
  }

  static decodeProtoHeader(bytes: Uint8Array): SteamProtoHeader {
    const header: SteamProtoHeader = {
      steamId: 0n,
      clientSessionId: 0,
      jobIdSource: 0n,
      jobIdTarget: 0n,
      targetJobName: '',
      eresult: 0
    };
    if (bytes.length === 0) {
      return header;
    }
    const fields = new ProtobufReader(bytes).readAllFields();
    for (let i = 0; i < fields.length; i++) {
      const f = fields[i];
      if (f.fieldNumber === 1) {
        header.steamId = f.asBigInt();
      } else if (f.fieldNumber === 2) {
        header.clientSessionId = f.asInt32();
      } else if (f.fieldNumber === 10) {
        header.jobIdSource = f.asBigInt();
      } else if (f.fieldNumber === 11) {
        header.jobIdTarget = f.asBigInt();
      } else if (f.fieldNumber === 12) {
        header.targetJobName = f.asString();
      } else if (f.fieldNumber === 13) {
        header.eresult = f.asInt32();
      }
    }
    return header;
  }

  static encodeProtoPacket(emsg: number, header: SteamProtoHeader, body: Uint8Array): Uint8Array {
    const headerBytes = SteamCmFramer.encodeProtoHeader(header);
    const totalLen = 8 + headerBytes.length + body.length;
    const packet = new Uint8Array(totalLen);
    SteamCmFramer.writeUint32LE(packet, 0, (emsg | SteamEMsg.PROTO_MASK) >>> 0);
    SteamCmFramer.writeUint32LE(packet, 4, headerBytes.length);
    packet.set(headerBytes, 8);
    packet.set(body, 8 + headerBytes.length);
    return packet;
  }

  static decodeProtoPacket(packet: Uint8Array): DecodedCmPacket {
    if (packet.length < 8) {
      throw new Error(`CM packet too short: ${packet.length} bytes`);
    }
    const rawEMsg = SteamCmFramer.readUint32LE(packet, 0);
    const isProtobuf = (rawEMsg & SteamEMsg.PROTO_MASK) !== 0;
    const emsg = (rawEMsg & (~SteamEMsg.PROTO_MASK)) >>> 0;
    const headerLen = SteamCmFramer.readUint32LE(packet, 4);
    if (!isProtobuf) {
      return {
        emsg: emsg,
        isProtobuf: false,
        header: {
          steamId: 0n,
          clientSessionId: 0,
          jobIdSource: 0n,
          jobIdTarget: 0n,
          targetJobName: '',
          eresult: 0
        },
        body: packet.slice(4)
      };
    }
    if (8 + headerLen > packet.length) {
      throw new Error(`Invalid CM header length ${headerLen} for packet of ${packet.length} bytes`);
    }
    const headerBytes = packet.slice(8, 8 + headerLen);
    const bodyBytes = packet.slice(8 + headerLen);
    return {
      emsg: emsg,
      isProtobuf: true,
      header: SteamCmFramer.decodeProtoHeader(headerBytes),
      body: bodyBytes
    };
  }

  // Split raw (already unzipped) CMsgMulti payload into individual sub-packets
  static splitMultiSubPackets(uncompressedMultiBody: Uint8Array): Uint8Array[] {
    const packets: Uint8Array[] = [];
    let offset = 0;
    while (offset + 4 <= uncompressedMultiBody.length) {
      const subLen = SteamCmFramer.readUint32LE(uncompressedMultiBody, offset);
      offset += 4;
      if (subLen === 0 || offset + subLen > uncompressedMultiBody.length) {
        break;
      }
      packets.push(uncompressedMultiBody.slice(offset, offset + subLen));
      offset += subLen;
    }
    return packets;
  }

  // CMsgClientLogon (EMsg 5514) verified against Valve steammessages_clientserver_login.proto
  static buildClientLogonBody(accountName: string, refreshToken: string, machineName: string): Uint8Array {
    const w = new ProtobufWriter();
    w.writeUint32(1, 65580);          // protocol_version = 1
    w.writeUint32(5, 1771);           // client_package_version = 5
    w.writeString(6, 'schinese');     // client_language = 6
    w.writeUint32(7, 16);             // client_os_type = 7 (Windows 10 compatible for Galgame depots)
    w.writeBool(8, true);             // should_remember_password = 8
    w.writeString(50, accountName);   // account_name = 50
    w.writeString(96, machineName);   // machine_name = 96
    w.writeBool(102, true);           // supports_rate_limit_response = 102
    w.writeString(108, refreshToken); // access_token = 108 (JWT refresh_token)
    return w.finish();
  }

  // CMsgClientPICSAccessTokenRequest (EMsg 8905)
  static buildPicsAccessTokenRequestBody(appIds: number[]): Uint8Array {
    const w = new ProtobufWriter();
    for (let i = 0; i < appIds.length; i++) {
      w.writeUint32(2, appIds[i]); // repeated uint32 appids = 2
    }
    return w.finish();
  }

  // CMsgClientPICSAccessTokenResponse (EMsg 8906)
  static parsePicsAccessTokenResponse(body: Uint8Array): ParsedPicsAccessToken[] {
    const tokens: ParsedPicsAccessToken[] = [];
    const fields = new ProtobufReader(body).readAllFields();
    const appTokenFields = ProtobufReader.findAll(fields, 3); // repeated AppToken app_access_tokens = 3
    for (let i = 0; i < appTokenFields.length; i++) {
      const sub = new ProtobufReader(appTokenFields[i].asBytes()).readAllFields();
      const appIdField = ProtobufReader.findFirst(sub, 1);
      const tokenField = ProtobufReader.findFirst(sub, 2);
      if (appIdField !== null && tokenField !== null) {
        tokens.push({
          appId: appIdField.asNumber(),
          accessToken: tokenField.asBigInt()
        });
      }
    }
    return tokens;
  }

  // CMsgClientPICSProductInfoRequest (EMsg 8903)
  static buildPicsAppInfoRequestBody(appIds: number[], accessToken: bigint = 0n): Uint8Array {
    const w = new ProtobufWriter();
    for (let i = 0; i < appIds.length; i++) {
      const appMsg = new ProtobufWriter();
      appMsg.writeUint32(1, appIds[i]);
      if (accessToken !== 0n) {
        appMsg.writeUint64(2, accessToken);
      }
      w.writeMessage(2, appMsg); // repeated AppInfo apps = 2
    }
    w.writeBool(3, false); // meta_data_only = false
    w.writeBool(6, true);  // single_response = true (prevent split multi-packet PICS responses)
    return w.finish();
  }

  // CMsgClientPICSProductInfoResponse (EMsg 8904)
  // AppInfo: 1=appid, 2=change_number, 3=missing_token, 4=sha, 5=buffer, 6=only_public, 7=size
  static parsePicsAppInfoResponse(body: Uint8Array): ParsedPicsAppInfo[] {
    const results: ParsedPicsAppInfo[] = [];
    const fields = new ProtobufReader(body).readAllFields();
    const appFields = ProtobufReader.findAll(fields, 1); // repeated AppInfo apps = 1
    for (let i = 0; i < appFields.length; i++) {
      const subFields = new ProtobufReader(appFields[i].asBytes()).readAllFields();
      const appIdField = ProtobufReader.findFirst(subFields, 1);
      const changeField = ProtobufReader.findFirst(subFields, 2);
      const missingField = ProtobufReader.findFirst(subFields, 3);
      const bufferField = ProtobufReader.findFirst(subFields, 5);
      if (appIdField !== null) {
        let vdfText = '';
        if (bufferField !== null) {
          const raw = bufferField.asBytes();
          // Valve appends a trailing NUL byte to PICS text VDF buffers
          const trimmedLen = raw.length > 0 && raw[raw.length - 1] === 0 ? raw.length - 1 : raw.length;
          vdfText = Utf8Codec.decode(raw.slice(0, trimmedLen));
        }
        results.push({
          appId: appIdField.asNumber(),
          changeNumber: changeField !== null ? changeField.asNumber() : 0,
          missingToken: missingField !== null ? missingField.asBool() : false,
          vdfText: vdfText
        });
      }
    }
    return results;
  }

  // CContentServerDirectory_GetManifestRequestCode_Request (via ServiceMethod ContentServerDirectory.GetManifestRequestCode#1)
  static buildManifestRequestCodeBody(
    appId: number,
    depotId: number,
    manifestGid: string,
    appBranch: string = 'public'
  ): Uint8Array {
    const w = new ProtobufWriter();
    w.writeUint32(1, appId);
    w.writeUint32(2, depotId);
    w.writeUint64(3, BigInt(manifestGid));
    w.writeString(4, appBranch);
    return w.finish();
  }

  // CContentServerDirectory_GetManifestRequestCode_Response
  static parseManifestRequestCodeResponse(body: Uint8Array): string {
    const fields = new ProtobufReader(body).readAllFields();
    const codeField = ProtobufReader.findFirst(fields, 1);
    return codeField !== null ? codeField.asBigInt().toString() : '0';
  }

  // CPlayer_GetOwnedGames_Request (via ServiceMethod Player.GetOwnedGames#1)
  static buildGetOwnedGamesBody(steamId64: string): Uint8Array {
    const w = new ProtobufWriter();
    w.writeUint64(1, BigInt(steamId64));
    w.writeBool(2, true);       // include_appinfo
    w.writeBool(3, true);       // include_played_free_games
    w.writeBool(5, true);       // include_free_sub
    w.writeString(7, 'schinese');
    return w.finish();
  }

  // CPlayer_GetOwnedGames_Response: 1=game_count, 2=repeated Game(1=appid, 2=name, 4=playtime_forever, 11=rtime_last_played)
  static parseGetOwnedGamesResponse(body: Uint8Array): ParsedOwnedGame[] {
    const games: ParsedOwnedGame[] = [];
    const fields = new ProtobufReader(body).readAllFields();
    const gameFields = ProtobufReader.findAll(fields, 2);
    for (let i = 0; i < gameFields.length; i++) {
      const gf = new ProtobufReader(gameFields[i].asBytes()).readAllFields();
      const appIdField = ProtobufReader.findFirst(gf, 1);
      if (appIdField === null) {
        continue;
      }
      games.push({
        appId: appIdField.asNumber(),
        name: ProtobufReader.findFirst(gf, 2)?.asString() ?? `Steam App ${appIdField.asNumber()}`,
        playtimeForever: ProtobufReader.findFirst(gf, 4)?.asNumber() ?? 0,
        lastPlayedTimestamp: ProtobufReader.findFirst(gf, 11)?.asNumber() ?? 0
      });
    }
    return games;
  }

  // CMsgClientGetDepotDecryptionKey (EMsg 5438)
  static buildGetDepotKeyBody(depotId: number, appId: number): Uint8Array {
    const w = new ProtobufWriter();
    w.writeUint32(1, depotId);
    w.writeUint32(2, appId);
    return w.finish();
  }

  // CMsgClientGetDepotDecryptionKeyResponse (EMsg 5439)
  static parseGetDepotKeyResponse(body: Uint8Array): ParsedDepotKeyResponse {
    const fields = new ProtobufReader(body).readAllFields();
    const eresultField = ProtobufReader.findFirst(fields, 1);
    const depotIdField = ProtobufReader.findFirst(fields, 2);
    const keyField = ProtobufReader.findFirst(fields, 3);
    return {
      eresult: eresultField !== null ? eresultField.asInt32() : 2,
      depotId: depotIdField !== null ? depotIdField.asNumber() : 0,
      depotKey: keyField !== null ? keyField.asBytes() : new Uint8Array(0)
    };
  }
}
