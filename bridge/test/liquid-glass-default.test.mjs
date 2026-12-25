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

test('Liquid Glass is always enabled by default with zero hardware/API probes or global kill switches', () => {
  const glassRaw = read('entry/src/main/ets/components/SystemGlass.ets');
  const glass = stripComments(glassRaw);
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

  // Forbidden probes / gates must never exist in executable code of SystemGlass.ets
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

  // Defaults must be unconditionally enabled
  assert.ok(glass.includes('export const SUPPORTS_FLOATING_TABS: boolean = true;'));
  assert.ok(glass.includes('export const HAS_SYSTEM_GLASS: boolean = true;'));
  assert.match(glass, /export function hasSystemGlass\(\): boolean \{\s*return true;\s*\}/);

  // Lazy getters and local try/catch fallback in modifiers & material constructors
  assert.ok(glass.includes('private materialGetter?: () => SystemUiMaterial | undefined;'));
  assert.ok(glass.includes('private materialGetter?: () => uiMaterial.ImmersiveMaterial | undefined;'));
  assert.ok(glass.includes('instance.systemMaterial(material);'));
  assert.ok(glass.includes('export function emptySystemMaterial()'));
  assert.match(glass, /try \{\s*const style = intensity === 'subtle'[\s\S]*?const mat = new uiMaterial\.ImmersiveMaterial\(/);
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
  assert.equal((watch.match(/\.attributeModifier\(this\.transportGlassModifier\)/g) || []).length, 3);
  assert.equal((watch.match(/\.attributeModifier\(this\.playGlassModifier\)/g) || []).length, 4);
  assert.ok(watch.includes("BlurStyle.COMPONENT_ULTRA_THICK"));
});

test('SystemGlass modifiers apply local fallback without affecting other controls when runtime throws', () => {
  const glass = read('entry/src/main/ets/components/SystemGlass.ets');
  assert.match(glass, /try \{\s*instance\.systemMaterial\(material\);\s*applied = true;\s*\} catch \(_\)/);
  assert.match(glass, /if \(!applied\) \{\s*if \(emptyMat\) \{\s*try \{\s*instance\.systemMaterial\(emptyMat\);\s*\} catch \(_\) \{\}\s*\}/);
  // Ensure no module-level mutable boolean kill switch exists
  assert.ok(!/let\s+\w*(disabled|failed|fallback)\w*\s*[:=]/i.test(stripComments(glass)));
});

test('Player Liquid Glass stays pure transparent with ULTRA_THIN default and no top dark scrim (Qgram parity)', () => {
  const glass = stripComments(read('entry/src/main/ets/components/SystemGlass.ets'));
  const watch = stripComments(read('entry/src/main/ets/pages/Watch.ets'));

  // Zero legacy dark materialColor tints anywhere in SystemGlass.ets or Watch.ets
  for (const darkTint of ['#8C141416', '#A6141416', '#BF141416', '#94141416']) {
    assert.ok(!glass.includes(darkTint), `SystemGlass.ets must not contain dark tint ${darkTint}`);
    assert.ok(!watch.includes(darkTint), `Watch.ets must not contain dark tint ${darkTint}`);
  }

  // All enabled player glass intensities must use Color.Transparent; default/strong use ULTRA_THIN, subtle uses THIN
  const fnMatch = glass.match(/export function createPlayerGlassMaterial[\s\S]*?\n\}/);
  assert.ok(fnMatch, 'createPlayerGlassMaterial must exist');
  const fnBody = fnMatch[0];
  assert.match(fnBody, /const style = intensity === 'subtle'\s*\?\s*uiMaterial\.ImmersiveStyle\.THIN\s*:\s*uiMaterial\.ImmersiveStyle\.ULTRA_THIN;/);
  assert.match(fnBody, /materialColor:\s*Color\.Transparent/);
  assert.match(fnBody, /colorInvert:\s*false/);
  assert.match(fnBody, /applyShadow:\s*false/);
  assert.match(fnBody, /interactive:\s*false/);
  assert.ok(!fnBody.includes('ImmersiveStyle.REGULAR'));
  assert.ok(!fnBody.includes('ImmersiveStyle.THICK'));

  // Never call instance.backgroundColor(...) on the applied branch (ArkUI systemMaterial manages its own layer, matching Qgram)
  const applyFn = glass.match(/function applyGlassWithLocalFallback[\s\S]*?\n\}/);
  assert.ok(applyFn, 'applyGlassWithLocalFallback must exist');
  assert.ok(!/if\s*\(applied\)\s*\{[\s\S]*?backgroundColor/.test(applyFn[0]),
    'applyGlassWithLocalFallback must not call backgroundColor when ImmersiveMaterial applied');
  // SystemGlassModifier border width matches Qgram 0.75vp
  assert.match(glass, /class SystemGlassModifier[\s\S]*?instance\.border\(\{\s*width:\s*0\.75,\s*color:\s*this\.borderColor\s*\}\);/);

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
