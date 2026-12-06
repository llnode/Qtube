import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { WatchCommentsPage } from './WatchDetails';

const RETENTION_MS = 7 * 24 * 60 * 60 * 1000;
const CLEANUP_INTERVAL_MS = 60 * 60 * 1000;
const MAX_CACHED_PAGES = 200;

export class CommentCache {
  private static sharedDb?: Promise<relationalStore.RdbStore>;
  private static lastCleanupAt: number = 0;
  private context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  private getDb(): Promise<relationalStore.RdbStore> {
    if (!CommentCache.sharedDb) {
      CommentCache.sharedDb = this.open(this.context).catch((err: Error) => {
        CommentCache.sharedDb = undefined;
        throw err;
      });
    }
    return CommentCache.sharedDb;
  }

  private async open(context: common.UIAbilityContext): Promise<relationalStore.RdbStore> {
    const db = await relationalStore.getRdbStore(context, {
      name: 'watch_comments.db',
      securityLevel: relationalStore.SecurityLevel.S1
    });
    await db.executeSql('CREATE TABLE IF NOT EXISTS comment_pages (' +
      'video_id TEXT NOT NULL, thread_id TEXT NOT NULL, saved_at INTEGER NOT NULL, ' +
      'page TEXT NOT NULL, PRIMARY KEY (video_id, thread_id))');
    await db.executeSql('CREATE INDEX IF NOT EXISTS idx_comment_pages_saved ON comment_pages(saved_at)');
    await this.maybePrune(db);
    return db;
  }

  private async maybePrune(db: relationalStore.RdbStore): Promise<void> {
    const now = Date.now();
    if (now - CommentCache.lastCleanupAt < CLEANUP_INTERVAL_MS) {
      return;
    }
    await db.executeSql('DELETE FROM comment_pages WHERE saved_at < ?', [now - RETENTION_MS]);
    await db.executeSql('DELETE FROM comment_pages WHERE rowid NOT IN (' +
      'SELECT rowid FROM comment_pages ORDER BY saved_at DESC LIMIT ?)', [MAX_CACHED_PAGES]);
    CommentCache.lastCleanupAt = now;
  }

  async read(videoId: string, threadId: string): Promise<WatchCommentsPage | undefined> {
    const db = await this.getDb();
    const rows = await db.querySql('SELECT page FROM comment_pages WHERE video_id = ? AND thread_id = ? AND saved_at >= ?',
      [videoId, threadId, Date.now() - RETENTION_MS]);
    try {
      if (!rows.goToFirstRow()) {
        return undefined;
      }
      try {
        return JSON.parse(rows.getString(0)) as WatchCommentsPage;
      } catch (_) {
        return undefined;
      }
    } finally {
      rows.close();
    }
  }

  async write(videoId: string, threadId: string, page: WatchCommentsPage): Promise<void> {
    const db = await this.getDb();
    await db.executeSql('INSERT OR REPLACE INTO comment_pages (video_id, thread_id, saved_at, page) VALUES (?, ?, ?, ?)',
      [videoId, threadId, Date.now(), JSON.stringify(page)]);
    await this.maybePrune(db).catch(() => {});
  }
}
