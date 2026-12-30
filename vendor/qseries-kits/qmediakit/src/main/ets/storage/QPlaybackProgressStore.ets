// @qseries/qmediakit — Namespaced Watch/Listen Progress & Resume Bookmark LRU Store.
// Debounces and strictly serializes `put().then(flush)` writes so rapid progress ticks never
// hammer flash storage or let an older write overwrite a newer state.

import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';

export interface QSavedProgressEntry {
  positionSec: number;
  durationSec: number;
  updatedAt: number;
}

export interface QProgressStoreOptions {
  storeName?: string;
  maxEntries?: number;
  minSaveSec?: number;
  minResumeSec?: number;
  completionMarginSec?: number;
  /** Debounce interval for persisting writes to Preferences (default 250 ms; 0 for immediate serialized write). */
  persistDebounceMs?: number;
}

export class QPlaybackProgressStore {
  private readonly storeName: string;
  private readonly maxEntries: number;
  private readonly minSaveSec: number;
  private readonly minResumeSec: number;
  private readonly completionMarginSec: number;
  private readonly persistDebounceMs: number;
  private store?: preferences.Preferences;
  private entries: Map<string, QSavedProgressEntry> = new Map();
  private persistTimer: number = -1;
  private persistDirty: boolean = false;
  private persistChain: Promise<void> = Promise.resolve();

  constructor(options?: QProgressStoreOptions) {
    this.storeName = options?.storeName ?? 'qmediakit-progress-v1';
    this.maxEntries = options?.maxEntries ?? 300;
    this.minSaveSec = options?.minSaveSec ?? 2;
    this.minResumeSec = options?.minResumeSec ?? 5;
    this.completionMarginSec = options?.completionMarginSec ?? 20;
    this.persistDebounceMs = Math.max(0, options?.persistDebounceMs ?? 250);
  }

  async init(context: common.Context): Promise<void> {
    if (this.store) return;
    this.store = await preferences.getPreferences(context, { name: this.storeName });
    const raw = (await this.store.get('items', '{}')) as string;
    try {
      const obj = JSON.parse(raw) as Record<string, QSavedProgressEntry>;
      const keys = Object.keys(obj);
      for (let i = 0; i < keys.length; i++) {
        const entry = obj[keys[i]];
        if (entry && Number.isFinite(entry.positionSec)) {
          this.entries.set(keys[i], entry);
        }
      }
    } catch (_) {}
  }

  getEntry(mediaId: string): QSavedProgressEntry | undefined {
    return this.entries.get(mediaId);
  }

  getResumeSec(mediaId: string): number {
    const e = this.entries.get(mediaId);
    if (!e || e.positionSec < this.minResumeSec) return 0;
    if (e.durationSec > 60 && e.positionSec > e.durationSec - this.completionMarginSec) {
      return 0;
    }
    return e.positionSec;
  }

  save(mediaId: string, positionSec: number, durationSec: number): void {
    if (!mediaId || !Number.isFinite(positionSec) || positionSec < this.minSaveSec) return;
    // Refresh insertion order for true LRU eviction.
    if (this.entries.has(mediaId)) {
      this.entries.delete(mediaId);
    }
    this.entries.set(mediaId, {
      positionSec: Math.floor(positionSec),
      durationSec: Number.isFinite(durationSec) && durationSec > 0 ? Math.floor(durationSec) : 0,
      updatedAt: Date.now()
    });
    while (this.entries.size > this.maxEntries) {
      const oldestKey = this.entries.keys().next().value as string | undefined;
      if (!oldestKey) break;
      this.entries.delete(oldestKey);
    }
    this.schedulePersist();
  }

  remove(mediaId: string): void {
    if (this.entries.delete(mediaId)) {
      this.schedulePersist();
    }
  }

  clear(): void {
    this.entries.clear();
    this.schedulePersist();
  }

  /**
   * Immediately flushes any debounced pending write through the serialized persistence queue.
   */
  flush(): Promise<void> {
    if (this.persistTimer >= 0) {
      clearTimeout(this.persistTimer);
      this.persistTimer = -1;
    }
    if (!this.store || !this.persistDirty) {
      return this.persistChain;
    }
    return this.enqueueWrite();
  }

  private schedulePersist(): void {
    this.persistDirty = true;
    if (!this.store) return;
    if (this.persistDebounceMs <= 0) {
      this.enqueueWrite();
      return;
    }
    if (this.persistTimer >= 0) {
      clearTimeout(this.persistTimer);
    }
    this.persistTimer = setTimeout(() => {
      this.persistTimer = -1;
      if (this.persistDirty && this.store) {
        this.enqueueWrite();
      }
    }, this.persistDebounceMs);
  }

  private serializeEntries(): string {
    const out: Record<string, QSavedProgressEntry> = {};
    this.entries.forEach((v: QSavedProgressEntry, k: string) => {
      out[k] = v;
    });
    return JSON.stringify(out);
  }

  private enqueueWrite(): Promise<void> {
    const store = this.store;
    if (!store) return this.persistChain;
    this.persistDirty = false;
    const payload = this.serializeEntries();
    const task = this.persistChain.catch(() => {}).then(async () => {
      await store.put('items', payload);
      await store.flush();
    }).catch(() => {});
    this.persistChain = task;
    return task;
  }
}
