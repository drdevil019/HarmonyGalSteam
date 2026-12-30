import { FileUtils } from '../common/FileUtils';
import { CloudConflict } from '../model/SteamModels';

@Component
export struct CloudConflictDialog {
  @Prop conflict: CloudConflict;
  onResolve: (resolution: string) => void = () => {};

  private formatTime(sec: number): string {
    if (sec <= 0) return '未知时间';
    const d = new Date(sec * 1000);
    return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')} ${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
  }

  build() {
    Column({ space: 12 }) {
      Text('⚠ 检测到 Steam Cloud 存档冲突')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFB703')

      Text(`文件：${this.conflict.cloudFilename}`)
        .fontSize(12)
        .fontColor('#C4CBE3')

      Row({ space: 10 }) {
        Column({ space: 4 }) {
          Text('📱 鸿蒙手机本地')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor('#2EE59D')
          Text(`大小：${FileUtils.formatBytes(this.conflict.localFile.size)}`)
            .fontSize(11)
            .fontColor('#A8B1CE')
          Text(`时间：${this.formatTime(this.conflict.localFile.timestampSec)}`)
            .fontSize(11)
            .fontColor('#A8B1CE')
          Text(`SHA1：${this.conflict.localFile.sha1Hex.substring(0, 10)}`)
            .fontSize(10)
            .fontColor('#747E9E')
        }
        .layoutWeight(1)
        .padding(10)
        .backgroundColor('#131726')
        .borderRadius(10)
        .alignItems(HorizontalAlign.Start)

        Column({ space: 4 }) {
          Text('☁ Steam 云端')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor('#7CA6FF')
          Text(`大小：${FileUtils.formatBytes(this.conflict.remoteFile.size)}`)
            .fontSize(11)
            .fontColor('#A8B1CE')
          Text(`时间：${this.formatTime(this.conflict.remoteFile.timestampSec)}`)
            .fontSize(11)
            .fontColor('#A8B1CE')
          Text(`SHA1：${this.conflict.remoteFile.sha1Hex.substring(0, 10)}`)
            .fontSize(10)
            .fontColor('#747E9E')
        }
        .layoutWeight(1)
        .padding(10)
        .backgroundColor('#131726')
        .borderRadius(10)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')

      Row({ space: 8 }) {
        Button('使用云端')
          .layoutWeight(1)
          .height(34)
          .fontSize(12)
          .backgroundColor('#3C64E6')
          .onClick(() => this.onResolve('use_cloud'))

        Button('上传本地')
          .layoutWeight(1)
          .height(34)
          .fontSize(12)
          .backgroundColor('#23A872')
          .onClick(() => this.onResolve('use_local'))

        Button('双份保留')
          .layoutWeight(1)
          .height(34)
          .fontSize(12)
          .backgroundColor('#7C5CFF')
          .onClick(() => this.onResolve('keep_both'))
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .backgroundColor('#1E2338')
    .borderRadius(14)
    .border({ width: 1, color: '#FFB703' })
  }
}
