// HarmonyOS NEXT Steam Authentication Service (IAuthenticationService Protobuf over HTTPS)
// Supports: Steam Guard QR Code Login, Credentials + RSA PKCS#1 v1.5 + Steam Guard 2FA, JWT Refresh, Preferences persistence

import { http } from '@kit.NetworkKit';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { SteamEndpoints } from '../common/Constants';
import { Logger } from '../common/Logger';
import { Base64Codec, HexCodec, ProtobufReader, ProtobufWriter, Utf8Codec } from '../common/ProtobufCodec';
import { SteamCredentialChallenge, SteamQrChallenge, SteamSession } from '../model/SteamModels';

interface SteamJwtPayload {
  sub?: string;
  exp?: number;
  iss?: string;
}

export interface SteamAuthPollOutcome {
  status: string; // 'pending' | 'rotated' | 'authenticated'
  session: SteamSession | null;
  newClientId: string;
  newChallengeUrl: string;
}

const PREF_NAME: string = 'harmony_gal_steam_auth';
const SESSION_KEY: string = 'steam_session_json';

export class SteamRsaHelper {
  // Modular exponentiation (base^exp mod mod) in pure BigInt
  static modPow(base: bigint, exponent: bigint, modulus: bigint): bigint {
    if (modulus === 1n) {
      return 0n;
    }
    let result = 1n;
    let b = base % modulus;
    let e = exponent;
    while (e > 0n) {
      if ((e & 1n) === 1n) {
        result = (result * b) % modulus;
      }
      e >>= 1n;
      b = (b * b) % modulus;
    }
    return result;
  }

  // PKCS#1 v1.5 RSA encryption returning Base64 string expected by Steam BeginAuthSessionViaCredentials
  static encryptPassword(password: string, modHex: string, expHex: string): string {
    const modBytes = HexCodec.decode(modHex);
    const keyLen = modBytes.length;
    const msgBytes = Utf8Codec.encode(password);
    if (msgBytes.length > keyLen - 11) {
      throw new Error('Password exceeds RSA key block size');
    }
    const psLen = keyLen - msgBytes.length - 3;
    const block = new Uint8Array(keyLen);
    block[0] = 0x00;
    block[1] = 0x02;
    for (let i = 0; i < psLen; i++) {
      // Non-zero pseudo-random padding bytes (0x01..0xFF)
      const r = Math.floor(Math.random() * 255) + 1;
      block[2 + i] = r & 0xFF;
    }
    block[2 + psLen] = 0x00;
    block.set(msgBytes, 3 + psLen);

    const m = BigInt('0x' + HexCodec.encode(block));
    const n = BigInt('0x' + modHex.trim());
    const e = BigInt('0x' + expHex.trim());
    const c = SteamRsaHelper.modPow(m, e, n);

    let cipherHex = c.toString(16);
    if (cipherHex.length % 2 === 1) {
      cipherHex = '0' + cipherHex;
    }
    while (cipherHex.length < keyLen * 2) {
      cipherHex = '00' + cipherHex;
    }
    return Base64Codec.encode(HexCodec.decode(cipherHex));
  }

  static extractSteamIdFromJwt(jwtToken: string): string {
    const parts = jwtToken.split('.');
    if (parts.length < 2) {
      return '';
    }
    try {
      const payloadBytes = Base64Codec.decode(parts[1]);
      const payloadText = Utf8Codec.decode(payloadBytes);
      const parsed: SteamJwtPayload = JSON.parse(payloadText) as SteamJwtPayload;
      return parsed.sub !== undefined ? parsed.sub : '';
    } catch (_e) {
      return '';
    }
  }

  static extractJwtExp(jwtToken: string): number {
    const parts = jwtToken.split('.');
    if (parts.length < 2) {
      return 0;
    }
    try {
      const payloadBytes = Base64Codec.decode(parts[1]);
      const payloadText = Utf8Codec.decode(payloadBytes);
      const parsed: SteamJwtPayload = JSON.parse(payloadText) as SteamJwtPayload;
      return parsed.exp !== undefined ? parsed.exp : 0;
    } catch (_e) {
      return 0;
    }
  }
}

export class SteamAuthService {
  private static instance: SteamAuthService | null = null;
  private context: common.UIAbilityContext | null = null;
  private currentSession: SteamSession | null = null;

  static getInstance(): SteamAuthService {
    if (SteamAuthService.instance === null) {
      SteamAuthService.instance = new SteamAuthService();
    }
    return SteamAuthService.instance;
  }

  async init(context: common.UIAbilityContext): Promise<SteamSession | null> {
    this.context = context;
    try {
      const pref = await preferences.getPreferences(context, PREF_NAME);
      const raw = await pref.get(SESSION_KEY, '') as string;
      if (raw.length > 0) {
        this.currentSession = JSON.parse(raw) as SteamSession;
        Logger.info('SteamAuth', `Restored session for ${this.currentSession.accountName} (${this.currentSession.steamId64})`);
      }
    } catch (err) {
      Logger.warn('SteamAuth', `Failed restoring preferences: ${String(err)}`);
    }
    return this.currentSession;
  }

  getSession(): SteamSession | null {
    return this.currentSession;
  }

  async saveSession(session: SteamSession): Promise<void> {
    this.currentSession = session;
    if (this.context !== null) {
      const pref = await preferences.getPreferences(this.context, PREF_NAME);
      await pref.put(SESSION_KEY, JSON.stringify(session));
      await pref.flush();
    }
  }

  async logout(): Promise<void> {
    this.currentSession = null;
    if (this.context !== null) {
      const pref = await preferences.getPreferences(this.context, PREF_NAME);
      await pref.delete(SESSION_KEY);
      await pref.flush();
    }
    Logger.info('SteamAuth', 'User logged out and cleared local session tokens');
  }

  // Build CAuthentication_DeviceDetails message
  private buildDeviceDetails(): ProtobufWriter {
    const dev = new ProtobufWriter();
    dev.writeString(1, 'HarmonyGalSteam (HarmonyOS NEXT)');
    dev.writeUint32(2, 1); // EAuthTokenPlatformType: SteamClient
    dev.writeInt32(3, 20); // os_type
    dev.writeUint32(4, 1); // gaming_device_type
    return dev;
  }

  private mapSteamEResult(code: number): string {
    switch (code) {
      case 5: return '账号或密码错误 (EResult=5)';
      case 15: return '权限不足或未购买此游戏 (EResult=15)';
      case 18: return 'Steam 账号不存在 (EResult=18)';
      case 63: return '需要输入邮箱 Steam Guard 验证码 (EResult=63)';
      case 65: return '验证码错误，请重新输入 (EResult=65)';
      case 84: return '请求过于频繁，请等待 1 分钟后再试 (EResult=84)';
      case 85: return '需要手机令牌验证码 (EResult=85)';
      case 88: return '登录会话或二维码已过期，请刷新重试 (EResult=88)';
      default: return `Steam 服务器返回 EResult=${code}`;
    }
  }

  private extractHeaderEResult(headerObj: Object | undefined): number {
    if (headerObj === undefined || headerObj === null) {
      return 1;
    }
    const rec = headerObj as Record<string, string | number | undefined>;
    const raw = rec['x-eresult'] ?? rec['X-eresult'] ?? rec['X-EResult'];
    if (raw === undefined) {
      return 1;
    }
    const n = parseInt(String(raw), 10);
    return isNaN(n) ? 1 : n;
  }

  private async postProtobuf(url: string, payload: Uint8Array, isGet: boolean = false): Promise<Uint8Array> {
    const req = http.createHttp();
    try {
      const b64 = encodeURIComponent(Base64Codec.encode(payload));
      const fullUrl = isGet ? `${url}?input_protobuf_encoded=${b64}` : url;
      const response = await req.request(fullUrl, {
        method: isGet ? http.RequestMethod.GET : http.RequestMethod.POST,
        header: {
          'Content-Type': 'application/x-www-form-urlencoded',
          'Accept': 'application/octet-stream',
          'User-Agent': SteamEndpoints.CDN_USER_AGENT
        },
        extraData: isGet ? undefined : `input_protobuf_encoded=${b64}`,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 15000,
        readTimeout: 20000
      });
      if (response.responseCode < 200 || response.responseCode >= 300) {
        throw new Error(`Steam Auth HTTP ${response.responseCode}`);
      }
      const eresult = this.extractHeaderEResult(response.header);
      if (eresult !== 1 && eresult !== 20 && eresult !== 0) {
        throw new Error(this.mapSteamEResult(eresult));
      }
      return new Uint8Array(response.result as ArrayBuffer);
    } finally {
      req.destroy();
    }
  }

  // Step 1 (QR Flow): BeginAuthSessionViaQR
  async beginQrLogin(): Promise<SteamQrChallenge> {
    const reqWriter = new ProtobufWriter();
    reqWriter.writeString(1, 'HarmonyGalSteam (HarmonyOS NEXT)');
    reqWriter.writeUint32(2, 1); // SteamClient platform
    reqWriter.writeMessage(3, this.buildDeviceDetails());
    reqWriter.writeString(4, 'Client');

    const respBytes = await this.postProtobuf(SteamEndpoints.AUTH_BEGIN_QR, reqWriter.finish(), false);
    const fields = new ProtobufReader(respBytes).readAllFields();

    // CAuthentication_BeginAuthSessionViaQR_Response:
    // 1 = client_id (uint64), 2 = challenge_url (string), 3 = request_id (bytes), 4 = interval (float)
    const clientIdField = ProtobufReader.findFirst(fields, 1);
    const urlField = ProtobufReader.findFirst(fields, 2);
    const reqIdField = ProtobufReader.findFirst(fields, 3);
    const intervalField = ProtobufReader.findFirst(fields, 4);

    if (clientIdField === null || reqIdField === null || urlField === null) {
      throw new Error('Steam BeginAuthSessionViaQR returned incomplete fields');
    }

    const rawInterval = intervalField !== null ? Math.round(intervalField.asFloat()) : 5;
    const challenge: SteamQrChallenge = {
      clientId: clientIdField.asBigInt().toString(),
      requestIdBase64: Base64Codec.encode(reqIdField.asBytes()),
      challengeUrl: urlField.asString(),
      intervalSeconds: rawInterval >= 3 && rawInterval <= 30 ? rawInterval : 5
    };
    Logger.info('SteamAuth', `Started QR login session clientId=${challenge.clientId}`);
    return challenge;
  }

  // Step 1 (Password Flow): GetPasswordRSAPublicKey -> BeginAuthSessionViaCredentials
  async beginCredentialsLogin(username: string, password: string): Promise<SteamCredentialChallenge> {
    // 1. Fetch RSA Public Key
    const rsaReq = new ProtobufWriter();
    rsaReq.writeString(1, username);
    const rsaRespBytes = await this.postProtobuf(SteamEndpoints.AUTH_GET_RSA_KEY, rsaReq.finish(), true);
    const rsaFields = new ProtobufReader(rsaRespBytes).readAllFields();
    const modField = ProtobufReader.findFirst(rsaFields, 1);
    const expField = ProtobufReader.findFirst(rsaFields, 2);
    const tsField = ProtobufReader.findFirst(rsaFields, 3);
    if (modField === null || expField === null || tsField === null) {
      throw new Error('Failed to fetch Steam RSA public key');
    }

    // 2. RSA PKCS#1 v1.5 Encrypt password
    const encryptedPassword = SteamRsaHelper.encryptPassword(
      password,
      modField.asString(),
      expField.asString()
    );

    // 3. Submit BeginAuthSessionViaCredentials
    const credReq = new ProtobufWriter();
    credReq.writeString(1, 'HarmonyGalSteam (HarmonyOS NEXT)');
    credReq.writeString(2, username);
    credReq.writeString(3, encryptedPassword);
    credReq.writeUint64(4, tsField.asBigInt());
    credReq.writeUint32(6, 1); // EAuthTokenPlatformType = SteamClient
    credReq.writeUint32(7, 1); // ESessionPersistence = Persistent
    credReq.writeString(8, 'Client');
    credReq.writeMessage(9, this.buildDeviceDetails());

    const credRespBytes = await this.postProtobuf(SteamEndpoints.AUTH_BEGIN_CREDENTIALS, credReq.finish(), false);
    const respFields = new ProtobufReader(credRespBytes).readAllFields();

    const clientId = ProtobufReader.findFirst(respFields, 1)?.asBigInt().toString() ?? '';
    const reqIdBytes = ProtobufReader.findFirst(respFields, 2)?.asBytes() ?? new Uint8Array(0);
    const steamId = ProtobufReader.findFirst(respFields, 5)?.asBigInt().toString() ?? '';
    const confirmations = ProtobufReader.findAll(respFields, 4);

    let guardType = 0;
    let guardMessage = '';
    for (let i = 0; i < confirmations.length; i++) {
      const cf = new ProtobufReader(confirmations[i].asBytes()).readAllFields();
      const ct = ProtobufReader.findFirst(cf, 1)?.asNumber() ?? 0;
      const cm = ProtobufReader.findFirst(cf, 2)?.asString() ?? '';
      if (ct === 3 || ct === 2 || ct === 4) {
        guardType = ct;
        guardMessage = cm;
        break;
      }
    }

    if (clientId.length === 0) {
      throw new Error('Steam rejected credentials or returned empty client_id');
    }

    return {
      clientId: clientId,
      requestIdBase64: Base64Codec.encode(reqIdBytes),
      steamId64: steamId,
      requiresGuardCode: guardType === 2 || guardType === 3,
      guardType: guardType,
      guardMessage: guardMessage
    };
  }

  // Submit Steam Guard 2FA Email / Mobile Authenticator Code
  async submitSteamGuardCode(
    clientId: string,
    steamId64: string,
    code: string,
    codeType: number
  ): Promise<void> {
    const w = new ProtobufWriter();
    w.writeUint64(1, BigInt(clientId));
    w.writeFixed64(2, BigInt(steamId64));
    w.writeString(3, code.trim().toUpperCase());
    w.writeUint32(4, codeType); // 2=EmailCode, 3=DeviceCode
    await this.postProtobuf(SteamEndpoints.AUTH_UPDATE_GUARD, w.finish(), false);
    Logger.info('SteamAuth', `Submitted Steam Guard code (type=${codeType})`);
  }

  // Poll Auth Session Status with QR rotation support
  async pollAuthStatusDetailed(clientId: string, requestIdBase64: string): Promise<SteamAuthPollOutcome> {
    const w = new ProtobufWriter();
    w.writeUint64(1, BigInt(clientId));
    w.writeBytes(2, Base64Codec.decode(requestIdBase64));

    const respBytes = await this.postProtobuf(SteamEndpoints.AUTH_POLL_STATUS, w.finish(), false);
    const fields = new ProtobufReader(respBytes).readAllFields();

    const newClientIdField = ProtobufReader.findFirst(fields, 1);
    const newChallengeUrl = ProtobufReader.findFirst(fields, 2)?.asString() ?? '';
    const refreshToken = ProtobufReader.findFirst(fields, 3)?.asString() ?? '';
    const accessToken = ProtobufReader.findFirst(fields, 4)?.asString() ?? '';
    const accountName = ProtobufReader.findFirst(fields, 6)?.asString() ?? '';

    if (refreshToken.length > 0) {
      const steamId64 = SteamRsaHelper.extractSteamIdFromJwt(refreshToken);
      const session: SteamSession = {
        steamId64: steamId64,
        accountName: accountName,
        personaName: accountName,
        avatarUrl: '',
        refreshToken: refreshToken,
        accessToken: accessToken.length > 0 ? accessToken : refreshToken,
        webApiKey: '',
        loggedInAt: Date.now(),
        isDemoMode: false
      };
      await this.saveSession(session);
      Logger.info('SteamAuth', `Steam login confirmed for ${accountName} (SteamID=${steamId64})`);
      return {
        status: 'authenticated',
        session: session,
        newClientId: '',
        newChallengeUrl: ''
      };
    }

    if (newChallengeUrl.length > 0) {
      const rotatedClientId = newClientIdField !== null ? newClientIdField.asBigInt().toString() : clientId;
      Logger.info('SteamAuth', `QR challenge rotated -> clientId=${rotatedClientId}`);
      return {
        status: 'rotated',
        session: null,
        newClientId: rotatedClientId,
        newChallengeUrl: newChallengeUrl
      };
    }

    return {
      status: 'pending',
      session: null,
      newClientId: '',
      newChallengeUrl: ''
    };
  }

  // Poll Auth Session Status until user confirms QR or Guard
  async pollAuthStatus(clientId: string, requestIdBase64: string): Promise<SteamSession | null> {
    const outcome = await this.pollAuthStatusDetailed(clientId, requestIdBase64);
    return outcome.session;
  }

  // Ensure access_token is valid (auto-refresh if expiring within 2 minutes)
  async ensureValidAccessToken(session: SteamSession): Promise<string> {
    if (session.isDemoMode) {
      return session.accessToken;
    }
    if (this.currentSession===null || session.steamId64!==this.currentSession.steamId64) throw new Error('Steam 账号已变更');
    const exp = SteamRsaHelper.extractJwtExp(session.accessToken);
    const nowSec = Math.floor(Date.now() / 1000);
    if (exp > 0 && exp - nowSec < 120) {
      Logger.info('SteamAuth', 'Access token near expiry, refreshing via GenerateAccessTokenForApp');
      return this.refreshAccessToken();
    }
    return session.accessToken;
  }

  // Refresh short-lived access_token from persistent refresh_token
  async refreshAccessToken(): Promise<string> {
    if (this.currentSession === null) {
      throw new Error('Not signed in');
    }
    if (this.currentSession.isDemoMode) {
      return this.currentSession.accessToken;
    }
    const owner=this.currentSession;
    const w = new ProtobufWriter();
    w.writeString(1, this.currentSession.refreshToken);
    w.writeFixed64(2, BigInt(this.currentSession.steamId64));
    w.writeUint32(3, 0);

    const respBytes = await this.postProtobuf(SteamEndpoints.AUTH_GENERATE_TOKEN, w.finish(), false);
    const fields = new ProtobufReader(respBytes).readAllFields();
    if (owner!==this.currentSession) throw new Error('刷新期间账号已变更');
    const newAccess = ProtobufReader.findFirst(fields, 1)?.asString() ?? '';
    const newRefresh = ProtobufReader.findFirst(fields, 2)?.asString() ?? '';
    if (newAccess.length > 0) {
      this.currentSession.accessToken = newAccess;
    }
    if (newRefresh.length > 0) {
      this.currentSession.refreshToken = newRefresh;
    }
    if (newAccess.length > 0 || newRefresh.length > 0) {
      await this.saveSession(this.currentSession);
    }
    return this.currentSession.accessToken;
  }

  // Enter instant local sandbox mode with built-in playable Kirikiri & WebGAL demos + simulated cloud sync
  async createDemoSession(): Promise<SteamSession> {
    const demo: SteamSession = {
      steamId64: '76561198000000001',
      accountName: 'harmony_gal_demo',
      personaName: '鸿蒙Gal体验账号 (离线沙盒)',
      avatarUrl: '',
      refreshToken: 'demo_refresh_token',
      accessToken: 'demo_access_token',
      webApiKey: '',
      loggedInAt: Date.now(),
      isDemoMode: true
    };
    await this.saveSession(demo);
    return demo;
  }
}
