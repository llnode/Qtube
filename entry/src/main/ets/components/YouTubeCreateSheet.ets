import { isRtlLocale, tr } from '../i18n/UiLanguage';
import { isBridgeActiveNow } from '../player/BridgePreferences';
import { youtubeLocaleParams } from '../player/PlaybackPreferences';
import { parseBridgeLocale, RemoteBridgeClient } from '../player/RemoteBridgeClient';

const INK = $r('app.color.page_text');
const MUTED = $r('app.color.page_secondary');
const SETTINGS_BG = $r('app.color.settings_page_bg');
const CARD_BG = $r('app.color.settings_group_surface');
const CARD_EDGE = $r('app.color.settings_group_edge');
const RAISED = $r('app.color.page_raised');

export const YOUTUBE_UPLOAD_URL = 'https://www.youtube.com/upload';
export const YOUTUBE_STUDIO_URL = 'https://studio.youtube.com/';
export const YOUTUBE_CREATE_POST_URL = 'https://www.youtube.com/feed/you';

@Component
export struct YouTubeCreateSheet {
  @StorageProp('qtubeUiLocale') uiLocale: string = 'zh-Hans';
  @StorageProp('videoLinkAccent') accent: string = '#175EE8';
  @Prop topInset: number = 0;
  @Prop bottomInset: number = 0;
  @Prop pcHeaderAvoidRight: number = 0;
  onClose: () => void = () => {};
  onOpenWebUpload: (url: string) => void = () => {};
  onOpenExternalUrl: (url: string) => void = () => {};
  onOpenSignIn: () => void = () => {};

  @State private mode: 'upload' | 'post' = 'upload';
  @State private postText: string = '';
  @State private posting: boolean = false;
  @State private postFeedback: string = '';
  @State private postFeedbackError: boolean = false;
  @State private fallbackWebPostUrl: string = YOUTUBE_CREATE_POST_URL;

  private async submitTextPost(): Promise<void> {
    const clean = this.postText.trim();
    if (!clean || this.posting) {
      return;
    }
    this.posting = true;
    this.postFeedback = '';
    this.postFeedbackError = false;
    try {
      const locale = parseBridgeLocale(youtubeLocaleParams());
      const res = await RemoteBridgeClient.createCommunityPost(clean, locale.hl, locale.gl);
      if (res.webPostUrl) {
        this.fallbackWebPostUrl = res.webPostUrl;
      }
      if (res.ok) {
        this.postText = '';
        this.postFeedbackError = false;
        this.postFeedback = tr('帖子已发布到你的 YouTube 频道动态。', this.uiLocale);
      } else if (res.code === 'SIGN_IN_REQUIRED') {
        this.postFeedbackError = true;
        this.postFeedback = tr('请先登录 YouTube 账号后再发帖。', this.uiLocale);
      } else {
        this.postFeedbackError = true;
        this.postFeedback = tr('YouTube 当前需要通过网页发帖面板完成验证或发布，可点击下方按钮直接打开。', this.uiLocale);
      }
    } catch (err) {
      this.postFeedbackError = true;
      this.postFeedback = String((err as Error)?.message || err);
    } finally {
      this.posting = false;
    }
  }

  build() {
    Column() {
      // Header bar matching Qgram ComposePublishSheet
      Row({ space: 10 }) {
        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(18).fontColor([INK])
        }
        .width(40)
        .height(40)
        .backgroundColor(Color.Transparent)
        .accessibilityText(tr('关闭', this.uiLocale))
        .onClick(() => this.onClose())

        Text(tr('创作与新增', this.uiLocale))
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(INK)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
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

      // Segmented mode switcher (Upload Video | Create Post)
      Row({ space: 6 }) {
        Button({ type: ButtonType.Capsule, stateEffect: true }) {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.video_fill'))
              .fontSize(15)
              .fontColor([this.mode === 'upload' ? Color.White : INK])
            Text(tr('上传视频', this.uiLocale))
              .fontSize(14)
              .fontWeight(this.mode === 'upload' ? FontWeight.Bold : FontWeight.Medium)
              .fontColor(this.mode === 'upload' ? Color.White : INK)
          }
        }
        .layoutWeight(1)
        .height(40)
        .backgroundColor(this.mode === 'upload' ? this.accent : Color.Transparent)
        .onClick(() => { this.mode = 'upload'; })

        Button({ type: ButtonType.Capsule, stateEffect: true }) {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.square_and_pencil'))
              .fontSize(15)
              .fontColor([this.mode === 'post' ? Color.White : INK])
            Text(tr('发帖', this.uiLocale))
              .fontSize(14)
              .fontWeight(this.mode === 'post' ? FontWeight.Bold : FontWeight.Medium)
              .fontColor(this.mode === 'post' ? Color.White : INK)
          }
        }
        .layoutWeight(1)
        .height(40)
        .backgroundColor(this.mode === 'post' ? this.accent : Color.Transparent)
        .onClick(() => { this.mode = 'post'; })
      }
      .width('100%')
      .constraintSize({ maxWidth: 560 })
      .padding(4)
      .borderRadius(24)
      .backgroundColor(CARD_BG)
      .border({ width: 0.5, color: CARD_EDGE })
      .margin({ left: 16, right: 16, top: 6, bottom: 14 })

      Scroll() {
        Column({ space: 14 }) {
          if (this.mode === 'upload') {
            Column({ space: 14 }) {
              Row({ space: 12 }) {
                Stack({ alignContent: Alignment.Center }) {
                  SymbolGlyph($r('sys.symbol.arrow_up_circle_fill'))
                    .fontSize(26)
                    .fontColor([this.accent])
                }
                .width(48)
                .height(48)
                .borderRadius(24)
                .backgroundColor(RAISED)

                Column({ space: 3 }) {
                  Text(tr('上传视频到 YouTube', this.uiLocale))
                    .fontSize(16.5)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(INK)
                  Text(tr('支持本地相册选视频、Shorts 自动识别、4K/HDR 断点续传与公开范围设置', this.uiLocale))
                    .fontSize(12.5)
                    .lineHeight(18)
                    .fontColor(MUTED)
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
              }
              .width('100%')

              Divider().strokeWidth(0.5).color($r('app.color.page_rule'))

              Column({ space: 8 }) {
                Row({ space: 8 }) {
                  SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(15).fontColor(['#10B981'])
                  Text(tr('已接入系统相册与文件选择器，点击页面内「选择文件」即可直接选取视频', this.uiLocale))
                    .fontSize(13).fontColor(MUTED).layoutWeight(1)
                }
                Row({ space: 8 }) {
                  SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(15).fontColor(['#10B981'])
                  Text(tr('自动复用当前已登录的 YouTube 账号会话，无需重复登录', this.uiLocale))
                    .fontSize(13).fontColor(MUTED).layoutWeight(1)
                }
              }
              .width('100%')

              Button(tr('打开 YouTube Studio 上传视频', this.uiLocale), { type: ButtonType.Capsule, stateEffect: true })
                .width('100%')
                .height(44)
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(Color.White)
                .backgroundColor(this.accent)
                .onClick(() => this.onOpenWebUpload(YOUTUBE_UPLOAD_URL))

              Row({ space: 10 }) {
                Button(tr('打开 Studio 创作后台', this.uiLocale), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                  .layoutWeight(1)
                  .height(38)
                  .fontSize(13)
                  .fontColor(INK)
                  .backgroundColor(RAISED)
                  .onClick(() => this.onOpenWebUpload(YOUTUBE_STUDIO_URL))

                Button(tr('系统浏览器打开', this.uiLocale), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                  .layoutWeight(1)
                  .height(38)
                  .fontSize(13)
                  .fontColor(this.accent)
                  .backgroundColor(RAISED)
                  .onClick(() => this.onOpenExternalUrl(YOUTUBE_UPLOAD_URL))
              }
              .width('100%')
            }
            .width('100%')
            .padding(18)
            .borderRadius(22)
            .backgroundColor(CARD_BG)
            .border({ width: 0.5, color: CARD_EDGE })
          } else {
            Column({ space: 12 }) {
              Row({ space: 8 }) {
                Text(tr('发布频道动态（文字帖）', this.uiLocale))
                  .fontSize(16)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(INK)
                  .layoutWeight(1)
                Text(isBridgeActiveNow() ? 'qCloud' : tr('本地直连', this.uiLocale))
                  .fontSize(11.5)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(MUTED)
                  .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                  .borderRadius(10)
                  .backgroundColor(RAISED)
              }
              .width('100%')

              TextArea({
                text: this.postText,
                placeholder: tr('分享想法、更新预告或向订阅者提问…', this.uiLocale)
              })
                .width('100%')
                .height(150)
                .fontSize(15)
                .fontColor(INK)
                .placeholderColor(MUTED)
                .backgroundColor(RAISED)
                .borderRadius(16)
                .padding(12)
                .maxLength(5000)
                .onChange((val: string) => {
                  this.postText = val;
                })

              Row() {
                Text(this.postText.trim().length.toString() + ' / 5000')
                  .fontSize(12)
                  .fontColor(MUTED)
                Blank()
                Button(
                  this.posting ? tr('正在发布…', this.uiLocale) : tr('发布帖子', this.uiLocale),
                  { type: ButtonType.Capsule, stateEffect: true }
                )
                  .height(38)
                  .padding({ left: 20, right: 20 })
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(Color.White)
                  .backgroundColor(this.accent)
                  .enabled(!this.posting && this.postText.trim().length > 0)
                  .opacity(!this.posting && this.postText.trim().length > 0 ? 1 : 0.45)
                  .onClick(() => { this.submitTextPost(); })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)

              if (this.postFeedback) {
                Text(this.postFeedback)
                  .fontSize(12.5)
                  .lineHeight(18)
                  .fontColor(this.postFeedbackError ? '#D97706' : '#10B981')
                  .width('100%')
              }

              Divider().strokeWidth(0.5).color($r('app.color.page_rule'))

              Column({ space: 8 }) {
                Text(tr('需要配图、投票、测验或定时发布？', this.uiLocale))
                  .fontSize(13)
                  .fontColor(MUTED)
                  .width('100%')
                Button(tr('打开 YouTube 网页版发帖（支持配图 / 投票）', this.uiLocale),
                  { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                  .width('100%')
                  .height(40)
                  .fontSize(13.5)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.accent)
                  .backgroundColor(RAISED)
                  .onClick(() => this.onOpenWebUpload(this.fallbackWebPostUrl))
              }
              .width('100%')
            }
            .width('100%')
            .padding(18)
            .borderRadius(22)
            .backgroundColor(CARD_BG)
            .border({ width: 0.5, color: CARD_EDGE })
          }
        }
        .width('100%')
        .constraintSize({ maxWidth: 560 })
        .padding({ left: 16, right: 16, bottom: Math.max(28, this.bottomInset + 20) })
      }
      .width('100%')
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(SETTINGS_BG)
    .alignItems(HorizontalAlign.Center)
    .direction(isRtlLocale(this.uiLocale) ? Direction.Rtl : Direction.Ltr)
  }
}
