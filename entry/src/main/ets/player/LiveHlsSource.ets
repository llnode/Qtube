import { http } from '@kit.NetworkKit';
import { url, util } from '@kit.ArkTS';
import * as solver from 'libqtube_live_solver.so';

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
}

export interface LiveHlsPayload {
  bytes: Uint8Array;
  type: string;
}

export class LiveHlsSource {
  private readonly resources = new Map<string, string>();
  private readonly names = new Map<string, string>();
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

  canSeek(): boolean {
    return this.dvrAvailable;
  }

  edge(): number {
    return (this.latestSegment + 1) * this.segmentSeconds;
  }

  seek(seconds: number): number {
    this.dvrStart = seconds >= this.edge() - this.segmentSeconds ? -1 :
      Math.max(0, Math.floor(seconds / this.segmentSeconds));
    return this.dvrStart < 0 ? this.edge() : this.dvrStart * this.segmentSeconds;
  }

  async read(path: string, localBase: string): Promise<LiveHlsPayload | undefined> {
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
    const request = http.createHttp();
    try {
      const response = await request.request(remote, {
        expectDataType: http.HttpDataType.ARRAY_BUFFER, connectTimeout: 4000, readTimeout: 6500,
        header: { 'Referer': 'https://www.youtube.com/' }
      });
      if (response.responseCode !== 200 || !(response.result instanceof ArrayBuffer)) {
        return undefined;
      }
      const bytes = new Uint8Array(response.result);
      if (!path.endsWith('.m3u8')) {
        return { bytes, type: path.endsWith('.ts') ? 'video/mp2t' : 'video/mp4' };
      }
      const playlist = this.decoder.decodeToString(bytes);
      if (!playlist.startsWith('#EXTM3U') || /#EXT-X-(?:SESSION-)?KEY:(?!METHOD=NONE(?:,|$))/m.test(playlist)) {
        return undefined;
      }
      const rawLines = playlist.split(/\r?\n/);
      const variantList = playlist.includes('#EXT-X-STREAM-INF');
      if (!variantList && this.muxed && this.observeSegments(playlist, rawLines, remote) && this.dvrStart >= 0) {
        return this.historyPlaylist(localBase, playlist.includes('#EXT-X-ENDLIST'));
      }
      const lines = variantList ? this.selectVariant(rawLines) : rawLines;
      const result: string[] = [];
      for (const line of lines) {
        if (line.startsWith('#')) {
          result.push(line.replace(/URI="([^"]+)"/g, (_match: string, location: string): string =>
            'URI="' + this.localUrl(remote, location, localBase, line.startsWith('#EXT-X-MEDIA:')) + '"'));
        } else if (line.trim()) {
          result.push(this.localUrl(remote, line.trim(), localBase, variantList));
        }
      }
      return { bytes: this.encoder.encodeInto(result.join('\n') + '\n'), type: 'application/vnd.apple.mpegurl' };
    } catch (_) {
      return undefined;
    } finally {
      request.destroy();
    }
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
    if (!this.dvrProbeStarted) {
      this.dvrProbeStarted = true;
      this.probeOpeningSegment();
    }
    return true;
  }

  private async probeOpeningSegment(): Promise<void> {
    const request = http.createHttp();
    try {
      const response = await request.request(this.segmentUrl(0), {
        expectDataType: http.HttpDataType.ARRAY_BUFFER, connectTimeout: 4000, readTimeout: 6500,
        header: { 'Referer': 'https://www.youtube.com/', 'Range': 'bytes=0-375' }
      });
      if ((response.responseCode === 200 || response.responseCode === 206) && response.result instanceof ArrayBuffer) {
        const bytes = new Uint8Array(response.result);
        this.dvrAvailable = bytes[0] === 0x47 && bytes[188] === 0x47;
      }
    } catch (_) {
      // The live edge remains playable without an available DVR window.
    } finally {
      request.destroy();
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

  static async resolveSource(source: string, playerScript: string): Promise<string> {
    const challenge = /[/?&]n[/=]([^/?&]+)/.exec(source)?.[1];
    const script = /^https:\/\/www\.youtube\.com\/s\/player\/([a-fA-F0-9]+)\/[A-Za-z0-9_./-]+\/base\.js$/
      .exec(playerScript);
    if (!challenge || !script) {
      return source;
    }
    const request = http.createHttp();
    try {
      const response = await request.request(playerScript, {
        expectDataType: http.HttpDataType.STRING, connectTimeout: 4000, readTimeout: 6000
      });
      if (response.responseCode !== 200 || typeof response.result !== 'string') {
        return source;
      }
      const prepared = JSON.parse(await solver.preprocessPlayer(response.result)) as SolverReply;
      if (prepared.type !== 'result' || !prepared.preprocessed_player ||
        !(await solver.preparePlayer(script[1], prepared.preprocessed_player)).prepared) {
        return source;
      }
      const result = JSON.parse(await solver.decodeBatch(script[1], [], [challenge])) as SolverReply;
      const decoded = result.responses?.[0]?.data?.[challenge];
      if (decoded && /^[A-Za-z0-9_-]+$/.test(decoded) && decoded !== challenge) {
        return source.replace('/n/' + challenge + '/', '/n/' + decoded + '/')
          .replace('n=' + challenge, 'n=' + decoded);
      }
    } catch (_) {
      // Let the original manifest run when it already contains a usable value.
    } finally {
      request.destroy();
    }
    return source;
  }

  private selectVariant(lines: string[]): string[] {
    const variants: Variant[] = [];
    for (let i = 0; i + 1 < lines.length; i++) {
      if (lines[i].startsWith('#EXT-X-STREAM-INF:') && !lines[i + 1].startsWith('#')) {
        variants.push({ descriptor: lines[i], href: lines[i + 1],
          height: Number(/RESOLUTION=\d+x(\d+)/.exec(lines[i])?.[1]) || 0 });
      }
    }
    variants.sort((a, b) => b.height - a.height);
    const chosen = variants.find(variant => variant.height <= this.maxHeight) || variants[variants.length - 1];
    if (!chosen) {
      return [];
    }
    const audioGroup = /(?:^|,)AUDIO="([^"]+)"/.exec(chosen.descriptor)?.[1];
    const audio = lines.filter(line => line.startsWith('#EXT-X-MEDIA:TYPE=AUDIO,') &&
      /(?:^|,)GROUP-ID="([^"]+)"/.exec(line)?.[1] === audioGroup);
    this.muxed = !audioGroup && /(?:mp4a|opus|ac-3|ec-3)/.test(chosen.descriptor);
    const descriptor = chosen.descriptor.replace(/,SUBTITLES="[^"]+"/g, '');
    return ['#EXTM3U', ...audio, descriptor, chosen.href];
  }

  private localUrl(base: string, reference: string, localBase: string, playlist: boolean): string {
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
      if (this.resources.size > 1800) {
        for (const key of this.resources.keys()) {
          if (!key.endsWith('.m3u8')) {
            const value = this.resources.get(key);
            if (value) {
              this.names.delete(value);
            }
            this.resources.delete(key);
            break;
          }
        }
      }
    }
    return localBase + name;
  }

  private googleVideoUrl(value: string): boolean {
    const target = url.URL.parseURL(value);
    return target.protocol === 'https:' && target.hostname.endsWith('.googlevideo.com') &&
      !target.port && !target.username && !target.password;
  }
}
