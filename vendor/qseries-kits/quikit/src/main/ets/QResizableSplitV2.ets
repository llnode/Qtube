// @qseries/quikit — Layer 1 State-V2 Smooth 2-Pane Resizable Split Workspace (@ComponentV2).
// Use QResizableSplitV2 inside @ComponentV2 parents so @BuilderParam slots execute inside V2
// ViewV2 render context and preserve full @Local / @Trace fine-grained reactivity!
// ZERO $r('app.*'): uses explicit color params with light/dark defaults from QThemeTokens.

import {
  clampSplitSidebarWidth,
  computeEffectiveSplitBounds,
  QLAYOUT_SPLIT_DEFAULT_WIDTH,
  QLAYOUT_SPLIT_MAX_WIDTH,
  QLAYOUT_SPLIT_MIN_WIDTH,
  QSplitBounds
} from './QLayoutPolicy';
import { DEFAULT_ACCENT_HEX, QThemePalette, resolveThemePalette } from './QThemeTokens';

@ComponentV2
struct QSplitDividerV2 {
  @Param accentColor: string = DEFAULT_ACCENT_HEX;
  @Param ruleColor: string = '#1A000000';
  @Param mutedColor: string = '#8E95A2';
  @Param raisedColor: string = '#EBEEF2';
  @Param accessibilityLabel: string = '';
  @Param onResizeStart: () => void = (): void => {};
  @Param onResize: (offset: number) => void = (): void => {};
  @Param onResizeEnd: () => void = (): void => {};
  @Param onResetDefault: () => void = (): void => {};

  @Local private dragging: boolean = false;
  @Local private hovered: boolean = false;
  private dragStartGlobalX: number = Number.NaN;

  private extractGlobalX(event: GestureEvent): number {
    if (event.fingerList !== undefined && event.fingerList.length > 0) {
      for (let i = 0; i < event.fingerList.length; i++) {
        const finger = event.fingerList[i];
        if (finger !== undefined && finger !== null && Number.isFinite(finger.globalX)) {
          return finger.globalX;
        }
      }
    }
    return Number.NaN;
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column() {}
        .width(this.dragging ? 2 : 0.8)
        .height('100%')
        .backgroundColor(this.dragging ? this.accentColor : this.ruleColor)

      Stack({ alignContent: Alignment.Center }) {
        Column() {}
          .width(2)
          .height(22)
          .borderRadius(1)
          .backgroundColor(this.dragging ? Color.White : this.mutedColor)
      }
      .width(12)
      .height(42)
      .borderRadius(6)
      .backgroundColor(
        this.dragging
          ? this.accentColor
          : (this.hovered ? this.ruleColor : this.raisedColor)
      )
    }
    .width(24)
    .height('100%')
    .backgroundColor(Color.Transparent)
    .accessibilityText(this.accessibilityLabel)
    .onHover((isHover: boolean) => {
      this.hovered = isHover;
    })
    .gesture(
      GestureGroup(
        GestureMode.Exclusive,
        PanGesture({ direction: PanDirection.Horizontal, distance: 1 })
          .onActionStart((event: GestureEvent) => {
            this.dragging = true;
            this.dragStartGlobalX = this.extractGlobalX(event);
            this.onResizeStart();
          })
          .onActionUpdate((event: GestureEvent) => {
            const currentGlobalX = this.extractGlobalX(event);
            const deltaX = Number.isFinite(this.dragStartGlobalX) && Number.isFinite(currentGlobalX)
              ? (currentGlobalX - this.dragStartGlobalX)
              : event.offsetX;
            this.onResize(deltaX);
          })
          .onActionEnd(() => {
            this.dragging = false;
            this.dragStartGlobalX = Number.NaN;
            this.onResizeEnd();
          })
          .onActionCancel(() => {
            this.dragging = false;
            this.dragStartGlobalX = Number.NaN;
            this.onResizeEnd();
          }),
        TapGesture({ count: 2 })
          .onAction(() => {
            this.onResetDefault();
          })
      )
    )
  }
}

/**
 * State-V2 native resizable 2-pane split workspace for Tablet / Foldable / PC screens.
 * Preserves V2 @Local / @Trace reactive bindings inside `sidebarContent` and `detailContent`.
 */
@ComponentV2
export struct QResizableSplitV2 {
  @Param showSideBar: boolean = true;
  @Param rightSide: boolean = false;
  @Param isRtl: boolean = false;
  @Param initialWidth: number = QLAYOUT_SPLIT_DEFAULT_WIDTH;
  @Param minWidth: number = QLAYOUT_SPLIT_MIN_WIDTH;
  @Param maxWidth: number = QLAYOUT_SPLIT_MAX_WIDTH;
  @Param minDetailWidth: number = 0;
  @Param defaultWidth: number = QLAYOUT_SPLIT_DEFAULT_WIDTH;
  @Param darkMode: boolean = false;
  @Param accentColor: string = DEFAULT_ACCENT_HEX;
  @Param ruleColor: string = '';
  @Param mutedColor: string = '';
  @Param raisedColor: string = '';
  @Param dividerLabel: string = '';
  @Param onWidthSettled: (width: number) => void = (): void => {};
  @BuilderParam sidebarContent: () => void = this.emptySlot;
  @BuilderParam detailContent: () => void = this.emptySlot;

  @Local private sideWidth: number = QLAYOUT_SPLIT_DEFAULT_WIDTH;
  @Local private availableWidth: number = 840;
  private dragStartWidth: number = QLAYOUT_SPLIT_DEFAULT_WIDTH;
  private settleTimer: number = -1;
  private alive: boolean = false;

  @Builder
  private emptySlot() {}

  private palette(): QThemePalette {
    return resolveThemePalette(this.darkMode, this.accentColor);
  }

  private resolvedRuleColor(): string {
    return this.ruleColor.length > 0 ? this.ruleColor : this.palette().ruleColor;
  }

  private resolvedMutedColor(): string {
    return this.mutedColor.length > 0 ? this.mutedColor : this.palette().textMuted;
  }

  private resolvedRaisedColor(): string {
    return this.raisedColor.length > 0 ? this.raisedColor : this.palette().raisedBackground;
  }

  @Monitor('initialWidth', 'minWidth', 'maxWidth')
  onInitialWidthChanged(): void {
    this.applyInitialWidth();
  }

  aboutToAppear(): void {
    this.alive = true;
    this.applyInitialWidth();
  }

  aboutToDisappear(): void {
    this.alive = false;
    if (this.settleTimer >= 0) {
      clearTimeout(this.settleTimer);
      this.settleTimer = -1;
    }
  }

  private effectiveBounds(): QSplitBounds {
    return computeEffectiveSplitBounds(
      this.availableWidth,
      this.minWidth,
      this.maxWidth,
      this.minDetailWidth > 0 ? this.minDetailWidth : undefined
    );
  }

  private applyInitialWidth(): void {
    const next = clampSplitSidebarWidth(this.initialWidth, this.minWidth, this.maxWidth);
    if (Math.abs(next - this.sideWidth) > 0.5) {
      this.sideWidth = next;
    }
  }

  private clampedSideWidth(): number {
    const bounds = this.effectiveBounds();
    return clampSplitSidebarWidth(this.sideWidth, bounds.minWidth, bounds.maxWidth);
  }

  private scheduleDragSettle(): void {
    if (!this.alive) {
      return;
    }
    if (this.settleTimer >= 0) {
      clearTimeout(this.settleTimer);
    }
    const settled = this.clampedSideWidth();
    this.settleTimer = setTimeout(() => {
      this.settleTimer = -1;
      if (this.alive) {
        this.onWidthSettled(settled);
      }
    }, 160);
  }

  private dragWidth(offset: number): void {
    const bounds = this.effectiveBounds();
    const raw = this.dragStartWidth + offset * (this.rightSide ? -1 : 1);
    this.sideWidth = clampSplitSidebarWidth(raw, bounds.minWidth, bounds.maxWidth);
    this.scheduleDragSettle();
  }

  private finishDrag(): void {
    if (this.settleTimer >= 0) {
      clearTimeout(this.settleTimer);
      this.settleTimer = -1;
    }
    const settled = this.clampedSideWidth();
    this.sideWidth = settled;
    if (this.alive) {
      this.onWidthSettled(settled);
    }
  }

  private resetWidth(): void {
    if (this.settleTimer >= 0) {
      clearTimeout(this.settleTimer);
      this.settleTimer = -1;
    }
    const bounds = this.effectiveBounds();
    const next = clampSplitSidebarWidth(this.defaultWidth, bounds.minWidth, bounds.maxWidth);
    this.sideWidth = next;
    if (this.alive) {
      this.onWidthSettled(next);
    }
  }

  build() {
    Stack() {
      Row() {
        if (this.showSideBar) {
          Column() {
            this.sidebarContent()
          }
          .width(this.clampedSideWidth())
          .height('100%')
          .clip(true)
          .direction(this.isRtl ? Direction.Rtl : Direction.Ltr)
        }

        Column() {
          this.detailContent()
        }
        .layoutWeight(1)
        .height('100%')
        .clip(true)
        .direction(this.isRtl ? Direction.Rtl : Direction.Ltr)
      }
      .width('100%')
      .height('100%')
      .direction(this.rightSide ? Direction.Rtl : Direction.Ltr)

      if (this.showSideBar) {
        QSplitDividerV2({
          accentColor: this.accentColor,
          ruleColor: this.resolvedRuleColor(),
          mutedColor: this.resolvedMutedColor(),
          raisedColor: this.resolvedRaisedColor(),
          accessibilityLabel: this.dividerLabel,
          onResizeStart: (): void => {
            this.dragStartWidth = this.clampedSideWidth();
          },
          onResize: (offset: number): void => this.dragWidth(offset),
          onResizeEnd: (): void => this.finishDrag(),
          onResetDefault: (): void => this.resetWidth()
        })
          .position({
            x: this.rightSide
              ? Math.max(0, this.availableWidth - this.clampedSideWidth() - 12)
              : Math.max(0, this.clampedSideWidth() - 12),
            y: 0
          })
      }
    }
    .width('100%')
    .height('100%')
    .direction(Direction.Ltr)
    .onAreaChange((_old: Area, area: Area) => {
      const w = Number(area.width);
      if (Number.isFinite(w) && w > 0 && Math.abs(w - this.availableWidth) > 0.5) {
        this.availableWidth = w;
      }
    })
  }
}
