import { tr } from '../i18n/UiLanguage';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { HomeCard } from '../feed/HomeSnapshot';
import { isBridgeActiveNow } from '../player/BridgePreferences';
import { youtubeLocaleParams, youtubeLocalizedUrl } from '../player/PlaybackPreferences';
import { parseBridgeLocale, RemoteBridgeClient } from '../player/RemoteBridgeClient';
import { NativeBrowsePage } from './NativeBrowsePage';

interface SearchFilter {
  label: string;
  token: string;
}

const FILTERS: SearchFilter[] = [
  { label: '全部', token: '' },
  { label: '视频', token: 'EgIQAfABAQ==' },
  { label: '频道', token: 'EgIQAvABAQ==' },
  { label: '播放列表', token: 'EgIQA_ABAQ==' }
];
const TEXT = $r('app.color.page_text');
const MUTED = $r('app.color.page_secondary');
const SURFACE = $r('app.color.page_surface');
const RAISED = $r('app.color.page_raised');

@Component
export struct SearchPage {
  @StorageProp('qtubeUiLocale') uiLocale: string = 'zh-Hans';
  @StorageProp('qtubeInBackground') @Watch('onBackgroundChanged') inBackground: boolean = false;
  @Prop viewportWidth: number = 0;
  @Prop bottomPadding: number = 16;
  @State input: string = '';
  @State submitted: string = '';
  @State filter: string = '';
  @State reloadNonce: number = 0;
  @State suggestions: string[] = [];
  @State recent: string[] = [];
  @StorageProp('videoLinkAccent') accent: string = '#175EE8';
  onVideo: (card: HomeCard) => void = () => {};
  onBrowse: (path: string, title: string) => void = () => {};
  private history?: preferences.Preferences;
  private historyPromise?: Promise<preferences.Preferences | undefined>;
  private historyCleared: boolean = false;
  private timer: number = -1;
  private generation: number = 0;
  private request?: http.HttpRequest;

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (context) {
      this.readHistory(context);
    }
  }

  aboutToDisappear(): void {
    this.cancelSuggestions();
  }

  private onBackgroundChanged(): void {
    if (this.inBackground) {
      this.cancelSuggestions();
    }
  }

  private async readHistory(context: common.UIAbilityContext): Promise<void> {
    this.historyPromise = preferences.getPreferences(context, { name: 'search_history' })
      .then(store => {
        this.history = store;
        return store;
      })
      .catch(() => undefined);
    try {
      const store = await this.historyPromise;
      const saved = await store?.get('recent', '[]');
      if (typeof saved === 'string' && !this.historyCleared && !this.recent.length) {
        this.recent = Array.from(new Set((JSON.parse(saved) as string[])
          .filter(item => typeof item === 'string' && item.trim().length > 0))).slice(0, 12);
      }
    } catch (_) {
      // Search still works if local history is unavailable.
    }
  }

  private async saveHistory(entries: string[]): Promise<void> {
    try {
      const store = this.history ?? await this.historyPromise;
      await store?.put('recent', JSON.stringify(entries));
      await store?.flush();
    } catch (_) {
      // Keep this session's recent searches visible.
    }
  }

  private cancelSuggestions(): void {
    ++this.generation;
    clearTimeout(this.timer);
    this.request?.destroy();
    this.request = undefined;
  }

  private edit(value: string): void {
    this.input = value;
    this.cancelSuggestions();
    this.suggestions = [];
    const query = value.trim();
    if (!query) {
      // Unmount any hidden search WebView when the input is cleared back to empty.
      this.submitted = '';
      this.filter = '';
      return;
    }
    if (query !== this.submitted) {
      const generation = this.generation;
      this.timer = setTimeout(() => this.fetchSuggestions(query, generation), 300);
    }
  }

  private async fetchSuggestions(query: string, generation: number): Promise<void> {
    if (isBridgeActiveNow()) {
      try {
        const locale = parseBridgeLocale(youtubeLocaleParams());
        const words = await RemoteBridgeClient.fetchSearchSuggestions(query, locale.hl, locale.gl);
        if (generation === this.generation) {
          this.suggestions = Array.from(new Set(words.filter(w => w.trim().length > 0))).slice(0, 8);
          hilog.info(0, 'QtubeSearch', 'Bridge suggestions count=%{public}d', this.suggestions.length);
        }
        return;
      } catch (_) {
        if (generation !== this.generation) {
          return;
        }
      }
    }
    const request = http.createHttp();
    this.request = request;
    try {
      const url = youtubeLocalizedUrl('https://suggestqueries.google.com/complete/search?client=firefox&ds=yt&q=' +
        encodeURIComponent(query));
      const response = await request.request(url, {
        expectDataType: http.HttpDataType.STRING, connectTimeout: 3500, readTimeout: 4500
      });
      if (generation === this.generation && response.responseCode === 200 && typeof response.result === 'string') {
        const result = JSON.parse(response.result) as Object[];
        const words = result[1] as string[];
        this.suggestions = Array.isArray(words)
          ? Array.from(new Set(words.filter(word => typeof word === 'string' && word.trim().length > 0))).slice(0, 8)
          : [];
        hilog.info(0, 'QtubeSearch', 'Suggestions count=%{public}d', this.suggestions.length);
      }
    } catch (_) {
      if (generation === this.generation) {
        hilog.warn(0, 'QtubeSearch', 'Suggestions unavailable');
      }
    } finally {
      if (this.request === request) {
        this.request = undefined;
        request.destroy();
      }
    }
  }

  private submit(value: string): void {
    const query = value.trim();
    if (!query) {
      return;
    }
    this.cancelSuggestions();
    this.suggestions = [];
    this.getUIContext().getFocusController().clearFocus();
    this.input = query;
    if (query !== this.submitted) {
      this.filter = '';
      this.submitted = query;
    } else if (this.filter) {
      this.filter = '';
    } else {
      this.reloadNonce++;
    }
    this.historyCleared = false;
    this.recent = [query].concat(this.recent.filter(term => term !== query)).slice(0, 12);
    this.saveHistory(this.recent);
  }

  private resultPath(query: string, filter: string): string {
    return '/results?search_query=' + encodeURIComponent(query) + (filter ? '&sp=' + encodeURIComponent(filter) : '');
  }

  @Builder
  entries() {
    Scroll() {
      Column({ space: 4 }) {
        if (!this.input.trim() && this.recent.length > 0) {
          Row() {
            Text(tr('最近搜索', this.uiLocale)).fontSize(14).fontColor(MUTED).layoutWeight(1)
            Button(tr('清空', this.uiLocale), { buttonStyle: ButtonStyleMode.TEXTUAL }).fontSize(13).fontColor(this.accent)
              .onClick(() => {
                this.historyCleared = true;
                this.recent = [];
                this.saveHistory([]);
              })
          }.width('100%')
        }
        ForEach(this.input.trim() ? this.suggestions : this.recent, (term: string) => {
          Button({ buttonStyle: ButtonStyleMode.TEXTUAL }) {
            Row({ space: 12 }) {
              SymbolGlyph(this.input.trim() ? $r('sys.symbol.magnifyingglass') : $r('sys.symbol.clock'))
                .fontSize(16).fontColor([MUTED])
              Text(term).fontSize(15).fontColor(TEXT).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
            }.width('100%')
          }.width('100%').height(43).accessibilityText(term).onClick(() => this.submit(term))
        }, (term: string) => term)
      }.width('100%').padding({ left: 16, right: 16 }).alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').align(Alignment.Top)
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(16).fontColor([MUTED]).margin({ left: 12 })
          TextInput({ placeholder: tr('搜索 YouTube', this.uiLocale), text: this.input })
            .layoutWeight(1).height(42).fontColor(TEXT).backgroundColor(Color.Transparent)
            .enterKeyType(EnterKeyType.Search).onChange(value => this.edit(value)).onSubmit(() => this.submit(this.input))
          if (this.input.length > 0) {
            Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
              SymbolGlyph($r('sys.symbol.xmark')).fontSize(13).fontColor([MUTED])
            }.width(30).height(30).margin({ right: 6 }).backgroundColor(Color.Transparent)
              .onClick(() => this.edit(''))
          }
        }.layoutWeight(1).height(42).backgroundColor(RAISED).borderRadius(21)
        Button(tr('搜索', this.uiLocale), { type: ButtonType.Capsule }).height(38).fontSize(13.5)
          .fontColor(Color.White).backgroundColor(this.accent)
          .padding({ left: 14, right: 14 })
          .enabled(this.input.trim().length > 0).onClick(() => this.submit(this.input))
      }.width('100%').padding({ left: 14, right: 14 })
      if (this.submitted && this.input.trim() === this.submitted) {
        Scroll() {
          Row({ space: 8 }) {
            ForEach(FILTERS, (option: SearchFilter) => {
              Button(tr(option.label, this.uiLocale), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                .height(33).padding({ left: 12, right: 12 }).fontSize(13)
                .fontColor(this.filter === option.token ? Color.White : TEXT)
                .backgroundColor(this.filter === option.token ? this.accent : RAISED)
                .onClick(() => { this.filter = option.token; })
            }, (option: SearchFilter) => option.label)
          }.padding({ left: 14, right: 14 })
        }.width('100%').scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
      }
      Stack() {
        if (this.submitted) {
          NativeBrowsePage({
            path: this.resultPath(this.submitted, this.filter),
            reloadNonce: this.reloadNonce,
            section: 'search',
            bottomPadding: this.bottomPadding,
            viewportWidth: this.viewportWidth,
            onVideo: card => this.onVideo(card),
            onBrowse: (path, title) => this.onBrowse(path, title)
          })
        }
        if (this.input.trim() !== this.submitted || !this.submitted) {
          Column() {
            this.entries()
          }.width('100%').height('100%').backgroundColor(SURFACE)
        }
      }.width('100%').layoutWeight(1)
    }.width('100%').height('100%').padding({ top: 5 }).backgroundColor(SURFACE)
  }
}
