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
  private static paused: boolean = false;
  private static generation: number = 0;
  private static windowSeq: number = 0;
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
        // Wi-Fi / Ethernet: sliding window of 10 Shorts (1 MiB RAM head per Short balances instant start & VPS RAM/traffic)
        return {
          tier: 'wifi',
          manifestWindow: 10,
          diskWindow: 10,
          warmBytes: 1024 * 1024,
          maxDiskFileBytes: 10 * 1024 * 1024,
          concurrency: 2,
          diskCacheCapBytes: 96 * 1024 * 1024
        };
      }
      if (isCellular && downKbps > 0 && downKbps < 20000) {
        // Weak / slow cellular: sliding window of 5 Shorts ahead with lean 384 KiB RAM head
        return {
          tier: 'cellular-slow',
          manifestWindow: 5,
          diskWindow: 5,
          warmBytes: 384 * 1024,
          maxDiskFileBytes: 4 * 1024 * 1024,
          concurrency: 1,
          diskCacheCapBytes: 32 * 1024 * 1024
        };
      }
      // Fast 5G/4G cellular: sliding window of 7 Shorts ahead with 512 KiB RAM head (cuts skipped-Short VPS egress by 50%)
      return {
        tier: 'cellular-fast',
        manifestWindow: 7,
        diskWindow: 7,
        warmBytes: 512 * 1024,
        maxDiskFileBytes: 6 * 1024 * 1024,
        concurrency: 2,
        diskCacheCapBytes: 56 * 1024 * 1024
      };
    } catch (_) {
      // Conservative fallback when network capability probe is unavailable
      return {
        tier: 'default',
        manifestWindow: 6,
        diskWindow: 6,
        warmBytes: 512 * 1024,
        maxDiskFileBytes: 6 * 1024 * 1024,
        concurrency: 1,
        diskCacheCapBytes: 48 * 1024 * 1024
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
    if (ShortsPreloader.paused || !isNativeApiMode()) {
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
    // cancel only stale downloads that fell behind the active playback position!
    const nextWindow = new Set<string>(targets);
    ShortsPreloader.currentWindowIds = nextWindow;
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
          if (!primary || primary.includes('.m3u8')) {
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
          ShortsPreloader.pumpDiskWorkers(gen, profile);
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
        return;
      }
      if (audioUrl) {
        const aOk = await ShortsPreloader.streamUrlToFile(audioUrl, aPath, 3 * 1024 * 1024, dl, gen);
        if (!aOk) {
          return;
        }
      }
      ShortsPreloader.evictDiskCacheIfNeeded(profile.diskCacheCapBytes, vid);
      hilog.info(0x0, 'QtubeShortsPreload', 'Cached Short locally id=%{public}s audio=%{public}s', vid, audioUrl ? '1' : '0');
    } finally {
      ShortsPreloader.activeById.delete(vid);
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

    const partPath = destPath + '.part';
    let fd: fs.File | undefined = undefined;
    const client = http.createHttp();
    dl.clients.push(client);
    let expectedLength = -1;
    let writtenBytes = 0;
    let failed = false;
    try {
      try {
        fs.mkdirSync(ShortsPreloader.cacheDir, true);
      } catch (_) {}
      fd = fs.openSync(partPath, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.READ_WRITE);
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
        try {
          fs.writeSync(fd.fd, chunk);
          writtenBytes += chunk.byteLength;
        } catch (_) {
          failed = true;
          try {
            client.destroy();
          } catch (_) {}
        }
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
      if (fd) {
        try {
          fs.closeSync(fd);
        } catch (_) {}
        fd = undefined;
      }
      const complete = !failed && !dl.aborted && (status === 200 || status === 206) &&
        writtenBytes >= 1024 && (expectedLength <= 0 || writtenBytes === expectedLength);
      if (complete) {
        try {
          if (fs.accessSync(destPath)) {
            fs.unlinkSync(destPath);
          }
        } catch (_) {}
        fs.renameSync(partPath, destPath);
        return true;
      }
      try {
        fs.unlinkSync(partPath);
      } catch (_) {}
      return false;
    } catch (_) {
      if (fd) {
        try {
          fs.closeSync(fd);
        } catch (_) {}
      }
      try {
        fs.unlinkSync(partPath);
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
      for (let i = 0; i < entries.length && total > capBytes; i++) {
        const entryPath = entries[i].path;
        if (protectId && entryPath.startsWith(keepPrefix)) {
          continue;
        }
        const slashIdx = entryPath.lastIndexOf('/');
        const baseName = slashIdx >= 0 ? entryPath.slice(slashIdx + 1) : entryPath;
        const vidKey = baseName.length >= 11 ? baseName.slice(0, 11) : '';
        if (vidKey && (ShortsPreloader.currentWindowIds.has(vidKey) || vidKey === ShortsPreloader.activeVideoId)) {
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
