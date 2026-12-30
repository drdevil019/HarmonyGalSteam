import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { picker } from '@kit.CoreFileKit';
import { FileUtils } from '../common/FileUtils';
import { TIDE_SHA, TIDE_URL, WebBook, WebPackages } from '../runtime/WebPackages';

@Entry
@Component
struct OfflinePage {
  @State books: WebBook[] = [];
  @State status: string = '安装后可断网游玩。只使用可信作者提供的完整网页发行包。';
  @State address: string = '';
  @State busy: boolean = false;
  private base: string = '';

  aboutToAppear(): void {
    this.base = (getContext(this) as common.UIAbilityContext).filesDir+'/webgames';
    this.books = WebPackages.catalog(this.base);
  }

  private play(book: WebBook): void {
    router.pushUrl({url:'pages/WebPlayerPage',params:{packageId:book.digest}});
  }

  private async install(kind: string): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    try {
      let source = kind==='tide' ? TIDE_URL : this.address.trim();
      if (kind==='file') {
        const choose = new picker.DocumentViewPicker(getContext(this) as common.UIAbilityContext);
        const opts = new picker.DocumentSelectOptions();
        opts.maxSelectNumber = 1;
        const files = await choose.select(opts);
        if (!files.length) return;
        source = files[0];
      }
      this.status = '正在获取游戏包…';
      const name = source.split('?')[0].split('/').pop() || '';
      let book: WebBook;
      if (kind==='tide') {
        book = await WebPackages.installTide(this.base,(s:string)=>{this.status=s;});
      } else {
        book = await WebPackages.install(this.base,source,kind!=='file',name.replace(/\.zip$/i,''),'',
          (s: string) => { this.status=s; });
      }
      this.books = WebPackages.catalog(this.base);
      this.status = '已安装《'+book.title+'》，点击下方“游玩”';
      this.address = '';
    } catch (err) {
      this.status = '未安装 · '+(err as Error).message;
    } finally { this.busy=false; }
  }

  build() {
    Column({space:12}) {
      Row({space:16}) {
        Button('返回').onClick(()=>router.back())
        Text('离线游戏库').fontSize(22).fontColor('#FFF3D8')
      }.width('100%')
      Column({space:9}) {
        Text('潮汐末班车').fontSize(21).fontColor('#FFD9AD')
        Text('在白岬站最后一个夜晚，解开广播台的密码。四个结局，自动保存。').fontColor('#E6DFF5').fontSize(14)
        Button('下载原创完整版').enabled(!this.busy).onClick(()=>this.install('tide'))
      }.padding(14).backgroundColor('#262A4B').borderRadius(14).width('100%')
      TextInput({text:this.address,placeholder:'作者 HTTPS ZIP 直链（限 1 GiB）'})
        .onChange((s:string)=>{this.address=s;})
      Row({space:12}) {
        Button('从链接下载').enabled(!this.busy && this.address.length>0).onClick(()=>this.install('url'))
        Button('导入 ZIP').enabled(!this.busy).onClick(()=>this.install('file'))
      }
      Text(this.status).fontColor('#A2E0DE').fontSize(14)
      List({space:8}) {
        ForEach(this.books,(book:WebBook)=>{
          ListItem() {
            Row({space:12}) {
              Text(book.title+' · '+FileUtils.formatBytes(book.size)).fontColor('#FFFFFF').layoutWeight(1)
              Button('游玩').onClick(()=>this.play(book))
            }.width('100%').padding(12).backgroundColor('#191F34').borderRadius(10)
          }
        },(book:WebBook)=>book.digest)
      }.layoutWeight(1).width('100%')
    }.width('100%').height('100%').padding(18).backgroundColor('#101525')
  }
}
