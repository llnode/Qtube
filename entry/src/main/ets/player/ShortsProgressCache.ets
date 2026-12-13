export const MAX_SHORTS_PROGRESS_CACHE = 20;

export interface ShortProgressEntry {
  id: string;
  seconds: number;
}

/**
 * Rolling LRU cache for Shorts playback positions.
 * Retains up to `maxEntries` (default 20) recently played Shorts so swiping
 * back and forth immediately restores each Short's exact last playback position.
 */
export class ShortsProgressCache {
  private readonly maxEntries: number;
  private readonly entries: Map<string, number> = new Map();

  constructor(maxEntries: number = MAX_SHORTS_PROGRESS_CACHE) {
    this.maxEntries = Math.max(1, Math.floor(maxEntries));
  }

  /**
   * Record or update playback progress for a Short.
   * - Completed Shorts reset progress to 0 (evicted so revisiting starts cleanly from 0).
   * - Tiny startup positions (< 0.35s) do not clobber an existing saved position unless `explicit` is true.
   * - Touches the entry as most-recently-used and evicts the oldest entry beyond `maxEntries`.
   */
  record(
    id: string,
    seconds: number,
    duration: number = 0,
    completed: boolean = false,
    explicit: boolean = false
  ): boolean {
    const cleanId = (id || '').trim();
    if (!cleanId || !Number.isFinite(seconds) || seconds < 0) {
      return false;
    }
    const isCompleted = completed ||
      (Number.isFinite(duration) && duration > 1.5 && seconds >= Math.max(0, duration - 0.8));
    if (isCompleted) {
      return this.entries.delete(cleanId);
    }
    if (seconds < 0.35) {
      if (explicit) {
        return this.entries.delete(cleanId);
      }
      return false;
    }
    const normalized = Math.round(seconds * 100) / 100;
    const prev = this.entries.get(cleanId);
    this.entries.delete(cleanId);
    this.entries.set(cleanId, normalized);
    this.evictOverflow();
    return prev === undefined || Math.abs(prev - normalized) >= 0.05;
  }

  get(id: string): number {
    const cleanId = (id || '').trim();
    if (!cleanId) {
      return 0;
    }
    return this.entries.get(cleanId) ?? 0;
  }

  getAndTouch(id: string): number {
    const cleanId = (id || '').trim();
    if (!cleanId) {
      return 0;
    }
    const val = this.entries.get(cleanId);
    if (val === undefined) {
      return 0;
    }
    this.entries.delete(cleanId);
    this.entries.set(cleanId, val);
    return val;
  }

  has(id: string): boolean {
    const cleanId = (id || '').trim();
    return cleanId.length > 0 && this.entries.has(cleanId);
  }

  clear(id?: string): void {
    if (id !== undefined) {
      this.entries.delete(id.trim());
    } else {
      this.entries.clear();
    }
  }

  size(): number {
    return this.entries.size;
  }

  keys(): string[] {
    const result: string[] = [];
    this.entries.forEach((_v: number, k: string) => {
      result.push(k);
    });
    return result;
  }

  serialize(): string {
    const list: ShortProgressEntry[] = [];
    this.entries.forEach((seconds: number, id: string) => {
      list.push({ id, seconds });
    });
    return JSON.stringify(list);
  }

  restore(raw: string): void {
    if (!raw || typeof raw !== 'string') {
      return;
    }
    try {
      const parsed = JSON.parse(raw) as ShortProgressEntry[];
      if (!Array.isArray(parsed)) {
        return;
      }
      for (let i = 0; i < parsed.length; i++) {
        const item = parsed[i];
        if (item && typeof item.id === 'string' && typeof item.seconds === 'number' &&
          Number.isFinite(item.seconds) && item.seconds >= 0.35) {
          const cleanId = item.id.trim();
          if (cleanId) {
            this.entries.delete(cleanId);
            this.entries.set(cleanId, Math.round(item.seconds * 100) / 100);
          }
        }
      }
      this.evictOverflow();
    } catch (_) {
      // Ignore corrupt persisted cache.
    }
  }

  private evictOverflow(): void {
    while (this.entries.size > this.maxEntries) {
      const oldest = this.entries.keys().next();
      if (oldest.done) {
        break;
      }
      this.entries.delete(oldest.value);
    }
  }
}
