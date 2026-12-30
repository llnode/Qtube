// @qseries/quikit — Layer 1 Atomic Settings Primitives (@Component, V1/V2 safe).
// ZERO $r('app.*'): explicit darkMode / color token props + RTL chevron/divider mirroring.

import { commonT } from '@qseries/qlocalizationkit';
import { QGlassIconButton } from './QGlassControls';
import { QGlassStyleLevel } from './QGlassMaterial';
import {
  accentTintHex,
  DEFAULT_ACCENT_HEX,
  QThemePalette,
  resolveThemePalette
} from './QThemeTokens';

export { SETTINGS_CARD_RADIUS, SETTINGS_MAX_WIDTH } from './QThemeTokens';

/**
 * Grouped settings section header label.
 */
@Component
export struct QSettingSectionHeader {
  @Prop title: string = '';
  @Prop darkMode: boolean = false;
  @Prop textColor: string = '';
  @Prop topPadding: number = 18;
  @Prop bottomPadding: number = 8;
  @Prop horizontalPadding: number = 16;
  @Prop uppercase: boolean = false;

  private resolvedTextColor(): string {
    if (this.textColor.length > 0) {
      return this.textColor;
    }
    return resolveThemePalette(this.darkMode).textSecondary;
  }

  private displayTitle(): string {
    return this.uppercase ? this.title.toUpperCase() : this.title;
  }

  build() {
    Row() {
      Text(this.displayTitle())
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.resolvedTextColor())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .padding({
      top: this.topPadding,
      bottom: this.bottomPadding,
      left: this.horizontalPadding,
      right: this.horizontalPadding
    })
    .alignItems(VerticalAlign.Center)
  }
}

/**
 * Standard settings navigation / action row with optional leading symbol, subtitle,
 * trailing value, selected highlight tint, danger styling, and RTL-aware chevron/divider.
 */
@Component
export struct QSettingRow {
  @Prop symbol: Resource | undefined = undefined;
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop value: string = '';
  @Prop showArrow: boolean = true;
  @Prop showDivider: boolean = true;
  @Prop valueHighlight: boolean = false;
  @Prop selected: boolean = false;
  @Prop danger: boolean = false;
  @Prop isRtl: boolean = false;
  @Prop darkMode: boolean = false;
  @Prop accentColor: string = DEFAULT_ACCENT_HEX;
  @Prop textColor: string = '';
  @Prop secondaryTextColor: string = '';
  @Prop valueColor: string = '';
  @Prop ruleColor: string = '';
  @Prop chevronColor: string = '';
  @Prop dangerColor: string = '';
  @Prop highlightColor: string = '';
  onTap: () => void = () => {};

  private palette(): QThemePalette {
    return resolveThemePalette(this.darkMode, this.accentColor);
  }

  private resolvedPrimaryColor(): string {
    const pal = this.palette();
    if (this.danger) {
      return this.dangerColor.length > 0 ? this.dangerColor : pal.danger;
    }
    if (this.selected) {
      return this.accentColor;
    }
    return this.textColor.length > 0 ? this.textColor : pal.textPrimary;
  }

  private resolvedSecondaryColor(): string {
    return this.secondaryTextColor.length > 0
      ? this.secondaryTextColor
      : this.palette().textSecondary;
  }

  private resolvedValueColor(): string {
    const pal = this.palette();
    if (this.valueColor.length > 0) {
      return this.valueColor;
    }
    if (this.valueHighlight) {
      return this.highlightColor.length > 0 ? this.highlightColor : pal.success;
    }
    if (this.selected) {
      return this.accentColor;
    }
    return this.resolvedSecondaryColor();
  }

  private resolvedChevronColor(): string {
    if (this.selected) {
      return this.accentColor;
    }
    return this.chevronColor.length > 0 ? this.chevronColor : this.palette().chevronColor;
  }

  private resolvedRuleColor(): string {
    return this.ruleColor.length > 0 ? this.ruleColor : this.palette().ruleColor;
  }

  private selectedBg(): ResourceColor {
    if (!this.selected) {
      return Color.Transparent;
    }
    return accentTintHex(this.accentColor, this.darkMode ? '26' : '1A');
  }

  build() {
    Column() {
      Row({ space: 12 }) {
        if (this.symbol !== undefined) {
          Column() {
            SymbolGlyph(this.symbol)
              .fontSize(21)
              .fontColor([this.resolvedPrimaryColor()])
          }
          .width(24)
          .height(24)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .accessibilityLevel('no-hide-descendants')
        }

        Column({ space: 2 }) {
          Text(this.title)
            .fontSize(15.5)
            .fontWeight(this.selected ? FontWeight.Bold : FontWeight.Medium)
            .fontColor(this.resolvedPrimaryColor())
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.subtitle.length > 0) {
            Text(this.subtitle)
              .fontSize(11.5)
              .fontColor(this.resolvedSecondaryColor())
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        if (this.value.length > 0) {
          Text(this.value)
            .fontSize(13)
            .fontColor(this.resolvedValueColor())
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: '42%' })
        }

        if (this.showArrow) {
          // HarmonyOS auto-mirrors sys.symbol.chevron_right to '<' under Direction.Rtl;
          // swapping to chevron_left manually causes double-mirroring back to '>'.
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(13)
            .fontColor([this.resolvedChevronColor()])
        }
      }
      .width('100%')
      .constraintSize({ minHeight: 52 })
      .padding({
        left: 16,
        right: 16,
        top: this.subtitle.length > 0 ? 13 : 12,
        bottom: this.subtitle.length > 0 ? 13 : 12
      })
      .backgroundColor(this.selectedBg())
      .alignItems(VerticalAlign.Center)
      .onClick(() => this.onTap())

      if (this.showDivider) {
        Divider()
          .color(this.resolvedRuleColor())
          .strokeWidth(0.5)
          .margin(this.isRtl
            ? { left: 16, right: this.symbol !== undefined ? 52 : 16 }
            : { left: this.symbol !== undefined ? 52 : 16, right: 16 })
      }
    }
    .width('100%')
    .direction(this.isRtl ? Direction.Rtl : Direction.Ltr)
  }
}

/**
 * Single-select / checkmark settings choice row with optional leading symbol & RTL divider inset.
 */
@Component
export struct QSettingChoiceRow {
  @Prop symbol: Resource | undefined = undefined;
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop selected: boolean = false;
  @Prop showDivider: boolean = true;
  @Prop isRtl: boolean = false;
  @Prop darkMode: boolean = false;
  @Prop accentColor: string = DEFAULT_ACCENT_HEX;
  @Prop textColor: string = '';
  @Prop secondaryTextColor: string = '';
  @Prop ruleColor: string = '';
  onSelect: () => void = () => {};

  private palette(): QThemePalette {
    return resolveThemePalette(this.darkMode, this.accentColor);
  }

  private resolvedTextColor(): string {
    return this.textColor.length > 0 ? this.textColor : this.palette().textPrimary;
  }

  private resolvedSecondaryColor(): string {
    return this.secondaryTextColor.length > 0
      ? this.secondaryTextColor
      : this.palette().textSecondary;
  }

  private resolvedRuleColor(): string {
    return this.ruleColor.length > 0 ? this.ruleColor : this.palette().ruleColor;
  }

  build() {
    Column() {
      Row({ space: 12 }) {
        if (this.symbol !== undefined) {
          Column() {
            SymbolGlyph(this.symbol)
              .fontSize(21)
              .fontColor([this.resolvedTextColor()])
          }
          .width(24)
          .height(24)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .accessibilityLevel('no-hide-descendants')
        }

        Column({ space: 2 }) {
          Text(this.title)
            .fontSize(15.5)
            .fontWeight(this.selected ? FontWeight.Bold : FontWeight.Medium)
            .fontColor(this.resolvedTextColor())
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.subtitle.length > 0) {
            Text(this.subtitle)
              .fontSize(12)
              .fontColor(this.resolvedSecondaryColor())
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        if (this.selected) {
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(15)
            .fontColor([this.accentColor])
            .accessibilityLevel('no')
        }
      }
      .width('100%')
      .constraintSize({ minHeight: 50 })
      .padding({
        left: 16,
        right: 16,
        top: this.subtitle.length > 0 ? 13 : 12,
        bottom: this.subtitle.length > 0 ? 13 : 12
      })
      .alignItems(VerticalAlign.Center)
      .onClick(() => this.onSelect())

      if (this.showDivider) {
        Divider()
          .color(this.resolvedRuleColor())
          .strokeWidth(0.5)
          .margin(this.isRtl
            ? { left: 16, right: this.symbol !== undefined ? 52 : 16 }
            : { left: this.symbol !== undefined ? 52 : 16, right: 16 })
      }
    }
    .width('100%')
    .direction(this.isRtl ? Direction.Rtl : Direction.Ltr)
  }
}

/**
 * Unified settings subpage header with Liquid Glass (or plain textual) RTL-mirrored back button.
 */
@Component
export struct QSettingSubpageHeader {
  @Prop title: string = '';
  @Prop topInset: number = 0;
  @Prop isPcMode: boolean = false;
  @Prop isRtl: boolean = false;
  @Prop darkMode: boolean = false;
  @Prop locale: string = 'en-US';
  @Prop backLabel: string = '';
  @Prop useGlassBackButton: boolean = true;
  @Prop accentColor: string = DEFAULT_ACCENT_HEX;
  @Prop backgroundColorHex: string = '';
  @Prop textColor: string = '';
  @Prop glassFallbackColor: string = '';
  @Prop glassBorderColor: string = '';
  @Prop glassStyle: QGlassStyleLevel = 'thin';
  onBack: () => void = () => {};

  private palette(): QThemePalette {
    return resolveThemePalette(this.darkMode, this.accentColor);
  }

  private resolvedBackLabel(): string {
    if (this.backLabel.length > 0) {
      return this.backLabel;
    }
    return commonT(this.locale, 'back');
  }

  private resolvedBgColor(): string {
    return this.backgroundColorHex.length > 0
      ? this.backgroundColorHex
      : this.palette().pageBackground;
  }

  private resolvedTextColor(): string {
    return this.textColor.length > 0 ? this.textColor : this.palette().textPrimary;
  }

  private effectiveTopInset(): number {
    return this.isPcMode ? 0 : Math.max(0, this.topInset);
  }

  build() {
    Row({ space: 12 }) {
      if (this.useGlassBackButton) {
        // HarmonyOS auto-mirrors sys.symbol.chevron_left to '>' under Direction.Rtl.
        QGlassIconButton({
          symbol: $r('sys.symbol.chevron_left'),
          sizeVp: 38,
          iconSize: 18,
          darkMode: this.darkMode,
          accentColor: this.accentColor,
          inkColor: this.resolvedTextColor(),
          fallbackColor: this.glassFallbackColor,
          rimColor: this.glassBorderColor,
          glassStyle: this.glassStyle,
          accessibilityLabel: this.resolvedBackLabel(),
          onTap: () => this.onBack()
        })
      } else {
        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          SymbolGlyph($r('sys.symbol.chevron_left'))
            .fontSize(20)
            .fontColor([this.resolvedTextColor()])
        }
        .width(40)
        .height(40)
        .backgroundColor(Color.Transparent)
        .accessibilityText(this.resolvedBackLabel())
        .onClick(() => this.onBack())
      }

      Text(this.title)
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.resolvedTextColor())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .direction(this.isRtl ? Direction.Rtl : Direction.Ltr)
    .height(this.effectiveTopInset() + 56)
    .padding({
      top: this.effectiveTopInset() + 4,
      left: 16,
      right: 16,
      bottom: 6
    })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.resolvedBgColor())
  }
}
