// @qseries/quikit — Layer 1 Smooth 2-Pane Resizable Split Workspace (@Component, V1/V2 safe).
// ZERO $r('app.*'): uses explicit color props with light/dark defaults from QThemeTokens.

import {
  clampSplitSidebarWidth,
  computeEffectiveSplitBounds,
  QLAYOUT_SPLIT_DEFAULT_WIDTH,
  QLAYOUT_SPLIT_MAX_WIDTH,
  QLAYOUT_SPLIT_MIN_WIDTH,
  QSplitBounds
} from './QLayoutPolicy';
import { DEFAULT_ACCENT_HEX, QThemePalette, resolveThemePalette } from './QThemeTokens';

/**
 * Single layout node + single horizontal PanGesture for the split divider & grip pill,
 * keeping drag frames smooth without re-rendering parent panes.
 */
@Component
struct QSplitDivider {
  @Prop accentColor: string = DEFAULT_ACCENT_HEX;
  @Prop ruleColor: string = '#1A000000';
  @Prop mutedColor: string = '#8E95A2';
  @Prop raisedColor: string = '#EBEEF2';
  @Prop accessibilityLabel: string = '';
  @Prop dividerId: string = 'qseries-split-divider';
  onResizeStart: () => void = () => {};
  onResize: (offset: number) => void = () => {};
  onResizeEnd: () => void = () => {};
  onResetDefault: () => void = () => {};

  @State private dragging: boolean = false;
  @State private hovered: boolean = false;
  private dragStartGlobalX: number = Number.NaN;

  private resolvedDividerId(): string {
    return this.dividerId.length > 0 ? this.dividerId : 'qseries-split-divider';
  }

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
        .id(`${this.resolvedDividerId()}-line`)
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
      .id(`${this.resolvedDividerId()}-handle`)
      .width(12)
      .height(42)
      .borderRadius(6)
      .backgroundColor(
        this.dragging
          ? this.accentColor
          : (this.hovered ? this.ruleColor : this.raisedColor)
      )
    }
    .id(this.resolvedDividerId())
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
 * Resizable 2-pane split workspace for Tablet / Foldable / PC screens.
 * Embeddable inside both V1 (@Component) and V2 (@ComponentV2) parent views.
 */
@Component
export struct QResizableSplit {
  @Prop @Watch('onPaneKeyChanged') paneKey: string = '';
  @Prop showSideBar: boolean = true;
  @Prop rightSide: boolean = false;
  @Prop isRtl: boolean = false;
  @Prop @Watch('onInitialWidthChanged') initialWidth: number = QLAYOUT_SPLIT_DEFAULT_WIDTH;
  @Prop @Watch('onInitialWidthChanged') minWidth: number = QLAYOUT_SPLIT_MIN_WIDTH;
  @Prop @Watch('onInitialWidthChanged') maxWidth: number = QLAYOUT_SPLIT_MAX_WIDTH;
  @Prop minDetailWidth: number = 0;
  @Prop defaultWidth: number = QLAYOUT_SPLIT_DEFAULT_WIDTH;
  @Prop rightInset: number = 0;
  @Prop fallbackAvailableWidth: number = 0;
  @Prop dividerZIndex: number = 6;
  @Prop darkMode: boolean = false;
  @Prop accentColor: string = DEFAULT_ACCENT_HEX;
  @Prop ruleColor: string = '';
  @Prop mutedColor: string = '';
  @Prop raisedColor: string = '';
  @Prop dividerLabel: string = '';
  @Prop dividerId: string = 'qseries-split-divider';
  onWidthSettled: (width: number, paneKey: string) => void = () => {};
  @BuilderParam sidebarContent: () => void = this.emptySlot;
  @BuilderParam detailContent: () => void = this.emptySlot;

  @State private sideWidth: number = QLAYOUT_SPLIT_DEFAULT_WIDTH;
  @State private availableWidth: number = 0;
  private dragStartWidth: number = QLAYOUT_SPLIT_DEFAULT_WIDTH;
  private dragPaneKey: string = '';
  private dragActive: boolean = false;
  private dragCancelled: boolean = false;
  private paneSwitchGen: number = 0;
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

  private cancelSettleTimer(): void {
    if (this.settleTimer >= 0) {
      clearTimeout(this.settleTimer);
      this.settleTimer = -1;
    }
  }

  onInitialWidthChanged(): void {
    this.applyInitialWidth();
  }

  onPaneKeyChanged(): void {
    this.paneSwitchGen += 1;
    this.cancelSettleTimer();
    if (this.dragActive) {
      this.dragCancelled = true;
    }
    this.applyInitialWidth();
  }

  aboutToAppear(): void {
    this.alive = true;
    this.applyInitialWidth();
  }

  aboutToDisappear(): void {
    this.alive = false;
    this.dragActive = false;
    this.dragCancelled = false;
    this.cancelSettleTimer();
  }

  private safeRightInset(): number {
    return Number.isFinite(this.rightInset) && this.rightInset > 0 ? this.rightInset : 0;
  }

  private resolvedAvailableWidth(): number {
    if (Number.isFinite(this.availableWidth) && this.availableWidth > 0) {
      return this.availableWidth;
    }
    if (Number.isFinite(this.fallbackAvailableWidth) && this.fallbackAvailableWidth > 0) {
      return this.fallbackAvailableWidth;
    }
    return 840;
  }

  private effectiveBounds(): QSplitBounds {
    const usableWidth = Math.max(1, this.resolvedAvailableWidth() - this.safeRightInset());
    return computeEffectiveSplitBounds(
      usableWidth,
      this.minWidth,
      this.maxWidth,
      this.minDetailWidth > 0 ? this.minDetailWidth : undefined
    );
  }

  private sidebarColumnWidth(): number {
    return this.clampedSideWidth() + (this.rightSide ? this.safeRightInset() : 0);
  }

  private dividerX(): number {
    if (this.rightSide) {
      return Math.max(0, this.resolvedAvailableWidth() - this.sidebarColumnWidth() - 12);
    }
    return Math.max(0, this.clampedSideWidth() - 12);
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

  private startDrag(): void {
    this.dragPaneKey = this.paneKey;
    this.dragActive = true;
    this.dragCancelled = false;
    this.dragStartWidth = this.clampedSideWidth();
  }

  private scheduleDragSettle(): void {
    if (!this.alive) {
      return;
    }
    this.cancelSettleTimer();
    const dragPaneKey = this.dragActive ? this.dragPaneKey : this.paneKey;
    const settleGen = this.paneSwitchGen;
    const settled = this.clampedSideWidth();
    this.settleTimer = setTimeout(() => {
      this.settleTimer = -1;
      if (this.alive && this.paneKey === dragPaneKey && this.paneSwitchGen === settleGen) {
        this.onWidthSettled(settled, dragPaneKey);
      }
    }, 160);
  }

  private dragWidth(offset: number): void {
    if (this.dragCancelled || (this.dragActive && this.dragPaneKey !== this.paneKey)) {
      return;
    }
    const bounds = this.effectiveBounds();
    const raw = this.dragStartWidth + offset * (this.rightSide ? -1 : 1);
    this.sideWidth = clampSplitSidebarWidth(raw, bounds.minWidth, bounds.maxWidth);
    this.scheduleDragSettle();
  }

  private finishDrag(): void {
    this.cancelSettleTimer();
    const dragPaneKey = this.dragActive ? this.dragPaneKey : this.paneKey;
    const isStaleDrag = this.dragCancelled || (this.dragActive && this.dragPaneKey !== this.paneKey);
    this.dragActive = false;
    this.dragCancelled = false;
    if (isStaleDrag) {
      return;
    }
    const settled = this.clampedSideWidth();
    this.sideWidth = settled;
    if (this.alive && this.paneKey === dragPaneKey) {
      this.onWidthSettled(settled, this.paneKey);
    }
  }

  private resetWidth(): void {
    this.cancelSettleTimer();
    this.dragActive = false;
    this.dragCancelled = false;
    const bounds = this.effectiveBounds();
    const next = clampSplitSidebarWidth(this.defaultWidth, bounds.minWidth, bounds.maxWidth);
    this.sideWidth = next;
    if (this.alive) {
      this.onWidthSettled(next, this.paneKey);
    }
  }

  build() {
    Stack() {
      Row() {
        if (this.showSideBar) {
          Column() {
            this.sidebarContent()
          }
          .width(this.sidebarColumnWidth())
          .height('100%')
          .padding({ right: this.rightSide ? this.safeRightInset() : 0 })
          .clip(true)
          .direction(this.isRtl ? Direction.Rtl : Direction.Ltr)
        }

        Column() {
          this.detailContent()
        }
        .layoutWeight(1)
        .height('100%')
        .padding({ right: (this.rightSide && this.showSideBar) ? 0 : this.safeRightInset() })
        .clip(true)
        .direction(this.isRtl ? Direction.Rtl : Direction.Ltr)
      }
      .width('100%')
      .height('100%')
      .direction(this.rightSide ? Direction.Rtl : Direction.Ltr)

      if (this.showSideBar) {
        QSplitDivider({
          accentColor: this.accentColor,
          ruleColor: this.resolvedRuleColor(),
          mutedColor: this.resolvedMutedColor(),
          raisedColor: this.resolvedRaisedColor(),
          accessibilityLabel: this.dividerLabel,
          dividerId: this.dividerId,
          onResizeStart: () => this.startDrag(),
          onResize: (offset: number) => this.dragWidth(offset),
          onResizeEnd: () => this.finishDrag(),
          onResetDefault: () => this.resetWidth()
        })
          .position({
            x: this.dividerX(),
            y: 0
          })
          .zIndex(this.dividerZIndex)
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
