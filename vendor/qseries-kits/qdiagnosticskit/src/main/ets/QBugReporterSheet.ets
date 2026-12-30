// @qseries/qdiagnosticskit — HarmonyOS native bindSheet Bug Reporter UI.
// Built as a V1 @Component with strictly primitive @Prop & callback inputs so it embeds
// cleanly inside both V1 (@Component) and V2 (@ComponentV2) parent pages, with zero $r('app.*').

import { deviceInfo, pasteboard } from '@kit.BasicServicesKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import {
  BugAttachmentUploadResult,
  BugCategory,
  BugSeverity,
  BugUploadedAttachment,
  QBugReporter
} from './QBugReporter';
import { bugT, isBugReporterRtl } from './QBugReporterI18n';

interface CategoryChoice {
  value: BugCategory;
  labelKey: string;
  symbol: Resource;
}

interface SeverityChoice {
  value: BugSeverity;
  labelKey: string;
  dotColor: string;
}

const CATEGORY_CHOICES: CategoryChoice[] = [
  { value: 'ui', labelKey: 'cat_ui', symbol: $r('sys.symbol.paintpalette') },
  { value: 'crash', labelKey: 'cat_crash', symbol: $r('sys.symbol.exclamationmark_triangle_fill') },
  { value: 'network', labelKey: 'cat_network', symbol: $r('sys.symbol.wifi_slash') },
  { value: 'performance', labelKey: 'cat_performance', symbol: $r('sys.symbol.square_stack_3d') },
  { value: 'feature', labelKey: 'cat_feature', symbol: $r('sys.symbol.wrench_and_screwdriver') },
  { value: 'other', labelKey: 'cat_other', symbol: $r('sys.symbol.ellipsis_message') }
];

const SEVERITY_CHOICES: SeverityChoice[] = [
  { value: 'blocker', labelKey: 'sev_blocker', dotColor: '#E84026' },
  { value: 'high', labelKey: 'sev_high', dotColor: '#ED6F21' },
  { value: 'normal', labelKey: 'sev_normal', dotColor: '#0A59F7' },
  { value: 'low', labelKey: 'sev_low', dotColor: '#64748B' }
];

@Component
export struct QBugReporterSheet {
  @Prop appDisplayName: string = '';
  @Prop darkMode: boolean = false;
  @Prop accentColor: string = '#0A59F7';
  @Prop locale: string = '';
  /**
   * Explicit sheet container height (primitive string or number, e.g. '100%' or 640)
   * so this component interoperates cleanly with both V1 and V2 parents.
   */
  @Prop sheetHeight: string | number = '100%';
  @Prop bottomSafeInset: number = 0;
  @Prop rightSafeInset: number = 0;
  onClose: () => void = () => {};
  onSubmitted: (publicKey: string) => void = () => {};

  @State title: string = '';
  @State description: string = '';
  @State category: BugCategory = 'ui';
  @State severity: BugSeverity = 'normal';
  @State contact: string = '';
  @State includeDiagnostics: boolean = true;
  @State attachments: BugUploadedAttachment[] = [];
  @State uploading: boolean = false;
  @State submitting: boolean = false;
  @State errorText: string = '';
  @State createdKey: string = '';
  @State copiedTicket: boolean = false;

  private formScroller: Scroller = new Scroller();
  private disposed: boolean = false;
  private copyTimerId: number = -1;

  aboutToAppear(): void {
    this.disposed = false;
    const saved = QBugReporter.loadDraft();
    if (saved) {
      this.title = saved.title;
      this.description = saved.description;
      this.category = saved.category;
      this.severity = saved.severity;
      this.contact = saved.contact;
      this.includeDiagnostics = saved.includeDiagnostics;
      this.attachments = saved.attachments ? saved.attachments.slice() : [];
    }
  }

  aboutToDisappear(): void {
    this.disposed = true;
    if (this.copyTimerId >= 0) {
      clearTimeout(this.copyTimerId);
      this.copyTimerId = -1;
    }
    if (
      this.createdKey.length === 0 &&
      (this.title.trim().length > 0 || this.description.trim().length > 0 || this.attachments.length > 0)
    ) {
      QBugReporter.saveDraft({
        title: this.title,
        description: this.description,
        category: this.category,
        severity: this.severity,
        contact: this.contact,
        includeDiagnostics: this.includeDiagnostics,
        attachments: this.attachments.slice()
      });
    }
  }

  private effectiveLocale(): string {
    const raw = (this.locale || '').trim();
    if (raw.length > 0 && raw.toLowerCase() !== 'system') {
      return raw;
    }
    return QBugReporter.getCurrentLocale();
  }

  private isRtl(): boolean {
    return isBugReporterRtl(this.effectiveLocale());
  }

  private t(key: string, arg0: string = ''): string {
    return bugT(this.effectiveLocale(), key, arg0);
  }

  private resolvedAppName(): string {
    const clean = (this.appDisplayName || '').trim();
    return clean.length > 0 ? clean : this.t('app_default');
  }

  private sheetCanvasBg(): string {
    return this.darkMode ? '#0D0E12' : '#F1F3F5';
  }

  private cardBg(): string {
    return this.darkMode ? '#1C1E24' : '#FFFFFF';
  }

  private dockBg(): string {
    return this.darkMode ? '#15171C' : '#FFFFFF';
  }

  private textPrimary(): string {
    return this.darkMode ? '#F2F4F8' : '#182431';
  }

  private textSecondary(): string {
    return this.darkMode ? '#9BA3B4' : '#616B78';
  }

  private textTertiary(): string {
    return this.darkMode ? '#6F7788' : '#8A94A6';
  }

  private pillTrackBg(): string {
    return this.darkMode ? '#262933' : '#F1F3F5';
  }

  private controlFill(): string {
    return this.darkMode ? 'rgba(255, 255, 255, 0.09)' : 'rgba(0, 0, 0, 0.05)';
  }

  private dividerColor(): string {
    return this.darkMode ? 'rgba(255, 255, 255, 0.08)' : 'rgba(24, 36, 49, 0.08)';
  }

  private deviceSummary(): string {
    const model = (deviceInfo.marketName || deviceInfo.productModel || 'HarmonyOS').trim();
    const os = (deviceInfo.osFullName || '').trim();
    const diagParts: string[] = [model];
    if (os.length > 0) {
      diagParts.push(os);
    }
    const crumbs = QBugReporter.getBreadcrumbCount();
    const errs = QBugReporter.getCapturedErrorCount();
    if (errs > 0) {
      diagParts.push(this.t('errors_count', `${errs}`));
    } else if (crumbs > 0) {
      diagParts.push(this.t('events_count', `${crumbs}`));
    }
    return diagParts.join(' · ');
  }

  private isFormReady(): boolean {
    return !this.submitting && !this.uploading && this.title.trim().length >= 2;
  }

  private persistDraftSoon(): void {
    if (this.createdKey.length > 0) {
      return;
    }
    QBugReporter.saveDraft({
      title: this.title,
      description: this.description,
      category: this.category,
      severity: this.severity,
      contact: this.contact,
      includeDiagnostics: this.includeDiagnostics,
      attachments: this.attachments.slice()
    });
  }

  private copyCreatedKey(): void {
    if (this.createdKey.length === 0 || this.disposed) {
      return;
    }
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.createdKey);
      pasteboard.getSystemPasteboard().setDataSync(data);
      this.copiedTicket = true;
      if (this.copyTimerId >= 0) {
        clearTimeout(this.copyTimerId);
      }
      this.copyTimerId = setTimeout(() => {
        this.copyTimerId = -1;
        if (!this.disposed) {
          this.copiedTicket = false;
        }
      }, 1800);
    } catch (_) {
      // ignore pasteboard failure
    }
  }

  private async pickMedia(): Promise<void> {
    if (this.disposed) {
      return;
    }
    if (this.attachments.length >= 4) {
      this.errorText = this.t('err_max_attachments');
      this.formScroller.scrollEdge(Edge.Top);
      return;
    }
    this.errorText = '';
    try {
      const ready = await QBugReporter.ensureReady();
      if (this.disposed) {
        return;
      }
      if (!ready) {
        this.errorText = this.t('err_service_unavailable');
        this.formScroller.scrollEdge(Edge.Top);
        return;
      }
      const picker = new photoAccessHelper.PhotoViewPicker();
      const selectOpts = new photoAccessHelper.PhotoSelectOptions();
      selectOpts.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_VIDEO_TYPE;
      selectOpts.maxSelectNumber = Math.max(1, 4 - this.attachments.length);
      const result = await picker.select(selectOpts);
      if (this.disposed) {
        return;
      }
      if (!result || !result.photoUris || result.photoUris.length === 0) {
        return;
      }
      this.uploading = true;
      for (let i = 0; i < result.photoUris.length; i++) {
        if (this.disposed) {
          return;
        }
        const uri = result.photoUris[i];
        const mime = QBugReporter.detectMimeType(uri);
        const isVideo = mime.startsWith('video/');
        const cleanPath = uri.split('#')[0].split('?')[0];
        const parts = cleanPath.split('/');
        const name = parts.length > 0 && parts[parts.length - 1].length > 0
          ? parts[parts.length - 1]
          : (isVideo ? 'screen.mp4' : 'screenshot.jpg');
        const uploaded: BugAttachmentUploadResult = await QBugReporter.uploadAttachmentFromUri(
          uri,
          name,
          mime === 'application/octet-stream' ? 'image/jpeg' : mime
        );
        if (this.disposed) {
          return;
        }
        const nextItem: BugUploadedAttachment = {
          uri: uri,
          name: name,
          token: uploaded.upload_token,
          kind: uploaded.kind,
          sizeMb: Math.max(0.1, uploaded.file_size / (1024 * 1024)).toFixed(1)
        };
        this.attachments = this.attachments.concat([nextItem]);
        this.persistDraftSoon();
      }
    } catch (err) {
      if (this.disposed) {
        return;
      }
      const msg = err instanceof Error ? err.message : String(err);
      this.errorText = this.t('err_upload_failed', msg);
      this.formScroller.scrollEdge(Edge.Top);
    } finally {
      if (!this.disposed) {
        this.uploading = false;
      }
    }
  }

  private removeAttachmentByToken(token: string): void {
    const next: BugUploadedAttachment[] = [];
    for (let j = 0; j < this.attachments.length; j++) {
      if (this.attachments[j].token !== token) {
        next.push(this.attachments[j]);
      }
    }
    this.attachments = next;
    this.persistDraftSoon();
  }

  private async submit(): Promise<void> {
    if (this.disposed || this.submitting || this.uploading) {
      return;
    }
    if (this.title.trim().length < 2) {
      this.errorText = this.t('err_summary_too_short');
      this.formScroller.scrollEdge(Edge.Top);
      return;
    }
    this.errorText = '';
    this.submitting = true;
    try {
      const ready = await QBugReporter.ensureReady();
      if (this.disposed) {
        return;
      }
      if (!ready) {
        this.errorText = this.t('err_service_unavailable');
        this.formScroller.scrollEdge(Edge.Top);
        return;
      }
      const tokens: string[] = [];
      for (let i = 0; i < this.attachments.length; i++) {
        tokens.push(this.attachments[i].token);
      }
      const res = await QBugReporter.submit({
        title: this.title.trim(),
        description: this.description.trim(),
        category: this.category,
        severity: this.severity,
        reporterContact: this.contact.trim(),
        attachmentTokens: tokens,
        includeDiagnostics: this.includeDiagnostics
      });
      if (this.disposed) {
        return;
      }
      this.createdKey = res.public_key;
      this.onSubmitted(res.public_key);
    } catch (err) {
      if (this.disposed) {
        return;
      }
      const msg = err instanceof Error ? err.message : String(err);
      this.errorText = this.t('err_submit_failed', msg);
      this.formScroller.scrollEdge(Edge.Top);
    } finally {
      if (!this.disposed) {
        this.submitting = false;
      }
    }
  }

  @Builder
  private CategoryChip(item: CategoryChoice) {
    Row({ space: 6 }) {
      SymbolGlyph(item.symbol)
        .fontSize(14)
        .fontColor([this.category === item.value ? Color.White : this.textSecondary()])
      Text(this.t(item.labelKey))
        .fontSize(13)
        .fontWeight(this.category === item.value ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.category === item.value ? Color.White : this.textPrimary())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .layoutWeight(1)
    .height(38)
    .padding({ left: 10, right: 10 })
    .borderRadius(19)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.category === item.value ? this.accentColor : this.pillTrackBg())
    .onClick(() => {
      this.category = item.value;
      this.persistDraftSoon();
    })
  }

  build() {
    Flex({ direction: FlexDirection.Column }) {
      // 1. Native Sheet Header (RTL-aware padding)
      Row({ space: 12 }) {
        Column({ space: 2 }) {
          Text(this.t('sheet_title'))
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.textPrimary())
          Text(this.t('sheet_subtitle', this.resolvedAppName()))
            .fontSize(12)
            .fontColor(this.textSecondary())
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Button({ type: ButtonType.Circle, stateEffect: true }) {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(16)
            .fontColor([this.textPrimary()])
        }
        .width(38)
        .height(38)
        .backgroundColor(this.controlFill())
        .onClick(() => this.onClose())
      }
      .width('100%')
      .padding(this.isRtl()
        ? {
            left: 16 + this.rightSafeInset,
            right: 20,
            top: this.rightSafeInset > 0 ? 10 : 14,
            bottom: 12
          }
        : {
            left: 20,
            right: 16 + this.rightSafeInset,
            top: this.rightSafeInset > 0 ? 10 : 14,
            bottom: 12
          })
      .flexShrink(0)

      if (this.createdKey.length > 0) {
        // 2A. Success View
        Scroll() {
          Column({ space: 16 }) {
            Column() {
              SymbolGlyph($r('sys.symbol.checkmark_shield'))
                .fontSize(34)
                .fontColor(['#0FA958'])
            }
            .width(68)
            .height(68)
            .borderRadius(34)
            .backgroundColor(this.darkMode ? 'rgba(15, 169, 88, 0.16)' : 'rgba(15, 169, 88, 0.12)')
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
            .margin({ top: 18 })

            Text(this.t('submitted_title'))
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.textPrimary())

            Row({ space: 8 }) {
              Text(this.t('ticket_id'))
                .fontSize(12.5)
                .fontColor(this.textSecondary())
              Text(this.createdKey)
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.accentColor)
              Row({ space: 4 }) {
                SymbolGlyph(this.copiedTicket ? $r('sys.symbol.checkmark') : $r('sys.symbol.rectangle_on_rectangle'))
                  .fontSize(13)
                  .fontColor([this.copiedTicket ? '#0FA958' : this.textSecondary()])
                Text(this.copiedTicket ? this.t('copied') : this.t('copy'))
                  .fontSize(12)
                  .fontColor(this.copiedTicket ? '#0FA958' : this.textSecondary())
              }
              .padding({ left: 8, right: 8, top: 4, bottom: 4 })
              .borderRadius(12)
              .backgroundColor(this.controlFill())
              .onClick(() => this.copyCreatedKey())
            }
            .padding(this.isRtl()
              ? { left: 10, right: 14, top: 8, bottom: 8 }
              : { left: 14, right: 10, top: 8, bottom: 8 })
            .backgroundColor(this.cardBg())
            .borderRadius(20)

            Text(this.t('submitted_desc'))
              .fontSize(13.5)
              .lineHeight(21)
              .textAlign(TextAlign.Center)
              .fontColor(this.textSecondary())
              .padding({ left: 16, right: 16 })
          }
          .width('100%')
          .padding({ left: 20, right: 20, bottom: 24 })
          .alignItems(HorizontalAlign.Center)
        }
        .width('100%')
        .flexGrow(1)
        .flexShrink(1)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })

        Column() {
          Button(this.t('done'), { type: ButtonType.Capsule, stateEffect: true })
            .width('100%')
            .height(44)
            .fontSize(15.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(Color.White)
            .backgroundColor(this.accentColor)
            .onClick(() => this.onClose())
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 12, bottom: Math.max(18, this.bottomSafeInset + 10) })
        .backgroundColor(this.dockBg())
        .border({ width: { top: 0.5 }, color: this.dividerColor() })
        .flexShrink(0)
      } else {
        // 2B. Scrollable Grouped Inset Cards
        Scroll(this.formScroller) {
          Column({ space: 12 }) {
            if (this.errorText.length > 0) {
              Row({ space: 8 }) {
                SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
                  .fontSize(16)
                  .fontColor(['#E84026'])
                Text(this.errorText)
                  .fontSize(13)
                  .fontColor('#E84026')
                  .layoutWeight(1)
                  .lineHeight(18)
              }
              .width('100%')
              .padding({ left: 14, right: 14, top: 11, bottom: 11 })
              .backgroundColor(this.darkMode ? 'rgba(232, 64, 38, 0.16)' : 'rgba(232, 64, 38, 0.09)')
              .borderRadius(16)
            }

            // Card 1: Category + Severity
            Column({ space: 14 }) {
              Column({ space: 8 }) {
                Text(this.t('category_label'))
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.textSecondary())
                  .width('100%')

                Column({ space: 8 }) {
                  Row({ space: 8 }) {
                    this.CategoryChip(CATEGORY_CHOICES[0])
                    this.CategoryChip(CATEGORY_CHOICES[1])
                    this.CategoryChip(CATEGORY_CHOICES[2])
                  }.width('100%')

                  Row({ space: 8 }) {
                    this.CategoryChip(CATEGORY_CHOICES[3])
                    this.CategoryChip(CATEGORY_CHOICES[4])
                    this.CategoryChip(CATEGORY_CHOICES[5])
                  }.width('100%')
                }
                .width('100%')
              }
              .width('100%')

              Divider().strokeWidth(0.5).color(this.dividerColor())

              Column({ space: 8 }) {
                Text(this.t('severity_label'))
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.textSecondary())
                  .width('100%')

                Row({ space: 3 }) {
                  ForEach(SEVERITY_CHOICES, (item: SeverityChoice) => {
                    Row({ space: 5 }) {
                      Column()
                        .width(6)
                        .height(6)
                        .borderRadius(3)
                        .backgroundColor(item.dotColor)
                      Text(this.t(item.labelKey))
                        .fontSize(13)
                        .fontWeight(this.severity === item.value ? FontWeight.Medium : FontWeight.Normal)
                        .fontColor(this.severity === item.value ? this.textPrimary() : this.textSecondary())
                    }
                    .layoutWeight(1)
                    .height(34)
                    .borderRadius(17)
                    .justifyContent(FlexAlign.Center)
                    .backgroundColor(
                      this.severity === item.value
                        ? (this.darkMode ? '#353844' : '#FFFFFF')
                        : Color.Transparent
                    )
                    .shadow(this.severity === item.value && !this.darkMode
                      ? { radius: 4, color: 'rgba(0, 0, 0, 0.08)', offsetY: 1 }
                      : { radius: 0, color: Color.Transparent })
                    .onClick(() => {
                      this.severity = item.value;
                      this.persistDraftSoon();
                    })
                  }, (item: SeverityChoice) => `sev-${item.value}`)
                }
                .width('100%')
                .padding(3)
                .backgroundColor(this.pillTrackBg())
                .borderRadius(20)
              }
              .width('100%')
            }
            .width('100%')
            .padding(16)
            .backgroundColor(this.cardBg())
            .borderRadius(20)

            // Card 2: Summary + Description
            Column() {
              Row({ space: 8 }) {
                Text(this.t('summary_label'))
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.textSecondary())
                Text('*')
                  .fontSize(13)
                  .fontColor('#E84026')
                Blank()
                Text(`${this.title.length}/120`)
                  .fontSize(11.5)
                  .fontColor(this.textTertiary())
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 2 })

              TextInput({
                placeholder: this.t('summary_placeholder'),
                text: this.title
              })
                .height(44)
                .maxLength(120)
                .fontSize(15)
                .fontColor(this.textPrimary())
                .placeholderColor(this.textTertiary())
                .backgroundColor(Color.Transparent)
                .padding({ left: 16, right: 16 })
                .enterKeyType(EnterKeyType.Next)
                .onChange((val: string) => {
                  this.title = val;
                  if (this.errorText.length > 0 && val.trim().length >= 2) {
                    this.errorText = '';
                  }
                  this.persistDraftSoon();
                })

              Divider()
                .strokeWidth(0.5)
                .color(this.dividerColor())
                .margin({ left: 16, right: 16 })

              TextArea({
                placeholder: this.t('desc_placeholder'),
                text: this.description
              })
                .height(104)
                .maxLength(4000)
                .fontSize(14)
                .fontColor(this.textPrimary())
                .placeholderColor(this.textTertiary())
                .backgroundColor(Color.Transparent)
                .padding({ left: 16, right: 16, top: 10, bottom: 12 })
                .onChange((val: string) => {
                  this.description = val;
                  this.persistDraftSoon();
                })
            }
            .width('100%')
            .backgroundColor(this.cardBg())
            .borderRadius(20)

            // Card 3: Screenshots & Screen Recordings (token-based delete, RTL-aware margins)
            Column({ space: 10 }) {
              Row() {
                Text(this.t('media_label'))
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.textSecondary())
                Blank()
                Text(this.t('media_hint', `${this.attachments.length}`))
                  .fontSize(11.5)
                  .fontColor(this.textTertiary())
              }
              .width('100%')

              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(this.attachments, (item: BugUploadedAttachment) => {
                  Stack({ alignContent: Alignment.TopEnd }) {
                    if (item.kind === 'image') {
                      Image(item.uri)
                        .width(74)
                        .height(74)
                        .borderRadius(14)
                        .objectFit(ImageFit.Cover)
                        .border({ width: 0.5, color: this.dividerColor() })
                    } else {
                      Column({ space: 4 }) {
                        SymbolGlyph($r('sys.symbol.play_fill'))
                          .fontSize(18)
                          .fontColor([Color.White])
                        Text(`${item.sizeMb}M`)
                          .fontSize(10.5)
                          .fontColor('#E2E8F0')
                      }
                      .width(74)
                      .height(74)
                      .borderRadius(14)
                      .backgroundColor('#1E293B')
                      .justifyContent(FlexAlign.Center)
                      .alignItems(HorizontalAlign.Center)
                    }

                    Button({ type: ButtonType.Circle, stateEffect: true }) {
                      SymbolGlyph($r('sys.symbol.xmark'))
                        .fontSize(10)
                        .fontColor([Color.White])
                    }
                    .width(20)
                    .height(20)
                    .backgroundColor('rgba(0, 0, 0, 0.65)')
                    .margin(this.isRtl() ? { top: 4, left: 4 } : { top: 4, right: 4 })
                    .onClick(() => this.removeAttachmentByToken(item.token))
                  }
                  .margin(this.isRtl() ? { left: 10, bottom: 8 } : { right: 10, bottom: 8 })
                }, (item: BugUploadedAttachment) => item.token)

                if (this.attachments.length < 4) {
                  Column({ space: 4 }) {
                    if (this.uploading) {
                      LoadingProgress().width(20).height(20).color(this.accentColor)
                      Text(this.t('uploading'))
                        .fontSize(10.5)
                        .fontColor(this.textSecondary())
                    } else {
                      SymbolGlyph($r('sys.symbol.plus'))
                        .fontSize(20)
                        .fontColor([this.textSecondary()])
                      Text(this.t('add'))
                        .fontSize(11.5)
                        .fontColor(this.textSecondary())
                    }
                  }
                  .width(74)
                  .height(74)
                  .borderRadius(14)
                  .backgroundColor(this.pillTrackBg())
                  .border({ width: 1, style: BorderStyle.Dashed, color: this.dividerColor() })
                  .justifyContent(FlexAlign.Center)
                  .alignItems(HorizontalAlign.Center)
                  .margin({ bottom: 8 })
                  .onClick(() => {
                    if (!this.uploading) {
                      this.pickMedia();
                    }
                  })
                }
              }
              .width('100%')
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 14, bottom: 10 })
            .backgroundColor(this.cardBg())
            .borderRadius(20)

            // Card 4: Contact & Diagnostics Switch
            Column() {
              Row({ space: 8 }) {
                Text(this.t('contact_label'))
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.textSecondary())
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 2 })

              TextInput({
                placeholder: this.t('contact_placeholder'),
                text: this.contact
              })
                .height(44)
                .maxLength(160)
                .fontSize(14)
                .fontColor(this.textPrimary())
                .placeholderColor(this.textTertiary())
                .backgroundColor(Color.Transparent)
                .padding({ left: 16, right: 16 })
                .onChange((val: string) => {
                  this.contact = val;
                  this.persistDraftSoon();
                })

              Divider()
                .strokeWidth(0.5)
                .color(this.dividerColor())
                .margin({ left: 16, right: 16 })

              Row({ space: 12 }) {
                Column({ space: 3 }) {
                  Text(this.t('attach_diag_label'))
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.textPrimary())
                  Text(this.deviceSummary())
                    .fontSize(11.5)
                    .fontColor(this.textSecondary())
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Toggle({ type: ToggleType.Switch, isOn: this.includeDiagnostics })
                  .selectedColor(this.accentColor)
                  .onChange((isOn: boolean) => {
                    this.includeDiagnostics = isOn;
                    this.persistDraftSoon();
                  })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 12, bottom: 14 })
              .alignItems(VerticalAlign.Center)
            }
            .width('100%')
            .backgroundColor(this.cardBg())
            .borderRadius(20)
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 4, bottom: 16 })
        }
        .width('100%')
        .flexGrow(1)
        .flexShrink(1)
        .constraintSize({ minHeight: 160 })
        .align(Alignment.Top)
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })

        // 3. Sticky Bottom Action Dock
        Column({ space: 8 }) {
          Button({ type: ButtonType.Capsule, stateEffect: true }) {
            Row({ space: 8 }) {
              if (this.submitting) {
                LoadingProgress().width(16).height(16).color(Color.White)
              }
              Text(
                this.submitting
                  ? this.t('submitting_btn')
                  : this.uploading
                    ? this.t('uploading_btn')
                    : this.t('submit_btn')
              )
                .fontSize(15.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(Color.White)
            }
          }
          .width('100%')
          .height(44)
          .backgroundColor(this.accentColor)
          .opacity(this.isFormReady() ? 1 : 0.62)
          .onClick(() => this.submit())
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 12, bottom: Math.max(16, this.bottomSafeInset + 10) })
        .backgroundColor(this.dockBg())
        .border({ width: { top: 0.5 }, color: this.dividerColor() })
        .flexShrink(0)
      }
    }
    .width('100%')
    .height(this.sheetHeight)
    .backgroundColor(this.sheetCanvasBg())
    .direction(this.isRtl() ? Direction.Rtl : Direction.Ltr)
  }
}
