import { fileIo } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { HomeCard } from './HomeSnapshot';
import { HttpPool } from '../player/HttpPool';

const MAX_THUMBNAIL_BYTES = 280000;
const MAX_CACHED_FILES = 250;
const MAX_CACHED_TOTAL_BYTES = 40 * 1024 * 1024;
const MAX_QUEUE_LENGTH = 120;
const FAILURE_COOLDOWN_MS = 5 * 60 * 1000;

interface HydratedEntry {
  id: string;
  size: number;
  mtime: number;
}

function hasValidImageMagic(buffer: ArrayBuffer): boolean {
  if (buffer.byteLength < 12) {
    return false;
  }
  const bytes = new Uint8Array(buffer, 0, 12);
  // JPEG: FF D8 FF
  if (bytes[0] === 0xFF && bytes[1] === 0xD8 && bytes[2] === 0xFF) {
    return true;
  }
  // PNG: 89 50 4E 47
  if (bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4E && bytes[3] === 0x47) {
    return true;
  }
  // WebP: RIFF....WEBP
  if (bytes[0] === 0x52 && bytes[1] === 0x49 && bytes[2] === 0x46 && bytes[3] === 0x46 &&
    bytes[8] === 0x57 && bytes[9] === 0x45 && bytes[10] === 0x42 && bytes[11] === 0x50) {
    return true;
  }
  return false;
}

export class HomeThumbnails {
  private directory: string;
  private scheduled: Set<string> = new Set();
  private knownCached: Map<string, number> = new Map();
  private pinnedIds: Set<string> = new Set();
  private failedUntil: Map<string, number> = new Map();
  private totalCachedBytes: number = 0;
  private queue: HomeCard[] = [];
  private active: number = 0;
  private readyPromise: Promise<void>;

  constructor(cacheDir: string) {
    this.directory = cacheDir + '/home-thumbnails';
    this.readyPromise = this.hydrate();
  }

  ready(): Promise<void> {
    return this.readyPromise;
  }

  pin(ids: string[]): void {
    this.pinnedIds = new Set(ids);
  }

  private async hydrate(): Promise<void> {
    try {
      await fileIo.mkdir(this.directory, true).catch(() => {});
      const entries = await fileIo.listFile(this.directory);
      const imageNames: string[] = [];
      for (const name of entries) {
        const full = this.directory + '/' + name;
        if (name.endsWith('.tmp')) {
          const baseId = name.endsWith('.img.tmp') ? name.slice(0, -8) : '';
          if (baseId && this.scheduled.has(baseId)) {
            continue;
          }
          try {
            const st = await fileIo.stat(full);
            if (Date.now() - st.mtime * 1000 < 60000) {
              continue;
            }
          } catch (_) {}
          await fileIo.unlink(full).catch(() => {});
        } else if (name.endsWith('.img')) {
          imageNames.push(name);
        }
      }
      const hydrated: HydratedEntry[] = [];
      const batchSize = 16;
      for (let i = 0; i < imageNames.length; i += batchSize) {
        const batch = imageNames.slice(i, i + batchSize);
        const results = await Promise.all(batch.map(async (name: string): Promise<HydratedEntry | undefined> => {
          const full = this.directory + '/' + name;
          try {
            const stat = await fileIo.stat(full);
            return { id: name.slice(0, -4), size: stat.size, mtime: stat.mtime };
          } catch (_) {
            return undefined;
          }
        }));
        for (const item of results) {
          if (item) {
            hydrated.push(item);
          }
        }
      }
      hydrated.sort((a, b) => a.mtime - b.mtime);
      for (const item of hydrated) {
        // Never overwrite an entry that was freshly downloaded while hydrate() was scanning.
        if (this.knownCached.has(item.id)) {
          continue;
        }
        this.knownCached.set(item.id, item.size);
        this.totalCachedBytes += item.size;
      }
      await this.pruneIfNeeded();
    } catch (_) {
      // Cache hydration is best-effort; ArkUI falls back to network URLs.
    }
  }

  private async pruneIfNeeded(): Promise<void> {
    if (this.knownCached.size <= MAX_CACHED_FILES && this.totalCachedBytes <= MAX_CACHED_TOTAL_BYTES) {
      return;
    }
    const keys = Array.from(this.knownCached.keys());
    for (const id of keys) {
      if (this.knownCached.size <= MAX_CACHED_FILES && this.totalCachedBytes <= MAX_CACHED_TOTAL_BYTES) {
        break;
      }
      if (this.pinnedIds.has(id)) {
        continue;
      }
      const size = this.knownCached.get(id) ?? 0;
      this.knownCached.delete(id);
      this.totalCachedBytes = Math.max(0, this.totalCachedBytes - size);
      await fileIo.unlink(this.path(id)).catch(() => {});
    }
  }

  cached(card: HomeCard): string {
    const size = this.knownCached.get(card.id);
    if (size === undefined) {
      return '';
    }
    // Touch key to maintain LRU order.
    this.knownCached.delete(card.id);
    this.knownCached.set(card.id, size);
    return 'file://' + this.path(card.id);
  }

  private path(id: string): string {
    return this.directory + '/' + id + '.img';
  }

  warm(cards: HomeCard[]): void {
    const now = Date.now();
    for (const card of cards) {
      if (this.queue.length >= MAX_QUEUE_LENGTH) {
        break;
      }
      const blockedUntil = this.failedUntil.get(card.id) ?? 0;
      if (!this.scheduled.has(card.id) && !this.knownCached.has(card.id) && blockedUntil <= now) {
        this.scheduled.add(card.id);
        this.queue.push(card);
      }
    }
    this.pump();
    this.readyPromise.then(() => this.pump()).catch(() => {});
  }

  resume(): void {
    this.pump();
    this.readyPromise.then(() => this.pump()).catch(() => {});
  }

  private pump(): void {
    if (AppStorage.get<boolean>('qtubeInBackground') === true) {
      return;
    }
    while (this.active < 6 && this.queue.length > 0) {
      if (AppStorage.get<boolean>('qtubeInBackground') === true) {
        return;
      }
      const card = this.queue.shift();
      if (card) {
        if (this.knownCached.has(card.id)) {
          this.scheduled.delete(card.id);
          continue;
        }
        this.active++;
        this.download(card).finally(() => {
          this.active--;
          this.scheduled.delete(card.id);
          this.pump();
        });
      }
    }
  }

  private async download(card: HomeCard): Promise<void> {
    if (!/^https:\/\/i[0-9]*\.ytimg\.com\//.test(card.image) || !/^[A-Za-z0-9_-]{11}$/.test(card.id)) {
      return;
    }
    const dest = this.path(card.id);
    const temp = dest + '.tmp';
    try {
      const response = await HttpPool.requestArrayBuffer(
        'youtube',
        card.image,
        http.RequestMethod.GET,
        undefined,
        3500,
        4500,
        MAX_THUMBNAIL_BYTES
      );
      if (response.status !== 200 || !(response.body instanceof ArrayBuffer) ||
        response.body.byteLength < 128 || response.body.byteLength > MAX_THUMBNAIL_BYTES ||
        !hasValidImageMagic(response.body)) {
        this.failedUntil.set(card.id, Date.now() + FAILURE_COOLDOWN_MS);
        return;
      }
      const expectedBytes = response.body.byteLength;
      await fileIo.mkdir(this.directory, true).catch(() => {});
      const file = await fileIo.open(temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
      let written = 0;
      try {
        written = await fileIo.write(file.fd, response.body);
      } finally {
        await fileIo.close(file);
      }
      if (written !== expectedBytes) {
        await fileIo.unlink(temp).catch(() => {});
        this.failedUntil.set(card.id, Date.now() + FAILURE_COOLDOWN_MS);
        return;
      }
      await fileIo.rename(temp, dest);
      const prevSize = this.knownCached.get(card.id) ?? 0;
      this.knownCached.delete(card.id);
      this.knownCached.set(card.id, expectedBytes);
      this.totalCachedBytes = Math.max(0, this.totalCachedBytes - prevSize) + expectedBytes;
      this.failedUntil.delete(card.id);
      await this.pruneIfNeeded();
    } catch (_) {
      await fileIo.unlink(temp).catch(() => {});
      this.failedUntil.set(card.id, Date.now() + FAILURE_COOLDOWN_MS);
      // A missing thumbnail can still be fetched through ArkUI when the network returns.
    }
  }
}
