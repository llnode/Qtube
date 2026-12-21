import { isRtlLocale, tr } from '../i18n/UiLanguage';
import {
  LegalDocId,
  LegalSection,
  qtubeLegalSections,
  qtubeLegalSubtitle,
  qtubeLegalTitle
} from '../legal/QtubeLegalDocuments';

@CustomDialog
export struct LegalDocumentDialog {
  controller?: CustomDialogController;
  @StorageProp('qtubeUiLocale') private uiLocale: string = 'zh-Hans';
  @StorageProp('videoLinkAccent') private accent: string = '#175EE8';
  @StorageLink('qtubeLegalDialogDoc') private activeDoc: LegalDocId = 'privacy';

  private closeDialog(): void {
    this.controller?.close();
  }

  build() {
    Column({ space: 14 }) {
      Row({ space: 10 }) {
        Text(qtubeLegalTitle(this.activeDoc, this.uiLocale))
          .fontSize($r('sys.float.Title_M'))
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.page_text'))
          .layoutWeight(1)
        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(16).fontColor([$r('app.color.page_secondary')])
        }
        .width(34)
        .height(34)
        .backgroundColor($r('app.color.page_raised'))
        .accessibilityText(tr('关闭', this.uiLocale))
        .onClick(() => this.closeDialog())
      }.width('100%')

      // Quick switcher between Privacy Policy and Terms of Use
      Row({ space: 8 }) {
        Button(qtubeLegalTitle('privacy', this.uiLocale), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
          .layoutWeight(1)
          .height(34)
          .fontSize(13)
          .fontWeight(this.activeDoc === 'privacy' ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.activeDoc === 'privacy' ? Color.White : $r('app.color.page_text'))
          .backgroundColor(this.activeDoc === 'privacy' ? this.accent : $r('app.color.page_raised'))
          .onClick(() => { this.activeDoc = 'privacy'; })
        Button(qtubeLegalTitle('terms', this.uiLocale), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
          .layoutWeight(1)
          .height(34)
          .fontSize(13)
          .fontWeight(this.activeDoc === 'terms' ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.activeDoc === 'terms' ? Color.White : $r('app.color.page_text'))
          .backgroundColor(this.activeDoc === 'terms' ? this.accent : $r('app.color.page_raised'))
          .onClick(() => { this.activeDoc = 'terms'; })
      }.width('100%')

      Text(qtubeLegalSubtitle(this.uiLocale))
        .fontSize(12)
        .fontColor($r('app.color.page_secondary'))
        .width('100%')

      Scroll() {
        Column({ space: 14 }) {
          ForEach(qtubeLegalSections(this.activeDoc, this.uiLocale), (section: LegalSection) => {
            Column({ space: 5 }) {
              Text(section.title)
                .fontSize(14.5)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.page_text'))
                .width('100%')
              Text(section.body)
                .fontSize(13.5)
                .lineHeight(20)
                .fontColor($r('app.color.page_secondary'))
                .width('100%')
            }.width('100%').alignItems(HorizontalAlign.Start)
          }, (section: LegalSection) => this.activeDoc + ':' + section.title)
        }.width('100%').padding({ top: 2, bottom: 8 })
      }
      .width('100%')
      .constraintSize({ maxHeight: 380 })
      .scrollBar(BarState.Auto)

      Button(tr('我知道了', this.uiLocale), { type: ButtonType.Capsule })
        .width('100%')
        .height(44)
        .fontSize($r('sys.float.Body_L'))
        .fontWeight(FontWeight.Medium)
        .fontColor(Color.White)
        .backgroundColor(this.accent)
        .onClick(() => this.closeDialog())
    }
    .width('calc(100% - 40vp)')
    .constraintSize({ maxWidth: 480 })
    .padding(22)
    .backgroundColor($r('app.color.settings_group_surface'))
    .borderRadius(24)
    .border({ width: 0.5, color: $r('app.color.settings_group_edge') })
    .direction(isRtlLocale(this.uiLocale) ? Direction.Rtl : Direction.Ltr)
  }
}
