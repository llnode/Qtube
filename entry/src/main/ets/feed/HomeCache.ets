import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { BrowseSnapshot } from './NativeBrowseData';
import { HomeSnapshot } from './HomeSnapshot';

const RETENTION = 7 * 24 * 60 * 60 * 1000;

export class HomeCache {
  private db: Promise<relationalStore.RdbStore>;

  constructor(context: common.UIAbilityContext) {
    this.db = this.open(context);
  }

  private async open(context: common.UIAbilityContext): Promise<relationalStore.RdbStore> {
    const store = await relationalStore.getRdbStore(context, {
      name: 'home_feed.db',
      securityLevel: relationalStore.SecurityLevel.S1
    });
    await store.executeSql('CREATE TABLE IF NOT EXISTS home_snapshots (' +
      'category TEXT PRIMARY KEY, saved_at INTEGER NOT NULL, snapshot TEXT NOT NULL)');
    await store.executeSql('DELETE FROM home_snapshots WHERE saved_at < ?', [Date.now() - RETENTION]);
    return store;
  }

  async read(category: string): Promise<HomeSnapshot | undefined> {
    const db = await this.db;
    const rows = await db.querySql('SELECT snapshot FROM home_snapshots WHERE category = ? AND saved_at >= ?',
      [category, Date.now() - RETENTION]);
    try {
      return rows.goToFirstRow() ? JSON.parse(rows.getString(0)) as HomeSnapshot : undefined;
    } finally {
      rows.close();
    }
  }

  async readBrowse(path: string): Promise<BrowseSnapshot | undefined> {
    const db = await this.db;
    const rows = await db.querySql('SELECT snapshot FROM home_snapshots WHERE category = ? AND saved_at >= ?',
      ['browse:' + path, Date.now() - RETENTION]);
    try {
      return rows.goToFirstRow() ? JSON.parse(rows.getString(0)) as BrowseSnapshot : undefined;
    } finally {
      rows.close();
    }
  }

  async replaceBrowse(path: string, snapshot: BrowseSnapshot): Promise<void> {
    const db = await this.db;
    await db.executeSql('INSERT OR REPLACE INTO home_snapshots (category, saved_at, snapshot) VALUES (?, ?, ?)',
      ['browse:' + path, Date.now(), JSON.stringify(snapshot)]);
  }

  async replace(category: string, snapshot: HomeSnapshot): Promise<void> {
    const db = await this.db;
    await db.executeSql('INSERT OR REPLACE INTO home_snapshots (category, saved_at, snapshot) VALUES (?, ?, ?)',
      [category, Date.now(), JSON.stringify(snapshot)]);
  }
}
