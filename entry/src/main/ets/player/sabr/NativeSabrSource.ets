import { FragmentPlaylist, PlaylistResponse, PlaylistSource } from '../FragmentPlaylist';
import { isHardwareDecodeAllowed } from '../MpvControlPlayer';
import { util } from '@kit.ArkTS';
import bridge from 'libqtube_player.so';
import { LiveHlsSource } from '../LiveHlsSource';
import { YoutubeSabrFormatMeta, YoutubeSabrInfo } from './upstream/extractor/sabr/YoutubeSabrInfo';
import { YoutubeSabrSession } from './upstream/extractor/sabr/YoutubeSabrSession';
import { SabrSegmentRequest } from './upstream/extractor/sabr/SabrMediaSegment';
import { YouTubeHttpClient } from './upstream/network/YouTubeHttpClient';

export interface SabrBootstrap {
  videoId: string;
  playbackNonce: string;
  clientVersion: string;
  visitorData?: string;
  userAgent?: string;
  hl?: string;
  gl?: string;
  url: string;
  config: string;
  playerScript: string;
  formats: YoutubeSabrFormatMeta[];
}

export interface SabrPlayback {
  video: string;
  hardware: boolean;
}

export const SABR_QUALITY_HEIGHT: Record<string, number> = {
  'hd1440': 1440, 'hd2160': 2160, 'highres': 4320
};

export function sabrVideoHeight(format: YoutubeSabrFormatMeta): number {
  return Number.parseInt(format.qualityLabel || '') || Math.min(format.width ?? 0, format.height ?? 0);
}

function isVideo(format: YoutubeSabrFormatMeta): boolean {
  return format.isVideo && /^video\/(?:mp4;.*(?:avc[13]|vp09|av01|hvc1|hev1)|webm;.*vp0?9)/i.test(format.mimeType || '');
}

function isAac(format: YoutubeSabrFormatMeta): boolean {
  return format.isAudio && /^audio\/mp4;.*mp4a/i.test(format.mimeType || '');
}

export function hasSabrQuality(source: SabrBootstrap, height: number): boolean {
  return usable(source) && source.formats.some(isAac) &&
    source.formats.some(format => isVideo(format) && sabrVideoHeight(format) === height);
}

export function bestSabrHeight(source: SabrBootstrap, preferredHeight: number): number {
  if (!usable(source) || !source.formats.some(isAac)) {
    return 0;
  }
  const heights = Array.from(new Set(source.formats.filter(isVideo).map(sabrVideoHeight).filter(h => h > 0)))
    .sort((a, b) => b - a);
  if (!heights.length) {
    return 0;
  }
  return heights.find(height => height <= preferredHeight) ?? heights[heights.length - 1];
}

export function sabrQualities(source: SabrBootstrap): string[] {
  if (!usable(source) || !source.formats.some(isAac)) {
    return [];
  }
  return ['highres', 'hd2160', 'hd1440'].filter(key => source.formats.some(format =>
    isVideo(format) && sabrVideoHeight(format) === SABR_QUALITY_HEIGHT[key]));
}

function isHdr(format: YoutubeSabrFormatMeta): boolean {
  return /HDR/i.test(format.qualityLabel ?? '') || /(?:SMPTE2084|ARIB_STD_B67|PQ|HLG)/i.test(format.colorTransfer ?? '');
}

export function hasSabrHdr(source: SabrBootstrap, height: number): boolean {
  return usable(source) && source.formats.some(isAac) &&
    source.formats.some(format => isVideo(format) && isHdr(format) && sabrVideoHeight(format) === height);
}

function usable(source: SabrBootstrap): boolean {
  return /^[A-Za-z0-9_-]{11}$/.test(source.videoId) && /^\d+(?:\.\d+)+$/.test(source.clientVersion) &&
    /^https:\/\/[A-Za-z0-9.-]+\.googlevideo\.com\/videoplayback\?/.test(source.url) &&
    !!source.config && Array.isArray(source.formats);
}

const CPN_ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';

function resolvePlaybackNonce(raw: string): string {
  const trimmed = (raw ?? '').trim();
  if (/^[A-Za-z0-9_-]{8,32}$/.test(trimmed)) {
    return trimmed;
  }
  let out = '';
  for (let i = 0; i < 16; i++) {
    out += CPN_ALPHABET.charAt(Math.floor(Math.random() * CPN_ALPHABET.length));
  }
  return out;
}

function codecName(format: YoutubeSabrFormatMeta): string {
  const mime = format.mimeType ?? '';
  if (/av01/i.test(mime)) {
    return 'av1';
  }
  if (/vp0?9/i.test(mime)) {
    return 'vp9';
  }
  if (/(?:hvc1|hev1)/i.test(mime)) {
    return 'hevc';
  }
  return 'avc';
}

function meetsDecoderRequirements(format: YoutubeSabrFormatMeta, hardware: boolean): boolean {
  const height = sabrVideoHeight(format);
  return hardware || (height < 4320 && (height !== 2160 || (format.fps ?? 60) <= 30));
}

export class NativeSabrSource implements PlaylistSource {
  readonly entry: string = 'watch.mpd';
  private readonly video: YoutubeSabrFormatMeta;
  private readonly audio: YoutubeSabrFormatMeta;
  private readonly server = new FragmentPlaylist();
  private readonly encoder = new util.TextEncoder();
  private readonly bootstrap: SabrBootstrap;
  private readonly context: Context;
  private session?: YoutubeSabrSession;
  private manifest?: Uint8Array;
  private closed: boolean = false;
  private readonly hardware: boolean;
  private mediaDurationSeconds: number = 0;

  meetsDecoderRequirements(): boolean {
    return meetsDecoderRequirements(this.video, this.hardware);
  }

  supportsVideoHardware(): boolean {
    return this.hardware;
  }

  height(): number {
    return sabrVideoHeight(this.video);
  }

  durationSeconds(): number {
    return this.mediaDurationSeconds;
  }

  isComplete(): boolean {
    return this.session?.isComplete() ?? false;
  }

  frameRate(): number {
    return this.video.fps ?? 60;
  }

  outputFrameRateLimit(): number {
    return !this.hardware && sabrVideoHeight(this.video) === 2160 && this.frameRate() > 30 ? 30 : 0;
  }

  renditionDescription(): string {
    return `${sabrVideoHeight(this.video)}p${this.frameRate()} ${codecName(this.video)} ` +
      `${isHdr(this.video) ? 'HDR' : 'SDR'} hardware=${this.hardware}`;
  }

  matchesDecodedFrame(height: number, aspect: number): boolean {
    if (height <= 0) {
      return false;
    }
    const expectedHeight = this.video.height ?? 0;
    const expectedWidth = this.video.width ?? 0;
    if (expectedHeight > 0 && expectedWidth > 0) {
      const directMatch = Math.abs(height - expectedHeight) <= 2 &&
        (!aspect || Math.abs(height * aspect - expectedWidth) <= 4);
      const rotatedMatch = Math.abs(height - expectedWidth) <= 2 &&
        (!aspect || Math.abs(height * aspect - expectedHeight) <= 4);
      const nominalHeight = Math.round(height * Math.min(1, aspect || 1));
      const expectedShort = Math.min(expectedWidth, expectedHeight);
      return directMatch || rotatedMatch || Math.abs(nominalHeight - expectedShort) <= 2;
    }
    return Math.round(height * Math.min(1, aspect || 1)) === sabrVideoHeight(this.video);
  }

  constructor(bootstrap: SabrBootstrap, height: number, context: Context, hdrOnly: boolean = false) {
    this.bootstrap = bootstrap;
    this.context = context;
    const videos = bootstrap.formats.filter(format => isVideo(format) && sabrVideoHeight(format) === height &&
      (!hdrOnly || isHdr(format)));
    const allowHardware = isHardwareDecodeAllowed();
    const hardwareItags = new Set(allowHardware ? videos.filter(format =>
      bridge.supportsVideoHardware(codecName(format), format.width ?? 0, format.height ?? 0, format.fps ?? 30))
      .map(format => format.itag) : []);
    const playable = (format: YoutubeSabrFormatMeta): number => Number(meetsDecoderRequirements(format,
      hardwareItags.has(format.itag)));
    const preferredCodec = (format: YoutubeSabrFormatMeta): number => {
      const codec = height === 2160 && !hardwareItags.has(format.itag) ? 'av1' : 'vp9';
      return Number(codecName(format) === codec);
    };
    videos.sort((a, b) => playable(b) - playable(a) || Number(isHdr(b)) - Number(isHdr(a)) ||
      Number(hardwareItags.has(b.itag)) - Number(hardwareItags.has(a.itag)) ||
      (a.fps ?? 60) - (b.fps ?? 60) || preferredCodec(b) - preferredCodec(a) || (a.bitrate ?? 0) - (b.bitrate ?? 0));
    const audios = bootstrap.formats.filter(isAac);
    audios.sort((a, b) => Number(b.isOriginalAudio === true) - Number(a.isOriginalAudio === true) ||
      (b.bitrate ?? 0) - (a.bitrate ?? 0));
    if (!usable(bootstrap) || !videos[0] || !audios[0]) {
      throw new Error('Requested SABR track unavailable');
    }
    this.video = videos[0];
    this.hardware = hardwareItags.has(this.video.itag);
    this.audio = audios[0];
  }

  async open(position: number): Promise<SabrPlayback> {
    const source = this.bootstrap;
    const endpoint = await LiveHlsSource.resolveSource(source.url, source.playerScript);
    if (this.closed) {
      throw new Error('SABR source closed');
    }
    const info = new YoutubeSabrInfo('web', source.videoId, resolvePlaybackNonce(source.playbackNonce),
      source.clientVersion, source.formats);
    info.serverAbrStreamingUrl = endpoint;
    info.videoPlaybackUstreamerConfig = source.config;
    info.visitorData = source.visitorData;
    if (source.userAgent && /^[\x20-\x7e]{1,512}$/.test(source.userAgent)) {
      info.userAgent = source.userAgent;
    }
    info.hl = source.hl || info.hl;
    info.gl = source.gl || info.gl;
    const httpClient = new YouTubeHttpClient(this.context);
    await httpClient.initialize().catch(() => {});
    if (this.closed) {
      throw new Error('SABR source closed');
    }
    const session = new YoutubeSabrSession(info, this.audio, this.video, httpClient);
    this.session = session;
    try {
      // Fetch init segments first at t=0 so SIDX/Cue tables and streamState initialize cleanly
      // before jumping the playhead for a resumed start position.
      await Promise.all([
        session.fetchSegment(SabrSegmentRequest.init(this.video.itag)),
        session.fetchSegment(SabrSegmentRequest.init(this.audio.itag))
      ]);
      if (this.closed) {
        throw new Error('SABR source closed');
      }
      if (position > 8) {
        session.seekToStartMs(position * 1000);
      } else if (position > 0) {
        session.setPlayHeadMs(position * 1000);
      }
      const state = session.getStreamState();
      const videoEnd = state.getSegmentEndMs(this.video, state.getEndSegment(this.video));
      const audioEnd = state.getSegmentEndMs(this.audio, state.getEndSegment(this.audio));
      const duration = Math.max(videoEnd, audioEnd, this.video.approxDurationMs ?? 0);
      if (!Number.isFinite(duration) || duration <= 0) {
        throw new Error('Missing SABR media duration');
      }
      this.mediaDurationSeconds = duration / 1000;
      this.manifest = this.encoder.encodeInto('<?xml version="1.0" encoding="UTF-8"?>' +
        '<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" ' +
        'profiles="urn:mpeg:dash:profile:isoff-on-demand:2011" minBufferTime="PT1.5S" ' +
        'mediaPresentationDuration="PT' + (duration / 1000).toFixed(3) + 'S">' +
        '<Period id="0" start="PT0S">' + this.adaptation(this.video, 'video') +
        this.adaptation(this.audio, 'audio') + '</Period></MPD>');
      this.server.serve(this);
      const video = await this.server.open();
      if (!video || this.closed) {
        throw new Error('SABR source closed while opening');
      }
      return { video, hardware: this.hardware };
    } catch (error) {
      session.close();
      this.server.close();
      if (this.session === session) {
        this.session = undefined;
      }
      throw error instanceof Error ? error : new Error(String(error));
    }
  }

  private adaptation(format: YoutubeSabrFormatMeta, kind: string): string {
    const state = this.session?.getStreamState();
    const first = state?.getStartSegment(format) ?? 1;
    const last = state?.getEndSegment(format) ?? -1;
    const prefix = kind + '/';
    const mime = format.mimeType?.split(';')[0] ?? (kind + '/mp4');
    const codecsMatch = /codecs="([^"]+)"/.exec(format.mimeType ?? '');
    const codecsAttr = codecsMatch ? ' codecs="' + codecsMatch[1] + '"' : '';
    const extension = mime.endsWith('/webm') ? 'webm' : 'mp4';
    const dim = kind === 'video' ? ' width="' + (format.width ?? 0) + '" height="' + (format.height ?? 0) + '"' : '';
    let segments = ' duration="' + Math.max(1, state?.getLiveSegmentDurationMs(format) ?? 5000) + '"/>';
    if (state && last >= first && last - first <= 100000) {
      const entries: string[] = [];
      let runStart = 0;
      let runDuration = 0;
      let runCount = 0;
      let truncated = false;
      for (let sequence = first; sequence <= last; sequence++) {
        const rawStart = state.getSegmentStartMs(format, sequence);
        if (rawStart < 0) {
          truncated = true;
          break;
        }
        const start = Math.max(0, rawStart);
        const duration = Math.max(1, state.getSegmentEndMs(format, sequence) - start);
        if (runCount && start === runStart + runDuration * runCount && duration === runDuration) {
          runCount++;
        } else {
          if (runCount) {
            entries.push('<S t="' + runStart + '" d="' + runDuration + '" r="' + (runCount - 1) + '"/>');
          }
          runStart = start;
          runDuration = duration;
          runCount = 1;
        }
      }
      if (!truncated && runCount) {
        entries.push('<S t="' + runStart + '" d="' + runDuration + '" r="' + (runCount - 1) + '"/>');
        segments = '><SegmentTimeline>' + entries.join('') + '</SegmentTimeline></SegmentTemplate>';
      }
    }
    return '<AdaptationSet contentType="' + kind + '" mimeType="' + mime + '"><Representation id="' + format.itag +
      '" bandwidth="' + Math.max(1, format.bitrate ?? 1) + '"' + codecsAttr + dim + '>' +
      '<SegmentTemplate timescale="1000" startNumber="' + first + '" initialization="' + prefix + 'init.' + extension +
      '" media="' + prefix + '$Number$.' + extension + '"' + segments + '</Representation></AdaptationSet>';
  }

  async read(path: string): Promise<PlaylistResponse | undefined> {
    const session = this.session;
    if (!session || this.closed) {
      return undefined;
    }
    if (path === this.entry && this.manifest) {
      return { bytes: this.manifest, type: 'application/dash+xml' };
    }
    const segment = /^(video|audio)\/(init|\d{1,8})\.(mp4|webm)$/.exec(path);
    if (!segment) {
      return undefined;
    }
    const format = segment[1] === 'video' ? this.video : this.audio;
    const init = segment[2] === 'init';
    const request = init ? SabrSegmentRequest.init(format.itag) :
      SabrSegmentRequest.media(format.itag, Number.parseInt(segment[2]));
    const media = await session.fetchSegment(request);
    const bytes = init ? session.getStreamState().getPlaybackInitializationData(format, media.data) : media.data;
    return { bytes, type: format.mimeType?.split(';')[0] ?? 'application/octet-stream' };
  }

  markServed(path: string): void {
    const session = this.session;
    if (!session || this.closed) {
      return;
    }
    const segment = /^(video|audio)\/(\d{1,8})\.(mp4|webm)$/.exec(path);
    if (!segment) {
      return;
    }
    const format = segment[1] === 'video' ? this.video : this.audio;
    session.markSegmentServed(SabrSegmentRequest.media(format.itag, Number.parseInt(segment[2])));
  }

  async warm(position: number): Promise<void> {
    const session = this.session;
    if (!session || this.closed) {
      throw new Error('SABR source is not open');
    }
    const state = session.getStreamState();
    const time = Math.max(0, position) * 1000;
    await Promise.all([this.video, this.audio].map(async (format: YoutubeSabrFormatMeta) => {
      const after = state.getSegmentNumberAtOrAfterTimeMs(format, time);
      const first = state.getStartSegment(format);
      const last = state.getEndSegment(format);
      const afterStart = state.getSegmentStartMs(format, after);
      const sequence = afterStart > time || afterStart < 0 ? after - 1 : after;
      const clamped = last >= first ? Math.min(last, sequence) : sequence;
      const current = Math.max(first, clamped);
      await session.fetchSegment(SabrSegmentRequest.media(format.itag, current));
    }));
  }

  updatePosition(position: number): void {
    this.session?.setPlayHeadMs(Math.max(0, position) * 1000);
  }

  close(): void {
    this.closed = true;
    this.session?.close();
    this.server.close();
  }
}
