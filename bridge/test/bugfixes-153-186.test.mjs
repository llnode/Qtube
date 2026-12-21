import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import vm from 'node:vm';
import { stripTypeScriptTypes } from 'node:module';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { FastTvSolver } from '../src/fastTvSolver.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const BRIDGE_DIR = path.resolve(__dirname, '..');
const REPO_ROOT = path.resolve(BRIDGE_DIR, '..');

function readRepo(relPath) {
  return fs.readFileSync(path.join(REPO_ROOT, relPath), 'utf8');
}

function runWithYoutubeiMock(scriptBody) {
  const mockDir = fs.mkdtempSync(path.join(os.tmpdir(), 'qtube-153-mock-'));
  const hookPath = path.join(mockDir, 'mock-youtubei.mjs');
  fs.writeFileSync(
    hookPath,
    `import { registerHooks } from 'node:module';
const mockSrc = 'export class Innertube { static async create() { return {}; } } export const Log = { Level: { NONE: 0 }, setLevel() {} };';
registerHooks({
  resolve(specifier, ctx, next) {
    if (specifier === 'youtubei.js') {
      return { shortCircuit: true, url: 'data:text/javascript,' + encodeURIComponent(mockSrc) };
    }
    return next(specifier, ctx);
  }
});
`,
    'utf8'
  );
  try {
    return execFileSync(process.execPath, [`--import=${hookPath}`, '--input-type=module', '-e', scriptBody], {
      cwd: BRIDGE_DIR,
      encoding: 'utf8',
      timeout: 15_000
    }).trim();
  } finally {
    fs.rmSync(mockDir, { recursive: true, force: true });
  }
}

test('FastTvSolver uses progressive cooldown (60s -> 120s -> 300s) and resets on clear', () => {
  const solver = new FastTvSolver(os.tmpdir());
  solver._coolDownClient('VISIONOS', 'Sign in to confirm you are not a bot');
  const first = solver.clientCooldownUntil.get('VISIONOS') - Date.now();
  assert.ok(first > 45_000 && first <= 61_000, `expected ~60s cooldown, got ${first}ms`);

  solver._coolDownClient('VISIONOS', 'bot again');
  const second = solver.clientCooldownUntil.get('VISIONOS') - Date.now();
  assert.ok(second > 105_000 && second <= 121_000, `expected ~120s cooldown, got ${second}ms`);

  solver._coolDownClient('VISIONOS', 'bot third');
  const third = solver.clientCooldownUntil.get('VISIONOS') - Date.now();
  assert.ok(third > 285_000 && third <= 301_000, `expected ~300s cooldown, got ${third}ms`);

  solver._clearClientCooldown('VISIONOS');
  assert.equal(solver._isClientCooledDown('VISIONOS'), false);
  solver._coolDownClient('VISIONOS', 'after reset');
  const afterReset = solver.clientCooldownUntil.get('VISIONOS') - Date.now();
  assert.ok(afterReset > 45_000 && afterReset <= 61_000, `expected reset to ~60s, got ${afterReset}ms`);
});

test('FastTvSolver prewarms tcl alongside tv and prefers stereo AAC-LC over ec-3/ac-3', () => {
  const solver = new FastTvSolver(os.tmpdir());
  const warmed = [];
  solver._ensureVisitorData = async () => '';
  solver._ensureReady = async (variant) => {
    warmed.push(variant);
    return null;
  };
  solver.warmup();
  assert.deepEqual(warmed.sort(), ['tcl', 'tv']);

  const built = solver._buildStreamResult(
    'dQw4w9WgXcQ',
    {
      videoDetails: { title: 'Audio Test', author: 'Test', lengthSeconds: '120' },
      streamingData: {
        adaptiveFormats: [
          {
            itag: 18,
            mimeType: 'video/mp4; codecs="avc1.4d401f"',
            height: 720,
            width: 1280,
            fps: 30,
            bitrate: 1500000,
            url: 'https://rr1---sn.googlevideo.com/videoplayback?v=1'
          },
          {
            itag: 328,
            mimeType: 'audio/mp4; codecs="ec-3"',
            bitrate: 384000,
            audioTrack: { audioIsDefault: true },
            url: 'https://rr1---sn.googlevideo.com/videoplayback?a=ec3'
          },
          {
            itag: 251,
            mimeType: 'audio/webm; codecs="opus"',
            bitrate: 160000,
            audioTrack: { audioIsDefault: true },
            url: 'https://rr1---sn.googlevideo.com/videoplayback?a=opus'
          },
          {
            itag: 140,
            mimeType: 'audio/mp4; codecs="mp4a.40.2"',
            bitrate: 128000,
            audioTrack: { audioIsDefault: true },
            url: 'https://rr1---sn.googlevideo.com/videoplayback?a=aac'
          }
        ],
        formats: []
      }
    },
    1080,
    'test',
    null
  );
  assert.ok(built);
  assert.equal(built.result.audioUrl, 'https://rr1---sn.googlevideo.com/videoplayback?a=aac');
});

test('FastTvSolver caps parallel alt-audio late-byte probes to 2 tracks', async () => {
  const solver = new FastTvSolver(os.tmpdir());
  const probed = [];
  solver._probeSingleByte = async (url) => {
    probed.push(url);
    if (url.includes('v=1')) return 206;
    if (url.includes('a=alt2')) return 206;
    return 403;
  };
  const built = {
    result: {
      isLive: false,
      durationSec: 200,
      videoUrl: 'https://rr1---sn.googlevideo.com/videoplayback?v=1&clen=5000000',
      audioUrl: 'https://rr1---sn.googlevideo.com/videoplayback?a=main&clen=2000000',
      formats: [{ audioUrl: 'https://rr1---sn.googlevideo.com/videoplayback?a=main&clen=2000000', acodec: 'audio/mp4' }]
    },
    audioCandidates: [
      { itag: 140, url: 'https://rr1---sn.googlevideo.com/videoplayback?a=main&clen=2000000', mimeType: 'audio/mp4' },
      { itag: 251, url: 'https://rr1---sn.googlevideo.com/videoplayback?a=alt1&clen=2000000', mimeType: 'audio/webm' },
      { itag: 250, url: 'https://rr1---sn.googlevideo.com/videoplayback?a=alt2&clen=2000000', mimeType: 'audio/webm' },
      { itag: 249, url: 'https://rr1---sn.googlevideo.com/videoplayback?a=alt3&clen=2000000', mimeType: 'audio/webm' },
      { itag: 139, url: 'https://rr1---sn.googlevideo.com/videoplayback?a=alt4&clen=2000000', mimeType: 'audio/mp4' }
    ]
  };
  const ok = await solver._verifyVodPastCutoff(built, { key: 'TEST', ua: 'ua', sendWebOrigin: false, useCookie: false }, '');
  assert.equal(ok, true);
  assert.ok(built.result.audioUrl.includes('a=alt2'));
  assert.equal(probed.some(u => u.includes('alt3') || u.includes('alt4')), false);
});

test('YouTubeEngine skips duplicate VISIONOS fallback when cooled down and bounds watch comments wait', () => {
  const out = runWithYoutubeiMock(`
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { YouTubeEngine } from './src/youtubeEngine.mjs';

const dataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'qtube-eng-153-'));
try {
  const engine = new YouTubeEngine(dataDir);
  let visionCalls = 0;
  engine.fastTvSolver.resolve = async () => null;
  engine.fastTvSolver._coolDownClient('VISIONOS', 'bot-check');
  engine._resolveViaVisionOs = async () => {
    visionCalls++;
    return null;
  };
  const res = await engine.resolveStream({ id: 'dQw4w9WgXcQ', maxHeight: 1080, forceRefresh: true, fastOnly: true });
  assert.equal(res, null);
  assert.equal(visionCalls, 0);

  let releaseTimer;
  engine.getCommentsPage = () => new Promise((resolve) => {
    releaseTimer = setTimeout(() => resolve({ comments: [], commentCount: '1', continuation: '', hasMore: false, canComment: false }), 10_000);
    if (releaseTimer.unref) releaseTimer.unref();
  });
  engine._getClient = async () => ({
    getInfo: async () => ({
      basic_info: { title: 'Fast Meta', short_description: 'Desc text', author: 'Ch', view_count: 100, like_count: 10 },
      primary_info: {},
      secondary_info: {},
      watch_next_feed: []
    })
  });
  const t0 = Date.now();
  const watch = await engine.getWatchDetails({ id: 'dQw4w9WgXcQ', hl: 'en', gl: 'US' });
  const elapsed = Date.now() - t0;
  if (releaseTimer) clearTimeout(releaseTimer);
  assert.equal(watch.title, 'Fast Meta');
  assert.equal(watch.description, 'Desc text');
  assert.ok(elapsed < 3500, 'watch waited too long on comments: ' + elapsed + 'ms');
  console.log('OK');
} finally {
  fs.rmSync(dataDir, { recursive: true, force: true });
}
`);
  assert.equal(out.split('\n').pop(), 'OK');
});

test('LocalApiHelpers scoreAudioCandidate ranks stereo AAC-LC above opus and ec-3/ac-3', () => {
  const src = readRepo('entry/src/main/ets/player/LocalApiHelpers.ets');
  const start = src.indexOf('export function scoreAudioCandidate(');
  const end = src.indexOf('\nexport function scoreVideoCandidate(', start);
  assert.ok(start >= 0 && end > start);
  const js = stripTypeScriptTypes(src.slice(start, end).replace('export function', 'function'));
  const ctx = vm.createContext({});
  const scoreAudioCandidate = vm.runInContext(`${js}\nscoreAudioCandidate`, ctx);
  const aac = scoreAudioCandidate(true, true, 'audio/mp4; codecs="mp4a.40.2"', 'mp4a.40.2', 128000);
  const opus = scoreAudioCandidate(true, true, 'audio/webm; codecs="opus"', 'opus', 160000);
  const ec3 = scoreAudioCandidate(true, true, 'audio/mp4; codecs="ec-3"', 'ec-3', 384000);
  assert.ok(aac > opus, `expected AAC (${aac}) > Opus (${opus})`);
  assert.ok(opus > ec3, `expected Opus (${opus}) > E-AC-3 (${ec3})`);
});

test('All 13 UI locale JSON files parse cleanly and include new keys for BUG-000183/170/155', () => {
  const dir = path.join(REPO_ROOT, 'entry/src/main/resources/rawfile/ui-locales');
  const files = fs.readdirSync(dir).filter(f => f.endsWith('.json')).sort();
  assert.equal(files.length, 13);
  const required = [
    '韩国',
    'WLAN 默认清晰度',
    '移动数据默认清晰度',
    '按当前网络自动选择默认清晰度（无法识别网络时回退通用默认）。',
    '在订阅页隐藏 Shorts',
    '隐藏 Shorts',
    '开启后订阅页将过滤 Shorts 短视频。'
  ];
  for (const f of files) {
    const parsed = JSON.parse(fs.readFileSync(path.join(dir, f), 'utf8'));
    for (const k of required) {
      assert.equal(typeof parsed[k], 'string', `missing key "${k}" in ${f}`);
      assert.ok(parsed[k].trim().length > 0, `empty key "${k}" in ${f}`);
    }
  }
  const ko = JSON.parse(fs.readFileSync(path.join(dir, 'ko-KR.json'), 'utf8'));
  assert.equal(ko['韩国'], '대한민국');
});

test('Client-side regression invariants across audio, UI, search, regions, and watch decoupling', () => {
  const proxySrc = readRepo('entry/src/main/ets/player/LocalMediaProxy.ets');
  assert.ok(proxySrc.includes('const MAX_ENTRIES = 1024;'));
  assert.ok(proxySrc.includes('segmentEntries: Map<string, LocalProxyEntry>'));
  assert.ok(proxySrc.includes('static hasProxyUrl(proxyUrl: string): boolean'));
  assert.ok(proxySrc.includes('chunkStart > 0 ? httpStatus === 206'));
  assert.equal(proxySrc.includes("conn.off('message')"), false);

  const solverSrc = readRepo('entry/src/main/ets/player/LocalStreamSolver.ets');
  assert.ok(solverSrc.includes('hasLiveProxyTokens'));
  assert.ok(solverSrc.includes('CLIENT_COOLDOWN_STEPS_MS'));
  assert.ok(solverSrc.includes('byte-0 audio probe'));

  const helpersSrc = readRepo('entry/src/main/ets/player/LocalApiHelpers.ets');
  assert.ok(helpersSrc.includes('isSurroundDolby'));

  const mpvCpp = readRepo('entry/src/main/cpp/mpv_bridge.cpp');
  assert.equal(mpvCpp.includes('reconnect_on_http_error=4xx,5xx'), false);

  const videoCardSrc = readRepo('entry/src/main/ets/components/VideoCard.ets');
  assert.equal(videoCardSrc.includes('sourceSize({ width: 360, height: 600 })'), false);

  const searchSrc = readRepo('entry/src/main/ets/pages/SearchPage.ets');
  assert.ok(searchSrc.includes("requestFocus('qtube-search-input')"));
  assert.ok(searchSrc.includes(".id('qtube-search-input')"));

  const prefsSrc = readRepo('entry/src/main/ets/player/PlaybackPreferences.ets');
  assert.ok(prefsSrc.includes("{ value: 'KR', label: '韩国' }"));
  assert.ok(prefsSrc.includes('export function resolvePreferredPlaybackHeight('));

  const indexSrc = readRepo('entry/src/main/ets/pages/Index.ets');
  assert.ok(indexSrc.includes('return !this.watchParams || this.watchMinimized || this.watchSystemPip;'));
  assert.ok(indexSrc.includes('this.windowLayoutFullScreen ? this.liveTopInset : 0'));
  assert.ok(indexSrc.includes('qualityWifi'));
  assert.ok(indexSrc.includes('qualityCellular'));
  assert.ok(indexSrc.includes('hideSubShorts'));

  const browseSrc = readRepo('entry/src/main/ets/pages/NativeBrowsePage.ets');
  assert.ok(browseSrc.includes('this.hideSubShorts'));
  assert.ok(indexSrc.includes('subscriptionsHeaderPillGroup()'));
  assert.ok(indexSrc.includes("tr('仅视频', this.uiLocale)"));

  const watchSrc = readRepo('entry/src/main/ets/pages/Watch.ets');
  assert.ok(watchSrc.includes('private detailsWebReady: boolean = false;'));
  assert.ok(watchSrc.includes('private apiFallbackWeb: boolean = false;'));
  assert.ok(watchSrc.includes('if (details.description) {\n      this.description = details.description;\n    }'));
  assert.ok(watchSrc.includes('if (this.initialVideo.shorts && !this.isLiveStream'));
  assert.ok(watchSrc.includes('effectiveTopOverlayY('));
  assert.ok(watchSrc.includes('LocalStreamSolver.resolveStream(id, targetHeight, forceRefresh)'));

  const watchDetailsSrc = readRepo('entry/src/main/ets/player/WatchDetails.ets');
  assert.ok(watchDetailsSrc.includes('ytInitialPlayerResponse?.videoDetails?.shortDescription'));
});
