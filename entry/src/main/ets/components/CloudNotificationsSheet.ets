import { isRtlLocale, tr } from '../i18n/UiLanguage';
import { isBridgeActiveNow, readBridgeConfigFromStorage } from '../player/BridgePreferences';
import { youtubeLocaleParams } from '../player/PlaybackPreferences';
import {
  CloudNotificationItem,
  parseBridgeLocale,
  RemoteBridgeClient
} from '../player/RemoteBridgeClient';
import { BUNDLED_BRIDGE_API_VERSION } from '../player/VpsDeployService';

const INK = $r('app.color.page_text');
const MUTED = $r('app.color.page_secondary');
const SETTINGS_BG = $r('app.color.settings_page_bg');
const CARD_BG = $r('app.color.settings_group_surface');
const CARD_EDGE = $r('app.color.settings_group_edge');

@Component
export struct CloudNotificationsSheet {
  @StorageProp('qtubeUiLocale') uiLocale: string = 'zh-Hans';
  @StorageProp('videoLinkAccent') accent: string = '#175EE8';
  @StorageProp('qtubeBridgeActive') bridgeActive: boolean = false;
  @Prop topInset: number = 0;
  @Prop bottomInset: number = 0;
  @Prop hasLeftRail: boolean = false;
  @Prop pcHeaderAvoidRight: number = 0;
  onClose: () => void = () => {};
  onOpenQCloudSettings: () => void = () => {};
  onUpgradeQCloud: () => void = () => {};
  onOpenNotification: (item: CloudNotificationItem) => void = () => {};
  onUnreadCountChange: (count: number) => void = () => {};

  @State private loading: boolean = false;
  @State private refreshing: boolean = false;
  @State private items: CloudNotificationItem[] = [];
  @State private signedIn: boolean = false;
  @State private requiresQCloud: boolean = false;
  @State private requiresUpgrade: boolean = false;
  @State private errorText: string = '';

  aboutToAppear(): void {
    this.loadNotifications(false);
  }

  private async loadNotifications(forceRefresh: boolean): Promise<void> {
    if (this.loading) return;
    this.loading = true;
    if (forceRefresh) {
      this.refreshing = true;
    }
    this.errorText = '';
    try {
      const locale = parseBridgeLocale(youtubeLocaleParams());
      const res = await RemoteBridgeClient.fetchCloudNotifications(locale.hl, locale.gl, forceRefresh);
      this.requiresQCloud = res.requiresQCloud === true;
      this.requiresUpgrade = res.requiresUpgrade === true;
      this.signedIn = res.signedIn;
      this.items = res.items;
      this.onUnreadCountChange(res.unseenCount);
      if (!res.ok && !res.requiresQCloud && !res.requiresUpgrade && res.error) {
        this.errorText = res.error;
      }
    } catch (err) {
      this.errorText = String((err as Error)?.message || err);
    } finally {
      this.loading = false;
      this.refreshing = false;
    }
  }

  private async markAllRead(): Promise<void> {
    if (this.items.length === 0) return;
    const next: CloudNotificationItem[] = [];
    for (let i = 0; i < this.items.length; i++) {
      const it = this.items[i];
      next.push({
        id: it.id,
        message: it.message,
        sentTimeText: it.sentTimeText,
        channelAvatar: it.channelAvatar,
        videoThumb: it.videoThumb,
        videoId: it.videoId,
        isShorts: it.isShorts,
        browsePath: it.browsePath,
        url: it.url,
        read: true,
        recordClickParams: it.recordClickParams
      });
    }
    this.items = next;
    this.onUnreadCountChange(0);
    const locale = parseBridgeLocale(youtubeLocaleParams());
    await RemoteBridgeClient.markCloudNotificationsRead('', true, locale.hl, locale.gl);
  }

  private handleItemTap(item: CloudNotificationItem, index: number): void {
    if (!item.read && index >= 0 && index < this.items.length) {
      const next = this.items.slice();
      next[index] = {
        id: item.id,
        message: item.message,
        sentTimeText: item.sentTimeText,
        channelAvatar: item.channelAvatar,
        videoThumb: item.videoThumb,
        videoId: item.videoId,
        isShorts: item.isShorts,
        browsePath: item.browsePath,
        url: item.url,
        read: true,
        recordClickParams: item.recordClickParams
      };
      this.items = next;
      const remaining = next.filter(n => !n.read).length;
      this.onUnreadCountChange(remaining);
      const locale = parseBridgeLocale(youtubeLocaleParams());
      RemoteBridgeClient.markCloudNotificationsRead(item.recordClickParams, false, locale.hl, locale.gl).catch(() => {});
    }
    this.onOpenNotification(item);
  }

  private cloudNodeSummary(): string {
    const cfg = readBridgeConfigFromStorage();
    if (!isBridgeActiveNow() || !cfg.serverUrl) {
      return tr('未接入 qCloud', this.uiLocale);
    }
    return cfg.serverUrl.replace(/^https?:\/\//i, '');
  }

  private hasUnreadItems(): boolean {
    for (let i = 0; i < this.items.length; i++) {
      if (!this.items[i].read) return true;
    }
    return false;
  }

  build() {
    Column() {
      // Top navigation bar matching Qgram ActivityNotificationsSheet
      Row({ space: 10 }) {
        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          SymbolGlyph(isRtlLocale(this.uiLocale) ? $r('sys.symbol.chevron_right') : $r('sys.symbol.chevron_left'))
            .fontSize(20)
            .fontColor([INK])
        }
        .width(40)
        .height(40)
        .backgroundColor(Color.Transparent)
        .accessibilityText(tr('返回', this.uiLocale))
        .onClick(() => this.onClose())

        Text(tr('云端通知', this.uiLocale))
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(INK)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)

        if (this.hasUnreadItems()) {
          Button(tr('全部已读', this.uiLocale), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
            .height(32)
            .fontSize(12.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.accent)
            .backgroundColor(CARD_BG)
            .padding({ left: 11, right: 11 })
            .onClick(() => { this.markAllRead(); })
        }

        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          if (this.loading) {
            LoadingProgress().width(18).height(18).color(this.accent)
          } else {
            SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(18).fontColor([INK])
          }
        }
        .width(38)
        .height(38)
        .backgroundColor(Color.Transparent)
        .enabled(!this.loading)
        .accessibilityText(tr('刷新', this.uiLocale))
        .onClick(() => { this.loadNotifications(true); })
      }
      .width('100%')
      .padding({
        top: Math.max(8, this.topInset + 6),
        bottom: 8,
        left: 12,
        right: 12 + this.pcHeaderAvoidRight
      })
      .alignItems(VerticalAlign.Center)
      .backgroundColor(SETTINGS_BG)

      Refresh({ refreshing: $$this.refreshing }) {
        List() {
          // Single minimalist qCloud status & settings entry (Qgram ActivityNotificationsSheet style)
          ListItem() {
            Row({ space: 12 }) {
              Column() {
                SymbolGlyph($r('sys.symbol.cloud'))
                  .fontSize(20)
                  .fontColor([isBridgeActiveNow() ? this.accent : INK])
              }
              .width(24)
              .height(24)
              .justifyContent(FlexAlign.Center)
              .alignItems(HorizontalAlign.Center)

              Column({ space: 2 }) {
                Text(tr('qCloud 云端通知服务', this.uiLocale))
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(INK)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(this.cloudNodeSummary())
                  .fontSize(12)
                  .fontColor(MUTED)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)

              Text(isBridgeActiveNow() ? tr('在线', this.uiLocale) : tr('去配置', this.uiLocale))
                .fontSize(12.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(isBridgeActiveNow() ? '#10B981' : this.accent)

              SymbolGlyph(isRtlLocale(this.uiLocale) ? $r('sys.symbol.chevron_left') : $r('sys.symbol.chevron_right'))
                .fontSize(13)
                .fontColor([$r('app.color.settings_chevron')])
            }
            .width('100%')
            .constraintSize({ minHeight: 54 })
            .padding({ left: 16, right: 16, top: 12, bottom: 12 })
            .borderRadius(22)
            .clip(true)
            .backgroundColor(CARD_BG)
            .border({ width: 0.5, color: CARD_EDGE })
            .margin({ left: 16, right: 16, top: 6, bottom: 12 })
            .onClick(() => this.onOpenQCloudSettings())
          }

          if (this.requiresQCloud) {
            ListItem() {
              Column({ space: 12 }) {
                SymbolGlyph($r('sys.symbol.bell_fill'))
                  .fontSize(38)
                  .fontColor([MUTED])
                Text(tr('接入 qCloud 开启云端通知', this.uiLocale))
                  .fontSize(17)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(INK)
                Text(tr('配置并启用 qCloud 私有云并同步 YouTube 登录态后，即可实时获取频道更新、评论回复与互动通知。', this.uiLocale))
                  .fontSize(13.5)
                  .lineHeight(20)
                  .fontColor(MUTED)
                  .textAlign(TextAlign.Center)
                  .constraintSize({ maxWidth: 420 })
                Button(tr('前往配置 qCloud', this.uiLocale), { type: ButtonType.Capsule, stateEffect: true })
                  .height(40)
                  .padding({ left: 20, right: 20 })
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(Color.White)
                  .backgroundColor(this.accent)
                  .margin({ top: 4 })
                  .onClick(() => this.onOpenQCloudSettings())
              }
              .width('100%')
              .padding({ left: 24, right: 24, top: 52, bottom: 40 })
              .alignItems(HorizontalAlign.Center)
            }
          } else if (this.requiresUpgrade) {
            ListItem() {
              Column({ space: 12 }) {
                SymbolGlyph($r('sys.symbol.arrow_clockwise'))
                  .fontSize(36)
                  .fontColor(['#D97706'])
                Text(tr('需要升级 qCloud 服务端', this.uiLocale))
                  .fontSize(17)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(INK)
                Text(tr('升级 qCloud 至 v', this.uiLocale) + BUNDLED_BRIDGE_API_VERSION +
                  tr(' 后即可开启云端通知中心。', this.uiLocale))
                  .fontSize(13.5)
                  .lineHeight(20)
                  .fontColor(MUTED)
                  .textAlign(TextAlign.Center)
                  .constraintSize({ maxWidth: 420 })
                Button(tr('立即升级 qCloud', this.uiLocale), { type: ButtonType.Capsule, stateEffect: true })
                  .height(40)
                  .padding({ left: 20, right: 20 })
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(Color.White)
                  .backgroundColor(this.accent)
                  .margin({ top: 4 })
                  .onClick(() => this.onUpgradeQCloud())
              }
              .width('100%')
              .padding({ left: 24, right: 24, top: 52, bottom: 40 })
              .alignItems(HorizontalAlign.Center)
            }
          } else if (!this.loading && !this.signedIn) {
            ListItem() {
              Column({ space: 12 }) {
                SymbolGlyph($r('sys.symbol.person'))
                  .fontSize(36)
                  .fontColor([MUTED])
                Text(tr('qCloud 尚未同步 YouTube 登录态', this.uiLocale))
                  .fontSize(16.5)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(INK)
                Text(tr('请先在 qCloud 设置中上传本机 YouTube 登录凭据，即可拉取你的云端通知。', this.uiLocale))
                  .fontSize(13.5)
                  .lineHeight(20)
                  .fontColor(MUTED)
                  .textAlign(TextAlign.Center)
                  .constraintSize({ maxWidth: 420 })
                Button(tr('前往 qCloud 同步凭据', this.uiLocale), { type: ButtonType.Capsule, stateEffect: true })
                  .height(40)
                  .padding({ left: 20, right: 20 })
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(Color.White)
                  .backgroundColor(this.accent)
                  .margin({ top: 4 })
                  .onClick(() => this.onOpenQCloudSettings())
              }
              .width('100%')
              .padding({ left: 24, right: 24, top: 52, bottom: 40 })
              .alignItems(HorizontalAlign.Center)
            }
          } else if (this.errorText && this.items.length === 0) {
            ListItem() {
              Column({ space: 12 }) {
                Text(this.errorText)
                  .fontSize(13.5)
                  .fontColor(MUTED)
                  .textAlign(TextAlign.Center)
                Button(tr('重试', this.uiLocale), { type: ButtonType.Capsule, stateEffect: true })
                  .height(38)
                  .padding({ left: 18, right: 18 })
                  .fontSize(13.5)
                  .fontColor(this.accent)
                  .backgroundColor(CARD_BG)
                  .onClick(() => { this.loadNotifications(true); })
              }
              .width('100%')
              .padding({ left: 24, right: 24, top: 48, bottom: 40 })
              .alignItems(HorizontalAlign.Center)
            }
          } else if (this.items.length === 0) {
            ListItem() {
              Column({ space: 10 }) {
                if (this.loading) {
                  LoadingProgress().width(28).height(28).color(this.accent)
                } else {
                  SymbolGlyph($r('sys.symbol.bell')).fontSize(36).fontColor([MUTED])
                }
                Text(this.loading ? tr('正在同步云端通知…', this.uiLocale) : tr('暂无新通知', this.uiLocale))
                  .fontSize(15.5)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(INK)
                if (!this.loading) {
                  Text(tr('订阅频道的新视频、评论回复与频道互动会在此显示。', this.uiLocale))
                    .fontSize(13)
                    .fontColor(MUTED)
                    .textAlign(TextAlign.Center)
                }
              }
              .width('100%')
              .padding({ left: 24, right: 24, top: 56, bottom: 40 })
              .alignItems(HorizontalAlign.Center)
            }
          }

          if (this.items.length > 0) {
            ListItem() {
              Column({ space: 0 }) {
                ForEach(this.items, (item: CloudNotificationItem, idx: number) => {
                  Column({ space: 0 }) {
                    if (idx > 0) {
                      Divider().strokeWidth(0.5).color($r('app.color.page_rule')).margin({ left: 68, right: 16 })
                    }
                    Row({ space: 12 }) {
                      Stack({ alignContent: Alignment.TopStart }) {
                        if (item.channelAvatar) {
                          Image(item.channelAvatar)
                            .width(42)
                            .height(42)
                            .borderRadius(21)
                            .objectFit(ImageFit.Cover)
                            .draggable(false)
                        } else {
                          Stack({ alignContent: Alignment.Center }) {
                            SymbolGlyph($r('sys.symbol.bell_fill')).fontSize(18).fontColor([INK])
                          }
                          .width(42)
                          .height(42)
                          .borderRadius(21)
                          .backgroundColor($r('app.color.page_raised'))
                        }
                        if (!item.read) {
                          Circle()
                            .width(8)
                            .height(8)
                            .fill(this.accent)
                            .border({ width: 1.5, color: CARD_BG })
                            .margin({ top: -1, left: -1 })
                        }
                      }

                      Column({ space: 4 }) {
                        Text(item.message)
                          .fontSize(14)
                          .lineHeight(20)
                          .fontWeight(item.read ? FontWeight.Normal : FontWeight.Medium)
                          .fontColor(INK)
                          .maxLines(3)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                        if (item.sentTimeText) {
                          Text(item.sentTimeText)
                            .fontSize(12)
                            .fontColor(MUTED)
                            .maxLines(1)
                        }
                      }
                      .layoutWeight(1)
                      .alignItems(HorizontalAlign.Start)

                      if (item.videoThumb) {
                        Image(item.videoThumb)
                          .width(72)
                          .height(42)
                          .borderRadius(8)
                          .objectFit(ImageFit.Cover)
                          .draggable(false)
                      }
                    }
                    .width('100%')
                    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
                    .alignItems(VerticalAlign.Center)
                    .onClick(() => this.handleItemTap(item, idx))
                  }
                }, (item: CloudNotificationItem) => item.id + ':' + (item.read ? '1' : '0'))
              }
              .width('100%')
              .borderRadius(22)
              .clip(true)
              .backgroundColor(CARD_BG)
              .border({ width: 0.5, color: CARD_EDGE })
              .margin({ left: 16, right: 16 })
            }
          }

          ListItem() {
            Column().height(Math.max(28, this.bottomInset + 20))
          }
        }
        .width('100%')
        .height('100%')
        .edgeEffect(EdgeEffect.Spring)
        .scrollBar(BarState.Off)
      }
      .onRefreshing(() => { this.loadNotifications(true); })
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(SETTINGS_BG)
    .direction(isRtlLocale(this.uiLocale) ? Direction.Rtl : Direction.Ltr)
  }
}
