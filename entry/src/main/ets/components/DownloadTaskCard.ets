import { FileUtils } from '../common/FileUtils';
import { DownloadTask } from '../model/SteamModels';

@Component
export struct DownloadTaskCard {
  @Prop task: DownloadTask;
  onPauseClick: (taskId: string) => void = () => {};

  private progressPercent(): number {
    if (this.task.totalBytes <= 0) {
      return this.task.status === 'completed' ? 100 : 0;
    }
    return Math.min(100, Math.round((this.task.downloadedBytes / this.task.totalBytes) * 100));
  }

  private statusLabel(): string {
    switch (this.task.status) {
      case 'fetching_manifest':
        return '正在拉取 Steam Depot 清单与密钥...';
      case 'downloading':
        return `下载解密中 · ${FileUtils.formatBytes(this.task.speedBytesPerSec)}/s`;
      case 'verifying':
        return '正在校验 SHA-1 完整性...';
      case 'paused':
        return '已暂停（支持断点续传）';
      case 'completed':
        return '已下载至鸿蒙沙盒，可立即游玩';
      case 'failed':
        return `下载异常：${this.task.errorMessage}`;
      default:
        return '等待队列中';
    }
  }

  build() {
    Column({ space: 8 }) {
      Row() {
        Column({ space: 2 }) {
          Text(this.task.gameName)
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          Text(`AppID ${this.task.appId} · Depot ${this.task.depotId || '-'}`)
            .fontSize(11)
            .fontColor('#8A93B2')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.task.status === 'downloading') {
          Button('暂停')
            .fontSize(12)
            .height(28)
            .backgroundColor('#2C334E')
            .fontColor('#FFFFFF')
            .onClick(() => this.onPauseClick(this.task.taskId))
        } else {
          Text(`${this.progressPercent()}%`)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.task.status === 'completed' ? '#2EE59D' : '#7C5CFF')
        }
      }
      .width('100%')

      Progress({ value: this.progressPercent(), total: 100, type: ProgressType.Linear })
        .width('100%')
        .height(6)
        .color(this.task.status === 'completed' ? '#2EE59D' : '#7C5CFF')
        .backgroundColor('#272D45')

      Row() {
        Text(this.statusLabel())
          .fontSize(12)
          .fontColor(this.task.status === 'failed' ? '#FF5E7E' : '#B5BDD9')
          .layoutWeight(1)
        Text(`${FileUtils.formatBytes(this.task.downloadedBytes)} / ${FileUtils.formatBytes(this.task.totalBytes)}`)
          .fontSize(11)
          .fontColor('#8A93B2')
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .backgroundColor('#181C2B')
    .borderRadius(14)
    .border({ width: 1, color: '#272D45' })
  }
}
