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

test('yt_stream_engine.hpp uses ref-counted RcpSessionHolder, tighter timeouts, and transport-error rotation', () => {
  const hpp = read('entry/src/main/cpp/yt_stream_engine.hpp');

  assert.match(hpp, /struct RcpSessionHolder \{/);
  assert.match(hpp, /api\.closeSession\(&raw\);/);
  assert.match(hpp, /void ResetSession\(const std::shared_ptr<RcpSessionHolder>& expected = nullptr/);
  assert.match(hpp, /reqCfg_\.transferConfiguration\.timeout\.connectMs = 5000;/);
  assert.match(hpp, /reqCfg_\.transferConfiguration\.timeout\.transferMs = 10000;/);
  assert.match(hpp, /if \(!resp && errCode != 0 && errCode != 1007900992[\s\S]*?ResetSession\(holder,\s*"transport-error"\);/);
  assert.match(hpp, /std::shared_ptr<RcpSessionHolder> activeSess_;/);
});

test('mpv_bridge.cpp uses fast keyframe seek on network streams, exact seek for staging, 8s network-timeout, and exposes resetNativeStreamSession', () => {
  const cpp = read('entry/src/main/cpp/mpv_bridge.cpp');
  const dts = read('entry/src/main/cpp/types/libqtube_player/index.d.ts');
  const mpvPlayer = read('entry/src/main/ets/player/MpvControlPlayer.ets');

  assert.match(cpp, /bool isNetworkStream = false;/);
  assert.match(cpp, /mpv\.option\(handle,\s*"hr-seek",\s*muted \? "yes" : "no"\);/);
  assert.match(cpp, /mpv\.option\(handle,\s*"network-timeout",\s*"8"\);/);
  assert.equal(cpp.includes('"network-timeout", "20"'), false,
    'network-timeout must stay strictly below Watch.ets 12s/15s stall watchdogs');
  assert.match(cpp, /const char\* mode = \(!exact && networkStream\) \? "absolute\+keyframes" : \(exact \? "absolute\+exact" : "absolute"\);/);
  assert.match(cpp, /napi_value ResetNativeStreamSession\(/);
  assert.match(cpp, /\{"resetNativeStreamSession",\s*nullptr,\s*ResetNativeStreamSession/);
  assert.match(dts, /export const resetNativeStreamSession: \(\) => boolean;/);
  assert.match(dts, /export const seek: \(id: number, seconds: number, exact\?: boolean\) => boolean;/);
  assert.match(mpvPlayer, /seek\(seconds: number, exact: boolean = false\): boolean[\s\S]*?bridge\.seek\(this\.id, target, exact\)/);
});

test('HttpPool.ets evicts stale pooled RCP sessions on transport errors and retries fast failures once', () => {
  const pool = read('entry/src/main/ets/player/HttpPool.ets');

  assert.match(pool, /function isRcpTransportError\(err: Object \| null \| undefined\): boolean/);
  assert.match(pool, /1007900028/);
  assert.match(pool, /srcipnotequal/);
  assert.match(pool, /private static resetSession\(kind: HttpPoolKind, expected\?: rcp\.Session\): void/);
  assert.match(pool, /if \(isRcpTransportError\(err as Object\)\) \{[\s\S]*?HttpPool\.resetSession\(kind, session\);[\s\S]*?if \(attempt === 0 && hadSession && \(Date\.now\(\) - attemptStart\) < 2500\) \{\s*continue;\s*\}/);
});

test('EntryAbility.ets resets RCP pools on foreground return after background >= 3s before publishing qtubeInBackground=false', () => {
  const ability = read('entry/src/main/ets/EntryAbility.ets');

  assert.match(ability, /private lastBackgroundAt: number = 0;/);
  assert.match(ability, /onBackground\(\): void \{\s*this\.lastBackgroundAt = Date\.now\(\);/);
  assert.match(ability, /onForeground\(\): void \{[\s\S]*?if \(bgDurationMs >= 3000\) \{[\s\S]*?HttpPool\.resetAll\(\);[\s\S]*?playerBridge\.resetNativeStreamSession\(\);[\s\S]*?\}[\s\S]*?AppStorage\.setOrCreate\('qtubeInBackground', false\);/);
});

test('Watch.ets fixes foreground restore stalls, paused in-place restore, seek-vs-restore race, and stall pool flush', () => {
  const watch = read('entry/src/main/ets/pages/Watch.ets');

  // Stall recovery flushes both ArkTS HttpPool and C++ RCP session before reopening
  assert.match(watch, /private resumeStalledNativePlayback\(time: number\): void \{[\s\S]*?HttpPool\.resetAll\(\);[\s\S]*?playerBridge\.resetNativeStreamSession\(\);/);

  // Paused VOD foreground return restores in-place without spinning up dual-surface staging
  assert.match(watch, /if \(!native\.shouldPlay\(\) && !this\.isLiveStream && \(this\.bridgeManifest !== undefined \|\| Boolean\(this\.params\?\.localPath\)\)\)/);

  // stageQuality promotes ready candidate immediately if current player stalled/buffering in background
  assert.match(watch, /if \(!current\.isPlaying\(\) && \(candidate\.isPlaying\(\) \|\| holdingAhead\)\)/);
  // stageQuality keeps exact seeks for smooth A/V crossfade sync
  assert.match(watch, /candidate\.seek\(Math\.max\(base, target\), true\);/);

  // Bounded foreground restore timeout (3500ms VOD / 2500ms Shorts)
  assert.match(watch, /const restoreTimeout = this\.initialVideo\.shorts \? 2500 : 3500;/);

  // seekPlayback cancels quality/foreground staging and re-enables video output BEFORE issuing fast seek
  assert.match(watch, /if \(this\.nativeControl\?\.isActive\(\) && this\.bridgeManifest !== undefined\) \{\s*this\.cancelQualityStage\(\);\s*if \(!this\.inBackground && !this\.nativeControl\.isVideoOutputEnabled\(\)\)/);
  assert.match(watch, /if \(this\.nativeControl\.seek\(target, false\)\) \{/);
});
