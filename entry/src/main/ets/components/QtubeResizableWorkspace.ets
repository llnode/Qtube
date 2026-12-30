import { clampSplitSidebarWidth, QResizableSplit } from '@qseries/quikit';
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
  return clampSplitSidebarWidth(value, minWidth, maxWidth);
}

@Component
export struct QtubeResizableWorkspace {
  @Prop showSideBar: boolean = true;
  @Prop rightSide: boolean = false;
  @Prop initialWidth: number = DEFAULT_MINE_SIDEBAR_WIDTH;
  @Prop minWidth: number = MINE_SIDEBAR_WIDTH_MIN;
  @Prop maxWidth: number = MINE_SIDEBAR_WIDTH_MAX;
  @Prop defaultWidth: number = DEFAULT_MINE_SIDEBAR_WIDTH;
  @Prop accentColor: string = '#175EE8';
  @Prop dividerLabel: string = '';
  @StorageProp('qtubeResolvedDark') private resolvedDark: boolean = false;
  @StorageProp('qtubeUiLocale') private uiLocale: string = 'zh-Hans';
  onWidthSettled: (width: number) => void = () => {};
  @BuilderParam sidebarContent: () => void = this.emptySlot;
  @BuilderParam content: () => void = this.emptySlot;

  @Builder
  private emptySlot() {}

  @Builder
  private renderSidebar() {
    this.sidebarContent();
  }

  @Builder
  private renderDetail() {
    this.content();
  }

  build() {
    QResizableSplit({
      showSideBar: this.showSideBar,
      rightSide: this.rightSide,
      isRtl: this.rightSide,
      initialWidth: this.initialWidth,
      minWidth: this.minWidth,
      maxWidth: this.maxWidth,
      minDetailWidth: 280,
      defaultWidth: this.defaultWidth,
      darkMode: this.resolvedDark,
      accentColor: this.accentColor,
      dividerLabel: this.dividerLabel || tr('拖动调整侧栏宽度', this.uiLocale),
      onWidthSettled: (width: number) => {
        this.onWidthSettled(width);
      },
      sidebarContent: () => {
        this.renderSidebar();
      },
      detailContent: () => {
        this.renderDetail();
      }
    })
      .width('100%')
      .height('100%');
  }
}
