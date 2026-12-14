import {
  LegalDocId,
  LegalSection,
  qtubeLegalSections,
  qtubeLegalSubtitle,
  qtubeLegalTitle
} from '../legal/QtubeLegalDocuments';

@CustomDialog
export struct WelcomePrivacyDialog {
  controller?: CustomDialogController;
  @StorageProp('qtubeUiLocale') private uiLocale: string = 'zh-Hans';
  @StorageProp('videoLinkAccent') private accent: string = '#175EE8';
  @State private accepted: boolean = false;
  @State private viewingDoc: '' | LegalDocId = '';
  onDecision: (accepted: boolean) => void = () => {};

  aboutToAppear(): void {
    this.accepted = false;
    this.viewingDoc = '';
  }

  private isZh(): boolean {
    return this.uiLocale.toLowerCase().startsWith('zh');
  }

  build() {
    Column({ space: 16 }) {
      if (this.viewingDoc !== '') {
        Row({ space: 8 }) {
          Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
            SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(18).fontColor([$r('app.color.page_text')])
          }
          .width(34)
          .height(34)
          .backgroundColor($r('app.color.page_raised'))
          .accessibilityText(this.isZh() ? '返回' : 'Back')
          .onClick(() => { this.viewingDoc = ''; })
          Text(qtubeLegalTitle(this.viewingDoc as LegalDocId, this.uiLocale))
            .fontSize($r('sys.float.Title_M'))
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.page_text'))
            .layoutWeight(1)
        }.width('100%')

        Text(qtubeLegalSubtitle(this.uiLocale))
          .fontSize(12)
          .fontColor($r('app.color.page_secondary'))
          .width('100%')

        Scroll() {
          Column({ space: 12 }) {
            ForEach(qtubeLegalSections(this.viewingDoc as LegalDocId, this.uiLocale), (section: LegalSection) => {
              Column({ space: 4 }) {
                Text(section.title)
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.page_text'))
                  .width('100%')
                Text(section.body)
                  .fontSize(13)
                  .lineHeight(19)
                  .fontColor($r('app.color.page_secondary'))
                  .width('100%')
              }.width('100%').alignItems(HorizontalAlign.Start)
            }, (section: LegalSection) => this.viewingDoc + ':' + section.title)
          }.width('100%').padding({ bottom: 6 })
        }
        .width('100%')
        .constraintSize({ maxHeight: 320 })
        .scrollBar(BarState.Auto)

        Button(this.isZh() ? '返回同意确认' : 'Back to Consent', { type: ButtonType.Capsule })
          .width('100%')
          .height(42)
          .fontSize($r('sys.float.Body_M'))
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .backgroundColor(this.accent)
          .onClick(() => { this.viewingDoc = ''; })
      } else {
        Text(this.isZh() ? '隐私条款与使用条款' : 'Privacy Policy & Terms')
          .fontSize($r('sys.float.Title_M'))
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.page_text'))
          .width('100%')

        Scroll() {
          Column({ space: 12 }) {
            Text(this.isZh()
              ? '使用 Qtube 及登录 QID 前，请先阅读隐私条款和使用条款。浏览与播放会请求 YouTube 服务；登录 QID 后仅获取基本资料用于账号识别，可选的私人服务器配置将经 AES-256-GCM 加密托管于你的 QID 保险库。'
              : 'Before using Qtube or signing in with QID, please review the Privacy Policy and Terms of Use. Browsing and playback send requests to YouTube; QID sign-in retrieves only your basic profile, and optional private server settings are encrypted with AES-256-GCM in your QID vault.')
              .fontSize($r('sys.float.Body_M'))
              .lineHeight(20)
              .fontColor($r('app.color.page_text'))
              .width('100%')

            Row({ space: 12 }) {
              Button(this.isZh() ? '查看隐私条款' : 'Privacy Policy')
                .id('qtube-consent-privacy')
                .fontSize($r('sys.float.Body_M'))
                .fontColor(this.accent)
                .backgroundColor(Color.Transparent)
                .padding({ left: 0, right: 8 })
                .onClick(() => { this.viewingDoc = 'privacy'; })
              Button(this.isZh() ? '查看使用条款' : 'Terms of Use')
                .id('qtube-consent-terms')
                .fontSize($r('sys.float.Body_M'))
                .fontColor(this.accent)
                .backgroundColor(Color.Transparent)
                .padding({ left: 0, right: 8 })
                .onClick(() => { this.viewingDoc = 'terms'; })
            }.width('100%')

            Row({ space: 8 }) {
              Checkbox({ name: 'qtube-privacy-consent' })
                .id('qtube-consent-checkbox')
                .select(this.accepted)
                .selectedColor(this.accent)
                .onChange((value: boolean) => { this.accepted = value; })
              Text(this.isZh() ? '我已阅读并同意《隐私条款》与《使用条款》' : 'I have read and agree to the Privacy Policy and Terms of Use')
                .fontSize($r('sys.float.Body_M'))
                .fontColor($r('app.color.page_text'))
                .layoutWeight(1)
                .onClick(() => { this.accepted = !this.accepted; })
            }.width('100%').alignItems(VerticalAlign.Center)
          }.width('100%')
        }.width('100%').constraintSize({ maxHeight: 300 })

        Row({ space: 12 }) {
          Button(this.isZh() ? '取消' : 'Cancel', { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
            .id('qtube-consent-cancel')
            .layoutWeight(1)
            .height(42)
            .fontColor($r('app.color.page_text'))
            .backgroundColor($r('app.color.page_raised'))
            .onClick(() => this.onDecision(false))
          Button(this.isZh() ? '同意并继续' : 'Agree & Continue', { type: ButtonType.Capsule })
            .id('qtube-consent-confirm')
            .layoutWeight(1)
            .height(42)
            .fontColor(Color.White)
            .backgroundColor(this.accent)
            .opacity(this.accepted ? 1 : 0.45)
            .enabled(this.accepted)
            .onClick(() => {
              if (this.accepted) {
                this.onDecision(true);
              }
            })
        }.width('100%')
      }
    }
    .width('calc(100% - 40vp)')
    .constraintSize({ maxWidth: 440 })
    .padding(24)
    .backgroundColor($r('app.color.settings_group_surface'))
    .borderRadius(24)
    .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
  }
}
