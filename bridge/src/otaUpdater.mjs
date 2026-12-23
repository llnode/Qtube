import {
  cpSync,
  existsSync,
  lstatSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs';
import { execFileSync } from 'node:child_process';
import { join, resolve } from 'node:path';

export const OTA_RELOAD_EXIT_CODE = 75;
export const MAX_OTA_BUNDLE_BYTES = 8 * 1024 * 1024; // 8 MB safety cap (bundle is ~50 KB)

export function compareSemver(a, b) {
  const parse = (raw) => {
    const clean = String(raw || '').trim().replace(/^v/i, '').split(/[-+]/)[0];
    if (!/^\d+(?:\.\d+){0,2}$/.test(clean)) return null;
    const parts = clean.split('.').map((n) => Number(n));
    while (parts.length < 3) parts.push(0);
    return parts;
  };
  const pa = parse(a);
  const pb = parse(b);
  if (!pa || !pb) return 0;
  for (let i = 0; i < 3; i++) {
    if (pa[i] !== pb[i]) return pa[i] < pb[i] ? -1 : 1;
  }
  return 0;
}

export function readBridgeVersionFromDir(appDir) {
  try {
    const serverPath = join(appDir, 'src', 'server.mjs');
    if (!existsSync(serverPath)) return '';
    const src = readFileSync(serverPath, 'utf8');
    const m = src.match(/BRIDGE_VERSION\s*=\s*['"]([0-9]+\.[0-9]+\.[0-9]+)['"]/);
    return m ? m[1] : '';
  } catch {
    return '';
  }
}

export function ensureNodeModulesLink(targetAppDir, bakedDir) {
  const bakedModules = join(bakedDir, 'node_modules');
  const linkPath = join(targetAppDir, 'node_modules');
  if (!existsSync(bakedModules)) return;
  try {
    const st = lstatSync(linkPath);
    if (st.isSymbolicLink()) return;
    rmSync(linkPath, { recursive: true, force: true });
  } catch {}
  try {
    symlinkSync(bakedModules, linkPath, 'dir');
  } catch {}
}

/**
 * Picks the active app directory between baked Docker image (`/app`) and persistent OTA overlay (`/data/live-app`).
 * - If baked image was rebuilt to a strictly newer version than `live-app`, clears stale `live-app` and uses baked image.
 * - If `live-app` is valid and `>=` baked image version, uses `live-app` (ensuring `node_modules` symlink).
 */
export function resolveActiveAppDir({ bakedDir, dataDir }) {
  const liveDir = join(dataDir, 'live-app');
  const bakedVer = readBridgeVersionFromDir(bakedDir);
  const liveVer = readBridgeVersionFromDir(liveDir);

  if (!liveVer) {
    return { appDir: bakedDir, version: bakedVer, isOta: false };
  }
  if (bakedVer && compareSemver(bakedVer, liveVer) > 0) {
    // Container image was explicitly rebuilt to a newer version -> retire older OTA overlay
    try {
      rmSync(liveDir, { recursive: true, force: true });
    } catch {}
    return { appDir: bakedDir, version: bakedVer, isOta: false };
  }
  ensureNodeModulesLink(liveDir, bakedDir);
  return { appDir: liveDir, version: liveVer, isOta: true };
}

export function rollbackLiveApp({ dataDir, bakedDir }) {
  const liveDir = join(dataDir, 'live-app');
  const prevDir = join(dataDir, 'live-app-prev');
  try {
    rmSync(liveDir, { recursive: true, force: true });
  } catch {}
  if (existsSync(join(prevDir, 'src', 'server.mjs'))) {
    try {
      renameSync(prevDir, liveDir);
      ensureNodeModulesLink(liveDir, bakedDir);
      return { rolledBackTo: 'previous_ota', version: readBridgeVersionFromDir(liveDir) };
    } catch {}
  }
  return { rolledBackTo: 'baked_image', version: readBridgeVersionFromDir(bakedDir) };
}

function validateAllTarEntriesSafe(entries) {
  for (const raw of entries) {
    const entry = String(raw || '').trim();
    if (!entry) continue;
    const normalized = entry.replace(/^\.\//, '');
    if (
      normalized.startsWith('/') ||
      normalized.includes('..') ||
      normalized.includes('\0')
    ) {
      throw new Error(`unsafe_tar_entry:${entry}`);
    }
  }
}

function validateTarVerboseTypesSafe(verboseLines) {
  for (const raw of verboseLines) {
    const line = String(raw || '');
    if (!line.trim()) continue;
    const modeChar = line[0];
    // Only allow regular files ('-') and directories ('d'). Reject symlinks ('l'),
    // hardlinks ('h'), block/char devices ('b'/'c'), and FIFOs ('p') to prevent tar-slip.
    if (modeChar !== '-' && modeChar !== 'd') {
      throw new Error(`unsafe_tar_entry_type:${modeChar}`);
    }
    if (line.includes(' -> ')) {
      throw new Error('unsafe_tar_symlink');
    }
  }
}

function copyFilteredTree(srcPath, dstPath) {
  cpSync(srcPath, dstPath, {
    recursive: true,
    verbatimSymlinks: true,
    filter: (p) => {
      const name = p.split('/').pop() || '';
      return name !== '.DS_Store' && !name.startsWith('._');
    },
  });
}

function checkDependenciesCompatible(stagedDir, bakedDir) {
  try {
    const stagedPkgPath = join(stagedDir, 'package.json');
    const bakedPkgPath = join(bakedDir, 'package.json');
    if (!existsSync(stagedPkgPath) || !existsSync(bakedPkgPath)) return { ok: true };
    const stagedPkg = JSON.parse(readFileSync(stagedPkgPath, 'utf8'));
    const bakedPkg = JSON.parse(readFileSync(bakedPkgPath, 'utf8'));
    const stagedDeps = stagedPkg?.dependencies || {};
    const bakedDeps = bakedPkg?.dependencies || {};
    for (const [dep, ver] of Object.entries(stagedDeps)) {
      if (!(dep in bakedDeps) || String(bakedDeps[dep]) !== String(ver)) {
        return {
          ok: false,
          dep,
          expected: String(ver),
          installed: String(bakedDeps[dep] || 'missing'),
        };
      }
    }
    return { ok: true };
  } catch {
    return { ok: true };
  }
}

function syntaxCheckAllMjs(srcDir) {
  const files = readdirSync(srcDir).filter((f) => f.endsWith('.mjs'));
  if (files.length === 0) {
    throw new Error('empty_src_directory');
  }
  for (const file of files) {
    const full = join(srcDir, file);
    execFileSync(process.execPath, ['--check', full], {
      stdio: 'pipe',
      timeout: 10_000,
    });
  }
}

/**
 * Validates, syntax-checks, and atomically applies an uploaded `qtube-bridge.tar.gz` OTA bundle
 * into `<dataDir>/live-app` (backing up previous OTA to `<dataDir>/live-app-prev`).
 */
export function stageAndApplyOtaBundle({ bundleBuffer, dataDir, bakedDir }) {
  if (!Buffer.isBuffer(bundleBuffer) || bundleBuffer.length < 100) {
    return { ok: false, error: 'empty_or_invalid_bundle' };
  }
  if (bundleBuffer.length > MAX_OTA_BUNDLE_BYTES) {
    return { ok: false, error: 'bundle_too_large' };
  }
  // Verify gzip header magic bytes (1f 8b)
  if (bundleBuffer[0] !== 0x1f || bundleBuffer[1] !== 0x8b) {
    return { ok: false, error: 'bundle_not_gzip' };
  }

  mkdirSync(dataDir, { recursive: true });
  const stamp = `${Date.now()}_${Math.random().toString(36).slice(2, 8)}`;
  const tmpTar = join(dataDir, `.ota-upload-${stamp}.tar.gz`);
  const stageDir = join(dataDir, `.ota-stage-${stamp}`);

  try {
    writeFileSync(tmpTar, bundleBuffer);
    const listOut = execFileSync('tar', ['-tzf', tmpTar], {
      encoding: 'utf8',
      timeout: 10_000,
      maxBuffer: 2 * 1024 * 1024,
    });
    const rawEntries = listOut.split(/\r?\n/).filter(Boolean);
    validateAllTarEntriesSafe(rawEntries);
    const verboseOut = execFileSync('tar', ['-tvzf', tmpTar], {
      encoding: 'utf8',
      timeout: 10_000,
      maxBuffer: 4 * 1024 * 1024,
    });
    validateTarVerboseTypesSafe(verboseOut.split(/\r?\n/).filter(Boolean));

    // Support both flat `qtube-bridge.tar.gz` (`src/...` or `./src/...`) and GitHub archive (`Qtube-main/bridge/src/...`)
    const hasFlatSrc = rawEntries.some((e) => e.replace(/^\.\//, '') === 'src/server.mjs');
    const nestedMatch = !hasFlatSrc ? rawEntries.find((e) => /\/bridge\/src\/server\.mjs$/.test(e)) : null;
    if (!hasFlatSrc && !nestedMatch) {
      return { ok: false, error: 'bundle_missing_server_mjs' };
    }

    mkdirSync(stageDir, { recursive: true });
    const extractTmp = join(dataDir, `.ota-extract-${stamp}`);
    mkdirSync(extractTmp, { recursive: true });
    try {
      try {
        execFileSync(
          'tar',
          ['-xzf', tmpTar, '-C', extractTmp, '--no-same-owner', '--no-same-permissions'],
          { stdio: 'pipe', timeout: 20_000 }
        );
      } catch {
        // Fallback for BSD tar (macOS unit tests) which does not accept --no-same-owner
        execFileSync('tar', ['-xzf', tmpTar, '-C', extractTmp], {
          stdio: 'pipe',
          timeout: 20_000,
        });
      }
      const sourceRoot = hasFlatSrc
        ? extractTmp
        : resolve(
            extractTmp,
            nestedMatch.slice(0, nestedMatch.indexOf('/bridge/src/server.mjs') + '/bridge'.length)
          );
      for (const sub of ['src', 'package.json']) {
        const p = join(sourceRoot, sub);
        if (existsSync(p)) {
          copyFilteredTree(p, join(stageDir, sub));
        }
      }
    } finally {
      rmSync(extractTmp, { recursive: true, force: true });
    }

    const toVersion = readBridgeVersionFromDir(stageDir);
    if (!toVersion) {
      return { ok: false, error: 'bundle_invalid_bridge_version' };
    }

    // Check npm dependency compatibility with baked image
    const depCheck = checkDependenciesCompatible(stageDir, bakedDir);
    if (!depCheck.ok) {
      return {
        ok: false,
        requiresDockerRebuild: true,
        toVersion,
        error: `dependency_changed:${depCheck.dep} (${depCheck.installed} -> ${depCheck.expected})`,
      };
    }

    // Syntax check every staged .mjs file BEFORE swapping
    syntaxCheckAllMjs(join(stageDir, 'src'));

    // Link baked node_modules so youtubei.js and all deps resolve natively
    ensureNodeModulesLink(stageDir, bakedDir);
    writeFileSync(
      join(stageDir, 'ota-meta.json'),
      JSON.stringify({ version: toVersion, appliedAt: Date.now() }, null, 2),
      'utf8'
    );

    // Atomic swap: live-app -> live-app-prev, stageDir -> live-app
    const liveDir = join(dataDir, 'live-app');
    const prevDir = join(dataDir, 'live-app-prev');
    if (existsSync(liveDir)) {
      try {
        rmSync(prevDir, { recursive: true, force: true });
      } catch {}
      renameSync(liveDir, prevDir);
    }
    renameSync(stageDir, liveDir);

    return {
      ok: true,
      toVersion,
      liveDir,
    };
  } catch (err) {
    return {
      ok: false,
      error: err instanceof Error ? err.message : String(err),
    };
  } finally {
    try { rmSync(tmpTar, { force: true }); } catch {}
    try { rmSync(stageDir, { recursive: true, force: true }); } catch {}
  }
}
