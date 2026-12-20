import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { HomeCard } from '../feed/HomeSnapshot';

const MAX_WATCH_HISTORY_ROWS = 2000;
const MAX_CHECKPOINT_ROWS = 1000;
const MAX_HIDDEN_ROWS = 2000;
const PRUNE_INTERVAL_MS = 60 * 60 * 1000;
const SQL_IN_CHUNK_SIZE = 500;

export interface HiddenFilterState {
  hiddenVideoIds: Set<string>;
  mutedChannels: Set<string>;
}

function resumable(seconds: number, duration: number): boolean {
  return seconds >= 10 && duration > 0 && duration - seconds > 10 && seconds / duration < 0.95;
}

function completed(seconds: number, duration: number): boolean {
  return duration > 0 && (duration - seconds <= 10 || seconds / duration >= 0.95);
}

export class PlaybackProgress {
  private static sharedDb?: Promise<relationalStore.RdbStore>;
  private static lastPruneAt: number = 0;
  private context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  private getDb(): Promise<relationalStore.RdbStore> {
    if (!PlaybackProgress.sharedDb) {
      PlaybackProgress.sharedDb = this.open(this.context).catch((err: Error) => {
        PlaybackProgress.sharedDb = undefined;
        throw err;
      });
    }
    return PlaybackProgress.sharedDb;
  }

  private async open(context: common.UIAbilityContext): Promise<relationalStore.RdbStore> {
    const db = await relationalStore.getRdbStore(context, {
      name: 'playback_progress.db',
      securityLevel: relationalStore.SecurityLevel.S1
    });
    await db.executeSql('CREATE TABLE IF NOT EXISTS checkpoints (' +
      'video_id TEXT PRIMARY KEY, position REAL NOT NULL, duration REAL NOT NULL, updated_at INTEGER NOT NULL DEFAULT 0)');
    await db.executeSql('ALTER TABLE checkpoints ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0').catch(() => {});
    await db.executeSql('CREATE TABLE IF NOT EXISTS watch_history (' +
      'video_id TEXT PRIMARY KEY, card TEXT NOT NULL, watched_at INTEGER NOT NULL)');
    await db.executeSql('CREATE INDEX IF NOT EXISTS idx_watch_history_watched_at ON watch_history(watched_at DESC)');
    await db.executeSql('CREATE TABLE IF NOT EXISTS hidden_videos (' +
      'video_id TEXT PRIMARY KEY, channel TEXT NOT NULL DEFAULT \'\', hidden_at INTEGER NOT NULL)');
    await db.executeSql('CREATE TABLE IF NOT EXISTS muted_channels (' +
      'channel TEXT PRIMARY KEY, muted_at INTEGER NOT NULL)');
    await this.maybePrune(db).catch(() => {});
    return db;
  }

  private async maybePrune(db: relationalStore.RdbStore): Promise<void> {
    const now = Date.now();
    if (now - PlaybackProgress.lastPruneAt < PRUNE_INTERVAL_MS) {
      return;
    }
    await db.executeSql('DELETE FROM watch_history WHERE rowid NOT IN (' +
      'SELECT rowid FROM watch_history ORDER BY watched_at DESC LIMIT ?)', [MAX_WATCH_HISTORY_ROWS]);
    await db.executeSql('DELETE FROM checkpoints WHERE rowid NOT IN (' +
      'SELECT rowid FROM checkpoints ORDER BY updated_at DESC, rowid DESC LIMIT ?)', [MAX_CHECKPOINT_ROWS]);
    await db.executeSql('DELETE FROM hidden_videos WHERE rowid NOT IN (' +
      'SELECT rowid FROM hidden_videos ORDER BY hidden_at DESC LIMIT ?)', [MAX_HIDDEN_ROWS]);
    PlaybackProgress.lastPruneAt = now;
  }

  async saveHistory(card: HomeCard, watchedAt: number): Promise<void> {
    const db = await this.getDb();
    await db.executeSql('INSERT INTO watch_history (video_id, card, watched_at) VALUES (?, ?, ?) ' +
      'ON CONFLICT(video_id) DO UPDATE SET card = excluded.card, watched_at = excluded.watched_at ' +
      'WHERE excluded.watched_at >= watch_history.watched_at', [card.id, JSON.stringify(card), watchedAt]);
    await this.maybePrune(db).catch(() => {});
  }

  async watchedIds(ids: string[]): Promise<string[]> {
    if (!ids.length) {
      return [];
    }
    const db = await this.getDb();
    const result: string[] = [];
    for (let offset = 0; offset < ids.length; offset += SQL_IN_CHUNK_SIZE) {
      const chunk = ids.slice(offset, offset + SQL_IN_CHUNK_SIZE);
      const parameters = chunk.map(() => '?').join(',');
      const rows = await db.querySql('SELECT video_id FROM watch_history WHERE video_id IN (' + parameters + ')', chunk);
      try {
        while (rows.goToNextRow()) {
          result.push(rows.getString(0));
        }
      } finally {
        rows.close();
      }
    }
    return result;
  }

  async hideVideo(videoId: string, channel: string = ''): Promise<void> {
    if (!videoId) return;
    const db = await this.getDb();
    await db.executeSql('INSERT OR REPLACE INTO hidden_videos (video_id, channel, hidden_at) VALUES (?, ?, ?)',
      [videoId, (channel || '').trim(), Date.now()]);
  }

  async muteChannel(channel: string): Promise<void> {
    const clean = (channel || '').trim().toLowerCase();
    if (!clean) return;
    const db = await this.getDb();
    await db.executeSql('INSERT OR REPLACE INTO muted_channels (channel, muted_at) VALUES (?, ?)', [clean, Date.now()]);
  }

  async readHiddenState(): Promise<HiddenFilterState> {
    const db = await this.getDb();
    const hiddenVideoIds = new Set<string>();
    const mutedChannels = new Set<string>();
    const vRows = await db.querySql('SELECT video_id FROM hidden_videos', []);
    try {
      while (vRows.goToNextRow()) {
        hiddenVideoIds.add(vRows.getString(0));
      }
    } finally {
      vRows.close();
    }
    const cRows = await db.querySql('SELECT channel FROM muted_channels', []);
    try {
      while (cRows.goToNextRow()) {
        const ch = cRows.getString(0).trim().toLowerCase();
        if (ch) mutedChannels.add(ch);
      }
    } finally {
      cRows.close();
    }
    return { hiddenVideoIds, mutedChannels };
  }

  async readProgressMap(ids: string[]): Promise<Map<string, number>> {
    const out = new Map<string, number>();
    if (!ids.length) {
      return out;
    }
    const db = await this.getDb();
    for (let offset = 0; offset < ids.length; offset += SQL_IN_CHUNK_SIZE) {
      const chunk = ids.slice(offset, offset + SQL_IN_CHUNK_SIZE);
      const parameters = chunk.map(() => '?').join(',');
      const wRows = await db.querySql('SELECT video_id FROM watch_history WHERE video_id IN (' + parameters + ')', chunk);
      try {
        while (wRows.goToNextRow()) {
          out.set(wRows.getString(0), 1.0);
        }
      } finally {
        wRows.close();
      }
      const cRows = await db.querySql(
        'SELECT video_id, position, duration FROM checkpoints WHERE video_id IN (' + parameters + ')', chunk);
      try {
        while (cRows.goToNextRow()) {
          const vid = cRows.getString(0);
          const pos = cRows.getDouble(1);
          const dur = cRows.getDouble(2);
          if (dur > 0 && pos >= 10) {
            const frac = Math.max(0.05, Math.min(0.95, pos / dur));
            out.set(vid, frac);
          }
        }
      } finally {
        cRows.close();
      }
    }
    return out;
  }

  async readHistory(limit: number): Promise<HomeCard[]> {
    const db = await this.getDb();
    const rows = await db.querySql('SELECT card FROM watch_history ORDER BY watched_at DESC, video_id LIMIT ?', [limit]);
    const result: HomeCard[] = [];
    try {
      while (rows.goToNextRow()) {
        try {
          const parsed = JSON.parse(rows.getString(0)) as HomeCard;
          if (parsed && parsed.id) {
            result.push(parsed);
          }
        } catch (_) {
        }
      }
    } finally {
      rows.close();
    }
    return result;
  }

  async read(id: string): Promise<number> {
    const db = await this.getDb();
    const rows = await db.querySql('SELECT position, duration FROM checkpoints WHERE video_id = ?', [id]);
    try {
      if (rows.goToFirstRow()) {
        const position = rows.getDouble(0);
        return resumable(position, rows.getDouble(1)) ? position : 0;
      }
      return 0;
    } finally {
      rows.close();
    }
  }

  async save(id: string, seconds: number, duration: number, explicitClear: boolean = false): Promise<void> {
    if (!Number.isFinite(seconds) || !Number.isFinite(duration) || duration <= 0) {
      return;
    }
    const db = await this.getDb();
    if (resumable(seconds, duration)) {
      await db.executeSql('INSERT OR REPLACE INTO checkpoints (video_id, position, duration, updated_at) VALUES (?, ?, ?, ?)',
        [id, seconds, duration, Date.now()]);
      await this.maybePrune(db).catch(() => {});
    } else if (completed(seconds, duration) || explicitClear) {
      // Only wipe an existing checkpoint on completion or explicit seek-to-start, not early <10s startup closes.
      await db.executeSql('DELETE FROM checkpoints WHERE video_id = ?', [id]);
    }
  }
}
