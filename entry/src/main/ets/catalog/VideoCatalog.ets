import { common } from '@kit.AbilityKit';
import { ApiKey } from './ApiKey';
import { CatalogStore } from './CatalogStore';
import { SearchResults, Video } from './Models';
import { YouTubeApi } from './YouTubeApi';

const SEARCH_TTL = 6 * 60 * 60 * 1000;

export class VideoCatalog {
  private store: Promise<CatalogStore>;
  private api: YouTubeApi;
  private fixture: boolean;
  private refreshTask?: Promise<void>;

  constructor(context: common.UIAbilityContext, fixture: boolean) {
    this.store = CatalogStore.open(context, fixture);
    this.api = new YouTubeApi(fixture);
    this.fixture = fixture;
  }

  async search(input: string): Promise<SearchResults> {
    const query = input.trim().replace(/\s+/g, ' ');
    if (!query) {
      return { videos: [], stale: false };
    }
    const term = query.toLowerCase();
    const store = await this.store;
    const age = await store.searchAge(term);
    if (age !== undefined && age < SEARCH_TTL) {
      return { videos: await store.searchResults(term), stale: false };
    }
    try {
      const key = await this.api.key();
      const videos = await this.api.search(query, key);
      await store.updateSearch(term, videos);
      return { videos: await store.searchResults(term), stale: false };
    } catch (error) {
      if (age !== undefined) {
        return { videos: await store.searchResults(term), stale: true };
      }
      throw new Error((error as Error).message || '搜索暂时不可用');
    }
  }

  async favorites(): Promise<Video[]> {
    return (await this.store).favorites();
  }

  async setFavorite(id: string, add: boolean): Promise<Video[]> {
    const store = await this.store;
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
    const store = await this.store;
    const ids = await store.favoritesToRefresh();
    if (ids.length === 0) {
      return;
    }
    const key = await this.api.key();
    await store.updateVideos(await this.api.videos(ids, key));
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
