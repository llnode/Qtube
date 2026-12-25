import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(__dirname, '..', '..');

function read(relPath) {
  return readFileSync(join(ROOT, relPath), 'utf8');
}

test('v1.2.47: Watch.ets removes intrusive "正在缓冲视频" text pill & VOD cover scrim while preserving lightweight spinner', () => {
  const watch = read('entry/src/main/ets/pages/Watch.ets');

  assert.equal(/(?<!accessibility)Text\(tr\('正在缓冲视频'/.test(watch), false,
    'Watch.ets must not render visible "正在缓冲视频" text pill over playback');
  assert.equal(watch.includes('shouldShowLoadingCoverThumb'), false,
    'Watch.ets must not overlay extra VOD hqdefault.jpg loading cover scrim');
  assert.match(watch, /if \(this\.shouldShowLoadingIndicator\(\)\) \{\s*LoadingProgress\(\)\.width\(36\)\.height\(36\)\.color\(SURFACE\)/);
  assert.match(watch, /\.accessibilityText\(tr\('正在缓冲视频',\s*this\.uiLocale\)\)/);
});

test('v1.2.47-48: C++ yt_stream_engine.hpp uses non-blocking DropPrefetch, 512 KiB first chunk, immediate byte-0 pipelining, and 2-chunk H2/H3 pipelining', () => {
  const hpp = read('entry/src/main/cpp/yt_stream_engine.hpp');

  assert.equal(hpp.includes('std::async(std::launch::async'), false,
    'yt_stream_engine.hpp must not use blocking std::async future in StartPrefetch');
  assert.equal(hpp.includes('prefetch_->future.wait()'), false,
    'DropPrefetch must be strictly non-blocking and never wait on cancelled transfers');
  assert.match(hpp, /struct PrefetchState \{/);
  assert.match(hpp, /WaitOrGetHeadBytes\(entry_,\s*1200\)/);
  assert.match(hpp, /firstChunk \? 512 \* 1024 : 1536 \* 1024/);
  assert.match(hpp, /if \(!inPrefetch\) \{\s*DropPrefetch\(\);\s*isFirstChunk_ = true;\s*\}/);
  assert.match(hpp, /if \(!HasPrefetch\(\) && \(totalSize_ <= 0 \|\| nextPos < totalSize_\)\) \{\s*StartPrefetch\(nextPos, false\);\s*\}/);
  assert.match(hpp, /if \(slot->start > 0 && \(totalSize_ <= 0 \|\| slot->end \+ 1 < totalSize_\)\) \{\s*StartPrefetch\(slot->end \+ 1, false\);\s*\}/);
});

test('v1.2.48: default SW decode, full-core decode, zero-refresh surface recreate, IOS deferred, and fresh recovery generation', () => {
  const cpp = read('entry/src/main/cpp/mpv_bridge.cpp');
  const index = read('entry/src/main/ets/pages/Index.ets');
  const mpvPlayer = read('entry/src/main/ets/player/MpvControlPlayer.ets');
  const watch = read('entry/src/main/ets/pages/Watch.ets');
  const solver = read('entry/src/main/ets/player/LocalStreamSolver.ets');

  assert.match(cpp, /\{"vd-lavc-threads",\s*"0"\}/);
  assert.match(cpp, /\{"hwdec-codecs",\s*hardwareDecode \? HwDecCodecsWhitelist\(\) : "no"\}/);
  assert.match(cpp, /if \(!player\.hardwareDecodeRequested\) \{\s*return;\s*\}/);
  assert.match(index, /hardwareDecode:\s*boolean\s*=\s*false;/);
  assert.match(index, /all\['hardwareDecodeV4'\] !== undefined \? all\['hardwareDecodeV4'\] : false/);
  assert.match(mpvPlayer, /const userHardwareDecode = stored === true;/);
  assert.match(solver, /const DIRECT_RESOLVE_WARM_BYTES = 512 \* 1024;/);
  assert.match(solver, /\(signedIn && c\.key === 'ANDROID_VR'\) \|\| c\.key === 'IOS'/);
  assert.match(solver, /LocalStreamSolver\.ensureEjsReady\(c\.playerVariant \|\| 'tv', false\)/);
  assert.match(watch, /private reopenAfterSurfaceRecreate\(\): boolean \{[\s\S]*?if \(this\.bridgeManifest && this\.activeBridgeVideoUrl\) \{[\s\S]*?this\.stopPlayerPolling\(\);\s*const nextGen = this\.generation;/);
  assert.match(watch, /private retryCurrentVideo\(\): void \{[\s\S]*?this\.stopPlayerPolling\(\);\s*this\.closeNativePlayer\([^)]*\);\s*const gen = this\.generation;/);
});

test('v1.2.47: mpv_bridge.cpp syncs SW framedrop=decoder+vo, adds adaptive OHCodec 4K/HDR/drop fallback, and expands/syncs network cache', () => {
  const cpp = read('entry/src/main/cpp/mpv_bridge.cpp');

  assert.match(cpp, /void MaybeSyncDecodePipelineLocked\(Player& player/);
  assert.match(cpp, /if \(player\.hwdecCurrent == "no" && !player\.swFramedropApplied\)/);
  assert.match(cpp, /void MaybeAdaptOnFrameDropsLocked\(Player& player\)/);
  assert.match(cpp, /deltaDrops >= 14 && dropsPerSec >= 5\.0/);
  assert.match(cpp, /"cache-pause-initial",\s*"no"/);
  assert.match(cpp, /"demuxer-max-bytes",\s*"16MiB"/);
  assert.match(cpp, /"cache-secs",\s*"14"/);
  assert.match(cpp, /const bool replaceNetwork = !isLocalFile/);
  assert.match(cpp, /mpv\.property\(player\.handle,\s*0,\s*"demuxer-max-bytes",\s*MPV_FORMAT_STRING,\s*&nextMaxBytes\)/);
});

test('v1.2.47: ShortsPreloader pauses during VOD playback and yields on uncached network Shorts', () => {
  const index = read('entry/src/main/ets/pages/Index.ets');
  const preloader = read('entry/src/main/ets/player/ShortsPreloader.ets');

  assert.match(index, /AppStorage\.setOrCreate\('qtubeVodPlaybackActive',\s*true\);\s*ShortsPreloader\.pauseAll\(\);/);
  assert.match(index, /ShortsPreloader\.prioritize\(item\.id,\s*!isLocallyCached\);/);
  assert.match(preloader, /AppStorage\.get<boolean>\('qtubeVodPlaybackActive'\) === true/);
});
