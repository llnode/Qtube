import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { fileIo as fs } from '@kit.CoreFileKit';

export interface DownloadedVideo {
  id: string;
  title: string;
  channel: string;
  duration: number;
  path: string;
}

export class DownloadLibrary {
  private static sharedDb?: Promise<relationalStore.RdbStore>;
  private static activeParts: Set<string> = new Set();
  private static activeSaves: Set<string> = new Set();
  private static saveRevision: number = 0;
  readonly folder: string;
  private context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
    this.folder = context.filesDir + '/downloads';
  }

  static markPartActive(partPath: string): void {
    DownloadLibrary.activeParts.add(partPath);
  }

  static markPartDone(partPath: string): void {
    DownloadLibrary.activeParts.delete(partPath);
  }

  private getDb(): Promise<relationalStore.RdbStore> {
    if (!DownloadLibrary.sharedDb) {
      DownloadLibrary.sharedDb = this.open().catch((err: Error) => {
        DownloadLibrary.sharedDb = undefined;
        throw err;
      });
    }
    return DownloadLibrary.sharedDb;
  }

  private async open(): Promise<relationalStore.RdbStore> {
    const db = await relationalStore.getRdbStore(this.context, {
      name: 'downloads.db', securityLevel: relationalStore.SecurityLevel.S1
    });
    await db.executeSql('CREATE TABLE IF NOT EXISTS downloads (' +
      'video_id TEXT PRIMARY KEY, title TEXT NOT NULL, channel TEXT NOT NULL, duration REAL NOT NULL, saved_at INTEGER NOT NULL)');
    return db;
  }

  async save(tempPath: string, id: string, title: string, channel: string, duration: number): Promise<void> {
    const db = await this.getDb();
    await fs.mkdir(this.folder, true).catch(() => {});
    const destination = this.folder + '/' + id + '.mp4';
    const backup = destination + '.bak';
    DownloadLibrary.saveRevision++;
    DownloadLibrary.activeSaves.add(id);
    DownloadLibrary.markPartActive(backup);
    try {
      const hadPrevious = await fs.access(destination).catch(() => false);
      if (hadPrevious) {
        await fs.unlink(backup).catch(() => {});
        await fs.rename(destination, backup);
      }
      try {
        await fs.rename(tempPath, destination);
        await db.executeSql('INSERT OR REPLACE INTO downloads (video_id, title, channel, duration, saved_at) VALUES (?, ?, ?, ?, ?)',
          [id, title, channel, duration, Date.now()]);
        if (hadPrevious) {
          await fs.unlink(backup).catch(() => {});
        }
      } catch (error) {
        await fs.unlink(destination).catch(() => {});
        if (hadPrevious) {
          await fs.rename(backup, destination).catch(() => {});
        }
        throw error instanceof Error ? error : new Error(String(error));
      }
    } finally {
      DownloadLibrary.markPartDone(backup);
      DownloadLibrary.activeSaves.delete(id);
      DownloadLibrary.saveRevision++;
    }
  }

  async remove(id: string): Promise<void> {
    const db = await this.getDb();
    await db.executeSql('DELETE FROM downloads WHERE video_id = ?', [id]);
    await fs.unlink(this.folder + '/' + id + '.mp4').catch(() => {});
  }

  async sweepOrphanParts(): Promise<void> {
    try {
      const entries = await fs.listFile(this.folder);
      for (const name of entries) {
        if (!name.endsWith('.part') && !name.endsWith('.bak')) {
          continue;
        }
        const full = this.folder + '/' + name;
        if (DownloadLibrary.activeParts.has(full)) {
          continue;
        }
        await fs.unlink(full).catch(() => {});
      }
    } catch (_) {
      // Folder may not exist yet.
    }
  }

  async list(): Promise<DownloadedVideo[]> {
    const db = await this.getDb();
    this.sweepOrphanParts().catch(() => {});
    const records: DownloadedVideo[] = [];
    const savedAts: number[] = [];
    const rows = await db.querySql('SELECT video_id, title, channel, duration, saved_at FROM downloads ORDER BY saved_at DESC');
    try {
      while (rows.goToNextRow()) {
        const id = rows.getString(0);
        records.push({
          id, title: rows.getString(1), channel: rows.getString(2), duration: rows.getDouble(3),
          path: this.folder + '/' + id + '.mp4'
        });
        savedAts.push(rows.getLong(4));
      }
    } finally {
      rows.close();
    }
    const revBefore = DownloadLibrary.saveRevision;
    const existence = await Promise.all(records.map(record => fs.access(record.path).catch(() => false)));
    const available: DownloadedVideo[] = [];
    const staleIds: string[] = [];
    const staleSavedAts: number[] = [];
    for (let i = 0; i < records.length; i++) {
      if (existence[i]) {
        available.push(records[i]);
      } else if (DownloadLibrary.saveRevision !== revBefore) {
        if (await fs.access(records[i].path).catch(() => false)) {
          available.push(records[i]);
        }
      } else if (!DownloadLibrary.activeSaves.has(records[i].id)) {
        staleIds.push(records[i].id);
        staleSavedAts.push(savedAts[i]);
      }
    }
    if (staleIds.length > 0 && DownloadLibrary.saveRevision === revBefore) {
      for (let i = 0; i < staleIds.length; i++) {
        const id = staleIds[i];
        const savedAt = staleSavedAts[i];
        if (DownloadLibrary.activeSaves.has(id) || DownloadLibrary.saveRevision !== revBefore) {
          continue;
        }
        if (await fs.access(this.folder + '/' + id + '.mp4').catch(() => false)) {
          continue;
        }
        if (DownloadLibrary.activeSaves.has(id) || DownloadLibrary.saveRevision !== revBefore) {
          continue;
        }
        await db.executeSql('DELETE FROM downloads WHERE video_id = ? AND saved_at = ?', [id, savedAt]).catch(() => {});
      }
    }
    return available;
  }
}
