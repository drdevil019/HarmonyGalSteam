// Steam Connection Manager (CM) WebSocket Client for HarmonyOS NEXT
// Handles live CM discovery, WebSocket connection, ClientLogon, Heartbeat, PICSProductInfo, and Depot Decryption Keys

import { http, webSocket } from '@kit.NetworkKit';
import { SteamEMsg, SteamEndpoints } from '../common/Constants';
import { Logger } from '../common/Logger';
import { ProtobufReader } from '../common/ProtobufCodec';
import { SteamSession } from '../model/SteamModels';
import {
  DecodedCmPacket,
  ParsedDepotKeyResponse,
  ParsedPicsAppInfo,
  SteamCmFramer,
  SteamProtoHeader
} from './SteamCmFramer';
import galEngine from 'libgalengine.so';

interface CmServerEndpoint {
  endpoint: string;
  type: string;
  dc: string;
  load: number;
}

interface CmDirectoryPayload {
  serverlist?: CmServerEndpoint[];
}

interface CmDirectoryResponse {
  response?: CmDirectoryPayload;
}

interface PendingJob {
  resolve: (packet: DecodedCmPacket) => void;
  reject: (err: Error) => void;
  timerId: number;
}

export class SteamCmClient {
  private static instance: SteamCmClient | null = null;
  private ws: webSocket.WebSocket | null = null;
  private connected: boolean = false;
  private loggedOn: boolean = false;
  private clientSessionId: number = 0;
  private steamId: bigint = 0n;
  private jobCounter: bigint = 1n;
  private pendingJobs: Map<string, PendingJob> = new Map<string, PendingJob>();
  private heartbeatTimer: number = -1;

  static getInstance(): SteamCmClient {
    if (SteamCmClient.instance === null) {
      SteamCmClient.instance = new SteamCmClient();
    }
    return SteamCmClient.instance;
  }

  isLoggedOn(): boolean {
    return this.connected && this.loggedOn;
  }

  private nextJobId(): bigint {
    this.jobCounter += 1n;
    return this.jobCounter;
  }

  async discoverCmEndpoints(): Promise<string[]> {
    const req = http.createHttp();
    try {
      const resp = await req.request(SteamEndpoints.CM_LIST_CONNECT, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 10000,
        readTimeout: 10000
      });
      const parsed: CmDirectoryResponse = JSON.parse(resp.result as string) as CmDirectoryResponse;
      const list = parsed.response?.serverlist ?? [];
      const urls: string[] = [];
      for (let i = 0; i < list.length; i++) {
        if (list[i].type === 'websockets' && list[i].endpoint.length > 0) {
          urls.push(`wss://${list[i].endpoint}/cmsocket/`);
        }
      }
      return urls.length > 0 ? urls : ['wss://cmp1-hkg1.steamserver.net:443/cmsocket/'];
    } catch (err) {
      Logger.warn('SteamCM', `CM discovery fallback: ${String(err)}`);
      return ['wss://cmp1-hkg1.steamserver.net:443/cmsocket/'];
    } finally {
      req.destroy();
    }
  }

  async connectAndLogon(session: SteamSession): Promise<boolean> {
    if (session.isDemoMode) {
      Logger.info('SteamCM', 'Demo mode active - skipping live CM socket');
      return true;
    }
    if (this.isLoggedOn()) {
      return true;
    }

    const endpoints = await this.discoverCmEndpoints();
    const targetUrl = endpoints[0];
    this.steamId = BigInt(session.steamId64);
    this.ws = webSocket.createWebSocket();

    return new Promise<boolean>((resolve, reject) => {
      if (this.ws === null) {
        reject(new Error('Failed to create HarmonyOS WebSocket'));
        return;
      }

      this.ws.on('open', () => {
        this.connected = true;
        Logger.info('SteamCM', `Connected to Steam CM ${targetUrl}`);
        this.sendClientLogon(session)
          .then((ok: boolean) => resolve(ok))
          .catch((e: Error) => reject(e));
      });

      this.ws.on('message', (_err, value: string | ArrayBuffer) => {
        if (value instanceof ArrayBuffer) {
          this.handleIncomingFrame(new Uint8Array(value));
        }
      });

      this.ws.on('close', () => {
        this.connected = false;
        this.loggedOn = false;
        this.stopHeartbeat();
        Logger.warn('SteamCM', 'Steam CM socket closed');
      });

      this.ws.on('error', (err) => {
        Logger.error('SteamCM', `WebSocket error: ${JSON.stringify(err)}`);
        if (!this.loggedOn) {
          reject(new Error(`Steam CM error: ${JSON.stringify(err)}`));
        }
      });

      this.ws.connect(targetUrl).catch((err: Error) => {
        reject(err);
      });
    });
  }

  private async sendClientLogon(session: SteamSession): Promise<boolean> {
    const jobId = this.nextJobId();
    const body = SteamCmFramer.buildClientLogonBody(
      session.accountName,
      session.refreshToken,
      'HarmonyGalSteam'
    );
    const header: SteamProtoHeader = {
      steamId: this.steamId,
      clientSessionId: 0,
      jobIdSource: jobId,
      jobIdTarget: 0n,
      targetJobName: '',
      eresult: 0
    };
    const resp = await this.sendAndWait(SteamEMsg.CLIENT_LOGON, header, body, 15000);
    if (resp.emsg === SteamEMsg.CLIENT_LOGON_RESPONSE) {
      const fields = new ProtobufReader(resp.body).readAllFields();
      const eresult = ProtobufReader.findFirst(fields, 1)?.asNumber() ?? 2;
      const hbSec = ProtobufReader.findFirst(fields, 2)?.asNumber() ?? 30;
      if (eresult === 1) {
        this.loggedOn = true;
        this.clientSessionId = resp.header.clientSessionId;
        this.startHeartbeat(Math.max(15, hbSec));
        Logger.info('SteamCM', `CM Logon OK, sessionId=${this.clientSessionId}, heartbeat=${hbSec}s`);
        return true;
      }
      throw new Error(`Steam CM Logon failed with EResult=${eresult}`);
    }
    return false;
  }

  private startHeartbeat(intervalSeconds: number): void {
    this.stopHeartbeat();
    this.heartbeatTimer = setInterval(() => {
      if (!this.connected || this.ws === null) {
        return;
      }
      const header: SteamProtoHeader = {
        steamId: this.steamId,
        clientSessionId: this.clientSessionId,
        jobIdSource: 0n,
        jobIdTarget: 0n,
        targetJobName: '',
        eresult: 0
      };
      const packet = SteamCmFramer.encodeProtoPacket(SteamEMsg.CLIENT_HEARTBEAT, header, new Uint8Array(0));
      this.ws.send(packet.buffer.slice(packet.byteOffset, packet.byteOffset + packet.byteLength)).catch(() => {});
    }, intervalSeconds * 1000);
  }

  private stopHeartbeat(): void {
    if (this.heartbeatTimer >= 0) {
      clearInterval(this.heartbeatTimer);
      this.heartbeatTimer = -1;
    }
  }

  private handleIncomingFrame(rawBytes: Uint8Array): void {
    try {
      const decoded = SteamCmFramer.decodeProtoPacket(rawBytes);
      if (decoded.emsg === SteamEMsg.MULTI) {
        this.handleMultiPacket(decoded.body);
        return;
      }
      if (decoded.header.clientSessionId !== 0) {
        this.clientSessionId = decoded.header.clientSessionId;
      }

      // Resolve pending RPC job by jobIdTarget or by LogOnResponse
      const targetKey = decoded.header.jobIdTarget.toString();
      const job = this.pendingJobs.get(targetKey);
      if (job !== undefined) {
        clearTimeout(job.timerId);
        this.pendingJobs.delete(targetKey);
        job.resolve(decoded);
        return;
      }

      if (decoded.emsg === SteamEMsg.CLIENT_LOGON_RESPONSE) {
        const entries = Array.from(this.pendingJobs.entries());
        for (let i = 0; i < entries.length; i++) {
          clearTimeout(entries[i][1].timerId);
          this.pendingJobs.delete(entries[i][0]);
          entries[i][1].resolve(decoded);
          break;
        }
      }
    } catch (err) {
      Logger.error('SteamCM', `Frame parse error: ${String(err)}`);
    }
  }

  private handleMultiPacket(multiBody: Uint8Array): void {
    const fields = new ProtobufReader(multiBody).readAllFields();
    const sizeUnzipped = ProtobufReader.findFirst(fields, 1)?.asNumber() ?? 0;
    const payload = ProtobufReader.findFirst(fields, 2)?.asBytes() ?? new Uint8Array(0);
    let rawStream = payload;
    if (sizeUnzipped > 0) {
      // Native C++ zlib gzip inflate via libgalengine.so
      const inflated = galEngine.decompressZlib(payload.buffer.slice(payload.byteOffset, payload.byteOffset + payload.byteLength));
      rawStream = new Uint8Array(inflated);
    }
    const subPackets = SteamCmFramer.splitMultiSubPackets(rawStream);
    for (let i = 0; i < subPackets.length; i++) {
      this.handleIncomingFrame(subPackets[i]);
    }
  }

  private sendAndWait(
    emsg: number,
    header: SteamProtoHeader,
    body: Uint8Array,
    timeoutMs: number = 15000
  ): Promise<DecodedCmPacket> {
    return new Promise<DecodedCmPacket>((resolve, reject) => {
      if (this.ws === null || !this.connected) {
        reject(new Error('Steam CM WebSocket not connected'));
        return;
      }
      const key = header.jobIdSource.toString();
      const timerId = setTimeout(() => {
        this.pendingJobs.delete(key);
        reject(new Error(`Steam CM request EMsg=${emsg} timed out after ${timeoutMs}ms`));
      }, timeoutMs);

      this.pendingJobs.set(key, { resolve: resolve, reject: reject, timerId: timerId });
      const packet = SteamCmFramer.encodeProtoPacket(emsg, header, body);
      this.ws.send(packet.buffer.slice(packet.byteOffset, packet.byteOffset + packet.byteLength)).catch((err: Error) => {
        clearTimeout(timerId);
        this.pendingJobs.delete(key);
        reject(err);
      });
    });
  }

  async requestAppInfo(appIds: number[]): Promise<ParsedPicsAppInfo[]> {
    const jobId = this.nextJobId();
    const body = SteamCmFramer.buildPicsAppInfoRequestBody(appIds);
    const header: SteamProtoHeader = {
      steamId: this.steamId,
      clientSessionId: this.clientSessionId,
      jobIdSource: jobId,
      jobIdTarget: 0n,
      targetJobName: '',
      eresult: 0
    };
    const resp = await this.sendAndWait(SteamEMsg.CLIENT_PICS_PRODUCT_INFO_REQUEST, header, body, 20000);
    return SteamCmFramer.parsePicsAppInfoResponse(resp.body);
  }

  async requestDepotDecryptionKey(depotId: number, appId: number): Promise<ParsedDepotKeyResponse> {
    const jobId = this.nextJobId();
    const body = SteamCmFramer.buildGetDepotKeyBody(depotId, appId);
    const header: SteamProtoHeader = {
      steamId: this.steamId,
      clientSessionId: this.clientSessionId,
      jobIdSource: jobId,
      jobIdTarget: 0n,
      targetJobName: '',
      eresult: 0
    };
    const resp = await this.sendAndWait(SteamEMsg.CLIENT_GET_DEPOT_DECRYPTION_KEY, header, body, 15000);
    return SteamCmFramer.parseGetDepotKeyResponse(resp.body);
  }

  disconnect(): void {
    this.stopHeartbeat();
    if (this.ws !== null) {
      this.ws.close().catch(() => {});
      this.ws = null;
    }
    this.connected = false;
    this.loggedOn = false;
  }
}
