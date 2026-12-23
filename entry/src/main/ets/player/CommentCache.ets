import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { WatchCommentsPage } from './WatchDetails';
import { QID_SUB_KEY } from '../qid/QtubeQidService';
import { BRIDGE_ENABLED_KEY, BRIDGE_URL_KEY } from './BridgePreferences';

const RETENTION_MS = 7 * 24 * 60 * 60 * 1000;
const CLEANUP_INTERVAL_MS = 60 * 60 * 1000;
const MAX_CACHED_PAGES = 200;
const MAX_CACHED_TRANSLATIONS = 600;

function currentCommentCacheScope(): string {
  const locale = AppStorage.get<string>('qtubeUiLocale') ?? 'zh-Hans';
  const qidSub = AppStorage.get<string>(QID_SUB_KEY) ?? '';
  const bridgeMode = AppStorage.get<boolean>(BRIDGE_ENABLED_KEY) === true
    ? (AppStorage.get<string>(BRIDGE_URL_KEY) ?? 'cloud')
    : 'local';
  const signedIn = AppStorage.get<boolean>('qtubeYouTubeSignedIn') === true ? '1' : '0';
  return `${locale}|${signedIn}|${qidSub.slice(0, 16)}|${bridgeMode.slice(0, 48)}`;
}

export interface CachedCommentTranslation {
  translatedText: string;
  runsJson: string;
}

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
    await db.executeSql('CREATE TABLE IF NOT EXISTS comment_translations (' +
      'cache_key TEXT PRIMARY KEY, translated_text TEXT NOT NULL, runs_json TEXT NOT NULL, ' +
      'saved_at INTEGER NOT NULL)');
    await db.executeSql('CREATE INDEX IF NOT EXISTS idx_comment_translations_saved ON comment_translations(saved_at)');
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
    await db.executeSql('DELETE FROM comment_translations WHERE saved_at < ?', [now - RETENTION_MS]);
    await db.executeSql('DELETE FROM comment_translations WHERE rowid NOT IN (' +
      'SELECT rowid FROM comment_translations ORDER BY saved_at DESC LIMIT ?)', [MAX_CACHED_TRANSLATIONS]);
    CommentCache.lastCleanupAt = now;
  }

  async read(videoId: string, threadId: string): Promise<WatchCommentsPage | undefined> {
    const db = await this.getDb();
    const scopedThread = currentCommentCacheScope() + '::' + threadId;
    const rows = await db.querySql('SELECT page FROM comment_pages WHERE video_id = ? AND thread_id = ? AND saved_at >= ?',
      [videoId, scopedThread, Date.now() - RETENTION_MS]);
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
    const scopedThread = currentCommentCacheScope() + '::' + threadId;
    await db.executeSql('INSERT OR REPLACE INTO comment_pages (video_id, thread_id, saved_at, page) VALUES (?, ?, ?, ?)',
      [videoId, scopedThread, Date.now(), JSON.stringify(page)]);
    await this.maybePrune(db).catch(() => {});
  }

  async readTranslation(cacheKey: string): Promise<CachedCommentTranslation | undefined> {
    if (!cacheKey) {
      return undefined;
    }
    const db = await this.getDb();
    const rows = await db.querySql(
      'SELECT translated_text, runs_json FROM comment_translations WHERE cache_key = ? AND saved_at >= ?',
      [cacheKey, Date.now() - RETENTION_MS]
    );
    try {
      if (!rows.goToFirstRow()) {
        return undefined;
      }
      return {
        translatedText: rows.getString(0),
        runsJson: rows.getString(1)
      };
    } finally {
      rows.close();
    }
  }

  async writeTranslation(cacheKey: string, translatedText: string, runsJson: string): Promise<void> {
    if (!cacheKey || !translatedText) {
      return;
    }
    const db = await this.getDb();
    await db.executeSql(
      'INSERT OR REPLACE INTO comment_translations (cache_key, translated_text, runs_json, saved_at) VALUES (?, ?, ?, ?)',
      [cacheKey, translatedText, runsJson || '[]', Date.now()]
    );
    await this.maybePrune(db).catch(() => {});
  }
}
