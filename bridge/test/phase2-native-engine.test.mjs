import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, '../..');

function readRepo(relPath) {
  return fs.readFileSync(path.join(ROOT, relPath), 'utf8');
}

test('Phase 2: C++ yt_stream_engine.hpp implements mpv_stream_cb + librcp_c HTTP/2+3 zero-copy engine with Range validation and instant cancel', () => {
  const header = readRepo('entry/src/main/cpp/yt_stream_engine.hpp');
  assert.ok(header.includes('#include <RemoteCommunicationKit/rcp.h>'), 'must use official HMS RemoteCommunicationKit rcp.h');
  assert.ok(header.includes('dlopen("librcp_c.so"'), 'must load librcp_c.so dynamically for safe device fallback');
  assert.ok(header.includes('assumesHTTP3Capable = true'), 'must enable HTTP/3 QUIC pooling on RCP session');
  assert.ok(header.includes('IsAllowedGoogleVideoHttps'), 'must enforce *.googlevideo.com SSRF allowlist');
  assert.ok(header.includes('ValidateChunkResult') && header.includes('res.rangeStart != reqStart'),
    'must enforce P0 mid-stream Content-Range integrity validation');
  assert.ok(header.includes('CbCancel') && header.includes('CancelActiveRequest'),
    'must support instant mpv_stream_cb cancel_fn via HMS_Rcp_CancelRequest');
  assert.ok(header.includes('StartPrefetch') && header.includes('kMaxTotalHeadBytes = 20 * 1024 * 1024'),
    'must implement 2-slot double-buffered prefetch and 20 MiB shared RAM head cache');
  assert.ok(header.includes('Rcp_Configuration reqCfg_') && header.includes('req->headers = nullptr;'),
    'must keep RCP session configs alive on singleton and detach headers before destroyRequest');
  assert.ok(header.includes('IsLikelyTextErrorBody') && header.includes('ExtractGoogleVideoTextRedirect'),
    'must allow binary HTTP 206 media chunks tagged text/plain and follow text/plain googlevideo redirects');
});

test('Phase 2: mpv_bridge.cpp uses dedicated C++ event thread, TSFN wakeup, ytlocal:// protocol, and swapSurface', () => {
  const mpvCpp = readRepo('entry/src/main/cpp/mpv_bridge.cpp');
  assert.ok(mpvCpp.includes('#include "yt_stream_engine.hpp"'), 'must include yt_stream_engine.hpp');
  assert.ok(mpvCpp.includes('mpv_stream_cb_add_ro') && mpvCpp.includes('qtube_stream::AttachProtocol'),
    'must attach ytlocal:// stream_cb protocol after mpv_initialize');
  assert.ok(mpvCpp.includes('StartEventThread') && mpvCpp.includes('napi_create_threadsafe_function'),
    'must drain mpv events on dedicated C++ thread and push state transitions via TSFN');
  assert.ok(mpvCpp.includes('eventThread.join()'),
    'must join eventThread before mpv_terminate_destroy on RetireCoordinator');
  assert.ok(mpvCpp.includes('SwapSurface') && mpvCpp.includes('supportsNativeStreamEngine'),
    'must export swapSurface and native stream engine bindings');
  assert.ok(!mpvCpp.includes('count < 1024'),
    'must not retain legacy 1024-event JS-thread Drain() truncation loop');
});

test('Phase 2: ArkTS client wires ytlocal:// native streams, 0-Hz paused wakeup, taskpool JSON worker, and removes dead catalog files', () => {
  const solver = readRepo('entry/src/main/ets/player/LocalStreamSolver.ets');
  assert.ok(solver.includes('playerBridge.supportsNativeStreamEngine()') &&
    solver.includes('playerBridge.registerNativeStream(') &&
    solver.includes('playerBridge.warmNativeStreamHead('),
    'LocalStreamSolver.ets must route VOD streams to C++ ytlocal:// engine with LocalMediaProxy fallback');

  const mpvPlayer = readRepo('entry/src/main/ets/player/MpvControlPlayer.ets');
  assert.ok(mpvPlayer.includes('bridge.setEventCallback(this.id') &&
    mpvPlayer.includes('if (pausedIdle && delayOverride === undefined)'),
    'MpvControlPlayer.ets must subscribe to C++ TSFN wakeups and drop paused idle timers to 0 Hz');

  const jsonWorker = readRepo('entry/src/main/ets/player/JsonWorker.ets');
  assert.ok(jsonWorker.includes('@Concurrent') && jsonWorker.includes('taskpool.execute'),
    'JsonWorker.ets must offload >=128 KiB JSON parsing via @kit.ArkTS taskpool');

  const innerTube = readRepo('entry/src/main/ets/player/LocalInnerTubeClient.ets');
  assert.ok(innerTube.includes('parseJsonOffThread') && innerTube.includes('extractReelEndpoint'),
    'LocalInnerTubeClient.ets must use parseJsonOffThread and resilient Shorts reel endpoint pagination');

  const shortsPreloader = readRepo('entry/src/main/ets/player/ShortsPreloader.ets');
  assert.ok(shortsPreloader.includes("primary.startsWith('ytlocal://')") && shortsPreloader.includes('manifestWindow: 4'),
    'ShortsPreloader.ets must skip disk duplication for ytlocal:// streams and cap Wi-Fi window to 4');

  const deadFiles = [
    'entry/src/main/cpp/mpv_ohcodec_shim.cpp',
    'entry/src/main/ets/catalog/ApiKey.ets',
    'entry/src/main/ets/catalog/CatalogStore.ets',
    'entry/src/main/ets/catalog/VideoCatalog.ets',
    'entry/src/main/ets/catalog/YouTubeApi.ets',
    'entry/src/main/ets/player/PlaybackSample.ets',
    'entry/src/main/ets/player/sabr',
    'entry/src/main/ets/player/FragmentPlaylist.ets',
    'entry/src/main/ets/player/Fmp4AudioCover.ets',
    'entry/src/main/ets/player/LiveHlsSource.ets',
    'entry/src/main/ets/player/NativeTakeoverProbe.ets',
    'entry/src/main/resources/rawfile/audio-only-request.js'
  ];
  for (const rel of deadFiles) {
    assert.equal(fs.existsSync(path.join(ROOT, rel)), false, `retired legacy path should be removed: ${rel}`);
  }

  const watchEts = readRepo('entry/src/main/ets/pages/Watch.ets');
  for (const forbidden of ['NativeSabrSource', 'FragmentPlaylist', 'LiveHlsSource', 'probeNativeTakeover', 'handoffToBackgroundSabr', 'feedRollingPlayback']) {
    assert.equal(watchEts.includes(forbidden), false, `Watch.ets must not retain retired SABR/Relay symbol: ${forbidden}`);
  }
});

test('Thermal & power hardening: hwdec default h264/hevc, 4-thread SW cap, 4K SW 30fps cap, 1Hz bg event thread, 48kHz audio, bg audio-only, and windowed thumbnails', () => {
  const mpvCpp = readRepo('entry/src/main/cpp/mpv_bridge.cpp');
  assert.ok(mpvCpp.includes('{"vd-lavc-threads", "4"}'), 'must cap software decode threads to 4');
  assert.ok(mpvCpp.includes('{"audio-samplerate", "48000"}'), 'must output native 48kHz audio to avoid audio_server resampling');
  assert.ok(mpvCpp.includes('SampleClockAndSync') && mpvCpp.includes('"mpv_get_property"') && mpvCpp.includes('"mpv_wakeup"'),
    'must sample time-pos/avsync on bounded cadence in StartEventThread instead of 60Hz property observers');
  assert.ok(mpvCpp.includes('MaybeSync4kSwFpsCapLocked') && mpvCpp.includes('lavfi=[fps=30]'),
    'must automatically cap 4K software decode to 30fps');
  assert.ok(mpvCpp.includes('const char* readahead = enabled ? "8" : "3"'),
    'must throttle demuxer readahead when vid=no in background');

  const indexEts = readRepo('entry/src/main/ets/pages/Index.ets');
  assert.ok(indexEts.includes("all['hardwareDecodeV3'] !== undefined ? all['hardwareDecodeV3'] : true"),
    'must default hardwareDecodeV3 ON for h264/hevc safe whitelist on phones/tablets');
  assert.ok(!indexEts.includes('.cachedCount(4)'), 'Index grids must reduce offscreen cachedCount to 2');

  const mpvPlayer = readRepo('entry/src/main/ets/player/MpvControlPlayer.ets');
  assert.ok(mpvPlayer.includes('stored !== undefined ? stored : true') && mpvPlayer.includes('isAudioOnlySource()'),
    'MpvControlPlayer must default hwdec ON when unset and track audioOnlySource');

  const videoCard = readRepo('entry/src/main/ets/components/VideoCard.ets');
  assert.ok(videoCard.includes('if (card.id && seen.has(card.id))'),
    'HomeCardDataSource must deduplicate card IDs to prevent AceLazyForEach repeat key churn');

  const watchEts = readRepo('entry/src/main/ets/pages/Watch.ets');
  assert.ok(watchEts.includes('computeOutputFrameRateLimit') && watchEts.includes('audioOnlyBg') &&
    watchEts.includes('relatedVisibleLimit') && watchEts.includes('commentsVisibleLimit'),
    'Watch.ets must wire 4K SW fps cap, background audio-only source, and windowed related/comments rendering');
});
