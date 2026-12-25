import { connection, http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { isNativeApiMode, readBridgeConfigFromStorage, resolveDirectYouTubeUserAgent } from './BridgePreferences';
import { resolvePreferredPlaybackHeight } from './PlaybackPreferences';
import { BridgeStreamManifest, RemoteBridgeClient } from './RemoteBridgeClient';

export interface ShortsPreloadProfile {
  tier: string;
  manifestWindow: number;   // 5-10 upcoming Shorts pre-resolved & VPS RAM-warmed
  diskWindow: number;       // 1-5 nearest Shorts pre-downloaded to phone flash for zero-latency playback
  warmBytes: number;        // Bytes pre-warmed into VPS RAM per Short
  maxDiskFileBytes: number; // Skip local disk prefetch if single track exceeds cap (still streams via VPS RAM)
  concurrency: number;      // Concurrent local disk prefetch workers
  diskCacheCapBytes: number;
}

export interface PreloadedShortFiles {
  videoPath: string;
  audioPath: string;
}

interface DiskFileEntry {
  path: string;
  size: number;
  mtime: number;
}

interface ActiveDownload {
  id: string;
  aborted: boolean;
  clients: http.HttpRequest[];
}

const VALID_ID_RE = /^[A-Za-z0-9_-]{11}$/;

export class ShortsPreloader {
  private static cacheDir: string = '';
  private static activeVideoId: string = '';
  private static recentProtectedIds: string[] = [];
  private static paused: boolean = false;
  private static generation: number = 0;
  private static windowSeq: number = 0;
  private static dlSeq: number = 0;
  private static activeById: Map<string, ActiveDownload> = new Map();
  private static currentWindowIds: Set<string> = new Set();
  private static pendingDiskIds: string[] = [];
  private static pendingManifestMap: Map<string, BridgeStreamManifest> = new Map();
  private static runningDiskWorkers: number = 0;
  private static lastRequestedSignature: string = '';
  private static lastRequestedAt: number = 0;
  private static lastWarmSignature: string = '';
  private static lastWarmAt: number = 0;

  static init(baseCacheDir: string): void {
    if (!baseCacheDir) {
      return;
    }
    const dir = baseCacheDir + '/shorts_preload';
    if (ShortsPreloader.cacheDir === dir) {
      return;
    }
    ShortsPreloader.cacheDir = dir;
    try {
      fs.mkdirSync(dir, true);
    } catch (_) {}
    ShortsPreloader.cleanupStrayParts();
  }

  static getProfile(): ShortsPreloadProfile {
    try {
      const net = connection.getDefaultNetSync();
      if (!net || net.netId <= 0) {
        return {
          tier: 'offline',
          manifestWindow: 0,
          diskWindow: 0,
          warmBytes: 0,
          maxDiskFileBytes: 0,
          concurrency: 0,
          diskCacheCapBytes: 0
        };
      }
      const caps = connection.getNetCapabilitiesSync(net);
      const bearers = caps?.bearerTypes ?? [];
      const netCaps = caps?.networkCap ?? [];
      const downKbps = typeof caps?.linkDownBandwidthKbps === 'number' ? caps.linkDownBandwidthKbps : 0;
      const isWifiOrEth = bearers.includes(connection.NetBearType.BEARER_WIFI) ||
        bearers.includes(connection.NetBearType.BEARER_ETHERNET);
      const isNotMetered = netCaps.includes(connection.NetCap.NET_CAPABILITY_NOT_METERED);
      const isCellular = bearers.includes(connection.NetBearType.BEARER_CELLULAR);

      if (isWifiOrEth || (isNotMetered && !isCellular)) {
        // Wi-Fi / Ethernet: keep manifestWindow at 4 for lean memory while caching 3 full 1080p Shorts
        // (up to 12 MiB each, 80 MiB total cap) with 1 MiB VPS RAM head warm for instant swipe/replay.
        return {
          tier: 'wifi',
          manifestWindow: 4,
          diskWindow: 3,
          warmBytes: 1024 * 1024,
          maxDiskFileBytes: 12 * 1024 * 1024,
          concurrency: 2,
          diskCacheCapBytes: 80 * 1024 * 1024
        };
      }
      if (isCellular && downKbps > 0 && downKbps < 20000) {
        // Weak / slow cellular: 3 Shorts ahead with lean 384 KiB RAM head
        return {
          tier: 'cellular-slow',
          manifestWindow: 3,
          diskWindow: 2,
          warmBytes: 384 * 1024,
          maxDiskFileBytes: 4 * 1024 * 1024,
          concurrency: 1,
          diskCacheCapBytes: 24 * 1024 * 1024
        };
      }
      // Fast 5G/4G cellular: moderate 2-Short disk window (up to 8 MiB each, 36 MiB cap) for 1080p replay
      return {
        tier: 'cellular-fast',
        manifestWindow: 3,
        diskWindow: 2,
        warmBytes: 512 * 1024,
        maxDiskFileBytes: 8 * 1024 * 1024,
        concurrency: 1,
        diskCacheCapBytes: 36 * 1024 * 1024
      };
    } catch (_) {
      // Conservative fallback when network capability probe is unavailable
      return {
        tier: 'default',
        manifestWindow: 4,
        diskWindow: 3,
        warmBytes: 768 * 1024,
        maxDiskFileBytes: 10 * 1024 * 1024,
        concurrency: 1,
        diskCacheCapBytes: 64 * 1024 * 1024
      };
    }
  }

  static getReadyLocalFiles(videoId: string, needsAudio: boolean): PreloadedShortFiles | undefined {
    if (!ShortsPreloader.cacheDir || !VALID_ID_RE.test(videoId)) {
      return undefined;
    }
    const vPath = ShortsPreloader.videoPathFor(videoId);
    const aPath = ShortsPreloader.audioPathFor(videoId);
    try {
      if (!fs.accessSync(vPath)) {
        return undefined;
      }
      const vStat = fs.statSync(vPath);
      if (vStat.size < 4096) {
        return undefined;
      }
      if (needsAudio) {
        if (!fs.accessSync(aPath)) {
          return undefined;
        }
        const aStat = fs.statSync(aPath);
        if (aStat.size < 1024) {
          return undefined;
        }
        return { videoPath: vPath, audioPath: aPath };
      }
      return { videoPath: vPath, audioPath: '' };
    } catch (_) {
      return undefined;
    }
  }

  static prioritize(activeVideoId: string, yieldCompetingDownloads: boolean = false): void {
    if (!activeVideoId) {
      return;
    }
    ShortsPreloader.activeVideoId = activeVideoId;
    if (VALID_ID_RE.test(activeVideoId)) {
      ShortsPreloader.recentProtectedIds = ShortsPreloader.recentProtectedIds.filter(id => id !== activeVideoId);
      ShortsPreloader.recentProtectedIds.push(activeVideoId);
      if (ShortsPreloader.recentProtectedIds.length > 3) {
        ShortsPreloader.recentProtectedIds.shift();
      }
    }
    // Remove from pending disk queue and abort any in-flight background download for activeVideoId
    // so active playback never competes with its own background disk prefetch.
    ShortsPreloader.pendingDiskIds = ShortsPreloader.pendingDiskIds.filter(id => id !== activeVideoId);
    const active = ShortsPreloader.activeById.get(activeVideoId);
    if (active) {
      active.aborted = true;
      for (let i = 0; i < active.clients.length; i++) {
        try {
          active.clients[i].destroy();
        } catch (_) {}
      }
      ShortsPreloader.activeById.delete(activeVideoId);
    }
    if (yieldCompetingDownloads) {
      // Cold first-Short open: cancel competing background disk downloads so 100% of bandwidth
      // goes to opening the active Short; watchPlaybackReady() resumes the sliding window immediately after frame 1.
      ShortsPreloader.generation++;
      ShortsPreloader.pendingDiskIds = [];
      ShortsPreloader.activeById.forEach((dl: ActiveDownload) => {
        dl.aborted = true;
        for (let i = 0; i < dl.clients.length; i++) {
          try {
            dl.clients[i].destroy();
          } catch (_) {}
        }
      });
      ShortsPreloader.activeById.clear();
    }
  }

  static resume(): void {
    ShortsPreloader.paused = false;
  }

  static pauseAll(): void {
    ShortsPreloader.paused = true;
    ShortsPreloader.generation++;
    ShortsPreloader.pendingDiskIds = [];
    ShortsPreloader.activeById.forEach((dl: ActiveDownload) => {
      dl.aborted = true;
      for (let i = 0; i < dl.clients.length; i++) {
        try {
          dl.clients[i].destroy();
        } catch (_) {}
      }
    });
    ShortsPreloader.activeById.clear();
  }

  static clearAll(): void {
    ShortsPreloader.pauseAll();
    ShortsPreloader.pendingManifestMap.clear();
    ShortsPreloader.recentProtectedIds = [];
    ShortsPreloader.lastRequestedSignature = '';
    if (!ShortsPreloader.cacheDir) {
      return;
    }
    try {
      const files = fs.listFileSync(ShortsPreloader.cacheDir);
      for (let i = 0; i < files.length; i++) {
        try {
          fs.unlinkSync(ShortsPreloader.cacheDir + '/' + files[i]);
        } catch (_) {}
      }
    } catch (_) {}
    ShortsPreloader.paused = false;
  }

  /**
   * Lightweight manifest & VPS RAM warming for Background / System PiP continuous Shorts playback.
   * Works even while heavy foreground disk downloads are paused, avoiding battery/flash churn while
   * keeping upcoming Short transitions near-instant.
   */
  static warmManifestsOnly(rawIds: string[], skipActiveId: string = '', limit: number = 2,
    warmBytes: number = 256 * 1024): void {
    if (!isNativeApiMode() || limit <= 0) {
      return;
    }
    const targets: string[] = [];
    for (let i = 0; i < rawIds.length && targets.length < limit; i++) {
      const id = rawIds[i];
      if (VALID_ID_RE.test(id) && id !== skipActiveId && !targets.includes(id)) {
        targets.push(id);
      }
    }
    if (targets.length === 0) {
      return;
    }
    const sig = targets.join(',');
    const now = Date.now();
    if (sig === ShortsPreloader.lastWarmSignature && now - ShortsPreloader.lastWarmAt < 4000) {
      return;
    }
    ShortsPreloader.lastWarmSignature = sig;
    ShortsPreloader.lastWarmAt = now;
    const cfg = readBridgeConfigFromStorage();
    const targetHeight = resolvePreferredPlaybackHeight(cfg.maxHeight);
    RemoteBridgeClient.preloadStreamManifests(targets, targetHeight, warmBytes).catch((err: Error) => {
      hilog.warn(0x0, 'QtubeShortsPreload', 'Background manifest warm error: %{public}s', String(err?.message || err));
    });
  }

  static preloadIds(rawIds: string[], skipActiveId: string = ''): void {
    if (ShortsPreloader.paused || !isNativeApiMode() || AppStorage.get<boolean>('qtubeVodPlaybackActive') === true) {
      return;
    }
    const profile = ShortsPreloader.getProfile();
    if (profile.manifestWindow <= 0) {
      return;
    }
    const targets: string[] = [];
    for (let i = 0; i < rawIds.length && targets.length < profile.manifestWindow; i++) {
      const id = rawIds[i];
      if (VALID_ID_RE.test(id) && id !== skipActiveId && !targets.includes(id)) {
        targets.push(id);
      }
    }
    if (targets.length === 0) {
      return;
    }
    const signature = profile.tier + '|' + targets.join(',');
    const now = Date.now();
    if (signature === ShortsPreloader.lastRequestedSignature && now - ShortsPreloader.lastRequestedAt < 2500) {
      return;
    }
    ShortsPreloader.lastRequestedSignature = signature;
    ShortsPreloader.lastRequestedAt = now;
    const gen = ShortsPreloader.generation;
    const seq = ++ShortsPreloader.windowSeq;
    const cfg = readBridgeConfigFromStorage();

    // Update sliding window: keep in-flight downloads that are STILL in the new window,
    // cancel only stale downloads that fell behind the active playback position, and prune manifest map!
    const nextWindow = new Set<string>(targets);
    ShortsPreloader.currentWindowIds = nextWindow;
    ShortsPreloader.pendingManifestMap.forEach((_: BridgeStreamManifest, vid: string) => {
      if (!nextWindow.has(vid) && vid !== ShortsPreloader.activeVideoId && !ShortsPreloader.activeById.has(vid)) {
        ShortsPreloader.pendingManifestMap.delete(vid);
      }
    });
    ShortsPreloader.activeById.forEach((dl: ActiveDownload, vid: string) => {
      if (!nextWindow.has(vid) || vid === skipActiveId) {
        dl.aborted = true;
        for (let i = 0; i < dl.clients.length; i++) {
          try {
            dl.clients[i].destroy();
          } catch (_) {}
        }
        ShortsPreloader.activeById.delete(vid);
      }
    });

    hilog.info(0x0, 'QtubeShortsPreload',
      'Sliding window tier=%{public}s window=%{public}d disk=%{public}d targets=%{public}d',
      profile.tier, profile.manifestWindow, profile.diskWindow, targets.length);

    // RemoteBridgeClient.preloadStreamManifests automatically skips already-cached IDs,
    // so sliding +1 after playing a Short ONLY sends the 1 newly entered Short to the server!
    const targetHeight = resolvePreferredPlaybackHeight(cfg.maxHeight);
    RemoteBridgeClient.preloadStreamManifests(targets, targetHeight, profile.warmBytes)
      .then((manifests: Map<string, BridgeStreamManifest>) => {
        if (ShortsPreloader.paused || gen !== ShortsPreloader.generation || seq !== ShortsPreloader.windowSeq || !ShortsPreloader.cacheDir) {
          return;
        }
        if (profile.diskWindow <= 0) {
          return;
        }
        const diskTargets: string[] = [];
        for (let i = 0; i < targets.length && diskTargets.length < profile.diskWindow; i++) {
          const vid = targets[i];
          if (!ShortsPreloader.currentWindowIds.has(vid)) {
            continue;
          }
          const manifest = manifests.get(vid);
          if (!manifest || manifest.isLive) {
            continue;
          }
          const primary = manifest.videoUrl || manifest.muxedUrl;
          // Skip disk duplication for native C++ ytlocal:// streams (already RAM-warmed for ~150ms zero-copy playback)
          // and non-HTTP URLs that http.createHttp() cannot fetch.
          if (!primary || primary.includes('.m3u8') || primary.startsWith('ytlocal://') ||
            (!primary.startsWith('http://') && !primary.startsWith('https://'))) {
            continue;
          }
          const needsAudio = Boolean(manifest.videoUrl && manifest.audioUrl);
          if (ShortsPreloader.getReadyLocalFiles(vid, needsAudio) || ShortsPreloader.activeById.has(vid)) {
            continue;
          }
          ShortsPreloader.pendingManifestMap.set(vid, manifest);
          diskTargets.push(vid);
        }
        ShortsPreloader.pendingDiskIds = diskTargets;
        if (diskTargets.length > 0) {
          ShortsPreloader.pumpDiskWorkers(gen, profile);
        }
      })
      .catch((err: Error) => {
        hilog.warn(0x0, 'QtubeShortsPreload', 'Sliding preload error: %{public}s', String(err?.message || err));
      });
  }

  private static videoPathFor(id: string): string {
    return ShortsPreloader.cacheDir + '/' + id + '.v.bin';
  }

  private static audioPathFor(id: string): string {
    return ShortsPreloader.cacheDir + '/' + id + '.a.bin';
  }

  private static cleanupStrayParts(): void {
    if (!ShortsPreloader.cacheDir) {
      return;
    }
    try {
      const files = fs.listFileSync(ShortsPreloader.cacheDir);
      for (let i = 0; i < files.length; i++) {
        if (files[i].endsWith('.part')) {
          try {
            fs.unlinkSync(ShortsPreloader.cacheDir + '/' + files[i]);
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  private static pumpDiskWorkers(gen: number, profile: ShortsPreloadProfile): void {
    while (!ShortsPreloader.paused && gen === ShortsPreloader.generation &&
      ShortsPreloader.runningDiskWorkers < profile.concurrency &&
      ShortsPreloader.pendingDiskIds.length > 0) {
      const vid = ShortsPreloader.pendingDiskIds.shift();
      if (!vid || ShortsPreloader.activeById.has(vid)) {
        continue;
      }
      const manifest = ShortsPreloader.pendingManifestMap.get(vid);
      if (!manifest) {
        continue;
      }
      ShortsPreloader.runningDiskWorkers++;
      ShortsPreloader.downloadShortToDisk(vid, manifest, gen, profile)
        .catch(() => {})
        .finally(() => {
          ShortsPreloader.runningDiskWorkers = Math.max(0, ShortsPreloader.runningDiskWorkers - 1);
          // Re-pump using the CURRENT generation so a generation bump while slots were full never strands pendingDiskIds!
          ShortsPreloader.pumpDiskWorkers(ShortsPreloader.generation, ShortsPreloader.getProfile());
        });
    }
  }

  private static async downloadShortToDisk(
    vid: string,
    manifest: BridgeStreamManifest,
    gen: number,
    profile: ShortsPreloadProfile
  ): Promise<void> {
    const primaryUrl = manifest.videoUrl || manifest.muxedUrl;
    const audioUrl = manifest.videoUrl && manifest.audioUrl ? manifest.audioUrl : '';
    if (!primaryUrl) {
      return;
    }
    const dl: ActiveDownload = { id: vid, aborted: false, clients: [] };
    ShortsPreloader.activeById.set(vid, dl);
    try {
      const vPath = ShortsPreloader.videoPathFor(vid);
      const aPath = ShortsPreloader.audioPathFor(vid);
      const vOk = await ShortsPreloader.streamUrlToFile(primaryUrl, vPath, profile.maxDiskFileBytes, dl, gen);
      if (!vOk || dl.aborted || ShortsPreloader.paused || gen !== ShortsPreloader.generation) {
        if (vOk && audioUrl) {
          try { await fs.unlink(vPath); } catch (_) {}
        }
        return;
      }
      if (audioUrl) {
        const aOk = await ShortsPreloader.streamUrlToFile(audioUrl, aPath, 3 * 1024 * 1024, dl, gen);
        if (!aOk) {
          // Remove orphaned video-only file so getReadyLocalFiles(id, false) never treats incomplete Short as ready.
          try { await fs.unlink(vPath); } catch (_) {}
          return;
        }
      }
      ShortsPreloader.evictDiskCacheIfNeeded(profile.diskCacheCapBytes, vid);
      hilog.info(0x0, 'QtubeShortsPreload', 'Cached Short locally id=%{public}s audio=%{public}s', vid, audioUrl ? '1' : '0');
    } finally {
      if (ShortsPreloader.activeById.get(vid) === dl) {
        ShortsPreloader.activeById.delete(vid);
      }
    }
  }

  private static async streamUrlToFile(
    url: string,
    destPath: string,
    maxBytes: number,
    dl: ActiveDownload,
    gen: number
  ): Promise<boolean> {
    try {
      if (fs.accessSync(destPath)) {
        const st = fs.statSync(destPath);
        if (st.size >= 1024) {
          return true;
        }
      }
    } catch (_) {}

    const partPath = destPath + '.' + (++ShortsPreloader.dlSeq).toString() + '.part';
    let fd: fs.File | undefined = undefined;
    const client = http.createHttp();
    dl.clients.push(client);
    let expectedLength = -1;
    let writtenBytes = 0;
    let failed = false;
    let writeChain: Promise<void> = Promise.resolve();
    try {
      try {
        await fs.mkdir(ShortsPreloader.cacheDir, true);
      } catch (_) {}
      fd = await fs.open(partPath, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.READ_WRITE);
      const activeFd = fd.fd;
      client.on('headersReceive', (rawHeaders: Object) => {
        if (!rawHeaders || typeof rawHeaders !== 'object') {
          return;
        }
        const h = rawHeaders as Record<string, Object | undefined>;
        const keys = Object.keys(h);
        for (let i = 0; i < keys.length; i++) {
          if (keys[i].toLowerCase() === 'content-length') {
            const parsed = Number(h[keys[i]]);
            if (Number.isFinite(parsed) && parsed > 0) {
              expectedLength = parsed;
              if (parsed > maxBytes) {
                failed = true;
                try {
                  client.destroy();
                } catch (_) {}
              }
            }
            break;
          }
        }
      });
      client.on('dataReceive', (chunk: ArrayBuffer) => {
        if (failed || dl.aborted || ShortsPreloader.paused || gen !== ShortsPreloader.generation || !fd) {
          failed = true;
          try {
            client.destroy();
          } catch (_) {}
          return;
        }
        if (writtenBytes + chunk.byteLength > maxBytes) {
          failed = true;
          try {
            client.destroy();
          } catch (_) {}
          return;
        }
        const copy = chunk.slice(0);
        writtenBytes += copy.byteLength;
        // Async chained file write keeps flash I/O completely off the ArkTS UI main thread.
        writeChain = writeChain.then(async () => {
          if (failed || dl.aborted) return;
          try {
            await fs.write(activeFd, copy);
          } catch (_) {
            failed = true;
            try {
              client.destroy();
            } catch (_) {}
          }
        });
      });

      const reqHeaders: Record<string, string> = {};
      if (url.includes('googlevideo.com')) {
        reqHeaders['User-Agent'] = resolveDirectYouTubeUserAgent(url);
      }
      const status = await client.requestInStream(url, {
        method: http.RequestMethod.GET,
        header: Object.keys(reqHeaders).length > 0 ? reqHeaders : undefined,
        connectTimeout: 8000,
        readTimeout: 20000
      });
      await writeChain;
      if (fd) {
        try {
          await fs.close(fd);
        } catch (_) {}
        fd = undefined;
      }
      const complete = !failed && !dl.aborted && (status === 200 || status === 206) &&
        writtenBytes >= 1024 && (expectedLength <= 0 || writtenBytes === expectedLength);
      if (complete) {
        try {
          await fs.unlink(destPath);
        } catch (_) {}
        await fs.rename(partPath, destPath);
        return true;
      }
      try {
        await fs.unlink(partPath);
      } catch (_) {}
      return false;
    } catch (_) {
      await writeChain.catch(() => {});
      if (fd) {
        try {
          await fs.close(fd);
        } catch (_) {}
      }
      try {
        await fs.unlink(partPath);
      } catch (_) {}
      return false;
    } finally {
      try {
        client.off('headersReceive');
        client.off('dataReceive');
        client.destroy();
      } catch (_) {}
    }
  }

  private static evictDiskCacheIfNeeded(capBytes: number, protectId: string): void {
    if (!ShortsPreloader.cacheDir || capBytes <= 0) {
      return;
    }
    try {
      const names = fs.listFileSync(ShortsPreloader.cacheDir);
      const entries: DiskFileEntry[] = [];
      let total = 0;
      for (let i = 0; i < names.length; i++) {
        const name = names[i];
        if (!name.endsWith('.bin')) {
          continue;
        }
        const full = ShortsPreloader.cacheDir + '/' + name;
        try {
          const st = fs.statSync(full);
          entries.push({ path: full, size: st.size, mtime: st.mtime });
          total += st.size;
        } catch (_) {}
      }
      if (total <= capBytes) {
        return;
      }
      entries.sort((a: DiskFileEntry, b: DiskFileEntry) => a.mtime - b.mtime);
      const keepPrefix = ShortsPreloader.cacheDir + '/' + protectId + '.';
      // Pass 1: evict oldest non-protected entries first.
      for (let i = 0; i < entries.length && total > capBytes; i++) {
        const entryPath = entries[i].path;
        if (protectId && entryPath.startsWith(keepPrefix)) {
          continue;
        }
        const slashIdx = entryPath.lastIndexOf('/');
        const baseName = slashIdx >= 0 ? entryPath.slice(slashIdx + 1) : entryPath;
        const vidKey = baseName.length >= 11 ? baseName.slice(0, 11) : '';
        if (vidKey && (ShortsPreloader.currentWindowIds.has(vidKey) || vidKey === ShortsPreloader.activeVideoId ||
          ShortsPreloader.recentProtectedIds.includes(vidKey))) {
          continue;
        }
        try {
          fs.unlinkSync(entryPath);
          total -= entries[i].size;
          entries[i].size = 0;
        } catch (_) {}
      }
      // Pass 2: if protected swipe-back entries alone exceed diskCacheCapBytes, evict oldest recent-protected
      // entries (still keeping protectId and activeVideoId intact) so storage stays strictly bounded.
      for (let i = 0; i < entries.length && total > capBytes; i++) {
        if (entries[i].size <= 0) {
          continue;
        }
        const entryPath = entries[i].path;
        if (protectId && entryPath.startsWith(keepPrefix)) {
          continue;
        }
        const slashIdx = entryPath.lastIndexOf('/');
        const baseName = slashIdx >= 0 ? entryPath.slice(slashIdx + 1) : entryPath;
        const vidKey = baseName.length >= 11 ? baseName.slice(0, 11) : '';
        if (vidKey && vidKey === ShortsPreloader.activeVideoId) {
          continue;
        }
        try {
          fs.unlinkSync(entryPath);
          total -= entries[i].size;
        } catch (_) {}
      }
    } catch (_) {}
  }
}
