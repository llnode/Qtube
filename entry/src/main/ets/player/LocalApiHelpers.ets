/**
 * Pure, zero-Kit YouTube InnerTube & Media Proxy protocol helpers shared across
 * Qtube's Local Native Engine (`LocalStreamSolver`, `LocalMediaProxy`,
 * `LocalInnerTubeClient`, `LocalCaptionClient`).
 *
 * Mirrors Qtube Cloud Bridge (`bridge/src/fastTvSolver.mjs`, `mediaProxy.mjs`,
 * `youtubeEngine.mjs`, `captions.mjs`) 1-to-1 and has zero HarmonyOS Kit imports
 * so every algorithm can be unit-tested directly under Node.js as well as compiled
 * strictly by ArkTS.
 */

export const YT_ORIGIN: string = 'https://www.youtube.com';

export const WEB_UA: string =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36';
export const WEB_CLIENT_VERSION: string = '2.20260708.00.00';
export const WEB_CREATOR_VERSION: string = '1.20260708.06.00';

export const TV_COBALT_UA: string = 'Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version';
export const TV_SAMSUNG_UA: string =
  'Mozilla/5.0 (SMART-TV; Linux; Tizen 2.4.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/2.4.0 TV Safari/538.1';
export const TV_CLIENT_VERSION: string = '5.20260707';

export const VISIONOS_UA: string =
  'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15';
export const VISIONOS_CLIENT_VERSION: string = '1.02';

export const IOS_UA: string = 'com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)';
export const IOS_CLIENT_VERSION: string = '21.26.4';

export const ANDROID_UA: string = 'com.google.android.youtube/20.10.38 (Linux; U; Android 14) gzip';
export const ANDROID_CLIENT_VERSION: string = '20.10.38';

export const ANDROID_VR_UA: string =
  'com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip';
export const ANDROID_VR_CLIENT_VERSION: string = '1.65.10';

export const VIDEO_FIRST_CHUNK_BYTES: number = 512 * 1024;
export const VIDEO_STREAM_CHUNK_BYTES: number = 2 * 1024 * 1024;
export const AUDIO_FIRST_CHUNK_BYTES: number = 256 * 1024;
export const AUDIO_STREAM_CHUNK_BYTES: number = 512 * 1024;
export const SMALL_STREAM_THRESHOLD_BYTES: number = 16 * 1024 * 1024;

export const LATE_CUTOFF_MIN_DURATION_SEC: number = 70;
export const LATE_CUTOFF_TARGET_SEC: number = 95;

// HarmonyOS audio.DeviceType numeric values (from @kit.AudioKit)
export const AUDIO_DEVICE_SPEAKER: number = 2;
export const AUDIO_DEVICE_WIRED_HEADSET: number = 3;
export const AUDIO_DEVICE_WIRED_HEADPHONES: number = 4;
export const AUDIO_DEVICE_BLUETOOTH_SCO: number = 7;
export const AUDIO_DEVICE_BLUETOOTH_A2DP: number = 8;
export const AUDIO_DEVICE_USB_HEADSET: number = 22;
export const AUDIO_DEVICE_NEARLINK: number = 31;

// Negative mpv audio-delay advances audio (= delays video) to compensate for wireless output latency
// that libmpv's ao_ohaudio backend (~40ms hardcoded base) does not report via OH_AudioRenderer timestamps.
export const BLUETOOTH_A2DP_AUTO_DELAY_MS: number = -160;
export const BLUETOOTH_SCO_AUTO_DELAY_MS: number = -100;
export const NEARLINK_AUTO_DELAY_MS: number = -35;
export const MIN_MANUAL_AUDIO_DELAY_MS: number = -500;
export const MAX_MANUAL_AUDIO_DELAY_MS: number = 500;
export const MIN_EFFECTIVE_AUDIO_DELAY_MS: number = -1000;
export const MAX_EFFECTIVE_AUDIO_DELAY_MS: number = 1000;

export interface LocalSolverClientDef {
  key: string;
  name: string;
  clientId: string;
  clientVersion: string;
  userAgent: string;
  useCookie: boolean;
  sendWebOrigin: boolean;
  useSts: boolean;
  needsEjs: boolean;
  playerVariant: string; // 'tv' | 'tcl' | ''
  cooldownOnLate403: boolean;
  deviceMake: string;
  deviceModel: string;
  osName: string;
  osVersion: string;
  androidSdkVersion: number;
  resolvedBy: string;
}

export interface ParsedVttCueBlock {
  startMs: number;
  endMs: number;
  text: string;
}

export interface CommentSurfaceActions {
  likeAction: string;
  unlikeAction: string;
  dislikeAction: string;
  undislikeAction: string;
  replyParams: string;
}

export interface CommentMessageRun {
  text: string;
  image: string;
}

interface CommentAttachmentSpan {
  startIndex: number;
  endIndex: number;
  url: string;
  label: string;
}

export interface EmojiTranslatePayload {
  templateText: string;
  imageRuns: CommentMessageRun[];
}

type RawMap = Record<string, Object | null | undefined>;

function asRawMap(v: Object | null | undefined): RawMap | undefined {
  if (v && typeof v === 'object' && !Array.isArray(v)) {
    return v as RawMap;
  }
  return undefined;
}

function asRawStr(v: Object | null | undefined): string {
  return typeof v === 'string' ? v : '';
}

function digRaw(root: Object | null | undefined, path: string[]): Object | null | undefined {
  let cur: Object | null | undefined = root;
  for (let i = 0; i < path.length; i++) {
    const o = asRawMap(cur);
    if (!o) return undefined;
    cur = o[path[i]];
  }
  return cur;
}

/**
 * Exact 2026 yt-dlp / Cloud `fastTvSolver.mjs` client priority cascade:
 * 1. TV_DOWNGRADED (authed TVHTML5 + tcl player EJS — works for Premium & non-Premium without PO Token)
 * 2. VISIONOS 1.02 (cookieless ~120ms, no EJS, no PO Token, 0..100% HTTP 206)
 * 3. TV_SAMSUNG (Tizen TVHTML5 + tv player EJS — works authed or cookieless, no PO Token)
 * 4. WEB_CREATOR (authed Premium & Live; non-Premium late-403 auto-detected & cooled down)
 * 5. IOS 21.26.4 (cookieless — accepted for short/live or if late-byte probe passes)
 * 6. ANDROID_VR (cookieless last-resort native fallback)
 */
export function buildLocalSolverClients(signedIn: boolean): LocalSolverClientDef[] {
  const out: LocalSolverClientDef[] = [];
  if (signedIn) {
    out.push({
      key: 'TV_DOWNGRADED',
      name: 'TVHTML5',
      clientId: '7',
      clientVersion: TV_CLIENT_VERSION,
      userAgent: TV_COBALT_UA,
      useCookie: true,
      sendWebOrigin: false,
      useSts: true,
      needsEjs: true,
      playerVariant: 'tcl',
      cooldownOnLate403: false,
      deviceMake: '',
      deviceModel: '',
      osName: '',
      osVersion: '',
      androidSdkVersion: 0,
      resolvedBy: 'local-innertube-tv-downgraded-ejs'
    });
  }

  out.push({
    key: 'VISIONOS',
    name: 'VISIONOS',
    clientId: '101',
    clientVersion: VISIONOS_CLIENT_VERSION,
    userAgent: VISIONOS_UA,
    useCookie: false,
    sendWebOrigin: false,
    useSts: false,
    needsEjs: false,
    playerVariant: '',
    cooldownOnLate403: false,
    deviceMake: 'Apple',
    deviceModel: 'RealityDevice17,1',
    osName: 'visionOS',
    osVersion: '26.5.23O471',
    androidSdkVersion: 0,
    resolvedBy: 'local-innertube-visionos-102'
  });

  out.push({
    key: 'TV_SAMSUNG',
    name: 'TVHTML5',
    clientId: '7',
    clientVersion: TV_CLIENT_VERSION,
    userAgent: TV_SAMSUNG_UA,
    useCookie: signedIn,
    sendWebOrigin: false,
    useSts: true,
    needsEjs: true,
    playerVariant: 'tv',
    cooldownOnLate403: false,
    deviceMake: 'Samsung',
    deviceModel: 'UKS9800',
    osName: 'Tizen',
    osVersion: '2.4.0',
    androidSdkVersion: 0,
    resolvedBy: 'local-innertube-tv-samsung-ejs'
  });

  if (signedIn) {
    out.push({
      key: 'WEB_CREATOR',
      name: 'WEB_CREATOR',
      clientId: '62',
      clientVersion: WEB_CREATOR_VERSION,
      userAgent: WEB_UA,
      useCookie: true,
      sendWebOrigin: true,
      useSts: true,
      needsEjs: true,
      playerVariant: 'tv',
      cooldownOnLate403: true,
      deviceMake: '',
      deviceModel: '',
      osName: '',
      osVersion: '',
      androidSdkVersion: 0,
      resolvedBy: 'local-innertube-web-creator-ejs'
    });
  }

  out.push({
    key: 'IOS',
    name: 'IOS',
    clientId: '5',
    clientVersion: IOS_CLIENT_VERSION,
    userAgent: IOS_UA,
    useCookie: false,
    sendWebOrigin: false,
    useSts: false,
    needsEjs: false,
    playerVariant: '',
    cooldownOnLate403: false,
    deviceMake: 'Apple',
    deviceModel: 'iPhone16,2',
    osName: 'iPhone',
    osVersion: '18.3.2.22D82',
    androidSdkVersion: 0,
    resolvedBy: 'local-innertube-ios'
  });

  out.push({
    key: 'ANDROID_VR',
    name: 'ANDROID_VR',
    clientId: '28',
    clientVersion: ANDROID_VR_CLIENT_VERSION,
    userAgent: ANDROID_VR_UA,
    useCookie: false,
    sendWebOrigin: false,
    useSts: false,
    needsEjs: false,
    playerVariant: '',
    cooldownOnLate403: false,
    deviceMake: 'Oculus',
    deviceModel: 'Quest 3',
    osName: 'Android',
    osVersion: '12L',
    androidSdkVersion: 32,
    resolvedBy: 'local-innertube-android-vr'
  });

  if (signedIn) {
    out.push({
      key: 'WEB_SAFARI',
      name: 'WEB',
      clientId: '1',
      clientVersion: WEB_CLIENT_VERSION,
      userAgent: VISIONOS_UA,
      useCookie: true,
      sendWebOrigin: true,
      useSts: true,
      needsEjs: true,
      playerVariant: 'tv',
      cooldownOnLate403: true,
      deviceMake: '',
      deviceModel: '',
      osName: '',
      osVersion: '',
      androidSdkVersion: 0,
      resolvedBy: 'local-innertube-web-safari-ejs'
    });
  }

  return out;
}

export function isLiveHlsPlaylistUrl(rawUrl: string): boolean {
  const low = (rawUrl || '').toLowerCase();
  return low.includes('.m3u8') ||
    low.includes('/hls_playlist/') ||
    low.includes('/hls_variant/') ||
    low.includes('/playlist/index.m3u8');
}

export function isHlsMediaContentType(rawType: string): boolean {
  const low = (rawType || '').toLowerCase();
  return low.includes('mpegurl') || low.includes('x-mpegurl');
}

export function parseClenFromUrl(rawUrl: string): number {
  if (!rawUrl) return 0;
  const m = /[?&]clen=(\d+)/i.exec(rawUrl);
  if (!m || !m[1]) return 0;
  const n = Number(m[1]);
  return Number.isFinite(n) && n > 0 ? Math.floor(n) : 0;
}

/**
 * Computes a single byte offset past YouTube's ~60-65s GVS PO-Token cutoff
 * (exact match to `bridge/src/fastTvSolver.mjs#computeLateProbeByte`).
 */
export function computeLateProbeByte(clen: number, durationSec: number): number {
  if (!Number.isFinite(clen) || clen <= 65536) return -1;
  const minRatioByte = Math.floor(clen * 0.65);
  let target = minRatioByte;
  if (Number.isFinite(durationSec) && durationSec >= LATE_CUTOFF_MIN_DURATION_SEC) {
    const bps = clen / durationSec;
    const at95s = Math.floor(bps * Math.min(LATE_CUTOFF_TARGET_SEC, durationSec * 0.85));
    target = Math.max(at95s, minRatioByte);
  }
  return Math.max(65536, Math.min(clen - 1, target));
}

/**
 * Adaptive VOD chunk sizing matching `bridge/src/mediaProxy.mjs#selectChunkSize`:
 * smaller chunks for audio/small tracks to avoid multi-minute idle upstream stalls.
 */
export function selectLocalChunkSize(
  targetUrl: string,
  mimeType: string,
  totalSize: number,
  isFirstChunk: boolean
): number {
  const lowUrl = (targetUrl || '').toLowerCase();
  const lowMime = (mimeType || '').toLowerCase();
  const isAudioHint = lowMime.startsWith('audio/') ||
    lowUrl.includes('mime=audio') ||
    lowUrl.includes('mime%3daudio');
  const isSmallStream = isAudioHint || (totalSize > 0 && totalSize <= SMALL_STREAM_THRESHOLD_BYTES);
  if (isSmallStream) {
    return isFirstChunk ? AUDIO_FIRST_CHUNK_BYTES : AUDIO_STREAM_CHUNK_BYTES;
  }
  return isFirstChunk ? VIDEO_FIRST_CHUNK_BYTES : VIDEO_STREAM_CHUNK_BYTES;
}

/**
 * Matches `bridge/src/mediaProxy.mjs#buildUpstreamHeaders` so native Apple/TV/Android streams
 * NEVER receive Web Cookie/Origin/Referer headers (which trigger Google HTTP 403).
 */
function hasYouTubeClientTag(rawUrl: string, clientName: string): boolean {
  const u = rawUrl || '';
  return new RegExp('(?:[/?&]|%2[fF]|%3[fF]|%26)c(?:=|/|%3[dD]|%2[fF])' + clientName + '(?=[/?&#]|%2[fF]|%3[fF]|%26|$)', 'i').test(u);
}

export function buildUpstreamMediaHeaders(
  targetUrl: string,
  fallbackUserAgent: string,
  cookieHeader: string,
  sendWebOrigin: boolean,
  rangeValue: string = ''
): Record<string, string> {
  const headers: Record<string, string> = {};
  const u = targetUrl || '';
  const isVisionOs = hasYouTubeClientTag(u, 'VISIONOS');
  const isIos = hasYouTubeClientTag(u, 'IOS');
  const isTv = hasYouTubeClientTag(u, 'TVHTML5');
  const isAndroidVr = hasYouTubeClientTag(u, 'ANDROID_VR');

  headers['Accept'] = '*/*';
  headers['Accept-Encoding'] = 'identity';

  if (isVisionOs) {
    headers['User-Agent'] = VISIONOS_UA;
  } else if (isIos) {
    headers['User-Agent'] = IOS_UA;
  } else if (isAndroidVr) {
    headers['User-Agent'] = ANDROID_VR_UA;
  } else if (isTv) {
    headers['User-Agent'] = fallbackUserAgent || TV_COBALT_UA;
  } else {
    headers['User-Agent'] = fallbackUserAgent || WEB_UA;
    if (sendWebOrigin) {
      headers['Origin'] = YT_ORIGIN;
      headers['Referer'] = YT_ORIGIN + '/';
      if (cookieHeader && u.includes('googlevideo.com')) {
        headers['Cookie'] = cookieHeader;
      }
    }
  }

  if (rangeValue) {
    headers['Range'] = rangeValue;
  }
  return headers;
}

/**
 * Prefers original default audio track (not auto-dubbed), then stereo AAC-LC (mp4a.40.*) over
 * multi-channel ec-3/ac-3 for reliable HarmonyOS ao_ohaudio output, then highest bitrate.
 * Matches `bridge/src/fastTvSolver.mjs`.
 */
export function scoreAudioCandidate(
  audioIsDefault: boolean,
  hasAudioTrackMeta: boolean,
  mimeType: string,
  acodec: string,
  bitrate: number
): number {
  const defaultTier = audioIsDefault ? 2 : (hasAudioTrackMeta ? 0 : 1);
  const lowMime = (mimeType || '').toLowerCase();
  const lowCodec = (acodec || '').toLowerCase();
  const isSurroundDolby = lowMime.includes('ec-3') || lowMime.includes('ac-3') || lowMime.includes('eac3') ||
    lowCodec.includes('ec-3') || lowCodec.includes('ac-3') || lowCodec.includes('eac3');
  const isAac = !isSurroundDolby &&
    (lowCodec.includes('mp4a.40.') || lowMime.includes('mp4a.40.') || lowMime.startsWith('audio/mp4') || lowCodec.includes('mp4a'));
  const codecTier = isSurroundDolby ? 0 : (isAac ? 2 : 1);
  const safeBitrate = Math.max(0, Math.min(999999, Math.floor(bitrate || 0)));
  return defaultTier * 10000000 + codecTier * 1000000 + safeBitrate;
}

/**
 * Prefers H.264/AVC first (universal HW + lightest SW decode), then VP9 (much lighter than AV1 in
 * HarmonyOS software decoding when hardware decoding is OFF), then AV1 last unless explicitly preferred.
 */
export function scoreVideoCandidate(
  mimeType: string,
  vcodec: string,
  fps: number,
  bitrate: number,
  preferAv1: boolean = false
): number {
  const lowMime = (mimeType || '').toLowerCase();
  const lowCodec = (vcodec || '').toLowerCase();
  const isAvc = lowMime.includes('avc1') || lowCodec.includes('avc1') || lowCodec.includes('h264');
  const isVp9 = lowMime.includes('vp9') || lowMime.includes('vp09') || lowCodec.includes('vp9') || lowCodec.includes('vp09');
  const isAv1 = lowMime.includes('av01') || lowCodec.includes('av01') || lowCodec.includes('av1');
  const isMp4 = lowMime.startsWith('video/mp4');
  let codecTier = isMp4 ? 5000 : 0;
  if (isAvc) {
    codecTier = 30000;
  } else if (isVp9) {
    codecTier = 20000;
  } else if (isAv1) {
    codecTier = preferAv1 ? 25000 : 10000;
  }
  return codecTier + (fps || 30) * 10 + (bitrate || 0) / 10000;
}

/**
 * Extracts YouTube's 8-hex player hash from `/iframe_api` or `/tv` HTML,
 * supporting both raw `/s/player/<id>/` and JSON-escaped `\/s\/player\/<id>\/`.
 */
export function extractYouTubePlayerId(rawText: string): string {
  const txt = rawText || '';
  const m = /\\?\/s\\?\/player\\?\/([0-9a-f]{8})\\?\//i.exec(txt) ??
    /([0-9a-f]{8})\\?\/www-widgetapi/i.exec(txt);
  return m && m[1] ? m[1].toLowerCase() : '';
}

export function audioRouteKindFromDeviceType(deviceType: number): string {
  if (deviceType === AUDIO_DEVICE_BLUETOOTH_A2DP) return 'bt_a2dp';
  if (deviceType === AUDIO_DEVICE_BLUETOOTH_SCO) return 'bt_sco';
  if (deviceType === AUDIO_DEVICE_NEARLINK) return 'nearlink';
  if (deviceType === AUDIO_DEVICE_WIRED_HEADSET || deviceType === AUDIO_DEVICE_WIRED_HEADPHONES ||
    deviceType === AUDIO_DEVICE_USB_HEADSET) {
    return 'wired';
  }
  return 'speaker';
}

export function computeAutoAudioDelayMs(deviceType: number, bluetoothAutoSync: boolean): number {
  if (!bluetoothAutoSync) {
    return 0;
  }
  if (deviceType === AUDIO_DEVICE_BLUETOOTH_A2DP) {
    return BLUETOOTH_A2DP_AUTO_DELAY_MS;
  }
  if (deviceType === AUDIO_DEVICE_BLUETOOTH_SCO) {
    return BLUETOOTH_SCO_AUTO_DELAY_MS;
  }
  if (deviceType === AUDIO_DEVICE_NEARLINK) {
    return NEARLINK_AUTO_DELAY_MS;
  }
  return 0;
}

export function clampManualAudioDelayMs(rawMs: number): number {
  if (!Number.isFinite(rawMs)) {
    return 0;
  }
  const snapped = Math.round(rawMs / 5) * 5;
  return Math.max(MIN_MANUAL_AUDIO_DELAY_MS, Math.min(MAX_MANUAL_AUDIO_DELAY_MS, snapped));
}

export function computeEffectiveAudioDelayMs(
  deviceType: number,
  bluetoothAutoSync: boolean,
  manualDelayMs: number
): number {
  const autoMs = computeAutoAudioDelayMs(deviceType, bluetoothAutoSync);
  const manualMs = clampManualAudioDelayMs(manualDelayMs);
  return Math.max(MIN_EFFECTIVE_AUDIO_DELAY_MS, Math.min(MAX_EFFECTIVE_AUDIO_DELAY_MS, autoMs + manualMs));
}

export function isAllChipLabel(label: string): boolean {
  const low = (label || '').trim().toLowerCase();
  return low === 'all' || low === '全部' || low === 'すべて' || low === '전체' ||
    low === 'alle' || low === 'todo' || low === 'todos' || low === 'tous' ||
    low === 'tutti' || low === 'alles' || low === 'wszystkie' || low === 'tudo' ||
    low === 'все' || low === 'tümü' || low === 'الكل';
}

/**
 * Matches `bridge/src/youtubeEngine.mjs#_cleanHomeLabels`:
 * strips only Custom Feed chips and ensures All / 全部 stays first.
 */
export function cleanHomeLabels(rawLabels: string[]): string[] {
  const filtered: string[] = [];
  for (let i = 0; i < rawLabels.length; i++) {
    const s = (rawLabels[i] || '').trim();
    if (!s) continue;
    if (/custom\s*feed|自定义信息流|自訂動態消息/i.test(s)) continue;
    if (!filtered.includes(s)) {
      filtered.push(s);
    }
  }
  let allIdx = -1;
  for (let i = 0; i < filtered.length; i++) {
    if (isAllChipLabel(filtered[i])) {
      allIdx = i;
      break;
    }
  }
  if (allIdx > 0) {
    const allItem = filtered[allIdx];
    filtered.splice(allIdx, 1);
    filtered.unshift(allItem);
  }
  return filtered;
}

export function isAllowedTimedTextUrl(rawUrl: string): boolean {
  const u = (rawUrl || '').trim();
  if (!u.startsWith('https://')) return false;
  const slash = u.indexOf('/', 8);
  if (slash <= 8) return false;
  const host = u.slice(8, slash).split(':')[0].toLowerCase();
  const pathPart = u.slice(slash).split('?')[0].toLowerCase();
  return (host === 'youtube.com' || host.endsWith('.youtube.com')) && pathPart.includes('/timedtext');
}

export function parseVttTimestampMs(raw: string): number {
  const clean = (raw || '').trim().replace(',', '.');
  const parts = clean.split(':');
  if (parts.length < 2 || parts.length > 3) return -1;
  const sec = Number(parts[parts.length - 1]);
  const min = Number(parts[parts.length - 2]);
  const hr = parts.length === 3 ? Number(parts[0]) : 0;
  if (!Number.isFinite(sec) || !Number.isFinite(min) || !Number.isFinite(hr)) return -1;
  return Math.round(((hr * 3600) + (min * 60) + sec) * 1000);
}

export function parseVttCueBlocks(vttText: string): ParsedVttCueBlock[] {
  const blocks = (vttText || '').replace(/\r/g, '').split(/\n\n+/);
  const cues: ParsedVttCueBlock[] = [];
  for (let i = 0; i < blocks.length; i++) {
    const lines = blocks[i].split('\n').map((l: string): string => l.trim()).filter((l: string): boolean => l.length > 0);
    if (lines.length < 2) continue;
    let timeLineIdx = -1;
    for (let j = 0; j < lines.length; j++) {
      if (lines[j].includes('-->')) {
        timeLineIdx = j;
        break;
      }
    }
    if (timeLineIdx < 0) continue;
    const segs = lines[timeLineIdx].split('-->');
    if (segs.length < 2) continue;
    const startMs = parseVttTimestampMs(segs[0].trim());
    const endToken = segs[1].trim().split(/\s+/)[0];
    const endMs = parseVttTimestampMs(endToken);
    if (startMs < 0) continue;
    const text = lines.slice(timeLineIdx + 1).join('\n').replace(/<[^>]+>/g, '').trim();
    if (!text) continue;
    cues.push({
      startMs,
      endMs: endMs > startMs ? endMs : startMs + 2500,
      text
    });
  }
  return cues;
}

/**
 * Extracts modern YouTube comment action tokens (`like`/`unlike`/`dislike`/`undislike`/`replyParams`)
 * primarily from `engagementToolbarSurfaceEntityPayload` (the real 2025/2026 YouTube location,
 * matching `bridge/src/youtubeEngine.mjs` L667-672), with fallback to `commentEntityPayload.toolbar`.
 */
export function extractCommentToolbarActions(
  toolbarSurface: Object | null | undefined,
  commentEntityPayload: Object | null | undefined
): CommentSurfaceActions {
  const likeAction =
    asRawStr(digRaw(toolbarSurface, ['likeCommand', 'innertubeCommand', 'performCommentActionEndpoint', 'action'])) ||
    asRawStr(digRaw(commentEntityPayload, ['toolbar', 'likeActiveCommand', 'performCommentActionEndpoint', 'action']));
  const unlikeAction =
    asRawStr(digRaw(toolbarSurface, ['unlikeCommand', 'innertubeCommand', 'performCommentActionEndpoint', 'action'])) ||
    asRawStr(digRaw(commentEntityPayload, ['toolbar', 'likeInactiveCommand', 'performCommentActionEndpoint', 'action']));
  const dislikeAction =
    asRawStr(digRaw(toolbarSurface, ['dislikeCommand', 'innertubeCommand', 'performCommentActionEndpoint', 'action'])) ||
    asRawStr(digRaw(commentEntityPayload, ['toolbar', 'dislikeActiveCommand', 'performCommentActionEndpoint', 'action']));
  const undislikeAction =
    asRawStr(digRaw(toolbarSurface, ['undislikeCommand', 'innertubeCommand', 'performCommentActionEndpoint', 'action'])) ||
    asRawStr(digRaw(commentEntityPayload, ['toolbar', 'dislikeInactiveCommand', 'performCommentActionEndpoint', 'action']));
  const replyParams =
    asRawStr(digRaw(toolbarSurface, ['replyCommand', 'innertubeCommand', 'createCommentReplyDialogEndpoint', 'dialog', 'commentReplyDialogRenderer', 'replyButton', 'buttonRenderer', 'serviceEndpoint', 'createCommentReplyEndpoint', 'createReplyParams'])) ||
    asRawStr(digRaw(commentEntityPayload, ['toolbar', 'replyCommand', 'createCommentReplyDialogEndpoint', 'dialog', 'commentReplyDialogRenderer', 'replyButton', 'buttonRenderer', 'serviceEndpoint', 'createCommentReplyEndpoint', 'createReplyParams']));

  return {
    likeAction,
    unlikeAction,
    dislikeAction,
    undislikeAction,
    replyParams
  };
}

const YT3_CUSTOM_EMOJI_IDS: Record<string, string> = {
  ':face-turquoise-covering-eyes:': 'H2HNPRO8f4SjMmPNh5fl10okSETW7dLTZtuE4jh9D6pSmaUiLfoZJ2oiY-qWU3Owfm1IsXg',
  ':octopus-red-waving:': 'L9Wo5tLT_lRQX36iZO_fJqLJR4U74J77tJ6Dg-QmPmSC_zhVQ-NodMRc9T0ozwvRXRaT43o',
  ':volcano-green-lava-orange:': '_IWOdMxapt6IBY5Cb6LFVkA3J77dGQ7P2fuvYYv1-ahigpVfBvkubOuGLSCyFJ7jvis-X8I',
  ':stopwatch-blue-hand-timer:': 'DCvefDAiskRfACgolTlvV1kMfiZVcG50UrmpnRrg3k0udFWG2Uo9zFMaJrJMSJYwcx6fMgk',
  ':face-purple-sweating:': 'tRnrCQtEKlTM9YLPo0vaxq9mDvlT0mhDld2KI7e_nDRbhta3ULKSoPVHZ1-bNlzQRANmH90',
  ':pillow-turquoise-hot-chocolate:': 'cAR4cehRxbn6dPbxKIb-7ShDdWnMxbaBqy2CXzBW4aRL3IqXs3rxG0UdS7IU71OEU7LSd20q',
  ':trophy-yellow-smiling:': '7tf3A_D48gBg9g2N0Rm6HWs2aqzshHU4CuVubTXVxh1BP7YDBRC6pLBoC-ibvr-zCl_Lgg',
  ':socialdist:': 'igBNi55-TACUi1xQkqMAor-IEXmt8He56K7pDTG5XoTsbM-rVswNzUfC5iwnfrpunWihrg',
  ':face-orange-frowning:': 'Ar8jaEIxzfiyYmB7ejDOHba2kUMdR37MHn_R39mtxqO5CD4aYGvjDFL22DW_Cka6LKzhGDk',
  ':face-purple-smiling-fangs:': 'k1vqi6xoHakGUfa0XuZYWHOv035807ARP-ZLwFmA-_NxENJMxsisb-kUgkSr96fj5baBOZE',
  ':face-red-smiling-live:': '14Pb--7rVcqnHvM7UlrYnV9Rm4J-uojX1B1kiXYvv1my-eyu77pIoPR5sH28-eNIFyLaQHs',
  ':person-purple-stage-event:': 'YeVVscOyRcDJAhKo2bMwMz_B6127_7lojqafTZECTR9NSEunYO5zEi7R7RqxBD7LYLxfNnXe',
  ':buffering:': '5gfMEfdqO9CiLwhN9Mq7VI6--T2QFp8AXNNy5Fo7btfY6fRKkThWq35SCZ6SPMVCjg-sUA',
  ':chillwdog:': 'Ir9mDxzUi0mbqyYdJ3N9Lq7bN5Xdt0Q7fEYFngN3GYAcJT_tccH1as1PKmInnpt2cbWOam4',
  ':hydrate:': 'tpgZgmhX8snKniye36mnrDVfTnlc44EK92EPeZ0m9M2EPizn1vKEGJzNYdp7KQy6iNZlYDc1',
  ':baseball-white-cap-out:': '8DaGaXfaBN0c-ZsZ-1WqPJ6H9TsJOlUUQQEoXvmdROphZE9vdRtN0867Gb2YZcm2x38E9Q',
  ':face-blue-covering-eyes:': 'kj3IgbbR6u-mifDkBNWVcdOXC-ut-tiFbDpBMGVeW79c2c54n5vI-HNYCOC6XZ9Bzgupc10',
  ':sanitizer:': 'EJ_8vc4Gl-WxCWBurHwwWROAHrPzxgePodoNfkRY1U_I8L1O2zlqf7-wfUtTeyzq2qHNnocZ',
  ':face-orange-raised-eyebrow:': 'JbCfmOgYI-mO17LPw8e_ycqbBGESL8AVP6i7ZsBOVLd3PEpgrfEuJ9rEGpP_unDcqgWSCg',
  ':card-red-penalty:': 'uRDUMIeAHnNsaIaShtRkQ6hO0vycbNH_BQT7i3PWetFJb09q88RTjxwzToBy9Cez20D7hA',
  ':yougotthis:': 's3uOe4lUx3iPIt1h901SlMp_sKCTp3oOVj1JV8izBw_vDVLxFqk5dq-3NX-nK_gnUwVEXld3',
  ':hand-pink-waving:': 'KOxdr_z3A5h1Gb7kqnxqOCnbZrBmxI2B_tRQ453BhTWUhYAlpg5ZP8IKEBkcvRoY8grY91Q',
  ':hand-orange-covering-eyes:': 'y8ppa6GcJoRUdw7GwmjDmTAnSkeIkUptZMVQuFmFaTlF_CVIL7YP7hH7hd0TJbd8p9w67IM',
  ':virtualhug:': 'U1TjOZlqtS58NGqQhE8VWDptPSrmJNkrbVRp_8jI4f84QqIGflq2Ibu7YmuOg5MmVYnpevc',
  ':glasses-purple-yellow-diamond:': 'EnDBiuksboKsLkxp_CqMWlTcZtlL77QBkbjz_rLedMSDzrHmy_6k44YWFy2rk4I0LG6K2KI',
  ':text-green-game-over:': 'cr36FHhSiMAJUSpO9XzjbOgxhtrdJNTVJUlMJeOOfLOFzKleAKT2SEkZwbqihBqfTXYCIg',
  ':face-purple-smiling-tears:': 'MJV1k3J5s0hcUfuo78Y6MKi-apDY5NVDjO9Q7hL8fU4i0cIBgU-cU4rq4sHessJuvuGpDOjJ',
  ':popcorn-yellow-striped-smile:': 'TW_GktV5uVYviPDtkCRCKRDrGlUc3sJ5OHO81uqdMaaHrIQ5-sXXwJfDI3FKPyv4xtGpOlg',
  ':face-blue-spam-shape:': 'hpwvR5UgJtf0bGkUf8Rn-jTlD6DYZ8FPOFY7rhZZL-JHj_7OPDr7XUOesilRPxlf-aW42Zg',
  ':body-blue-raised-arms:': '2Jds3I9UKOfgjid97b_nlDU4X2t5MgjTof8yseCp7M-6ZhOhRkPGSPfYwmE9HjCibsfA1Uzo',
  ':face-purple-wide-eyes:': '5RDrtjmzRQKuVYE_FKPUHiGh7TNtX5eSNe6XzcSytMsHirXYKunxpyAsVacTFMg0jmUGhQ',
  ':face-fuchsia-flower-shape:': 'o9kq4LQ0fE_x8yxj29ZeLFZiUFpHpL_k2OivHbjZbttzgQytU49Y8-VRhkOP18jgH1dQNSVz',
  ':person-blue-eating-spaghetti:': 'AXZ8POmCHoxXuBaRxX6-xlT5M-nJZmO1AeUNo0t4o7xxT2Da2oGy347sHpMM8shtUs7Xxh0',
  ':face-turquoise-music-note:': '-K6oRITFKVU8V4FedrqXGkV_vTqUufVCQpBpyLK6w3chF4AS1kzT0JVfJxhtlfIAw5jrNco',
  ':whistle-red-blow:': 'DBu1ZfPJTnX9S1RyKKdBY-X_CEmj7eF6Uzl71j5jVBz5y4k9JcKnoiFtImAbeu4u8M2X8tU',
  ':dothefive:': '-nM0DOd49969h3GNcl705Ti1fIf1ZG_E3JxcOUVV-qPfCW6jY8xZ98caNLHkVSGRTSEb7Y9y',
  ':takeout:': 'FizHI5IYMoNql9XeP7TV3E0ffOaNKTUSXbjtJe90e1OUODJfZbWU37VqBbTh-vpyFHlFIS0',
  ':text-yellow-goal:': 'tnHp8rHjXecGbGrWNcs7xss_aVReaYE6H-QWRCXYg_aaYszHXnbP_pVADnibUiimspLvgX0L',
  ':person-turquoise-wizard-wand:': 'OiZeNvmELg2PQKbT5UCS0xbmsGbqRBSbaRVSsKnRS9gvJPw7AzPp-3ysVffHFbSMqlWKeQ',
  ':videocall:': 'k5v_oxUzRWmTOXP0V6WJver6xdS1lyHMPcMTfxn23Md6rmixoR5RZUusFbZi1uZwjF__pv4',
  ':face-green-smiling:': 'G061SAfXg2bmG1ZXbJsJzQJpN8qEf_W3f5cb5nwzBYIV58IpPf6H90lElDl85iti3HgoL3o',
  ':chillwcat:': 'y03dFcPc1B7CO20zgQYzhcRPka5Bhs6iSg57MaxJdhaLidFvvXBLf_i4_SHG7zJ_2VpBMNs',
  ':hourglass-purple-sand-orange:': 'MFDLjasPt5cuSM_tK5Fnjaz_k08lKHdX_Mf7JkI6awaHriC3rGL7J_wHxyG6PPhJ8CJ6vsQ',
  ':face-purple-open-box:': '7lJM2sLrozPtNLagPTcN0xlcStWpAuZEmO2f4Ej5kYgSp3woGdq3tWFrTH30S3mD2PyjlQ',
  ':medal-yellow-first-red:': 'EEHiiIalCBKuWDPtNOjjvmEZ-KRkf5dlgmhe5rbLn8aZQl-pNz_paq5UjxNhCrI019TWOQ',
  ':finger-red-number-one:': 'Hbk0wxBzPTBCDvD_y4qdcHL5_uu7SeOnaT2B7gl9GLB4u8Ecm9OaXCGSMMUBFeNGl5Q3fHJ2',
  ':eyes-pink-heart-shape:': '5vzlCQfQQdzsG7nlQzD8eNjtyLlnATwFwGvrMpC8dgLcosNhWLXu8NN9qIS3HZjJYd872dM',
  ':goat-turquoise-white-horns:': 'jMnX4lu5GnjBRgiPtX5FwFmEyKTlWFrr5voz-Auko35oP0t3-zhPxR3PQMYa-7KhDeDtrv4',
  ':rocket-red-countdown-liftoff:': 'lQZFYAeWe5-SJ_fz6dCAFYz1MjBnEek8DvioGxhlj395UFTSSHqYAmfhJN2i0rz3fDD5DQ',
  ':person-blue-wheelchair-race:': 'ZepxPGk5TwzrKAP9LUkzmKmEkbaF5OttNyybwok6mJENw3p0lxDXkD1X2_rAwGcUM0L-D04',
  ':stayhome:': '_1FGHypiub51kuTiNBX1a0H3NyFih3TnHX7bHU06j_ajTzT0OQfMLl9RI1SiQoxtgA2Grg',
  ':face-purple-rain-drops:': 'woHW5Jl2RD0qxijnl_4vx4ZhP0Zp65D4Ve1DM_HrwJW-Kh6bQZoRjesGnEwjde8F4LynrQ',
  ':yt:': 'IkpeJf1g9Lq0WNjvSa4XFq4LVNZ9IP5FKW8yywXb12djo1OGdJtziejNASITyq4L0itkMNw',
  ':washhands:': 'qXUeUW0KpKBc9Z3AqUqr_0B7HbW1unAv4qmt7-LJGUK_gsFBIaHISWJNt4n3yvmAnQNZHE-u',
  ':face-turquoise-speaker-shape:': 'WTFFqm70DuMxSC6ezQ5Zs45GaWD85Xwrd9Sullxt54vErPUKb_o0NJQ4kna5m7rvjbRMgr3A',
  ':elbowbump:': '2ou58X5XuhTrxjtIM2wew1f-HKRhN_T5SILQgHE-WD9dySzzJdGwL4R1gpKiJXcbtq6sjQ',
  ':body-turquoise-yoga-pose:': 'GW3otW7CmWpuayb7Ddo0ux5c-OvmPZ2K3vaytJi8bHFjcn-ulT8vcHMNcqVqMp1j2lit2Vw',
  ':hand-green-crystal-ball:': 'qZfJrWDEmR03FIak7PMNRNpMjNsCnOzD9PqK8mOpAp4Kacn_uXRNJNb99tE_1uyEbvgJReF2',
  ':person-turquoise-writing-headphones:': 'DC4KrwzNkVxLZa2_KbKyjZTUyB9oIvH5JuEWAshsMv9Ctz4lEUVK0yX5PaMsTK3gGS-r9w',
  ':shelterin:': 'gjC5x98J4BoVSEPfFJaoLtc4tSBGSEdIlfL2FV4iJG9uGNykDP9oJC_QxAuBTJy6dakPxVeC',
  ':eyes-purple-crying:': 'FrYgdeZPpvXs-6Mp305ZiimWJ0wV5bcVZctaUy80mnIdwe-P8HRGYAm0OyBtVx8EB9_Dxkc',
  ':learning:': 'ZuBuz8GAQ6IEcQc7CoJL8IEBTYbXEvzhBeqy1AiytmhuAT0VHjpXEjd-A5GfR4zDin1L53Q',
  ':clock-turquoise-looking-up:': 'tDnDkDZykkJTrsWEJPlRF30rmbek2wcDcAIymruOvSLTsUFIZHoAiYTRe9OtO-80lDfFGvo',
  ':face-blue-three-eyes:': 'nSQHitVplLe5uZC404dyAwv1f58S3PN-U_799fvFzq-6b3bv-MwENO-Zs1qQI4oEXCbOJg',
  ':planet-orange-purple-ring:': 'xkaLigm3P4_1g4X1JOtkymcC7snuJu_C5YwIFAyQlAXK093X0IUjaSTinMTLKeRZ6280jXg',
  ':face-fuchsia-poop-shape:': '_xlyzvSimqMzhdhODyqUBLXIGA6F_d5en2bq-AIfc6fc3M7tw2jucuXRIo5igcW3g9VVe3A',
  ':person-turqouise-waving:': 'uNSzQ2M106OC1L3VGzrOsGNjopboOv-m1bnZKFGuh0DxcceSpYHhYbuyggcgnYyaF3o-AQ',
  ':penguin-blue-waving-tear:': 'p2u7dcfZau4_bMOMtN7Ma8mjHX_43jOjDwITf4U9adT44I-y-PT7ddwPKkfbW6Wx02BTpNoC',
  ':oops:': 'PFoVIqIiFRS3aFf5-bt_tTC0WrDm_ylhF4BKKwgqAASNb7hVgx_adFP-XVhFiJLXdRK0EQ',
  ':elbowcough:': 'DTR9bZd1HOqpRJyz9TKiLb0cqe5Hb84Yi_79A6LWlN1tY-5kXqLDXRmtYVKE9rcqzEghmw',
  ':face-blue-question-mark:': 'Wx4PMqTwG3f4gtR7J9Go1s8uozzByGWLSXHzrh3166ixaYRinkH_F05lslfsRUsKRvHXrDk',
  ':face-turquoise-drinking-coffee:': 'myqoI1MgFUXQr5fuWTC9mz0BCfgf3F8GSDp06o1G7w6pTz48lwARjdG8vj0vMxADvbwA1dA',
  ':face-purple-crying:': 'g6_km98AfdHbN43gvEuNdZ2I07MmzVpArLwEvNBwwPqpZYzszqhRzU_DXALl11TchX5_xFE',
  ':face-red-droopy-eyes:': 'oih9s26MOYPWC_uL6tgaeOlXSGBv8MMoDrWzBt-80nEiVSL9nClgnuzUAKqkU9_TWygF6CI',
  ':face-blue-star-eyes:': 'm_ANavMhp6cQ1HzX0HCTgp_er_yO2UA28JPbi-0HElQgnQ4_q5RUhgwueTpH-st8L3MyTA',
  ':face-blue-wide-eyes:': '2Ht4KImoWDlCddiDQVuzSJwpEb59nZJ576ckfaMh57oqz2pUkkgVTXV8osqUOgFHZdUISJM',
  ':face-fuchsia-tongue-out:': 'EURfJZi_heNulV3mfHzXBk8PIs9XmZ9lOOYi5za6wFMCGrps4i2BJX9j-H2gK6LIhW6h7sY',
  ':face-orange-tv-shape:': 'EVK0ik6dL5mngojX9I9Juw4iFh053emP0wcUjZH0whC_LabPq-DZxN4Jg-tpMcEVfJ0QpcJ4',
  ':face-pink-drinking-tea:': 'WRLIgKpnClgYOZyAwnqP-Edrdxu6_N19qa8gsB9P_6snZJYIMu5YBJX8dlM81YG6H307KA',
  ':person-turquoise-waving-speech:': 'gafhCE49PH_9q-PuigZaDdU6zOKD6grfwEh1MM7fYVs7smAS_yhYCBipq8gEiW73E0apKTzi',
  ':fish-orange-wide-eyes:': 'iQLKgKs7qL3091VHgVgpaezc62uPewy50G_DoI0dMtVGmQEX5pflZrUxWfYGmRfzfUOOgJs',
  ':hands-yellow-heart-red:': 'qWSu2zrgOKLKgt_E-XUP9e30aydT5aF3TnNjvfBL55cTu1clP8Eoh5exN3NDPEVPYmasmoA',
  ':body-green-covering-eyes:': 'UR8ydcU3gz360bzDsprB6d1klFSQyVzgn-Fkgu13dIKPj3iS8OtG1bhBUXPdj9pMwtM00ro',
  ':face-blue-smiling:': 'cktIaPxFwnrPwn-alHvnvedHLUJwbHi8HCK3AgbHpphrMAW99qw0bDfxuZagSY5ieE9BBrA',
  ':location-yellow-teal-bars:': 'YgeWJsRspSlAp3BIS5HMmwtpWtMi8DqLg9fH7DwUZaf5kG4yABfE1mObAvjCh0xKX_HoIR23',
  ':person-blue-speaking-microphone:': 'FMaw3drKKGyc6dk3DvtHbkJ1Ki2uD0FLqSIiFDyuChc1lWcA9leahX3mCFMBIWviN2o8eyc',
  ':person-yellow-podium-blue:': 'N28nFDm82F8kLPAa-jY_OySFsn3Ezs_2Bl5kdxC8Yxau5abkj_XZHYsS3uYKojs8qy8N-9w',
  ':cat-orange-whistling:': '0ocqEmuhrKCK87_J21lBkvjW70wRGC32-Buwk6TP4352CgcNjL6ug8zcsel6JiPbE58xhq5g',
  ':goodvibes:': '2CvFOwgKpL29mW_C51XvaWa7Eixtv-3tD1XvZa1_WemaDDL2AqevKbTZ1rdV0OWcnOZRag',
  ':face-blue-heart-eyes:': 'M9tzKd64_r3hvgpTSgca7K3eBlGuyiqdzzhYPp7ullFAHMgeFoNLA0uQ1dGxj3fXgfcHW4w',
  ':hand-purple-blue-peace:': '-sC8wj6pThd7FNdslEoJlG4nB9SIbrJG3CRGh7-bNV0RVfcrJuwiWHoUZ6UmcVs7sQjxTg4',
  ':face-fuchsia-wide-eyes:': 'zdcOC1SMmyXJOAddl9DYeEFN9YYcn5mHemJCdRFQMtDuS0V-IyE-5YjNUL1tduX1zs17tQ',
  ':face-red-heart-shape:': 'I0Mem9dU_IZ4a9cQPzR0pUJ8bH-882Eg0sDQjBmPcHA6Oq0uXOZcsjPvPbtormx91Ha2eRA',
  ':face-pink-tears:': 'RL5QHCNcO_Mc98SxFEblXZt9FNoh3bIgsjm0Kj8kmeQJWMeTu7JX_NpICJ6KKwKT0oVHhAA',
  ':thanksdoc:': 'bUnO_VwXW2hDf-Da8D64KKv6nBJDYUBuo13RrOg141g2da8pi9-KClJYlUDuqIwyPBfvOO8',
  ':person-blue-holding-pencil:': 'TKgph5IHIHL-A3fgkrGzmiNXzxJkibB4QWRcf_kcjIofhwcUK_pWGUFC4xPXoimmne3h8eQ',
  ':face-blue-droopy-eyes:': 'hGPqMUCiXGt6zuX4dHy0HRZtQ-vZmOY8FM7NOHrJTta3UEJksBKjOcoE6ZUAW9sz7gIF_nk',
  ':person-turquoise-crowd-surf:': 'Q0wFvHZ5h54xGSTo-JeGst6InRU3yR6NdBRoyowaqGY66LPzdcrV2t-wBN21kBIdb2TeNA',
  ':person-pink-swaying-hair:': 'L8cwo8hEoVhB1k1TopQaeR7oPTn7Ypn5IOae5NACgQT0E9PNYkmuENzVqS7dk2bYRthNAkQ',
  ':face-orange-biting-nails:': 'HmsXEgqUogkQOnL5LP_FdPit9Z909RJxby-uYcPxBLNhaPyqPTcGwvGaGPk2hzB_cC0hs_pV'
};

export function resolveBuiltinYouTubeEmojiUrl(shortcut: string): string {
  const key = (shortcut || '').trim();
  const id = YT3_CUSTOM_EMOJI_IDS[key];
  return id ? ('https://yt3.ggpht.com/' + id + '=w48-h48-c-k-nd') : '';
}

function normalizeEmojiHttpsUrl(raw: string): string {
  const s = (raw || '').trim();
  if (!s) return '';
  if (s.startsWith('//')) return 'https:' + s;
  return s.startsWith('https://') ? s : '';
}

function pickBestAttachmentSourceUrl(attachmentRun: Object | null | undefined): string {
  const rawSources = digRaw(attachmentRun, ['element', 'type', 'imageType', 'image', 'sources']);
  if (!Array.isArray(rawSources) || rawSources.length === 0) {
    return '';
  }
  const sources = rawSources as Object[];
  let bestUrl = '';
  let bestWidth = -1;
  for (let i = 0; i < sources.length; i++) {
    const s = asRawMap(sources[i]);
    if (!s) continue;
    const url = normalizeEmojiHttpsUrl(asRawStr(s['url']));
    if (!url) continue;
    const rawW = s['width'];
    const w = typeof rawW === 'number' && Number.isFinite(rawW) ? rawW : 0;
    if (w >= bestWidth) {
      bestWidth = w;
      bestUrl = url;
    }
  }
  return bestUrl;
}

function appendPlainRun(runs: CommentMessageRun[], text: string): void {
  if (!text) return;
  const prev = runs.length > 0 ? runs[runs.length - 1] : undefined;
  if (prev && !prev.image) {
    prev.text += text;
  } else {
    runs.push({ text, image: '' });
  }
}

function splitPlainWithShortcodes(
  runs: CommentMessageRun[],
  text: string,
  extraEmojiMap?: Map<string, string>
): void {
  if (!text) return;
  const re = /(:[a-zA-Z0-9_+-]+:)/g;
  let last = 0;
  let m: RegExpExecArray | null = re.exec(text);
  while (m !== null) {
    const start = m.index;
    const tok = m[1];
    const url = (extraEmojiMap ? extraEmojiMap.get(tok) : undefined) || resolveBuiltinYouTubeEmojiUrl(tok);
    if (url) {
      if (start > last) {
        appendPlainRun(runs, text.slice(last, start));
      }
      runs.push({ text: tok, image: url });
      last = start + tok.length;
    }
    m = re.exec(text);
  }
  if (last < text.length) {
    appendPlainRun(runs, text.slice(last));
  }
}

export function collectCustomEmojisFromHeaderObj(
  headerRenderer: Object | null | undefined,
  outMap?: Map<string, string>
): Map<string, string> {
  const map = outMap ?? new Map<string, string>();
  const scanList = (rawArr: Object | null | undefined): void => {
    if (!Array.isArray(rawArr)) return;
    const arr = rawArr as Object[];
    for (let i = 0; i < arr.length; i++) {
      const item = asRawMap(arr[i]);
      if (!item) continue;
      const thumbsRaw = digRaw(item, ['image', 'thumbnails']);
      let url = '';
      if (Array.isArray(thumbsRaw) && thumbsRaw.length > 0) {
        const lastThumb = asRawMap((thumbsRaw as Object[])[thumbsRaw.length - 1]);
        url = normalizeEmojiHttpsUrl(asRawStr(lastThumb?.['url']));
      }
      const shortcutsRaw = item['shortcuts'];
      if (url && Array.isArray(shortcutsRaw)) {
        const shortcuts = shortcutsRaw as Object[];
        for (let j = 0; j < shortcuts.length; j++) {
          const sc = asRawStr(shortcuts[j]);
          if (sc.startsWith(':')) {
            map.set(sc, url);
          }
        }
      }
      const nested = item['emojis'];
      if (Array.isArray(nested)) {
        scanList(nested);
      }
    }
  };
  const hdr = asRawMap(headerRenderer);
  if (!hdr) return map;
  scanList(hdr['customEmojis']);
  const catsRaw = digRaw(hdr, ['createRenderer', 'commentSimpleboxRenderer', 'emojiButton', 'buttonRenderer', 'command', 'emojiPickerRenderer', 'categories']);
  if (Array.isArray(catsRaw)) {
    const cats = catsRaw as Object[];
    for (let i = 0; i < cats.length; i++) {
      const cat = asRawMap(digRaw(cats[i], ['emojiPickerCategoryRenderer']));
      if (!cat) continue;
      scanList(cat['emojiIds']);
      scanList(cat['emojis']);
    }
  }
  scanList(digRaw(hdr, ['createRenderer', 'commentSimpleboxRenderer', 'emojiPicker', 'emojiPickerRenderer', 'customEmojis']));
  return map;
}

export function extractCommentRunsFromContent(
  contentObj: Object | null | undefined,
  extraEmojiMap?: Map<string, string>
): CommentMessageRun[] {
  const cMap = asRawMap(contentObj);
  const text = asRawStr(cMap?.['content']);
  if (!text) return [];
  const rawAtts = cMap?.['attachmentRuns'];
  const validAtts: CommentAttachmentSpan[] = [];
  if (Array.isArray(rawAtts)) {
    const arr = rawAtts as Object[];
    for (let i = 0; i < arr.length; i++) {
      const ar = asRawMap(arr[i]);
      if (!ar) continue;
      const startIndex = typeof ar['startIndex'] === 'number' ? (ar['startIndex'] as number) : -1;
      const length = typeof ar['length'] === 'number' ? (ar['length'] as number) : -1;
      if (!Number.isFinite(startIndex) || !Number.isFinite(length) || startIndex < 0 || length <= 0 || startIndex >= text.length) {
        continue;
      }
      const url = pickBestAttachmentSourceUrl(ar);
      if (!url) continue;
      validAtts.push({
        startIndex,
        endIndex: Math.min(text.length, startIndex + length),
        url,
        label: asRawStr(digRaw(ar, ['element', 'properties', 'accessibilityProperties', 'label'])).trim()
      });
    }
  }
  validAtts.sort((a: CommentAttachmentSpan, b: CommentAttachmentSpan): number => a.startIndex - b.startIndex);

  const runs: CommentMessageRun[] = [];
  let cursor = 0;
  for (let i = 0; i < validAtts.length; i++) {
    const att = validAtts[i];
    if (att.startIndex < cursor) continue;
    if (att.startIndex > cursor) {
      splitPlainWithShortcodes(runs, text.slice(cursor, att.startIndex), extraEmojiMap);
    }
    const slice = text.slice(att.startIndex, att.endIndex);
    const isShortcode = slice.startsWith(':') && slice.endsWith(':') && slice.length > 2;
    const isUnicodeGamingAsset = att.url.includes('youtube.com/s/gaming/emoji/') && !isShortcode;
    if (isUnicodeGamingAsset) {
      appendPlainRun(runs, slice);
    } else {
      const cleanLabel = att.label.replace(/^:+|:+$/g, '');
      const fallback = slice || (cleanLabel ? (':' + cleanLabel + ':') : '');
      runs.push({ text: fallback, image: att.url });
    }
    cursor = att.endIndex;
  }
  if (cursor < text.length) {
    splitPlainWithShortcodes(runs, text.slice(cursor), extraEmojiMap);
  }
  for (let i = 0; i < runs.length; i++) {
    if (runs[i].image) {
      return runs;
    }
  }
  return [];
}

export function resolveCommentEmojiRuns(
  plainText: string,
  existingRuns?: CommentMessageRun[],
  extraEmojiMap?: Map<string, string>
): CommentMessageRun[] {
  if (existingRuns && existingRuns.length > 0) {
    const out: CommentMessageRun[] = [];
    for (let i = 0; i < existingRuns.length; i++) {
      const r = existingRuns[i];
      if (r.image) {
        out.push({ text: r.text, image: r.image });
      } else if (r.text) {
        splitPlainWithShortcodes(out, r.text, extraEmojiMap);
      }
    }
    for (let i = 0; i < out.length; i++) {
      if (out[i].image) return out;
    }
    return [];
  }
  if (!plainText) return [];
  const out: CommentMessageRun[] = [];
  splitPlainWithShortcodes(out, plainText, extraEmojiMap);
  for (let i = 0; i < out.length; i++) {
    if (out[i].image) return out;
  }
  return [];
}

export function normalizeCommentTranslateTarget(uiLocale: string): string {
  const clean = (uiLocale || '').trim();
  const lower = clean.toLowerCase();
  if (!lower) return 'zh-CN';
  if (lower.startsWith('zh-hant') || lower === 'zh-tw' || lower === 'zh-hk' || lower === 'zh-mo') {
    return 'zh-TW';
  }
  if (lower.startsWith('zh')) {
    return 'zh-CN';
  }
  if (lower.startsWith('en')) {
    return 'en';
  }
  const dash = lower.indexOf('-');
  return dash > 0 ? lower.slice(0, dash) : lower;
}

export function hasTranslatableCommentText(plainText: string, runs?: CommentMessageRun[]): boolean {
  let textOnly = '';
  if (runs && runs.length > 0) {
    for (let i = 0; i < runs.length; i++) {
      if (!runs[i].image) {
        textOnly += runs[i].text;
      }
    }
  } else {
    textOnly = (plainText || '').replace(/:[a-zA-Z0-9_+-]+:/g, (tok: string): string => {
      return resolveBuiltinYouTubeEmojiUrl(tok) ? '' : tok;
    });
  }
  return /[A-Za-z0-9\u00C0-\u024F\u0400-\u04FF\u0600-\u06FF\u3040-\u30FF\u3400-\u9FFF\uAC00-\uD7AF\uF900-\uFAFF]/.test(textOnly);
}

export function buildEmojiPreservingTranslatePayload(
  plainText: string,
  runs?: CommentMessageRun[]
): EmojiTranslatePayload {
  const resolved = resolveCommentEmojiRuns(plainText, runs);
  if (resolved.length === 0) {
    return { templateText: plainText, imageRuns: [] };
  }
  const imageRuns: CommentMessageRun[] = [];
  let templateText = '';
  for (let i = 0; i < resolved.length; i++) {
    const r = resolved[i];
    if (r.image) {
      const idx = imageRuns.length;
      imageRuns.push({ text: r.text, image: r.image });
      const prevNeedsSpace = templateText.length > 0 && !/\s$/.test(templateText);
      templateText += (prevNeedsSpace ? ' ' : '') + '\u27E6' + idx.toString() + '\u27E7';
    } else {
      const nextNeedsSpace = templateText.endsWith('\u27E7') && r.text.length > 0 && !/^\s/.test(r.text);
      templateText += (nextNeedsSpace ? ' ' : '') + r.text;
    }
  }
  return { templateText: templateText.trim(), imageRuns };
}

export function restoreTranslatedRuns(
  translatedTemplate: string,
  imageRuns: CommentMessageRun[]
): CommentMessageRun[] {
  const text = translatedTemplate || '';
  if (!imageRuns || imageRuns.length === 0) {
    return text ? [{ text, image: '' }] : [];
  }
  const out: CommentMessageRun[] = [];
  const used = new Set<number>();
  const markerRe = /\u27E6\s*(\d+)\s*\u27E7/g;
  let last = 0;
  let m: RegExpExecArray | null = markerRe.exec(text);
  while (m !== null) {
    const idx = Number.parseInt(m[1], 10);
    if (Number.isFinite(idx) && idx >= 0 && idx < imageRuns.length) {
      if (m.index > last) {
        let seg = text.slice(last, m.index);
        if (last > 0) seg = seg.replace(/^ +/, '');
        seg = seg.replace(/ +$/, '');
        if (seg) appendPlainRun(out, seg);
      }
      out.push({ text: imageRuns[idx].text, image: imageRuns[idx].image });
      used.add(idx);
      last = m.index + m[0].length;
    }
    m = markerRe.exec(text);
  }
  if (last < text.length) {
    let tail = text.slice(last);
    if (last > 0) tail = tail.replace(/^ +/, '');
    if (tail) appendPlainRun(out, tail);
  }
  for (let i = 0; i < imageRuns.length; i++) {
    if (!used.has(i)) {
      out.push({ text: imageRuns[i].text, image: imageRuns[i].image });
    }
  }
  return out;
}

export interface ChronologicalCardLike {
  stats?: string;
  duration?: string;
}

interface IndexedCardEntry<T> {
  card: T;
  index: number;
  age: number;
}

const LIVE_NOW_RE: RegExp = /\b(?:watching|live now|en directo|en vivo|en cours|gerade live|ao vivo|in diretta|op dit moment|na żywo|смотрят)\b|直播中|正在观看|正在觀看|視聴中|시청 중/i;
const UPCOMING_RE: RegExp = /\b(?:scheduled|upcoming|premieres?|première|programad[oa]|geplant|em breve|in programma|gepland|zaplanowan|запланирован)\b|即将上映|即將上映|即将直播|即將直播|公開予定|예정/i;
const JUST_NOW_RE: RegExp = /\b(?:just now|moments? ago|ahora mismo|hace un momento|à l'instant|gerade eben|agora mesmo|proprio ora|zojuist|przed chwilą|только что)\b|刚刚|剛剛|たった今|방금/i;

function parseUnitMinutes(unitRaw: string): number {
  const u = (unitRaw || '').toLowerCase();
  if (/^(?:sec|second|seconds|s|seg|segundos?|seconde?s?|sek|sekunden?|secondi|seconden|sekund\w*|секунд\w*|秒|초)/.test(u)) return 1 / 60;
  if (/^(?:min|minute|minutes|m|minutos?|minuten?|minuti|minut\w*|минут\w*|分|分钟|分鐘|분)/.test(u)) return 1;
  if (/^(?:hr|hrs|hour|hours|h|horas?|heure?s?|std|stunde?n?|ora|ore|uur|uren|godzin\w*|час\w*|小时|小時|時間|시간)/.test(u)) return 60;
  if (/^(?:day|days|d|d[ií]as?|jour?s?|tage?n?|giorn[oi]|dag(?:en)?|dni|dzień|дн\w*|день|天|日|일)/.test(u)) return 1440;
  if (/^(?:wk|wks|week|weeks|semanas?|semaines?|woche?n?|settiman[ae]|weken|tygodn\w*|tydzień|недел\w*|周|週|週間|주)/.test(u)) return 10080;
  if (/^(?:mo|mos|month|months|m[eê]s|meses|mois|monat(?:en?)?|mes[ei]|maand(?:en)?|miesi\w*|месяц\w*|个月|個月|か?月|개월|달)/.test(u)) return 43200;
  if (/^(?:yr|yrs|year|years|a[ñn]os?|ans?|ann[eé]es?|jahre?n?|ann[oi]|ja(?:ar|ren)|lat\w*|rok|год\w*|лет|年|년)/.test(u)) return 525600;
  return Number.POSITIVE_INFINITY;
}

export function parseRelativeAgeMinutes(stats: string = '', duration: string = ''): number {
  if ((duration || '').toUpperCase() === 'LIVE') {
    return -2;
  }
  const raw = stats || '';
  if (!raw) return Number.POSITIVE_INFINITY;
  const parts = raw.split(/\s*[·•|]\s*/);
  for (let i = parts.length - 1; i >= 0; i--) {
    const seg = parts[i].trim();
    if (!seg) continue;
    if (LIVE_NOW_RE.test(seg)) return -2;
    if (UPCOMING_RE.test(seg)) return -1;
    if (JUST_NOW_RE.test(seg)) return 0;

    const numFirst = /(\d+(?:[.,]\d+)?)\s*(seconds?|secs?|minutes?|mins?|hours?|hrs?|days?|weeks?|wks?|months?|mos?|years?|yrs?|segundos?|minutos?|horas?|d[ií]as?|semanas?|mes(?:es)?|a[ñn]os?|secondes?|heures?|jours?|semaines?|mois|ans?|sekunden?|minuten?|stunden?|tag(?:e|en)?|wochen?|monat(?:e|en)?|jahr(?:e|en)?|secondi|minuti|ore|giorn[oi]|settiman[ae]|ann[oi]|seconden|uren|dag(?:en)?|weken|maand(?:en)?|ja(?:ar|ren)|sekund\w*|minut\w*|godzin\w*|dni|dzień|tygodn\w*|miesi\w*|lat\w*|rok|секунд\w*|минут\w*|час\w*|дн\w*|день|недел\w*|месяц\w*|год\w*|лет|秒|分钟|分鐘|分|小时|小時|時間|天|日|周|週|週間|个月|個月|か月|年|초|분|시간|일|주|개월|달|년)/i.exec(seg);
    if (numFirst && /(?:ago|hace|il y a|vor|há|fa|geleden|temu|назад|前|전)/i.test(seg)) {
      const val = Number.parseFloat(numFirst[1].replace(',', '.'));
      const factor = parseUnitMinutes(numFirst[2]);
      if (Number.isFinite(val) && Number.isFinite(factor)) {
        return val * factor;
      }
    }

    const singular = /\b(?:a|an|un|una|une|ein|eine|einem|einer|um|uma|een)\s+(second|minute|hour|day|week|month|year|segundo|minuto|hora|d[ií]a|semana|mes|a[ñn]o|seconde|heure|jour|semaine|mois|an|sekunde|stunde|tag|woche|monat|jahr|secondo|minuto|ora|giorno|settimana|mese|anno|seconde|minuut|uur|dag|week|maand|jaar)\b/i.exec(seg);
    if (singular && /(?:ago|hace|il y a|vor|há|fa|geleden|temu|назад)/i.test(seg)) {
      const factor = parseUnitMinutes(singular[1]);
      if (Number.isFinite(factor)) {
        return factor;
      }
    }
  }
  return Number.POSITIVE_INFINITY;
}

export function sortCardsChronologically<T extends ChronologicalCardLike>(cards: T[]): T[] {
  if (!Array.isArray(cards) || cards.length <= 1) {
    return cards;
  }
  const indexed: IndexedCardEntry<T>[] = [];
  for (let i = 0; i < cards.length; i++) {
    indexed.push({
      card: cards[i],
      index: i,
      age: parseRelativeAgeMinutes(cards[i].stats ?? '', cards[i].duration ?? '')
    });
  }
  indexed.sort((a: IndexedCardEntry<T>, b: IndexedCardEntry<T>): number => {
    return a.age !== b.age ? a.age - b.age : a.index - b.index;
  });
  const out: T[] = [];
  for (let i = 0; i < indexed.length; i++) {
    out.push(indexed[i].card);
  }
  return out;
}

const B64_ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
const COMMENTS_SECTION_PANEL_ID = 'engagement-panel-comments-section';
const VALID_YT_VIDEO_ID_RE = /^[A-Za-z0-9_-]{11}$/;

function encodeBase64Bytes(bytes: number[]): string {
  let out = '';
  for (let i = 0; i < bytes.length; i += 3) {
    const b0 = bytes[i] & 0xFF;
    const has1 = i + 1 < bytes.length;
    const has2 = i + 2 < bytes.length;
    const b1 = has1 ? (bytes[i + 1] & 0xFF) : 0;
    const b2 = has2 ? (bytes[i + 2] & 0xFF) : 0;
    const n = (b0 << 16) | (b1 << 8) | b2;
    out += B64_ALPHABET.charAt((n >> 18) & 63);
    out += B64_ALPHABET.charAt((n >> 12) & 63);
    out += has1 ? B64_ALPHABET.charAt((n >> 6) & 63) : '=';
    out += has2 ? B64_ALPHABET.charAt(n & 63) : '=';
  }
  return out;
}

/**
 * Builds YouTube's deterministic initial comments-section continuation token for an 11-char
 * video ID so clients can fetch the first page of comments in a single `/youtubei/v1/next`
 * request without a preliminary `/next { videoId }` round-trip.
 */
export function buildInitialCommentsContinuationToken(videoId: string): string {
  const id = (videoId || '').trim();
  if (!VALID_YT_VIDEO_ID_RE.test(id)) {
    return '';
  }
  const bytes: number[] = [0x12, 0x0d, 0x12, 0x0b];
  for (let i = 0; i < id.length; i++) {
    bytes.push(id.charCodeAt(i) & 0xFF);
  }
  bytes.push(0x18, 0x06, 0x32, 0x38, 0x22, 0x11, 0x22, 0x0b);
  for (let i = 0; i < id.length; i++) {
    bytes.push(id.charCodeAt(i) & 0xFF);
  }
  bytes.push(0x30, 0x00, 0x78, 0x02, 0x30, 0x01, 0x42, 0x21);
  for (let i = 0; i < COMMENTS_SECTION_PANEL_ID.length; i++) {
    bytes.push(COMMENTS_SECTION_PANEL_ID.charCodeAt(i) & 0xFF);
  }
  return encodeURIComponent(encodeBase64Bytes(bytes));
}
