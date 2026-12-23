import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import vm from 'node:vm';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { stripTypeScriptTypes } from 'node:module';

import { WEB_CLIENT_VERSION, WEB_UA, buildFullSapisidAuth } from '../src/fastTvSolver.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const BRIDGE_DIR = path.resolve(__dirname, '..');
const ROOT = path.resolve(BRIDGE_DIR, '..');

function runWithYoutubeiMock(scriptBody) {
  const mockDir = fs.mkdtempSync(path.join(os.tmpdir(), 'qtube-bugfix-mock-'));
  const hookPath = path.join(mockDir, 'mock-youtubei.mjs');
  fs.writeFileSync(
    hookPath,
    `import { registerHooks } from 'node:module';
const mockSrc = 'export class Innertube { static async create() { throw new Error("Innertube.create must not be called by interactRating"); } } export const Log = { Level: { NONE: 0 }, setLevel() {} };';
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
    const out = execFileSync(process.execPath, [`--import=${hookPath}`, '--input-type=module', '-e', scriptBody], {
      cwd: BRIDGE_DIR,
      encoding: 'utf8',
      timeout: 15_000,
    });
    return out.trim();
  } finally {
    fs.rmSync(mockDir, { recursive: true, force: true });
  }
}

test('BUG-000135: private cloud interactRating sends WEB InnerTube request with object target, Origin/X-Origin/Referer, and full SAPISID hashes', () => {
  const script = `
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { YouTubeEngine } from './src/youtubeEngine.mjs';
import { WEB_CLIENT_VERSION, WEB_UA } from './src/fastTvSolver.mjs';

const dataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'qtube-eng-rating-'));
const calls = [];
let mockResponse = () => new Response(JSON.stringify({ ok: true }), { status: 200 });
globalThis.fetch = async (url, init) => {
  calls.push({ url: String(url), method: init?.method, headers: init?.headers, body: JSON.parse(String(init?.body || '{}')) });
  return mockResponse(url, init);
};

try {
  const engine = new YouTubeEngine(dataDir);
  engine.shutdown();

  // Signed-out guard
  await assert.rejects(() => engine.interactRating({ videoId: 'dQw4w9WgXcQ', action: 'like' }), /SIGN_IN_REQUIRED/);

  // Full cookies: SAPISID + __Secure-1PAPISID + __Secure-3PAPISID
  const fullCookie = 'SAPISID=sap1; __Secure-1PAPISID=p1val; __Secure-3PAPISID=p3val; SID=sidval';
  engine.syncSession(fullCookie);
  calls.length = 0;

  const rLike = await engine.interactRating({ videoId: 'dQw4w9WgXcQ', action: 'like' });
  assert.deepEqual(rLike, { ok: true, videoId: 'dQw4w9WgXcQ', action: 'like', liked: true, disliked: false });

  const rDislike = await engine.interactRating({ videoId: 'dQw4w9WgXcQ', action: 'dislike' });
  assert.deepEqual(rDislike, { ok: true, videoId: 'dQw4w9WgXcQ', action: 'dislike', liked: false, disliked: true });

  const rRemove = await engine.interactRating({ videoId: 'dQw4w9WgXcQ', action: 'remove' });
  assert.deepEqual(rRemove, { ok: true, videoId: 'dQw4w9WgXcQ', action: 'remove', liked: false, disliked: false });

  const likeCalls = calls.filter(c => c.url.includes('/youtubei/v1/like/'));
  assert.equal(likeCalls[0].url, 'https://www.youtube.com/youtubei/v1/like/like?prettyPrint=false');
  assert.equal(likeCalls[1].url, 'https://www.youtube.com/youtubei/v1/like/dislike?prettyPrint=false');
  assert.equal(likeCalls[2].url, 'https://www.youtube.com/youtubei/v1/like/removelike?prettyPrint=false');

  for (const c of likeCalls.slice(0, 3)) {
    assert.equal(c.method, 'POST');
    assert.deepEqual(c.body.target, { videoId: 'dQw4w9WgXcQ' });
    assert.equal(c.body.context.client.clientName, 'WEB');
    assert.equal(c.body.context.client.clientVersion, WEB_CLIENT_VERSION);
    assert.equal(c.headers['Origin'], 'https://www.youtube.com');
    assert.equal(c.headers['X-Origin'], 'https://www.youtube.com');
    assert.equal(c.headers['Referer'], 'https://www.youtube.com/');
    assert.equal(c.headers['User-Agent'], WEB_UA);
    assert.equal(c.headers['X-YouTube-Client-Name'], '1');
    assert.equal(c.headers['X-YouTube-Client-Version'], WEB_CLIENT_VERSION);
    assert.equal(c.headers['X-Goog-AuthUser'], '0');
    assert.equal(c.headers['Cookie'], fullCookie);
    assert.match(c.headers['Authorization'], /SAPISIDHASH \\d+_[0-9a-f]{40}/);
    assert.match(c.headers['Authorization'], /SAPISID1PHASH \\d+_[0-9a-f]{40}/);
    assert.match(c.headers['Authorization'], /SAPISID3PHASH \\d+_[0-9a-f]{40}/);
  }

  // Cookie with only __Secure-3PAPISID (no SAPISID) must still send SAPISIDHASH + SAPISID3PHASH
  engine.syncSession('__Secure-3PAPISID=only3p; SID=sidval');
  calls.length = 0;
  await engine.interactRating({ videoId: 'dQw4w9WgXcQ', action: 'like' });
  const only3pCalls = calls.filter(c => c.url.includes('/youtubei/v1/like/'));
  assert.match(only3pCalls[0].headers['Authorization'], /SAPISIDHASH \\d+_[0-9a-f]{40}/);
  assert.match(only3pCalls[0].headers['Authorization'], /SAPISID3PHASH \\d+_[0-9a-f]{40}/);

  // HTTP 401 -> SIGN_IN_REQUIRED
  mockResponse = () => new Response('unauthorized', { status: 401 });
  await assert.rejects(() => engine.interactRating({ videoId: 'dQw4w9WgXcQ', action: 'like' }), /SIGN_IN_REQUIRED/);

  // Non-401 with UNAUTHENTICATED status -> SIGN_IN_REQUIRED
  mockResponse = () => new Response(JSON.stringify({ error: { status: 'UNAUTHENTICATED' } }), { status: 403 });
  await assert.rejects(() => engine.interactRating({ videoId: 'dQw4w9WgXcQ', action: 'like' }), /SIGN_IN_REQUIRED/);

  // Comment avatar normalization & fallback in _extractCommentsFromNextResponse
  const parsed = engine._extractCommentsFromNextResponse('dQw4w9WgXcQ', {
    frameworkUpdates: {
      entityBatchUpdate: {
        mutations: [
          {
            payload: {
              commentEntityPayload: {
                key: 'k1',
                properties: { commentId: 'c1', content: { content: 'hi' }, publishedTime: '1d' },
                author: { displayName: '@protoRel', avatarThumbnailUrl: '//yt3.ggpht.com/proto=s88' }
              }
            }
          },
          {
            payload: {
              commentEntityPayload: {
                key: 'k2',
                properties: { commentId: 'c2', content: { content: 'yo' }, publishedTime: '2d' },
                author: {
                  displayName: '@sourcesFallback',
                  avatar: { sources: [{ url: '//yt3.ggpht.com/small=s32', width: 32 }, { url: '//yt3.ggpht.com/big=s88', width: 88 }] }
                }
              }
            }
          }
        ]
      }
    },
    onResponseReceivedEndpoints: [
      {
        appendContinuationItemsAction: {
          continuationItems: [
            { commentThreadRenderer: { commentViewModel: { commentViewModel: { commentKey: 'k1', commentId: 'c1' } } } },
            { commentThreadRenderer: { commentViewModel: { commentViewModel: { commentKey: 'k2', commentId: 'c2' } } } }
          ]
        }
      }
    ]
  });
  assert.equal(parsed.comments.length, 2);
  assert.equal(parsed.comments[0].avatar, 'https://yt3.ggpht.com/proto=s88');
  assert.equal(parsed.comments[1].avatar, 'https://yt3.ggpht.com/big=s88');
  console.log('OK');
} finally {
  fs.rmSync(dataDir, { recursive: true, force: true });
}
`;
  assert.equal(runWithYoutubeiMock(script), 'OK');
  assert.match(buildFullSapisidAuth('SAPISID=a; __Secure-1PAPISID=b; __Secure-3PAPISID=c'), /SAPISIDHASH.*SAPISID1PHASH.*SAPISID3PHASH/);
  assert.equal(WEB_CLIENT_VERSION, '2.20260708.00.00');
  assert.ok(WEB_UA.includes('Chrome/'));
});

test('BUG-000150: WatchDetails readWatchComments extracts offscreen, data-src, protocol-relative, and payload avatars', async () => {
  const srcPath = path.join(ROOT, 'entry/src/main/ets/player/WatchDetails.ets');
  const rawTs = fs.readFileSync(srcPath, 'utf8');
  const messageRunsTs = fs.readFileSync(path.join(ROOT, 'entry/src/main/ets/player/MessageRuns.ets'), 'utf8');
  const msgRunsMatch = messageRunsTs.match(/export const MESSAGE_RUNS_SCRIPT(?::\s*string)?\s*=\s*`([\s\S]*?)`;/);
  const stubbedTs = rawTs
    .replace(/^import[^\n]*;\n/gm, '')
    .replace('export interface RelatedVideo', 'export const MESSAGE_RUNS_SCRIPT = `' + (msgRunsMatch ? msgRunsMatch[1] : 'const messageRuns = () => [];') + '`;\nexport interface RelatedVideo');
  const jsCode = stripTypeScriptTypes(stubbedTs, { mode: 'strip' });
  const tmpFile = path.join(os.tmpdir(), `qtube-watch-details-${process.pid}-${Date.now()}.mjs`);
  fs.writeFileSync(tmpFile, jsCode, 'utf8');
  let watchDetailsMod;
  try {
    watchDetailsMod = await import(`file://${tmpFile}`);
  } finally {
    try { fs.unlinkSync(tmpFile); } catch (_) {}
  }

  const makeRow = ({ id, author, text, img = null, data = undefined, polymerController = undefined, avatarShape = null }) => {
    const row = {
      data: { commentId: id, ...(data || {}) },
      polymerController,
      querySelector(sel) {
        if (sel === '#content-text') return { innerText: text, childNodes: [], querySelectorAll: () => [] };
        if (sel === '#author-text') return { innerText: author };
        if (sel === '#published-time-text') return { innerText: '5天前' };
        if (sel === '#vote-count-middle') return { innerText: '' };
        if (sel === '#like-button button' || sel === '#dislike-button button') return null;
        if (sel === '#author-thumbnail yt-img-shadow, #author-avatar yt-img-shadow') return null;
        if (sel === 'yt-avatar-shape') return avatarShape;
        return null;
      },
      querySelectorAll(sel) {
        if (sel.includes('img')) return img ? [img] : [];
        return [];
      },
    };
    return {
      querySelector(sel) {
        if (sel.includes('ytd-comment-view-model')) return row;
        if (sel.includes('ytd-comment-replies-renderer')) return null;
        return null;
      },
    };
  };

  const threads = [
    // Lazy-loaded image with empty src but protocol-relative data-src
    makeRow({
      id: 'c1', author: '@fattom-zo6sh', text: '受教了',
      img: {
        currentSrc: '', src: '',
        getAttribute: (name) => name === 'data-src' ? '//yt3.ggpht.com/lazy=s88' : null,
      },
    }),
    // Offscreen ytd-comment-view-model whose img is completely blank, avatar lives in polymerController.commentEntityPayload
    makeRow({
      id: 'c2', author: '@Bert-l7p', text: '辽宁什么地方的',
      img: { currentSrc: '', src: '', getAttribute: () => null },
      polymerController: { commentEntityPayload: { author: { avatarThumbnailUrl: '//lh4.googleusercontent.com/pc=s88' } } },
    }),
    // Legacy ytd-comment-renderer with data.authorThumbnail.thumbnails
    makeRow({
      id: 'c3', author: '@tbbb1', text: '喝汤是不可避免的',
      data: { authorThumbnail: { thumbnails: [{ url: 'https://yt3.ggpht.com/t48=s48', width: 48 }, { url: 'https://yt3.ggpht.com/t88=s88', width: 88 }] } },
    }),
    // yt-avatar-shape with image.sources
    makeRow({
      id: 'c4', author: '@wiselight8819', text: '订阅了',
      avatarShape: { data: { image: { sources: [{ url: '//yt3.googleusercontent.com/shape=s88', width: 88 }] } } },
    }),
  ];

  const commentsEl = {
    querySelector: (sel) => sel.includes('ytd-item-section-renderer') ? {
      querySelector: () => null,
      querySelectorAll: () => threads,
    } : null,
    scrollIntoView: () => {},
  };

  const script = watchDetailsMod.readWatchComments('dQw4w9WgXcQ', 20, false);
  const ctx = vm.createContext({
    location: { origin: 'https://www.youtube.com', pathname: '/watch', search: '?v=dQw4w9WgXcQ', href: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ' },
    URL,
    URLSearchParams,
    document: {
      querySelector: (sel) => sel.includes('ytd-comments#comments') ? commentsEl : null,
      querySelectorAll: () => [],
    },
    window: {},
    Set,
  });

  const parsed = watchDetailsMod.decodeWatchComments(vm.runInContext(script, ctx));
  assert.equal(parsed.comments.length, 4);
  assert.equal(parsed.comments[0].avatar, 'https://yt3.ggpht.com/lazy=s88');
  assert.equal(parsed.comments[1].avatar, 'https://lh4.googleusercontent.com/pc=s88');
  assert.equal(parsed.comments[2].avatar, 'https://yt3.ggpht.com/t88=s88');
  assert.equal(parsed.comments[3].avatar, 'https://yt3.googleusercontent.com/shape=s88');
});

test('BUG-000147 & BUG-000150: Watch.ets and LocalInnerTubeClient invariants', () => {
  const watchSrc = fs.readFileSync(path.join(ROOT, 'entry/src/main/ets/pages/Watch.ets'), 'utf8');
  const localApiSrc = fs.readFileSync(path.join(ROOT, 'entry/src/main/ets/player/LocalInnerTubeClient.ets'), 'utf8');
  const remoteSrc = fs.readFileSync(path.join(ROOT, 'entry/src/main/ets/player/RemoteBridgeClient.ets'), 'utf8');

  // BUG-000147: channel pill directly constrained & clipped inside layoutWeight(1) Row, no wrapping Stack
  const actionStart = watchSrc.indexOf('actionGroup() {');
  const actionEnd = watchSrc.indexOf('  @Builder', actionStart + 10);
  const actionBlock = watchSrc.slice(actionStart, actionEnd);
  assert.ok(actionBlock.includes(".constraintSize({ maxWidth: '100%' }).height(42).padding({ left: 7, right: 10 })"));
  assert.ok(actionBlock.includes('.clip(true)'));
  assert.ok(actionBlock.includes('.layoutWeight(1).constraintSize({ minWidth: 0 }).justifyContent(FlexAlign.Start)'));
  assert.ok(actionBlock.includes('.flexShrink(0)'));
  assert.ok(actionBlock.includes('TextOverflow.Ellipsis'));
  // Watch actionGroup keeps a single share button and removes the www / duplicate external-arrow buttons
  assert.ok(actionBlock.includes("sys.symbol.share"));
  assert.equal(actionBlock.includes("sys.symbol.website"), false);
  assert.equal(actionBlock.includes("sys.symbol.arrowshape_turn_up_right"), false);

  // BUG-000150: commentForEachKey tracks avatar updates & fallback initial strips leading @
  assert.ok(watchSrc.includes("return comment.id + '|' + comment.avatar + '|' + comment.repliesLabel"));
  assert.ok(watchSrc.includes("comment.author.replace(/^@+/, '').slice(0, 1) || '@'"));
  assert.ok(localApiSrc.includes("bestThumb(auth?.['avatar'])"));
  assert.ok(localApiSrc.includes("bestThumb(vm['avatar'])"));

  // BUG-000135: RemoteBridgeClient checks ok === false on interactRating
  assert.ok(remoteSrc.includes("if (data['ok'] === false)"));
});
