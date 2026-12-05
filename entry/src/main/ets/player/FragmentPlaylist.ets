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
}

export interface ResumeManifest {
  url: string;
  base: number;
}

interface CachedResumeSegment {
  sequence: number;
  bytes: Uint8Array;
}

export class FragmentPlaylist {
  private server = socket.constructTCPSocketServerInstance();
  private decoder = new util.TextDecoder();
  private encoder = new util.TextEncoder();
  private connections = new Set<socket.TCPSocketConnection>();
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
  private targetDuration: number = 20;
  private cachePath?: string;
  private keepTimeline: boolean = false;
  private inMemoryStart: number = 0;

  private readonly liveSource?: LiveHlsSource;

  constructor(cacheDirectory?: string, liveSource?: LiveHlsSource) {
    this.liveSource = liveSource;
    if (cacheDirectory) {
      const path = cacheDirectory + '/qtube-stream-' + util.generateRandomUUID();
      fs.mkdirSync(path);
      this.cachePath = path;
      this.keepTimeline = true;
    }
  }

  async open(): Promise<string> {
    this.server.on('connect', client => this.accept(client));
    await this.server.listen({ address: '127.0.0.1', family: 1, port: 0 });
    if (this.closed) {
      await this.server.close().catch(() => {});
      return '';
    }
    const bound = await this.server.getLocalAddress();
    this.base = 'http://127.0.0.1:' + bound.port + this.token;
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

  setDiscontinuityInit(bytes: Uint8Array): void {
    if (this.closed || this.ended || !this.inits.length) {
      return;
    }
    this.inits.push(bytes);
    this.initInfos.push(parseInitTrackInfo(bytes));
    this.pendingDiscontinuity = true;
    hilog.info(0x0, 'QtubeRelay', 'Published discontinuity init %{public}d bytes=%{public}d',
      this.inits.length - 1, bytes.length);
  }

  async append(bytes: Uint8Array, seconds: number, end: boolean): Promise<void> {
    if (this.closed || this.ended || !this.inits.length || seconds <= 0 || seconds > 20) {
      return;
    }
    while (this.alongside + bytes.byteLength > 52 * 1024 * 1024 &&
      this.items.length - this.inMemoryStart >= 8) {
      if (this.cachePath) {
        await this.spillSegment(this.items[this.inMemoryStart], this.cachePath);
        if (this.closed || this.ended) {
          return;
        }
        this.inMemoryStart++;
      } else {
        this.alongside -= this.items.shift()?.bytes?.length ?? 0;
      }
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
    this.sourceEnd += seconds;
    this.alongside += segmentBytes.byteLength;
    this.ended = end;
    hilog.info(0x0, 'QtubeRelay', 'Published media segment %{public}d through %{public}d ms, end=%{public}d%{public}s',
      this.next - 1, Math.round(this.sourceEnd * 1000), end ? 1 : 0, alignInfo);
  }

  private async spillSegment(item: PlaylistItem, cachePath: string): Promise<void> {
    const bytes = item.bytes;
    if (!bytes) {
      return;
    }
    const filePath = cachePath + '/' + item.sequence.toString() + '.m4s';
    const file = await fs.open(filePath, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY);
    try {
      const written = await fs.write(file.fd, bytes.buffer);
      if (written !== bytes.length) {
        throw new Error('Incomplete cached media segment');
      }
    } finally {
      await fs.close(file);
    }
    item.cachedPath = filePath;
    item.bytes = undefined;
    this.alongside -= bytes.length;
  }

  private async readSegment(item: PlaylistItem): Promise<Uint8Array | undefined> {
    if (item.bytes) {
      return item.bytes;
    }
    if (!item.cachedPath) {
      return undefined;
    }
    const file = await fs.open(item.cachedPath, fs.OpenMode.READ_ONLY);
    try {
      const bytes = new Uint8Array((await fs.stat(file.fd)).size);
      return await fs.read(file.fd, bytes.buffer) === bytes.length ? bytes : undefined;
    } finally {
      await fs.close(file);
    }
  }

  finish(): void {
    if (!this.closed && !this.ended) {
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
    const start = Math.max(position, first.start);
    const needed = duration > 0 ? Math.min(start + runway, duration) : start + runway;
    return this.sourceEnd >= needed || (this.ended && this.sourceEnd > start);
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
    if (nativePlayback) {
      this.targetDuration = Math.max(4, ...this.items.map(item => Math.ceil(item.seconds)));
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
    this.items.splice(0, index).forEach(item => { this.alongside -= item.bytes?.length ?? 0; });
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
    for (const connection of this.connections) {
      connection.close().catch(() => {});
    }
    this.connections.clear();
    this.items = [];
    this.inits = [];
    this.initInfos = [];
    this.carryAudio = [];
    this.cachedResumeSegment = undefined;
    this.pendingDiscontinuity = false;
    this.server.close().catch(() => {});
    if (this.cachePath) {
      fs.rmdir(this.cachePath).catch(() => {});
    }
  }

  private accept(connection: socket.TCPSocketConnection): void {
    if (this.closed || this.connections.size >= 12) {
      connection.close().catch(() => {});
      return;
    }
    this.connections.add(connection);
    let received = '';
    let handled = false;
    const timeout = setTimeout(() => connection.close().catch(() => {}), this.customSource ? 24000 : this.liveSource ? 12500 : 8000);
    connection.on('close', () => {
      clearTimeout(timeout);
      this.connections.delete(connection);
    });
    connection.on('error', () => connection.close().catch(() => {}));
    connection.on('message', event => {
      if (handled) {
        return;
      }
      received += this.decoder.decodeToString(new Uint8Array(event.message));
      if (received.length > 8192) {
        handled = true;
        connection.close().catch(() => {});
      } else if (received.includes('\r\n\r\n')) {
        handled = true;
        this.reply(connection, received).catch(() => {}).finally(() => {
          this.connections.delete(connection);
          connection.close().catch(() => {});
        });
      }
    });
  }

  private manifest(): Uint8Array {
    return this.manifestFrom(0, this.startOffset, this.targetDuration, false);
  }

  private manifestFrom(startIndex: number, startOffset: number = 0, targetOverride?: number,
    coverFirstSegmentAudio: boolean = false): Uint8Array {
    const clamped = Math.max(0, Math.min(startIndex, Math.max(0, this.items.length - 1)));
    const first = this.items[clamped];
    const firstInit = first?.initIndex ?? 0;
    let target = targetOverride ?? 2;
    if (targetOverride === undefined) {
      for (let i = clamped; i < this.items.length; i++) {
        target = Math.max(target, Math.ceil(this.items[i].seconds));
      }
    }
    const lines = ['#EXTM3U', '#EXT-X-VERSION:7', '#EXT-X-TARGETDURATION:' + target,
      '#EXT-X-MEDIA-SEQUENCE:' + (first?.sequence ?? 0),
      '#EXT-X-START:TIME-OFFSET=' + startOffset.toFixed(3) + ',PRECISE=YES',
      '#EXT-X-MAP:URI="' + this.base + 'init-' + firstInit + '.mp4"'];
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
    if (!targetBytes || index <= 0) {
      return targetBytes;
    }
    const targetInfo = this.initInfos[segment.initIndex];
    if (!targetInfo) {
      return targetBytes;
    }
    const covered = await ensureResumeSegmentAudio(targetBytes, targetInfo,
      async (backSteps: number): Promise<PreviousSegmentData | undefined> => {
        const prevIndex = index - backSteps;
        if (prevIndex < 0) {
          return undefined;
        }
        const prevItem = this.items[prevIndex];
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

  private async reply(connection: socket.TCPSocketConnection, request: string): Promise<void> {
    const match = /^(GET|HEAD) (\/[^ ]*) HTTP\/1\.[01]\r\n/.exec(request);
    let type = 'video/mp4';
    let content: Uint8Array | undefined;
    let unavailable = false;
    if (match && match[2].startsWith(this.token)) {
      const path = match[2].slice(this.token.length);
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
    let status = content ? '200 OK' : unavailable ? '503 Service Unavailable' : '404 Not Found';
    let range = '';
    const requested = /^Range: bytes=(\d+)-(\d*)\r?$/im.exec(request);
    if (content && requested) {
      const start = Number(requested[1]);
      const end = Math.min(requested[2] ? Number(requested[2]) : content.length - 1, content.length - 1);
      if (start <= end) {
        range = 'Content-Range: bytes ' + start + '-' + end + '/' + content.length + '\r\n';
        content = content.slice(start, end + 1);
        status = '206 Partial Content';
      } else {
        content = undefined;
        status = '416 Range Not Satisfiable';
      }
    }
    const header = 'HTTP/1.1 ' + status + '\r\nContent-Type: ' + type + '\r\nContent-Length: ' +
      (content?.length ?? 0) + '\r\nConnection: close\r\nCache-Control: no-store\r\n' + range + '\r\n';
    await connection.send({ data: header });
    if (content && match?.[1] === 'GET') {
      const payload = content.byteOffset === 0 && content.byteLength === content.buffer.byteLength ?
        content.buffer : content.slice().buffer;
      await connection.send({ data: payload });
    }
  }
}
