import test from 'node:test';
import assert from 'node:assert/strict';
import {
  extractCaptionCatalogFromPlayerJson,
  fetchCaptionCuesFromTrack,
  isSameLanguageCode,
  normalizeGoogleTranslateLang,
  parseJson3Cues,
  parseVttCues,
  parseXmlCues,
  translateCuesViaGoogle,
  translateTextViaGoogle,
} from '../src/captions.mjs';

test('normalizeGoogleTranslateLang and isSameLanguageCode distinguish Simplified vs Traditional Chinese', () => {
  assert.equal(normalizeGoogleTranslateLang('zh-Hans'), 'zh-CN');
  assert.equal(normalizeGoogleTranslateLang('zh-Hant'), 'zh-TW');
  assert.equal(normalizeGoogleTranslateLang('he'), 'iw');
  assert.equal(isSameLanguageCode('zh-Hans', 'zh-CN'), true);
  assert.equal(isSameLanguageCode('zh-Hans', 'zh-Hant'), false);
  assert.equal(isSameLanguageCode('en', 'en-US'), true);
  assert.equal(isSameLanguageCode('en', 'ja'), false);
});

test('parseJson3Cues skips ASR window defs and newline-only append events while preserving timestamps', () => {
  const sample = {
    events: [
      { tStartMs: 0, dDurationMs: 211879, id: 1, wpWinPosId: 1 },
      { tStartMs: 320, dDurationMs: 2000, wWinId: 1, segs: [{ utf8: '[Music]' }] },
      { tStartMs: 18790, wWinId: 1, aAppend: 1, segs: [{ utf8: '\n' }] },
      {
        tStartMs: 18800,
        dDurationMs: 7160,
        wWinId: 1,
        segs: [
          { utf8: "We're" },
          { utf8: ' no', tOffsetMs: 239 },
          { utf8: ' strangers &amp; friends', tOffsetMs: 559 },
        ],
      },
      { tStartMs: 21800, dDurationMs: 4000, wWinId: 1, segs: [{ utf8: 'love.' }] },
    ],
  };
  const cues = parseJson3Cues(sample);
  assert.equal(cues.length, 3);
  assert.deepEqual(cues[0], { startMs: 320, endMs: 2320, text: '[Music]' });
  assert.deepEqual(cues[1], { startMs: 18800, endMs: 25960, text: "We're no strangers & friends" });
  assert.deepEqual(cues[2], { startMs: 21800, endMs: 25800, text: 'love.' });
});

test('parseXmlCues parses both srv3 <p> and classic <text> formats', () => {
  const srv3 = '<timedtext><body><p t="1200" d="2500"><s>Hello </s><s>world&#39;s</s></p></body></timedtext>';
  const cues1 = parseXmlCues(srv3);
  assert.deepEqual(cues1, [{ startMs: 1200, endMs: 3700, text: "Hello world's" }]);

  const classic = '<transcript><text start="2.5" dur="3.1">Line &quot;A&quot;\nLine B</text></transcript>';
  const cues2 = parseXmlCues(classic);
  assert.deepEqual(cues2, [{ startMs: 2500, endMs: 5600, text: 'Line "A"\nLine B' }]);
});

test('parseVttCues parses WebVTT cues and strips inline tags', () => {
  const vtt = 'WEBVTT\n\n00:01.250 --> 00:03.500\n<c>Hello</c> <00:02.000>world\n\n01:00:00.000 --> 01:00:02.000\nHour cue';
  const cues = parseVttCues(vtt);
  assert.deepEqual(cues, [
    { startMs: 1250, endMs: 3500, text: 'Hello world' },
    { startMs: 3600000, endMs: 3602000, text: 'Hour cue' },
  ]);
});

test('extractCaptionCatalogFromPlayerJson sorts manual tracks before ASR and prioritizes UI language', () => {
  const catalog = extractCaptionCatalogFromPlayerJson(
    {
      captions: {
        playerCaptionsTracklistRenderer: {
          captionTracks: [
            { vssId: 'a.en', languageCode: 'en', kind: 'asr', name: { simpleText: '英语 (自动生成)' }, baseUrl: 'https://www.youtube.com/api/timedtext?v=abc&lang=en', isTranslatable: true },
            { vssId: '.en', languageCode: 'en', name: { simpleText: '英语' }, baseUrl: 'https://www.youtube.com/api/timedtext?v=abc&lang=en', isTranslatable: true },
            { vssId: '.zh-Hans', languageCode: 'zh-Hans', name: { runs: [{ text: '中文（简体）' }] }, baseUrl: 'https://www.youtube.com/api/timedtext?v=abc&lang=zh-Hans', isTranslatable: true },
          ],
          translationLanguages: [
            { languageCode: 'zh-Hans', languageName: { simpleText: '中文（简体）' } },
            { languageCode: 'en', languageName: { simpleText: '英语' } },
          ],
        },
      },
    },
    'zh-CN'
  );
  assert.deepEqual(
    catalog.tracks.map((t) => t.vssId),
    ['.zh-Hans', '.en', 'a.en']
  );
  assert.equal(catalog.tracks[0].isAuto, false);
  assert.equal(catalog.tracks[2].isAuto, true);
  assert.equal(catalog.translationLanguages.length, 2);
});

test('fetchCaptionCuesFromTrack falls back to Google Translate when YouTube timedtext?tlang= returns 429', async () => {
  const calls = [];
  const mockFetch = async (url, opts) => {
    calls.push({ url, method: opts?.method || 'GET' });
    if (url.includes('/api/timedtext') && url.includes('tlang=zh-Hans')) {
      return { ok: false, status: 429, text: async () => '<html>Sorry</html>' };
    }
    if (url.includes('/api/timedtext')) {
      return {
        ok: true,
        status: 200,
        text: async () =>
          JSON.stringify({
            events: [
              { tStartMs: 1000, dDurationMs: 2000, segs: [{ utf8: 'Hello world' }] },
              { tStartMs: 3500, dDurationMs: 2500, segs: [{ utf8: 'Goodbye' }] },
            ],
          }),
      };
    }
    if (url.includes('translate.googleapis.com')) {
      assert.equal(opts.method, 'POST');
      assert.match(url, /tl=zh-CN/);
      return {
        ok: true,
        status: 200,
        json: async () => [[['你好世界\n', 'Hello world\n'], ['再见', 'Goodbye']]],
      };
    }
    throw new Error('Unexpected fetch: ' + url);
  };

  const res = await fetchCaptionCuesFromTrack({
    track: {
      vssId: '.en',
      langCode: 'en',
      baseUrl: 'https://www.youtube.com/api/timedtext?v=dQw4w9WgXcQ&lang=en',
    },
    tlang: 'zh-Hans',
    fetchImpl: mockFetch,
  });

  assert.equal(res.translatedBy, 'google-translate');
  assert.deepEqual(res.cues, [
    { startMs: 1000, endMs: 3000, text: '你好世界' },
    { startMs: 3500, endMs: 6000, text: '再见' },
  ]);
  assert.equal(calls.length, 3);
});

test('translateCuesViaGoogle bisects batch when translator returns mismatched line count', async () => {
  const mockFetch = async (_url, opts) => {
    const q = new URLSearchParams(opts.body).get('q') || '';
    const parts = q.split('\n');
    if (parts.length > 1) {
      // Simulate a line merge mismatch on multi-line batch
      return {
        ok: true,
        status: 200,
        json: async () => [[['MERGED_ONLY_ONE_LINE', q]]],
      };
    }
    return {
      ok: true,
      status: 200,
      json: async () => [[[`TR:${parts[0]}`, parts[0]]]],
    };
  };

  const translated = await translateCuesViaGoogle(
    [
      { startMs: 0, endMs: 1000, text: 'First' },
      { startMs: 1000, endMs: 2000, text: 'Second' },
    ],
    'en',
    'zh-Hans',
    mockFetch
  );
  assert.deepEqual(translated, [
    { startMs: 0, endMs: 1000, text: 'TR:First' },
    { startMs: 1000, endMs: 2000, text: 'TR:Second' },
  ]);
});

test('translateTextViaGoogle preserves newlines, reports detectedSourceLang, and caches repeated calls', async () => {
  let fetchCalls = 0;
  const mockFetch = async (_url, opts) => {
    fetchCalls++;
    const q = new URLSearchParams(opts.body).get('q') || '';
    return {
      ok: true,
      status: 200,
      json: async () => [[['第一行\n', 'Line 1\n'], ['第二行', 'Line 2']], null, 'en'],
    };
  };

  const r1 = await translateTextViaGoogle({
    text: 'Line 1\nLine 2',
    targetLang: 'zh-Hans',
    fetchImpl: mockFetch,
  });
  assert.equal(r1.translatedText, '第一行\n第二行');
  assert.equal(r1.detectedSourceLang, 'en');
  assert.equal(r1.translatedBy, 'google-translate');
  assert.equal(fetchCalls, 1);

  const r2 = await translateTextViaGoogle({
    text: 'Line 1\nLine 2',
    targetLang: 'zh-Hans',
    fetchImpl: mockFetch,
  });
  assert.equal(r2.translatedText, '第一行\n第二行');
  assert.equal(fetchCalls, 1);
});
