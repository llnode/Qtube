import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';

const __dirname = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(__dirname, '..', '..');

function read(relPath) {
  return readFileSync(join(ROOT, relPath), 'utf8');
}

function extractEmbedCleanScript() {
  const src = read('entry/src/main/ets/player/PictureInPicture.ets');
  const match = src.match(/export const EMBED_CLEAN_UI_SCRIPT = `([\s\S]*?)`;/);
  assert.ok(match, 'EMBED_CLEAN_UI_SCRIPT must be exported from PictureInPicture.ets');
  return match[1];
}

test('BUG-000412: EMBED_CLEAN_UI_SCRIPT hides embed popups/overlays without touching playback or skip controls', () => {
  const script = extractEmbedCleanScript();
  const watch = read('entry/src/main/ets/pages/Watch.ets');

  // Watch injects EMBED_CLEAN_UI_SCRIPT alongside PIP_FRAME_SCRIPT for all PIP_ORIGINS
  assert.ok(watch.includes('import { EMBED_CLEAN_UI_SCRIPT, PIP_FRAME_SCRIPT, PIP_ORIGINS }'));
  assert.ok(watch.includes('{ script: EMBED_CLEAN_UI_SCRIPT, scriptRules: PIP_ORIGINS }'));
  // Preserves v1.2.52 top-right iframe button passthrough
  assert.ok(watch.includes('videoBackButtonOnly'));
  assert.ok(watch.includes('officialControlsPillOnly'));

  // Run script inside fake DOM for top-level /embed/ (usingDirectPlayer, no origin param, window.parent === window)
  const appended = [];
  const makeContext = (pathname, headReady) => {
    const elementsById = new Map();
    const listeners = new Map();
    let clearedCount = 0;
    const head = {
      appendChild(node) {
        appended.push(node);
        if (node.id) elementsById.set(node.id, node);
      }
    };
    const doc = {
      head: headReady ? head : null,
      documentElement: headReady ? head : null,
      getElementById(id) { return elementsById.get(id) ?? null; },
      createElement(tag) { return { tagName: tag.toUpperCase(), id: '', textContent: '' }; },
      addEventListener(type, fn) { listeners.set(type, fn); }
    };
    const win = {
      parent: null,
      location: { pathname, search: '' },
      document: doc,
      setInterval: (fn) => ({ fn }),
      clearInterval: () => { clearedCount++; }
    };
    win.parent = win;
    return {
      context: vm.createContext({
        window: win,
        location: win.location,
        document: doc,
        setInterval: win.setInterval,
        clearInterval: win.clearInterval
      }),
      elementsById,
      listeners,
      setHead() { doc.head = head; doc.documentElement = head; },
      getClearedCount() { return clearedCount; }
    };
  };

  // 1. /watch page must be completely untouched
  const watchRun = makeContext('/watch', true);
  vm.runInContext(script, watchRun.context);
  assert.equal(watchRun.elementsById.size, 0);

  // 2. Top-level /embed/ injects style immediately and idempotently
  const embedRun = makeContext('/embed/dQw4w9WgXcQ', true);
  vm.runInContext(script, embedRun.context);
  vm.runInContext(script, embedRun.context);
  assert.equal(appended.length, 1);
  const css = appended[0].textContent;
  for (const required of [
    '.ytp-pause-overlay',
    '.ytp-pause-overlay-container',
    '.ytp-scroll-min',
    '.ytp-fullscreen-grid',
    '.ytp-endscreen-content',
    '.html5-endscreen',
    '.ytp-ce-element',
    '.ytp-cards-teaser',
    '.ytp-watermark',
    '.ytp-ad-overlay-container',
    '.ytp-ad-image-overlay',
    '.ytp-ad-text-overlay',
    'ytm-companion-ad-renderer'
  ]) {
    assert.ok(css.includes(required), `Missing required cleanup selector: ${required}`);
  }
  for (const forbidden of [
    '.ytp-play-button',
    '.ytp-chrome-top',
    '.ytp-chrome-bottom',
    '.ytp-right-controls',
    '.ytp-volume-area',
    '.ytp-subtitles-button',
    '.ytp-settings-button',
    '.ytp-fullscreen-button',
    '.ytp-caption-window-container',
    '.ytp-ad-skip-button',
    '.ytp-skip-ad-button',
    '.ytp-progress-bar'
  ]) {
    assert.ok(!css.includes(forbidden), `Must never hide essential control selector: ${forbidden}`);
  }

  // 3. Delayed DOMContentLoaded attaches style and clears interval
  const delayedRun = makeContext('/embed/dQw4w9WgXcQ', false);
  vm.runInContext(script, delayedRun.context);
  assert.equal(delayedRun.elementsById.size, 0);
  delayedRun.setHead();
  delayedRun.listeners.get('DOMContentLoaded')();
  assert.ok(delayedRun.elementsById.has('qtube-embed-clean-style'));
  assert.ok(delayedRun.getClearedCount() >= 1);
});

test('BUG-000440: Home Grid uses spanning Row 0 spacer with constant top:0 padding and floating loading/notice overlays', () => {
  const index = read('entry/src/main/ets/pages/Index.ets');

  assert.ok(index.includes('private readonly homeGridOptions: GridLayoutOptions = { regularSize: [1, 1], irregularIndexes: [0] };'));
  assert.ok(index.includes('private homeTopSpacerHeight(): number {'));
  assert.ok(index.includes('return Math.max(1, this.topSafeInset() + this.headerBarHeight() + 6 - 19);'));
  assert.ok(index.includes('Grid(this.homeScroller, this.homeGridOptions)'));
  assert.ok(index.includes('.height(this.homeTopSpacerHeight())'));
  assert.ok(index.includes("top: 0,\n                left: HOME_GRID_INSET,"));
  assert.ok(!index.includes("top: ((this.homeNotice && this.homeCards.length > 0) || (this.homeLoading"));
  // Ensures status blur, header Liquid Glass, TV first card, and RTL remain intact
  assert.ok(index.includes('.linearGradientBlur(this.statusBlurRadius(), this.statusBlurOptions())'));
  assert.ok(index.includes('firstTvCard: TELEVISION && index === 0'));
  assert.ok(index.includes('.direction(isRtlLocale(this.uiLocale) ? Direction.Rtl : Direction.Ltr)'));
  assert.ok(index.includes('hitTestBehavior(HitTestMode.Transparent)'));
  assert.ok(!/deepseek/i.test(index));
});
