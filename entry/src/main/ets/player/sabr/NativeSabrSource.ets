import { FragmentPlaylist, PlaylistResponse, PlaylistSource } from '../FragmentPlaylist';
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

  hasHardwareDecoder(): boolean {
    return this.hardware;
  }

  frameRate(): number {
    return this.video.fps ?? 60;
  }


  constructor(bootstrap: SabrBootstrap, height: number, context: Context, hdrOnly: boolean = false) {
    this.bootstrap = bootstrap;
    this.context = context;
    const videos = bootstrap.formats.filter(format => isVideo(format) && sabrVideoHeight(format) === height &&
      (!hdrOnly || isHdr(format)));
    const hardwareItags = new Set(videos.filter(format =>
      bridge.supportsVideoHardware(codecName(format), format.width ?? 0, format.height ?? 0, format.fps ?? 60))
      .map(format => format.itag));
    const vp9 = (format: YoutubeSabrFormatMeta): number => Number(/vp0?9/i.test(format.mimeType ?? ''));
    videos.sort((a, b) => Number(isHdr(b)) - Number(isHdr(a)) ||
      Number(hardwareItags.has(b.itag)) - Number(hardwareItags.has(a.itag)) || (a.fps ?? 60) - (b.fps ?? 60) || vp9(b) - vp9(a) || (a.bitrate ?? 0) - (b.bitrate ?? 0));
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
    const info = new YoutubeSabrInfo('web', source.videoId, source.playbackNonce, source.clientVersion, source.formats);
    info.serverAbrStreamingUrl = endpoint;
    info.videoPlaybackUstreamerConfig = source.config;
    info.visitorData = source.visitorData;
    const session = new YoutubeSabrSession(info, this.audio, this.video, new YouTubeHttpClient(this.context));
    this.session = session;
    await Promise.all([
      session.fetchSegment(SabrSegmentRequest.init(this.video.itag)),
      session.fetchSegment(SabrSegmentRequest.init(this.audio.itag))
    ]);
    if (position > 10) {
      await session.waitForCurrentResponse();
    }
    if (this.closed) {
      throw new Error('SABR source closed');
    }
    const state = session.getStreamState();
    const videoEnd = state.getSegmentEndMs(this.video, state.getEndSegment(this.video));
    const duration = Math.max(videoEnd, this.video.approxDurationMs ?? 0);
    if (!Number.isFinite(duration) || duration <= 0) {
      throw new Error('Missing SABR media duration');
    }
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
  }

  private adaptation(format: YoutubeSabrFormatMeta, kind: string): string {
    const state = this.session?.getStreamState();
    const first = state?.getStartSegment(format) ?? 1;
    const last = state?.getEndSegment(format) ?? -1;
    const prefix = kind + '/';
    const mime = format.mimeType?.split(';')[0] ?? (kind + '/mp4');
    const extension = mime.endsWith('/webm') ? 'webm' : 'mp4';
    const dim = kind === 'video' ? ' width="' + (format.width ?? 0) + '" height="' + (format.height ?? 0) + '"' : '';
    let segments = ' duration="' + Math.max(1, state?.getLiveSegmentDurationMs(format) ?? 5000) + '"/>';
    if (state && last >= first && last - first <= 20000) {
      const entries: string[] = [];
      let runStart = 0;
      let runDuration = 0;
      let runCount = 0;
      for (let sequence = first; sequence <= last; sequence++) {
        const start = Math.max(0, state.getSegmentStartMs(format, sequence));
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
      entries.push('<S t="' + runStart + '" d="' + runDuration + '" r="' + (runCount - 1) + '"/>');
      segments = '><SegmentTimeline>' + entries.join('') + '</SegmentTimeline></SegmentTemplate>';
    }
    return '<AdaptationSet contentType="' + kind + '" mimeType="' + mime + '"><Representation id="' + format.itag +
      '" bandwidth="' + Math.max(1, format.bitrate ?? 1) + '"' + dim + '>' +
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
    if (!init) {
      session.markSegmentServed(request);
    }
    const bytes = init ? session.getStreamState().getPlaybackInitializationData(format, media.data) : media.data;
    return { bytes: bytes.slice(), type: format.mimeType?.split(';')[0] ?? 'application/octet-stream' };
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
