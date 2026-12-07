import { fileIo as fs } from '@kit.CoreFileKit';
import { socket } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LiveHlsSource } from './LiveHlsSource';
import {
  alignSegmentAudioWindow,
  CarriedAudioFragment,
  ensureResumeSegmentAudio,
  ensureResumeSegmentAudioSync,
  parseInitTrackInfo,
  PreviousSegmentData,
  TrackInitInfo
} from './Fmp4AudioCover';

interface PlaylistItem {
  sequence: number;
  start: number;
  seconds: number;
  initIndex: number;
  discontinuity: boolean;
  bytes?: Uint8Array;
  cachedPath?: string;
}

export interface PlaylistResponse {
  bytes: Uint8Array;
  type: string;
}

export interface PlaylistSource {
  entry: string;
  read(path: string): Promise<PlaylistResponse | undefined>;
  markServed?(path: string): void;
}

export interface ResumeManifest {
  url: string;
  base: number;
}

interface CachedResumeSegment {
  sequence: number;
  bytes: Uint8Array;
}

interface HttpReplyResult {
  keepAlive: boolean;
}

const MAX_COMBINED_SEND_BYTES = 8 * 1024 * 1024;
const KEEP_ALIVE_IDLE_TIMEOUT_MS = 15000;
const CLOSE_GRACE_MS = 350;

function decodeAsciiBytes(bytes: Uint8Array): string {
  let result = '';
  const chunk = 1024;
  for (let i = 0; i < bytes.length; i += chunk) {
    const end = Math.min(bytes.length, i + chunk);
    let piece = '';
    for (let j = i; j < end; j++) {
      piece += String.fromCharCode(bytes[j]);
    }
    result += piece;
  }
  return result;
}

function concatTwo(a: Uint8Array, b: Uint8Array): ArrayBuffer {
  const out = new Uint8Array(a.byteLength + b.byteLength);
  out.set(a, 0);
  out.set(b, a.byteLength);
  return out.buffer;
}

/**
 * Process-wide singleton loopback HTTP/1.1 router for all FragmentPlaylist instances.
 * Keeping a single listening TCPSocketServer avoids tearing down blocked accept() threads
 * (errno 22) on every video/Short switch, and HTTP/1.1 keep-alive lets libmpv/FFmpeg reuse
 * persistent connections instead of churning per-segment TCP sockets.
 */
class SharedRelayServer {
  private static server?: socket.TCPSocketServer;
  private static port: number = 0;
  private static listenPromise?: Promise<number>;
  private static routes: Map<string, FragmentPlaylist> = new Map();
  private static encoder: util.TextEncoder = new util.TextEncoder();
  private static activeConnections: number = 0;

  static async ensureListening(): Promise<number> {
    if (SharedRelayServer.port > 0 && SharedRelayServer.server) {
      return SharedRelayServer.port;
    }
    if (!SharedRelayServer.listenPromise) {
      SharedRelayServer.listenPromise = (async (): Promise<number> => {
        const srv = socket.constructTCPSocketServerInstance();
        try {
          srv.on('connect', client => SharedRelayServer.accept(client));
          await srv.listen({ address: '127.0.0.1', family: 1, port: 0 });
          const bound = await srv.getLocalAddress();
          const port = bound.port ?? 0;
          if (port <= 0) {
            throw new Error('Shared loopback relay failed to bind a valid port');
          }
          SharedRelayServer.server = srv;
          SharedRelayServer.port = port;
          hilog.info(0x0, 'QtubeRelay', 'Shared loopback relay listening on 127.0.0.1:%{public}d', port);
          return port;
        } catch (err) {
          srv.close().catch(() => {});
          throw err instanceof Error ? err : new Error(String(err));
        }
      })().catch((err: Error) => {
        SharedRelayServer.listenPromise = undefined;
        SharedRelayServer.server = undefined;
        SharedRelayServer.port = 0;
        throw err;
      });
    }
    return SharedRelayServer.listenPromise;
  }

  static register(token: string, playlist: FragmentPlaylist): void {
    SharedRelayServer.routes.set(token, playlist);
  }

  static unregister(token: string, playlist: FragmentPlaylist): void {
    if (SharedRelayServer.routes.get(token) === playlist) {
      SharedRelayServer.routes.delete(token);
    }
  }

  private static accept(connection: socket.TCPSocketConnection): void {
    if (SharedRelayServer.activeConnections >= 32) {
      connection.close().catch(() => {});
      return;
    }
    SharedRelayServer.activeConnections++;
    let buffer = '';
    let cleaned = false;
    let closing = false;
    let processing = false;
    let idleTimer = -1;
    let closeGraceTimer = -1;

    const clearTimers = (): void => {
      if (idleTimer >= 0) {
        clearTimeout(idleTimer);
        idleTimer = -1;
      }
      if (closeGraceTimer >= 0) {
        clearTimeout(closeGraceTimer);
        closeGraceTimer = -1;
      }
    };

    const cleanup = (fromPeerClose: boolean): void => {
      if (cleaned) {
        return;
      }
      cleaned = true;
      closing = true;
      buffer = '';
      clearTimers();
      SharedRelayServer.activeConnections = Math.max(0, SharedRelayServer.activeConnections - 1);
      // Do NOT call connection.off(...) before or after close: NetStack destroys the client event manager
      // internally on close/peer-close, and calling off() logs `iter==g_clientEventManagers.end()` storms.
      if (!fromPeerClose) {
        connection.close().catch(() => {});
      }
    };

    const armIdleTimer = (ms: number): void => {
      if (cleaned || closing) {
        return;
      }
      if (idleTimer >= 0) {
        clearTimeout(idleTimer);
      }
      idleTimer = setTimeout(() => {
        idleTimer = -1;
        cleanup(false);
      }, ms);
    };

    const drainBuffer = async (): Promise<void> => {
      if (processing || cleaned || closing) {
        return;
      }
      processing = true;
      try {
        while (!cleaned && !closing) {
          const headerEnd = buffer.indexOf('\r\n\r\n');
          if (headerEnd < 0) {
            if (buffer.length > 8192) {
              cleanup(false);
            }
            return;
          }
          const request = buffer.slice(0, headerEnd + 4);
          buffer = buffer.slice(headerEnd + 4);
          // Disarm short idle timeout while async SABR/Live upstream read runs; route bounds its own timeout.
          armIdleTimer(30000);
          const result = await SharedRelayServer.dispatch(connection, request, () => cleaned || closing);
          if (cleaned || closing) {
            return;
          }
          if (!result.keepAlive) {
            // Stop accepting pipelined requests after sending Connection: close and wait briefly for peer FIN.
            closing = true;
            buffer = '';
            clearTimers();
            closeGraceTimer = setTimeout(() => {
              closeGraceTimer = -1;
              cleanup(false);
            }, CLOSE_GRACE_MS);
            return;
          }
          armIdleTimer(KEEP_ALIVE_IDLE_TIMEOUT_MS);
        }
      } catch (_) {
        cleanup(false);
      } finally {
        processing = false;
        if (!cleaned && !closing && buffer.includes('\r\n\r\n')) {
          drainBuffer().catch(() => {});
        }
      }
    };

    // Attach 'message' FIRST before setting timers/other listeners so loopback GETs arriving
    // immediately after accept() are caught by NetStack's client event manager.
    connection.on('message', (event: socket.SocketMessageInfo) => {
      if (cleaned || closing) {
        return;
      }
      buffer += decodeAsciiBytes(new Uint8Array(event.message));
      if (buffer.length > 16384) {
        cleanup(false);
        return;
      }
      if (buffer.includes('\r\n\r\n')) {
        drainBuffer().catch(() => {});
      }
    });
    connection.on('close', () => cleanup(true));
    connection.on('error', () => cleanup(false));
    armIdleTimer(KEEP_ALIVE_IDLE_TIMEOUT_MS);
  }

  private static async dispatch(
    connection: socket.TCPSocketConnection,
    request: string,
    isClosed: () => boolean
  ): Promise<HttpReplyResult> {
    const match = /^(GET|HEAD) (\/[^ ]*) HTTP\/(1\.[01])\r\n/.exec(request);
    const httpVersion = match?.[3] ?? '1.1';
    const connHeader = /^Connection:\s*([^\r\n]+)/im.exec(request)?.[1]?.toLowerCase() ?? '';
    const wantsKeepAlive = httpVersion === '1.1'
      ? !connHeader.includes('close')
      : connHeader.includes('keep-alive');

    if (match) {
      const rawPath = match[2];
      const queryIndex = rawPath.indexOf('?');
      const fullPath = queryIndex >= 0 ? rawPath.slice(0, queryIndex) : rawPath;
      const secondSlash = fullPath.indexOf('/', 1);
      if (secondSlash > 1) {
        const token = fullPath.slice(0, secondSlash + 1);
        const target = SharedRelayServer.routes.get(token);
        if (target) {
          return await target.handleRequest(connection, request, match[1], fullPath.slice(token.length),
            wantsKeepAlive, isClosed);
        }
      }
    }
    if (!isClosed()) {
      const header = 'HTTP/1.1 404 Not Found\r\nContent-Type: text/plain\r\nContent-Length: 0\r\n' +
        'Connection: close\r\nCache-Control: no-store\r\n\r\n';
      const headerBytes = SharedRelayServer.encoder.encodeInto(header);
      await connection.send({ data: headerBytes.buffer.slice(headerBytes.byteOffset, headerBytes.byteOffset + headerBytes.byteLength) })
        .catch(() => {});
    }
    return { keepAlive: false };
  }
}

export class FragmentPlaylist {
  private encoder = new util.TextEncoder();
  private pendingDiskOps: number = 0;
  private token = '/' + util.generateRandomUUID() + '/';
  private inits: Uint8Array[] = [];
  private initInfos: Array<TrackInitInfo | undefined> = [];
  private carryAudio: CarriedAudioFragment[] = [];
  private cachedResumeSegment?: CachedResumeSegment;
  private pendingDiscontinuity: boolean = false;
  private items: PlaylistItem[] = [];
  private alongside: number = 0;
  private next: number = 0;
  private closed: boolean = false;
  private ended: boolean = false;
  private base: string = '';
  private customSource?: PlaylistSource;
  private sourceEnd: number = 0;
  private startOffset: number = 0;
  private targetDuration: number = 12;
  private discontinuitySequence: number = 0;
  private cacheDirectory?: string;
  private cachePath?: string;
  private spillDisabled: boolean = false;
  private keepTimeline: boolean = false;
  private inMemoryStart: number = 0;

  private readonly liveSource?: LiveHlsSource;

  constructor(cacheDirectory?: string, liveSource?: LiveHlsSource) {
    this.liveSource = liveSource;
    if (cacheDirectory) {
      this.cacheDirectory = cacheDirectory;
      this.cachePath = cacheDirectory + '/qtube-stream-' + util.generateRandomUUID();
      this.keepTimeline = true;
    }
  }

  async open(): Promise<string> {
    if (this.closed) {
      return '';
    }
    if (this.cachePath) {
      await fs.mkdir(this.cachePath, true).catch(() => {
        this.cachePath = undefined;
        this.spillDisabled = true;
        this.keepTimeline = false;
      });
    }
    const port = await SharedRelayServer.ensureListening();
    if (this.closed) {
      if (this.cachePath && this.pendingDiskOps === 0) {
        fs.rmdir(this.cachePath).catch(() => {});
      }
      return '';
    }
    SharedRelayServer.register(this.token, this);
    this.base = 'http://127.0.0.1:' + port + this.token;
    return this.base + (this.customSource?.entry ?? this.liveSource?.entryFile() ?? 'stream.m3u8');
  }

  serve(source: PlaylistSource): void {
    this.customSource = source;
  }

  setInit(bytes: Uint8Array, timelineStart: number): void {
    this.inits = [bytes];
    this.initInfos = [parseInitTrackInfo(bytes)];
    this.carryAudio = [];
    this.cachedResumeSegment = undefined;
    this.pendingDiscontinuity = false;
    this.sourceEnd = timelineStart;
  }

  private flushCarriedAudioTail(): void {
    if (!this.carryAudio.length || !this.inits.length || this.closed || this.ended) {
      return;
    }
    const initIndex = this.inits.length - 1;
    let totalLen = 0;
    let minAt = Infinity;
    let maxEnd = -Infinity;
    for (let i = 0; i < this.carryAudio.length; i++) {
      const frag = this.carryAudio[i];
      totalLen += frag.moof.byteLength + frag.mdat.byteLength;
      if (frag.at < minAt) minAt = frag.at;
      if (frag.end > maxEnd) maxEnd = frag.end;
    }
    const span = maxEnd - Math.max(this.sourceEnd, minAt);
    if (totalLen <= 0 || !Number.isFinite(span) || span <= 0.04) {
      this.carryAudio = [];
      return;
    }
    const out = new Uint8Array(totalLen);
    let offset = 0;
    for (let i = 0; i < this.carryAudio.length; i++) {
      const frag = this.carryAudio[i];
      out.set(frag.moof, offset);
      offset += frag.moof.byteLength;
      out.set(frag.mdat, offset);
      offset += frag.mdat.byteLength;
    }
    const seconds = Math.min(20, Math.max(0.05, span));
    this.items.push({
      sequence: this.next++,
      start: this.sourceEnd,
      seconds,
      initIndex,
      discontinuity: false,
      bytes: out
    });
    this.sourceEnd += seconds;
    this.alongside += out.byteLength;
    this.carryAudio = [];
  }

  setDiscontinuityInit(bytes: Uint8Array): void {
    if (this.closed || this.ended || !this.inits.length) {
      return;
    }
    const nextInfo = parseInitTrackInfo(bytes);
    const prevInfo = this.initInfos[this.initInfos.length - 1];
    // Drop incompatible carried audio across a discontinuity rather than injecting an extra
    // audio-only segment mid-stream (which would shift sourceEnd ahead of the next video segment).
    if (this.carryAudio.length > 0 && (!prevInfo || !nextInfo ||
      prevInfo.audioTrackId !== nextInfo.audioTrackId ||
      prevInfo.audioScale !== nextInfo.audioScale ||
      (prevInfo.audioSignature && nextInfo.audioSignature && prevInfo.audioSignature !== nextInfo.audioSignature))) {
      this.carryAudio = [];
    }
    this.inits.push(bytes);
    this.initInfos.push(nextInfo);
    this.pendingDiscontinuity = true;
    hilog.info(0x0, 'QtubeRelay', 'Published discontinuity init %{public}d bytes=%{public}d',
      this.inits.length - 1, bytes.length);
  }

  async append(bytes: Uint8Array, seconds: number, end: boolean): Promise<boolean> {
    if (this.closed || this.ended || !this.inits.length || !Number.isFinite(seconds) || seconds <= 0 || seconds > 60) {
      return false;
    }
    while (this.alongside + bytes.byteLength > 52 * 1024 * 1024 &&
      this.items.length - this.inMemoryStart >= 8) {
      if (this.cachePath && !this.spillDisabled) {
        const candidate = this.items[this.inMemoryStart];
        if (!candidate) {
          break;
        }
        try {
          await this.spillSegment(candidate, this.cachePath);
        } catch (_) {
          // Disk full or I/O error: disable spilling (keep cachePath for rmdir cleanup) and switch
          // to sliding-window eviction instead of failing forever.
          this.spillDisabled = true;
          this.keepTimeline = false;
          if (this.closed || this.ended) {
            return false;
          }
          const dropped = this.items.shift();
          if (dropped?.discontinuity) {
            this.discontinuitySequence++;
          }
          this.alongside = Math.max(0, this.alongside - (dropped?.bytes?.length ?? 0));
          if (dropped?.cachedPath) {
            fs.unlink(dropped.cachedPath).catch(() => {});
          }
          this.inMemoryStart = Math.max(0, this.inMemoryStart - 1);
          continue;
        }
        if (this.closed || this.ended) {
          return false;
        }
        const idx = this.items.indexOf(candidate);
        if (idx >= this.inMemoryStart) {
          this.inMemoryStart = idx + 1;
        }
      } else {
        this.keepTimeline = false;
        const dropped = this.items.shift();
        if (dropped?.discontinuity) {
          this.discontinuitySequence++;
        }
        this.alongside = Math.max(0, this.alongside - (dropped?.bytes?.length ?? 0));
        if (dropped?.cachedPath) {
          fs.unlink(dropped.cachedPath).catch(() => {});
        }
        this.inMemoryStart = Math.max(0, this.inMemoryStart - 1);
      }
    }
    if (this.closed || this.ended || !this.inits.length) {
      return false;
    }
    const initIndex = this.inits.length - 1;
    const initInfo = this.initInfos[initIndex];
    const discontinuity = this.pendingDiscontinuity;
    this.pendingDiscontinuity = false;
    let segmentBytes = bytes;
    let alignInfo = '';
    if (initInfo) {
      const aligned = alignSegmentAudioWindow(
        bytes,
        initInfo,
        this.carryAudio,
        this.items.length === 0 || discontinuity,
        end
      );
      segmentBytes = aligned.bytes;
      this.carryAudio = aligned.carry;
      if (aligned.audioStart >= 0) {
        alignInfo = ' audio=' + Math.round(aligned.audioStart * 1000) + '..' +
          Math.round(aligned.audioEnd * 1000) + 'ms carry=' + aligned.carry.length +
          ' split=' + aligned.splitCount + ' in=' + aligned.carriedInCount;
      } else {
        alignInfo = ' audio=NONE carry=' + aligned.carry.length;
      }
    }
    this.items.push({
      sequence: this.next++, start: this.sourceEnd, seconds,
      initIndex, discontinuity, bytes: segmentBytes
    });
    if (Math.ceil(seconds) > this.targetDuration) {
      this.targetDuration = Math.ceil(seconds);
    }
    this.sourceEnd += seconds;
    this.alongside += segmentBytes.byteLength;
    this.ended = end;
    hilog.info(0x0, 'QtubeRelay', 'Published media segment %{public}d through %{public}d ms, end=%{public}d%{public}s',
      this.next - 1, Math.round(this.sourceEnd * 1000), end ? 1 : 0, alignInfo);
    return true;
  }

  private async spillSegment(item: PlaylistItem, cachePath: string): Promise<void> {
    const bytes = item.bytes;
    if (!bytes) {
      return;
    }
    this.pendingDiskOps++;
    const filePath = cachePath + '/' + item.sequence.toString() + '.m4s';
    try {
      await fs.mkdir(cachePath, true).catch(() => {});
      const file = await fs.open(filePath, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try {
        const buffer = bytes.byteOffset === 0 && bytes.byteLength === bytes.buffer.byteLength ?
          bytes.buffer : bytes.slice().buffer;
        const written = await fs.write(file.fd, buffer);
        if (written !== bytes.length) {
          throw new Error('Incomplete cached media segment');
        }
      } finally {
        await fs.close(file);
      }
      if (!this.closed && this.items.indexOf(item) >= 0 && item.bytes === bytes) {
        item.cachedPath = filePath;
        item.bytes = undefined;
        this.alongside = Math.max(0, this.alongside - bytes.length);
      }
    } finally {
      this.pendingDiskOps--;
      if (this.closed && this.pendingDiskOps === 0 && this.cachePath) {
        fs.rmdir(this.cachePath).catch(() => {});
      }
    }
  }

  private async readSegment(item: PlaylistItem): Promise<Uint8Array | undefined> {
    if (item.bytes) {
      return item.bytes;
    }
    if (!item.cachedPath || this.closed) {
      return undefined;
    }
    this.pendingDiskOps++;
    try {
      const file = await fs.open(item.cachedPath, fs.OpenMode.READ_ONLY);
      try {
        const bytes = new Uint8Array((await fs.stat(file.fd)).size);
        return await fs.read(file.fd, bytes.buffer) === bytes.length ? bytes : undefined;
      } finally {
        await fs.close(file);
      }
    } catch (_) {
      return undefined;
    } finally {
      this.pendingDiskOps--;
      if (this.closed && this.pendingDiskOps === 0 && this.cachePath) {
        fs.rmdir(this.cachePath).catch(() => {});
      }
    }
  }

  finish(): void {
    if (!this.closed && !this.ended) {
      this.flushCarriedAudioTail();
      this.ended = true;
      this.carryAudio = [];
      hilog.info(0x0, 'QtubeRelay', 'Final playlist published');
    }
  }

  isFinished(): boolean {
    return this.ended;
  }

  hasStartupWindow(minimumSeconds: number = 12): boolean {
    return this.ended || this.items.reduce((seconds, item) => seconds + item.seconds, 0) >= minimumSeconds;
  }

  hasStartupNear(position: number, runway: number, duration: number): boolean {
    const first = this.items[0];
    if (!first) {
      return false;
    }
    if (this.ended) {
      return true;
    }
    const start = Math.max(position, first.start);
    const needed = duration > 0 ? Math.min(start + runway, duration) : start + runway;
    return this.sourceEnd >= needed;
  }

  containsTime(seconds: number): boolean {
    const first = this.items[0];
    if (!first || !Number.isFinite(seconds)) {
      return false;
    }
    const upper = this.ended ? this.sourceEnd : Math.max(first.start, this.sourceEnd - 0.5);
    return seconds >= first.start && seconds <= upper;
  }

  beginNear(seconds: number, nativePlayback: boolean = false, preroll: number = 3): number {
    if (nativePlayback && this.items.length > 0) {
      const maxItem = Math.max(...this.items.map(item => Math.ceil(item.seconds)));
      this.targetDuration = Math.max(8, maxItem);
    }
    const earliest = nativePlayback ? Math.max(0, seconds - preroll) : seconds;
    let index = 0;
    while (index + 1 < this.items.length && this.items[index + 1].start <= earliest) {
      index++;
    }
    if (index > 0) {
      const target = this.items[index];
      const targetInfo = this.initInfos[target.initIndex];
      if (target.bytes && targetInfo) {
        const covered = ensureResumeSegmentAudioSync(target.bytes, targetInfo, (backSteps: number): PreviousSegmentData | undefined => {
          const prevIndex = index - backSteps;
          if (prevIndex < 0) {
            return undefined;
          }
          const prevItem = this.items[prevIndex];
          const prevInfo = this.initInfos[prevItem.initIndex];
          if (!prevItem.bytes || !prevInfo) {
            return undefined;
          }
          return { bytes: prevItem.bytes, info: prevInfo };
        });
        if (covered.addedFragments > 0) {
          this.alongside += covered.bytes.length - target.bytes.length;
          target.bytes = covered.bytes;
          hilog.info(0x0, 'QtubeRelay', 'Covered initial segment %{public}d audio at %{public}d ms (+%{public}d frags)',
            target.sequence, Math.round(covered.audioStart * 1000), covered.addedFragments);
        }
      }
    }
    const removed = this.items.splice(0, index);
    for (let i = 0; i < removed.length; i++) {
      this.alongside = Math.max(0, this.alongside - (removed[i].bytes?.length ?? 0));
      const cachedPath = removed[i].cachedPath;
      if (cachedPath) {
        fs.unlink(cachedPath).catch(() => {});
      }
    }
    this.inMemoryStart = Math.max(0, this.inMemoryStart - index);
    this.cachedResumeSegment = undefined;
    const begin = this.items[0]?.start ?? 0;
    this.startOffset = nativePlayback ? 0 : Math.max(0, Math.min(seconds, this.sourceEnd) - begin);
    return begin;
  }

  resumeManifestAt(seconds: number): ResumeManifest | undefined {
    if (this.closed || !this.items.length || !this.inits.length || !this.base || !Number.isFinite(seconds)) {
      return undefined;
    }
    let index = 0;
    while (index + 1 < this.items.length && this.items[index + 1].start <= seconds) {
      index++;
    }
    const item = this.items[index];
    return {
      url: this.base + 'resume-' + item.sequence.toString() + '.m3u8',
      base: item.start
    };
  }

  close(): void {
    this.closed = true;
    SharedRelayServer.unregister(this.token, this);
    this.items = [];
    this.inits = [];
    this.initInfos = [];
    this.carryAudio = [];
    this.cachedResumeSegment = undefined;
    this.pendingDiscontinuity = false;
    if (this.cachePath && this.pendingDiskOps === 0) {
      fs.rmdir(this.cachePath).catch(() => {});
    }
  }

  private manifest(): Uint8Array {
    return this.manifestFrom(0, this.startOffset, this.targetDuration, false);
  }

  private manifestFrom(startIndex: number, startOffset: number = 0, targetOverride?: number,
    coverFirstSegmentAudio: boolean = false): Uint8Array {
    const clamped = Math.max(0, Math.min(startIndex, Math.max(0, this.items.length - 1)));
    const first = this.items[clamped];
    const firstInit = first?.initIndex ?? 0;
    let target = targetOverride ?? Math.max(12, this.targetDuration);
    for (let i = clamped; i < this.items.length; i++) {
      target = Math.max(target, Math.ceil(this.items[i].seconds));
    }
    const lines = ['#EXTM3U', '#EXT-X-VERSION:7', '#EXT-X-TARGETDURATION:' + target,
      '#EXT-X-MEDIA-SEQUENCE:' + (first?.sequence ?? 0)];
    if (this.discontinuitySequence > 0) {
      lines.push('#EXT-X-DISCONTINUITY-SEQUENCE:' + this.discontinuitySequence);
    }
    lines.push('#EXT-X-START:TIME-OFFSET=' + startOffset.toFixed(3) + ',PRECISE=YES',
      '#EXT-X-MAP:URI="' + this.base + 'init-' + firstInit + '.mp4"');
    if (this.keepTimeline) {
      lines.push('#EXT-X-PLAYLIST-TYPE:EVENT');
    }
    let activeInit = firstInit;
    for (let index = clamped; index < this.items.length; index++) {
      const item = this.items[index];
      if (index > clamped && (item.discontinuity || item.initIndex !== activeInit)) {
        lines.push('#EXT-X-DISCONTINUITY');
        lines.push('#EXT-X-MAP:URI="' + this.base + 'init-' + item.initIndex + '.mp4"');
        activeInit = item.initIndex;
      }
      const segmentFile = coverFirstSegmentAudio && index === clamped && clamped > 0 ?
        'resume-seg-' + item.sequence + '.m4s' : item.sequence + '.m4s';
      lines.push('#EXTINF:' + item.seconds.toFixed(3) + ',', this.base + segmentFile);
    }
    if (this.ended) {
      lines.push('#EXT-X-ENDLIST');
    }
    return this.encoder.encodeInto(lines.join('\n') + '\n');
  }

  private async buildResumeFirstSegment(sequence: number): Promise<Uint8Array | undefined> {
    if (this.cachedResumeSegment && this.cachedResumeSegment.sequence === sequence) {
      return this.cachedResumeSegment.bytes;
    }
    const first = this.items[0]?.sequence ?? 0;
    const index = sequence - first;
    const segment = this.items[index];
    if (!segment) {
      return undefined;
    }
    const targetBytes = await this.readSegment(segment);
    if (!targetBytes || this.closed) {
      return undefined;
    }
    const targetInfo = this.initInfos[segment.initIndex];
    if (!targetInfo) {
      return targetBytes;
    }
    const covered = await ensureResumeSegmentAudio(targetBytes, targetInfo,
      async (backSteps: number): Promise<PreviousSegmentData | undefined> => {
        if (this.closed) {
          return undefined;
        }
        const curFirst = this.items[0]?.sequence ?? 0;
        const curIndex = sequence - curFirst;
        const prevIndex = curIndex - backSteps;
        if (prevIndex < 0 || prevIndex >= this.items.length) {
          return undefined;
        }
        const prevItem = this.items[prevIndex];
        if (!prevItem) {
          return undefined;
        }
        const prevInfo = this.initInfos[prevItem.initIndex];
        if (!prevInfo) {
          return undefined;
        }
        const prevBytes = await this.readSegment(prevItem);
        if (!prevBytes) {
          return undefined;
        }
        return { bytes: prevBytes, info: prevInfo };
      });
    if (this.closed) {
      return undefined;
    }
    if (covered.addedFragments > 0) {
      hilog.info(0x0, 'QtubeRelay',
        'Resume segment %{public}d audio covered at %{public}d ms (video %{public}d ms, +%{public}d frags)',
        sequence, Math.round(covered.audioStart * 1000), Math.round(covered.videoStart * 1000),
        covered.addedFragments);
      this.cachedResumeSegment = { sequence, bytes: covered.bytes };
      return covered.bytes;
    }
    return targetBytes;
  }

  async handleRequest(
    connection: socket.TCPSocketConnection,
    request: string,
    method: string,
    path: string,
    wantsKeepAlive: boolean,
    isClosed: () => boolean
  ): Promise<HttpReplyResult> {
    let type = 'video/mp4';
    let content: Uint8Array | undefined;
    let unavailable = false;
    const requested = /^Range: bytes=(\d+)-(\d*)\r?$/im.exec(request);
    if (!this.closed) {
      if (this.liveSource) {
        const remote = await this.liveSource.read(path, this.base);
        if (remote) {
          content = remote.bytes;
          type = remote.type;
        }
      } else if (this.customSource) {
        try {
          const resource = await this.customSource.read(path);
          if (resource) {
            content = resource.bytes;
            type = resource.type;
          }
        } catch (_) {
          unavailable = true;
        }
      } else if (path === 'stream.m3u8') {
        content = this.manifest();
        type = 'application/vnd.apple.mpegurl';
      } else if (/^resume-(\d+)\.m3u8$/.test(path)) {
        const sequence = Number.parseInt(path.slice(7));
        const first = this.items[0]?.sequence ?? 0;
        if (this.items.length > 0 && Number.isFinite(sequence)) {
          content = this.manifestFrom(sequence - first, 0, undefined, true);
          type = 'application/vnd.apple.mpegurl';
        }
      } else if (/^resume-seg-(\d+)\.m4s$/.test(path)) {
        const sequence = Number.parseInt(path.slice(11));
        if (Number.isFinite(sequence)) {
          content = await this.buildResumeFirstSegment(sequence);
        }
      } else if (path === 'init.mp4') {
        content = this.inits[0];
      } else if (/^init-(\d+)\.mp4$/.test(path)) {
        const initIndex = Number.parseInt(path.slice(5));
        content = this.inits[initIndex];
      } else if (/^\d+\.m4s$/.test(path)) {
        const number = Number.parseInt(path);
        const first = this.items[0]?.sequence ?? 0;
        const segment = this.items[number - first];
        if (segment) {
          content = await this.readSegment(segment);
        }
      }
    }
    if (isClosed()) {
      return { keepAlive: false };
    }
    let status = content ? '200 OK' : unavailable ? '503 Service Unavailable' : '404 Not Found';
    let range = '';
    let markCustomServed = false;
    if (content && requested) {
      const totalLength = content.length;
      const start = Number(requested[1]);
      if (totalLength === 0) {
        content = undefined;
        range = 'Content-Range: bytes */0\r\n';
        status = '416 Range Not Satisfiable';
      } else {
        const end = Math.min(requested[2] ? Number(requested[2]) : totalLength - 1, totalLength - 1);
        if (start <= end) {
          range = 'Content-Range: bytes ' + start + '-' + end + '/' + totalLength + '\r\n';
          if (start > 0 || end < totalLength - 1) {
            content = content.subarray(start, end + 1);
          }
          status = '206 Partial Content';
          if (end === totalLength - 1) {
            markCustomServed = true;
          }
        } else {
          range = 'Content-Range: bytes */' + totalLength + '\r\n';
          content = undefined;
          status = '416 Range Not Satisfiable';
        }
      }
    } else if (content && content.length > 0) {
      markCustomServed = true;
    }
    const keepAlive = wantsKeepAlive && !this.closed;
    const header = 'HTTP/1.1 ' + status + '\r\nContent-Type: ' + type + '\r\nAccept-Ranges: bytes\r\nContent-Length: ' +
      (content?.length ?? 0) + '\r\nConnection: ' + (keepAlive ? 'keep-alive' : 'close') +
      '\r\nCache-Control: no-store\r\n' + range + '\r\n';
    const headerBytes = this.encoder.encodeInto(header);
    if (isClosed()) {
      return { keepAlive: false };
    }
    if (content && method === 'GET') {
      if (content.byteLength <= MAX_COMBINED_SEND_BYTES) {
        await connection.send({ data: concatTwo(headerBytes, content) });
      } else {
        await connection.send({
          data: headerBytes.buffer.slice(headerBytes.byteOffset, headerBytes.byteOffset + headerBytes.byteLength)
        });
        if (isClosed()) {
          return { keepAlive: false };
        }
        const payload = content.byteOffset === 0 && content.byteLength === content.buffer.byteLength ?
          content.buffer : content.slice().buffer;
        await connection.send({ data: payload });
      }
    } else {
      await connection.send({
        data: headerBytes.buffer.slice(headerBytes.byteOffset, headerBytes.byteOffset + headerBytes.byteLength)
      });
    }
    if (markCustomServed && this.customSource && method === 'GET' && !this.closed) {
      this.customSource.markServed?.(path);
    }
    return { keepAlive };
  }
}
