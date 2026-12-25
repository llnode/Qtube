import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = dirname(fileURLToPath(import.meta.url));
const BRIDGE_DIR = resolve(__dirname, '..');
const ROOT = resolve(BRIDGE_DIR, '..');

function runWithYoutubeiMock(scriptBody) {
  const hook = `
    import { register } from 'node:module';
    const mockCode = \`
      export class Innertube { static async create() { return {}; } }
      export const Log = { Level: { NONE: 0 }, setLevel() {} };
    \`;
    register('data:text/javascript,' + encodeURIComponent(\`
      export async function resolve(specifier, context, nextResolve) {
        if (specifier === 'youtubei.js') {
          return { url: 'data:text/javascript,' + encodeURIComponent(\${JSON.stringify(mockCode)}), shortCircuit: true };
        }
        return nextResolve(specifier, context);
      }
    \`));
  `;
  const tmpRunner = `
    ${hook}
    ${scriptBody}
  `;
  return execFileSync(process.execPath, ['--input-type=module', '-e', tmpRunner], {
    cwd: BRIDGE_DIR,
    encoding: 'utf8'
  });
}

test('BUG-000351: getShortsFeed deduplicates concurrent loads and runs reel_watch_sequence in parallel when seed is cached', () => {
  const out = runWithYoutubeiMock(`
    import os from 'node:os';
    import fs from 'node:fs';
    import path from 'node:path';
    const { YouTubeEngine } = await import('./src/youtubeEngine.mjs');

    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'qtube-351-'));
    try {
      const eng = new YouTubeEngine(dir);
      let homeCalls = 0;
      let reelStartedAt = 0;
      let homeResolvedAt = 0;
      let reelCalls = 0;

      eng.shortsSeedParams.set('reel|zh-CN|US', 'CACHED_SEED_1');
      eng._getClient = async () => ({
        getHomeFeed: async () => {
          homeCalls++;
          await new Promise(r => setTimeout(r, 120));
          homeResolvedAt = Date.now();
          return {
            contents: [
              {
                type: 'ShortsLockupView',
                on_tap_endpoint: { payload: { videoId: 'H1111111111', params: 'CACHED_SEED_1' } },
                overlay_metadata: { primary_text: { text: 'Home Short 1' } }
              }
            ],
            has_continuation: false
          };
        },
        getSubscriptionsFeed: async () => ({ contents: [] })
      });
      eng._postInnerTubeWeb = async (endpoint, body) => {
        if (endpoint === 'reel/reel_watch_sequence') {
          reelCalls++;
          if (!reelStartedAt) reelStartedAt = Date.now();
          return {
            entries: [
              { command: { reelWatchEndpoint: { videoId: 'R1111111111' } } },
              { command: { reelWatchEndpoint: { videoId: 'R2222222222' } } }
            ],
            continuationEndpoint: { continuationCommand: { token: '' } }
          };
        }
        return { entries: [] };
      };
      globalThis.fetch = async (url) => {
        const s = String(url);
        if (s.includes('/oembed?')) {
          return { ok: true, json: async () => ({ title: 'T', author_name: 'A' }) };
        }
        return { ok: false, status: 404 };
      };

      // Concurrent initial calls must share one in-flight request (singleflight)
      const [a, b] = await Promise.all([
        eng.getShortsFeed({ hl: 'zh-CN', gl: 'US', refresh: false, more: false }),
        eng.getShortsFeed({ hl: 'zh-CN', gl: 'US', refresh: false, more: false })
      ]);
      const startedBeforeHomeResolved = reelStartedAt > 0 && reelStartedAt < homeResolvedAt;

      // Cross-account cookie mutation mid-flight must NOT poison feedCache or recentShortsIds/shortsSeedParams
      eng.feedCache.clear();
      eng.recentShortsIds.clear();
      eng.shortsSeedParams.clear();
      let resolveDelayedHome;
      const homeEntered = new Promise(r => {
        eng._getClient = async () => ({
          getHomeFeed: () => new Promise(resHome => {
            resolveDelayedHome = resHome;
            r();
          }),
          getSubscriptionsFeed: async () => ({ contents: [] })
        });
      });
      const pendingRefresh = eng.getShortsFeed({ hl: 'zh-CN', gl: 'US', refresh: true, more: false });
      await homeEntered;
      eng.sessionEpoch++;
      eng.cookieHeader = 'SID=switched_account';
      resolveDelayedHome({
        contents: [
          {
            type: 'ShortsLockupView',
            on_tap_endpoint: { payload: { videoId: 'X1111111111', params: 'STALE_SEED' } },
            overlay_metadata: { primary_text: { text: 'Stale Account Short' } }
          }
        ],
        has_continuation: false
      });
      await pendingRefresh;
      const cacheAfterSwitch = eng.feedCache.has('shorts|zh-CN|US');
      const seedAfterSwitch = eng.shortsSeedParams.has('reel|zh-CN|US');
      const recentAfterSwitch = eng.recentShortsIds.has('X1111111111');

      console.log(JSON.stringify({
        homeCalls,
        reelCalls,
        startedBeforeHomeResolved,
        aIds: a.cards.map(c => c.id),
        bIds: b.cards.map(c => c.id),
        cacheAfterSwitch,
        seedAfterSwitch,
        recentAfterSwitch
      }));
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  `);

  const res = JSON.parse(out);
  assert.equal(res.homeCalls, 1, 'concurrent getShortsFeed calls must coalesce via shortsInFlight');
  assert.equal(res.startedBeforeHomeResolved, true, 'reel_watch_sequence must overlap Home fetch when seed is cached');
  assert.deepEqual(res.aIds, res.bIds);
  assert.ok(res.aIds.includes('H1111111111'));
  assert.ok(res.aIds.includes('R1111111111'));
  assert.equal(res.cacheAfterSwitch, false, 'mid-flight cookie change must not cache stale Shorts');
  assert.equal(res.seedAfterSwitch, false, 'mid-flight cookie change must not write stale seedParams');
  assert.equal(res.recentAfterSwitch, false, 'mid-flight cookie change must not write stale recentShortsIds');
});

test('BUG-000351: ShortsPreloader 1080p disk cache, swipe-back protection, race guards, client cache, and eager preload', () => {
  const preloader = readFileSync(join(ROOT, 'entry/src/main/ets/player/ShortsPreloader.ets'), 'utf8');
  assert.match(preloader, /tier:\s*'wifi',[\s\S]*?manifestWindow:\s*4,[\s\S]*?diskWindow:\s*3,[\s\S]*?warmBytes:\s*1024 \* 1024,[\s\S]*?maxDiskFileBytes:\s*12 \* 1024 \* 1024,[\s\S]*?concurrency:\s*2,[\s\S]*?diskCacheCapBytes:\s*80 \* 1024 \* 1024/);
  assert.match(preloader, /recentProtectedIds\.includes\(vidKey\)/);
  assert.match(preloader, /ShortsPreloader\.recentProtectedIds = \[\];/);
  assert.match(preloader, /if \(ShortsPreloader\.activeById\.get\(vid\) === dl\)/);
  assert.match(preloader, /destPath \+ '\.' \+ \(\+\+ShortsPreloader\.dlSeq\)\.toString\(\) \+ '\.part'/);
  assert.match(preloader, /Pass 2: if protected swipe-back entries alone exceed diskCacheCapBytes/);

  const remote = readFileSync(join(ROOT, 'entry/src/main/ets/player/RemoteBridgeClient.ets'), 'utf8');
  assert.match(remote, /private static shortsFeedCache:/);
  assert.match(remote, /private static shortsFeedInFlight:/);
  assert.match(remote, /private static shortsFeedRefreshSeq:/);
  assert.match(remote, /RemoteBridgeClient\.shortsFeedCache\.clear\(\);/);
  assert.match(remote, /RemoteBridgeClient\.shortsFeedInFlight\.clear\(\);/);

  const index = readFileSync(join(ROOT, 'entry/src/main/ets/pages/Index.ets'), 'utf8');
  assert.match(index, /if \(!more && !this\.inBackground && !this\.watchParams\?\.shorts && this\.activeTab === 1\)/);
  assert.match(index, /if \(cards\.length > 0 && !this\.inBackground && !this\.watchParams\?\.shorts && this\.activeTab === 1\)/);
});

test('BUG-000352 & BUG-000355: fast cold-EJS deferral, loading cover guards, and single sourceWeb interception', () => {
  const solver = readFileSync(join(ROOT, 'entry/src/main/ets/player/LocalStreamSolver.ets'), 'utf8');
  assert.match(solver, /const PLAYER_CONNECT_TIMEOUT_MS = 3000;/);
  assert.match(solver, /const RESOLVE_BUDGET_MS = 9500;/);
  assert.match(solver, /const SIGNED_IN_RESOLVE_BUDGET_MS = 12000;/);
  assert.match(solver, /signedIn && c\.key === 'ANDROID_VR'/);
  assert.match(solver, /fastCookieless\.concat\(warmEjs, coldEjs, tailFallback\)/);
  assert.match(solver, /Promise\.race\(\[ejsPromise, timeoutEjs\]\)/);

  const official = readFileSync(join(ROOT, 'entry/src/main/ets/player/OfficialPlayer.ets'), 'utf8');
  assert.match(official, /rel=0&amp;modestbranding=1&amp;iv_load_policy=3/);

  const watch = readFileSync(join(ROOT, 'entry/src/main/ets/pages/Watch.ets'), 'utf8');
  assert.equal((watch.match(/\.onLoadIntercept\(/g) || []).length, 1,
    'only sourceWeb may register onLoadIntercept (never detailsController)');
  const detailsIdx = watch.indexOf('controller: this.detailsController');
  assert.ok(detailsIdx > 0, 'detailsController WebView must exist');
  const detailsSlice = watch.slice(detailsIdx, detailsIdx + 4000);
  assert.equal(detailsSlice.includes('.onLoadIntercept('), false,
    'detailsController must NOT carry sourceWeb onLoadIntercept');
  assert.equal((detailsSlice.match(/\.onPageEnd\(/g) || []).length, 1,
    'detailsController must keep exactly one onPageEnd handler');
  assert.match(watch, /private isAllowedSourceMainFrameUrl\(rawUrl: string\): boolean/);
  assert.match(watch, /parseVideoId\(event\?\.url \|\| ''\) === \(this\.params\?\.id \|\| ''\)/);
  assert.match(watch, /rel=0&modestbranding=1&iv_load_policy=3/);
  assert.match(watch, /private shouldShowLoadingIndicator\(\): boolean \{\s*if \(this\.params\?\.localPath/);
  assert.match(watch, /this\.iframeEndedOrCued = sample\.state === 0 \|\| sample\.state === 5;/);
  assert.match(watch, /this\.isPaused \|\| this\.iframeEndedOrCued/);
  assert.match(watch, /this\.clearDirectPlayerLoadTimer\(\);/);
  assert.equal(watch.includes('!this.usesNativePlayback() && this.isWaitingToPlay && this.playerReady'), false,
    'must not show empty 0:00 controls over black WebView loading state');
});
