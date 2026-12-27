import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { stripTypeScriptTypes } from 'node:module';
import vm from 'node:vm';

import {
  getHeadCacheStats,
  getMemoryBudgetProfile,
  hasHeadCacheHeadroom,
  isMemoryPressureHigh,
  trimHeadCacheForPressure,
} from '../src/mediaProxy.mjs';
import { translateTextViaBing } from '../src/captions.mjs';

const __dirname = dirname(fileURLToPath(import.meta.url));
const BRIDGE_DIR = resolve(__dirname, '..');
const REPO_ROOT = resolve(BRIDGE_DIR, '..');

function loadTsModule(relPath) {
  const abs = join(REPO_ROOT, relPath);
  const tsSrc = readFileSync(abs, 'utf8');
  const jsSrc = stripTypeScriptTypes(tsSrc, { mode: 'strip' });
  const cjs = jsSrc
    .replace(/export\s+type\s+[^;]+;/g, '')
    .replace(/export\s+interface\s+[^{]+\{[\s\S]*?\n\}/g, '')
    .replace(/export\s+const\s+(\w+)/g, 'const $1')
    .replace(/export\s+function\s+(\w+)/g, 'function $1');
  const exportsList = [];
  for (const m of tsSrc.matchAll(/export\s+(?:const|function)\s+(\w+)/g)) {
    exportsList.push(m[1]);
  }
  const wrapped = `${cjs}\nmodule.exports = { ${exportsList.join(', ')} };`;
  const mod = { exports: {} };
  vm.runInNewContext(wrapped, { module: mod, exports: mod.exports, URL, URLSearchParams, encodeURIComponent, Math, Number, String, Array, Object, Boolean, RegExp, JSON });
  return mod.exports;
}

test('BUG-000386: Watch.ets keeps top-right YouTube iframe area clear in usingDirectPlayer and officialControls', () => {
  const watch = readFileSync(join(REPO_ROOT, 'entry/src/main/ets/pages/Watch.ets'), 'utf8');
  assert.ok(watch.includes('if (!this.minimized && this.usingDirectPlayer)'),
    'must render compact back-only island for usingDirectPlayer');
  assert.ok(watch.includes('videoBackButtonOnly'), 'must define videoBackButtonOnly builder');
  assert.ok(watch.includes('officialControlsPillOnly'), 'must define officialControlsPillOnly builder');
  assert.ok(watch.includes('.hitTestBehavior(HitTestMode.Transparent)'),
    'overlay wrapper row must pass through empty-area touches to iframe');
  assert.ok(!watch.includes('this.videoControlsVisible || this.officialControls || this.usingDirectPlayer'),
    'must not mount full-width opaque-hitTest Navigation over direct/official embedded player');
});

test('BUG-000369/372: qCloud VOD startup grace and server cold-resolve head warming', () => {
  const watch = readFileSync(join(REPO_ROOT, 'entry/src/main/ets/pages/Watch.ets'), 'utf8');
  assert.ok(watch.includes('(bridgeActive ? 15000 : 10000)'),
    'qCloud VOD should allow 15s cold relay startup before aborting to blocked WebView');
  const server = readFileSync(join(BRIDGE_DIR, 'src/server.mjs'), 'utf8');
  assert.ok(server.includes('!data.isLive && !data.fromCache && !isMemoryPressureHigh(0.75) && hasHeadCacheHeadroom(768 * 1024)'),
    'cold VOD /api/v1/stream/:id should trigger guarded non-blocking warmMediaHead');
});

test('BUG-000391: bridge memory-budget profile, pressure guard, and bounded cache/prefetch', () => {
  const profile = getMemoryBudgetProfile();
  assert.equal(typeof profile.lowMemMode, 'boolean');
  assert.ok(profile.maxCacheEntries <= 120, 'maxCacheEntries must stay bounded <= 120');
  assert.ok(profile.shortsWarmCount <= 4, 'shorts warm count must not flood small RAM caches');
  assert.equal(typeof isMemoryPressureHigh(0.75), 'boolean');
  assert.equal(typeof hasHeadCacheHeadroom(512 * 1024), 'boolean');
  assert.equal(typeof trimHeadCacheForPressure(0.5), 'number');
  const stats = getHeadCacheStats();
  assert.equal(typeof stats.heapUsedMb, 'number');
  assert.equal(typeof stats.heapLimitMb, 'number');
  assert.equal(typeof stats.lowMemMode, 'boolean');

  const engine = readFileSync(join(BRIDGE_DIR, 'src/youtubeEngine.mjs'), 'utf8');
  assert.ok(engine.includes('MEM_BUDGET.shortsPrefetchCount'), 'Shorts prefetch must follow MEM_BUDGET');
  assert.ok(engine.includes('MEM_BUDGET.ytDlpMaxBytes'), 'yt-dlp stdout cap must follow MEM_BUDGET');
  assert.ok(engine.includes('trimHeadCacheForPressure(0.4)'), 'sweepExpiredCaches must shed headCache under pressure');
  assert.ok(engine.includes('this.fastTvSolver.warmup(this.signedIn)'), 'warmup must receive signedIn state');

  const solver = readFileSync(join(BRIDGE_DIR, 'src/fastTvSolver.mjs'), 'utf8');
  assert.ok(solver.includes('maxOldGenerationSizeMb: budget.ejsWorkerHeapMb'), 'EJS worker heap must follow budget');
  assert.ok(solver.includes('if (signedIn || !budget.lowMemMode)'), 'low-mem cookieless mode skips eager tcl warmup');
});

test('BUG-000378: TranslationConfig pure helpers, Bing protocol, security masking, and zero DeepSeek', () => {
  const cfgMod = loadTsModule('entry/src/main/ets/player/TranslationConfig.ets');
  assert.equal(cfgMod.normalizeTranslationProvider('microsoft'), 'bing');
  assert.equal(cfgMod.normalizeTranslationProvider('openai'), 'openai_compatible');
  assert.equal(cfgMod.normalizeTranslationProvider('unknown'), 'google');

  assert.equal(cfgMod.resolveTranslationTargetCode('auto', 'zh-Hans'), 'zh-Hans');
  assert.equal(cfgMod.resolveTranslationTargetCode('auto', 'zh-TW'), 'zh-Hant');
  assert.equal(cfgMod.resolveTranslationTargetCode('auto', 'ja-JP'), 'ja');
  assert.equal(cfgMod.resolveTranslationTargetCode('ko', 'en-US'), 'ko');

  assert.equal(cfgMod.normalizeOpenAiCompletionsUrl('https://api.example.com/v1/'), 'https://api.example.com/v1/chat/completions');
  assert.equal(cfgMod.normalizeOpenAiCompletionsUrl('api.example.com/v1/chat/completions'), 'https://api.example.com/v1/chat/completions');

  assert.equal(cfgMod.validateOpenAiCompletionsUrl('https://api.openai.com/v1').ok, true);
  assert.equal(cfgMod.validateOpenAiCompletionsUrl('http://api.example.com/v1').errorCode, 'https_required');
  assert.equal(cfgMod.validateOpenAiCompletionsUrl('http://127.0.0.1:11434/v1').ok, true);
  assert.equal(cfgMod.validateOpenAiCompletionsUrl('http://localhost:1234/v1').ok, true);
  assert.equal(cfgMod.validateOpenAiCompletionsUrl('https://user:pass@api.openai.com/v1').errorCode, 'embedded_credentials');

  const payload = cfgMod.buildOpenAiTranslationPayload('Hello!', 'zh-Hans', 'gpt-4o-mini', '');
  assert.equal(payload.model, 'gpt-4o-mini');
  assert.equal(payload.messages[0].role, 'system');
  assert.equal(payload.messages[1].content, 'Hello!');
  assert.equal(cfgMod.parseOpenAiTranslationResponse(JSON.stringify({ choices: [{ message: { content: '你好！' } }] })), '你好！');

  const html = '<html>' + 'x'.repeat(300) + 'IG:"ABCDEF1234567890" data-iid="translator.5028" var params_AbusePreventionHelper = [123456,"tok_abc",3600000];</html>';
  const sess = cfgMod.parseBingTranslatorSessionHtml(html, 'https://www.bing.com/translator', 1000, 'MUID=1');
  assert.ok(sess && sess.ig === 'ABCDEF1234567890' && sess.iid === 'translator.5028' && sess.key === '123456');
  assert.equal(cfgMod.extractBingCookieHeader('MUID=1; OLD=2', { 'set-cookie': 'OLD=deleted; Path=/, NEW=val; Path=/' }), 'MUID=1; NEW=val');
  assert.ok(cfgMod.buildBingTranslateUrl(sess, 1).includes('/ttranslatev3?isVertical=1&&IG=ABCDEF1234567890&IID=translator.5028.1'));
  assert.equal(cfgMod.parseBingTranslateJson(JSON.stringify([{ translations: [{ text: '你好世界' }] }])), '你好世界');
  assert.equal(cfgMod.isBingCaptchaResponse(JSON.stringify({ ShowCaptcha: true })), true);
  assert.equal(cfgMod.isBingSessionErrorResponse(JSON.stringify({ statusCode: 205 })), true);

  assert.equal(cfgMod.maskTranslationSecret('err sk-1234567890abcdef Bearer secretTokenXYZ ?api_key=abc'), 'err sk-*** Bearer *** ?api_key=***');

  const defCfg = cfgMod.defaultTranslationConfig();
  assert.equal(cfgMod.buildTranslationCacheTag(defCfg, 'zh-Hans'), 'zh-Hans', 'default google+auto keeps legacy cache key');
  const aiCfg = { ...defCfg, provider: 'openai_compatible', aiBaseUrl: 'https://api.openai.com/v1', aiModel: 'gpt-4o-mini' };
  assert.ok(cfgMod.buildTranslationCacheTag(aiCfg, 'zh-Hans').startsWith('zh-Hans|ai|'));

  // Zero DeepSeek anywhere in new/modified translation code or locales
  const checkFiles = [
    'entry/src/main/ets/player/TranslationConfig.ets',
    'entry/src/main/ets/player/TranslationService.ets',
    'entry/src/main/ets/pages/Index.ets',
    'entry/src/main/ets/pages/Watch.ets',
    'bridge/src/captions.mjs',
    'bridge/src/server.mjs',
  ];
  for (const rel of checkFiles) {
    const content = readFileSync(join(REPO_ROOT, rel), 'utf8');
    assert.ok(!/deepseek/i.test(content), `${rel} must never reference DeepSeek`);
  }
  const localeDir = join(REPO_ROOT, 'entry/src/main/resources/rawfile/ui-locales');
  const enKeys = Object.keys(JSON.parse(readFileSync(join(localeDir, 'en-US.json'), 'utf8'))).sort();
  for (const file of readdirSync(localeDir).filter(f => f.endsWith('.json'))) {
    const raw = readFileSync(join(localeDir, file), 'utf8');
    assert.ok(!/deepseek/i.test(raw), `${file} must never reference DeepSeek`);
    const obj = JSON.parse(raw);
    assert.deepEqual(Object.keys(obj).sort(), enKeys, `${file} keys must match en-US.json`);
    assert.ok(obj['翻译设置'] && obj['Google 翻译（默认）'] && obj['Microsoft 翻译'], `${file} missing translation keys`);
  }
});

test('BUG-000378: bridge translateTextViaBing bootstraps, translates, retries on 401, and caches', async () => {
  let calls = 0;
  const mockHeaders = (obj) => ({
    get: (k) => obj[k.toLowerCase()] ?? null,
    getSetCookie: () => obj['set-cookie'] ? [obj['set-cookie']] : [],
  });
  const html = '<html>' + 'a'.repeat(260) + 'IG:"TESTIG1234567890" data-iid="translator.5023" params_AbusePreventionHelper = [99,"tok1",3600000];</html>';
  const fetchImpl = async (url, opts) => {
    calls++;
    if (opts.method === 'GET') {
      return {
        ok: true,
        status: 200,
        headers: mockHeaders({ 'set-cookie': 'MUID=abc; Path=/' }),
        text: async () => html,
      };
    }
    if (calls === 2) {
      return { ok: false, status: 401, headers: mockHeaders({}), text: async () => '' };
    }
    return {
      ok: true,
      status: 200,
      headers: mockHeaders({}),
      text: async () => JSON.stringify([{ detectedLanguage: { language: 'en' }, translations: [{ text: '你好！' }] }]),
    };
  };
  const r1 = await translateTextViaBing({ text: 'Hello! unique-378', targetLang: 'zh-Hans', fetchImpl });
  assert.equal(r1.translatedText, '你好！');
  assert.equal(r1.translatedBy, 'microsoft-translate');
  assert.equal(calls, 4); // GET -> POST(401) -> GET -> POST(200)
  const r2 = await translateTextViaBing({ text: 'Hello! unique-378', targetLang: 'zh-Hans', fetchImpl });
  assert.equal(r2.translatedText, '你好！');
  assert.equal(calls, 4, 'second identical call must hit cache');
});
