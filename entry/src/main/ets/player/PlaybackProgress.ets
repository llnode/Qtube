import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';

function resumable(seconds: number, duration: number): boolean {
  return seconds >= 10 && duration > 0 && duration - seconds > 10 && seconds / duration < 0.95;
}

export class PlaybackProgress {
  private db: Promise<relationalStore.RdbStore>;

  constructor(context: common.UIAbilityContext) {
    this.db = this.open(context);
  }

  private async open(context: common.UIAbilityContext): Promise<relationalStore.RdbStore> {
    const db = await relationalStore.getRdbStore(context, {
      name: 'playback_progress.db',
      securityLevel: relationalStore.SecurityLevel.S1
    });
    await db.executeSql('CREATE TABLE IF NOT EXISTS checkpoints (' +
      'video_id TEXT PRIMARY KEY, position REAL NOT NULL, duration REAL NOT NULL)');
    return db;
  }

  async read(id: string): Promise<number> {
    const db = await this.db;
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

  async save(id: string, seconds: number, duration: number): Promise<void> {
    if (!Number.isFinite(seconds) || !Number.isFinite(duration) || duration <= 0) {
      return;
    }
    const db = await this.db;
    if (resumable(seconds, duration)) {
      await db.executeSql('INSERT OR REPLACE INTO checkpoints (video_id, position, duration) VALUES (?, ?, ?)',
        [id, seconds, duration]);
    } else {
      await db.executeSql('DELETE FROM checkpoints WHERE video_id = ?', [id]);
    }
  }
}
