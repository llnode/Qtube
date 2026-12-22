import dns from 'node:dns';
import { spawn } from 'node:child_process';
import { existsSync, rmSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  OTA_RELOAD_EXIT_CODE,
  resolveActiveAppDir,
  rollbackLiveApp,
} from './otaUpdater.mjs';

try {
  dns.setDefaultResultOrder('ipv4first');
} catch {}

const __dirname = dirname(fileURLToPath(import.meta.url));
const BAKED_DIR = resolve(__dirname, '..');
const DATA_DIR = resolve(process.env.DATA_DIR || './data');
const CRASH_ROLLBACK_WINDOW_MS = 8000;
const PREV_CLEANUP_DELAY_MS = 15000;

let child = null;
let prevCleanupTimer = null;
let shuttingDown = false;
let consecutiveFastCrashes = 0;

function isChildAlive(proc) {
  return Boolean(proc && proc.exitCode === null && proc.signalCode === null);
}

function forwardSignal(sig) {
  if (shuttingDown) return;
  shuttingDown = true;
  if (isChildAlive(child)) {
    const proc = child;
    try {
      proc.kill(sig);
    } catch {}
    const killTimer = setTimeout(() => {
      if (isChildAlive(proc)) {
        try { proc.kill('SIGKILL'); } catch {}
      }
      process.exit(0);
    }, 6000);
    if (typeof killTimer.unref === 'function') killTimer.unref();
  } else {
    process.exit(0);
  }
}

process.on('SIGTERM', () => forwardSignal('SIGTERM'));
process.on('SIGINT', () => forwardSignal('SIGINT'));

function startChild() {
  if (shuttingDown) return;
  const active = resolveActiveAppDir({ bakedDir: BAKED_DIR, dataDir: DATA_DIR });
  const entryScript = join(active.appDir, 'src', 'server.mjs');
  const startedAt = Date.now();

  console.log(
    `[qtube-bootstrap] starting v${active.version || 'unknown'} (${active.isOta ? 'ota:/data/live-app' : 'baked:/app'})`
  );

  child = spawn(process.execPath, [entryScript], {
    cwd: active.appDir,
    stdio: 'inherit',
    env: {
      ...process.env,
      DATA_DIR,
      QTUBE_OTA_SUPERVISED: '1',
      QTUBE_BAKED_DIR: BAKED_DIR,
      QTUBE_OTA_ACTIVE: active.isOta ? '1' : '0',
    },
  });

  if (prevCleanupTimer) {
    clearTimeout(prevCleanupTimer);
    prevCleanupTimer = null;
  }
  const prevDir = join(DATA_DIR, 'live-app-prev');
  if (existsSync(prevDir)) {
    prevCleanupTimer = setTimeout(() => {
      prevCleanupTimer = null;
      try {
        rmSync(prevDir, { recursive: true, force: true });
      } catch {}
    }, PREV_CLEANUP_DELAY_MS);
    if (typeof prevCleanupTimer.unref === 'function') {
      prevCleanupTimer.unref();
    }
  }

  child.on('error', (err) => {
    console.error('[qtube-bootstrap] spawn error:', err?.message || err);
  });

  child.on('exit', (code, signal) => {
    if (prevCleanupTimer) {
      clearTimeout(prevCleanupTimer);
      prevCleanupTimer = null;
    }
    child = null;
    if (shuttingDown) {
      process.exit(0);
      return;
    }

    if (code === OTA_RELOAD_EXIT_CODE) {
      consecutiveFastCrashes = 0;
      console.log('[qtube-bootstrap] OTA reload requested (exit 75), spawning updated server…');
      setTimeout(startChild, 150);
      return;
    }

    const aliveMs = Date.now() - startedAt;
    if (aliveMs > 30_000) consecutiveFastCrashes = 0;
    else consecutiveFastCrashes += 1;

    if (active.isOta && aliveMs < CRASH_ROLLBACK_WINDOW_MS) {
      const rb = rollbackLiveApp({ dataDir: DATA_DIR, bakedDir: BAKED_DIR });
      console.error(
        `[qtube-bootstrap] OTA crashed after ${aliveMs}ms (code=${code}, sig=${signal}); rolled back to ${rb.rolledBackTo} (v${rb.version})`
      );
      setTimeout(startChild, 500);
      return;
    }

    const delayMs = Math.min(30_000, 1000 * Math.pow(2, Math.min(5, Math.max(0, consecutiveFastCrashes - 1))));
    console.error(`[qtube-bootstrap] server exited (code=${code}, sig=${signal}); restarting in ${Math.round(delayMs / 1000)}s…`);
    setTimeout(startChild, delayMs);
  });
}

startChild();
