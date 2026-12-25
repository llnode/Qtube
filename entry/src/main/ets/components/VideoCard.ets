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
    const seen = new Set<string>();
    const deduped: HomeCard[] = [];
    for (let i = 0; i < next.length; i++) {
      const card = next[i];
      if (card.id && seen.has(card.id)) {
        continue;
      }
      if (card.id) {
        seen.add(card.id);
      }
      deduped.push(card);
    }
    const prev = this.items;
    this.items = deduped;
    if (prev.length === deduped.length) {
      const changedIndices: number[] = [];
      for (let i = 0; i < deduped.length; i++) {
        const a = prev[i];
        const b = deduped[i];
        if (a.id !== b.id) {
          for (const listener of this.listeners) {
            listener.onDataReloaded();
          }
          return;
        }
        if (a.title !== b.title || a.author !== b.author || a.avatar !== b.avatar ||
          a.stats !== b.stats || a.image !== b.image || a.duration !== b.duration ||
          a.shorts !== b.shorts || a.feedbackToken !== b.feedbackToken ||
          a.dontRecommendToken !== b.dontRecommendToken) {
          changedIndices.push(i);
        }
      }
      if (changedIndices.length === 0) {
        return;
      }
      for (let j = 0; j < changedIndices.length; j++) {
        const idx = changedIndices[j];
        for (const listener of this.listeners) {
          listener.onDataChange(idx);
        }
      }
      return;
    }
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }

  append(extra: HomeCard[]): void {
    if (!extra.length) {
      return;
    }
    const seen = new Set<string>();
    for (let i = 0; i < this.items.length; i++) {
      if (this.items[i].id) {
        seen.add(this.items[i].id);
      }
    }
    const fresh: HomeCard[] = [];
    for (let i = 0; i < extra.length; i++) {
      const card = extra[i];
      if (card.id && seen.has(card.id)) {
        continue;
      }
      if (card.id) {
        seen.add(card.id);
      }
      fresh.push(card);
    }
    if (!fresh.length) {
      return;
    }
    const startIdx = this.items.length;
    for (let i = 0; i < fresh.length; i++) {
      this.items.push(fresh[i]);
    }
    for (let i = 0; i < fresh.length; i++) {
      for (const listener of this.listeners) {
        listener.onDataAdd(startIdx + i);
      }
    }
  }

  removeWhere(predicate: (card: HomeCard) => boolean): boolean {
    let removedAny = false;
    for (let i = this.items.length - 1; i >= 0; i--) {
      if (predicate(this.items[i])) {
        this.items.splice(i, 1);
        removedAny = true;
        for (const listener of this.listeners) {
          listener.onDataDelete(i);
        }
      }
    }
    return removedAny;
  }
}

@Reusable
@Component
export struct VideoCardView {
  @Prop card: HomeCard = { id: '', title: '', author: '', avatar: '', stats: '', image: '', duration: '', shorts: false };
  @Prop aspect: number = 16 / 9;
  @Prop firstTvCard: boolean = false;
  @Prop compactShort: boolean = false;
  @Prop watchProgress: number = 0;
  @Prop canDismiss: boolean = false;
  @StorageProp('qtubeUiLocale') locale: string = 'zh-Hans';
  @StorageProp('qtubeColorMode') colorMode: string = 'system';
  onOpen: () => void = () => {};
  onDismiss: () => void = () => {};
  onMuteChannel: () => void = () => {};

  aboutToReuse(params: Record<string, Object>): void {
    if (params['card'] !== undefined) {
      this.card = params['card'] as HomeCard;
    }
    if (typeof params['aspect'] === 'number') {
      this.aspect = params['aspect'] as number;
    }
    if (typeof params['firstTvCard'] === 'boolean') {
      this.firstTvCard = params['firstTvCard'] as boolean;
    }
    if (typeof params['compactShort'] === 'boolean') {
      this.compactShort = params['compactShort'] as boolean;
    }
    if (typeof params['watchProgress'] === 'number') {
      this.watchProgress = params['watchProgress'] as number;
    }
    if (typeof params['canDismiss'] === 'boolean') {
      this.canDismiss = params['canDismiss'] as boolean;
    }
    if (typeof params['onOpen'] === 'function') {
      this.onOpen = params['onOpen'] as () => void;
    }
    if (typeof params['onDismiss'] === 'function') {
      this.onDismiss = params['onDismiss'] as () => void;
    }
    if (typeof params['onMuteChannel'] === 'function') {
      this.onMuteChannel = params['onMuteChannel'] as () => void;
    }
  }

  @Builder
  cardContextMenu() {
    Menu() {
      MenuItem({ content: tr('不感兴趣 / 隐藏', this.locale) })
        .onClick(() => this.onDismiss())
      if (this.card.author) {
        MenuItem({ content: tr('不再推荐此频道', this.locale) })
          .onClick(() => this.onMuteChannel())
      }
    }
  }

  build() {
    if (this.compactShort) {
      Stack({ alignContent: Alignment.BottomStart }) {
        Image(this.card.image).width('100%').height('100%').objectFit(ImageFit.Cover)
          .sourceSize({ width: 320, height: 540 })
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
        if (this.watchProgress >= 1) {
          Text(tr('已看', this.locale))
            .fontSize(10).fontWeight(FontWeight.Medium).fontColor(SURFACE)
            .backgroundColor('#B8000000').borderRadius(4)
            .padding({ left: 5, right: 5, top: 2, bottom: 2 })
            .position({ x: 8, y: 8 })
            .hitTestBehavior(HitTestMode.None)
        }
        if (this.watchProgress > 0) {
          Stack({ alignContent: Alignment.Start }) {
            Row().width('100%').height(3).backgroundColor('#66000000')
            Row().width(Math.max(4, Math.min(100, Math.round(this.watchProgress * 100))).toString() + '%')
              .height(3).backgroundColor('#FF0033')
          }.width('100%').height(3).hitTestBehavior(HitTestMode.None)
        }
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
      .bindContextMenu(this.canDismiss ? this.cardContextMenu : undefined, ResponseType.LongPress)
    } else {
      Column({ space: 4 }) {
        Stack({ alignContent: Alignment.BottomEnd }) {
          Image(this.card.image).width('100%').height('100%').objectFit(ImageFit.Cover)
            .sourceSize({ width: 320, height: 180 })
            .draggable(false)
          if (this.watchProgress >= 1) {
            Text(tr('已看', this.locale))
              .fontSize(10).fontWeight(FontWeight.Medium).fontColor(SURFACE)
              .backgroundColor('#B8000000').borderRadius(4)
              .padding({ left: 5, right: 5, top: 2, bottom: 2 })
              .position({ x: 6, y: 6 })
              .hitTestBehavior(HitTestMode.None)
          }
          if (this.card.duration || this.card.shorts) {
            Text(tr(this.card.duration, this.locale) || 'Shorts').fontSize(10).fontColor(SURFACE)
              .backgroundColor('#D9212523').borderRadius(4).padding({ left: 5, right: 5, top: 3, bottom: 3 })
              .margin({ right: 5, bottom: this.watchProgress > 0 ? 7 : 5 })
          }
          if (this.watchProgress > 0) {
            Stack({ alignContent: Alignment.Start }) {
              Row().width('100%').height(3).backgroundColor('#66000000')
              Row().width(Math.max(4, Math.min(100, Math.round(this.watchProgress * 100))).toString() + '%')
                .height(3).backgroundColor('#FF0033')
            }.width('100%').height(3).hitTestBehavior(HitTestMode.None)
          }
        }.width('100%').aspectRatio(this.aspect).backgroundColor(LIGHT).borderRadius(10).clip(true)
        Row({ space: 6 }) {
          if (this.card.avatar) {
            Image(this.card.avatar).width(18).height(18).borderRadius(9).objectFit(ImageFit.Cover)
              .sourceSize({ width: 36, height: 36 }).draggable(false)
          }
          Text(this.card.title).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
            .fontSize(14).lineHeight(19)
            .fontWeight(FontWeight.Medium).fontColor(this.watchProgress >= 1 ? MUTED : INK)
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
        .bindContextMenu(this.canDismiss ? this.cardContextMenu : undefined, ResponseType.LongPress)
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
