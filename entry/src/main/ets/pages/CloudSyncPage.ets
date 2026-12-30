// Visual Steam Cloud (UFS) Bi-Directional Sync & Conflict Resolution Page

import { promptAction, router } from '@kit.ArkUI';
import { FileUtils } from '../common/FileUtils';
import {
  CloudConflict,
  CloudFileMeta,
  CloudSyncPlan,
  CloudSyncResult,
  LocalSaveSnapshot,
  SteamGame
} from '../model/SteamModels';
import { SteamAuthService } from '../steam/SteamAuthService';
import { SteamCloudSyncService } from '../steam/SteamCloudSyncService';
import { CloudConflictDialog } from '../components/CloudConflictDialog';

interface CloudSyncParams {
  gameJson?: string;
}

@Entry
@Component
struct CloudSyncPage {
  @State game: SteamGame | null = null;
  @State plan: CloudSyncPlan | null = null;
  @State conflicts: CloudConflict[] = [];
  @State lastResult: CloudSyncResult | null = null;
  @State loading: boolean = false;
  @State statusText: string = '点击下方按钮扫描手机沙盒与 Steam Cloud 存档差异';

  aboutToAppear(): void {
    const params = router.getParams() as CloudSyncParams | undefined;
    if (params !== undefined && params.gameJson !== undefined) {
      this.game = JSON.parse(params.gameJson) as SteamGame;
      this.scanDiff();
    }
  }

  private async scanDiff(): Promise<void> {
    if (this.game === null) {
      return;
    }
    this.plan = null;
    this.conflicts = [];
    let session = SteamAuthService.getInstance().getSession();
    if (session === null) {
      session = await SteamAuthService.getInstance().createDemoSession();
    }
    this.loading = true;
    this.statusText = '正在对比本地 SHA-1 与 Steam Cloud (ICloudService) 清单...';
    try {
      const plan = await SteamCloudSyncService.getInstance().planSync(
        session,
        this.game.appId,
        this.game.ufsRules
      );
      this.plan = plan;
      this.conflicts = plan.conflicts.slice();
      this.statusText =
        `扫描完成：待下载 ${plan.toDownload.length} 个 · 待上传 ${plan.toUpload.length} 个 · ` +
        `冲突 ${plan.conflicts.length} 个 · 已一致 ${plan.upToDateCount} 个`;
    } catch (err) {
      this.statusText = `扫描失败：${String(err)}`;
    } finally {
      this.loading = false;
    }
  }

  private resolveConflictAt(index: number, resolution: string): void {
    const updated = this.conflicts.slice();
    if (index >= 0 && index < updated.length) {
      updated[index].resolution = resolution;
      this.conflicts = updated;
    }
  }

  private async executeSync(): Promise<void> {
    if (this.game === null || this.plan === null) {
      return;
    }
    const unresolved = this.conflicts.filter((c: CloudConflict) => c.resolution === 'unresolved');
    if (unresolved.length > 0) {
      promptAction.showToast({ message: `请先处理剩余的 ${unresolved.length} 个存档冲突` });
      return;
    }
    const session = SteamAuthService.getInstance().getSession();
    if (session === null) {
      return;
    }
    this.loading = true;
    this.statusText = '正在备份本地安全快照并执行双向同步...';
    try {
      const res = await SteamCloudSyncService.getInstance().executeSyncPlan(session, this.plan, this.conflicts);
      this.lastResult = res;
      this.statusText =
        `同步完成：↓下载 ${res.downloadedCount} · ↑上传 ${res.uploadedCount}` +
        (res.errors.length > 0 ? ` · 异常 ${res.errors.length}` : '（全部成功）');
      promptAction.showToast({ message: res.errors.length > 0 ? '部分存档同步失败，请查看详情' : '存档同步完成' });
      await this.scanDiff();
    } catch (err) {
      this.plan = null;
      this.conflicts = [];
      this.statusText = `同步执行失败：${String(err)}`;
    } finally {
      this.loading = false;
    }
  }

  build() {
    Column({ space: 12 }) {
      Row() {
        Button('← 返回')
          .height(34)
          .fontSize(12)
          .backgroundColor('#1E2338')
          .fontColor('#FFFFFF')
          .onClick(() => router.back())
        Column({ space: 2 }) {
          Text('Steam Cloud (UFS) 存档同步')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          Text(`${this.game?.zhName ?? ''} (AppID ${this.game?.appId ?? 0})`)
            .fontSize(11)
            .fontColor('#9AA3C2')
        }
        .margin({ left: 12 })
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')

      // Status & Controls
      Column({ space: 10 }) {
        Text(this.statusText)
          .fontSize(12)
          .fontColor('#DCE3FF')
          .width('100%')

        Row({ space: 10 }) {
          Button(this.loading ? '扫描中...' : '🔄 重新扫描差异')
            .layoutWeight(1)
            .height(38)
            .fontSize(13)
            .backgroundColor('#273152')
            .enabled(!this.loading)
            .onClick(() => this.scanDiff())

          Button(this.loading ? '同步中...' : '☁ 执行双向同步')
            .layoutWeight(1)
            .height(38)
            .fontSize(13)
            .backgroundColor('#23A872')
            .enabled(!this.loading && this.plan !== null)
            .onClick(() => this.executeSync())
        }
        .width('100%')
      }
      .width('100%')
      .padding(14)
      .backgroundColor('#181C2B')
      .borderRadius(14)

      Scroll() {
        Column({ space: 12 }) {
          if (this.lastResult !== null && this.lastResult.errors.length > 0) {
            Text(`上次同步有 ${this.lastResult.errors.length} 个文件失败\n${this.lastResult.errors[0]}`)
              .width('100%')
              .fontSize(12)
              .fontColor('#FF907D')
          }
          // Conflict Cards
          if (this.conflicts.length > 0) {
            ForEach(this.conflicts, (c: CloudConflict, idx: number) => {
              CloudConflictDialog({
                conflict: c,
                onResolve: (res: string) => this.resolveConflictAt(idx, res)
              })
            }, (c: CloudConflict, idx: number) => `${c.cloudFilename}_${c.resolution}_${idx}`)
          }

          // Pending Downloads
          if (this.plan !== null && this.plan.toDownload.length > 0) {
            Column({ space: 6 }) {
              Text(`↓ 将从 Steam Cloud 下载 (${this.plan.toDownload.length})`)
                .fontSize(13)
                .fontWeight(FontWeight.Bold)
                .fontColor('#7CA6FF')
              ForEach(this.plan.toDownload, (rf: CloudFileMeta) => {
                Text(`• ${rf.filename} (${FileUtils.formatBytes(rf.size)}) · SHA1 ${rf.sha1Hex.substring(0, 8)}`)
                  .fontSize(11)
                  .fontColor('#C4CBE3')
              }, (rf: CloudFileMeta) => rf.filename)
            }
            .width('100%')
            .padding(12)
            .backgroundColor('#181C2B')
            .borderRadius(12)
            .alignItems(HorizontalAlign.Start)
          }

          // Pending Uploads
          if (this.plan !== null && this.plan.toUpload.length > 0) {
            Column({ space: 6 }) {
              Text(`↑ 将从鸿蒙手机上传 (${this.plan.toUpload.length})`)
                .fontSize(13)
                .fontWeight(FontWeight.Bold)
                .fontColor('#2EE59D')
              ForEach(this.plan.toUpload, (lf: LocalSaveSnapshot) => {
                Text(`• ${lf.cloudFilename} (${FileUtils.formatBytes(lf.size)}) · SHA1 ${lf.sha1Hex.substring(0, 8)}`)
                  .fontSize(11)
                  .fontColor('#C4CBE3')
              }, (lf: LocalSaveSnapshot) => lf.cloudFilename)
            }
            .width('100%')
            .padding(12)
            .backgroundColor('#181C2B')
            .borderRadius(12)
            .alignItems(HorizontalAlign.Start)
          }

          // Safety Backup Snapshot Confirmation
          if (this.lastResult !== null && this.lastResult.backupSnapshotDir.length > 0) {
            Column({ space: 4 }) {
              Text('🛡 已创建本地防丢档安全快照')
                .fontSize(13)
                .fontWeight(FontWeight.Bold)
                .fontColor('#2EE59D')
              Text(this.lastResult.backupSnapshotDir)
                .fontSize(10)
                .fontColor('#9AA3C2')
            }
            .width('100%')
            .padding(12)
            .backgroundColor('#13241F')
            .borderRadius(12)
            .alignItems(HorizontalAlign.Start)
          }
        }
      }
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .padding(16)
    .backgroundColor('#0F111A')
  }
}
