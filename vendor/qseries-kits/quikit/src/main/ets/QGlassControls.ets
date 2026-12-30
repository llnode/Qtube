// @qseries/quikit — Layer 1 Atomic Liquid Glass Controls (@Component, V1/V2 safe).
// Powered by QGlassSurfaceModifier with automatic translucent + hairline rim fallback on
// unsupported / MaterialLevel.SMOOTH / MaterialState.DISABLE / API 24 devices.
// ZERO $r('app.*') references anywhere in this file.

import { uiMaterial } from '@kit.ArkUI';
import {
  getCachedGlassMaterial,
  getOverlayGlassMaterial,
  QGlassStyleLevel,
  QGlassSurfaceModifier
} from './QGlassMaterial';
import {
  contrastingForegroundHex,
  DEFAULT_ACCENT_HEX,
  QThemePalette,
  resolveThemePalette
} from './QThemeTokens';

/**
 * Circular Liquid Glass Icon Button usable in both V1 (@Component) and V2 (@ComponentV2) parents.
 */
@Component
export struct QGlassIconButton {
  @Prop symbol: Resource = $r('sys.symbol.plus');
  @Prop altSymbol: Resource | undefined = undefined;
  @Prop useAltSymbol: boolean = false;
  @Prop sizeVp: number = 40;
  @Prop iconSize: number = 19;
  @Prop filled: boolean = false;
  @Prop active: boolean = false;
  @Prop danger: boolean = false;
  @Prop busy: boolean = false;
  @Prop enabledState: boolean = true;
  @Prop darkMode: boolean = false;
  @Prop darkOverlay: boolean = false;
  @Prop interactive: boolean = true;
  @Prop applyShadow: boolean = false;
  @Prop glassStyle: QGlassStyleLevel = 'thin';
  @Prop accentColor: string = DEFAULT_ACCENT_HEX;
  @Prop accentFg: string = '';
  @Prop tintColor: string = '';
  @Prop inkColor: string = '';
  @Prop dangerColor: string = '';
  @Prop fallbackColor: string = '';
  @Prop rimColor: string = '';
  @Prop accessibilityLabel: string = '';
  onTap: () => void = () => {};

  private palette(): QThemePalette {
    return resolveThemePalette(this.darkMode, this.accentColor);
  }

  private safeSize(): number {
    return Number.isFinite(this.sizeVp) && this.sizeVp >= 24 ? Math.round(this.sizeVp) : 40;
  }

  private resolvedDangerColor(): string {
    return this.dangerColor.length > 0 ? this.dangerColor : this.palette().danger;
  }

  private resolvedAccentFg(): string {
    return this.accentFg.length > 0 ? this.accentFg : contrastingForegroundHex(this.accentColor);
  }

  private resolvedTint(): string {
    if (this.tintColor.length > 0) {
      return this.tintColor;
    }
    if (this.danger && this.filled) {
      return this.resolvedDangerColor();
    }
    if (this.filled) {
      return this.accentColor;
    }
    return '';
  }

  private resolvedIconColor(): ResourceColor {
    if (this.danger && this.filled) {
      return '#FFFFFF';
    }
    if (this.danger) {
      return this.resolvedDangerColor();
    }
    if (this.filled) {
      return this.resolvedAccentFg();
    }
    if (this.active) {
      return this.accentColor;
    }
    if (this.inkColor.length > 0) {
      return this.inkColor;
    }
    if (this.darkOverlay) {
      return '#FFFFFF';
    }
    return this.palette().glassInk;
  }

  private readonly surfaceMod: QGlassSurfaceModifier = new QGlassSurfaceModifier(
    (): uiMaterial.ImmersiveMaterial | undefined => this.resolveMaterial()
  );

  private resolveMaterial(): uiMaterial.ImmersiveMaterial | undefined {
    const tint = this.resolvedTint();
    if (this.darkOverlay && tint.length === 0) {
      return getOverlayGlassMaterial();
    }
    return getCachedGlassMaterial(
      this.glassStyle,
      this.interactive,
      this.applyShadow || this.filled,
      tint.length > 0 ? tint : undefined
    );
  }

  private syncedSurfaceModifier(): QGlassSurfaceModifier {
    const pal = this.palette();
    const tint = this.resolvedTint();
    const fallback = tint.length > 0
      ? tint
      : (this.fallbackColor.length > 0
        ? this.fallbackColor
        : (this.darkOverlay ? pal.overlayGlassFallback : pal.glassFallback));
    const rim = this.rimColor.length > 0
      ? this.rimColor
      : (this.darkOverlay ? pal.overlayGlassBorder : pal.glassBorder);
    const rimWidth = tint.length > 0 ? 0 : 0.75;
    return this.surfaceMod.updateAppearance(fallback, rim, rimWidth, true);
  }

  private resolvedSymbol(): Resource {
    if (this.useAltSymbol && this.altSymbol !== undefined) {
      return this.altSymbol;
    }
    return this.symbol;
  }

  build() {
    Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      if (this.busy) {
        LoadingProgress()
          .width(this.iconSize)
          .height(this.iconSize)
          .color(this.resolvedIconColor())
      } else {
        SymbolGlyph(this.resolvedSymbol())
          .fontSize(this.iconSize)
          .fontColor([this.resolvedIconColor()])
      }
    }
    .width(this.safeSize())
    .height(this.safeSize())
    .borderRadius(this.safeSize() / 2)
    .backgroundColor(Color.Transparent)
    .attributeModifier(this.syncedSurfaceModifier())
    .enabled(this.enabledState && !this.busy)
    .opacity(this.enabledState ? 1.0 : 0.45)
    .accessibilityText(this.accessibilityLabel)
    .onClick(() => {
      if (this.enabledState && !this.busy) {
        this.onTap();
      }
    })
  }
}

/**
 * Capsule Liquid Glass Pill Button usable in both V1 (@Component) and V2 (@ComponentV2) parents.
 */
@Component
export struct QGlassCapsuleButton {
  @Prop label: string = '';
  @Prop symbol: Resource | undefined = undefined;
  @Prop altSymbol: Resource | undefined = undefined;
  @Prop useAltSymbol: boolean = false;
  @Prop heightVp: number = 40;
  @Prop fontSize: number = 14;
  @Prop iconSize: number = 15;
  @Prop filled: boolean = false;
  @Prop active: boolean = false;
  @Prop danger: boolean = false;
  @Prop fillWidth: boolean = false;
  @Prop busy: boolean = false;
  @Prop enabledState: boolean = true;
  @Prop darkMode: boolean = false;
  @Prop darkOverlay: boolean = false;
  @Prop interactive: boolean = true;
  @Prop applyShadow: boolean = false;
  @Prop glassStyle: QGlassStyleLevel = 'thin';
  @Prop accentColor: string = DEFAULT_ACCENT_HEX;
  @Prop accentFg: string = '';
  @Prop tintColor: string = '';
  @Prop inkColor: string = '';
  @Prop dangerColor: string = '';
  @Prop fallbackColor: string = '';
  @Prop rimColor: string = '';
  @Prop accessibilityLabel: string = '';
  onTap: () => void = () => {};

  private palette(): QThemePalette {
    return resolveThemePalette(this.darkMode, this.accentColor);
  }

  private safeHeight(): number {
    return Number.isFinite(this.heightVp) && this.heightVp >= 28 ? Math.round(this.heightVp) : 40;
  }

  private resolvedDangerColor(): string {
    return this.dangerColor.length > 0 ? this.dangerColor : this.palette().danger;
  }

  private resolvedAccentFg(): string {
    return this.accentFg.length > 0 ? this.accentFg : contrastingForegroundHex(this.accentColor);
  }

  private resolvedTint(): string {
    if (this.tintColor.length > 0) {
      return this.tintColor;
    }
    if (this.danger && this.filled) {
      return this.resolvedDangerColor();
    }
    if (this.filled || this.active) {
      return this.accentColor;
    }
    return '';
  }

  private resolvedInk(): ResourceColor {
    if (this.danger && this.filled) {
      return '#FFFFFF';
    }
    if (this.danger) {
      return this.resolvedDangerColor();
    }
    if (this.filled || this.active) {
      return this.resolvedAccentFg();
    }
    if (this.inkColor.length > 0) {
      return this.inkColor;
    }
    if (this.darkOverlay) {
      return '#FFFFFF';
    }
    return this.palette().glassInk;
  }

  private readonly surfaceMod: QGlassSurfaceModifier = new QGlassSurfaceModifier(
    (): uiMaterial.ImmersiveMaterial | undefined => this.resolveMaterial()
  );

  private resolveMaterial(): uiMaterial.ImmersiveMaterial | undefined {
    const tint = this.resolvedTint();
    if (this.darkOverlay && tint.length === 0) {
      return getOverlayGlassMaterial();
    }
    return getCachedGlassMaterial(
      this.glassStyle,
      this.interactive,
      this.applyShadow || this.filled || this.active,
      tint.length > 0 ? tint : undefined
    );
  }

  private syncedSurfaceModifier(): QGlassSurfaceModifier {
    const pal = this.palette();
    const tint = this.resolvedTint();
    const fallback = tint.length > 0
      ? tint
      : (this.fallbackColor.length > 0
        ? this.fallbackColor
        : (this.darkOverlay ? pal.overlayGlassFallback : pal.glassFallback));
    const rim = this.rimColor.length > 0
      ? this.rimColor
      : (this.darkOverlay ? pal.overlayGlassBorder : pal.glassBorder);
    const rimWidth = tint.length > 0 ? 0 : 0.75;
    return this.surfaceMod.updateAppearance(fallback, rim, rimWidth, true);
  }

  build() {
    Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Row({ space: 6 }) {
        if (this.busy) {
          LoadingProgress()
            .width(this.iconSize)
            .height(this.iconSize)
            .color(this.resolvedInk())
        } else if (this.useAltSymbol && this.altSymbol !== undefined) {
          SymbolGlyph(this.altSymbol)
            .fontSize(this.iconSize)
            .fontColor([this.resolvedInk()])
        } else if (this.symbol !== undefined) {
          SymbolGlyph(this.symbol)
            .fontSize(this.iconSize)
            .fontColor([this.resolvedInk()])
        }
        if (this.label.length > 0) {
          Text(this.label)
            .fontSize(this.fontSize)
            .fontWeight(this.filled || this.active ? FontWeight.Bold : FontWeight.Medium)
            .fontColor(this.resolvedInk())
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
    }
    .width(this.fillWidth ? '100%' : 'auto')
    .height(this.safeHeight())
    .borderRadius(this.safeHeight() / 2)
    .constraintSize({ minWidth: this.safeHeight() })
    .padding({
      left: this.label.length > 0 ? 16 : 0,
      right: this.label.length > 0 ? 16 : 0
    })
    .backgroundColor(Color.Transparent)
    .attributeModifier(this.syncedSurfaceModifier())
    .enabled(this.enabledState && !this.busy)
    .opacity(this.enabledState ? 1.0 : 0.45)
    .accessibilityText(this.accessibilityLabel.length > 0 ? this.accessibilityLabel : this.label)
    .onClick(() => {
      if (this.enabledState && !this.busy) {
        this.onTap();
      }
    })
  }
}
