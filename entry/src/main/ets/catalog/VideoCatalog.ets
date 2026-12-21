import { common } from '@kit.AbilityKit';
import { ApiKey } from './ApiKey';
import { CatalogStore } from './CatalogStore';
import { SearchResults, Video } from './Models';
import { YouTubeApi } from './YouTubeApi';
import { tr } from '../i18n/UiLanguage';

const SEARCH_TTL = 6 * 60 * 60 * 1000;

export class VideoCatalog {
  private context: common.UIAbilityContext;
  private store?: Promise<CatalogStore>;
  private api: YouTubeApi;
  private fixture: boolean;
  private refreshTask?: Promise<void>;
  private inFlightSearches: Map<string, Promise<SearchResults>> = new Map();

  constructor(context: common.UIAbilityContext, fixture: boolean) {
    this.context = context;
    this.api = new YouTubeApi(fixture);
    this.fixture = fixture;
  }

  private getStore(): Promise<CatalogStore> {
    if (!this.store) {
      this.store = CatalogStore.open(this.context, this.fixture).catch((err: Error) => {
        this.store = undefined;
        throw err;
      });
    }
    return this.store;
  }

  search(input: string): Promise<SearchResults> {
    const query = input.trim().replace(/\s+/g, ' ');
    if (!query) {
      return Promise.resolve({ videos: [], stale: false });
    }
    const term = query.toLowerCase();
    const existing = this.inFlightSearches.get(term);
    if (existing) {
      return existing;
    }
    const task = this.searchInner(query, term).finally(() => {
      if (this.inFlightSearches.get(term) === task) {
        this.inFlightSearches.delete(term);
      }
    });
    this.inFlightSearches.set(term, task);
    return task;
  }

  private async searchInner(query: string, term: string): Promise<SearchResults> {
    const store = await this.getStore();
    const age = await store.searchAge(term);
    if (age !== undefined && age < SEARCH_TTL) {
      return { videos: await store.searchResults(term), stale: false };
    }
    try {
      const key = await this.api.key();
      const videos = await this.api.search(query, key);
      try {
        await store.updateSearch(term, videos);
        return { videos: await store.searchResults(term), stale: false };
      } catch (_) {
        return { videos, stale: false };
      }
    } catch (error) {
      if (age !== undefined) {
        return { videos: await store.searchResults(term), stale: true };
      }
      throw new Error((error as Error).message || tr('搜索暂时不可用'));
    }
  }

  async favorites(): Promise<Video[]> {
    return (await this.getStore()).favorites();
  }

  async setFavorite(id: string, add: boolean): Promise<Video[]> {
    const store = await this.getStore();
    await store.favorite(id, add);
    return store.favorites();
  }

  refreshFavorites(): Promise<void> {
    if (!this.refreshTask) {
      this.refreshTask = this.refreshSavedVideos().finally(() => { this.refreshTask = undefined; });
    }
    return this.refreshTask;
  }

  private async refreshSavedVideos(): Promise<void> {
    const store = await this.getStore();
    const ids = await store.favoritesToRefresh();
    if (ids.length === 0) {
      return;
    }
    const key = await this.api.key();
    const fetched = await this.api.videos(ids, key);
    const found = new Set(fetched.map(video => video.id));
    const missing = ids.filter(id => !found.has(id));
    await store.updateVideos(fetched, missing);
  }

  async hasKey(): Promise<boolean> {
    return this.fixture || (await ApiKey.read()).length > 0;
  }

  async saveKey(input: string): Promise<void> {
    await ApiKey.save(input);
  }

  async removeKey(): Promise<void> {
    await ApiKey.remove();
  }
}
