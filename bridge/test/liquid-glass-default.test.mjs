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
  assert.match(glass, /try \{\s*const style = intensity === 'strong'[\s\S]*?const mat = new uiMaterial\.ImmersiveMaterial\(/);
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
