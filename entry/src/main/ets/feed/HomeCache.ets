import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { BrowseSnapshot } from './NativeBrowseData';
import { HomeSnapshot } from './HomeSnapshot';

const RETENTION = 7 * 24 * 60 * 60 * 1000;
const CLEANUP_INTERVAL_MS = 60 * 60 * 1000;
const MAX_SNAPSHOT_ROWS = 120;
const MAX_SEARCH_SNAPSHOT_ROWS = 40;
const MAX_CARDS_PER_SNAPSHOT = 200;

export class HomeCache {
  private static sharedDb?: Promise<relationalStore.RdbStore>;
  private static lastCleanupAt: number = 0;
  private context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  private getDb(): Promise<relationalStore.RdbStore> {
    if (!HomeCache.sharedDb) {
      HomeCache.sharedDb = this.open(this.context).catch((err: Error) => {
        HomeCache.sharedDb = undefined;
        throw err;
      });
    }
    return HomeCache.sharedDb;
  }

  private async open(context: common.UIAbilityContext): Promise<relationalStore.RdbStore> {
    const store = await relationalStore.getRdbStore(context, {
      name: 'home_feed.db',
      securityLevel: relationalStore.SecurityLevel.S1
    });
    await store.executeSql('CREATE TABLE IF NOT EXISTS home_snapshots (' +
      'category TEXT PRIMARY KEY, saved_at INTEGER NOT NULL, snapshot TEXT NOT NULL)');
    await store.executeSql('CREATE INDEX IF NOT EXISTS idx_home_snapshots_saved ON home_snapshots(saved_at)');
    await this.maybePrune(store);
    return store;
  }

  private async maybePrune(store: relationalStore.RdbStore): Promise<void> {
    const now = Date.now();
    if (now - HomeCache.lastCleanupAt < CLEANUP_INTERVAL_MS) {
      return;
    }
    await store.executeSql('DELETE FROM home_snapshots WHERE saved_at < ?', [now - RETENTION]);
    // Cap search snapshots separately so heavy searching cannot evict Home or Shorts caches.
    await store.executeSql(
      "DELETE FROM home_snapshots WHERE category LIKE 'browse:/results?%' AND rowid NOT IN (" +
      "SELECT rowid FROM home_snapshots WHERE category LIKE 'browse:/results?%' ORDER BY saved_at DESC LIMIT ?)",
      [MAX_SEARCH_SNAPSHOT_ROWS]);
    await store.executeSql(
      "DELETE FROM home_snapshots WHERE category != 'home' AND category NOT LIKE '%|home' " +
      "AND category NOT LIKE 'browse:shorts-feed|%' AND rowid NOT IN (" +
      'SELECT rowid FROM home_snapshots ORDER BY saved_at DESC LIMIT ?)',
      [MAX_SNAPSHOT_ROWS]);
    HomeCache.lastCleanupAt = now;
  }

  async clearAll(): Promise<void> {
    const db = await this.getDb();
    await db.executeSql('DELETE FROM home_snapshots');
  }

  async read(category: string): Promise<HomeSnapshot | undefined> {
    const db = await this.getDb();
    const rows = await db.querySql('SELECT snapshot FROM home_snapshots WHERE category = ? AND saved_at >= ?',
      [category, Date.now() - RETENTION]);
    try {
      if (!rows.goToFirstRow()) {
        return undefined;
      }
      try {
        return JSON.parse(rows.getString(0)) as HomeSnapshot;
      } catch (_) {
        return undefined;
      }
    } finally {
      rows.close();
    }
  }

  async readBrowse(path: string): Promise<BrowseSnapshot | undefined> {
    const db = await this.getDb();
    const rows = await db.querySql('SELECT snapshot FROM home_snapshots WHERE category = ? AND saved_at >= ?',
      ['browse:' + path, Date.now() - RETENTION]);
    try {
      if (!rows.goToFirstRow()) {
        return undefined;
      }
      try {
        return JSON.parse(rows.getString(0)) as BrowseSnapshot;
      } catch (_) {
        return undefined;
      }
    } finally {
      rows.close();
    }
  }

  async replaceBrowse(path: string, snapshot: BrowseSnapshot): Promise<void> {
    const db = await this.getDb();
    const bounded: BrowseSnapshot = {
      title: snapshot.title, subtitle: snapshot.subtitle, description: snapshot.description,
      avatar: snapshot.avatar, signedIn: snapshot.signedIn, ready: snapshot.ready,
      cards: snapshot.cards.slice(0, MAX_CARDS_PER_SNAPSHOT),
      links: snapshot.links, tabs: snapshot.tabs
    };
    await db.executeSql('INSERT OR REPLACE INTO home_snapshots (category, saved_at, snapshot) VALUES (?, ?, ?)',
      ['browse:' + path, Date.now(), JSON.stringify(bounded)]);
    await this.maybePrune(db).catch(() => {});
  }

  async replace(category: string, snapshot: HomeSnapshot): Promise<void> {
    const db = await this.getDb();
    const bounded: HomeSnapshot = {
      cards: snapshot.cards.slice(0, MAX_CARDS_PER_SNAPSHOT),
      labels: snapshot.labels,
      officialChannel: snapshot.officialChannel
    };
    await db.executeSql('INSERT OR REPLACE INTO home_snapshots (category, saved_at, snapshot) VALUES (?, ?, ?)',
      [category, Date.now(), JSON.stringify(bounded)]);
    await this.maybePrune(db).catch(() => {});
  }
}
