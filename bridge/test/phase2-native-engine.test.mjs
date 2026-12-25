import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const BRIDGE_DIR = path.resolve(__dirname, '..');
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

test('Thermal & power hardening + fast SW default: swdec default, full-core decode, 4K SW 30fps cap, 1Hz bg event thread, 48kHz audio, bg audio-only, and windowed thumbnails', () => {
  const mpvCpp = readRepo('entry/src/main/cpp/mpv_bridge.cpp');
  assert.ok(mpvCpp.includes('{"vd-lavc-threads", "0"}'), 'must allow full-core software decode for fast first-frame startup');
  assert.ok(mpvCpp.includes('{"audio-samplerate", "48000"}'), 'must output native 48kHz audio to avoid audio_server resampling');
  assert.ok(mpvCpp.includes('SampleClockAndSync') && mpvCpp.includes('"mpv_get_property"') && mpvCpp.includes('"mpv_wakeup"'),
    'must sample time-pos/avsync on bounded cadence in StartEventThread instead of 60Hz property observers');
  assert.ok(mpvCpp.includes('MaybeSync4kSwFpsCapLocked') && mpvCpp.includes('lavfi=[fps=30]'),
    'must automatically cap 4K software decode to 30fps');
  assert.ok(mpvCpp.includes('const char* readahead = enabled ? "8" : "3"'),
    'must throttle demuxer readahead when vid=no in background');

  const indexEts = readRepo('entry/src/main/ets/pages/Index.ets');
  assert.ok(indexEts.includes("all['hardwareDecodeV4'] !== undefined ? all['hardwareDecodeV4'] : false"),
    'must default hardwareDecodeV4 OFF (fast software decode) while keeping Settings toggle');
  assert.ok(!indexEts.includes('.cachedCount(4)'), 'Index grids must reduce offscreen cachedCount to 2');

  const mpvPlayer = readRepo('entry/src/main/ets/player/MpvControlPlayer.ets');
  assert.ok(mpvPlayer.includes('const userHardwareDecode = stored === true;') && mpvPlayer.includes('isAudioOnlySource()'),
    'MpvControlPlayer must default hwdec OFF when unset and track audioOnlySource');

  const videoCard = readRepo('entry/src/main/ets/components/VideoCard.ets');
  assert.ok(videoCard.includes('if (card.id && seen.has(card.id))'),
    'HomeCardDataSource must deduplicate card IDs to prevent AceLazyForEach repeat key churn');

  const watchEts = readRepo('entry/src/main/ets/pages/Watch.ets');
  assert.ok(watchEts.includes('computeOutputFrameRateLimit') && watchEts.includes('audioOnlyBg') &&
    watchEts.includes('relatedVisibleLimit') && watchEts.includes('commentsVisibleLimit'),
    'Watch.ets must wire 4K SW fps cap, background audio-only source, and windowed related/comments rendering');
});

test('Tablet Qgram-style button-group sidebar, qCloud notifications, and YouTube upload/post creator flows', () => {
  const mockDir = fs.mkdtempSync(path.join(os.tmpdir(), 'qtube-tablet-mock-'));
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
  const scriptBody = `
    import assert from 'node:assert/strict';
    import fs from 'node:fs';
    import os from 'node:os';
    import path from 'node:path';
    import { YouTubeEngine } from './src/youtubeEngine.mjs';

    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'qtube-test-notif-'));
    try {
      const engine = new YouTubeEngine(dir);
      const unauth = await engine.getNotifications({ hl: 'zh-CN', gl: 'US', refresh: true });
      assert.equal(unauth.signedIn, false);
      assert.equal(unauth.items.length, 0);

      engine.signedIn = true;
      engine.cookieHeader = 'SAPISID=abc; SID=xyz';
      const posted = [];
      engine._postInnerTubeWeb = async (endpoint, body) => {
        posted.push({ endpoint, body });
        if (endpoint === 'notification/get_notification_menu') {
          return {
            actions: [{
              openPopupAction: {
                popup: {
                  multiPageMenuRenderer: {
                    sections: [{
                      multiPageMenuNotificationSectionRenderer: {
                        items: [{
                          notificationRenderer: {
                            notificationId: 'notif-1',
                            shortMessage: { simpleText: 'MKBHD uploaded a new video' },
                            sentTimeText: { simpleText: '1 hour ago' },
                            read: false,
                            thumbnail: { thumbnails: [{ url: 'https://yt3.ggpht.com/avatar.jpg', width: 88, height: 88 }] },
                            videoThumbnail: { thumbnails: [{ url: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg', width: 480, height: 360 }] },
                            navigationEndpoint: { watchEndpoint: { videoId: 'dQw4w9WgXcQ' } },
                            recordClickEndpoint: { recordNotificationInteractionsEndpoint: { serializedInteractionsRequest: 'SER_CLICK_1' } }
                          }
                        }]
                      }
                    }]
                  }
                }
              }
            }]
          };
        }
        if (endpoint === 'notification/get_unseen_count') {
          return { actions: [{ updateNotificationsUnseenCountAction: { unseenCount: 3 } }] };
        }
        if (endpoint === 'notification/record_interactions') {
          return { ok: true };
        }
        if (endpoint === 'account/account_menu') {
          return { browseEndpoint: { browseId: 'UC1234567890123456789012' } };
        }
        if (endpoint === 'browse') {
          return { backstagePostDialogRenderer: { createCommentParams: 'POST_TOKEN_12345678' } };
        }
        if (endpoint === 'comment/create_comment') {
          return { actions: [{ createBackstagePostAction: { postId: 'UgkxTestPost123' } }] };
        }
        return {};
      };

      const notif = await engine.getNotifications({ hl: 'zh-CN', gl: 'US', refresh: true });
      assert.equal(notif.signedIn, true);
      assert.equal(notif.unseenCount, 3);
      assert.equal(notif.items.length, 1);
      assert.equal(notif.items[0].videoId, 'dQw4w9WgXcQ');
      assert.equal(notif.items[0].read, false);

      await engine.markNotificationsRead({ serializedInteraction: 'SER_CLICK_1', markAll: true });
      assert.ok(posted.some((p) => p.endpoint === 'notification/record_interactions' && p.body.serializedInteractionRequest === 'SER_CLICK_1'));
      const afterRead = await engine.getNotifications({ hl: 'zh-CN', gl: 'US', refresh: false });
      assert.equal(afterRead.unseenCount, 0);
      assert.equal(afterRead.items[0].read, true);

      const postRes = await engine.createCommunityPost({ text: 'Hello Qtube subscribers!' });
      assert.equal(postRes.ok, true);
      assert.equal(postRes.postId, 'UgkxTestPost123');
      assert.ok(posted.some((p) => p.endpoint === 'comment/create_comment' && p.body.createCommentParams === 'POST_TOKEN_12345678'));
      console.log('TABLET_BRIDGE_OK');
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  `;
  try {
    const out = execFileSync(process.execPath, [`--import=${hookPath}`, '--input-type=module', '-e', scriptBody], {
      cwd: BRIDGE_DIR,
      encoding: 'utf8',
      timeout: 15_000
    }).trim();
    assert.equal(out.split('\n').pop(), 'TABLET_BRIDGE_OK');
  } finally {
    fs.rmSync(mockDir, { recursive: true, force: true });
  }

  const indexEts = readRepo('entry/src/main/ets/pages/Index.ets');
  assert.ok(indexEts.includes('buildTabletTopRailContent') && indexEts.includes('buildTabletBottomRailContent') &&
    indexEts.includes('buildTabletPageLeftRails') && indexEts.includes('buildTabletShortsLeftRails'),
    'Index.ets must implement Qgram-style floating top & bottom button-group rail for Tablet');
  assert.ok(indexEts.includes('builder: this.buildTabletPageTopRailTitle') &&
    indexEts.includes('builder: this.buildTabletPageBottomRailTitle') &&
    indexEts.includes('builder: this.buildTabletShortsTopRailTitle') &&
    indexEts.includes('builder: this.buildTabletShortsBottomRailTitle'),
    'Navigation.title builder references must be direct member references (never ternary) so ArkTS binds this');
  const bottomStart = indexEts.indexOf('buildTabletBottomRailContent');
  const bottomChunk = indexEts.slice(bottomStart, bottomStart + 1400);
  const idxNotif = bottomChunk.indexOf("'通知'");
  const idxCreate = bottomChunk.indexOf("'新增'");
  const idxSettings = bottomChunk.indexOf("'设置'");
  assert.ok(idxNotif > 0 && idxCreate > idxNotif && idxSettings > idxCreate,
    'Bottom Tablet button group must place 通知 -> 新增 -> 设置 in exact order');
  assert.ok(indexEts.includes('includeMineSettings: !this.usesSideRail()'),
    'Tablet Mine tab must render dedicated My Page separated from Settings');
  const browseEts = readRepo('entry/src/main/ets/pages/NativeBrowsePage.ets');
  assert.ok(browseEts.includes('return this.subscriptionsColumns();') && browseEts.includes('computeFeedGridColumns(this.resultWidth()'),
    'Mine and detail video grids must compute responsive column count from live width identically to Home/Subscriptions');
  assert.ok(indexEts.includes('onShowFileSelector') && indexEts.includes('PhotoViewPicker'),
    'Built-in YouTube browser must wire onShowFileSelector for Studio video upload & post image selection');
  assert.ok(readRepo('bridge/src/server.mjs').includes("pathname === '/api/v1/notifications'") &&
    readRepo('bridge/src/server.mjs').includes("pathname === '/api/v1/create/post'"),
    'server.mjs must expose qCloud /api/v1/notifications and /api/v1/create/post endpoints');
});
