import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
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
  const mockDir = fs.mkdtempSync(path.join(os.tmpdir(), 'qtube-hq-mock-'));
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

test('FastTvSolver extracts safe YouTube stats tracking URLs and rejects unsafe hosts', () => {
  const solver = new FastTvSolver(os.tmpdir());
  const built = solver._buildStreamResult(
    'dQw4w9WgXcQ',
    {
      videoDetails: { title: 'Tracking Test', author: 'Test', lengthSeconds: '120' },
      playbackTracking: {
        videostatsPlaybackUrl: { baseUrl: 'https://s.youtube.com/api/stats/playback?ns=yt&docid=dQw4w9WgXcQ' },
        videostatsWatchtimeUrl: { baseUrl: 'https://s.youtube.com/api/stats/watchtime?ns=yt&docid=dQw4w9WgXcQ' }
      },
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
  assert.equal(built.result.playbackTrackingUrl, 'https://s.youtube.com/api/stats/playback?ns=yt&docid=dQw4w9WgXcQ');
  assert.equal(built.result.watchtimeTrackingUrl, 'https://s.youtube.com/api/stats/watchtime?ns=yt&docid=dQw4w9WgXcQ');

  const unsafeBuilt = solver._buildStreamResult(
    'dQw4w9WgXcQ',
    {
      videoDetails: { title: 'Unsafe Tracking', author: 'Test', lengthSeconds: '120' },
      playbackTracking: {
        videostatsPlaybackUrl: { baseUrl: 'https://evil.example.com/api/stats/playback' },
        videostatsWatchtimeUrl: { baseUrl: 'http://127.0.0.1:8080/internal' }
      },
      streamingData: {
        formats: [
          {
            itag: 18,
            mimeType: 'video/mp4; codecs="avc1.42001e, mp4a.40.2"',
            height: 360,
            width: 640,
            url: 'https://rr1---sn.googlevideo.com/videoplayback?m=1'
          }
        ]
      }
    },
    1080,
    'test',
    null
  );
  assert.ok(unsafeBuilt);
  assert.equal(unsafeBuilt.result.playbackTrackingUrl, '');
  assert.equal(unsafeBuilt.result.watchtimeTrackingUrl, '');
});

test('YouTubeEngine.interactFeedback and reportPlaybackStats enforce auth, safe host and query params', () => {
  const out = runWithYoutubeiMock(`
    import os from 'node:os';
    import fs from 'node:fs';
    import path from 'node:path';
    import { YouTubeEngine } from './src/youtubeEngine.mjs';

    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'qtube-eng-fb-'));
    try {
      const eng = new YouTubeEngine(dir);
      const unauthFb = await eng.interactFeedback({ feedbackToken: 'TOKEN_1234567890' });
      const unauthWt = await eng.reportPlaybackStats({ videoId: 'dQw4w9WgXcQ', kind: 'watchtime', cmt: 15, st: 0, et: 15, duration: 120 });

      eng.signedIn = true;
      eng.cookieHeader = 'SAPISID=abc; SID=xyz';
      const posted = [];
      eng._postInnerTubeWeb = async (endpoint, body) => {
        posted.push({ endpoint, body });
        return { feedbackResponses: [{ isProcessed: true }] };
      };
      const authFb = await eng.interactFeedback({ feedbackToken: 'TOKEN_1234567890' });

      const fetched = [];
      globalThis.fetch = async (url, init) => {
        fetched.push({ url: String(url), method: init?.method, cookie: init?.headers?.Cookie || '' });
        return { status: 204, body: { cancel: async () => {} } };
      };
      const pbRes = await eng.reportPlaybackStats({
        videoId: 'dQw4w9WgXcQ',
        trackingUrl: 'https://evil.example.com/steal',
        kind: 'playback',
        cpn: 'AbCdEf1234567890',
        st: 0,
        et: 4,
        cmt: 4,
        duration: 120,
        state: 'playing',
        hl: 'zh-CN',
        gl: 'KR'
      });
      const wtRes = await eng.reportPlaybackStats({
        videoId: 'dQw4w9WgXcQ',
        trackingUrl: 'https://s.youtube.com/api/stats/watchtime?ns=yt&docid=dQw4w9WgXcQ&el=detailpage',
        kind: 'watchtime',
        cpn: 'AbCdEf1234567890',
        st: 4,
        et: 30,
        cmt: 30,
        duration: 120,
        state: 'paused',
        final: true,
        hl: 'zh-CN',
        gl: 'KR'
      });

      console.log(JSON.stringify({ unauthFb, unauthWt, authFb, posted, pbRes, wtRes, fetched }));
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  `);

  const res = JSON.parse(out);
  assert.equal(res.unauthFb.ok, false);
  assert.equal(res.unauthFb.code, 'SIGN_IN_REQUIRED');
  assert.equal(res.unauthWt.ok, false);
  assert.equal(res.unauthWt.skipped, true);

  assert.equal(res.authFb.ok, true);
  assert.equal(res.posted.length, 1);
  assert.equal(res.posted[0].endpoint, 'feedback');
  assert.deepEqual(res.posted[0].body.feedbackTokens, ['TOKEN_1234567890']);

  assert.equal(res.pbRes.ok, true);
  assert.equal(res.wtRes.ok, true);
  assert.equal(res.fetched.length, 2);
  // Unsafe host must fall back to https://s.youtube.com/api/stats/playback
  assert.ok(res.fetched[0].url.startsWith('https://s.youtube.com/api/stats/playback?'));
  assert.ok(res.fetched[0].url.includes('docid=dQw4w9WgXcQ'));
  assert.ok(res.fetched[0].url.includes('cpn=AbCdEf1234567890'));
  assert.ok(res.fetched[0].url.includes('cr=KR'));
  assert.equal(res.fetched[0].cookie, 'SAPISID=abc; SID=xyz');

  assert.ok(res.fetched[1].url.startsWith('https://s.youtube.com/api/stats/watchtime?'));
  assert.ok(res.fetched[1].url.includes('st=4.000'));
  assert.ok(res.fetched[1].url.includes('et=30.000'));
  assert.ok(res.fetched[1].url.includes('state=paused'));
  assert.ok(res.fetched[1].url.includes('final=1'));
});

test('YouTubeEngine.getHomeFeed extracts feedback tokens and demotes recently shown cards on refresh', () => {
  const out = runWithYoutubeiMock(`
    import os from 'node:os';
    import fs from 'node:fs';
    import path from 'node:path';
    import { YouTubeEngine } from './src/youtubeEngine.mjs';

    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'qtube-eng-home-'));
    try {
      const eng = new YouTubeEngine(dir);
      const makeItem = (id, title) => ({
        type: 'Video',
        id,
        title: { text: title },
        author: { name: 'Creator ' + id },
        thumbnails: [{ url: 'https://i.ytimg.com/vi/' + id + '/hqdefault.jpg', width: 480, height: 360 }],
        menu: {
          items: [
            {
              text: { text: 'Not interested' },
              endpoint: { payload: { feedbackToken: 'FB_NOT_INT_' + id } }
            },
            {
              text: { text: "Don't recommend channel" },
              endpoint: { payload: { feedbackToken: 'FB_NO_CHAN_' + id } }
            }
          ]
        }
      });

      const batch1 = [
        makeItem('AAAAAAAAAAA', 'Old One'),
        makeItem('BBBBBBBBBBB', 'Old Two'),
        makeItem('CCCCCCCCCCC', 'Old Three')
      ];
      const batch2 = [
        makeItem('AAAAAAAAAAA', 'Old One'),
        makeItem('BBBBBBBBBBB', 'Old Two'),
        makeItem('DDDDDDDDDDD', 'Fresh Four'),
        makeItem('EEEEEEEEEEE', 'Fresh Five')
      ];
      let callCount = 0;
      eng._getClient = async () => ({
        getHomeFeed: async () => {
          callCount++;
          const videos = callCount === 1 ? batch1 : batch2;
          return {
            videos,
            filters: ['All', 'Music'],
            has_continuation: false
          };
        }
      });

      const first = await eng.getHomeFeed({ hl: 'en', gl: 'US', refresh: false, more: false });
      const second = await eng.getHomeFeed({ hl: 'en', gl: 'US', refresh: true, more: false });
      console.log(JSON.stringify({ first, second }));
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  `);

  const res = JSON.parse(out);
  assert.equal(res.first.cards.length, 3);
  assert.equal(res.first.cards[0].feedbackToken, 'FB_NOT_INT_AAAAAAAAAAA');
  assert.equal(res.first.cards[0].dontRecommendToken, 'FB_NO_CHAN_AAAAAAAAAAA');

  // On refresh, fresh videos D and E must rank ahead of previously shown A and B
  const ids = res.second.cards.map(c => c.id);
  assert.deepEqual(ids.slice(0, 2), ['DDDDDDDDDDD', 'EEEEEEEEEEE']);
});

test('YouTubeEngine.getShortsFeed uses reel_watch_sequence + oEmbed and never falls back to spam search', () => {
  const out = runWithYoutubeiMock(`
    import os from 'node:os';
    import fs from 'node:fs';
    import path from 'node:path';
    import { YouTubeEngine } from './src/youtubeEngine.mjs';

    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'qtube-eng-shorts-'));
    try {
      const eng = new YouTubeEngine(dir);
      let searchCalled = false;
      const reelCalls = [];
      const oembedCalls = [];

      eng._getClient = async () => ({
        getHomeFeed: async () => ({
          contents: [
            {
              type: 'ShortsLockupView',
              on_tap_endpoint: {
                payload: {
                  videoId: 'S1111111111',
                  params: 'SEED_PARAMS_USER_1'
                }
              },
              overlay_metadata: { primary_text: { text: 'My Subscribed Short 1' }, secondary_text: { text: '10K views' } },
              thumbnail: [{ url: 'https://i.ytimg.com/vi/S1111111111/frame0.jpg', width: 1080, height: 1920 }]
            }
          ],
          has_continuation: false
        }),
        getSubscriptionsFeed: async () => ({ contents: [] }),
        search: async () => {
          searchCalled = true;
          return { videos: [] };
        }
      });

      eng._postInnerTubeWeb = async (endpoint, body) => {
        reelCalls.push({ endpoint, body });
        if (endpoint === 'reel/reel_watch_sequence' && body.sequenceParams) {
          return {
            entries: [
              {
                command: {
                  reelWatchEndpoint: {
                    videoId: 'R2222222222',
                    params: 'SEED_NEXT',
                    thumbnail: { thumbnails: [{ url: 'https://i.ytimg.com/vi/R2222222222/frame0.jpg', width: 1080, height: 1920 }] }
                  }
                }
              }
            ],
            continuationEndpoint: { continuationCommand: { token: 'REEL_CONT_1' } }
          };
        }
        if (endpoint === 'reel/reel_watch_sequence' && body.continuation === 'REEL_CONT_1') {
          return {
            entries: [
              { command: { reelWatchEndpoint: { videoId: 'R3333333333' } } },
              { command: { reelWatchEndpoint: { videoId: 'R4444444444' } } }
            ],
            continuationEndpoint: { continuationCommand: { token: 'REEL_CONT_2' } }
          };
        }
        if (endpoint === 'reel/reel_watch_sequence' && body.continuation === 'REEL_CONT_2') {
          return {
            entries: [
              { command: { reelWatchEndpoint: { videoId: 'R5555555555' } } }
            ],
            continuationEndpoint: { continuationCommand: { token: 'REEL_CONT_3' } }
          };
        }
        if (endpoint === 'reel/reel_watch_sequence' && body.continuation === 'REEL_CONT_3') {
          return {
            entries: [
              { command: { reelWatchEndpoint: { videoId: 'R6666666666' } } }
            ],
            continuationEndpoint: { continuationCommand: { token: 'REEL_CONT_4' } }
          };
        }
        if (endpoint === 'reel/reel_watch_sequence' && body.continuation === 'REEL_CONT_4') {
          return {
            entries: [
              { command: { reelWatchEndpoint: { videoId: 'R7777777777' } } }
            ],
            continuationEndpoint: { continuationCommand: { token: 'REEL_CONT_5' } }
          };
        }
        return { entries: [] };
      };

      globalThis.fetch = async (url) => {
        const s = String(url);
        if (s.includes('/oembed?')) {
          oembedCalls.push(s);
          const m = s.match(/shorts%2F([A-Za-z0-9_-]{11})|shorts\\/([A-Za-z0-9_-]{11})/);
          const vid = (m && (m[1] || m[2])) || 'unknown';
          return {
            ok: true,
            json: async () => ({ title: 'Hydrated ' + vid, author_name: 'Channel ' + vid })
          };
        }
        return { ok: false, status: 404 };
      };

      const page1 = await eng.getShortsFeed({ hl: 'zh-CN', gl: 'US', refresh: false, more: false });
      const page2 = await eng.getShortsFeed({ hl: 'zh-CN', gl: 'US', refresh: false, more: true });
      console.log(JSON.stringify({ searchCalled, reelCalls, oembedCount: oembedCalls.length, page1, page2 }));
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  `);

  const res = JSON.parse(out);
  assert.equal(res.searchCalled, false, 'getShortsFeed must never call yt.search()');
  assert.ok(res.reelCalls.some(c => c.endpoint === 'reel/reel_watch_sequence' && c.body.sequenceParams === 'SEED_PARAMS_USER_1'));
  assert.ok(res.reelCalls.some(c => c.endpoint === 'reel/reel_watch_sequence' && c.body.continuation === 'REEL_CONT_1'));
  assert.ok(res.oembedCount >= 3, 'reel sequence items should hydrate titles via oEmbed');

  const p1Ids = res.page1.cards.map(c => c.id);
  assert.ok(p1Ids.includes('S1111111111'));
  assert.ok(p1Ids.includes('R2222222222'));
  assert.ok(p1Ids.includes('R3333333333'));
  assert.equal(res.page1.cards.find(c => c.id === 'R2222222222')?.title, 'Hydrated R2222222222');
  assert.equal(res.page1.cards.find(c => c.id === 'R2222222222')?.author, 'Channel R2222222222');
  assert.equal(res.page1.hasMore, true);
  assert.ok(res.page2.cards.length >= 0);
});

test('Static invariants: spam Shorts search removed & Home/Watch/Card/i18n features wired end-to-end', () => {
  const ytEngine = readRepo('bridge/src/youtubeEngine.mjs');
  const localClient = readRepo('entry/src/main/ets/player/LocalInnerTubeClient.ets');
  const server = readRepo('bridge/src/server.mjs');
  const progress = readRepo('entry/src/main/ets/player/PlaybackProgress.ets');
  const card = readRepo('entry/src/main/ets/components/VideoCard.ets');
  const watch = readRepo('entry/src/main/ets/pages/Watch.ets');
  const index = readRepo('entry/src/main/ets/pages/Index.ets');
  const browse = readRepo('entry/src/main/ets/pages/NativeBrowsePage.ets');

  // Spam search fallback must be completely gone from both cloud bridge and local engine
  for (const forbidden of ['SHORTS_QUERIES', 'SHORTS_FALLBACK_QUERIES', 'viral shorts', 'funny shorts', 'trending shorts']) {
    assert.equal(ytEngine.includes(forbidden), false, `youtubeEngine.mjs should not contain ${forbidden}`);
    assert.equal(localClient.includes(forbidden), false, `LocalInnerTubeClient.ets should not contain ${forbidden}`);
  }
  assert.ok(localClient.includes('reel/reel_watch_sequence'));
  assert.ok(localClient.includes('hydrateShortsOembed'));
  assert.ok(localClient.includes('interactFeedback'));
  assert.ok(localClient.includes('reportPlaybackStats'));

  // Bridge endpoints
  assert.ok(server.includes("'/api/v1/interact/feedback'"));
  assert.ok(server.includes("'/api/v1/interact/watchtime'"));

  // Local SQLite hidden/muted + progress map
  assert.ok(progress.includes('hidden_videos'));
  assert.ok(progress.includes('muted_channels'));
  assert.ok(progress.includes('async hideVideo('));
  assert.ok(progress.includes('async muteChannel('));
  assert.ok(progress.includes('async readHiddenState('));
  assert.ok(progress.includes('async readProgressMap('));

  // VideoCard progress bar, watched badge, long-press context menu
  assert.ok(card.includes('#FF0033'));
  assert.ok(card.includes("tr('已看', this.locale)"));
  assert.ok(card.includes("tr('不感兴趣 / 隐藏', this.locale)"));
  assert.ok(card.includes("tr('不再推荐此频道', this.locale)"));
  assert.ok(card.includes('bindContextMenu'));

  // Watch.ets watchtime heartbeat
  assert.ok(watch.includes('SYNC_YT_HISTORY_KEY'));
  assert.ok(watch.includes('reportYtPlaybackProgress'));
  assert.ok(watch.includes('RemoteBridgeClient.reportPlaybackStats'));

  // Index.ets dedup, backfill, settings toggles, dismiss/mute
  assert.ok(index.includes('HOME_HIDE_WATCHED_KEY'));
  assert.ok(index.includes('SYNC_YT_HISTORY_KEY'));
  assert.ok(index.includes('dismissVideoCard'));
  assert.ok(index.includes('muteVideoChannel'));
  assert.ok(index.includes('recentHomeShownIds'));
  assert.ok(index.includes('refreshVisibleCardProgress'));

  // NativeBrowsePage progress bar wiring
  assert.ok(browse.includes('refreshBrowseCardProgress'));
  assert.ok(browse.includes('watchProgress:'));

  // All 13 UI locale JSON files must contain the 9 new keys
  const requiredKeys = [
    '首页隐藏已看视频',
    '刷新首页时自动过滤已看与近期刷过的视频，并自动补拉新内容。',
    '同步 YouTube 观看历史',
    '登录态播放时向 YouTube 上报观看进度，帮助推荐算法持续更新。',
    '已看',
    '不感兴趣 / 隐藏',
    '不再推荐此频道',
    '已隐藏该视频',
    '已减少推荐该频道',
    '分类',
    '仅视频',
    '历史',
    '稍后',
    '赞过',
    '赞过的视频'
  ];
  const localeDir = path.join(REPO_ROOT, 'entry/src/main/resources/rawfile/ui-locales');
  const localeFiles = fs.readdirSync(localeDir).filter(f => f.endsWith('.json')).sort();
  assert.equal(localeFiles.length, 15, `expected 15 locale files, found ${localeFiles.length}`);
  for (const file of localeFiles) {
    const parsed = JSON.parse(fs.readFileSync(path.join(localeDir, file), 'utf8'));
    for (const key of requiredKeys) {
      assert.equal(typeof parsed[key], 'string', `${file} missing key: ${key}`);
      assert.ok(parsed[key].trim().length > 0, `${file} has empty translation for: ${key}`);
    }
  }

  // Tiktoq-style floating transparent Navigation().title(...) header + top-left button groups (Home/Shorts/Subscriptions; Mine omits duplicate header; car/big-screen toggle removed)
  assert.ok(index.includes('this.shortsHeaderPillGroup()'));
  assert.ok(index.includes('this.subscriptionsHeaderPillGroup()'));
  assert.equal(index.includes('mineHeaderPillGroup'), false, 'Mine page must not duplicate quick-action buttons in top header');
  assert.equal(index.includes('toggleBigScreenLandscape'), false, 'Big-screen/car mode toggle button must be removed from UI');
  assert.ok(index.includes('if (this.activeTab !== 3)'));
  assert.ok(index.includes('Flex({ wrap: FlexWrap.Wrap'));
  assert.ok(index.includes("popupColor: $r('app.color.settings_group_surface')"));
  assert.ok(index.includes('.title({ builder: this.header, height: this.headerBarHeight() }, { backgroundColor: Color.Transparent })'));
  const homePillStart = index.indexOf('homeCategoryPillGroup()');
  const headerEnd = index.indexOf('private openBrowse(', homePillStart);
  assert.ok(homePillStart > 0 && headerEnd > homePillStart);
  const headerBlock = index.slice(homePillStart, headerEnd);
  assert.equal(headerBlock.includes('.backgroundColor(this.accent)'), false, 'top header button groups must not use solid accent fill backgrounds');
  assert.equal(headerBlock.includes('this.selectedChip === label ? this.accent : Color.Transparent'), false, 'selected top chips must stay transparent with accent text');
  assert.ok(browse.includes('@Prop topPadding: number = 13;'));
});
