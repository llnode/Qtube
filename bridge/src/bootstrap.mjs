import { spawn } from 'node:child_process';
import { existsSync, rmSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  OTA_RELOAD_EXIT_CODE,
  resolveActiveAppDir,
  rollbackLiveApp,
} from './otaUpdater.mjs';

const __dirname = dirname(fileURLToPath(import.meta.url));
const BAKED_DIR = resolve(__dirname, '..');
const DATA_DIR = resolve(process.env.DATA_DIR || './data');
const CRASH_ROLLBACK_WINDOW_MS = 8000;
const PREV_CLEANUP_DELAY_MS = 15000;

let child = null;
let prevCleanupTimer = null;
let shuttingDown = false;

function forwardSignal(sig) {
  shuttingDown = true;
  if (child && !child.killed) {
    try {
      child.kill(sig);
    } catch {}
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
      console.log('[qtube-bootstrap] OTA reload requested (exit 75), spawning updated server…');
      setTimeout(startChild, 150);
      return;
    }

    const aliveMs = Date.now() - startedAt;
    if (active.isOta && aliveMs < CRASH_ROLLBACK_WINDOW_MS) {
      const rb = rollbackLiveApp({ dataDir: DATA_DIR, bakedDir: BAKED_DIR });
      console.error(
        `[qtube-bootstrap] OTA crashed after ${aliveMs}ms (code=${code}, sig=${signal}); rolled back to ${rb.rolledBackTo} (v${rb.version})`
      );
      setTimeout(startChild, 300);
      return;
    }

    console.error(`[qtube-bootstrap] server exited (code=${code}, sig=${signal}); restarting in 1s…`);
    setTimeout(startChild, 1000);
  });
}

startChild();
