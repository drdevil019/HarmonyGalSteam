import { FileUtils } from '../common/FileUtils';
import { SteamGame } from '../model/SteamModels';

@Component
export struct GameCard {
  @Prop game: SteamGame;
  onCardClick: (game: SteamGame) => void = () => {};

  private engineBadgeColor(): string {
    switch (this.game.engineType) {
      case 'kirikiri':
        return '#FF6B9E';
      case 'renpy':
        return '#48BFE3';
      case 'web_html5':
      case 'tyrano':
      case 'rpgmaker':
        return '#2EE59D';
      case 'onscripter':
        return '#FFB703';
      case 'siglus':
      case 'unity':
        return '#9D7BFF';
      default:
        return '#6C7596';
    }
  }

  private engineDisplayName(): string {
    switch (this.game.engineType) {
      case 'kirikiri':
        return 'Kirikiri';
      case 'renpy':
        return "Ren'Py";
      case 'web_html5':
        return 'ArkWeb VN';
      case 'tyrano':
        return 'Tyrano';
      case 'rpgmaker':
        return 'RPGM';
      case 'onscripter':
        return 'ONScripter';
      case 'siglus':
        return 'Siglus';
      case 'unity':
        return 'Unity';
      default:
        return 'Steam';
    }
  }

  private cloudBadgeText(): string {
    if (this.game.cloudSyncStatus === 'synced') return '☁ 已同步';
    if (this.game.cloudSyncStatus === 'failed') return '同步失败';
    if (this.game.cloudSyncStatus === 'conflict') return '⚠ 存档冲突';
    if (this.game.cloudSyncStatus === 'pending_upload') return '↑ 待上传';
    if (this.game.cloudSyncStatus === 'pending_download') return '↓ 云端可拉取';
    return '☁ Steam Cloud';
  }

  build() {
    Row({ space: 12 }) {
      // Cover thumbnail with graceful dark gradient fallback
      Stack({ alignContent: Alignment.TopStart }) {
        if (this.game.headerImageUrl.length > 0) {
          Image(this.game.headerImageUrl)
            .width(116)
            .height(68)
            .borderRadius(10)
            .objectFit(ImageFit.Cover)
            .backgroundColor('#232842')
        } else {
          Column() {
            Text(this.game.zhName.substring(0, 2))
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
          }
          .width(116)
          .height(68)
          .borderRadius(10)
          .justifyContent(FlexAlign.Center)
          .linearGradient({
            angle: 135,
            colors: [['#7C5CFF', 0.0], ['#FF6B9E', 1.0]]
          })
        }

        Text(this.engineDisplayName())
          .fontSize(10)
          .fontWeight(FontWeight.Medium)
          .fontColor('#0F111A')
          .backgroundColor(this.engineBadgeColor())
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .borderRadius(6)
          .margin({ left: 6, top: 6 })
      }
      .width(116)
      .height(68)

      Column({ space: 4 }) {
        Text(this.game.zhName)
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor('#F5F7FF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Text(`${this.game.developer} · AppID ${this.game.appId}`)
          .fontSize(11)
          .fontColor('#9AA3C2')
          .maxLines(1)

        Row({ space: 8 }) {
          Text(this.game.installedOnPhone
            ? `已下载 (${FileUtils.formatBytes(this.game.installedSizeBytes)})`
            : '未下载到手机')
            .fontSize(11)
            .fontColor(this.game.installedOnPhone ? '#2EE59D' : '#8A93B2')

          if (this.game.cloudEnabled) {
            Text(this.cloudBadgeText())
              .fontSize(11)
              .fontColor(this.game.cloudSyncStatus === 'conflict' ? '#FF5E7E' : '#7CA6FF')
          }
        }

        Text(`累计游玩 ${(this.game.playtimeMinutes / 60).toFixed(1)} 小时`)
          .fontSize(11)
          .fontColor('#6E7796')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Text(this.game.installedOnPhone ? '▶' : '⬇')
        .fontSize(16)
        .fontColor(this.game.installedOnPhone ? '#2EE59D' : '#7C5CFF')
        .padding(8)
    }
    .width('100%')
    .padding(12)
    .backgroundColor('#181C2B')
    .borderRadius(14)
    .border({ width: 1, color: '#272D45' })
    .onClick(() => this.onCardClick(this.game))
  }
}
