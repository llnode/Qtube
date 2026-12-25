import test from 'node:test';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { stripTypeScriptTypes } from 'node:module';
import { tmpdir } from 'node:os';
import { buildUpstreamHeaders } from '../src/mediaProxy.mjs';
import { FastTvSolver } from '../src/fastTvSolver.mjs';

const __dirname = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(__dirname, '..', '..');

async function loadDisplayPolicy() {
  const src = readFileSync(join(ROOT, 'entry/src/main/ets/player/DisplayLayoutPolicy.ets'), 'utf8');
  const js = stripTypeScriptTypes(src);
  return await import(`data:text/javascript;base64,${Buffer.from(js, 'utf8').toString('base64')}`);
}

test('BUG-000320: buildUpstreamHeaders handles ANDROID, ANDROID_MUSIC, MWEB, and embedded TV clients', () => {
  const android = buildUpstreamHeaders('https://rr1---sn.googlevideo.com/videoplayback?c=ANDROID&itag=18', 'SID=secret');
  assert.match(android['User-Agent'], /com\.google\.android\.youtube/);
  assert.equal(android['Cookie'], undefined);
  assert.equal(android['Origin'], undefined);

  const music = buildUpstreamHeaders('https://rr1---sn.googlevideo.com/videoplayback?c=ANDROID_MUSIC&itag=251', 'SID=secret');
  assert.match(music['User-Agent'], /com\.google\.android\.apps\.youtube\.music/);
  assert.equal(music['Cookie'], undefined);

  const mweb = buildUpstreamHeaders('https://rr1---sn.googlevideo.com/videoplayback?c=MWEB&itag=18', 'SID=secret');
  assert.equal(mweb['Origin'], 'https://m.youtube.com');
  assert.equal(mweb['Cookie'], undefined);

  const tvEmbed = buildUpstreamHeaders(
    'https://rr1---sn.googlevideo.com/videoplayback?c=TVHTML5_SIMPLY_EMBEDDED_PLAYER&itag=18',
    'SID=secret'
  );
  assert.match(tvEmbed['User-Agent'], /Cobalt/);
  assert.equal(tvEmbed['Cookie'], undefined);
});

test('BUG-000320: FastTvSolver deprioritizes HDR below SDR and keeps 1080x1920 vertical streams at 1080p cap', () => {
  const solver = new FastTvSolver(tmpdir());
  const data = {
    videoDetails: { videoId: 'dQw4w9WgXcQ', title: 'Vertical Test', author: 'Ch', lengthSeconds: '120', isLive: false },
    streamingData: {
      adaptiveFormats: [
        {
          itag: 140,
          mimeType: 'audio/mp4; codecs="mp4a.40.2"',
          bitrate: 128000,
          url: 'https://rr1.googlevideo.com/videoplayback?itag=140&clen=2000000'
        },
        {
          itag: 335,
          mimeType: 'video/webm; codecs="vp09.02.51.10.01.09.16.09.00"',
          width: 1080,
          height: 1920,
          fps: 60,
          bitrate: 5000000,
          colorInfo: { transferCharacteristics: 'COLOR_TRANSFER_CHARACTERISTICS_SMPTEST2084' },
          url: 'https://rr1.googlevideo.com/videoplayback?itag=335&clen=50000000'
        },
        {
          itag: 248,
          mimeType: 'video/webm; codecs="vp9"',
          width: 1080,
          height: 1920,
          fps: 30,
          bitrate: 2800000,
          url: 'https://rr1.googlevideo.com/videoplayback?itag=248&clen=30000000'
        },
        {
          itag: 247,
          mimeType: 'video/webm; codecs="vp9"',
          width: 720,
          height: 1280,
          fps: 30,
          bitrate: 1500000,
          url: 'https://rr1.googlevideo.com/videoplayback?itag=247&clen=15000000'
        }
      ]
    }
  };
  const built = solver._buildStreamResult('dQw4w9WgXcQ', data, 1080, 'test', null);
  assert.ok(built?.result);
  // Vertical 1080x1920 must match 1080p cap (effectiveDim=min(1080,1920)=1080), not downgrade to 720x1280.
  assert.equal(built.result.height, 1920);
  // SDR VP9 (itag=248) must outrank HDR VP9.02 (itag=335) at the same resolution/codec tier.
  assert.match(built.result.videoUrl, /itag=248/);
});

test('BUG-000320: FastTvSolver short-VOD byte-0 probe swaps 403 audio and rejects 403 video', async () => {
  const solver = new FastTvSolver(tmpdir());
  const origProbe = solver._probeSingleByte.bind(solver);
  solver._probeSingleByte = async (url, pos) => {
    assert.equal(pos, 0);
    if (url.includes('itag=140')) return 403;
    if (url.includes('itag=250')) return 206;
    if (url.includes('bad-video')) return 403;
    return 206;
  };
  try {
    const built = {
      result: {
        id: 'abc12345678',
        isLive: false,
        durationSec: 25,
        videoUrl: 'https://rr1.googlevideo.com/videoplayback?itag=137&clen=400000',
        audioUrl: 'https://rr1.googlevideo.com/videoplayback?itag=140&clen=300000',
        formats: [{ height: 1080, audioUrl: 'https://rr1.googlevideo.com/videoplayback?itag=140&clen=300000' }]
      },
      audioCandidates: [
        { url: 'https://rr1.googlevideo.com/videoplayback?itag=140&clen=300000' },
        { url: 'https://rr1.googlevideo.com/videoplayback?itag=250&clen=200000' }
      ]
    };
    const ok = await solver._verifyVodPastCutoff(built, { key: 'TEST', ua: 'UA', sendWebOrigin: false }, '');
    assert.equal(ok, true);
    assert.match(built.result.audioUrl, /itag=250/);
    assert.match(built.result.formats[0].audioUrl, /itag=250/);

    const badVideoBuilt = {
      result: {
        id: 'abc12345678',
        isLive: false,
        durationSec: 25,
        videoUrl: 'https://rr1.googlevideo.com/videoplayback?id=bad-video&clen=400000',
        audioUrl: 'https://rr1.googlevideo.com/videoplayback?itag=250&clen=200000',
        formats: []
      },
      audioCandidates: []
    };
    const rejected = await solver._verifyVodPastCutoff(badVideoBuilt, { key: 'TEST', ua: 'UA', sendWebOrigin: false }, '');
    assert.equal(rejected, false);
  } finally {
    solver._probeSingleByte = origProbe;
  }
});

test('BUG-000320: client & C++ HLS VOD contract, retry cleanup, EOF guard, and ReplaceMedia options', () => {
  const remoteClient = readFileSync(join(ROOT, 'entry/src/main/ets/player/RemoteBridgeClient.ets'), 'utf8');
  const watch = readFileSync(join(ROOT, 'entry/src/main/ets/pages/Watch.ets'), 'utf8');
  const mpvBridge = readFileSync(join(ROOT, 'entry/src/main/cpp/mpv_bridge.cpp'), 'utf8');
  const ytEngine = readFileSync(join(ROOT, 'bridge/src/youtubeEngine.mjs'), 'utf8');

  assert.match(remoteClient, /videoIsHls\?:\s*boolean;/);
  assert.match(remoteClient, /isHls\?:\s*boolean;/);
  assert.match(remoteClient, /videoIsHls:\s*asBool\(data\['videoIsHls'\]\)/);
  assert.match(remoteClient, /hlsAudioUrl:\s*wrapMedia\(asStr\(data\['hlsAudioUrl'\]\),\s*cfg\)/);

  assert.match(watch, /manifest\.videoIsHls\s*&&\s*manifest\.playUrl/);
  assert.match(watch, /this\.bridgeManifest\.videoIsHls\s*\|\|\s*chosenFmt\.isHls/);
  assert.match(watch, /if \(gen !== this\.generation\) \{\s*return;\s*\}/);
  assert.match(watch, /surfaceReattachRetries >= 2/);
  assert.match(watch, /private retryCurrentVideo\(\): void \{\s*[\s\S]{0,600}this\.stopPlayerPolling\(\);\s*this\.closeNativePlayer\(/);
  assert.match(watch, /!this\.params\?\.localPath\s*&&\s*!this\.nativeVisible\s*&&\s*!this\.playbackStarted/);
  assert.match(watch, /this\.playerError\s*&&\s*!this\.minimized\s*&&\s*!this\.standby\)/);
  assert.match(watch, /this\.activeSurfaceDetached\s*=\s*true;/);

  assert.match(mpvBridge, /const bool replaceVodMasterHls =/);
  assert.match(mpvBridge, /mpv\.property\(player\.handle,\s*0,\s*"demuxer-lavf-o",\s*MPV_FORMAT_STRING,\s*&nextDemuxOpt\)/);
  assert.match(ytEngine, /const nonHlsBonus = !isHls \? 50000 : 0;/);
});

test('BUG-000327 & zero-DeepSeek invariant: mini-player toggle & auto-translate captions wired safely', () => {
  const prefs = readFileSync(join(ROOT, 'entry/src/main/ets/player/PlaybackPreferences.ets'), 'utf8');
  const watch = readFileSync(join(ROOT, 'entry/src/main/ets/pages/Watch.ets'), 'utf8');
  const index = readFileSync(join(ROOT, 'entry/src/main/ets/pages/Index.ets'), 'utf8');

  assert.match(prefs, /MINI_PLAYER_ENABLED_KEY\s*=\s*'qtubeMiniPlayerEnabled'/);
  assert.match(prefs, /AUTO_TRANSLATE_CAPTIONS_KEY\s*=\s*'qtubeAutoTranslateCaptions'/);
  assert.match(watch, /this\.isMiniPlayerEnabled\(\)/);
  assert.match(watch, /this\.maybeApplyAutoTranslatedCaptions\(\)/);
  assert.match(watch, /this\.autoCaptionDismissedVideoId\s*=\s*this\.params\?\.id/);
  assert.match(index, /MINI_PLAYER_ENABLED_KEY/);
  assert.match(index, /AUTO_TRANSLATE_CAPTIONS_KEY/);

  // Ensure no DeepSeek reference exists in edited source trees.
  for (const rel of ['entry/src/main/ets', 'bridge/src']) {
    const dir = join(ROOT, rel);
    const stack = [dir];
    while (stack.length > 0) {
      const cur = stack.pop();
      for (const ent of readdirSync(cur, { withFileTypes: true })) {
        const full = join(cur, ent.name);
        if (ent.isDirectory()) stack.push(full);
        else if (/\.(ets|ts|mjs|js|json)$/.test(ent.name)) {
          const text = readFileSync(full, 'utf8');
          assert.equal(/deepseek/i.test(text), false, `Forbidden DeepSeek reference in ${full}`);
        }
      }
    }
  }
});

test('BUG-000330: Shorts refresh uses bounded budget, single-attempt calls, cancellation, and clears spinner early', () => {
  const innerTube = readFileSync(join(ROOT, 'entry/src/main/ets/player/LocalInnerTubeClient.ets'), 'utf8');
  const index = readFileSync(join(ROOT, 'entry/src/main/ets/pages/Index.ets'), 'utf8');

  assert.match(innerTube, /private static shortsCancelGens:\s*Map<string,\s*number>/);
  assert.match(innerTube, /if \(isStopped\(\)\) \{\s*return \{/);
  assert.match(innerTube, /const budgetMs = more \? 9000 : 11000;/);
  assert.match(innerTube, /maxAttemptsOverride\?:\s*number/);
  assert.match(index, /if \(refresh\) \{\s*\/\/ Stop pull-to-refresh spinner immediately[\s\S]{0,160}this\.shortsRefreshing = false;/);
  assert.match(index, /if \(refresh && this\.shortsCards\.length > 0\)/);
});

test('BUG-000331: resolveFullscreenOrientation avoids forced rotation on Mate X8 / large screens while preserving phones', async () => {
  const { resolveFullscreenOrientation } = await loadDisplayPolicy();

  // Mate X8 unfolded near-square (deviceType='phone', fold expanded)
  assert.equal(resolveFullscreenOrientation({
    deviceType: 'phone',
    isExternalDisplay: false,
    isFoldableExpanded: true,
    windowWidthVp: 720,
    windowHeightVp: 780,
    isShortsPortrait: false
  }), 'unchanged');

  // Large near-square window even if fold API unavailable
  assert.equal(resolveFullscreenOrientation({
    deviceType: 'phone',
    isExternalDisplay: false,
    isFoldableExpanded: false,
    windowWidthVp: 700,
    windowHeightVp: 760,
    isShortsPortrait: false
  }), 'unchanged');

  // Regular/folded portrait phone
  assert.equal(resolveFullscreenOrientation({
    deviceType: 'phone',
    isExternalDisplay: false,
    isFoldableExpanded: false,
    windowWidthVp: 412,
    windowHeightVp: 915,
    isShortsPortrait: false
  }), 'auto_rotation_landscape');

  // Vertical Shorts on portrait phone
  assert.equal(resolveFullscreenOrientation({
    deviceType: 'phone',
    isExternalDisplay: false,
    isFoldableExpanded: false,
    windowWidthVp: 412,
    windowHeightVp: 915,
    isShortsPortrait: true
  }), 'portrait');

  // Tablet / 2in1 stay unchanged
  assert.equal(resolveFullscreenOrientation({
    deviceType: 'tablet',
    isExternalDisplay: false,
    isFoldableExpanded: false,
    windowWidthVp: 1024,
    windowHeightVp: 640,
    isShortsPortrait: false
  }), 'unchanged');
  assert.equal(resolveFullscreenOrientation({
    deviceType: '2in1',
    isExternalDisplay: false,
    isFoldableExpanded: false,
    windowWidthVp: 1280,
    windowHeightVp: 800,
    isShortsPortrait: false
  }), 'unchanged');

  // External projection keeps explicit landscape; TV/car unchanged
  assert.equal(resolveFullscreenOrientation({
    deviceType: 'phone',
    isExternalDisplay: true,
    isFoldableExpanded: true,
    windowWidthVp: 1920,
    windowHeightVp: 1080,
    isShortsPortrait: false
  }), 'landscape');
  assert.equal(resolveFullscreenOrientation({
    deviceType: 'tv',
    isExternalDisplay: false,
    isFoldableExpanded: false,
    windowWidthVp: 1920,
    windowHeightVp: 1080,
    isShortsPortrait: false
  }), 'unchanged');
});

test('BUG-000332: local-native fast startup, HttpPool reuse, thumbnail concurrency, and diffed HomeCardDataSource', () => {
  const ytEngineHpp = readFileSync(join(ROOT, 'entry/src/main/cpp/yt_stream_engine.hpp'), 'utf8');
  const auth = readFileSync(join(ROOT, 'entry/src/main/ets/player/LocalYouTubeAuth.ets'), 'utf8');
  const thumbs = readFileSync(join(ROOT, 'entry/src/main/ets/feed/HomeThumbnails.ets'), 'utf8');
  const card = readFileSync(join(ROOT, 'entry/src/main/ets/components/VideoCard.ets'), 'utf8');
  const innerTube = readFileSync(join(ROOT, 'entry/src/main/ets/player/LocalInnerTubeClient.ets'), 'utf8');

  assert.match(ytEngineHpp, /WaitOrGetHeadBytes\(entry_,\s*1200\)/);
  assert.match(ytEngineHpp, /firstChunk \? 256 \* 1024 : 512 \* 1024/);
  assert.match(ytEngineHpp, /firstChunk \? 512 \* 1024 : 1536 \* 1024/);
  assert.match(ytEngineHpp, /if \(\(totalSize_ <= 0 \|\| headLen < totalSize_\) && !HasPrefetch\(\)\) \{\s*StartPrefetch\(headLen, false\);\s*\}/);
  assert.match(auth, /HttpPool\.requestText\(/);
  assert.match(thumbs, /HttpPool\.requestArrayBuffer\([\s\S]{0,180}MAX_THUMBNAIL_BYTES/);
  assert.match(thumbs, /while \(this\.active < 6 && this\.queue\.length > 0\)/);
  assert.match(card, /listener\.onDataChange\(idx\)/);
  assert.match(innerTube, /prefetchIds\(orderedCards\.map\(c => c\.id\),\s*4,\s*2,\s*512 \* 1024\)/);
});

test('BUG-000334: 16 content regions, system region helper, and all 15 UI locales synchronized', () => {
  const prefs = readFileSync(join(ROOT, 'entry/src/main/ets/player/PlaybackPreferences.ets'), 'utf8');
  for (const code of ['HK', 'TW', 'US', 'JP', 'KR', 'GB', 'DE', 'FR', 'IN', 'SG', 'AU', 'CA', 'CN', 'MO', 'DK']) {
    assert.match(prefs, new RegExp(`value:\\s*'${code}'`));
  }
  assert.match(prefs, /resolveSystemContentRegion/);
  assert.match(prefs, /effectiveContentRegion/);

  const localeDir = join(ROOT, 'entry/src/main/resources/rawfile/ui-locales');
  const files = readdirSync(localeDir).filter(f => f.endsWith('.json')).sort();
  assert.equal(files.length, 15);
  const required = [
    '跟随系统', '内容地区', '暂时没有新的 Shorts，请稍后再试',
    '小窗播放（悬浮窗）', '返回或下拉退出播放器时最小化为应用内小窗；关闭后直接退出播放。',
    '系统画中画暂不可用', '自动翻译字幕', '播放时自动匹配或使用 YouTube 字幕翻译跟随界面语言。',
    '德国', '法国', '印度', '澳大利亚', '加拿大', '中国', '中国澳门', '丹麦'
  ];
  let expectedCount = -1;
  for (const file of files) {
    const data = JSON.parse(readFileSync(join(localeDir, file), 'utf8'));
    const count = Object.keys(data).length;
    if (expectedCount < 0) expectedCount = count;
    assert.equal(count, expectedCount, `Key count mismatch in ${file}`);
    for (const key of required) {
      assert.equal(typeof data[key], 'string', `Missing "${key}" in ${file}`);
      assert.ok(data[key].trim().length > 0, `Empty "${key}" in ${file}`);
    }
  }
});
