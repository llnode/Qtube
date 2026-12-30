import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { stripTypeScriptTypes } from 'node:module';

import {
  TV_COBALT_UA,
  TV_SAMSUNG_UA,
  TV_CLIENT_VERSION,
  WEB_UA,
  WEB_CREATOR_VERSION,
  VISIONOS_UA,
  VISIONOS_CLIENT_VERSION,
  IOS_UA,
  IOS_CLIENT_VERSION
} from '../src/fastTvSolver.mjs';
import { selectChunkSize, buildUpstreamHeaders, isAllowedMediaUrl } from '../src/mediaProxy.mjs';
import { parseVttCues } from '../src/captions.mjs';
import { extractCommentRunsFromContent } from '../src/commentEmojis.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, '../..');
const ETS_PLAYER_DIR = path.join(ROOT, 'entry/src/main/ets/player');

async function loadLocalApiHelpers() {
  const srcPath = path.join(ETS_PLAYER_DIR, 'LocalApiHelpers.ets');
  const rawTs = fs.readFileSync(srcPath, 'utf8');
  const jsCode = stripTypeScriptTypes(rawTs, { mode: 'strip' });
  const tmpFile = path.join(os.tmpdir(), `qtube-local-api-helpers-${process.pid}-${Date.now()}.mjs`);
  fs.writeFileSync(tmpFile, jsCode, 'utf8');
  try {
    return await import(pathToFileURL(tmpFile).href);
  } finally {
    try { fs.unlinkSync(tmpFile); } catch {}
  }
}

test('LocalApiHelpers client cascade, versions, and UAs match Cloud fastTvSolver.mjs 1-to-1', async () => {
  const local = await loadLocalApiHelpers();

  assert.equal(local.TV_COBALT_UA, TV_COBALT_UA);
  assert.equal(local.TV_SAMSUNG_UA, TV_SAMSUNG_UA);
  assert.equal(local.TV_CLIENT_VERSION, TV_CLIENT_VERSION);
  assert.equal(local.WEB_UA, WEB_UA);
  assert.equal(local.WEB_CREATOR_VERSION, WEB_CREATOR_VERSION);
  assert.equal(local.VISIONOS_UA, VISIONOS_UA);
  assert.equal(local.VISIONOS_CLIENT_VERSION, VISIONOS_CLIENT_VERSION);
  assert.equal(local.IOS_UA, IOS_UA);
  assert.equal(local.IOS_CLIENT_VERSION, IOS_CLIENT_VERSION);

  const authed = local.buildLocalSolverClients(true);
  assert.deepEqual(
    authed.map(c => c.key),
    ['TV_DOWNGRADED', 'VISIONOS', 'TV_SAMSUNG', 'WEB_CREATOR', 'IOS', 'ANDROID_VR', 'WEB_SAFARI']
  );
  // TVHTML5 MUST NOT send Web Origin/Referer; WEB_CREATOR & WEB_SAFARI MUST send Web Origin & cool down on late 403
  const tvDowngraded = authed.find(c => c.key === 'TV_DOWNGRADED');
  const tvSamsung = authed.find(c => c.key === 'TV_SAMSUNG');
  const webCreator = authed.find(c => c.key === 'WEB_CREATOR');
  const webSafari = authed.find(c => c.key === 'WEB_SAFARI');
  assert.equal(tvDowngraded.sendWebOrigin, false);
  assert.equal(tvDowngraded.playerVariant, 'tcl');
  assert.equal(tvDowngraded.useSts, true);
  assert.equal(tvDowngraded.cooldownOnLate403, true);
  assert.equal(tvSamsung.sendWebOrigin, false);
  assert.equal(tvSamsung.playerVariant, 'tv');
  assert.equal(tvSamsung.osName, 'Tizen');
  assert.equal(tvSamsung.cooldownOnLate403, true);
  assert.equal(webCreator.sendWebOrigin, true);
  assert.equal(webCreator.cooldownOnLate403, true);
  assert.equal(webSafari.sendWebOrigin, true);
  assert.equal(webSafari.useCookie, true);
  assert.equal(webSafari.userAgent, VISIONOS_UA);
  assert.equal(webSafari.cooldownOnLate403, true);
  assert.equal(local.isLiveHlsPlaylistUrl('https://manifest.googlevideo.com/api/manifest/HLS_VARIANT/id/x'), true);
  assert.equal(local.isLiveHlsPlaylistUrl('https://rr1.googlevideo.com/videoplayback/id/x/file/seg.ts'), false);
  assert.equal(local.isHlsMediaContentType('application/vnd.apple.mpegurl; charset=utf-8'), true);
  assert.equal(local.isHlsMediaContentType('video/mp2t'), false);

  const guest = local.buildLocalSolverClients(false);
  assert.deepEqual(
    guest.map(c => c.key),
    ['VISIONOS', 'TV_SAMSUNG', 'IOS', 'ANDROID_VR']
  );
  assert.equal(guest.find(c => c.key === 'TV_SAMSUNG').useCookie, false);
});

test('LocalApiHelpers late-byte cutoff probe & clen parsing match Cloud fastTvSolver.mjs', async () => {
  const local = await loadLocalApiHelpers();

  assert.equal(local.parseClenFromUrl('https://rr1---sn.googlevideo.com/videoplayback?itag=140&clen=4812345&c=TVHTML5'), 4812345);
  assert.equal(local.parseClenFromUrl('https://rr1---sn.googlevideo.com/videoplayback?itag=140'), 0);

  // Too small -> -1
  assert.equal(local.computeLateProbeByte(32768, 120), -1);
  // 300s 100MB video -> max(at95s = 31.66MB, 65% = 65MB) = 65,000,000
  assert.equal(local.computeLateProbeByte(100_000_000, 300), 65_000_000);
  // 100s 10MB video -> at95s clamped at 85% = 8.5MB > 65%
  assert.equal(local.computeLateProbeByte(10_000_000, 100), 8_500_000);
});

test('LocalApiHelpers adaptive chunk sizes & upstream media headers match Cloud mediaProxy.mjs', async () => {
  const local = await loadLocalApiHelpers();

  const audioUrl = 'https://rr1---sn.googlevideo.com/videoplayback?mime=audio%2Fmp4&itag=140';
  const videoUrl = 'https://rr1---sn.googlevideo.com/videoplayback?mime=video%2Fmp4&itag=137';

  assert.equal(local.selectLocalChunkSize(audioUrl, 'audio/mp4', 50_000_000, true), selectChunkSize(audioUrl, 50_000_000, true));
  assert.equal(local.selectLocalChunkSize(audioUrl, 'audio/mp4', 50_000_000, false), selectChunkSize(audioUrl, 50_000_000, false));
  assert.equal(local.selectLocalChunkSize(videoUrl, 'video/mp4', 8_000_000, true), selectChunkSize(videoUrl, 8_000_000, true));
  assert.equal(local.selectLocalChunkSize(videoUrl, 'video/mp4', 8_000_000, false), selectChunkSize(videoUrl, 8_000_000, false));
  assert.equal(local.selectLocalChunkSize(videoUrl, 'video/mp4', 80_000_000, true), selectChunkSize(videoUrl, 80_000_000, true));
  assert.equal(local.selectLocalChunkSize(videoUrl, 'video/mp4', 80_000_000, false), selectChunkSize(videoUrl, 80_000_000, false));

  // Native Apple/TV streams MUST strip Web Cookie/Origin/Referer
  const visUrl = 'https://rr2---sn.googlevideo.com/videoplayback?c=VISIONOS&itag=137';
  const localVisHdrs = local.buildUpstreamMediaHeaders(visUrl, WEB_UA, 'SID=secret', true, 'bytes=0-1023');
  const cloudVisHdrs = buildUpstreamHeaders(visUrl, 'SID=secret');
  assert.equal(localVisHdrs['User-Agent'], cloudVisHdrs['User-Agent']);
  assert.equal(localVisHdrs['Cookie'], undefined);
  assert.equal(localVisHdrs['Origin'], undefined);
  assert.equal(localVisHdrs['Range'], 'bytes=0-1023');

  const iosUrl = 'https://rr2---sn.googlevideo.com/videoplayback?c=IOS&itag=140';
  const localIosHdrs = local.buildUpstreamMediaHeaders(iosUrl, WEB_UA, 'SID=secret', true, '');
  const cloudIosHdrs = buildUpstreamHeaders(iosUrl, 'SID=secret');
  assert.equal(localIosHdrs['User-Agent'], cloudIosHdrs['User-Agent']);
  assert.equal(localIosHdrs['Cookie'], undefined);

  // Web streams keep Cookie + Origin + Referer when sendWebOrigin=true
  const webUrl = 'https://rr2---sn.googlevideo.com/videoplayback?c=WEB_CREATOR&itag=137';
  const localWebHdrs = local.buildUpstreamMediaHeaders(webUrl, WEB_UA, 'SID=secret', true, '');
  const cloudWebHdrs = buildUpstreamHeaders(webUrl, 'SID=secret');
  assert.equal(localWebHdrs['User-Agent'], cloudWebHdrs['User-Agent']);
  assert.equal(localWebHdrs['Cookie'], 'SID=secret');
  assert.equal(localWebHdrs['Origin'], 'https://www.youtube.com');
});

test('LocalApiHelpers prefers original default audio over auto-dubbed tracks and H.264 MP4 for video', async () => {
  const local = await loadLocalApiHelpers();

  const defaultAac = local.scoreAudioCandidate(true, true, 'audio/mp4; codecs="mp4a.40.2"', 'mp4a.40.2', 128000);
  const autoDubHighBitrate = local.scoreAudioCandidate(false, true, 'audio/mp4; codecs="mp4a.40.2"', 'mp4a.40.2', 256000);
  const untaggedOpus = local.scoreAudioCandidate(false, false, 'audio/webm; codecs="opus"', 'opus', 160000);
  assert.ok(defaultAac > untaggedOpus);
  assert.ok(untaggedOpus > autoDubHighBitrate);

  const avcMp4 = local.scoreVideoCandidate('video/mp4; codecs="avc1.640028"', 'avc1.640028', 30, 2_000_000);
  const vp9Webm = local.scoreVideoCandidate('video/webm; codecs="vp9"', 'vp9', 60, 4_000_000);
  const av1Mp4 = local.scoreVideoCandidate('video/mp4; codecs="av01.0.08M.08"', 'av01.0.08M.08', 60, 5_000_000);
  assert.ok(avcMp4 > vp9Webm);
  assert.ok(vp9Webm > av1Mp4, 'Default software-safe scoring must prefer VP9 over AV1 at 1440p/2160p');

  const av1Preferred = local.scoreVideoCandidate('video/mp4; codecs="av01.0.08M.08"', 'av01.0.08M.08', 60, 5_000_000, true);
  assert.ok(av1Preferred > vp9Webm);
  assert.ok(avcMp4 > av1Preferred);
});

test('LocalApiHelpers extracts escaped/unescaped YouTube player IDs and computes Bluetooth A/V sync delays', async () => {
  const local = await loadLocalApiHelpers();

  assert.equal(local.extractYouTubePlayerId('scriptUrl = "https:\\/\\/www.youtube.com\\/s\\/player\\/1ba5f3ca\\/www-widgetapi.vflset\\/www-widgetapi.js"'), '1ba5f3ca');
  assert.equal(local.extractYouTubePlayerId('src="/s/player/A1B2C3D4/tv-player-ias.vflset/tv-player-ias.js"'), 'a1b2c3d4');
  assert.equal(local.extractYouTubePlayerId('no player hash here'), '');

  assert.equal(local.audioRouteKindFromDeviceType(local.AUDIO_DEVICE_BLUETOOTH_A2DP), 'bt_a2dp');
  assert.equal(local.audioRouteKindFromDeviceType(local.AUDIO_DEVICE_BLUETOOTH_SCO), 'bt_sco');
  assert.equal(local.audioRouteKindFromDeviceType(local.AUDIO_DEVICE_NEARLINK), 'nearlink');
  assert.equal(local.audioRouteKindFromDeviceType(local.AUDIO_DEVICE_WIRED_HEADSET), 'wired');
  assert.equal(local.audioRouteKindFromDeviceType(local.AUDIO_DEVICE_SPEAKER), 'speaker');

  // Negative mpv audio-delay advances audio (= delays video) to compensate late Bluetooth A2DP output
  assert.equal(local.computeAutoAudioDelayMs(local.AUDIO_DEVICE_BLUETOOTH_A2DP, true), -160);
  assert.equal(local.computeAutoAudioDelayMs(local.AUDIO_DEVICE_BLUETOOTH_SCO, true), -100);
  assert.equal(local.computeAutoAudioDelayMs(local.AUDIO_DEVICE_NEARLINK, true), -35);
  assert.equal(local.computeAutoAudioDelayMs(local.AUDIO_DEVICE_SPEAKER, true), 0);
  assert.equal(local.computeAutoAudioDelayMs(local.AUDIO_DEVICE_BLUETOOTH_A2DP, false), 0);

  assert.equal(local.clampManualAudioDelayMs(720), 500);
  assert.equal(local.clampManualAudioDelayMs(-999), -500);
  assert.equal(local.clampManualAudioDelayMs(23), 25);
  assert.equal(local.computeEffectiveAudioDelayMs(local.AUDIO_DEVICE_BLUETOOTH_A2DP, true, -50), -210);
  assert.equal(local.computeEffectiveAudioDelayMs(local.AUDIO_DEVICE_BLUETOOTH_A2DP, false, -50), -50);
  assert.equal(local.computeEffectiveAudioDelayMs(local.AUDIO_DEVICE_SPEAKER, true, 75), 75);
});

test('LocalApiHelpers extracts modern engagementToolbarSurfaceEntityPayload comment actions + cleans Home labels + parses VTT', async () => {
  const local = await loadLocalApiHelpers();

  const surface = {
    likeCommand: { innertubeCommand: { performCommentActionEndpoint: { action: 'ACT_LIKE_1' } } },
    unlikeCommand: { innertubeCommand: { performCommentActionEndpoint: { action: 'ACT_UNLIKE_1' } } },
    dislikeCommand: { innertubeCommand: { performCommentActionEndpoint: { action: 'ACT_DISLIKE_1' } } },
    undislikeCommand: { innertubeCommand: { performCommentActionEndpoint: { action: 'ACT_UNDISLIKE_1' } } },
    replyCommand: {
      innertubeCommand: {
        createCommentReplyDialogEndpoint: {
          dialog: {
            commentReplyDialogRenderer: {
              replyButton: {
                buttonRenderer: {
                  serviceEndpoint: {
                    createCommentReplyEndpoint: { createReplyParams: 'REPLY_PARAM_XYZ' }
                  }
                }
              }
            }
          }
        }
      }
    }
  };
  const acts = local.extractCommentToolbarActions(surface, {});
  assert.equal(acts.likeAction, 'ACT_LIKE_1');
  assert.equal(acts.unlikeAction, 'ACT_UNLIKE_1');
  assert.equal(acts.dislikeAction, 'ACT_DISLIKE_1');
  assert.equal(acts.undislikeAction, 'ACT_UNDISLIKE_1');
  assert.equal(acts.replyParams, 'REPLY_PARAM_XYZ');

  // Home labels: remove Custom Feed, keep 全部/All/localized-All first across all 16 locales, preserve 新发现/音乐
  assert.deepEqual(
    local.cleanHomeLabels(['音乐', '自定义信息流', '全部', '新发现', 'Custom Feed', '音乐']),
    ['全部', '音乐', '新发现']
  );
  for (const allWord of ['All', '全部', 'すべて', '전체', 'Alle', 'Todo', 'Todos', 'Tous', 'Tutti', 'Alles', 'Wszystkie', 'Tudo', 'Все', 'Tümü', 'الكل']) {
    assert.equal(local.isAllChipLabel(allWord), true, `expected isAllChipLabel(${allWord}) === true`);
    assert.deepEqual(local.cleanHomeLabels(['Music', allWord, 'Gaming']), [allWord, 'Music', 'Gaming']);
  }
  const prefsSrc = fs.readFileSync(path.join(ETS_PLAYER_DIR, 'PlaybackPreferences.ets'), 'utf8');
  assert.ok(prefsSrc.includes('export function uiLocaleToYouTubeHl('), 'PlaybackPreferences must map UI locale to YouTube hl');
  assert.ok(prefsSrc.includes('export function effectiveYouTubeLanguage('), 'PlaybackPreferences must resolve effective YouTube hl from UI locale when contentLanguage is default');

  // Caption URL allowlist & VTT parity with captions.mjs
  assert.equal(local.isAllowedTimedTextUrl('https://www.youtube.com/api/timedtext?v=dQw4w9WgXcQ'), true);
  assert.equal(local.isAllowedTimedTextUrl('https://evil.example.com/api/timedtext?v=dQw4w9WgXcQ'), false);
  const vttSample = 'WEBVTT\n\n00:00:01.000 --> 00:00:03.500\n<b>Hello</b> world\n\n00:00:04.000 --> 00:00:06.000\nSecond line\n';
  const localVtt = local.parseVttCueBlocks(vttSample);
  const cloudVtt = parseVttCues(vttSample);
  assert.equal(localVtt.length, cloudVtt.length);
  assert.equal(localVtt[0].startMs, cloudVtt[0].startMs);
  assert.equal(localVtt[0].endMs, cloudVtt[0].endMs);
  assert.equal(localVtt[0].text, cloudVtt[0].text);
});

test('Local engine structural parity: zero circular imports, unified dispatch, invalidation, and cloud isolation', () => {
  const streamSrc = fs.readFileSync(path.join(ETS_PLAYER_DIR, 'LocalStreamSolver.ets'), 'utf8');
  const proxySrc = fs.readFileSync(path.join(ETS_PLAYER_DIR, 'LocalMediaProxy.ets'), 'utf8');
  const innerTubeSrc = fs.readFileSync(path.join(ETS_PLAYER_DIR, 'LocalInnerTubeClient.ets'), 'utf8');
  const captionSrc = fs.readFileSync(path.join(ETS_PLAYER_DIR, 'LocalCaptionClient.ets'), 'utf8');
  const remoteSrc = fs.readFileSync(path.join(ETS_PLAYER_DIR, 'RemoteBridgeClient.ets'), 'utf8');
  const searchSrc = fs.readFileSync(path.join(ROOT, 'entry/src/main/ets/pages/SearchPage.ets'), 'utf8');

  // LocalStreamSolver must NOT import LocalInnerTubeClient (breaks circularity) and must guard prewarm in Cloud mode
  assert.equal(streamSrc.includes("from './LocalInnerTubeClient'"), false);
  assert.ok(streamSrc.includes('if (isBridgeActiveNow())'));
  assert.ok(streamSrc.includes('LocalMediaProxy.ensureListening()'));
  assert.ok(streamSrc.includes('scheduleDirectHeadWarm'));
  assert.ok(streamSrc.includes('resolvePreferredPlaybackHeight'));
  assert.ok(streamSrc.includes('verifyVodPastCutoff'));
  assert.ok(streamSrc.includes("ensureEjsReady('tcl'"));

  // LocalMediaProxy must use adaptive chunking, mid-chunk retry recovery, and head-hit next-chunk pipelining
  assert.ok(proxySrc.includes('selectLocalChunkSize'));
  assert.ok(proxySrc.includes('MAX_CHUNK_RETRIES'));
  assert.ok(proxySrc.includes('parseClenFromUrl'));
  assert.ok(proxySrc.includes('PrefetchedLocalChunk'));

  // LocalInnerTubeClient must parse engagementToolbarSurfaceEntityPayload, cache browse/channel metadata,
  // cap watch comments grace, deduplicate in-flight requests, retry transient reads, and prefetch streams
  assert.ok(innerTubeSrc.includes('engagementToolbarSurfaceEntityPayload'));
  assert.ok(innerTubeSrc.includes('LocalStreamSolver.prefetchIds'));
  assert.ok(innerTubeSrc.includes('FEsubscriptions'));
  assert.ok(innerTubeSrc.includes('FEtrending'));
  assert.ok(innerTubeSrc.includes('browseCache'));
  assert.ok(innerTubeSrc.includes('channelIdCache'));
  assert.ok(innerTubeSrc.includes('channelMetaCache'));
  assert.ok(innerTubeSrc.includes('WATCH_COMMENTS_GRACE_MS = 1800'));
  assert.ok(innerTubeSrc.includes('isRetryableInnerTubeReadEndpoint'));
  assert.ok(innerTubeSrc.includes('INNERTUBE_MAX_LIMIT_BYTES'));
  assert.ok(innerTubeSrc.includes('watchInFlight'));
  assert.ok(innerTubeSrc.includes('browseInFlight'));

  // LocalCaptionClient must support 4 clients (VISIONOS/ANDROID/IOS + authed WEB), VTT, Cookie,
  // 3-worker translation, catalog in-flight dedupe, and bounded LRU textTranslateCache
  assert.ok(captionSrc.includes('TRANSLATE_CONCURRENCY = 3'));
  assert.ok(captionSrc.includes('parseVttCueBlocks'));
  assert.ok(captionSrc.includes("'IOS'"));
  assert.ok(captionSrc.includes('buildYouTubeSapisidAuthHeader'));
  assert.ok(captionSrc.includes('textTranslateCache'));
  assert.ok(captionSrc.includes('catalogInFlight'));

  // RemoteBridgeClient must forward invalidation, warmBytes, hybrid cache lookup, preferred height, and caption cache clear to local engine
  assert.ok(remoteSrc.includes('LocalStreamSolver.invalidate(videoId)'));
  assert.ok(remoteSrc.includes('LocalCaptionClient.clearCaches()'));
  assert.ok(remoteSrc.includes('LocalStreamSolver.preloadBatch(ids, targetHeight, warmBytes)'));
  assert.ok(remoteSrc.includes('if (!isBridgeConfigured(cfg.enabled, cfg.serverUrl, cfg.token) || !cfg.proxyMedia) {\n      return LocalStreamSolver.getCachedManifest(videoId, targetHeight);'));
  assert.ok(remoteSrc.includes('resolvePreferredPlaybackHeight(cfg.maxHeight)'));

  const shortsPreloaderSrc = fs.readFileSync(path.join(ETS_PLAYER_DIR, 'ShortsPreloader.ets'), 'utf8');
  assert.ok(shortsPreloaderSrc.includes('resolvePreferredPlaybackHeight(cfg.maxHeight)'));

  // SearchPage must use unified RemoteBridgeClient.fetchSearchSuggestions without separate local HTTP branch
  assert.equal(searchSrc.includes('suggestqueries.google.com'), false);
  assert.ok(searchSrc.includes('RemoteBridgeClient.fetchSearchSuggestions'));

  // A/V sync & local playback stability invariants
  const mpvBridgeSrc = fs.readFileSync(path.join(ROOT, 'entry/src/main/cpp/mpv_bridge.cpp'), 'utf8');
  const audioSyncSrc = fs.readFileSync(path.join(ETS_PLAYER_DIR, 'AudioSyncManager.ets'), 'utf8');
  const kitAudioSyncSrc = fs.readFileSync(
    path.join(ROOT, 'vendor/qseries-kits/qmediakit/src/main/ets/sync/QAudioSyncManager.ets'),
    'utf8'
  );
  assert.ok(mpvBridgeSrc.includes('"setAudioDelay"'));
  assert.ok(mpvBridgeSrc.includes('"avsync"'));
  assert.ok(mpvBridgeSrc.includes('hardwareDecode ? "vo" : "decoder+vo"'));
  assert.ok(mpvBridgeSrc.includes('{"audio-buffer", "0.2"}'));
  assert.ok(kitAudioSyncSrc.includes("on('preferOutputDeviceChangeForRendererInfo'"));
  assert.ok(audioSyncSrc.includes("from '@qseries/qmediakit'") && audioSyncSrc.includes('QAudioSyncManager'));
  assert.ok(streamSrc.includes('verifyPreparedEjsSolver'));
  assert.ok(streamSrc.includes('isPlaybackBusy'));
  assert.ok(streamSrc.includes('EJS solve produced no solution'));
  assert.ok(streamSrc.includes('_v4.json'));
});

test('Comment custom emoji runs & translation helpers match between Cloud and LocalApiHelpers', async () => {
  const local = await loadLocalApiHelpers();

  const contentText = '大大的流量進去小號那段沒放出來:face-blue-smiling::face-blue-smiling::face-blue-smiling:👍';
  const i0 = contentText.indexOf(':face-blue-smiling:');
  const i1 = contentText.indexOf(':face-blue-smiling:', i0 + 19);
  const i2 = contentText.indexOf(':face-blue-smiling:', i1 + 19);
  const i3 = contentText.indexOf('👍');
  const contentPayload = {
    content: contentText,
    attachmentRuns: [
      {
        startIndex: i0,
        length: 19,
        element: {
          type: {
            imageType: {
              image: {
                sources: [{ url: 'https://lh3.googleusercontent.com/cktIaPxFwnrPwn-alHvnvedHLUJwbHi8HCK3AgbHpphrMAW99qw0bDfxuZagSY5ieE9BBrA=s16-w24-h24-c-k-nd', width: 16, height: 16 }],
              },
            },
          },
          properties: { accessibilityProperties: { label: 'face-blue-smiling' } },
        },
      },
      {
        startIndex: i1,
        length: 19,
        element: {
          type: {
            imageType: {
              image: {
                sources: [{ url: 'https://lh3.googleusercontent.com/cktIaPxFwnrPwn-alHvnvedHLUJwbHi8HCK3AgbHpphrMAW99qw0bDfxuZagSY5ieE9BBrA=s16-w24-h24-c-k-nd', width: 16, height: 16 }],
              },
            },
          },
          properties: { accessibilityProperties: { label: 'face-blue-smiling' } },
        },
      },
      {
        startIndex: i2,
        length: 19,
        element: {
          type: {
            imageType: {
              image: {
                sources: [{ url: 'https://lh3.googleusercontent.com/cktIaPxFwnrPwn-alHvnvedHLUJwbHi8HCK3AgbHpphrMAW99qw0bDfxuZagSY5ieE9BBrA=s16-w24-h24-c-k-nd', width: 16, height: 16 }],
              },
            },
          },
          properties: { accessibilityProperties: { label: 'face-blue-smiling' } },
        },
      },
      {
        startIndex: i3,
        length: 2,
        element: {
          type: {
            imageType: {
              image: {
                sources: [{ url: 'https://www.youtube.com/s/gaming/emoji/7ff574f2/emoji_u1f44d.png', width: 16, height: 16 }],
              },
            },
          },
          properties: { accessibilityProperties: { label: '👍' } },
        },
      },
    ],
  };

  const cloudRuns = extractCommentRunsFromContent(contentPayload);
  const localRuns = local.extractCommentRunsFromContent(contentPayload);
  assert.deepEqual(localRuns, cloudRuns);
  assert.equal(localRuns.length, 5);
  assert.equal(localRuns[0].text, '大大的流量進去小號那段沒放出來');
  assert.equal(localRuns[0].image, '');
  assert.equal(localRuns[1].text, ':face-blue-smiling:');
  assert.ok(localRuns[1].image.startsWith('https://lh3.googleusercontent.com/'));
  assert.equal(localRuns[4].text, '👍');
  assert.equal(localRuns[4].image, '');

  // Fallback shortcode resolution when legacy qCloud omits runs
  const fallbackRuns = local.resolveCommentEmojiRuns('太棒了:face-blue-smiling::oops:');
  assert.equal(fallbackRuns.length, 3);
  assert.equal(fallbackRuns[1].text, ':face-blue-smiling:');
  assert.ok(fallbackRuns[1].image.startsWith('https://yt3.ggpht.com/'));
  assert.equal(fallbackRuns[2].text, ':oops:');
  assert.ok(fallbackRuns[2].image.startsWith('https://yt3.ggpht.com/'));

  // Emoji-preserving translation payload & restoration
  const trPayload = local.buildEmojiPreservingTranslatePayload(contentPayload.content, localRuns);
  assert.equal(trPayload.imageRuns.length, 3);
  assert.ok(trPayload.templateText.includes('\u27E60\u27E7'));
  const restored = local.restoreTranslatedRuns('大大的流量进去小号那段没放出来 ⟦0⟧ ⟦1⟧ ⟦2⟧ 👍', trPayload.imageRuns);
  assert.equal(restored[0].text, '大大的流量进去小号那段没放出来');
  assert.equal(restored[1].image, trPayload.imageRuns[0].image);
  assert.equal(restored[2].image, trPayload.imageRuns[1].image);
  assert.equal(restored[3].image, trPayload.imageRuns[2].image);
  assert.equal(restored[4].text, '👍');

  // Translatable text detection & target language normalization
  assert.equal(local.hasTranslatableCommentText(':face-blue-smiling::oops: 👍'), false);
  assert.equal(local.hasTranslatableCommentText('Nice video :face-blue-smiling:'), true);
  assert.equal(local.normalizeCommentTranslateTarget('zh-Hans'), 'zh-CN');
  assert.equal(local.normalizeCommentTranslateTarget('zh-Hant'), 'zh-TW');
  assert.equal(local.normalizeCommentTranslateTarget('en-GB'), 'en');
  assert.equal(local.normalizeCommentTranslateTarget('ja-JP'), 'ja');

  // MediaProxy allowlist supports gstatic emoji assets while keeping non-emoji youtube.com blocked
  assert.equal(isAllowedMediaUrl('https://fonts.gstatic.com/s/e/notoemoji/15.1/1f600/32.png'), true);
  assert.equal(isAllowedMediaUrl('https://www.youtube.com/s/gaming/emoji/7ff574f2/emoji_u1f44d.png'), true);
  assert.equal(isAllowedMediaUrl('https://www.youtube.com/watch?v=dQw4w9WgXcQ'), false);
});

test('Live HLS path-segment client tags & chronological subscriptions sorting match Cloud and LocalApiHelpers', async () => {
  const local = await loadLocalApiHelpers();
  const { parseRelativeAgeMinutes, sortCardsChronologically } = await import('../src/feedSort.mjs');
  const { buildUpstreamHeaders } = await import('../src/mediaProxy.mjs');

  const hlsUrls = [
    'https://manifest.googlevideo.com/api/manifest/hls_variant/c/IOS/file/index.m3u8',
    'https://rr1.googlevideo.com/videoplayback/id/abc/c/VISIONOS/file/seg.ts',
    'https://manifest.googlevideo.com/api/manifest/hls_playlist/c/TVHTML5/file/index.m3u8',
  ];
  for (const url of hlsUrls) {
    const cloudHdr = buildUpstreamHeaders(url, 'SID=secret');
    const localHdr = local.buildUpstreamMediaHeaders(url, '', 'SID=secret', true);
    assert.equal(localHdr['User-Agent'], cloudHdr['User-Agent'], `UA mismatch for ${url}`);
    assert.equal(localHdr['Cookie'], undefined);
    assert.equal(cloudHdr['Cookie'], undefined);
  }

  const mixed = [
    { id: 'old1', title: 'Old', stats: '50K views · 3 weeks ago', duration: '10:00' },
    { id: 'yr1', title: 'Year', stats: '1M views · 1 year ago', duration: '12:00' },
    { id: 'es1', title: 'ES recent', stats: '2K visualizaciones · hace 2 horas', duration: '4:00' },
    { id: 'zh1', title: 'ZH newest', stats: '300次观看 · 15分钟前', duration: '3:00' },
    { id: 'tw1', title: 'TW day', stats: '1K 次觀看 · 1天前', duration: '6:00' },
    { id: 'live1', title: 'Live', stats: '4.2K watching', duration: 'LIVE' },
    { id: 'an1', title: 'An hour', stats: '900 views · Streamed an hour ago', duration: '50:00' },
    { id: 'unk1', title: 'Unknown A', stats: '100 views', duration: '1:00' },
    { id: 'unk2', title: 'Unknown B', stats: '200 views', duration: '2:00' },
  ];
  for (const c of mixed) {
    assert.equal(local.parseRelativeAgeMinutes(c.stats, c.duration), parseRelativeAgeMinutes(c.stats, c.duration));
  }
  const cloudSorted = sortCardsChronologically(mixed).map((c) => c.id);
  const localSorted = local.sortCardsChronologically(mixed).map((c) => c.id);
  assert.deepEqual(localSorted, cloudSorted);
  assert.deepEqual(cloudSorted, ['live1', 'zh1', 'an1', 'es1', 'tw1', 'old1', 'yr1', 'unk1', 'unk2']);
});

test('PlayerGesturePolicy restricts brightness/volume to outer 25% bands and reserves middle 50% for fullscreen swipe', async () => {
  const kitPolicyPath = path.join(ROOT, 'vendor/qseries-kits/qmediakit/src/main/ets/policy/QPlayerGesturePolicy.ets');
  const srcPath = path.join(ETS_PLAYER_DIR, 'PlayerGesturePolicy.ets');
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'qtube-gesture-policy-'));
  const tmpKitFile = path.join(tmpDir, 'QPlayerGesturePolicy.mjs');
  const tmpFile = path.join(tmpDir, 'PlayerGesturePolicy.mjs');
  fs.writeFileSync(tmpKitFile, stripTypeScriptTypes(fs.readFileSync(kitPolicyPath, 'utf8'), { mode: 'strip' }), 'utf8');
  const jsCode = stripTypeScriptTypes(fs.readFileSync(srcPath, 'utf8'), { mode: 'strip' }).replace(
    /(['"])@qseries\/qmediakit\1/g,
    JSON.stringify(pathToFileURL(tmpKitFile).href)
  );
  fs.writeFileSync(tmpFile, jsCode, 'utf8');
  let policy;
  try {
    policy = await import(pathToFileURL(tmpFile).href);
  } finally {
    try { fs.rmSync(tmpDir, { recursive: true, force: true }); } catch (_) {}
  }

  const W = 400;
  const H = 225;
  // System back-gesture edges excluded
  assert.equal(policy.classifyVerticalGestureZone(10, 110, W, H, false, false), 'none');
  assert.equal(policy.classifyVerticalGestureZone(390, 110, W, H, false, false), 'none');
  // Top & bottom exclusion bars
  assert.equal(policy.classifyVerticalGestureZone(60, 20, W, H, false, false), 'none');
  assert.equal(policy.classifyVerticalGestureZone(200, 210, W, H, false, false), 'none');
  // Left 25% -> brightness (< 100)
  assert.equal(policy.classifyVerticalGestureZone(30, 110, W, H, false, false), 'brightness');
  assert.equal(policy.classifyVerticalGestureZone(99, 110, W, H, false, false), 'brightness');
  // Center 50% -> fullscreen ([100, 300])
  assert.equal(policy.classifyVerticalGestureZone(100, 110, W, H, false, false), 'fullscreen');
  assert.equal(policy.classifyVerticalGestureZone(200, 110, W, H, false, false), 'fullscreen');
  assert.equal(policy.classifyVerticalGestureZone(300, 110, W, H, false, false), 'fullscreen');
  // Right 25% -> volume (> 300)
  assert.equal(policy.classifyVerticalGestureZone(301, 110, W, H, false, false), 'volume');
  assert.equal(policy.classifyVerticalGestureZone(370, 110, W, H, false, false), 'volume');

  // Unfolded tablet / wide watch layout gesture invariants in Watch.ets:
  // outer Scroll must reject built-in PAN_GESTURE when touch starts on playback surface,
  // touch-down coordinates must anchor zone classification, and controlSurfaceTouch must match timestamp.
  const watchSrc = fs.readFileSync(path.join(ROOT, 'entry/src/main/ets/pages/Watch.ets'), 'utf8');
  assert.ok(watchSrc.includes('.onGestureRecognizerJudgeBegin('));
  assert.ok(watchSrc.includes('GestureControl.GestureType.PAN_GESTURE'));
  assert.ok(watchSrc.includes('GestureJudgeResult.REJECT'));
  assert.ok(watchSrc.includes('this.playbackTouchDownWindowX - originX'));
  assert.ok(watchSrc.includes('this.controlSurfaceTouchDownSig'));
  assert.ok(watchSrc.includes('this.playbackTouchDownSig'));
  assert.ok(watchSrc.includes('clearVolumeInitTimer()'));
});

test('Tablet/PC Shorts layout: Qwitter-width icon-only left rail + docked right comments sidebar', async () => {
  const srcPath = path.join(ETS_PLAYER_DIR, 'DisplayLayoutPolicy.ets');
  const rawTs = fs.readFileSync(srcPath, 'utf8');
  const jsCode = stripTypeScriptTypes(rawTs, { mode: 'strip' });
  const tmpFile = path.join(os.tmpdir(), `qtube-display-policy-${process.pid}-${Date.now()}.mjs`);
  fs.writeFileSync(tmpFile, jsCode, 'utf8');
  let policy;
  try {
    policy = await import(pathToFileURL(tmpFile).href);
  } finally {
    try { fs.unlinkSync(tmpFile); } catch (_) {}
  }

  // Left compact icon-only rail matches Qwitter tablet width (64 < 840, 68 >= 840)
  assert.equal(policy.computeCompactSideRailWidth(640), 64);
  assert.equal(policy.computeCompactSideRailWidth(720), 64);
  assert.equal(policy.computeCompactSideRailWidth(839), 64);
  assert.equal(policy.computeCompactSideRailWidth(840), 68);
  assert.equal(policy.computeCompactSideRailWidth(1280), 68);

  // Side rail triggers at >= 640vp regardless of portrait/landscape aspect so near-square foldables
  // (e.g. 747x724 vs 747x790 when safe areas toggle) NEVER oscillate and freeze the UI thread.
  assert.equal(policy.shouldUseSideRail(412, 915, false), false); // phone portrait
  assert.equal(policy.shouldUseSideRail(639, 800, false), false);
  assert.equal(policy.shouldUseSideRail(640, 800, false), true);
  assert.equal(policy.shouldUseSideRail(747, 724, false), true); // unfolded foldable with safe areas
  assert.equal(policy.shouldUseSideRail(747, 790, false), true); // unfolded foldable ignoring safe areas
  assert.equal(policy.shouldUseSideRail(1280, 800, true), false); // TV excluded

  // Right Shorts comments sidebar matches Qgram widths (252 / 276 / 304 / 332vp) while keeping >=300vp for video
  assert.equal(policy.computeShortsCommentsSidebarWidth(559), 0);
  assert.equal(policy.computeShortsCommentsSidebarWidth(656), 252); // 720 - 64
  assert.equal(policy.computeShortsCommentsSidebarWidth(812), 276); // 880 - 68
  assert.equal(policy.computeShortsCommentsSidebarWidth(972), 304); // 1040 - 68
  assert.equal(policy.computeShortsCommentsSidebarWidth(1212), 332); // 1280 - 68
  assert.ok(560 - policy.computeShortsCommentsSidebarWidth(560) >= 300);

  // Regular video docked right comments on unfolded tablet/foldable & PC (matching Shorts sidebar width)
  assert.equal(policy.computeWatchCommentsSidebarWidth(390, 844, false, false), 0); // folded phone portrait
  assert.equal(policy.computeWatchCommentsSidebarWidth(844, 390, false, false), 0); // phone landscape (<500h)
  assert.equal(policy.computeWatchCommentsSidebarWidth(1280, 800, false, true), 0); // TV excluded
  assert.equal(policy.computeWatchCommentsSidebarWidth(747, 813, false, false), 252); // unfolded foldable
  assert.equal(policy.computeWatchCommentsSidebarWidth(1040, 720, false, false), 304); // tablet landscape
  assert.equal(policy.computeWatchCommentsSidebarWidth(1280, 800, true, false), 332); // PC window
  assert.equal(policy.computeWatchCommentsSidebarWidth(900, 460, true, false), 276); // compact PC window

  // TiktoQ-style Home filter chip partitioning
  const ytChips = ['All', 'News', 'Music', 'Gaming', 'Live', 'Podcasts', 'Tech'];
  const phonePart = policy.partitionHomeFilterChips(ytChips, 'Podcasts', 390, false);
  assert.equal(phonePart.inlineChips[0], 'All');
  assert.ok(phonePart.inlineChips.length >= 2 && phonePart.inlineChips.length <= 3);
  assert.ok(phonePart.overflowChips.includes('Podcasts'));
  assert.equal(phonePart.selectedInOverflow, true);

  const shortList = policy.partitionHomeFilterChips(['All', 'News', 'Music'], 'News', 390, false);
  assert.deepEqual(shortList.inlineChips, ['All', 'News', 'Music']);

  // BUG-000275: phone/foldable default browseOrientation uses auto_rotation_restricted
  // (respects system rotation lock while allowing landscape rotation), preserving tablet/2in1/TV/external.
  const phonePolicy = policy.evaluateDisplayPolicy({
    deviceType: 'phone',
    displayWidthVp: 412,
    displayHeightVp: 915,
    windowWidthVp: 412,
    windowHeightVp: 915,
    isExternalDisplay: false,
    isFloatingWindow: false
  });
  assert.equal(phonePolicy.browseOrientation, 'auto_rotation_restricted');
  const tabletPolicy = policy.evaluateDisplayPolicy({
    deviceType: 'tablet',
    displayWidthVp: 1024,
    displayHeightVp: 640,
    windowWidthVp: 1024,
    windowHeightVp: 640,
    isExternalDisplay: false,
    isFloatingWindow: false
  });
  assert.equal(tabletPolicy.browseOrientation, 'follow_desktop');
  const tvPolicy = policy.evaluateDisplayPolicy({
    deviceType: 'tv',
    displayWidthVp: 1920,
    displayHeightVp: 1080,
    windowWidthVp: 1920,
    windowHeightVp: 1080,
    isExternalDisplay: false,
    isFloatingWindow: false
  });
  assert.equal(tvPolicy.browseOrientation, 'unchanged');
  const extPolicy = policy.evaluateDisplayPolicy({
    deviceType: 'phone',
    displayWidthVp: 1920,
    displayHeightVp: 1080,
    windowWidthVp: 1920,
    windowHeightVp: 1080,
    isExternalDisplay: true,
    isFloatingWindow: false
  });
  assert.equal(extPolicy.browseOrientation, 'landscape');
  const mirrorPolicy = policy.evaluateDisplayPolicy({
    deviceType: 'phone',
    displayWidthVp: 412,
    displayHeightVp: 915,
    windowWidthVp: 412,
    windowHeightVp: 915,
    isExternalDisplay: false,
    isFloatingWindow: false,
    hasMirrorOrExternalDisplay: true
  });
  assert.equal(mirrorPolicy.browseOrientation, 'auto_rotation_landscape');

  // BUG-000282 / BUG-000283 / BUG-000284 / BUG-000290 invariants
  const mpvBridgeSrc = fs.readFileSync(path.join(ROOT, 'entry/src/main/cpp/mpv_bridge.cpp'), 'utf8');
  const whitelistBlock = mpvBridgeSrc.slice(
    mpvBridgeSrc.indexOf('const char* HwDecCodecsWhitelist()'),
    mpvBridgeSrc.indexOf('napi_value Create(')
  );
  assert.ok(whitelistBlock.includes('OH_AVCODEC_MIMETYPE_VIDEO_AVC'));
  assert.ok(whitelistBlock.includes('OH_AVCODEC_MIMETYPE_VIDEO_HEVC'));
  assert.equal(whitelistBlock.includes('OH_AVCODEC_MIMETYPE_VIDEO_VP8'), false);
  assert.equal(whitelistBlock.includes('OH_AVCODEC_MIMETYPE_VIDEO_VP9'), false);
  assert.equal(whitelistBlock.includes('OH_AVCODEC_MIMETYPE_VIDEO_AV1'), false);
  assert.ok(mpvBridgeSrc.includes('hwdecFallbackTriggered'));
  assert.ok(mpvBridgeSrc.includes('Stride change unsupported'));

  const watchBugfixSrc = fs.readFileSync(path.join(ROOT, 'entry/src/main/ets/pages/Watch.ets'), 'utf8');
  assert.ok(watchBugfixSrc.includes('hwdecFallbackForCurrentVideo'));
  assert.ok(watchBugfixSrc.includes('triedLocalAfterBridgeMediaFail'));
  assert.equal(watchBugfixSrc.includes('if (this.firstPartySource && this.embedDenied)'), false);
  assert.ok(watchBugfixSrc.includes('!this.embedDenied && !this.embeddingBlocked'));
  assert.ok(watchBugfixSrc.includes('fetchStreamManifest(id, preferredHeight, false, false)'));
  assert.ok(watchBugfixSrc.includes('this.initialVideo.shorts ? 8000 : (bridgeActive ? 15000 : 10000)'));

  const deploySrc = fs.readFileSync(path.join(ETS_PLAYER_DIR, 'VpsDeployService.ets'), 'utf8');
  const serverSrc = fs.readFileSync(path.join(ROOT, 'bridge/src/server.mjs'), 'utf8');
  const bundledMatch = deploySrc.match(/BUNDLED_BRIDGE_API_VERSION:\s*string\s*=\s*'([^']+)'/);
  const serverMatch = serverSrc.match(/export const BRIDGE_VERSION = '([^']+)'/);
  assert.ok(bundledMatch && serverMatch && bundledMatch[1] === serverMatch[1]);
  assert.deepEqual(shortList.overflowChips, []);
  assert.equal(shortList.selectedInOverflow, false);

  const tabletPart = policy.partitionHomeFilterChips(ytChips, 'All', 1000, false);
  assert.equal(tabletPart.inlineChips.length, 5);
  assert.deepEqual(tabletPart.overflowChips, ['Podcasts', 'Tech']);
  assert.equal(tabletPart.selectedInOverflow, false);

  // Subscriptions & Home shared video card grid sizing + pinch-to-zoom bounds
  assert.equal(policy.computeFeedGridColumns(362, 220, 2), 2); // phone portrait
  assert.equal(policy.computeFeedGridColumns(655, 220, 2), 3); // unfolded foldable (matches Home, not oversized 2-col)
  assert.equal(policy.computeFeedGridColumns(1184, 220, 2), 6); // 1280vp tablet/PC
  // Pinch in (smaller cards -> more columns) & pinch out (larger cards -> fewer columns)
  const zoomedOutW = policy.computeResizedFeedCardWidth(655, 3, 0.80, 2);
  assert.ok(typeof zoomedOutW === 'number' && zoomedOutW >= 128 && zoomedOutW < 220);
  assert.equal(policy.computeFeedGridColumns(655, zoomedOutW, 2), 4);
  const zoomedInW = policy.computeResizedFeedCardWidth(655, 4, 1.25, 2);
  assert.ok(typeof zoomedInW === 'number' && zoomedInW >= 200 && zoomedInW <= 292);
  assert.equal(policy.computeFeedGridColumns(655, zoomedInW, 2), 3);
  assert.equal(policy.computeResizedFeedCardWidth(655, 3, 1.05, 2), undefined); // deadzone
  assert.equal(policy.computeResizedFeedCardWidth(655, 3, 1.25, 2), undefined); // 2-col (322.5vp) exceeds max 292vp

  // Structural checks in Index.ets, Watch.ets, and NativeBrowsePage.ets
  const indexSrc = fs.readFileSync(path.join(ROOT, 'entry/src/main/ets/pages/Index.ets'), 'utf8');
  const watchSrc = fs.readFileSync(path.join(ROOT, 'entry/src/main/ets/pages/Watch.ets'), 'utf8');
  const browseSrc = fs.readFileSync(path.join(ROOT, 'entry/src/main/ets/pages/NativeBrowsePage.ets'), 'utf8');
  assert.ok(browseSrc.includes("StorageLink('qtubeHomeCardWidth')"));
  assert.ok(browseSrc.includes('supportsGridPinchZoom()'));
  assert.ok(browseSrc.includes('resizeSubscriptionsCards()'));
  assert.ok(browseSrc.includes('computeFeedGridColumns('));
  assert.ok(indexSrc.includes('computeCompactSideRailWidth'));
  assert.ok(indexSrc.includes('isShortsSideRailMode()'));
  assert.ok(indexSrc.includes('this.sideRail(true)'));
  assert.ok(indexSrc.includes('shortsDesktopLayout: this.isShortsSideRailMode()'));
  assert.ok(indexSrc.includes('if (IS_PC_DEVICE || this.isShortsSideRailMode() || this.extendsWatchTop() || !IS_PC_DEVICE)'));
  assert.ok(indexSrc.includes('this.isShortsSideRailMode()) {\n      edges.push(LayoutSafeAreaEdge.BOTTOM)'));
  assert.ok(indexSrc.includes('homeCategoryPillGroup()'));
  assert.ok(indexSrc.includes('buildHomeChipsPopup()'));
  assert.ok(indexSrc.includes('prefetchDockedShortsComments('));
  assert.ok(!indexSrc.includes('this.filters()'));
  assert.ok(watchSrc.includes('computeShortsCommentsSidebarWidth'));
  assert.ok(watchSrc.includes('computeWatchCommentsSidebarWidth'));
  assert.ok(watchSrc.includes('hasDockedShortsComments()'));
  assert.ok(watchSrc.includes('hasDockedWatchComments()'));
  assert.ok(watchSrc.includes('hasDockedComments()'));
  assert.ok(watchSrc.includes('this.commentsPanel(true)'));
  assert.ok(watchSrc.includes('ensureDockedShortsCommentsLoaded('));
  assert.ok(watchSrc.includes('getCachedCommentsPage('));
});

test('1-shot initial comments token parity + YouTubeEngine fast comments cache/fallback', async () => {
  const { execFileSync } = await import('node:child_process');
  const localHelpers = await loadLocalApiHelpers();

  const vid = 'dQw4w9WgXcQ';
  const localTok = localHelpers.buildInitialCommentsContinuationToken(vid);
  assert.ok(localTok.length > 60);
  assert.equal(localHelpers.buildInitialCommentsContinuationToken('bad'), '');

  // Decode token bytes and verify exact protobuf structure + video ID + engagement panel ID
  const decoded = Buffer.from(decodeURIComponent(localTok), 'base64');
  assert.equal(decoded.length, 75);
  assert.ok(decoded.includes(Buffer.from(vid, 'ascii')));
  assert.ok(decoded.includes(Buffer.from('engagement-panel-comments-section', 'ascii')));

  // Run YouTubeEngine behavioral check with lightweight youtubei.js mock hook
  const mockDir = fs.mkdtempSync(path.join(os.tmpdir(), 'qtube-comments-hook-'));
  const hookPath = path.join(mockDir, 'mock-youtubei.mjs');
  fs.writeFileSync(
    hookPath,
    `import { registerHooks } from 'node:module';
const mockSrc = 'export class Innertube { static async create() { throw new Error("Innertube.create must not be called on fast path"); } } export const Log = { Level: { NONE: 0 }, setLevel() {} };';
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
  const script = `
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { YouTubeEngine, buildInitialCommentsContinuationToken } from './src/youtubeEngine.mjs';

const vid = ${JSON.stringify(vid)};
const localTok = ${JSON.stringify(localTok)};
const cloudTok = buildInitialCommentsContinuationToken(vid);
assert.equal(cloudTok, localTok);
assert.equal(buildInitialCommentsContinuationToken('bad'), '');

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'qtube-comments-fast-'));
const engine = new YouTubeEngine(tmpDir);
try {
  let getClientCalls = 0;
  let fastCalls = 0;
  engine._getClient = async () => {
    getClientCalls++;
    throw new Error('Should not initialize Innertube on fast path');
  };
  engine._postInnerTubeWeb = async (endpoint, bodyFields) => {
    fastCalls++;
    assert.equal(endpoint, 'next');
    assert.equal(bodyFields.continuation, cloudTok);
    return {
      onResponseReceivedEndpoints: [
        {
          reloadContinuationItemsCommand: {
            continuationItems: [
              {
                commentThreadRenderer: {
                  commentViewModel: {
                    commentViewModel: { commentId: 'c1', commentKey: 'ck1' }
                  }
                }
              }
            ]
          }
        }
      ],
      frameworkUpdates: {
        entityBatchUpdate: {
          mutations: [
            {
              entityKey: 'ck1',
              payload: {
                commentEntityPayload: {
                  key: 'ck1',
                  properties: {
                    commentId: 'c1',
                    content: { content: 'Fast comment!' },
                    publishedTime: '1m ago'
                  },
                  author: {
                    displayName: '@tester',
                    avatarThumbnailUrl: 'https://yt3.ggpht.com/a=s88'
                  }
                }
              }
            }
          ]
        }
      }
    };
  };

  // Concurrent calls deduplicate in-flight and cache subsequent hits
  const [p1, p2] = await Promise.all([
    engine.getCommentsPage({ videoId: vid, hl: 'en', gl: 'US' }),
    engine.getCommentsPage({ videoId: vid, hl: 'en', gl: 'US' })
  ]);
  assert.equal(fastCalls, 1);
  assert.equal(getClientCalls, 0);
  assert.equal(p1.comments.length, 1);
  assert.equal(p1.comments[0].message, 'Fast comment!');
  assert.deepEqual(p2, p1);

  const p3 = await engine.getCommentsPage({ videoId: vid, hl: 'en', gl: 'US' });
  assert.equal(fastCalls, 1);
  assert.deepEqual(p3, p1);

  // Invalidating comments cache forces a fresh fetch
  engine._invalidateCommentsCache(vid);
  await engine.getCommentsPage({ videoId: vid, hl: 'en', gl: 'US' });
  assert.equal(fastCalls, 2);

  // Empty fast-path response falls back cleanly to 2-step _fetchInitialComments
  let fallbackCalls = 0;
  engine._invalidateCommentsCache(vid);
  engine._postInnerTubeWeb = async () => ({});
  engine._getClient = async () => {
    getClientCalls++;
    return {};
  };
  engine._fetchInitialComments = async () => {
    fallbackCalls++;
    return { comments: [], commentCount: '0', continuation: '', hasMore: false, canComment: false, rawNext: null };
  };
  const pFallback = await engine.getCommentsPage({ videoId: vid, hl: 'en', gl: 'US' });
  assert.equal(fallbackCalls, 1);
  assert.equal(getClientCalls, 1);
  assert.equal(pFallback.commentCount, '0');
  console.log('FAST_COMMENTS_OK');
} finally {
  engine.shutdown();
  try { fs.rmSync(tmpDir, { recursive: true, force: true }); } catch (_) {}
}
`;
  try {
    const out = execFileSync(process.execPath, [`--import=${hookPath}`, '--input-type=module', '-e', script], {
      cwd: path.join(ROOT, 'bridge'),
      encoding: 'utf8',
      timeout: 15_000,
    });
    assert.ok(out.includes('FAST_COMMENTS_OK'));
  } finally {
    try { fs.rmSync(mockDir, { recursive: true, force: true }); } catch (_) {}
  }
});
