import { HomeCard } from '../feed/HomeSnapshot';
import { tr } from '../i18n/UiLanguage';
import { ColorMetrics, LengthMetrics } from '@kit.ArkUI';

const INK = $r('app.color.page_text');
const MUTED = $r('app.color.page_secondary');
const SURFACE = '#FFFFFF';
const LIGHT = $r('app.color.page_raised');
export const TV_HOME_FIRST_CARD = 'qtube-tv-home-first-card';

export class HomeCardDataSource implements IDataSource {
  private items: HomeCard[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): HomeCard {
    return this.items[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const pos = this.listeners.indexOf(listener);
    if (pos >= 0) {
      this.listeners.splice(pos, 1);
    }
  }

  replaceAll(next: HomeCard[]): void {
    this.items = next.slice();
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }
}

@Component
export struct VideoCardView {
  @Prop card: HomeCard = { id: '', title: '', author: '', avatar: '', stats: '', image: '', duration: '', shorts: false };
  @Prop aspect: number = 16 / 9;
  @Prop firstTvCard: boolean = false;
  @Prop compactShort: boolean = false;
  @StorageProp('qtubeUiLocale') locale: string = 'zh-Hans';
  @StorageProp('qtubeColorMode') colorMode: string = 'system';
  onOpen: () => void = () => {};

  build() {
    if (this.compactShort) {
      Stack({ alignContent: Alignment.BottomStart }) {
        Image(this.card.image).width('100%').height('100%').objectFit(ImageFit.Cover)
          .sourceSize({ width: 360, height: 600 })
          .draggable(false)
        Column()
          .width('100%')
          .height('48%')
          .linearGradient({
            angle: 180,
            colors: [['#00000000', 0.0], ['#52000000', 0.45], ['#CC000000', 1.0]]
          })
          .hitTestBehavior(HitTestMode.None)
        Column({ space: 3 }) {
          Text(this.card.title)
            .width('100%')
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .fontSize(13)
            .lineHeight(18)
            .fontWeight(FontWeight.Medium)
            .fontColor(SURFACE)
            .textShadow({ radius: 3, color: '#80000000', offsetX: 0, offsetY: 1 })
          if (this.card.stats || this.card.author) {
            Text(this.card.stats || this.card.author)
              .width('100%')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .fontSize(11)
              .fontColor('#D9FFFFFF')
          }
        }
        .width('100%')
        .padding({ left: 10, right: 10, bottom: 10, top: 8 })
        .alignItems(HorizontalAlign.Start)
        .hitTestBehavior(HitTestMode.None)
      }
      .width('100%')
      .aspectRatio(this.aspect)
      .backgroundColor(LIGHT)
      .borderRadius(14)
      .clip(true)
      .id(this.firstTvCard ? TV_HOME_FIRST_CARD : '')
      .focusable(true).defaultFocus(this.firstTvCard)
      .focusBox({
        strokeColor: this.colorMode === 'dark'
          ? ColorMetrics.rgba(255, 255, 255, 0.92)
          : ColorMetrics.resourceColor($r('app.color.page_text')),
        strokeWidth: LengthMetrics.vp(3)
      })
      .accessibilityText(this.card.title).onClick(() => this.onOpen(), 12)
    } else {
      Column({ space: 4 }) {
        Stack({ alignContent: Alignment.BottomEnd }) {
          Image(this.card.image).width('100%').height('100%').objectFit(ImageFit.Cover)
            .sourceSize({ width: 320, height: 180 })
            .draggable(false)
          if (this.card.duration || this.card.shorts) {
            Text(tr(this.card.duration, this.locale) || 'Shorts').fontSize(10).fontColor(SURFACE)
              .backgroundColor('#D9212523').borderRadius(4).padding({ left: 5, right: 5, top: 3, bottom: 3 })
              .margin({ right: 5, bottom: 5 })
          }
        }.width('100%').aspectRatio(this.aspect).backgroundColor(LIGHT).borderRadius(10).clip(true)
        Row({ space: 6 }) {
          if (this.card.avatar) {
            Image(this.card.avatar).width(18).height(18).borderRadius(9).objectFit(ImageFit.Cover)
              .sourceSize({ width: 36, height: 36 }).draggable(false)
          }
          Text(this.card.title).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
            .fontSize(14).lineHeight(19)
            .fontWeight(FontWeight.Medium).fontColor(INK)
        }.width('100%').alignItems(VerticalAlign.Top).margin({ top: 2 })
        if (this.card.author) {
          Text(this.card.author).width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .fontSize(12).fontColor(MUTED)
        }
        if (this.card.stats) {
          Text(this.card.stats).width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .fontSize(12).fontColor(MUTED)
        }
      }.width('100%').alignItems(HorizontalAlign.Start)
        .id(this.firstTvCard ? TV_HOME_FIRST_CARD : '')
        .focusable(true).defaultFocus(this.firstTvCard)
        .focusBox({
          strokeColor: this.colorMode === 'dark'
            ? ColorMetrics.rgba(255, 255, 255, 0.92)
            : ColorMetrics.resourceColor($r('app.color.page_text')),
          strokeWidth: LengthMetrics.vp(3)
        })
        .accessibilityText(this.card.title).onClick(() => this.onOpen(), 0)
    }
  }
}

@Builder
export function qtubeVideoCard(card: HomeCard, open: () => void, aspect: number = 16 / 9, _locale: string = '',
  firstTvCard: boolean = false, compactShort: boolean = false) {
  VideoCardView({
    card: card,
    aspect: aspect,
    firstTvCard: firstTvCard,
    compactShort: compactShort,
    onOpen: open
  })
}
