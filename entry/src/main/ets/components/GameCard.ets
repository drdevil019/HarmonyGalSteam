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

  private fallbackCoverArt(): Resource {
    const title = (this.game.zhName + ' ' + this.game.name).toLowerCase();
    if (title.includes('千恋') || title.includes('senren') || title.includes('神社')) {
      return $rawfile('vn_assets/bg_shrine_autumn.png');
    }
    if (title.includes('咖啡') || title.includes('cafe') || title.includes('stella') || title.includes('喫茶')) {
      return $rawfile('vn_assets/bg_cafe_interior.png');
    }
    if (title.includes('星') || title.includes('夜') || title.includes('atri') || title.includes('魔女') || title.includes('night')) {
      return $rawfile('vn_assets/bg_starlight_night.png');
    }
    if (title.includes('学') || title.includes('school') || title.includes('clannad') || title.includes('riddle')) {
      return $rawfile('vn_assets/bg_school_morning.png');
    }
    return $rawfile('vn_assets/bg_sakura_evening.png');
  }

  private cloudBadgeText(): string {
    if (this.game.cloudSyncStatus === 'synced') return '☁ 已同步';
    if (this.game.cloudSyncStatus === 'conflict') return '⚠ 存档冲突';
    if (this.game.cloudSyncStatus === 'pending_upload') return '↑ 待上传';
    if (this.game.cloudSyncStatus === 'pending_download') return '↓ 云端可拉取';
    return '☁ Steam Cloud';
  }

  build() {
    Row({ space: 12 }) {
      // Cover thumbnail with crisp built-in anime CG fallback when Steam CDN is unreachable
      Stack({ alignContent: Alignment.TopStart }) {
        Image(this.fallbackCoverArt())
          .width(116)
          .height(68)
          .borderRadius(10)
          .objectFit(ImageFit.Cover)

        if (this.game.headerImageUrl.length > 0) {
          Image(this.game.headerImageUrl)
            .width(116)
            .height(68)
            .borderRadius(10)
            .objectFit(ImageFit.Cover)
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

        Text(`${this.game.developer} · #${this.game.appId}`)
          .fontSize(11)
          .fontColor('#9AA3C2')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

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
