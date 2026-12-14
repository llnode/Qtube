import { LegalDocId } from '../legal/QtubeLegalDocuments';
import { appIconResource, DEFAULT_APP_ICON_ID } from '../theme/AppIconCatalog';

@Component
export struct WelcomeOnboardingPage {
  @StorageProp('qtubeUiLocale') private uiLocale: string = 'zh-Hans';
  @StorageProp('videoLinkAccent') private accent: string = '#175EE8';
  @Prop appIconId: string = DEFAULT_APP_ICON_ID;
  @Prop busy: boolean = false;
  @Prop pending: boolean = false;
  @Prop status: string = '';
  @Prop agreed: boolean = false;
  @Prop topInset: number = 0;
  @Prop bottomInset: number = 0;
  onQidLogin: () => void = () => {};
  onRefreshPoll: () => void = () => {};
  onCancelPoll: () => void = () => {};
  onSkipLogin: () => void = () => {};
  onOpenLegal: (docId: LegalDocId) => void = () => {};
  onAgreedChange: (agreed: boolean) => void = () => {};

  private isZh(): boolean {
    return this.uiLocale.toLowerCase().startsWith('zh');
  }

  private primaryButtonLabel(): string {
    if (this.busy) {
      return this.isZh() ? '正在连接 QID…' : 'Connecting to QID…';
    }
    if (this.pending) {
      return this.isZh() ? '重新打开 QID 登录' : 'Reopen QID Sign-In';
    }
    return this.isZh() ? '使用 QID 登录' : 'Sign in with QID';
  }

  build() {
    Scroll() {
      Column() {
        Column({ space: 28 }) {
          // 1. Brand mark & app name (Qly StartupBrandMark layout)
          Column({ space: 12 }) {
            Image(appIconResource(this.appIconId))
              .width(80)
              .height(80)
              .objectFit(ImageFit.Cover)
              .borderRadius(18)
              .clip(true)
              .draggable(false)
              .accessibilityLevel('no')
            Text('Qtube')
              .fontSize($r('sys.float.Title_S'))
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.page_text'))
          }.width('100%').alignItems(HorizontalAlign.Center)

          // 2. Hero headline & value proposition (Qly GoogleWelcomePage rhythm)
          Column({ space: 16 }) {
            Text(this.isZh() ? '纯粹视频，流畅呈现。' : 'Pure video, effortlessly smooth.')
              .fontSize($r('sys.float.Title_L'))
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.page_text'))
              .textAlign(TextAlign.Center)
              .width('100%')
            Text(this.isZh()
              ? '登录 QID 统一通行证，自动同步个人云端服务器、加密凭据与多端配置；也可先以本地模式开始体验。'
              : 'Sign in with QID to sync your private cloud server, encrypted credentials, and preferences across devices, or start in local mode.')
              .fontSize($r('sys.float.Body_L'))
              .lineHeight(22)
              .fontColor($r('app.color.page_secondary'))
              .textAlign(TextAlign.Center)
              .width('100%')
          }.width('100%')

          // 3. Privacy Policy & Terms of Use Card (Qly paper card + interactive consent)
          Column({ space: 10 }) {
            Text(this.isZh()
              ? '开始使用前，请阅读隐私条款和使用条款。浏览与播放将直接请求 YouTube 服务；登录 QID 后仅获取基本资料，可选的私人服务器信息会经 AES-256-GCM 加密托管于你的 QID 保险库。'
              : 'Before getting started, please review our Privacy Policy and Terms of Use. Browsing and playback request content from YouTube; QID sign-in retrieves only your basic profile, and optional private server credentials are encrypted with AES-256-GCM in your QID vault.')
              .fontSize($r('sys.float.Body_M'))
              .lineHeight(20)
              .fontColor($r('app.color.page_text'))
              .width('100%')

            Row({ space: 16 }) {
              Button(this.isZh() ? '隐私条款' : 'Privacy Policy')
                .id('qtube-welcome-privacy')
                .fontSize($r('sys.float.Body_M'))
                .fontWeight(FontWeight.Medium)
                .fontColor(this.accent)
                .backgroundColor(Color.Transparent)
                .padding({ left: 0, right: 4, top: 4, bottom: 4 })
                .onClick(() => this.onOpenLegal('privacy'))
              Button(this.isZh() ? '使用条款' : 'Terms of Use')
                .id('qtube-welcome-terms')
                .fontSize($r('sys.float.Body_M'))
                .fontWeight(FontWeight.Medium)
                .fontColor(this.accent)
                .backgroundColor(Color.Transparent)
                .padding({ left: 0, right: 4, top: 4, bottom: 4 })
                .onClick(() => this.onOpenLegal('terms'))
            }.width('100%')

            Divider().strokeWidth(0.5).color($r('app.color.page_rule'))

            Row({ space: 8 }) {
              Checkbox({ name: 'qtube-welcome-agree' })
                .id('qtube-welcome-agree-checkbox')
                .select(this.agreed)
                .selectedColor(this.accent)
                .onChange((value: boolean) => {
                  if (value !== this.agreed) {
                    this.onAgreedChange(value);
                  }
                })
              Text(this.isZh() ? '我已阅读并同意《隐私条款》与《使用条款》' : 'I have read and agree to the Privacy Policy and Terms of Use')
                .fontSize(13)
                .lineHeight(18)
                .fontColor($r('app.color.page_text'))
                .layoutWeight(1)
                .onClick(() => this.onAgreedChange(!this.agreed))
            }.width('100%').alignItems(VerticalAlign.Center).padding({ top: 2 })
          }
          .width('100%')
          .padding(16)
          .backgroundColor($r('app.color.settings_group_surface'))
          .borderRadius(16)
          .border({ width: 0.5, color: $r('app.color.settings_group_edge') })

          // 4. Primary QID Sign-In CTA & Secondary Local Mode Entry
          Column({ space: 14 }) {
            Button(this.primaryButtonLabel(), { type: ButtonType.Capsule })
              .id('qtube-welcome-qid-login')
              .width('100%')
              .height(48)
              .fontSize($r('sys.float.Body_L'))
              .fontWeight(FontWeight.Medium)
              .backgroundColor(this.accent)
              .fontColor(Color.White)
              .enabled(!this.busy)
              .onClick(() => this.onQidLogin())

            if (this.pending) {
              Column({ space: 10 }) {
                Row({ space: 8 }) {
                  LoadingProgress().width(18).height(18).color(this.accent)
                  Text(this.isZh() ? '在系统浏览器完成 QID 授权后，返回这里继续。' : 'Finish QID sign-in in your browser, then return here.')
                    .fontSize($r('sys.float.Body_M'))
                    .fontColor($r('app.color.page_secondary'))
                    .layoutWeight(1)
                }.width('100%').alignItems(VerticalAlign.Center)

                Row({ space: 12 }) {
                  Button(this.isZh() ? '刷新状态' : 'Check Status', { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                    .layoutWeight(1)
                    .height(36)
                    .fontSize(13)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.accent)
                    .backgroundColor($r('app.color.page_raised'))
                    .onClick(() => this.onRefreshPoll())
                  Button(this.isZh() ? '取消等待' : 'Cancel', { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                    .layoutWeight(1)
                    .height(36)
                    .fontSize(13)
                    .fontColor('#D93025')
                    .backgroundColor($r('app.color.page_raised'))
                    .onClick(() => this.onCancelPoll())
                }.width('100%')
              }
              .width('100%')
              .padding(14)
              .backgroundColor($r('app.color.settings_group_surface'))
              .borderRadius(16)
              .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
            }

            Button(this.isZh() ? '暂不登录，直接进入' : 'Continue without QID', { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
              .id('qtube-welcome-skip-login')
              .width('100%')
              .height(46)
              .fontSize($r('sys.float.Body_L'))
              .fontWeight(FontWeight.Medium)
              .backgroundColor($r('app.color.settings_group_surface'))
              .fontColor($r('app.color.page_text'))
              .border({ width: 0.8, color: $r('app.color.glass_outline') })
              .enabled(!this.busy)
              .onClick(() => this.onSkipLogin())

            if (this.status) {
              Text(this.status)
                .fontSize($r('sys.float.Body_M'))
                .fontColor($r('app.color.page_text'))
                .textAlign(TextAlign.Center)
                .width('100%')
                .padding({ top: 2 })
            }
          }.width('100%')

          // 5. Footer assurance note (Qly bottom disclaimer)
          Column({ space: 8 }) {
            Text(this.isZh()
              ? 'Qtube 支持本地原生播放与可选私人服务器，不会收集你的 YouTube 密码或观看历史。'
              : 'Qtube supports native playback and optional self-hosted servers without collecting your YouTube password or watch history.')
              .fontSize($r('sys.float.Body_M'))
              .lineHeight(19)
              .fontColor($r('app.color.page_secondary'))
              .textAlign(TextAlign.Center)
              .width('100%')
          }.width('100%')
        }
        .width('100%')
        .constraintSize({ maxWidth: 480 })
        .padding({
          left: 28,
          right: 28,
          top: Math.max(64, this.topInset + 36),
          bottom: Math.max(40, this.bottomInset + 24)
        })
      }
      .width('100%')
      .constraintSize({ minHeight: '100%' })
      .alignItems(HorizontalAlign.Center)
      .justifyContent(FlexAlign.Center)
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .linearGradient({
      angle: 180,
      colors: [[$r('app.color.welcome_bg_top'), 0], [$r('app.color.welcome_bg_bottom'), 1]]
    })
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }
}
