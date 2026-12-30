// @qseries/qmediakit — Subtitle Engine: Pure WebVTT & TTML XML Parser, CJK/Bidi Cleaner,
// Overlapping-Cue Binary Search, Locale-Aware Track Selection, and Strict UTF-8 HTTP Loader.

import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0xD010;
const TAG = 'QMediaSubtitle';

export interface QSubtitleCue {
  startSec: number;
  endSec: number;
  text: string;
}

export interface QSubtitleTrackOption {
  id: string;
  language: string;
  label: string;
  isForced?: boolean;
  isClosedCaptions?: boolean;
}

export interface QSubtitleFetchOptions {
  headers?: Record<string, string>;
  connectTimeoutMs?: number;
  readTimeoutMs?: number;
}

function parseVttTimeSec(raw: string): number {
  const s = raw.trim().split(/\s+/)[0];
  const parts = s.split(':');
  if (parts.length === 3) {
    return Number(parts[0]) * 3600 + Number(parts[1]) * 60 + Number(parts[2].replace(',', '.'));
  }
  if (parts.length === 2) {
    return Number(parts[0]) * 60 + Number(parts[1].replace(',', '.'));
  }
  return NaN;
}

function safeFromCodePoint(cp: number, fallback: string): string {
  if (!Number.isFinite(cp) || cp <= 0 || cp > 0x10FFFF) {
    return fallback;
  }
  try {
    return String.fromCodePoint(cp);
  } catch (_) {
    return fallback;
  }
}

export function decodeSubtitleEntities(input: string): string {
  let s = input;
  if (s.includes('&amp;')) {
    s = s.replace(/&amp;(#x?[0-9a-fA-F]+;|[a-zA-Z]+;)/g, '&$1');
  }
  s = s
    .replace(/&#x([0-9a-fA-F]+);/gi, (m: string, hex: string) => safeFromCodePoint(parseInt(hex, 16), m))
    .replace(/&#([0-9]+);/g, (m: string, dec: string) => safeFromCodePoint(parseInt(dec, 10), m))
    .replace(/&(?:lrm|rlm|zwnj|zwj);/gi, '')
    .replace(/&(?:nbsp|ensp|emsp|thinsp);/gi, ' ')
    .replace(/&mdash;/gi, '—')
    .replace(/&ndash;/gi, '–')
    .replace(/&hellip;/gi, '…')
    .replace(/&lsquo;/gi, '‘')
    .replace(/&rsquo;/gi, '’')
    .replace(/&ldquo;/gi, '“')
    .replace(/&rdquo;/gi, '”')
    .replace(/&apos;/gi, '\'')
    .replace(/&quot;/gi, '"')
    .replace(/&lt;/gi, '<')
    .replace(/&gt;/gi, '>')
    .replace(/&amp;/gi, '&');
  return s;
}

export function cleanSubtitleCueText(raw: string): string {
  let s = raw
    .replace(/<rt\b[^>]*>[\s\S]*?<\/rt>/gi, '')
    .replace(/<rp\b[^>]*>[\s\S]*?<\/rp>/gi, '')
    .replace(/<br\s*\/?>/gi, '\n')
    .replace(/<\/?(?:c(?:\.[^>\s]+)?|i|b|u|v(?:\s+[^>]*)?|lang(?:\s+[^>]*)?|ruby|span(?:\s+[^>]*)?|font(?:\s+[^>]*)?|\d{2}:\d{2}[^>]*)>/gi, '');

  s = decodeSubtitleEntities(s);
  s = s.replace(/[\uFEFF\u200B-\u200F\u202A-\u202E\u2066-\u2069]/g, '');
  return s.trim();
}

function parseTtmlTimeSec(raw: string, tickRate: number): number {
  const s = raw.trim();
  if (s.endsWith('t')) {
    const ticks = Number(s.slice(0, -1));
    return Number.isFinite(ticks) && tickRate > 0 ? ticks / tickRate : NaN;
  }
  if (s.endsWith('s')) {
    return Number(s.slice(0, -1));
  }
  return parseVttTimeSec(s);
}

export function parseTtmlXml(xmlText: string): QSubtitleCue[] {
  const cues: QSubtitleCue[] = [];
  let tickRate = 10000000;
  const tickMatch = xmlText.match(/tickRate\s*=\s*["'](\d+)["']/i);
  if (tickMatch) {
    const parsed = Number(tickMatch[1]);
    if (Number.isFinite(parsed) && parsed > 0) tickRate = parsed;
  }
  const pRegex = /<p\b([^>]*)>([\s\S]*?)<\/p>/gi;
  let m: RegExpExecArray | null = pRegex.exec(xmlText);
  while (m !== null) {
    const attrs = m[1] || '';
    const body = m[2] || '';
    const beginM = attrs.match(/\bbegin\s*=\s*["']([^"']+)["']/i);
    const endM = attrs.match(/\bend\s*=\s*["']([^"']+)["']/i);
    if (beginM && endM) {
      const startSec = parseTtmlTimeSec(beginM[1], tickRate);
      const endSec = parseTtmlTimeSec(endM[1], tickRate);
      if (Number.isFinite(startSec) && Number.isFinite(endSec) && endSec > startSec) {
        const cleaned = cleanSubtitleCueText(body.replace(/<[^>]+>/g, (tag: string) =>
          /^<br\b/i.test(tag) ? '\n' : ''
        ));
        if (cleaned.length > 0) {
          cues.push({ startSec, endSec, text: cleaned });
        }
      }
    }
    m = pRegex.exec(xmlText);
  }
  cues.sort((a: QSubtitleCue, b: QSubtitleCue) => a.startSec - b.startSec);
  return cues;
}

export function parseSubtitleText(rawText: string): QSubtitleCue[] {
  const stripped = rawText.replace(/^\uFEFF/, '').trimStart();
  if (stripped.startsWith('<?xml') || stripped.startsWith('<tt')) {
    return parseTtmlXml(stripped);
  }

  const cues: QSubtitleCue[] = [];
  const normalized = stripped.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
  const blocks = normalized.split(/\n[ \t]*\n+/);
  for (let i = 0; i < blocks.length; i++) {
    const lines = blocks[i].split('\n').map((l: string) => l.trim()).filter((l: string) => l.length > 0);
    if (lines.length < 2) continue;
    const head = lines[0].toUpperCase();
    if (head.startsWith('WEBVTT') || head.startsWith('NOTE') || head.startsWith('STYLE') || head.startsWith('REGION')) {
      continue;
    }
    let timeLineIdx = -1;
    for (let j = 0; j < Math.min(lines.length, 3); j++) {
      if (lines[j].includes('-->')) {
        timeLineIdx = j;
        break;
      }
    }
    if (timeLineIdx < 0) continue;
    const arrowParts = lines[timeLineIdx].split('-->');
    if (arrowParts.length < 2) continue;
    const startSec = parseVttTimeSec(arrowParts[0]);
    const endSec = parseVttTimeSec(arrowParts[1]);
    if (!Number.isFinite(startSec) || !Number.isFinite(endSec) || endSec <= startSec) continue;
    const textLines: string[] = [];
    for (let k = timeLineIdx + 1; k < lines.length; k++) {
      const cleaned = cleanSubtitleCueText(lines[k]);
      if (cleaned.length > 0) textLines.push(cleaned);
    }
    if (textLines.length > 0) {
      cues.push({ startSec, endSec, text: textLines.join('\n') });
    }
  }
  cues.sort((a: QSubtitleCue, b: QSubtitleCue) => a.startSec - b.startSec);
  return cues;
}

export function lookupActiveCueText(cues: QSubtitleCue[], positionSec: number): string {
  if (cues.length === 0 || positionSec < 0) return '';
  let lo = 0;
  let hi = cues.length - 1;
  let candidate = -1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    if (cues[mid].startSec <= positionSec) {
      candidate = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  if (candidate < 0) return '';
  const active: string[] = [];
  for (let i = Math.max(0, candidate - 3); i <= Math.min(cues.length - 1, candidate + 2); i++) {
    if (positionSec >= cues[i].startSec && positionSec <= cues[i].endSec) {
      active.push(cues[i].text);
    }
  }
  return active.join('\n');
}

function normalizeLangTag(raw: string): string {
  return (raw || '').trim().replace(/_/g, '-').toLowerCase();
}

/**
 * Selects the best matching subtitle track index for a preferred BCP-47 UI locale,
 * distinguishing zh-Hans vs zh-Hant and preferring non-forced/non-CC tracks when tied.
 */
export function selectBestSubtitleTrack(
  tracks: QSubtitleTrackOption[],
  preferredLocale: string,
  fallbackLocale: string = 'en'
): number {
  if (tracks.length === 0) return -1;
  const target = normalizeLangTag(preferredLocale);
  const fallback = normalizeLangTag(fallbackLocale);

  const scoreTrack = (track: QSubtitleTrackOption, wanted: string): number => {
    if (!wanted) return 0;
    const lang = normalizeLangTag(track.language);
    if (!lang) return 0;
    let score = 0;
    if (lang === wanted) {
      score = 100;
    } else if (wanted.startsWith('zh-')) {
      const wantHant = wanted.includes('hant') || wanted.includes('-tw') || wanted.includes('-hk');
      const trackHant = lang.includes('hant') || lang.includes('-tw') || lang.includes('-hk');
      const trackHans = lang.includes('hans') || lang.includes('-cn') || lang.includes('-sg');
      if (wantHant && trackHant) score = 95;
      else if (!wantHant && trackHans) score = 95;
      else if (lang === 'zh') score = 70;
    } else {
      const wantedBase = wanted.split('-')[0];
      const langBase = lang.split('-')[0];
      if (wantedBase && wantedBase === langBase) {
        score = 80;
      }
    }
    if (score > 0) {
      if (track.isForced) score -= 25;
      if (track.isClosedCaptions) score -= 5;
    }
    return score;
  };

  let bestIdx = -1;
  let bestScore = 0;
  for (let i = 0; i < tracks.length; i++) {
    const s = scoreTrack(tracks[i], target);
    if (s > bestScore) {
      bestScore = s;
      bestIdx = i;
    }
  }
  if (bestIdx >= 0) return bestIdx;

  for (let i = 0; i < tracks.length; i++) {
    const s = scoreTrack(tracks[i], fallback);
    if (s > bestScore) {
      bestScore = s;
      bestIdx = i;
    }
  }
  return bestIdx;
}

export function decodeSubtitleBytes(result: Object | string | ArrayBuffer | undefined): string {
  if (result === undefined || result === null) return '';
  if (result instanceof ArrayBuffer) {
    const bytes = new Uint8Array(result);
    if (bytes.byteLength === 0) return '';
    if (bytes.byteLength >= 2 && bytes[0] === 0xFF && bytes[1] === 0xFE) {
      return util.TextDecoder.create('utf-16le', { ignoreBOM: true }).decodeToString(bytes);
    }
    if (bytes.byteLength >= 2 && bytes[0] === 0xFE && bytes[1] === 0xFF) {
      return util.TextDecoder.create('utf-16be', { ignoreBOM: true }).decodeToString(bytes);
    }
    return util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(bytes);
  }
  if (result instanceof Uint8Array) {
    if (result.byteLength === 0) return '';
    return util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(result);
  }
  return String(result);
}

export async function fetchSubtitleCues(url: string, options?: QSubtitleFetchOptions): Promise<QSubtitleCue[]> {
  if (!url) return [];
  const client = http.createHttp();
  try {
    const headers: Record<string, string> = {
      'Accept': 'text/vtt, application/ttml+xml, text/plain, */*',
      'Accept-Encoding': 'identity'
    };
    if (options?.headers) {
      const keys = Object.keys(options.headers);
      for (let i = 0; i < keys.length; i++) {
        headers[keys[i]] = options.headers[keys[i]];
      }
    }
    const resp = await client.request(url, {
      method: http.RequestMethod.GET,
      header: headers,
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      connectTimeout: options?.connectTimeoutMs ?? 12000,
      readTimeout: options?.readTimeoutMs ?? 15000
    });
    if (resp.responseCode < 200 || resp.responseCode >= 300) {
      hilog.warn(DOMAIN, TAG, 'Subtitle fetch HTTP %{public}d', resp.responseCode);
      return [];
    }
    const text = decodeSubtitleBytes(resp.result);
    const cues = parseSubtitleText(text);
    hilog.info(DOMAIN, TAG, 'Subtitle loaded chars=%{public}d cues=%{public}d', text.length, cues.length);
    return cues;
  } finally {
    client.destroy();
  }
}
