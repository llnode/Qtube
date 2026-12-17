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

  return out;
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
export function buildUpstreamMediaHeaders(
  targetUrl: string,
  fallbackUserAgent: string,
  cookieHeader: string,
  sendWebOrigin: boolean,
  rangeValue: string = ''
): Record<string, string> {
  const headers: Record<string, string> = {};
  const u = targetUrl || '';
  const isVisionOs = u.includes('c=VISIONOS') || u.includes('c%3DVISIONOS');
  const isIos = u.includes('c=IOS') || u.includes('c%3DIOS');
  const isTv = u.includes('c=TVHTML5') || u.includes('c%3DTVHTML5');
  const isAndroidVr = u.includes('c=ANDROID_VR') || u.includes('c%3DANDROID_VR');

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
 * Prefers original default audio track (not auto-dubbed), then AAC/mp4a, then highest bitrate.
 * Matches `bridge/src/fastTvSolver.mjs` lines 410-420.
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
  const isMp4 = (lowMime.startsWith('audio/mp4') || lowCodec.includes('mp4a')) ? 1 : 0;
  const safeBitrate = Math.max(0, Math.min(999999, Math.floor(bitrate || 0)));
  return defaultTier * 10000000 + isMp4 * 1000000 + safeBitrate;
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
  return low === 'all' || low === '全部' || low === 'すべて' || low === '전체' || low === 'todos' || low === 'tous';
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
    if (/^(all|全部)$/i.test(filtered[i])) {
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
