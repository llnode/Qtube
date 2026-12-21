import { tr } from '../i18n/UiLanguage';

export const MINE_SIDEBAR_WIDTH_MIN: number = 250;
export const MINE_SIDEBAR_WIDTH_MIN_COMPACT: number = 232;
export const MINE_SIDEBAR_WIDTH_MAX: number = 460;
export const DEFAULT_MINE_SIDEBAR_WIDTH: number = 348;

export function clampMineSidebarWidth(
  value: number,
  minWidth: number = MINE_SIDEBAR_WIDTH_MIN,
  maxWidth: number = MINE_SIDEBAR_WIDTH_MAX
): number {
  if (!Number.isFinite(value)) {
    return minWidth;
  }
  return Math.round(Math.min(maxWidth, Math.max(minWidth, value)));
}

@Component
export struct QtubeWorkspaceDivider {
  @Prop accentColor: string = '#175EE8';
  @Prop accessibilityLabel: string = '';
  @StorageProp('qtubeUiLocale') private uiLocale: string = 'zh-Hans';
  onResizeStart: () => void = () => {};
  onResize: (offset: number) => void = () => {};
  onResizeEnd: () => void = () => {};
  onResetDefault: () => void = () => {};
  @State private dragging: boolean = false;
  @State private hovered: boolean = false;

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column() {}
        .id('qtube-sidebar-divider-line')
        .width(this.dragging ? 2 : 1)
        .height('100%')
        .backgroundColor(this.dragging ? this.accentColor : $r('app.color.page_rule'));
      Stack({ alignContent: Alignment.Center }) {
        Column() {}
          .width(2)
          .height(24)
          .borderRadius(1)
          .backgroundColor(this.dragging ? Color.White : $r('app.color.page_surface'));
      }
      .id('qtube-sidebar-divider-handle')
      .width(12)
      .height(44)
      .borderRadius(6)
      .backgroundColor(
        this.dragging
          ? this.accentColor
          : (this.hovered ? $r('app.color.settings_chevron') : $r('app.color.page_rule'))
      );
    }
    .id('qtube-sidebar-divider')
    .width(28)
    .height('100%')
    .backgroundColor(Color.Transparent)
    .accessibilityText(this.accessibilityLabel || tr('拖动调整侧栏宽度', this.uiLocale))
    .onHover((isHover: boolean) => {
      this.hovered = isHover;
    })
    .gesture(
      GestureGroup(
        GestureMode.Exclusive,
        PanGesture({ direction: PanDirection.Horizontal, distance: 1 })
          .onActionStart(() => {
            this.dragging = true;
            this.onResizeStart();
          })
          .onActionUpdate((event: GestureEvent) => {
            this.onResize(event.offsetX);
          })
          .onActionEnd(() => {
            this.dragging = false;
            this.onResizeEnd();
          })
          .onActionCancel(() => {
            this.dragging = false;
            this.onResizeEnd();
          }),
        TapGesture({ count: 2 })
          .onAction(() => {
            this.onResetDefault();
          })
      )
    );
  }
}

@Component
export struct QtubeResizableWorkspace {
  @Prop showSideBar: boolean = true;
  @Prop rightSide: boolean = false;
  @Prop @Watch('applyWidth') initialWidth: number = DEFAULT_MINE_SIDEBAR_WIDTH;
  @Prop @Watch('applyWidth') minWidth: number = MINE_SIDEBAR_WIDTH_MIN;
  @Prop @Watch('applyWidth') maxWidth: number = MINE_SIDEBAR_WIDTH_MAX;
  @Prop defaultWidth: number = DEFAULT_MINE_SIDEBAR_WIDTH;
  @Prop accentColor: string = '#175EE8';
  @Prop dividerLabel: string = '';
  onWidthSettled: (width: number) => void = () => {};
  @BuilderParam sidebarContent: () => void = this.emptySlot;
  @BuilderParam content: () => void = this.emptySlot;

  @State private sideWidth: number = DEFAULT_MINE_SIDEBAR_WIDTH;
  @State private availableWidth: number = 960;
  private settleTimer: number = -1;
  private alive: boolean = false;
  private dragStartWidth: number = DEFAULT_MINE_SIDEBAR_WIDTH;

  @Builder
  private emptySlot() {}

  aboutToAppear(): void {
    this.alive = true;
    this.applyWidth();
  }

  aboutToDisappear(): void {
    this.alive = false;
    if (this.settleTimer >= 0) {
      clearTimeout(this.settleTimer);
      this.settleTimer = -1;
    }
  }

  private effectiveMaxWidth(): number {
    const minContent = this.availableWidth > 0 && this.availableWidth < 680 ? 280 : 320;
    if (this.availableWidth <= 0) {
      return Math.max(this.minWidth, this.maxWidth);
    }
    return Math.max(this.minWidth, Math.min(this.maxWidth, Math.floor(this.availableWidth - minContent)));
  }

  private clampedSideWidth(): number {
    return clampMineSidebarWidth(this.sideWidth, this.minWidth, this.effectiveMaxWidth());
  }

  private applyWidth(): void {
    const next = clampMineSidebarWidth(this.initialWidth, this.minWidth, this.maxWidth);
    if (Math.abs(next - this.sideWidth) > 0.5) {
      this.sideWidth = next;
    }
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
    const maximum = this.effectiveMaxWidth();
    const raw = this.dragStartWidth + offset * (this.rightSide ? -1 : 1);
    this.sideWidth = clampMineSidebarWidth(raw, this.minWidth, maximum);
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

  private resetToDefaultWidth(): void {
    if (this.settleTimer >= 0) {
      clearTimeout(this.settleTimer);
      this.settleTimer = -1;
    }
    const next = clampMineSidebarWidth(this.defaultWidth, this.minWidth, this.effectiveMaxWidth());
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
            this.sidebarContent();
          }
          .width(this.clampedSideWidth())
          .height('100%')
          .direction(this.rightSide ? Direction.Rtl : Direction.Ltr);
        }
        Column() {
          this.content();
        }
        .layoutWeight(1)
        .height('100%')
        .direction(this.rightSide ? Direction.Rtl : Direction.Ltr);
      }
      .width('100%')
      .height('100%')
      .direction(this.rightSide ? Direction.Rtl : Direction.Ltr);

      if (this.showSideBar) {
        QtubeWorkspaceDivider({
          accentColor: this.accentColor,
          accessibilityLabel: this.dividerLabel,
          onResizeStart: () => {
            this.dragStartWidth = this.clampedSideWidth();
          },
          onResize: (offset: number) => this.dragWidth(offset),
          onResizeEnd: () => this.finishDrag(),
          onResetDefault: () => this.resetToDefaultWidth()
        })
          .position({
            x: this.rightSide
              ? Math.max(0, this.availableWidth - this.clampedSideWidth() - 14)
              : Math.max(0, this.clampedSideWidth() - 14),
            y: 0
          });
      }
    }
    .width('100%')
    .height('100%')
    .direction(Direction.Ltr)
    .onAreaChange((_old: Area, area: Area) => {
      const width = Number(area.width);
      if (Number.isFinite(width) && width > 0 && Math.abs(width - this.availableWidth) > 0.5) {
        this.availableWidth = width;
      }
    });
  }
}
