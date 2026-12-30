import { promptAction, router } from '@kit.ArkUI';
import { AppStorageKeys } from '../common/Constants';
import { Logger } from '../common/Logger';
import { SteamCredentialChallenge, SteamQrChallenge } from '../model/SteamModels';
import { SteamAuthService } from '../steam/SteamAuthService';

@Entry
@Component
struct LoginPage {
  @State loginMode: string = 'qr'; // 'qr' | 'password'
  @State qrChallenge: SteamQrChallenge | null = null;
  @State statusMessage: string = '点击下方按钮生成 Steam Guard 登录二维码';
  @State loading: boolean = false;

  @State username: string = '';
  @State password: string = '';
  @State guardCode: string = '';
  @State credChallenge: SteamCredentialChallenge | null = null;

  private pollTimer: number = -1;

  aboutToDisappear(): void {
    this.stopPolling();
  }

  private stopPolling(): void {
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private async startQrFlow(): Promise<void> {
    this.stopPolling();
    this.loading = true;
    this.statusMessage = '正在向 Steam IAuthenticationService 请求扫码会话...';
    try {
      const challenge = await SteamAuthService.getInstance().beginQrLogin();
      this.qrChallenge = challenge;
      this.statusMessage = '请使用手机 Steam App 扫码或在其他设备确认登录（每 5 秒自动轮询）';
      this.startPolling(challenge.clientId, challenge.requestIdBase64, challenge.intervalSeconds);
    } catch (err) {
      Logger.error('LoginPage', `QR begin error: ${String(err)}`);
      this.statusMessage = `获取二维码失败：${String(err)}（请检查网络环境或切换代理/体验沙盒）`;
    } finally {
      this.loading = false;
    }
  }

  private startPolling(clientId: string, requestIdBase64: string, intervalSec: number): void {
    this.stopPolling();
    let activeClientId = clientId;
    this.pollTimer = setInterval(async () => {
      try {
        const outcome = await SteamAuthService.getInstance().pollAuthStatusDetailed(activeClientId, requestIdBase64);
        if (outcome.status === 'authenticated' && outcome.session !== null) {
          this.stopPolling();
          AppStorage.setOrCreate(AppStorageKeys.SESSION, outcome.session);
          promptAction.showToast({ message: `Steam 登录成功：${outcome.session.accountName}` });
          router.back();
        } else if (outcome.status === 'rotated' && outcome.newChallengeUrl.length > 0) {
          activeClientId = outcome.newClientId;
          if (this.qrChallenge !== null) {
            this.qrChallenge = {
              clientId: activeClientId,
              requestIdBase64: requestIdBase64,
              challengeUrl: outcome.newChallengeUrl,
              intervalSeconds: this.qrChallenge.intervalSeconds
            };
            this.statusMessage = '二维码已自动刷新，请使用手机 Steam App 扫码确认';
          }
        }
      } catch (err) {
        Logger.warn('LoginPage', `Poll warning: ${String(err)}`);
      }
    }, Math.max(3, intervalSec) * 1000);
  }

  private async submitCredentials(): Promise<void> {
    if (this.username.trim().length === 0 || this.password.length === 0) {
      promptAction.showToast({ message: '请输入 Steam 账号与密码' });
      return;
    }
    this.loading = true;
    this.statusMessage = '正在使用 RSA PKCS#1 v1.5 加密密码并提交登录...';
    try {
      const challenge = await SteamAuthService.getInstance().beginCredentialsLogin(
        this.username.trim(),
        this.password
      );
      this.credChallenge = challenge;
      if (challenge.requiresGuardCode) {
        this.statusMessage = `需要 Steam Guard 验证码（类型 ${challenge.guardType}）${challenge.guardMessage}`;
      } else {
        this.statusMessage = '请在 Steam 手机令牌中点击批准，等待确认中...';
        this.startPolling(challenge.clientId, challenge.requestIdBase64, 4);
      }
    } catch (err) {
      this.statusMessage = `登录失败：${String(err)}`;
    } finally {
      this.loading = false;
    }
  }

  private async submitGuard(): Promise<void> {
    if (this.credChallenge === null || this.guardCode.trim().length === 0) {
      return;
    }
    this.loading = true;
    try {
      await SteamAuthService.getInstance().submitSteamGuardCode(
        this.credChallenge.clientId,
        this.credChallenge.steamId64,
        this.guardCode.trim(),
        this.credChallenge.guardType
      );
      this.statusMessage = '令牌已提交，正在换取 Refresh Token...';
      this.startPolling(this.credChallenge.clientId, this.credChallenge.requestIdBase64, 3);
    } catch (err) {
      this.statusMessage = `令牌验证失败：${String(err)}`;
    } finally {
      this.loading = false;
    }
  }

  private async enterDemoMode(): Promise<void> {
    const demo = await SteamAuthService.getInstance().createDemoSession();
    AppStorage.setOrCreate(AppStorageKeys.SESSION, demo);
    promptAction.showToast({ message: '已进入离线体验沙盒（内置双引擎可游玩测试篇）' });
    router.back();
  }

  build() {
    Column({ space: 16 }) {
      Row() {
        Button('← 返回')
          .height(34)
          .fontSize(12)
          .backgroundColor('#1E2338')
          .fontColor('#FFFFFF')
          .onClick(() => router.back())
        Text('绑定 Steam 账号')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
          .margin({ left: 12 })
      }
      .width('100%')

      // Mode Switcher
      Row({ space: 10 }) {
        Button('Steam Guard 扫码登录')
          .layoutWeight(1)
          .height(38)
          .fontSize(13)
          .backgroundColor(this.loginMode === 'qr' ? '#7C5CFF' : '#181C2B')
          .onClick(() => {
            this.loginMode = 'qr';
          })
        Button('账号密码 + 令牌')
          .layoutWeight(1)
          .height(38)
          .fontSize(13)
          .backgroundColor(this.loginMode === 'password' ? '#7C5CFF' : '#181C2B')
          .onClick(() => {
            this.loginMode = 'password';
            this.stopPolling();
          })
      }
      .width('100%')

      if (this.loginMode === 'qr') {
        Column({ space: 14 }) {
          if (this.qrChallenge !== null) {
            Column() {
              QRCode(this.qrChallenge.challengeUrl)
                .width(210)
                .height(210)
                .color('#0F111A')
                .backgroundColor('#FFFFFF')
                .padding(10)
                .borderRadius(12)
            }
          } else {
            Column() {
              Text('📱')
                .fontSize(48)
              Text('安全无密 · 直连 Steam Protobuf')
                .fontSize(12)
                .fontColor('#B8C0DC')
                .margin({ top: 8 })
                .maxLines(1)
            }
            .width(240)
            .height(210)
            .justifyContent(FlexAlign.Center)
            .backgroundColor('#131624')
            .borderRadius(12)
          }

          Text(this.statusMessage)
            .fontSize(12)
            .fontColor('#B8C0DC')
            .textAlign(TextAlign.Center)

          Button(this.loading ? '请求中...' : (this.qrChallenge !== null ? '刷新二维码' : '生成 Steam 登录二维码'))
            .width('100%')
            .height(42)
            .backgroundColor('#7C5CFF')
            .borderRadius(10)
            .onClick(() => this.startQrFlow())
        }
        .width('100%')
        .padding(18)
        .backgroundColor('#181C2B')
        .borderRadius(16)
        .alignItems(HorizontalAlign.Center)
      } else {
        Column({ space: 12 }) {
          TextInput({ placeholder: 'Steam 用户名（非昵称）', text: this.username })
            .height(42)
            .backgroundColor('#111421')
            .fontColor('#FFFFFF')
            .placeholderColor('#8A93B2')
            .borderRadius(10)
            .onChange((v: string) => {
              this.username = v;
            })

          TextInput({ placeholder: 'Steam 密码（本地 RSA 加密传输）', text: this.password })
            .type(InputType.Password)
            .height(42)
            .backgroundColor('#111421')
            .fontColor('#FFFFFF')
            .placeholderColor('#8A93B2')
            .borderRadius(10)
            .onChange((v: string) => {
              this.password = v;
            })

          Button(this.loading ? '认证中...' : '登录 Steam')
            .width('100%')
            .height(42)
            .backgroundColor('#7C5CFF')
            .borderRadius(10)
            .onClick(() => this.submitCredentials())

          if (this.credChallenge !== null && this.credChallenge.requiresGuardCode) {
            TextInput({ placeholder: '输入 5 位 Steam Guard 验证码', text: this.guardCode })
              .height(42)
              .backgroundColor('#111421')
              .fontColor('#FFFFFF')
              .placeholderColor('#8A93B2')
              .borderRadius(10)
              .onChange((v: string) => {
                this.guardCode = v;
              })
            Button('提交 Steam Guard 验证码')
              .width('100%')
              .height(40)
              .backgroundColor('#23A872')
              .borderRadius(10)
              .onClick(() => this.submitGuard())
          }

          Text(this.statusMessage)
            .fontSize(12)
            .fontColor('#B8C0DC')
        }
        .width('100%')
        .padding(18)
        .backgroundColor('#181C2B')
        .borderRadius(16)
      }

      Blank()

      Button('跳过登录 · 进入离线沙盒体验（内置可游玩测试篇）')
        .width('100%')
        .height(42)
        .backgroundColor('#222842')
        .fontColor('#2EE59D')
        .borderRadius(10)
        .onClick(() => this.enterDemoMode())
    }
    .width('100%')
    .height('100%')
    .padding(16)
    .backgroundColor('#0F111A')
  }
}
