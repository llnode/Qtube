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

function stripComments(source) {
  return source
    .replace(/\/\*[\s\S]*?\*\//g, '')
    .replace(/^\s*\/\/.*$/gm, '');
}

test('Liquid Glass is enabled by default and delegates runtime probes and modifiers to @qseries/quikit', () => {
  const glassRaw = read('entry/src/main/ets/components/SystemGlass.ets');
  const glass = stripComments(glassRaw);
  const kitGlass = stripComments(read('vendor/qseries-kits/quikit/src/main/ets/QGlassMaterial.ets'));
  const moduleJson = JSON.parse(read('entry/src/main/module.json5'));
  const prefs = read('entry/src/main/ets/player/PlaybackPreferences.ets');
  const index = read('entry/src/main/ets/pages/Index.ets');
  const watch = read('entry/src/main/ets/pages/Watch.ets');
  const entryAbility = read('entry/src/main/ets/EntryAbility.ets');

  // module.json5 must declare UIMaterial enable metadata
  assert.ok(
    Array.isArray(moduleJson.module?.metadata) &&
    moduleJson.module.metadata.some(m => m.name === 'ohos.arkui.UIMaterial.state' && m.value === 'enable'),
    'module.json5 must declare ohos.arkui.UIMaterial.state = "enable"'
  );

  // SystemGlass.ets must remain a thin facade over @qseries/quikit with no legacy probes or duplicated kill switches
  for (const forbidden of [
    'sdkApiVersion',
    'apiAvailable',
    'isImmersiveMaterialSupported',
    'getMaterialInfo',
    'getGlobalMaterialLevel',
    'MaterialState.DISABLE',
    'MaterialLevel.SMOOTH',
    'getSystemMaterialTypes',
    'hdsMaterial',
    'systemGlassDisabled',
    'glassFallbackTriggered',
    'cachedImmersiveGlass'
  ]) {
    assert.ok(!glass.includes(forbidden), `SystemGlass.ets must not contain ${forbidden}`);
  }

  // Facade defaults and @qseries/quikit delegation
  assert.ok(glass.includes("from '@qseries/quikit'"));
  assert.ok(glass.includes('export const SUPPORTS_FLOATING_TABS: boolean = true;'));
  assert.ok(glass.includes('export const HAS_SYSTEM_GLASS: boolean = true;'));
  assert.match(glass, /export function hasSystemGlass\(\): boolean \{\s*return isSystemGlassActive\(\);\s*\}/);
  assert.match(glass, /export function emptySystemMaterial\(\): uiMaterial\.Material \| undefined \{\s*return safeEmptyMaterial\(\);\s*\}/);
  assert.match(glass, /export function createHeaderGlassMaterial\(\): uiMaterial\.ImmersiveMaterial \| undefined \{\s*return getHeaderGlassMaterial\('thin'\);\s*\}/);
  assert.match(glass, /export function createVideoGlassMaterial\(\): uiMaterial\.ImmersiveMaterial \| undefined \{\s*return getOverlayGlassMaterial\(\);\s*\}/);
  assert.match(glass, /getCachedGlassMaterial\('thin',\s*true,\s*true,\s*Color\.Transparent,\s*Color\.White,\s*false\)/);
  assert.ok(glass.includes('export class HeaderGlassModifier extends QGlassSurfaceModifier'));
  assert.ok(glass.includes('export class VideoGlassModifier extends QGlassSurfaceModifier'));
  assert.ok(glass.includes('export class SystemGlassModifier extends QGlassSurfaceModifier'));

  // Delegated @qseries/quikit QGlassMaterial retains graceful low-end fallback & lazy getters
  assert.ok(kitGlass.includes('private materialGetter?: () => SystemUiMaterial | undefined;'));
  assert.ok(kitGlass.includes('instance.systemMaterial(mat);'));
  assert.ok(kitGlass.includes('export function safeEmptyMaterial()'));
  assert.ok(kitGlass.includes('export function isSystemGlassActive(): boolean'));
  assert.ok(kitGlass.includes('MaterialState.DISABLE'));
  assert.ok(kitGlass.includes('MaterialLevel.SMOOTH'));
  assert.ok(kitGlass.includes('new uiMaterial.ImmersiveMaterial('));
  assert.ok(watch.includes("intensity === 'off' ? undefined : () => createPlayerGlassMaterial(intensity)"));

  // No broken gate should exist anywhere in Index.ets / Watch.ets either
  const indexCode = stripComments(index);
  const watchCode = stripComments(watch);
  for (const [name, src] of [['Index.ets', indexCode], ['Watch.ets', watchCode]]) {
    for (const forbidden of [
      'isImmersiveMaterialSupported',
      'getMaterialInfo',
      'getGlobalMaterialLevel',
      'MaterialState.DISABLE',
      'MaterialLevel.SMOOTH',
      'getSystemMaterialTypes',
      'hdsMaterial',
      'apiAvailable'
    ]) {
      assert.ok(!src.includes(forbidden), `${name} must not gate liquid glass with ${forbidden}`);
    }
  }

  // Glass intensity preference defaults to enabled ('balanced'), never 'off'
  assert.ok(prefs.includes("export const DEFAULT_GLASS_INTENSITY: GlassIntensity = 'balanced';"));
  assert.ok(!prefs.includes("DEFAULT_GLASS_INTENSITY: GlassIntensity = 'off'"));
  assert.ok(entryAbility.includes('AppStorage.setOrCreate(GLASS_INTENSITY_KEY, DEFAULT_GLASS_INTENSITY);'));

  // All historical liquid-glass controls remain wired to glass modifiers / barFloatingStyle
  assert.ok(index.includes('.barFloatingStyle({'));
  assert.ok(index.includes('systemMaterial: this.resolveTabMaterial()'));
  assert.equal((index.match(/\.attributeModifier\(this\.headerGlassModifier\)/g) || []).length, 4);
  assert.equal((index.match(/\.attributeModifier\(darkVideo \? this\.videoGlassModifier : this\.headerGlassModifier\)/g) || []).length, 2);
  assert.equal((watch.match(/\.attributeModifier\(this\.transportGlassModifier\)/g) || []).length, 5);
  assert.equal((watch.match(/\.attributeModifier\(this\.playGlassModifier\)/g) || []).length, 4);
  assert.ok(watch.includes("BlurStyle.COMPONENT_ULTRA_THICK"));
});

test('SystemGlass modifiers apply local fallback without affecting other controls when runtime throws', () => {
  const glass = stripComments(read('entry/src/main/ets/components/SystemGlass.ets'));
  const kitGlass = stripComments(read('vendor/qseries-kits/quikit/src/main/ets/QGlassMaterial.ets'));

  // All three modifiers delegate to QGlassSurfaceModifier from @qseries/quikit
  assert.ok(glass.includes('export class HeaderGlassModifier extends QGlassSurfaceModifier'));
  assert.ok(glass.includes('export class VideoGlassModifier extends QGlassSurfaceModifier'));
  assert.ok(glass.includes('export class SystemGlassModifier extends QGlassSurfaceModifier'));
  // Ensure no module-level mutable boolean kill switch exists in SystemGlass.ets
  assert.ok(!/let\s+\w*(disabled|failed|fallback)\w*\s*[:=]/i.test(glass));

  // Verify QGlassSurfaceModifier applies local try/catch fallback without mutating global failure state
  const modMatch = kitGlass.match(/export class QGlassSurfaceModifier[\s\S]*?\n\}/);
  assert.ok(modMatch, 'QGlassSurfaceModifier must exist in @qseries/quikit');
  const modBody = modMatch[0];
  assert.match(modBody, /try \{\s*const mat = this\.materialGetter\(\);\s*if \(mat !== undefined && mat !== safeEmptyMaterial\(\)\) \{\s*instance\.systemMaterial\(mat\);\s*applied = true;\s*\}\s*\} catch \(_\)/);
  assert.match(modBody, /if \(!applied\) \{\s*if \(this\.applyEmptyOnFallback\) \{\s*const emptyMat = safeEmptyMaterial\(\);\s*if \(emptyMat !== undefined\) \{\s*try \{\s*instance\.systemMaterial\(emptyMat\);\s*\} catch \(_\) \{\}\s*\}\s*\}/);
  assert.ok(!modBody.includes('reportGlassRuntimeFailure'), 'QGlassSurfaceModifier catch must stay local');
  assert.ok(!modBody.includes('glassRuntimeFailed = true'), 'QGlassSurfaceModifier catch must not globally disable glass');
});

test('Player Liquid Glass stays pure transparent with ULTRA_THIN default and no top dark scrim (Qgram parity)', () => {
  const glass = stripComments(read('entry/src/main/ets/components/SystemGlass.ets'));
  const kitGlass = stripComments(read('vendor/qseries-kits/quikit/src/main/ets/QGlassMaterial.ets'));
  const watch = stripComments(read('entry/src/main/ets/pages/Watch.ets'));

  // Zero legacy dark materialColor tints anywhere in SystemGlass.ets or Watch.ets
  for (const darkTint of ['#8C141416', '#A6141416', '#BF141416', '#94141416']) {
    assert.ok(!glass.includes(darkTint), `SystemGlass.ets must not contain dark tint ${darkTint}`);
    assert.ok(!watch.includes(darkTint), `Watch.ets must not contain dark tint ${darkTint}`);
  }

  // All enabled player glass intensities must use Color.Transparent; default/strong use ultra_thin, subtle uses thin
  const fnMatch = glass.match(/export function createPlayerGlassMaterial[\s\S]*?\n\}/);
  assert.ok(fnMatch, 'createPlayerGlassMaterial must exist');
  const fnBody = fnMatch[0];
  assert.match(fnBody, /const style:\s*QGlassStyleLevel\s*=\s*intensity === 'subtle'\s*\?\s*'thin'\s*:\s*'ultra_thin';/);
  assert.match(fnBody, /return getCachedGlassMaterial\(style,\s*false,\s*false,\s*Color\.Transparent,\s*undefined,\s*false\);/);
  assert.ok(!fnBody.includes("'regular'"));
  assert.ok(!fnBody.includes("'thick'"));

  // QGlassMaterial maps 'ultra_thin' / 'thin' cleanly and never sets backgroundColor on the applied branch
  assert.ok(kitGlass.includes("case 'ultra_thin':\n        return uiMaterial.ImmersiveStyle.ULTRA_THIN;"));
  assert.ok(kitGlass.includes("case 'thin':\n        return uiMaterial.ImmersiveStyle.THIN;"));
  const modMatch = kitGlass.match(/export class QGlassSurfaceModifier[\s\S]*?\n\}/);
  assert.ok(modMatch, 'QGlassSurfaceModifier must exist');
  assert.ok(!/if\s*\(applied\)\s*\{[\s\S]*?backgroundColor/.test(modMatch[0]),
    'QGlassSurfaceModifier must not call backgroundColor when ImmersiveMaterial applied');
  // SystemGlassModifier border width matches Qgram 0.75vp
  assert.match(glass, /class SystemGlassModifier extends QGlassSurfaceModifier[\s\S]*?super\(materialGetter,\s*fallback,\s*borderColor,\s*0\.75,\s*true\);/);
  assert.ok(modMatch[0].includes('instance.border({ width: this.rimWidth, color: this.rimColor });'));

  // Watch.ets matches Qgram #2EFFFFFF rim, explicit circular borderRadius, and zero top dark gradient scrim
  assert.ok(watch.includes("const VIDEO_CONTROL_BORDER = '#2EFFFFFF';"));
  assert.ok(!watch.includes('VIDEO_CONTROL_FALLBACK'));
  assert.ok(!watch.includes('#80000000'), 'Watch.ets must not paint a top #80000000 black scrim behind top glass controls');
  assert.ok(!watch.includes('#38000000'), 'Watch.ets must not paint a top #38000000 black scrim behind top glass controls');
  assert.ok(watch.includes('.width(36).height(36).borderRadius(18).backgroundColor(Color.Transparent).attributeModifier(this.transportGlassModifier)'));
  assert.equal((watch.match(/\.width\(49\)\.height\(49\)\.borderRadius\(24\.5\)\.backgroundColor\(Color\.Transparent\)\.attributeModifier\(this\.playGlassModifier\)/g) || []).length, 2);
  assert.ok(watch.includes('.width(68).height(68).borderRadius(34).backgroundColor(Color.Transparent).attributeModifier(this.playGlassModifier)'));
  assert.ok(watch.includes('.width(32).height(32).borderRadius(16).backgroundColor(Color.Transparent).attributeModifier(this.playGlassModifier)'));
  assert.ok(watch.includes('.height(42).borderRadius(21).backgroundColor(Color.Transparent).attributeModifier(this.transportGlassModifier)'));
});

test('Portrait Watch and Home follow Qwitter immersive full-screen edge-to-edge top status bar and bottom list', () => {
  const entry = stripComments(read('entry/src/main/ets/EntryAbility.ets'));
  const index = stripComments(read('entry/src/main/ets/pages/Index.ets'));
  const watch = stripComments(read('entry/src/main/ets/pages/Watch.ets'));

  // EntryAbility enables full-screen edge-to-edge layout and transparent system bars on startup (Qwitter pattern)
  assert.ok(entry.includes('mainWindow.setWindowLayoutFullScreen(true)'));
  assert.ok(entry.includes("statusBarColor: '#00000000'"));
  assert.ok(entry.includes("navigationBarColor: '#00000000'"));
  assert.ok(entry.includes('cutoutTop.top + cutoutTop.height'));

  // Index uses Qwitter's GPU linearGradientBlur status bar treatment on Home/Shorts/Subscriptions/Mine and extends top & bottom
  assert.ok(index.includes('private statusBlurRadius(): number'));
  assert.ok(index.includes('private statusBlurOptions(): LinearGradientBlurOptions'));
  assert.ok(index.includes('.linearGradientBlur(this.statusBlurRadius(), this.statusBlurOptions())'));
  assert.ok(index.includes('.margin({ top: this.topSafeInset() })'));
  assert.ok(index.includes('private extendsWatchTop(): boolean'));
  assert.ok(index.includes('private extendsWatchBottom(): boolean'));
  assert.ok(index.includes('if (this.extendsFeedBottom() || this.extendsWatchBottom() || this.isShortsSideRailMode())'));
  assert.ok(index.includes("statusBarColor: '#00000000'"));
  assert.ok(index.includes("navigationBarColor: '#00000000'"));
  assert.ok(index.includes('this.extendsWatchBottom() || this.isShortsSideRailMode()'));

  // Watch keeps setWindowLayoutFullScreen(true) on phones/tablets, re-applies system bar props after restoring bars,
  // renders black status-bar backdrop above portrait video without double-offsetting controls or lifting portrait seekbar
  assert.ok(watch.includes('await mainWindow.setWindowLayoutFullScreen(true);'));
  assert.ok(watch.includes('await mainWindow.setWindowSystemBarProperties(this.resolveSystemBarProps());'));
  assert.ok(watch.includes('private needsPortraitTopBarSpacer(): boolean'));
  assert.ok(watch.includes('if (this.topInset > 0 && !this.needsPortraitTopBarSpacer())'));
  assert.ok(watch.includes('.margin({ bottom: this.fullscreen ? 20 : (this.initialVideo.shorts ? Math.max(1, this.navigationInset) : 1) })'));
});
