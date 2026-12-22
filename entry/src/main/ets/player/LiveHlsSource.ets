import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { url, util } from '@kit.ArkTS';
import * as solver from 'libqtube_live_solver.so';
import { buildUpstreamMediaHeaders } from './LocalApiHelpers';

const MAX_LIVE_DOWNLOAD_BYTES = 24 * 1024 * 1024;

interface SolverReply {
  type: string;
  preprocessed_player?: string;
  responses?: SolverResponse[];
}

interface SolverResponse {
  type: string;
  data?: Record<string, string>;
}

interface Variant {
  descriptor: string;
  href: string;
  height: number;
  bandwidth: number;
}

export interface LiveHlsPayload {
  bytes: Uint8Array;
  type: string;
}

export class LiveHlsSource {
  private readonly resources = new Map<string, string>();
  private readonly names = new Map<string, string>();
  private readonly pinnedResources = new Set<string>();
  private readonly videoPlaylistPaths = new Set<string>();
  private readonly warmedPlaylists = new Set<string>();
  private readonly startupSegments = new Map<string, Promise<Uint8Array | undefined>>();
  private readonly startupTimers = new Set<number>();
  private readonly activeRequests = new Set<http.HttpRequest>();
  private closed = false;
  private firstMediaReceived = false;
  private static preparedScript = '';
  private static preparedPlayer?: Promise<boolean>;
  private selectedHeight = 0;
  private availableVariantHeights: number[] = [];
  private startupAnchor?: number;
  private startupAnchorKind?: 'pdt' | 'seq';
  private readonly warmedManifests = new Map<string, LiveHlsPayload>();
  private readonly encoder = new util.TextEncoder();
  private readonly decoder = new util.TextDecoder();
  private sequence = 0;

  private readonly masterUrl: string;
  private readonly maxHeight: number;
  private readonly playerScript: string;
  private resolvedMaster?: Promise<string>;
  private muxed = false;
  private dvrTemplate = '';
  private dvrProbeStarted = false;
  private dvrAvailable = false;
  private dvrMinSegment = 0;
  private segmentSeconds = 0;
  private latestSegment = -1;
  private dvrStart = -1;

  constructor(masterUrl: string, maxHeight: number, playerScript: string) {
    this.masterUrl = masterUrl;
    this.maxHeight = maxHeight;
    this.playerScript = playerScript;
  }

  entryFile(): string {
    return this.dvrStart >= 0 ? 'dvr.m3u8' : 'live.m3u8';
  }

  height(): number {
    return this.selectedHeight;
  }

  availableHeights(): number[] {
    return [...this.availableVariantHeights];
  }

  anchor(): number | undefined {
    return this.startupAnchor;
  }

  anchorKind(): 'pdt' | 'seq' | undefined {
    return this.startupAnchorKind;
  }

  resetLiveAnchor(): void {
    this.warmedPlaylists.clear();
    this.startupAnchor = undefined;
    this.startupAnchorKind = undefined;
  }

  async warm(entry: string): Promise<boolean> {
    const localBase = entry.slice(0, entry.lastIndexOf('/') + 1);
    const master = await this.read('live.m3u8', localBase);
    if (!master) {
      return false;
    }
    this.warmedManifests.set('live.m3u8', master);
    const lines = this.decoder.decodeToString(master.bytes).split('\n');
    const playlists = new Set<string>();
    for (const line of lines) {
      const resource = /^#EXT-X-MEDIA:.*URI="([^"]+)"/.exec(line)?.[1] ?? (line.startsWith('#') ? '' : line);
      if (resource.startsWith(localBase) && resource.endsWith('.m3u8')) {
        playlists.add(resource.slice(localBase.length));
      }
    }
    await Promise.all(Array.from(playlists).map(async (path: string) => {
      const media = await this.read(path, localBase);
      if (media) {
        this.warmedManifests.set(path, media);
      }
    }));
    const downloaded = await Promise.all(Array.from(this.startupSegments.values()));
    return downloaded.some(bytes => bytes !== undefined);
  }

  async prepareDvrAt(entry: string, targetSeconds: number): Promise<number | undefined> {
    const ok = await this.warm(entry);
    if (!ok || this.closed) {
      return undefined;
    }
    if (this.muxed && this.dvrTemplate && !this.dvrProbeStarted) {
      this.dvrProbeStarted = true;
      await this.probeOpeningSegment();
    }
    if (this.closed || !this.canSeek()) {
      return undefined;
    }
    this.warmedManifests.clear();
    return this.seek(targetSeconds);
  }

  canSeek(): boolean {
    return this.dvrAvailable;
  }

  edge(): number {
    return (this.latestSegment + 1) * this.segmentSeconds;
  }

  seek(seconds: number): number {
    if (!this.segmentSeconds) {
      this.dvrStart = -1;
      return this.edge();
    }
    this.dvrStart = seconds >= this.edge() - this.segmentSeconds ? -1 :
      Math.max(this.dvrMinSegment, Math.floor(seconds / this.segmentSeconds));
    if (this.dvrStart < 0) {
      this.resetLiveAnchor();
    }
    return this.dvrStart < 0 ? this.edge() : this.dvrStart * this.segmentSeconds;
  }

  close(): void {
    this.closed = true;
    for (const timer of this.startupTimers) {
      clearTimeout(timer);
    }
    this.startupTimers.clear();
    this.startupSegments.clear();
    this.warmedManifests.clear();
    for (const request of this.activeRequests) {
      try { request.destroy(); } catch (_) {}
    }
    this.activeRequests.clear();
  }

  async read(path: string, localBase: string): Promise<LiveHlsPayload | undefined> {
    if (this.closed) {
      return undefined;
    }
    const warmed = this.warmedManifests.get(path);
    if (warmed) {
      this.warmedManifests.delete(path);
      return warmed;
    }
    const master = path === 'live.m3u8' || path === 'dvr.m3u8';
    if (master && !this.resolvedMaster) {
      this.resolvedMaster = this.prepareMaster();
    }
    const history = /^dvr-(\d+)\.ts$/.exec(path);
    const segment = history ? Number(history[1]) : -1;
    const remote = master ? await this.resolvedMaster : history ?
      this.dvrStart >= 0 && segment >= this.dvrStart && segment <= this.latestSegment ? this.segmentUrl(segment) : '' :
      this.resources.get(path);
    if (!remote || !this.googleVideoUrl(remote)) {
      return undefined;
    }
    const startedAt = Date.now();
    try {
      const prefetched = this.startupSegments.get(remote);
      this.startupSegments.delete(remote);
      const bytes = (await prefetched) ?? await this.download(remote);
      if (!bytes) {
        return undefined;
      }
      if (!path.endsWith('.m3u8')) {
        if (!this.firstMediaReceived && !history) {
          this.firstMediaReceived = true;
          hilog.info(0, 'QtubeLive', 'First media reply %{public}d ms (%{public}s)',
            Date.now() - startedAt, prefetched ? 'prefetched' : 'requested');
        }
        if (this.muxed && this.dvrTemplate && !this.dvrProbeStarted) {
          this.dvrProbeStarted = true;
          this.probeOpeningSegment();
        }
        return { bytes, type: path.endsWith('.ts') ? 'video/mp2t' : 'video/mp4' };
      }
      const playlist = this.decoder.decodeToString(bytes);
      if (!playlist.startsWith('#EXTM3U') || /#EXT-X-(?:SESSION-)?KEY:(?!METHOD=NONE(?:,|\r?$))/m.test(playlist)) {
        return undefined;
      }
      const rawLines = playlist.split(/\r?\n/);
      const variantList = playlist.includes('#EXT-X-STREAM-INF');
      if (!variantList && this.muxed && this.observeSegments(playlist, rawLines, remote) && this.dvrStart >= 0) {
        return this.historyPlaylist(localBase, playlist.includes('#EXT-X-ENDLIST'));
      }
      const lines = variantList ? this.selectVariant(rawLines) : rawLines;
      const result: string[] = [];
      const segments: string[] = [];
      for (const line of lines) {
        if (line.startsWith('#')) {
          const isMedia = line.startsWith('#EXT-X-MEDIA:');
          const isMap = line.startsWith('#EXT-X-MAP:');
          const isIFrame = line.startsWith('#EXT-X-I-FRAME-STREAM-INF:');
          if (isMedia || isMap || isIFrame) {
            result.push(line.replace(/URI="([^"]+)"/g, (_match: string, location: string): string =>
              'URI="' + this.localUrl(remote, location, localBase, isMedia || isIFrame, isMap) + '"'));
          } else {
            result.push(line);
          }
        } else if (line.trim()) {
          const resource = this.localUrl(remote, line.trim(), localBase, variantList, false);
          result.push(resource);
          const relName = resource.slice(localBase.length);
          if (variantList) {
            this.videoPlaylistPaths.add(relName);
          } else {
            segments.push(relName);
          }
        }
      }
      if (master) {
        hilog.info(0, 'QtubeLive', 'Master playlist reply %{public}d ms', Date.now() - startedAt);
      }
      const isVideoPlaylist = this.muxed || this.videoPlaylistPaths.has(path) || this.videoPlaylistPaths.size === 0;
      if (!variantList && this.dvrStart < 0 && !this.warmedPlaylists.has(path) &&
        (this.warmedPlaylists.size < 2 || (isVideoPlaylist && this.startupAnchor === undefined)) &&
        !playlist.includes('#EXT-X-ENDLIST') && !playlist.includes('#EXT-X-BYTERANGE')) {
        this.warmedPlaylists.add(path);
        hilog.info(0, 'QtubeLive', 'Media playlist reply %{public}d ms', Date.now() - startedAt);
        // libavformat begins three segments from the live edge.
        const start = Math.max(0, segments.length - 3);
        const firstSequence = /#EXT-X-MEDIA-SEQUENCE:(\d+)/.exec(playlist)?.[1];
        const targetDuration = Number(/#EXT-X-TARGETDURATION:(\d+)/.exec(playlist)?.[1]);
        const segmentLength = Number(/#EXTINF:([\d.]+)/.exec(playlist)?.[1]);
        if (isVideoPlaylist) {
          // Prefer exact wall-clock PROGRAM-DATE-TIME for the start segment (immune to 24/7
          // high-sequence * fractional-EXTINF drift across variants); fall back to integer
          // TARGETDURATION * sequence so variants agree on anchor delta.
          const pdtAnchor = this.segmentProgramDateTimeSeconds(rawLines, start);
          if (pdtAnchor !== undefined) {
            this.startupAnchor = pdtAnchor;
            this.startupAnchorKind = 'pdt';
          } else if (firstSequence !== undefined && (targetDuration > 0 || segmentLength > 0)) {
            const step = targetDuration > 0 ? targetDuration : segmentLength;
            this.startupAnchor = (Number(firstSequence) + start) * step;
            this.startupAnchorKind = 'seq';
          }
        }
        for (const name of segments.slice(start, start + 2)) {
          const segmentUrl = this.resources.get(name);
          if (segmentUrl && !this.startupSegments.has(segmentUrl)) {
            const download = this.download(segmentUrl);
            this.startupSegments.set(segmentUrl, download);
            const timerId = setTimeout(() => {
              this.startupTimers.delete(timerId);
              if (this.startupSegments.get(segmentUrl) === download) {
                this.startupSegments.delete(segmentUrl);
              }
            }, 10000);
            this.startupTimers.add(timerId);
          }
        }
      }
      return { bytes: this.encoder.encodeInto(result.join('\n') + '\n'), type: 'application/vnd.apple.mpegurl' };
    } catch (_) {
      return undefined;
    }
  }

  private async download(remote: string): Promise<Uint8Array | undefined> {
    for (let attempt = 0; attempt < 2 && !this.closed; attempt++) {
      const request = http.createHttp();
      this.activeRequests.add(request);
      const chunks: Uint8Array[] = [];
      let totalBytes = 0;
      let tooLarge = false;
      let status = 0;
      let threw = false;
      try {
        request.on('dataReceive', (data: ArrayBuffer) => {
          if (this.closed || tooLarge || !data || data.byteLength === 0) {
            return;
          }
          if (totalBytes + data.byteLength > MAX_LIVE_DOWNLOAD_BYTES) {
            tooLarge = true;
            try {
              request.destroy();
            } catch (_) {}
            return;
          }
          chunks.push(new Uint8Array(data.slice(0)));
          totalBytes += data.byteLength;
        });
        status = await request.requestInStream(remote, {
          method: http.RequestMethod.GET,
          connectTimeout: 6000,
          readTimeout: 14000,
          header: buildUpstreamMediaHeaders(remote, '', '', true)
        });
      } catch (_) {
        threw = true;
      } finally {
        this.activeRequests.delete(request);
        try {
          request.off('dataReceive');
          request.destroy();
        } catch (_) {}
      }
      if (this.closed || tooLarge) {
        return undefined;
      }
      if (!threw && status === 200 && totalBytes > 0) {
        const merged = new Uint8Array(totalBytes);
        let off = 0;
        for (let i = 0; i < chunks.length; i++) {
          merged.set(chunks[i], off);
          off += chunks[i].byteLength;
        }
        return merged;
      }
      const nonRetryable = status === 400 || status === 401 || status === 403 || status === 404 || status === 410;
      if (nonRetryable || attempt >= 1) {
        return undefined;
      }
    }
    return undefined;
  }

  private segmentUrl(sequence: number): string {
    return this.dvrTemplate.replace(/\/sq\/\d+\//, '/sq/' + sequence + '/');
  }

  private observeSegments(playlist: string, lines: string[], remote: string): boolean {
    const first = /#EXT-X-MEDIA-SEQUENCE:(\d+)/.exec(playlist)?.[1];
    const duration = Number(/#EXT-X-TARGETDURATION:(\d+)/.exec(playlist)?.[1]);
    const segments = lines.filter(line => line.trim() && !line.startsWith('#'));
    const last = segments[segments.length - 1];
    if (first === undefined || !duration || !last || playlist.includes('#EXT-X-MAP:') ||
      playlist.includes('#EXT-X-DISCONTINUITY') || playlist.includes('#EXT-X-BYTERANGE')) {
      return false;
    }
    const template = url.URL.parseURL(last, remote);
    const sequence = Number(first) + segments.length - 1;
    if (!this.googleVideoUrl(template.href) || !template.pathname.endsWith('.ts') ||
      !template.pathname.includes('/sq/' + sequence + '/')) {
      return false;
    }
    if (sequence >= this.latestSegment) {
      this.dvrTemplate = template.href;
      this.latestSegment = sequence;
      if (!this.segmentSeconds) {
        const sample = Number(/#EXTINF:([\d.]+)/.exec(playlist)?.[1]);
        this.segmentSeconds = sample > 0 ? sample : duration;
      }
    }
    return true;
  }

  private segmentProgramDateTimeSeconds(rawLines: string[], targetIndex: number): number | undefined {
    let segIndex = 0;
    let lastPdtMs = Number.NaN;
    let accumulatedSec = 0;
    let currentSegDur = 0;
    for (let i = 0; i < rawLines.length; i++) {
      const line = rawLines[i].trim();
      if (line.startsWith('#EXT-X-PROGRAM-DATE-TIME:')) {
        const parsed = Date.parse(line.slice('#EXT-X-PROGRAM-DATE-TIME:'.length).trim());
        if (Number.isFinite(parsed)) {
          lastPdtMs = parsed;
          accumulatedSec = 0;
        }
      } else if (line.startsWith('#EXTINF:')) {
        const dur = Number(/^#EXTINF:([\d.]+)/.exec(line)?.[1]);
        if (Number.isFinite(dur) && dur > 0) {
          currentSegDur = dur;
        }
      } else if (line && !line.startsWith('#')) {
        if (segIndex === targetIndex) {
          return Number.isFinite(lastPdtMs) ? lastPdtMs / 1000 + accumulatedSec : undefined;
        }
        if (Number.isFinite(lastPdtMs) && currentSegDur > 0) {
          accumulatedSec += currentSegDur;
        }
        currentSegDur = 0;
        segIndex++;
      }
    }
    return undefined;
  }

  private async probeSegmentRange(sequence: number): Promise<boolean> {
    if (this.closed || sequence < 0) {
      return false;
    }
    const request = http.createHttp();
    this.activeRequests.add(request);
    try {
      const targetUrl = this.segmentUrl(sequence);
      const response = await request.request(targetUrl, {
        expectDataType: http.HttpDataType.ARRAY_BUFFER, connectTimeout: 4000, readTimeout: 6500,
        header: buildUpstreamMediaHeaders(targetUrl, '', '', true, 'bytes=0-375')
      });
      if (!this.closed && (response.responseCode === 200 || response.responseCode === 206) &&
        response.result instanceof ArrayBuffer) {
        const bytes = new Uint8Array(response.result);
        return bytes.length >= 189 && bytes[0] === 0x47 && bytes[188] === 0x47;
      }
    } catch (_) {
      // The live edge remains playable without an available DVR window.
    } finally {
      this.activeRequests.delete(request);
      request.destroy();
    }
    return false;
  }

  private async probeOpeningSegment(): Promise<void> {
    if (this.closed) {
      return;
    }
    if (await this.probeSegmentRange(0)) {
      if (!this.closed) {
        this.dvrMinSegment = 0;
        this.dvrAvailable = true;
      }
      return;
    }
    // For >12h / 24x7 streams, sq/0 may have expired out of the DVR window while recent
    // hours remain seekable. Probe a conservative recent window (~10 min behind live edge).
    if (!this.closed && this.latestSegment > 120) {
      const recentMin = Math.max(1, this.latestSegment - 120);
      if (await this.probeSegmentRange(recentMin) && !this.closed) {
        this.dvrMinSegment = recentMin;
        this.dvrAvailable = true;
      }
    }
  }

  private historyPlaylist(localBase: string, ended: boolean): LiveHlsPayload {
    const lines = ['#EXTM3U', '#EXT-X-PLAYLIST-TYPE:EVENT', '#EXT-X-MEDIA-SEQUENCE:' + this.dvrStart,
      '#EXT-X-TARGETDURATION:' + Math.ceil(this.segmentSeconds)];
    const duration = '#EXTINF:' + this.segmentSeconds.toFixed(3) + ',';
    for (let sequence = this.dvrStart; sequence <= this.latestSegment; sequence++) {
      lines.push(duration, localBase + 'dvr-' + sequence + '.ts');
    }
    if (ended) {
      lines.push('#EXT-X-ENDLIST');
    }
    return { bytes: this.encoder.encodeInto(lines.join('\n') + '\n'), type: 'application/vnd.apple.mpegurl' };
  }

  private prepareMaster(): Promise<string> {
    return LiveHlsSource.resolveSource(this.masterUrl, this.playerScript);
  }

  static async prewarm(playerScript: string): Promise<string> {
    const script = /^https:\/\/(?:www|m)\.youtube(?:-nocookie)?\.com\/s\/player\/([a-fA-F0-9]+)\/[A-Za-z0-9_./-]+\/base\.js$/
      .exec(playerScript);
    if (!script) {
      return '';
    }
    if (LiveHlsSource.preparedScript !== playerScript || !LiveHlsSource.preparedPlayer) {
      LiveHlsSource.preparedScript = playerScript;
      LiveHlsSource.preparedPlayer = LiveHlsSource.preparePlayerScript(playerScript, script[1]);
    }
    const preparation = LiveHlsSource.preparedPlayer;
    if (await preparation) {
      return script[1];
    }
    if (LiveHlsSource.preparedPlayer === preparation) {
      LiveHlsSource.preparedPlayer = undefined;
    }
    return '';
  }

  static async resolveSource(source: string, playerScript: string): Promise<string> {
    const rawChallenge = /[/?&]n[/=]([^/?&#]+)/.exec(source)?.[1];
    if (!rawChallenge) {
      return source;
    }
    let challenge = rawChallenge;
    try {
      challenge = decodeURIComponent(rawChallenge);
    } catch (_) {
      challenge = rawChallenge;
    }
    try {
      const version = await LiveHlsSource.prewarm(playerScript);
      if (!version) {
        return source;
      }
      const result = JSON.parse(await solver.decodeBatch(version, [], [challenge])) as SolverReply;
      const decoded = result.responses?.[0]?.data?.[challenge];
      if (decoded && /^[\x21-\x7e]+$/.test(decoded) && decoded !== challenge) {
        const encoded = encodeURIComponent(decoded);
        return source.replace(/([/?&]n[/=])[^/?&#]+/, '$1' + encoded);
      }
    } catch (_) {
      // Let the original manifest run when it already contains a usable value.
    }
    return source;
  }

  private static async preparePlayerScript(playerScript: string, version: string): Promise<boolean> {
    const request = http.createHttp();
    try {
      const response = await request.request(playerScript, {
        expectDataType: http.HttpDataType.STRING, connectTimeout: 4000, readTimeout: 6000
      });
      if (response.responseCode === 200 && typeof response.result === 'string') {
        const prepared = JSON.parse(await solver.preprocessPlayer(response.result)) as SolverReply;
        return prepared.type === 'result' && !!prepared.preprocessed_player &&
          (await solver.preparePlayer(version, prepared.preprocessed_player)).prepared;
      }
    } catch (_) {
      // Try again if the player script could not be prepared.
    } finally {
      request.destroy();
    }
    return false;
  }

  private selectVariant(lines: string[]): string[] {
    const variants: Variant[] = [];
    for (let i = 0; i + 1 < lines.length; i++) {
      if (lines[i].startsWith('#EXT-X-STREAM-INF:') && !lines[i + 1].startsWith('#')) {
        const res = /RESOLUTION=(\d+)x(\d+)/.exec(lines[i]);
        const width = res ? Number(res[1]) : 0;
        const rawHeight = res ? Number(res[2]) : 0;
        const nominalHeight = width > 0 && rawHeight > 0 ? Math.min(width, rawHeight) : rawHeight;
        variants.push({
          descriptor: lines[i],
          href: lines[i + 1],
          height: nominalHeight,
          bandwidth: Number(/BANDWIDTH=(\d+)/.exec(lines[i])?.[1]) || 0
        });
      }
    }
    const videoVariants = variants.filter(v => v.height > 0);
    this.availableVariantHeights = Array.from(new Set(videoVariants.map(v => v.height)))
      .sort((a, b) => b - a);
    const pool = videoVariants.length > 0 ? videoVariants : variants;
    pool.sort((a, b) => b.height - a.height || b.bandwidth - a.bandwidth);
    const chosen = pool.find(variant => variant.height <= this.maxHeight) || pool[pool.length - 1];
    if (!chosen) {
      return [];
    }
    this.selectedHeight = chosen.height;
    const audioGroup = /(?:[:,])AUDIO="([^"]+)"/.exec(chosen.descriptor)?.[1];
    const audio = lines.filter(line => line.startsWith('#EXT-X-MEDIA:') && /(?:[:,])TYPE=AUDIO(?:,|$)/.test(line) &&
      /(?:[:,])GROUP-ID="([^"]+)"/.exec(line)?.[1] === audioGroup);
    this.muxed = !audioGroup && /(?:mp4a|opus|ac-3|ec-3)/.test(chosen.descriptor);
    const descriptor = chosen.descriptor.replace(/,SUBTITLES="[^"]+"/g, '');
    return ['#EXTM3U', ...audio, descriptor, chosen.href];
  }

  private localUrl(base: string, reference: string, localBase: string, playlist: boolean,
    pinned: boolean = false): string {
    const parsed = url.URL.parseURL(reference, base);
    if (!this.googleVideoUrl(parsed.href)) {
      throw new Error('Unexpected HLS resource host');
    }
    const href = parsed.href;
    let name = this.names.get(href);
    if (!name) {
      const ext = playlist ? '.m3u8' : parsed.pathname.endsWith('.m4s') || parsed.pathname.endsWith('.mp4') ? '.mp4' : '.ts';
      name = (++this.sequence).toString() + ext;
      this.names.set(href, name);
      this.resources.set(name, href);
      if (pinned) {
        this.pinnedResources.add(name);
      }
      if (this.resources.size > 1800) {
        for (const key of this.resources.keys()) {
          if (!key.endsWith('.m3u8') && !this.pinnedResources.has(key)) {
            const value = this.resources.get(key);
            if (value) {
              this.names.delete(value);
            }
            this.resources.delete(key);
            break;
          }
        }
      }
    } else if (pinned) {
      this.pinnedResources.add(name);
    }
    return localBase + name;
  }

  private googleVideoUrl(value: string): boolean {
    const target = url.URL.parseURL(value);
    return target.protocol === 'https:' && target.hostname.endsWith('.googlevideo.com') &&
      !target.port && !target.username && !target.password;
  }
}
