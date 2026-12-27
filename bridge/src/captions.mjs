const VISIONOS_UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15';
const IOS_UA = 'com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)';
const ANDROID_UA = 'com.google.android.youtube/20.10.38 (Linux; U; Android 14) gzip';
const WEB_UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36';

export const VIDEO_ID_RE = /^[A-Za-z0-9_-]{11}$/;

const TRANSLATE_BATCH_MAX_LINES = 40;
const TRANSLATE_BATCH_MAX_CHARS = 2200;
const TRANSLATE_CONCURRENCY = 4;

function textFromNode(node) {
  if (!node) return '';
  if (typeof node === 'string') return node.trim();
  if (typeof node.simpleText === 'string') return node.simpleText.trim();
  if (Array.isArray(node.runs)) {
    return node.runs.map((r) => (typeof r?.text === 'string' ? r.text : '')).join('').trim();
  }
  return '';
}

export function decodeHtmlEntities(input) {
  return String(input || '')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/&#x([0-9a-fA-F]+);/g, (_, hex) => {
      const code = parseInt(hex, 16);
      return Number.isFinite(code) ? String.fromCodePoint(code) : '';
    })
    .replace(/&#(\d+);/g, (_, dec) => {
      const code = parseInt(dec, 10);
      return Number.isFinite(code) ? String.fromCodePoint(code) : '';
    });
}

function cleanCueText(raw) {
  const normalized = decodeHtmlEntities(String(raw || ''))
    .replace(/\r\n/g, '\n')
    .replace(/\r/g, '\n')
    .replace(/\u200B/g, '');
  const lines = normalized
    .split('\n')
    .map((line) => line.replace(/[ \t]+/g, ' ').trim())
    .filter(Boolean);
  return lines.join('\n').trim();
}

export function normalizeGoogleTranslateLang(code) {
  const c = String(code || '').trim();
  if (!c) return '';
  const lower = c.toLowerCase();
  if (lower === 'zh-hans' || lower === 'zh-cn' || lower === 'zh-sg' || lower === 'zh') return 'zh-CN';
  if (lower === 'zh-hant' || lower === 'zh-tw' || lower === 'zh-hk' || lower === 'zh-mo') return 'zh-TW';
  if (lower === 'he') return 'iw';
  if (lower === 'fil') return 'tl';
  if (lower === 'nb' || lower === 'nn') return 'no';
  return c;
}

export function isSameLanguageCode(a, b) {
  const na = normalizeGoogleTranslateLang(a).toLowerCase();
  const nb = normalizeGoogleTranslateLang(b).toLowerCase();
  if (!na || !nb) return false;
  if (na === nb) return true;
  // Treat e.g. en and en-US as same, but NEVER collapse zh-CN and zh-TW
  if (na.startsWith('zh-') || nb.startsWith('zh-')) return false;
  return na.split('-')[0] === nb.split('-')[0];
}

export function parseJson3Cues(jsonData) {
  const events = Array.isArray(jsonData?.events) ? jsonData.events : [];
  const rawCues = [];
  for (const ev of events) {
    if (!ev || typeof ev !== 'object') continue;
    if (!Array.isArray(ev.segs) || ev.segs.length === 0) continue;
    const startMs = Number(ev.tStartMs);
    if (!Number.isFinite(startMs) || startMs < 0) continue;
    const joined = ev.segs.map((s) => (typeof s?.utf8 === 'string' ? s.utf8 : '')).join('');
    const text = cleanCueText(joined);
    if (!text) continue;
    const durMs = Number(ev.dDurationMs);
    const safeDur = Number.isFinite(durMs) && durMs > 0 ? Math.round(durMs) : 4000;
    const sMs = Math.round(startMs);
    rawCues.push({
      startMs: sMs,
      endMs: sMs + Math.max(250, Math.min(safeDur, 30_000)),
      text,
    });
  }
  return finalizeCues(rawCues);
}

export function parseXmlCues(xmlText) {
  const xml = String(xmlText || '');
  const rawCues = [];

  // Format 1: timedtext srv3 <p t="1230" d="3450"><s>...</s></p>
  const pRe = /<p\b([^>]*)>([\s\S]*?)<\/p>/gi;
  let m;
  while ((m = pRe.exec(xml)) !== null) {
    const attrs = m[1] || '';
    const tMatch = /\bt="(\d+)"/.exec(attrs);
    if (!tMatch) continue;
    const dMatch = /\bd="(\d+)"/.exec(attrs);
    const startMs = Number(tMatch[1]);
    const durMs = dMatch ? Number(dMatch[1]) : 4000;
    const body = (m[2] || '').replace(/<[^>]+>/g, '');
    const text = cleanCueText(body);
    if (!text) continue;
    rawCues.push({
      startMs,
      endMs: startMs + Math.max(250, Math.min(durMs || 4000, 30_000)),
      text,
    });
  }

  if (rawCues.length > 0) {
    return finalizeCues(rawCues);
  }

  // Format 2: classic timedtext XML <text start="1.23" dur="3.45">...</text>
  const textRe = /<text\b([^>]*)>([\s\S]*?)<\/text>/gi;
  while ((m = textRe.exec(xml)) !== null) {
    const attrs = m[1] || '';
    const sMatch = /\bstart="([\d.]+)"/.exec(attrs);
    if (!sMatch) continue;
    const dMatch = /\bdur="([\d.]+)"/.exec(attrs);
    const startMs = Math.round(Number(sMatch[1]) * 1000);
    const durMs = dMatch ? Math.round(Number(dMatch[1]) * 1000) : 4000;
    if (!Number.isFinite(startMs) || startMs < 0) continue;
    const body = (m[2] || '').replace(/<[^>]+>/g, '');
    const text = cleanCueText(body);
    if (!text) continue;
    rawCues.push({
      startMs,
      endMs: startMs + Math.max(250, Math.min(durMs || 4000, 30_000)),
      text,
    });
  }

  return finalizeCues(rawCues);
}

function parseVttTimestampMs(stamp) {
  const parts = String(stamp || '').trim().split(':');
  if (parts.length < 2 || parts.length > 3) return -1;
  const secParts = parts[parts.length - 1].replace(',', '.').split('.');
  const secs = Number(secParts[0]);
  const ms = Number((secParts[1] || '0').padEnd(3, '0').slice(0, 3));
  const mins = Number(parts[parts.length - 2]);
  const hrs = parts.length === 3 ? Number(parts[0]) : 0;
  if (![hrs, mins, secs, ms].every(Number.isFinite)) return -1;
  return Math.round(((hrs * 3600) + (mins * 60) + secs) * 1000 + ms);
}

export function parseVttCues(vttText) {
  const blocks = String(vttText || '').replace(/\r\n/g, '\n').replace(/\r/g, '\n').split(/\n{2,}/);
  const rawCues = [];
  for (const block of blocks) {
    const lines = block.split('\n').map((l) => l.trim()).filter(Boolean);
    const timeIdx = lines.findIndex((l) => l.includes('-->'));
    if (timeIdx < 0) continue;
    const timeLine = lines[timeIdx];
    const [left, rightFull] = timeLine.split('-->');
    const right = (rightFull || '').trim().split(/\s+/)[0];
    const startMs = parseVttTimestampMs(left);
    const endMs = parseVttTimestampMs(right);
    if (startMs < 0 || endMs <= startMs) continue;
    const body = lines.slice(timeIdx + 1).join('\n').replace(/<[^>]+>/g, '');
    const text = cleanCueText(body);
    if (!text) continue;
    rawCues.push({ startMs, endMs, text });
  }
  return finalizeCues(rawCues);
}

function finalizeCues(rawCues) {
  rawCues.sort((a, b) => (a.startMs - b.startMs) || (a.endMs - b.endMs));
  const deduped = [];
  for (const cue of rawCues) {
    const prev = deduped[deduped.length - 1];
    if (prev && prev.startMs === cue.startMs && prev.text === cue.text) {
      if (cue.endMs > prev.endMs) prev.endMs = cue.endMs;
      continue;
    }
    deduped.push(cue);
  }
  return deduped;
}

export function extractCaptionCatalogFromPlayerJson(data, hl = 'en') {
  const renderer = data?.captions?.playerCaptionsTracklistRenderer;
  const rawTracks = Array.isArray(renderer?.captionTracks) ? renderer.captionTracks : [];
  const rawTrans = Array.isArray(renderer?.translationLanguages) ? renderer.translationLanguages : [];

  const seenTrack = new Set();
  const tracks = [];
  for (const t of rawTracks) {
    if (!t || typeof t !== 'object') continue;
    const baseUrl = String(t.baseUrl || '').trim();
    const langCode = String(t.languageCode || '').trim();
    if (!baseUrl || !langCode) continue;
    const kind = t.kind === 'asr' ? 'asr' : 'manual';
    const vssId = String(t.vssId || `${kind === 'asr' ? 'a.' : '.'}${langCode}`).trim();
    if (seenTrack.has(vssId)) continue;
    seenTrack.add(vssId);
    tracks.push({
      vssId,
      langCode,
      name: textFromNode(t.name) || langCode,
      kind,
      isAuto: kind === 'asr',
      isTranslatable: t.isTranslatable !== false,
      baseUrl,
    });
  }

  const hlPrimary = String(hl || 'en').toLowerCase().split('-')[0];
  tracks.sort((a, b) => {
    if (a.isAuto !== b.isAuto) return a.isAuto ? 1 : -1;
    const aMatch = a.langCode.toLowerCase().startsWith(hlPrimary) ? 1 : 0;
    const bMatch = b.langCode.toLowerCase().startsWith(hlPrimary) ? 1 : 0;
    if (aMatch !== bMatch) return bMatch - aMatch;
    return a.name.localeCompare(b.name);
  });

  const seenLang = new Set();
  const translationLanguages = [];
  for (const lang of rawTrans) {
    if (!lang || typeof lang !== 'object') continue;
    const langCode = String(lang.languageCode || '').trim();
    if (!langCode || seenLang.has(langCode)) continue;
    seenLang.add(langCode);
    translationLanguages.push({
      langCode,
      name: textFromNode(lang.languageName) || langCode,
    });
  }

  return { tracks, translationLanguages };
}

export async function fetchCaptionCatalogFromYouTube({
  videoId,
  hl = 'zh-CN',
  gl = 'US',
  visitorData = '',
  cookieHeader = '',
  fetchImpl = fetch,
}) {
  if (!VIDEO_ID_RE.test(videoId || '')) {
    throw new Error('Invalid video ID');
  }

  const clients = [
    {
      label: 'VISIONOS',
      headers: {
        'Content-Type': 'application/json',
        'User-Agent': VISIONOS_UA,
        'X-YouTube-Client-Name': '101',
        'X-YouTube-Client-Version': '1.02',
      },
      client: {
        clientName: 'VISIONOS',
        clientVersion: '1.02',
        deviceMake: 'Apple',
        deviceModel: 'RealityDevice17,1',
        osName: 'visionOS',
        osVersion: '26.5.23O471',
        hl,
        gl,
      },
    },
    {
      label: 'ANDROID',
      headers: {
        'Content-Type': 'application/json',
        'User-Agent': ANDROID_UA,
        'X-YouTube-Client-Name': '3',
        'X-YouTube-Client-Version': '20.10.38',
      },
      client: {
        clientName: 'ANDROID',
        clientVersion: '20.10.38',
        androidSdkVersion: 34,
        hl,
        gl,
      },
    },
    {
      label: 'IOS',
      headers: {
        'Content-Type': 'application/json',
        'User-Agent': IOS_UA,
        'X-YouTube-Client-Name': '5',
        'X-YouTube-Client-Version': '21.26.4',
      },
      client: {
        clientName: 'IOS',
        clientVersion: '21.26.4',
        deviceMake: 'Apple',
        deviceModel: 'iPhone16,2',
        osName: 'iPhone',
        osVersion: '18.3.2.22D82',
        hl,
        gl,
      },
    },
  ];

  let bestEmpty = null;
  for (const cfg of clients) {
    try {
      const headers = { ...cfg.headers };
      const client = { ...cfg.client };
      if (visitorData) {
        headers['X-Goog-Visitor-Id'] = visitorData;
        client.visitorData = visitorData;
      }
      if (cookieHeader && cfg.label !== 'VISIONOS') {
        headers['Cookie'] = cookieHeader;
      }
      const resp = await fetchImpl('https://www.youtube.com/youtubei/v1/player?prettyPrint=false', {
        method: 'POST',
        headers,
        body: JSON.stringify({
          videoId,
          context: { client },
          contentCheckOk: true,
          racyCheckOk: true,
        }),
        signal: AbortSignal.timeout(10_000),
      });
      if (!resp.ok) {
        try { await resp.body?.cancel(); } catch (_) {}
        continue;
      }
      const data = await resp.json();
      const catalog = extractCaptionCatalogFromPlayerJson(data, hl);
      if (catalog.tracks.length > 0) {
        return catalog;
      }
      if (!bestEmpty && data?.playabilityStatus?.status === 'OK') {
        bestEmpty = catalog;
        break;
      }
    } catch (_) {
      // Try next InnerTube client
    }
  }

  return bestEmpty || { tracks: [], translationLanguages: [] };
}

function isAllowedTimedTextUrl(rawUrl) {
  try {
    const u = new URL(rawUrl);
    return u.protocol === 'https:' && /(^|\.)youtube\.com$/i.test(u.hostname) && u.pathname.includes('/timedtext');
  } catch {
    return false;
  }
}

async function fetchTimedTextCuesOnce(baseUrl, { tlang = '', cookieHeader = '', fetchImpl = fetch }) {
  if (!isAllowedTimedTextUrl(baseUrl)) {
    throw new Error('Invalid caption track URL');
  }
  const u = new URL(baseUrl);
  u.searchParams.set('fmt', 'json3');
  if (tlang) {
    u.searchParams.set('tlang', tlang);
  } else {
    u.searchParams.delete('tlang');
  }
  const headers = {
    'User-Agent': WEB_UA,
    'Referer': 'https://www.youtube.com/',
    'Accept-Language': tlang ? `${tlang},en;q=0.8` : 'en-US,en;q=0.9',
  };
  if (cookieHeader) {
    headers['Cookie'] = cookieHeader;
  }
  const resp = await fetchImpl(u.toString(), {
    headers,
    signal: AbortSignal.timeout(12_000),
  });
  if (!resp.ok) {
    try { await resp.body?.cancel(); } catch (_) {}
    return { ok: false, status: resp.status, cues: [] };
  }
  const body = await resp.text();
  if (!body || !body.trim()) {
    return { ok: false, status: 204, cues: [] };
  }
  const trimmed = body.trim();
  if (trimmed.startsWith('{')) {
    try {
      const parsed = JSON.parse(trimmed);
      const cues = parseJson3Cues(parsed);
      return { ok: cues.length > 0, status: 200, cues };
    } catch {
      return { ok: false, status: 500, cues: [] };
    }
  }
  if (trimmed.startsWith('WEBVTT')) {
    const cues = parseVttCues(trimmed);
    return { ok: cues.length > 0, status: 200, cues };
  }
  if (trimmed.startsWith('<')) {
    const cues = parseXmlCues(trimmed);
    return { ok: cues.length > 0, status: 200, cues };
  }
  return { ok: false, status: 500, cues: [] };
}

async function translateSingleBatch(lines, sl, tl, fetchImpl, depth = 0) {
  if (lines.length === 0) return [];
  const sanitized = lines.map((line) => String(line || '').replace(/\r?\n/g, ' ').replace(/\s+/g, ' ').trim() || ' ');
  const form = new URLSearchParams({ q: sanitized.join('\n') });
  const url = `https://translate.googleapis.com/translate_a/single?client=gtx&sl=${encodeURIComponent(sl)}&tl=${encodeURIComponent(tl)}&dt=t`;
  const resp = await fetchImpl(url, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/x-www-form-urlencoded;charset=UTF-8',
      'User-Agent': VISIONOS_UA,
    },
    body: form.toString(),
    signal: AbortSignal.timeout(12_000),
  });
  if (!resp.ok) {
    try { await resp.body?.cancel(); } catch (_) {}
    throw new Error(`Translation upstream HTTP ${resp.status}`);
  }
  const data = await resp.json();
  const translatedFull = Array.isArray(data?.[0])
    ? data[0].map((seg) => (typeof seg?.[0] === 'string' ? seg[0] : '')).join('')
    : '';
  const outLines = translatedFull.split('\n').map((l) => l.trim());
  if (outLines.length === sanitized.length) {
    return outLines.map((l, idx) => l || sanitized[idx]);
  }
  if (sanitized.length === 1 || depth >= 4) {
    if (sanitized.length === 1) {
      return [outLines.filter(Boolean).join(' ').trim() || sanitized[0]];
    }
    // Distribute best-effort if deeply mismatched after bisection
    const fallback = [];
    for (let i = 0; i < sanitized.length; i++) {
      fallback.push(outLines[i] || sanitized[i]);
    }
    return fallback;
  }
  const mid = Math.ceil(sanitized.length / 2);
  const left = await translateSingleBatch(sanitized.slice(0, mid), sl, tl, fetchImpl, depth + 1);
  const right = await translateSingleBatch(sanitized.slice(mid), sl, tl, fetchImpl, depth + 1);
  return left.concat(right);
}

export async function translateCuesViaGoogle(cues, srcLang, targetLang, fetchImpl = fetch) {
  if (!Array.isArray(cues) || cues.length === 0) return [];
  const sl = normalizeGoogleTranslateLang(srcLang) || 'auto';
  const tl = normalizeGoogleTranslateLang(targetLang);
  if (!tl) return cues;

  const batches = [];
  let current = [];
  let currentChars = 0;
  for (let i = 0; i < cues.length; i++) {
    const line = String(cues[i]?.text || '').replace(/\r?\n/g, ' ').trim();
    if (
      current.length > 0 &&
      (current.length >= TRANSLATE_BATCH_MAX_LINES || currentChars + line.length + 1 > TRANSLATE_BATCH_MAX_CHARS)
    ) {
      batches.push(current);
      current = [];
      currentChars = 0;
    }
    current.push({ index: i, line });
    currentChars += line.length + 1;
  }
  if (current.length > 0) {
    batches.push(current);
  }

  const translatedTexts = new Array(cues.length);
  let cursor = 0;
  const workerCount = Math.min(TRANSLATE_CONCURRENCY, batches.length);
  const workers = [];
  for (let w = 0; w < workerCount; w++) {
    workers.push((async () => {
      while (cursor < batches.length) {
        const batchIdx = cursor++;
        const batch = batches[batchIdx];
        const lines = batch.map((b) => b.line);
        const resultLines = await translateSingleBatch(lines, sl, tl, fetchImpl, 0);
        for (let j = 0; j < batch.length; j++) {
          translatedTexts[batch[j].index] = resultLines[j] || batch[j].line;
        }
      }
    })());
  }
  await Promise.all(workers);

  return cues.map((cue, idx) => ({
    startMs: cue.startMs,
    endMs: cue.endMs,
    text: translatedTexts[idx] || cue.text,
  }));
}

export async function fetchCaptionCuesFromTrack({
  track,
  tlang = '',
  cookieHeader = '',
  fetchImpl = fetch,
}) {
  if (!track || !track.baseUrl) {
    throw new Error('Caption track not found');
  }
  const cleanTlang = String(tlang || '').trim();
  const wantTranslate = Boolean(cleanTlang) && !isSameLanguageCode(track.langCode, cleanTlang);

  if (wantTranslate) {
    // 1. Try YouTube native timedtext translation first (fastest when not rate-limited)
    try {
      const nativeTr = await fetchTimedTextCuesOnce(track.baseUrl, {
        tlang: cleanTlang,
        cookieHeader,
        fetchImpl,
      });
      if (nativeTr.ok && nativeTr.cues.length > 0) {
        return { translatedBy: 'youtube-timedtext', cues: nativeTr.cues };
      }
    } catch (_) {
      // Fall through to original + Google Translate batch fallback
    }
  }

  // 2. Fetch original track cues (json3 first, then classic XML fallback)
  let orig = await fetchTimedTextCuesOnce(track.baseUrl, { tlang: '', cookieHeader, fetchImpl });
  if (!orig.ok || orig.cues.length === 0) {
    // Fallback to raw baseUrl (default XML) if json3 returned empty
    const xmlResp = await fetchImpl(track.baseUrl, {
      headers: {
        'User-Agent': WEB_UA,
        'Referer': 'https://www.youtube.com/',
        ...(cookieHeader ? { Cookie: cookieHeader } : {}),
      },
      signal: AbortSignal.timeout(12_000),
    });
    if (xmlResp.ok) {
      const xmlText = await xmlResp.text();
      const xmlCues = parseXmlCues(xmlText);
      if (xmlCues.length > 0) {
        orig = { ok: true, status: 200, cues: xmlCues };
      }
    }
  }

  if (!orig.ok || orig.cues.length === 0) {
    throw new Error(`Caption track empty or unavailable (HTTP ${orig.status})`);
  }

  if (!wantTranslate) {
    return { translatedBy: 'none', cues: orig.cues };
  }

  // 3. Resilient Google Translate batch fallback when YouTube timedtext?tlang= returns 429 on VPS IPs
  const translatedCues = await translateCuesViaGoogle(orig.cues, track.langCode || 'auto', cleanTlang, fetchImpl);
  return { translatedBy: 'google-translate', cues: translatedCues };
}

const MAX_TEXT_TRANSLATE_CACHE = 500;
const TEXT_TRANSLATE_TTL_MS = 30 * 60_000;
const textTranslateCache = new Map();

export function sweepExpiredTranslateCache(now = Date.now()) {
  let evicted = 0;
  for (const [key, entry] of Array.from(textTranslateCache.entries())) {
    if (!entry || now - (entry.at || 0) >= TEXT_TRANSLATE_TTL_MS) {
      textTranslateCache.delete(key);
      evicted++;
    }
  }
  return evicted;
}

export async function translateTextViaGoogle({
  text,
  sourceLang = 'auto',
  targetLang,
  fetchImpl = fetch,
}) {
  const rawText = String(text || '').slice(0, 4800);
  const tl = normalizeGoogleTranslateLang(targetLang);
  const sl = normalizeGoogleTranslateLang(sourceLang) || 'auto';
  if (!rawText.trim() || !tl) {
    return { translatedText: rawText, detectedSourceLang: '', translatedBy: 'none' };
  }
  const cacheKey = `${sl}|${tl}|${rawText}`;
  const cached = textTranslateCache.get(cacheKey);
  if (cached && Date.now() - cached.at < TEXT_TRANSLATE_TTL_MS) {
    textTranslateCache.delete(cacheKey);
    textTranslateCache.set(cacheKey, cached);
    return {
      translatedText: cached.translatedText,
      detectedSourceLang: cached.detectedSourceLang,
      translatedBy: 'google-translate',
    };
  }
  const form = new URLSearchParams({ q: rawText });
  const url = `https://translate.googleapis.com/translate_a/single?client=gtx&sl=${encodeURIComponent(sl)}&tl=${encodeURIComponent(tl)}&dt=t`;
  const resp = await fetchImpl(url, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/x-www-form-urlencoded;charset=UTF-8',
      'User-Agent': VISIONOS_UA,
    },
    body: form.toString(),
    signal: AbortSignal.timeout(12_000),
  });
  if (!resp.ok) {
    try { await resp.body?.cancel(); } catch (_) {}
    throw new Error(`Translation upstream HTTP ${resp.status}`);
  }
  const data = await resp.json();
  const translatedText = Array.isArray(data?.[0])
    ? data[0].map((seg) => (typeof seg?.[0] === 'string' ? seg[0] : '')).join('')
    : '';
  const detectedSourceLang = typeof data?.[2] === 'string' ? data[2] : '';
  const finalText = translatedText || rawText;
  if (textTranslateCache.has(cacheKey)) {
    textTranslateCache.delete(cacheKey);
  }
  textTranslateCache.set(cacheKey, {
    at: Date.now(),
    translatedText: finalText,
    detectedSourceLang,
  });
  while (textTranslateCache.size > MAX_TEXT_TRANSLATE_CACHE) {
    const oldest = textTranslateCache.keys().next().value;
    if (oldest === undefined) break;
    textTranslateCache.delete(oldest);
  }
  return {
    translatedText: finalText,
    detectedSourceLang,
    translatedBy: 'google-translate',
  };
}

const ALLOWED_BING_HOSTS = new Set(['bing.com', 'www.bing.com', 'global.bing.com', 'cn.bing.com']);
const BING_DEFAULT_ORIGIN = 'https://www.bing.com';
const BING_DEFAULT_PAGE_URL = 'https://www.bing.com/translator';
const BING_DEFAULT_IID = 'translator.5023';
const BING_MIN_TTL_MS = 5 * 60_000;
const BING_MAX_TTL_MS = 45 * 60_000;
const BING_FALLBACK_TTL_MS = 15 * 60_000;
const BING_DESKTOP_UA =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/132.0.0.0 Safari/537.36';

let cachedBingSession = null;
let bingSessionPromise = null;

function isAllowedBingUrl(rawUrl) {
  try {
    const u = new URL(String(rawUrl || '').trim());
    return u.protocol === 'https:' && ALLOWED_BING_HOSTS.has(u.hostname.toLowerCase().replace(/\.+$/, ''));
  } catch {
    return false;
  }
}

function normalizeBingOrigin(rawUrl) {
  try {
    const u = new URL(String(rawUrl || '').trim());
    const h = u.hostname.toLowerCase().replace(/\.+$/, '');
    if (u.protocol === 'https:' && ALLOWED_BING_HOSTS.has(h)) {
      return `https://${h}`;
    }
  } catch {}
  return BING_DEFAULT_ORIGIN;
}

function normalizeBingLang(raw) {
  const clean = String(raw || '').trim();
  if (!clean) return '';
  const low = clean.toLowerCase();
  if (low === 'auto' || low === 'auto-detect') return 'auto-detect';
  if (low === 'zh-cn' || low === 'zh-sg' || low === 'zh-hans' || low === 'zh') return 'zh-Hans';
  if (low === 'zh-tw' || low === 'zh-hk' || low === 'zh-mo' || low === 'zh-hant') return 'zh-Hant';
  return clean.split('-')[0].toLowerCase() === 'en' ? 'en' : clean;
}

function extractSetCookieLines(headers) {
  if (!headers) return [];
  if (typeof headers.getSetCookie === 'function') {
    const list = headers.getSetCookie();
    if (Array.isArray(list)) return list.map(String);
  }
  const raw = typeof headers.get === 'function' ? headers.get('set-cookie') : headers['set-cookie'];
  if (!raw) return [];
  if (Array.isArray(raw)) return raw.map(String);
  return String(raw).split(/\r?\n|,(?=\s*[A-Za-z0-9_.-]+=)/);
}

function mergeCookieHeader(existing, headers) {
  const cookies = {};
  if (existing) {
    for (const part of String(existing).split(';')) {
      const p = part.trim();
      const eq = p.indexOf('=');
      if (eq > 0) {
        const k = p.slice(0, eq).trim();
        const v = p.slice(eq + 1).trim();
        if (k && v) cookies[k] = v;
      }
    }
  }
  for (const line of extractSetCookieLines(headers)) {
    const pair = line.split(';')[0].trim();
    const eq = pair.indexOf('=');
    if (eq <= 0) continue;
    const name = pair.slice(0, eq).trim();
    const val = pair.slice(eq + 1).trim();
    if (!name) continue;
    if (!val || val === '""' || val.toLowerCase() === 'deleted') {
      delete cookies[name];
    } else {
      cookies[name] = val;
    }
  }
  return Object.entries(cookies).map(([k, v]) => `${k}=${v}`).join('; ');
}

function parseBingSessionHtml(html, origin, nowMs, cookieHeader) {
  const src = String(html || '');
  if (src.length < 200) return null;
  const igMatch = /IG\s*:\s*["']([A-Za-z0-9_-]{16,64})["']/.exec(src);
  const paramsMatch = /params_AbusePreventionHelper\s*=\s*\[\s*(\d+)\s*,\s*["']([^"']+)["']\s*,\s*(\d+)\s*\]/.exec(src);
  if (!igMatch?.[1] || !paramsMatch?.[1] || !paramsMatch?.[2]) return null;
  const iidMatch = /data-iid\s*=\s*["']([A-Za-z0-9._-]+)["']/i.exec(src);
  const rawTtl = Number(paramsMatch[3]);
  const ttlMs = Number.isFinite(rawTtl) && rawTtl > 0
    ? Math.max(BING_MIN_TTL_MS, Math.min(BING_MAX_TTL_MS, Math.floor(rawTtl * 0.85)))
    : BING_FALLBACK_TTL_MS;
  return {
    origin: normalizeBingOrigin(origin),
    ig: igMatch[1],
    iid: iidMatch?.[1] || BING_DEFAULT_IID,
    key: paramsMatch[1],
    token: paramsMatch[2],
    expiresAtMs: nowMs + ttlMs,
    cookieHeader: cookieHeader || '',
    reqSeq: 0,
  };
}

function isBingSessionError(rawText) {
  const trimmed = String(rawText || '').trim();
  if (!trimmed.startsWith('{')) return false;
  try {
    const obj = JSON.parse(trimmed);
    if (!obj || typeof obj !== 'object') return false;
    if (obj.ShowCaptcha === true || obj.showCaptcha === true) return false;
    const sc = Number(obj.statusCode ?? obj.StatusCode ?? 0);
    return sc === 205 || sc === 400 || sc === 401 || sc === 403;
  } catch {
    return false;
  }
}

async function fetchBingSession(failedSession, fetchImpl) {
  if (cachedBingSession && cachedBingSession !== failedSession && Date.now() < cachedBingSession.expiresAtMs) {
    return cachedBingSession;
  }
  if (bingSessionPromise && !failedSession) {
    return await bingSessionPromise;
  }
  const work = (async () => {
    let currentUrl = BING_DEFAULT_PAGE_URL;
    let cookieHeader = '';
    for (let hop = 0; hop < 3; hop++) {
      if (!isAllowedBingUrl(currentUrl)) return null;
      const headers = {
        Accept: 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'en-US,en;q=0.9',
        'User-Agent': BING_DESKTOP_UA,
      };
      if (cookieHeader) headers.Cookie = cookieHeader;
      const resp = await fetchImpl(currentUrl, {
        method: 'GET',
        headers,
        redirect: 'manual',
        signal: AbortSignal.timeout(10_000),
      });
      cookieHeader = mergeCookieHeader(cookieHeader, resp.headers);
      if (resp.status >= 300 && resp.status < 400) {
        const loc = resp.headers?.get?.('location') || '';
        try { await resp.body?.cancel(); } catch (_) {}
        if (!loc) return null;
        let nextUrl = '';
        try { nextUrl = new URL(loc, currentUrl).toString(); } catch { return null; }
        if (!isAllowedBingUrl(nextUrl)) return null;
        currentUrl = nextUrl;
        continue;
      }
      if (!resp.ok) {
        try { await resp.body?.cancel(); } catch (_) {}
        return null;
      }
      const html = await resp.text();
      if (html.length > 2 * 1024 * 1024) return null;
      const session = parseBingSessionHtml(html, currentUrl, Date.now(), cookieHeader);
      if (session) {
        cachedBingSession = session;
        return session;
      }
      return null;
    }
    return null;
  })();
  bingSessionPromise = work;
  try {
    return await work;
  } finally {
    if (bingSessionPromise === work) {
      bingSessionPromise = null;
    }
  }
}

export async function translateTextViaBing({
  text,
  sourceLang = 'auto',
  targetLang,
  fetchImpl = fetch,
}) {
  const rawText = String(text || '').slice(0, 4800);
  const tl = normalizeBingLang(targetLang);
  const sl = normalizeBingLang(sourceLang) || 'auto-detect';
  if (!rawText.trim() || !tl) {
    return { translatedText: rawText, detectedSourceLang: '', translatedBy: 'none' };
  }
  const cacheKey = `bing|${sl}|${tl}|${rawText}`;
  const cached = textTranslateCache.get(cacheKey);
  if (cached && Date.now() - cached.at < TEXT_TRANSLATE_TTL_MS) {
    textTranslateCache.delete(cacheKey);
    textTranslateCache.set(cacheKey, cached);
    return {
      translatedText: cached.translatedText,
      detectedSourceLang: cached.detectedSourceLang,
      translatedBy: 'microsoft-translate',
    };
  }
  let failedSession = null;
  for (let attempt = 0; attempt < 2; attempt++) {
    const session = await fetchBingSession(failedSession, fetchImpl);
    if (!session) {
      throw new Error('Microsoft Translator session unavailable');
    }
    session.reqSeq = Math.min(999, (session.reqSeq || 0) + 1);
    const url = `${normalizeBingOrigin(session.origin)}/ttranslatev3?isVertical=1&&IG=${encodeURIComponent(session.ig)}&IID=${encodeURIComponent(session.iid)}.${session.reqSeq}`;
    const body = `fromLang=${encodeURIComponent(sl)}&to=${encodeURIComponent(tl)}&text=${encodeURIComponent(rawText)}&key=${encodeURIComponent(session.key)}&token=${encodeURIComponent(session.token)}&tryFetchingGenderDebiasedTranslations=true`;
    const headers = {
      'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
      Accept: 'application/json, text/plain, */*',
      Origin: session.origin,
      Referer: `${session.origin}/translator`,
      'User-Agent': BING_DESKTOP_UA,
    };
    if (session.cookieHeader) headers.Cookie = session.cookieHeader;
    const resp = await fetchImpl(url, {
      method: 'POST',
      headers,
      body,
      redirect: 'manual',
      signal: AbortSignal.timeout(12_000),
    });
    session.cookieHeader = mergeCookieHeader(session.cookieHeader, resp.headers);
    const rawBody = await resp.text();
    if (resp.ok) {
      let parsed = null;
      try { parsed = JSON.parse(rawBody); } catch {}
      const first = Array.isArray(parsed) ? parsed[0] : null;
      const tr0 = first && Array.isArray(first.translations) ? first.translations[0] : null;
      const out = tr0 && typeof tr0.text === 'string' ? tr0.text.trim() : '';
      const detected = typeof first?.detectedLanguage?.language === 'string' ? first.detectedLanguage.language : '';
      if (out) {
        if (textTranslateCache.has(cacheKey)) {
          textTranslateCache.delete(cacheKey);
        }
        textTranslateCache.set(cacheKey, {
          at: Date.now(),
          translatedText: out,
          detectedSourceLang: detected,
        });
        while (textTranslateCache.size > MAX_TEXT_TRANSLATE_CACHE) {
          const oldest = textTranslateCache.keys().next().value;
          if (oldest === undefined) break;
          textTranslateCache.delete(oldest);
        }
        return {
          translatedText: out,
          detectedSourceLang: detected,
          translatedBy: 'microsoft-translate',
        };
      }
      if (parsed && (parsed.ShowCaptcha === true || parsed.showCaptcha === true)) {
        throw new Error('Microsoft Translator verification required');
      }
      if (attempt === 0 && isBingSessionError(rawBody)) {
        failedSession = session;
        if (cachedBingSession === session) cachedBingSession = null;
        continue;
      }
      throw new Error('Microsoft Translator returned empty result');
    }
    if (attempt === 0 && (resp.status === 400 || resp.status === 401 || resp.status === 403)) {
      failedSession = session;
      if (cachedBingSession === session) cachedBingSession = null;
      continue;
    }
    throw new Error(`Microsoft Translator HTTP ${resp.status}`);
  }
  throw new Error('Microsoft Translator failed');
}
