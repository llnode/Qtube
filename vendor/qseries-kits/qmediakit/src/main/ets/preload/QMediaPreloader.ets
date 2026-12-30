// @qseries/qmediakit — Two-Tier Adaptive Media Preloader & Flash LRU Cache.
// Generalizes Qgram/Tiktoq's ReelsPreloader for any Q-series feed or playlist:
// 1. Adapts sliding window & byte budgets to QNetMonitor (@qseries/qnetworkkit) + pluggable QThermalBudgetSource.
// 2. Optional remote head-warm hook (for apps with a VPS/cloud relay bridge).
// 3. Atomic async .part -> .mp4 flash cache with ISO BMFF box validation and LRU cap pruning.
// 4. Cold-start bandwidth yielding (`prioritize()`) so background downloads never starve the active stream.

import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  getHeaderCaseInsensitive,
  normalizeHeaders,
  QNetMonitor,
  QNetworkTier
} from '@qseries/qnetworkkit';
import {
  QThermalBudgetSource,
  QThermalGuard,
  QThermalTier
} from '../policy/QThermalGuard';
import {
  applyThermalBudgetToPreload,
  baseProfileForNetwork,
  isValidIsoBmffHeader,
  QDiskIndexEntry,
  QPreloadProfile,
  sanitizePreloadCacheKey,
  selectLruEvictions
} from './QPreloadPolicy';

const DOMAIN = 0xD010;
const TAG = 'QMediaPreloader';

export interface QMediaPreloadItem {
  id: string;
  url: string;
  /** Optional known byte size; skips disk download immediately if > profile.maxDiskFileBytes. */
  contentLength?: number;
  /** Set true for split-audio DASH HDR streams that should not download a muxed SDR file to flash. */
  skipDiskCache?: boolean;
  headers?: Record<string, string>;
}

export interface QMediaPreloadCacheStats {
  count: number;
  totalBytes: number;
  totalMb: number;
}

export interface QMediaPreloadPrioritizeOptions {
  /** Abort in-flight downloads for media IDs other than `activeMediaId` during cold start (default `true`). */
  abortCompeting?: boolean;
  /** Abort a duplicate in-flight background download for `activeMediaId` itself (default `false`). */
  abortActive?: boolean;
  /** Milliseconds to defer starting new queued background downloads while `activeMediaId` cold-starts (default `1400`). */
  yieldMs?: number;
}

export interface QMediaPreloaderConfig {
  /** Base app cache directory (`context.cacheDir`). */
  baseCacheDir: string;
  /** Subdirectory name isolating this app's cache (default `'qmediakit_preload'`). */
  namespace?: string;
  /** Optional pluggable thermal source (defaults to QThermalGuard.asBudgetSource()). */
  thermalSource?: QThermalBudgetSource;
  /** Optional network tier override (defaults to QNetMonitor.getStatus().tier). */
  getNetworkTier?: () => QNetworkTier;
  /** Optional URL normalizer (e.g. unwrapping loopback relay URLs back to raw CDN URLs). */
  resolveDownloadUrl?: (item: QMediaPreloadItem) => string;
  /** Optional request header factory per download URL. */
  buildRequestHeaders?: (item: QMediaPreloadItem, resolvedUrl: string) => Record<string, string> | undefined;
  /** Optional Tier-1 remote head-warm callback invoked for upcoming window IDs. */
  onRemoteWarmWindow?: (items: QMediaPreloadItem[], profile: QPreloadProfile) => Promise<void>;
  /** Optional validator for downloaded media bytes (defaults to ISO BMFF / MP4 box validation). */
  validateBytes?: (headBytes: Uint8Array) => boolean;
}

interface ActiveDownload {
  id: string;
  aborted: boolean;
  req: http.HttpRequest | null;
}

export class QMediaPreloader {
  private readonly config: QMediaPreloaderConfig;
  private readonly cacheDir: string;
  private readonly thermalSource: QThermalBudgetSource;
  private readonly validateBytes: (headBytes: Uint8Array) => boolean;

  private activeMediaId: string = '';
  private paused: boolean = false;
  private runningWorkers: number = 0;
  private pendingQueue: QMediaPreloadItem[] = [];
  private activeById: Map<string, ActiveDownload> = new Map();
  private diskIndex: Map<string, QDiskIndexEntry> = new Map();
  private diskTotalBytes: number = 0;
  private oversizedIds: Set<string> = new Set();
  private lastWarmSignature: string = '';
  private lastWarmAt: number = 0;
  private yieldUntilMs: number = 0;
  private yieldResumeTimer: number = -1;
  private lastProfile: QPreloadProfile | null = null;
  private cacheEpoch: number = 0;
  private disposed: boolean = false;

  private readonly onThermalChanged = (tier: QThermalTier, _level: number): void => {
    if (tier === 'hot') {
      hilog.info(DOMAIN, TAG, 'Thermal hot: pausing background flash preloads');
      this.abortAllDownloads();
    }
  };

  constructor(config: QMediaPreloaderConfig) {
    this.config = config;
    const rawNs = config.namespace && config.namespace.trim().length > 0 ? config.namespace.trim() : 'qmediakit_preload';
    const ns = sanitizePreloadCacheKey(rawNs) || 'qmediakit_preload';
    this.cacheDir = config.baseCacheDir ? `${config.baseCacheDir}/${ns}` : '';
    this.thermalSource = config.thermalSource ?? QThermalGuard.asBudgetSource();
    this.validateBytes = config.validateBytes ?? isValidIsoBmffHeader;
    this.thermalSource.addListener(this.onThermalChanged);
    if (this.cacheDir) {
      try {
        fs.mkdirSync(this.cacheDir, true);
      } catch (_) {}
      this.hydrateDiskIndexAsync().catch(() => {});
    }
  }

  private markOversized(mediaId: string): void {
    if (!mediaId) return;
    if (this.oversizedIds.size >= 200) {
      const oldest = this.oversizedIds.values().next().value as string | undefined;
      if (oldest) this.oversizedIds.delete(oldest);
    }
    this.oversizedIds.add(mediaId);
  }

  private localPathFor(mediaId: string): string {
    return `${this.cacheDir}/${sanitizePreloadCacheKey(mediaId)}.mp4`;
  }

  private async hydrateDiskIndexAsync(): Promise<void> {
    if (!this.cacheDir || this.disposed) return;
    const epoch = this.cacheEpoch;
    try {
      const names = await fs.listFile(this.cacheDir);
      if (this.disposed || epoch !== this.cacheEpoch) return;
      const nextMap = new Map<string, QDiskIndexEntry>();
      let total = 0;
      for (let i = 0; i < names.length; i++) {
        if (this.disposed || epoch !== this.cacheEpoch) return;
        const name = names[i];
        const fullPath = `${this.cacheDir}/${name}`;
        if (name.endsWith('.part')) {
          fs.unlink(fullPath).catch(() => {});
          continue;
        }
        if (!name.endsWith('.mp4')) continue;
        try {
          const st = await fs.stat(fullPath);
          if (this.disposed || epoch !== this.cacheEpoch) return;
          if (st.size < 8192) {
            fs.unlink(fullPath).catch(() => {});
            continue;
          }
          const f = await fs.open(fullPath, fs.OpenMode.READ_ONLY);
          let valid = false;
          try {
            const probe = new ArrayBuffer(12);
            const readLen = await fs.read(f.fd, probe);
            valid = readLen >= 12 && this.validateBytes(new Uint8Array(probe));
          } finally {
            await fs.close(f).catch(() => {});
          }
          if (this.disposed || epoch !== this.cacheEpoch) return;
          if (!valid) {
            fs.unlink(fullPath).catch(() => {});
            continue;
          }
          const key = name.slice(0, -4);
          nextMap.set(key, { key, path: fullPath, size: st.size, mtime: st.mtime });
          total += st.size;
        } catch (_) {}
      }
      if (this.disposed || epoch !== this.cacheEpoch) return;
      this.diskIndex.forEach((entry: QDiskIndexEntry, k: string) => {
        if (!nextMap.has(k)) {
          nextMap.set(k, entry);
          total += entry.size;
        }
      });
      this.diskIndex = nextMap;
      this.diskTotalBytes = total;
    } catch (_) {}
  }

  getProfile(): QPreloadProfile {
    let netTier: QNetworkTier = 'default';
    try {
      netTier = this.config.getNetworkTier
        ? this.config.getNetworkTier()
        : QNetMonitor.getStatus().tier;
    } catch (_) {
      netTier = 'default';
    }
    return applyThermalBudgetToPreload(baseProfileForNetwork(netTier), this.thermalSource.getTier());
  }

  setPaused(paused: boolean): void {
    this.paused = paused;
    if (paused) {
      this.abortAllDownloads();
    }
  }

  /**
   * Called when an item becomes active: pauses queued background prefetching briefly (`yieldMs`)
   * so the active player cold-starts at full bandwidth.
   *
   * Supports both legacy `(activeMediaId, yieldMs)` and options `(activeMediaId, options)` or
   * `(activeMediaId, yieldMs, options)` forms:
   * - Default `{ abortCompeting: true, abortActive: false }` preserves legacy behavior.
   * - Non-destructive yield `{ abortCompeting: false, abortActive: true }` aborts only a duplicate
   *   in-flight download for `activeMediaId` without killing an already-in-flight upcoming Reel.
   */
  prioritize(
    activeMediaId: string,
    yieldMsOrOptions: number | QMediaPreloadPrioritizeOptions = 1400,
    options?: QMediaPreloadPrioritizeOptions
  ): void {
    this.activeMediaId = activeMediaId;
    this.pendingQueue = this.pendingQueue.filter((it: QMediaPreloadItem) => it.id !== activeMediaId);

    let effectiveYieldMs: number = 1400;
    let resolvedOptions: QMediaPreloadPrioritizeOptions | undefined = options;
    if (typeof yieldMsOrOptions === 'number') {
      effectiveYieldMs = yieldMsOrOptions;
    } else if (yieldMsOrOptions !== undefined) {
      resolvedOptions = yieldMsOrOptions;
      if (yieldMsOrOptions.yieldMs !== undefined) {
        effectiveYieldMs = yieldMsOrOptions.yieldMs;
      }
    }

    const abortCompeting = resolvedOptions?.abortCompeting !== false;
    const abortActive = resolvedOptions?.abortActive === true;

    if (abortActive) {
      const activeDl = this.activeById.get(activeMediaId);
      if (activeDl) {
        activeDl.aborted = true;
        try { activeDl.req?.destroy(); } catch (_) {}
      }
    }

    const isCold = !this.getReadyLocalPath(activeMediaId);
    if (isCold && effectiveYieldMs > 0) {
      this.yieldUntilMs = Math.max(this.yieldUntilMs, Date.now() + effectiveYieldMs);
      if (abortCompeting) {
        this.activeById.forEach((dl: ActiveDownload) => {
          if (dl.id !== activeMediaId) {
            dl.aborted = true;
            try { dl.req?.destroy(); } catch (_) {}
          }
        });
      }
    }
  }

  getReadyLocalPath(mediaId: string): string {
    if (!this.cacheDir || !mediaId) return '';
    const key = sanitizePreloadCacheKey(mediaId);
    const hit = this.diskIndex.get(key);
    if (hit) {
      hit.mtime = Date.now();
      return hit.path;
    }
    return '';
  }

  evictLocal(mediaId: string): void {
    if (!this.cacheDir || !mediaId) return;
    const key = sanitizePreloadCacheKey(mediaId);
    const existing = this.diskIndex.get(key);
    if (existing) {
      this.diskIndex.delete(key);
      this.diskTotalBytes = Math.max(0, this.diskTotalBytes - existing.size);
    }
    fs.unlink(this.localPathFor(mediaId)).catch(() => {});
  }

  /**
   * Updates the sliding preload window around `currentIndex` in an ordered playlist/feed.
   */
  updateWindow(items: QMediaPreloadItem[], currentIndex: number, allowDiskCache: boolean = true): void {
    if (this.disposed || this.paused || items.length === 0) return;
    const profile = this.getProfile();
    if (profile.windowAhead <= 0) return;

    const upcoming: QMediaPreloadItem[] = [];
    const diskTargets: QMediaPreloadItem[] = [];
    for (let offset = 1; offset <= profile.windowAhead; offset++) {
      const idx = currentIndex + offset;
      if (idx < 0 || idx >= items.length) break;
      const item = items[idx];
      if (!item || !item.id || !item.url) continue;
      upcoming.push(item);
      if (
        allowDiskCache &&
        offset <= profile.diskAhead &&
        !item.skipDiskCache &&
        !this.oversizedIds.has(item.id) &&
        !this.getReadyLocalPath(item.id)
      ) {
        diskTargets.push(item);
      }
    }
    if (upcoming.length === 0) return;

    if (allowDiskCache && diskTargets.length > 0 && profile.concurrency > 0) {
      this.enqueueDiskDownloads(diskTargets, profile);
    }

    if (this.config.onRemoteWarmWindow) {
      const sig = upcoming.map((it: QMediaPreloadItem) => it.id).join(',');
      const now = Date.now();
      if (sig !== this.lastWarmSignature || now - this.lastWarmAt > 8000) {
        this.lastWarmSignature = sig;
        this.lastWarmAt = now;
        this.config.onRemoteWarmWindow(upcoming, profile).catch(() => {});
      }
    }
  }

  private enqueueDiskDownloads(targets: QMediaPreloadItem[], profile: QPreloadProfile): void {
    if (!this.cacheDir || this.paused || this.disposed) return;
    this.lastProfile = profile;
    this.pendingQueue = targets.filter(
      (it: QMediaPreloadItem) => it.id !== this.activeMediaId && !this.activeById.has(it.id)
    );
    this.pumpWorkers(profile);
  }

  private pumpWorkers(profile: QPreloadProfile): void {
    if (this.disposed || this.paused || this.pendingQueue.length === 0) return;
    const waitMs = this.yieldUntilMs - Date.now();
    if (waitMs > 0) {
      if (this.yieldResumeTimer < 0) {
        this.yieldResumeTimer = setTimeout(() => {
          this.yieldResumeTimer = -1;
          if (!this.disposed && this.lastProfile) {
            this.pumpWorkers(this.lastProfile);
          }
        }, waitMs + 20);
      }
      return;
    }

    while (!this.disposed && !this.paused && this.runningWorkers < profile.concurrency && this.pendingQueue.length > 0) {
      const item = this.pendingQueue.shift();
      if (!item || item.id === this.activeMediaId) continue;
      if (item.skipDiskCache || this.oversizedIds.has(item.id) || this.getReadyLocalPath(item.id)) continue;
      if (item.contentLength && item.contentLength > profile.maxDiskFileBytes) {
        this.markOversized(item.id);
        continue;
      }
      const downloadUrl = this.config.resolveDownloadUrl ? this.config.resolveDownloadUrl(item) : item.url;
      if (!downloadUrl || !/^https?:\/\//i.test(downloadUrl)) continue;

      this.runningWorkers++;
      this.downloadSingle(item, downloadUrl, profile)
        .catch(() => {})
        .finally(() => {
          this.runningWorkers = Math.max(0, this.runningWorkers - 1);
          if (!this.disposed) {
            this.pumpWorkers(this.lastProfile || profile);
          }
        });
    }
  }

  private async downloadSingle(item: QMediaPreloadItem, url: string, profile: QPreloadProfile): Promise<void> {
    const epoch = this.cacheEpoch;
    const finalPath = this.localPathFor(item.id);
    const partPath = `${finalPath}.part`;
    const req = http.createHttp();
    const state: ActiveDownload = { id: item.id, aborted: false, req };
    this.activeById.set(item.id, state);
    let partCreated = false;

    try {
      const extraHeaders = this.config.buildRequestHeaders
        ? this.config.buildRequestHeaders(item, url)
        : item.headers;
      const reqOpts: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        maxLimit: profile.maxDiskFileBytes + 512 * 1024,
        connectTimeout: 12000,
        readTimeout: 25000
      };
      if (extraHeaders) {
        reqOpts.header = extraHeaders;
      }
      const resp = await req.request(url, reqOpts);
      if (state.aborted || this.paused || this.disposed || resp.responseCode < 200 || resp.responseCode >= 300) {
        return;
      }
      const hdrs = normalizeHeaders(resp.header as Object);
      const rawCt = getHeaderCaseInsensitive(hdrs, 'content-type').toLowerCase();
      if (rawCt.startsWith('image/') || rawCt.includes('text/') || rawCt.includes('json') ||
        rawCt.includes('html') || rawCt.includes('xml')) {
        return;
      }
      const expectedLen = Number(getHeaderCaseInsensitive(hdrs, 'content-length') || 0);
      const data = resp.result as ArrayBuffer;
      if (!data || data.byteLength < 8192 || data.byteLength > profile.maxDiskFileBytes) {
        if (expectedLen > profile.maxDiskFileBytes || (data && data.byteLength > profile.maxDiskFileBytes)) {
          this.markOversized(item.id);
        }
        return;
      }
      if (expectedLen > 0 && data.byteLength < expectedLen) {
        hilog.warn(DOMAIN, TAG, 'Discarding truncated preload %{public}s', item.id);
        return;
      }
      if (!this.validateBytes(new Uint8Array(data, 0, Math.min(12, data.byteLength)))) {
        hilog.warn(DOMAIN, TAG, 'Discarding invalid media header %{public}s (ct=%{public}s)', item.id, rawCt);
        return;
      }

      partCreated = true;
      const file = await fs.open(partPath, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY);
      try {
        await fs.write(file.fd, data);
      } finally {
        await fs.close(file).catch(() => {});
      }
      if (state.aborted || this.paused || this.disposed || epoch !== this.cacheEpoch) {
        fs.unlink(partPath).catch(() => {});
        return;
      }
      await fs.rename(partPath, finalPath);
      partCreated = false;
      if (this.disposed || epoch !== this.cacheEpoch) {
        fs.unlink(finalPath).catch(() => {});
        return;
      }

      const safeKey = sanitizePreloadCacheKey(item.id);
      const prev = this.diskIndex.get(safeKey);
      if (prev) {
        this.diskTotalBytes = Math.max(0, this.diskTotalBytes - prev.size);
      }
      this.diskIndex.set(safeKey, { key: safeKey, path: finalPath, size: data.byteLength, mtime: Date.now() });
      this.diskTotalBytes += data.byteLength;
      this.enforceDiskCap(profile.diskCacheCapBytes);
    } catch (err) {
      const msg = String(err || '').toLowerCase();
      if (msg.includes('2300023') || msg.includes('maximum limit') || msg.includes('exceeds')) {
        this.markOversized(item.id);
      }
      if (partCreated) {
        fs.unlink(partPath).catch(() => {});
      }
    } finally {
      if (this.activeById.get(item.id) === state) {
        this.activeById.delete(item.id);
      }
      try { req.destroy(); } catch (_) {}
    }
  }

  private enforceDiskCap(capBytes: number): void {
    if (!this.cacheDir || capBytes <= 0 || this.diskTotalBytes <= capBytes) return;
    const all: QDiskIndexEntry[] = [];
    this.diskIndex.forEach((entry: QDiskIndexEntry) => {
      all.push(entry);
    });
    const toEvict = selectLruEvictions(all, capBytes);
    for (let i = 0; i < toEvict.length; i++) {
      const e = toEvict[i];
      this.diskIndex.delete(e.key);
      this.diskTotalBytes = Math.max(0, this.diskTotalBytes - e.size);
      fs.unlink(e.path).catch(() => {});
    }
  }

  abortAllDownloads(): void {
    this.pendingQueue = [];
    this.yieldUntilMs = 0;
    if (this.yieldResumeTimer >= 0) {
      clearTimeout(this.yieldResumeTimer);
      this.yieldResumeTimer = -1;
    }
    this.activeById.forEach((dl: ActiveDownload) => {
      dl.aborted = true;
      try { dl.req?.destroy(); } catch (_) {}
    });
    this.activeById.clear();
  }

  clearDiskCache(): number {
    this.cacheEpoch++;
    if (!this.cacheDir) return 0;
    this.abortAllDownloads();
    const removed = this.diskIndex.size;
    this.diskIndex.forEach((entry: QDiskIndexEntry) => {
      fs.unlink(entry.path).catch(() => {});
    });
    this.diskIndex.clear();
    this.diskTotalBytes = 0;
    fs.listFile(this.cacheDir).then((names: string[]) => {
      for (let i = 0; i < names.length; i++) {
        fs.unlink(`${this.cacheDir}/${names[i]}`).catch(() => {});
      }
    }).catch(() => {});
    return removed;
  }

  getCacheStats(): QMediaPreloadCacheStats {
    return {
      count: this.diskIndex.size,
      totalBytes: this.diskTotalBytes,
      totalMb: Math.round((this.diskTotalBytes / (1024 * 1024)) * 10) / 10
    };
  }

  dispose(): void {
    this.disposed = true;
    this.cacheEpoch++;
    this.abortAllDownloads();
    this.thermalSource.removeListener(this.onThermalChanged);
  }
}
