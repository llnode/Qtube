// @qseries/qnetworkkit — Race-Safe Atomic Disk LRU Cache with Collision-Free Keys.

import { fileIo as fs } from '@kit.CoreFileKit';

export interface QDiskCacheEntry {
  key: string;
  path: string;
  size: number;
  mtime: number;
}

export interface QDiskCacheStats {
  count: number;
  totalBytes: number;
}

export interface QDiskLruCacheConfig {
  baseCacheDir: string;
  namespace: string;
  extension?: string;
  maxBytes?: number;
  minValidBytes?: number;
  validateHeadBytes?: (head: Uint8Array) => boolean;
}

function fnv1a32Hex(input: string, seed: number): string {
  let h = seed >>> 0;
  for (let i = 0; i < input.length; i++) {
    h ^= input.charCodeAt(i);
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  return h.toString(16).padStart(8, '0');
}

/**
 * Produces a filesystem-safe key with a deterministic 64-bit dual-hash suffix whenever
 * the raw key contains non-alphanumeric chars or exceeds 64 chars (preventing prefix collisions).
 */
export function sanitizeDiskCacheKey(rawKey: string): string {
  const src = rawKey || '';
  if (!src) {
    return 'item';
  }
  const clean = src.replace(/[^a-zA-Z0-9_-]/g, '_');
  if (clean === src && clean.length <= 64) {
    return clean;
  }
  const h1 = fnv1a32Hex(src, 0x811c9dc5);
  const h2 = fnv1a32Hex(`${src.length}:${src}`, 0x9e3779b9);
  const prefix = clean.slice(0, 48) || 'item';
  return `${prefix}_${h1}${h2}`;
}

export function isValidImageMagic(head: Uint8Array): boolean {
  if (!head || head.byteLength < 12) {
    return false;
  }
  if (head[0] === 0xFF && head[1] === 0xD8 && head[2] === 0xFF) return true; // JPEG
  if (head[0] === 0x89 && head[1] === 0x50 && head[2] === 0x4E && head[3] === 0x47) return true; // PNG
  if (head[0] === 0x47 && head[1] === 0x49 && head[2] === 0x46 && head[3] === 0x38) return true; // GIF
  if (head[0] === 0x52 && head[1] === 0x49 && head[2] === 0x46 && head[3] === 0x46 &&
    head[8] === 0x57 && head[9] === 0x45 && head[10] === 0x42 && head[11] === 0x50) {
    return true; // WebP
  }
  return false;
}

export function selectDiskLruEvictions(
  entries: QDiskCacheEntry[],
  maxBytes: number
): QDiskCacheEntry[] {
  const safeCap = Math.max(0, maxBytes);
  let total = 0;
  for (let i = 0; i < entries.length; i++) {
    total += Math.max(0, entries[i].size);
  }
  if (total <= safeCap) {
    return [];
  }
  const sorted = entries.slice().sort((a: QDiskCacheEntry, b: QDiskCacheEntry) => a.mtime - b.mtime);
  const evicted: QDiskCacheEntry[] = [];
  for (let i = 0; i < sorted.length && total > safeCap; i++) {
    evicted.push(sorted[i]);
    total -= Math.max(0, sorted[i].size);
  }
  return evicted;
}

function normalizeStatMtimeMs(rawMtime: number): number {
  if (!Number.isFinite(rawMtime) || rawMtime <= 0) {
    return 0;
  }
  // HarmonyOS fs.Stat.mtime is POSIX seconds (~1.7e9); normalize to milliseconds (~1.7e12).
  return rawMtime < 1e11 ? Math.round(rawMtime * 1000) : Math.round(rawMtime);
}

export class QDiskLruCache {
  private readonly cacheDir: string;
  private readonly ext: string;
  private readonly maxBytes: number;
  private readonly minValidBytes: number;
  private readonly validateHeadBytes?: (head: Uint8Array) => boolean;
  private index: Map<string, QDiskCacheEntry> = new Map();
  private totalBytes: number = 0;
  private writeSeq: number = 0;
  private readyPromise: Promise<void>;
  private pruneChain: Promise<void> = Promise.resolve();
  private readonly activePartFiles: Set<string> = new Set();

  constructor(config: QDiskLruCacheConfig) {
    const ns = sanitizeDiskCacheKey(config.namespace || 'qcache');
    this.cacheDir = config.baseCacheDir ? `${config.baseCacheDir}/${ns}` : '';
    const rawExt = (config.extension || '.bin').trim();
    this.ext = rawExt.startsWith('.') ? rawExt : `.${rawExt}`;
    this.maxBytes = Math.max(1024 * 1024, config.maxBytes ?? 64 * 1024 * 1024);
    this.minValidBytes = Math.max(1, config.minValidBytes ?? 1);
    this.validateHeadBytes = config.validateHeadBytes;
    if (this.cacheDir) {
      try {
        fs.mkdirSync(this.cacheDir, true);
      } catch (_) {}
      this.readyPromise = this.hydrateAsync().catch(() => {});
    } else {
      this.readyPromise = Promise.resolve();
    }
  }

  private pathForKey(safeKey: string): string {
    return `${this.cacheDir}/${safeKey}${this.ext}`;
  }

  async hydrateAsync(): Promise<void> {
    if (!this.cacheDir) return;
    try {
      const names = await fs.listFile(this.cacheDir);
      const next = new Map<string, QDiskCacheEntry>();
      let total = 0;
      for (let i = 0; i < names.length; i++) {
        const name = names[i];
        const full = `${this.cacheDir}/${name}`;
        if (name.endsWith('.part')) {
          if (!this.activePartFiles.has(full)) {
            fs.unlink(full).catch(() => {});
          }
          continue;
        }
        if (!name.endsWith(this.ext)) continue;
        try {
          const st = await fs.stat(full);
          if (st.size < this.minValidBytes) {
            fs.unlink(full).catch(() => {});
            continue;
          }
          if (this.validateHeadBytes) {
            const f = await fs.open(full, fs.OpenMode.READ_ONLY);
            let ok = false;
            try {
              const probeLen = Math.min(16, st.size);
              const buf = new ArrayBuffer(probeLen);
              const n = await fs.read(f.fd, buf);
              ok = n > 0 && this.validateHeadBytes(new Uint8Array(buf, 0, n));
            } finally {
              await fs.close(f).catch(() => {});
            }
            if (!ok) {
              fs.unlink(full).catch(() => {});
              continue;
            }
          }
          const key = name.slice(0, name.length - this.ext.length);
          next.set(key, { key, path: full, size: st.size, mtime: normalizeStatMtimeMs(st.mtime) });
          total += st.size;
        } catch (_) {}
      }
      this.index = next;
      this.totalBytes = total;
      await this.schedulePrune();
    } catch (_) {}
  }

  getPath(rawKey: string): string {
    if (!this.cacheDir || !rawKey) return '';
    const key = sanitizeDiskCacheKey(rawKey);
    const hit = this.index.get(key);
    if (!hit) return '';
    hit.mtime = Date.now();
    return hit.path;
  }

  async putBytes(rawKey: string, data: ArrayBuffer): Promise<string> {
    await this.readyPromise;
    if (!this.cacheDir || !rawKey || data.byteLength < this.minValidBytes) {
      return '';
    }
    if (this.validateHeadBytes) {
      const headLen = Math.min(16, data.byteLength);
      if (!this.validateHeadBytes(new Uint8Array(data, 0, headLen))) {
        return '';
      }
    }
    const key = sanitizeDiskCacheKey(rawKey);
    const finalPath = this.pathForKey(key);
    const seq = ++this.writeSeq;
    const partPath = `${finalPath}.${Date.now()}.${seq}.part`;
    this.activePartFiles.add(partPath);
    let fd = -1;
    try {
      const f = await fs.open(partPath, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY);
      fd = f.fd;
      let offset = 0;
      const totalLen = data.byteLength;
      while (offset < totalLen) {
        const chunk = offset === 0 ? data : data.slice(offset);
        const written = await fs.write(fd, chunk);
        if (written <= 0) {
          throw new Error('Short write to disk cache');
        }
        offset += written;
      }
      await fs.close(fd);
      fd = -1;
      await fs.rename(partPath, finalPath);
      const prev = this.index.get(key);
      if (prev) {
        this.totalBytes = Math.max(0, this.totalBytes - prev.size);
      }
      this.index.set(key, { key, path: finalPath, size: totalLen, mtime: Date.now() });
      this.totalBytes += totalLen;
      await this.schedulePrune();
      return finalPath;
    } catch (_) {
      if (fd >= 0) {
        try { await fs.close(fd); } catch (_e) {}
      }
      fs.unlink(partPath).catch(() => {});
      return '';
    } finally {
      this.activePartFiles.delete(partPath);
    }
  }

  async remove(rawKey: string): Promise<void> {
    await this.readyPromise;
    if (!this.cacheDir || !rawKey) return;
    const key = sanitizeDiskCacheKey(rawKey);
    const prev = this.index.get(key);
    if (prev) {
      this.index.delete(key);
      this.totalBytes = Math.max(0, this.totalBytes - prev.size);
    }
    await fs.unlink(this.pathForKey(key)).catch(() => {});
  }

  async clear(): Promise<void> {
    await this.readyPromise;
    const paths: string[] = [];
    this.index.forEach((entry: QDiskCacheEntry) => {
      paths.push(entry.path);
    });
    this.index.clear();
    this.totalBytes = 0;
    for (let i = 0; i < paths.length; i++) {
      await fs.unlink(paths[i]).catch(() => {});
    }
  }

  getStats(): QDiskCacheStats {
    return { count: this.index.size, totalBytes: this.totalBytes };
  }

  private schedulePrune(): Promise<void> {
    const task = this.pruneChain.then(() => this.pruneIfNeededInternal()).catch(() => {});
    this.pruneChain = task;
    return task;
  }

  private async pruneIfNeededInternal(): Promise<void> {
    if (this.totalBytes <= this.maxBytes) return;
    const all: QDiskCacheEntry[] = [];
    this.index.forEach((entry: QDiskCacheEntry) => {
      all.push(entry);
    });
    const toEvict = selectDiskLruEvictions(all, this.maxBytes);
    for (let i = 0; i < toEvict.length; i++) {
      const item = toEvict[i];
      // Re-verify identity so a concurrently overwritten entry is never unlinked
      if (this.index.get(item.key) !== item) {
        continue;
      }
      this.index.delete(item.key);
      this.totalBytes = Math.max(0, this.totalBytes - item.size);
      await fs.unlink(item.path).catch(() => {});
    }
  }
}
