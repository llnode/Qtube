import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import crypto from 'node:crypto';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { Worker } from 'node:worker_threads';
import { atomicWriteFileSync } from './atomicFile.mjs';
import { getMemoryBudgetProfile } from './mediaProxy.mjs';

const execFileAsync = promisify(execFile);

const EJS_PREPROCESS_WORKER_CODE = `
const fs = require('node:fs');
const vm = require('node:vm');
const { parentPort, workerData } = require('node:worker_threads');
try {
  const libCode = fs.readFileSync(workerData.libPath, 'utf8');
  const coreCode = fs.readFileSync(workerData.corePath, 'utf8');
  const ctx = vm.createContext({ console, URL, URLSearchParams, TextEncoder, TextDecoder, structuredClone, Buffer, setTimeout, clearTimeout });
  vm.runInContext(
    libCode + "\\nfunction require(n){ const r=(lib&&lib.lib?lib.lib:lib)[n]; if(!r) throw new Error('Missing EJS lib: '+n); return r; }\\n" + coreCode + "\\nglobalThis.__jsc = jsc.default;",
    ctx
  );
  if (typeof ctx.__jsc !== 'function') throw new Error('EJS solver export missing');
  const pre = ctx.__jsc({ type: 'player', player: workerData.playerJs, requests: [], output_preprocessed: true });
  parentPort.postMessage({ ok: true, preprocessedPlayer: pre && pre.preprocessed_player ? pre.preprocessed_player : '' });
} catch (err) {
  parentPort.postMessage({ ok: false, error: String(err && err.message ? err.message : err) });
}
`;

export const TV_COBALT_UA = 'Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version';
export const TV_SAMSUNG_UA = 'Mozilla/5.0 (SMART-TV; Linux; Tizen 2.4.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/2.4.0 TV Safari/538.1';
export const TV_CLIENT_VERSION = '5.20260707';
export const WEB_UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36';
export const WEB_CLIENT_VERSION = '2.20260708.00.00';
export const WEB_CREATOR_VERSION = '1.20260708.06.00';
export const VISIONOS_UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15';
export const VISIONOS_CLIENT_VERSION = '1.02';
export const IOS_UA = 'com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)';
export const IOS_CLIENT_VERSION = '21.26.4';
export const ANDROID_VR_UA = 'com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip';
export const ANDROID_VR_CLIENT_VERSION = '1.65.10';

const PLAYER_CACHE_TTL_MS = 6 * 60 * 60 * 1000; // 6 hours
const VISITOR_DATA_TTL_MS = 25 * 60 * 1000;     // 25 minutes
const CLIENT_COOLDOWN_STEPS_MS = [60 * 1000, 2 * 60 * 1000, 5 * 60 * 1000]; // Progressive per-client backoff (1m -> 2m -> 5m)
const PLAYER_FETCH_TIMEOUT_MS = 3_500;          // Fast failover per InnerTube client
const LATE_PROBE_TIMEOUT_MS = 2_000;            // Short late-byte PO-token probe
const RESOLVE_BUDGET_MS = 9_000;                // Cap total cascade wall time below client 14s timeout
const MAX_ALT_AUDIO_PROBES = 2;                 // Probe at most 2 alternate audio tracks in parallel
const LATE_CUTOFF_MIN_DURATION_SEC = 70;        // Probe past YouTube's ~60-65s GVS PO-token cutoff
const LATE_CUTOFF_TARGET_SEC = 95;
const LIVE_PROBE_TIMEOUT_MS = 4_500;

export function buildFullSapisidAuth(cookieHeader) {
  const raw = String(cookieHeader || '');
  const sapisid = /(?:^|;\s*)SAPISID=([^;]+)/.exec(raw)?.[1] || '';
  const p1 = /(?:^|;\s*)__Secure-1PAPISID=([^;]+)/.exec(raw)?.[1] || '';
  const p3 = /(?:^|;\s*)__Secure-3PAPISID=([^;]+)/.exec(raw)?.[1] || '';
  if (!sapisid && !p1 && !p3) return '';
  const ts = Math.floor(Date.now() / 1000);
  const hash = (val) => crypto.createHash('sha1').update(`${ts} ${val} https://www.youtube.com`).digest('hex');
  const parts = [];
  if (sapisid || p3) parts.push(`SAPISIDHASH ${ts}_${hash(sapisid || p3)}`);
  if (p1) parts.push(`SAPISID1PHASH ${ts}_${hash(p1)}`);
  if (p3) parts.push(`SAPISID3PHASH ${ts}_${hash(p3)}`);
  return parts.join(' ');
}

function parseClenFromUrl(rawUrl) {
  try {
    const u = new URL(rawUrl);
    const clen = Number(u.searchParams.get('clen') || 0);
    return Number.isFinite(clen) && clen > 0 ? clen : 0;
  } catch (_) {
    return 0;
  }
}

function computeLateProbeByte(clen, durationSec) {
  if (!Number.isFinite(clen) || clen <= 65536) return -1;
  const minRatioByte = Math.floor(clen * 0.65);
  let target = minRatioByte;
  if (Number.isFinite(durationSec) && durationSec >= LATE_CUTOFF_MIN_DURATION_SEC) {
    const bps = clen / durationSec;
    const at95s = Math.floor(bps * Math.min(LATE_CUTOFF_TARGET_SEC, durationSec * 0.85));
    target = Math.max(at95s, minRatioByte);
  }
  return Math.max(65536, Math.min(clen - 1, target));
}

function safeStatsTrackingUrl(rawUrl) {
  const s = String(rawUrl || '').trim();
  if (!s.startsWith('https://')) return '';
  try {
    const u = new URL(s);
    if ((u.hostname === 's.youtube.com' || u.hostname === 'www.youtube.com') && u.pathname.startsWith('/api/stats/')) {
      return u.toString();
    }
  } catch (_) {}
  return '';
}

export class FastTvSolver {
  constructor(dataDir) {
    this.dataDir = dataDir;
    this.ejsLibPath = path.join(dataDir, 'ejs_lib.js');
    this.ejsCorePath = path.join(dataDir, 'ejs_core.js');
    this.playerCachePath = path.join(dataDir, 'tv_player_cache.json');
    this.tclPlayerCachePath = path.join(dataDir, 'tcl_player_cache.json');
    this.jsc = null;
    this.resolvedEjsPaths = null;
    this.playerStates = { tv: null, tcl: null };
    this.initPromises = { tv: null, tcl: null };
    this._playerIdPromise = null;
    this._preprocessQueue = Promise.resolve();
    this.onPlayerData = null;
    this.visitorData = '';
    this.visitorDataAt = 0;
    this.visitorPromise = null;
    this.clientCooldownUntil = new Map(); // clientKey -> epochMs
    this.clientCooldownStrikes = new Map(); // clientKey -> consecutive failure count
  }

  warmup(signedIn = false) {
    const budget = getMemoryBudgetProfile();
    this._ensureVisitorData(false).catch(() => {});
    this._ensureReady('tv', false).catch((err) => {
      console.error('[FAST_TV_WARMUP_ERR]', err?.message || err);
    });
    // On low-memory containers (<=448 MiB / HEAD_CACHE_MAX_MB<=16), only eagerly prewarm 'tcl' when signed in;
    // otherwise load it lazily on first signed-in resolve to preserve heap headroom.
    if (signedIn || !budget.lowMemMode) {
      this._ensureReady('tcl', false).catch((err) => {
        console.error('[FAST_TCL_WARMUP_ERR]', err?.message || err);
      });
    }
  }

  isReady() {
    return Boolean(this.jsc && (this.playerStates.tv?.preprocessedPlayer || this.playerStates.tcl?.preprocessedPlayer));
  }

  _isClientCooledDown(name) {
    return Date.now() < (this.clientCooldownUntil.get(name) || 0);
  }

  _clearClientCooldown(name) {
    this.clientCooldownUntil.delete(name);
    this.clientCooldownStrikes.delete(name);
  }

  _coolDownClient(name, reason = '') {
    const strikes = (this.clientCooldownStrikes.get(name) || 0) + 1;
    this.clientCooldownStrikes.set(name, strikes);
    const ms = CLIENT_COOLDOWN_STEPS_MS[Math.min(strikes - 1, CLIENT_COOLDOWN_STEPS_MS.length - 1)];
    this.clientCooldownUntil.set(name, Date.now() + ms);
    console.warn(`[FAST_SOLVER] Cooling down ${name} for ${Math.round(ms / 1000)}s (strike ${strikes}, ${reason})`);
  }

  async _ensureVisitorData(forceRefresh = false) {
    if (!forceRefresh && this.visitorData && (Date.now() - this.visitorDataAt < VISITOR_DATA_TTL_MS)) {
      return this.visitorData;
    }
    if (this.visitorPromise && !forceRefresh) {
      return await this.visitorPromise;
    }
    const task = (async () => {
      try {
        const resp = await fetch('https://www.youtube.com/sw.js_data', {
          headers: { 'User-Agent': WEB_UA },
          signal: AbortSignal.timeout(6_000)
        });
        if (resp.ok) {
          const txt = await resp.text();
          const m = /"(Cg[a-zA-Z0-9_%-]{20,})"/.exec(txt);
          if (m && m[1]) {
            this.visitorData = m[1];
            this.visitorDataAt = Date.now();
            return this.visitorData;
          }
        }
      } catch (_) {}
      try {
        const resp = await fetch('https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false', {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            'User-Agent': WEB_UA,
            'X-YouTube-Client-Name': '1',
            'X-YouTube-Client-Version': WEB_CLIENT_VERSION
          },
          body: JSON.stringify({
            context: { client: { clientName: 'WEB', clientVersion: WEB_CLIENT_VERSION, hl: 'en', gl: 'US' } }
          }),
          signal: AbortSignal.timeout(6_000)
        });
        if (resp.ok) {
          const data = await resp.json();
          const vd = String(data?.responseContext?.visitorData || '').trim();
          if (vd) {
            this.visitorData = vd;
            this.visitorDataAt = Date.now();
            return this.visitorData;
          }
        }
      } catch (_) {}
      return this.visitorData || '';
    })().finally(() => {
      this.visitorPromise = null;
    });
    this.visitorPromise = task;
    return await task;
  }

  async _ensureEjsScripts() {
    if (this.jsc) return this.jsc;
    if (this._ejsPromise) return await this._ejsPromise;
    this._ejsPromise = (async () => {
      const bakedDir = process.env.QTUBE_EJS_DIR || '/app/ejs';
      const bakedLib = path.join(bakedDir, 'ejs_lib.js');
      const bakedCore = path.join(bakedDir, 'ejs_core.js');
      let libPath = this.ejsLibPath;
      let corePath = this.ejsCorePath;
      if (fs.existsSync(bakedLib) && fs.existsSync(bakedCore)) {
        libPath = bakedLib;
        corePath = bakedCore;
      } else if (!fs.existsSync(this.ejsLibPath) || !fs.existsSync(this.ejsCorePath)) {
        let ytDlpPath = process.env.QTUBE_YTDLP_BIN || '/usr/local/bin/yt-dlp';
        if (!fs.existsSync(ytDlpPath)) {
          try {
            const { stdout } = await execFileAsync('which', ['yt-dlp'], { timeout: 3_000 });
            const resolved = String(stdout || '').trim();
            if (resolved && fs.existsSync(resolved)) ytDlpPath = resolved;
          } catch (_) {}
        }
        if (!fs.existsSync(ytDlpPath)) {
          throw new Error('yt-dlp binary unavailable for EJS solver extraction');
        }
        const tmpLib = `${this.ejsLibPath}.${process.pid}.${Date.now()}.tmp`;
        const tmpCore = `${this.ejsCorePath}.${process.pid}.${Date.now()}.tmp`;
        const py = [
          'import zipfile, sys',
          'with zipfile.ZipFile(sys.argv[1]) as z:',
          '  open(sys.argv[2], "wb").write(z.read("yt_dlp_ejs/yt/solver/lib.min.js"))',
          '  open(sys.argv[3], "wb").write(z.read("yt_dlp_ejs/yt/solver/core.min.js"))'
        ].join('\n');
        try {
          await execFileAsync('python3', ['-c', py, ytDlpPath, tmpLib, tmpCore], { timeout: 15_000 });
          fs.renameSync(tmpLib, this.ejsLibPath);
          fs.renameSync(tmpCore, this.ejsCorePath);
        } catch (err) {
          try { fs.unlinkSync(tmpLib); } catch (_) {}
          try { fs.unlinkSync(tmpCore); } catch (_) {}
          throw err;
        }
      }
      const libCode = fs.readFileSync(libPath, 'utf8');
      const coreCode = fs.readFileSync(corePath, 'utf8');
      this.resolvedEjsPaths = { libPath, corePath };
      const ctx = vm.createContext({
        console,
        URL,
        URLSearchParams,
        TextEncoder,
        TextDecoder,
        structuredClone,
        Buffer,
        setTimeout,
        clearTimeout
      });
      vm.runInContext(
        `${libCode}\nfunction require(n){ const r=(lib?.lib??lib)[n]; if(!r) throw new Error('Missing EJS lib: '+n); return r; }\n${coreCode}\nglobalThis.__jsc = jsc.default;`,
        ctx
      );
      if (typeof ctx.__jsc !== 'function') {
        throw new Error('EJS solver export missing');
      }
      this.jsc = ctx.__jsc;
      return this.jsc;
    })().finally(() => {
      this._ejsPromise = null;
    });
    return await this._ejsPromise;
  }

  async _discoverPlayerId() {
    if (this._playerIdPromise) {
      return await this._playerIdPromise;
    }
    const task = (async () => {
      try {
        const iframeResp = await fetch('https://www.youtube.com/iframe_api', { signal: AbortSignal.timeout(8_000) });
        if (iframeResp.ok) {
          const txt = await iframeResp.text();
          const m = /\/s\/player\/([0-9a-f]{8})\//.exec(txt) || /([0-9a-f]{8})\/www-widgetapi/.exec(txt);
          if (m && m[1]) return m[1];
        } else {
          try { await iframeResp.body?.cancel(); } catch (_) {}
        }
      } catch (_) {}
      try {
        const resp = await fetch('https://www.youtube.com/tv', {
          headers: { 'User-Agent': TV_COBALT_UA },
          signal: AbortSignal.timeout(PLAYER_FETCH_TIMEOUT_MS)
        });
        if (resp.ok) {
          const html = await resp.text();
          const m = /\/s\/player\/([0-9a-f]{8})\//.exec(html);
          if (m && m[1]) return m[1];
        } else {
          try { await resp.body?.cancel(); } catch (_) {}
        }
      } catch (_) {}
      return 'b6fad11a';
    })().finally(() => {
      if (this._playerIdPromise === task) {
        this._playerIdPromise = null;
      }
    });
    this._playerIdPromise = task;
    return await task;
  }

  _preprocessPlayerOffThread(playerJs, solveFallback) {
    const paths = this.resolvedEjsPaths;
    if (!paths || !fs.existsSync(paths.libPath) || !fs.existsSync(paths.corePath)) {
      const pre = solveFallback({ type: 'player', player: playerJs, requests: [], output_preprocessed: true });
      return Promise.resolve(pre?.preprocessed_player || '');
    }
    return new Promise((resolveWorker, rejectWorker) => {
      let settled = false;
      const budget = getMemoryBudgetProfile();
      const worker = new Worker(EJS_PREPROCESS_WORKER_CODE, {
        eval: true,
        workerData: { libPath: paths.libPath, corePath: paths.corePath, playerJs },
        resourceLimits: { maxOldGenerationSizeMb: budget.ejsWorkerHeapMb }
      });
      const finish = (err, val) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        worker.terminate().catch(() => {});
        if (err) rejectWorker(err);
        else resolveWorker(val);
      };
      const timer = setTimeout(() => finish(new Error('EJS worker preprocess timeout')), 30_000);
      if (timer.unref) timer.unref();
      worker.once('message', (msg) => {
        if (msg?.ok && msg.preprocessedPlayer) {
          finish(null, msg.preprocessedPlayer);
        } else {
          finish(new Error(msg?.error || 'EJS worker returned empty preprocessed_player'));
        }
      });
      worker.once('error', (err) => finish(err));
      worker.once('exit', (code) => {
        if (!settled) finish(new Error(`EJS worker exited unexpectedly (${code})`));
      });
    });
  }

  _enqueuePreprocess(fn) {
    const prev = this._preprocessQueue;
    let release;
    this._preprocessQueue = new Promise((r) => { release = r; });
    return prev.then(fn, fn).finally(() => release());
  }

  async _ensureReady(variant = 'tv', forceRefresh = false) {
    const key = variant === 'tcl' ? 'tcl' : 'tv';
    const current = this.playerStates[key];
    if (!forceRefresh && this.jsc && current && (Date.now() - current.savedAt < PLAYER_CACHE_TTL_MS)) {
      return current;
    }
    if (this.initPromises[key] && !forceRefresh) {
      return await this.initPromises[key];
    }
    const cacheFile = key === 'tcl' ? this.tclPlayerCachePath : this.playerCachePath;
    const task = (async () => {
      const t0 = Date.now();
      const solve = await this._ensureEjsScripts();

      // Load disk-cached preprocessed player instantly across container restarts
      if (!forceRefresh && !this.playerStates[key] && fs.existsSync(cacheFile)) {
        try {
          const parsed = JSON.parse(fs.readFileSync(cacheFile, 'utf8'));
          if (parsed?.preprocessedPlayer && parsed?.sts > 0 && (Date.now() - Number(parsed.savedAt || 0) < PLAYER_CACHE_TTL_MS)) {
            this.playerStates[key] = parsed;
            console.log(`[FAST_SOLVER] Loaded cached ${key} player ${parsed.playerPath} sts=${parsed.sts} in ${Date.now() - t0}ms`);
            return parsed;
          }
        } catch (_) {}
      }

      const playerId = await this._discoverPlayerId();
      const candidatePaths = key === 'tcl'
        ? [
            `/s/player/${playerId}/player_es6_tcl.vflset/en_US/base.js`,
            `/s/player/${playerId}/tv-player-es6-tcl.vflset/tv-player-es6-tcl.js`,
            `/s/player/${playerId}/player_ias_tcl.vflset/en_US/base.js`
          ]
        : [
            `/s/player/${playerId}/tv-player-ias.vflset/tv-player-ias.js`,
            `/s/player/${playerId}/player_ias.vflset/en_US/base.js`
          ];

      let playerPath = '';
      let playerJs = '';
      for (const p of candidatePaths) {
        const resp = await fetch(`https://www.youtube.com${p}`, {
          headers: { 'User-Agent': key === 'tcl' ? WEB_UA : TV_COBALT_UA },
          signal: AbortSignal.timeout(15_000)
        });
        if (resp.ok) {
          playerPath = p;
          playerJs = await resp.text();
          break;
        }
      }
      if (!playerJs) {
        throw new Error(`Player JS fetch failed for variant=${key} pid=${playerId}`);
      }
      const stsMatch = /signatureTimestamp:(\d+)/.exec(playerJs);
      const sts = stsMatch ? Number(stsMatch[1]) : 0;
      const preprocessedPlayer = await this._enqueuePreprocess(() =>
        this._preprocessPlayerOffThread(playerJs, solve)
      );
      if (!preprocessedPlayer) {
        throw new Error(`EJS player preprocessing returned empty output (${key})`);
      }
      const state = {
        variant: key,
        playerPath,
        sts,
        preprocessedPlayer,
        savedAt: Date.now()
      };
      this.playerStates[key] = state;
      try {
        atomicWriteFileSync(cacheFile, JSON.stringify(state), 0o600);
      } catch (_) {}
      console.log(`[FAST_SOLVER] Preprocessed ${key} ${playerPath} sts=${sts} in ${Date.now() - t0}ms`);
      return state;
    })().finally(() => {
      this.initPromises[key] = null;
    });
    this.initPromises[key] = task;
    return await task;
  }

  _decipherFormats(rawFormats, preprocessedPlayer) {
    const parsed = [];
    for (const f of rawFormats) {
      if (!f) continue;
      if (typeof f.url === 'string' && f.url.startsWith('https://')) {
        try {
          parsed.push({ f, u: new URL(f.url), s: '', sp: 'sig' });
        } catch (_) {}
      } else if (typeof f.signatureCipher === 'string' && f.signatureCipher) {
        try {
          const p = new URLSearchParams(f.signatureCipher);
          const rawUrl = p.get('url');
          if (!rawUrl) continue;
          parsed.push({
            f,
            u: new URL(rawUrl),
            s: p.get('s') || '',
            sp: p.get('sp') || 'sig'
          });
        } catch (_) {}
      }
    }
    if (parsed.length === 0) return [];

    const sigSet = [...new Set(parsed.map(x => x.s).filter(Boolean))];
    const nSet = [...new Set(parsed.map(x => x.u.searchParams.get('n')).filter(Boolean))];
    const requests = [];
    if (sigSet.length > 0) requests.push({ type: 'sig', challenges: sigSet });
    if (nSet.length > 0) requests.push({ type: 'n', challenges: nSet });

    let sigMap = {};
    let nMap = {};
    if (requests.length > 0 && preprocessedPlayer && this.jsc) {
      const out = this.jsc({
        type: 'preprocessed',
        preprocessed_player: preprocessedPlayer,
        requests
      });
      if (out?.type === 'error') {
        throw new Error(`EJS solve error: ${out.error}`);
      }
      const resps = Array.isArray(out?.responses) ? out.responses : [];
      for (let i = 0; i < requests.length; i++) {
        const r = resps[i];
        if (r?.type === 'result' && r.data) {
          if (requests[i].type === 'sig') sigMap = r.data;
          else if (requests[i].type === 'n') nMap = r.data;
        }
      }
    }

    const resolved = [];
    for (const item of parsed) {
      if (item.s) {
        const solvedSig = sigMap[item.s];
        if (!solvedSig) continue; // Never emit undeciphered cipher URL
        item.u.searchParams.set(item.sp, solvedSig);
      }
      const oldN = item.u.searchParams.get('n');
      if (oldN) {
        const solvedN = nMap[oldN];
        if (!solvedN || solvedN === oldN) {
          // Never emit an unsolved n= throttled URL (~40 KB/s) into the player.
          continue;
        }
        item.u.searchParams.set('n', solvedN);
      }
      resolved.push({ ...item.f, url: item.u.toString() });
    }
    return resolved;
  }

  _decipherHlsUrl(rawUrl, preprocessedPlayer) {
    if (!rawUrl || !preprocessedPlayer || !this.jsc) {
      return rawUrl;
    }
    const m = /([/?&]n[/=])([^/?&#]+)/.exec(rawUrl);
    if (!m || !m[2]) {
      return rawUrl;
    }
    let challenge = m[2];
    try {
      challenge = decodeURIComponent(challenge);
    } catch (_) {}
    try {
      const out = this.jsc({
        type: 'preprocessed',
        preprocessed_player: preprocessedPlayer,
        requests: [{ type: 'n', challenges: [challenge] }]
      });
      const decoded = out?.responses?.[0]?.data?.[challenge];
      if (decoded && decoded !== challenge && /^[\x21-\x7e]+$/.test(decoded)) {
        return rawUrl.replace(/([/?&]n[/=])[^/?&#]+/, `$1${encodeURIComponent(decoded)}`);
      }
    } catch (_) {}
    return rawUrl;
  }

  _buildStreamResult(videoId, data, cappedHeight, resolvedBy, state) {
    const sd = data.streamingData || {};
    const vdInfo = data.videoDetails || {};
    const isLiveNow = data?.microformat?.playerMicroformatRenderer?.liveBroadcastDetails?.isLiveNow === true;
    const isLive = Boolean(vdInfo.isLive || isLiveNow || (vdInfo.isLiveContent && Number(vdInfo.lengthSeconds || 0) === 0));
    const rawHls = String(sd.hlsManifestUrl || '').trim();
    const hasHttpsHls = rawHls.startsWith('https://');
    const hlsUrl = isLive && hasHttpsHls ? this._decipherHlsUrl(rawHls, state?.preprocessedPlayer || '') : '';
    if (isLive && !hlsUrl) {
      return null;
    }
    if (isLive && hlsUrl) {
      const tracking = data?.playbackTracking || {};
      return {
        result: {
          id: videoId,
          title: String(vdInfo.title || ''),
          channel: String(vdInfo.author || ''),
          durationSec: 0,
          isLive: true,
          hlsUrl,
          videoUrl: '',
          audioUrl: '',
          videoIsHls: false,
          hlsAudioUrl: '',
          muxedUrl: '',
          height: 1080,
          aspect: 16 / 9,
          formats: [],
          playbackTrackingUrl: safeStatsTrackingUrl(tracking?.videostatsPlaybackUrl?.baseUrl),
          watchtimeTrackingUrl: safeStatsTrackingUrl(tracking?.videostatsWatchtimeUrl?.baseUrl),
          resolvedBy,
          resolvedAt: Date.now()
        },
        audioCandidates: []
      };
    }

    const rawAdaptive = Array.isArray(sd.adaptiveFormats) ? sd.adaptiveFormats : [];
    const rawMuxed = Array.isArray(sd.formats) ? sd.formats : [];
    const pp = state?.preprocessedPlayer || '';
    let adaptive;
    let muxed;
    if (rawAdaptive.length > 0 && rawMuxed.length > 0) {
      // Single batched _decipherFormats call deduplicates `n` across adaptive + muxed in one VM round-trip.
      const tagged = [
        ...rawAdaptive.map(f => (f ? { ...f, __qtubeIsMuxed: false } : f)),
        ...rawMuxed.map(f => (f ? { ...f, __qtubeIsMuxed: true } : f))
      ];
      const allResolved = this._decipherFormats(tagged, pp);
      adaptive = [];
      muxed = [];
      for (const f of allResolved) {
        if (f?.__qtubeIsMuxed) muxed.push(f);
        else adaptive.push(f);
      }
    } else {
      adaptive = rawAdaptive.length > 0 ? this._decipherFormats(rawAdaptive, pp) : [];
      muxed = rawMuxed.length > 0 ? this._decipherFormats(rawMuxed, pp) : [];
    }

    // Prefer original audio track (not auto-dubbed) & stereo AAC-LC (mp4a.40.*) over ec-3/ac-3 for HarmonyOS compatibility
    const audioList = adaptive
      .filter(f => f?.url && typeof f.mimeType === 'string' && f.mimeType.startsWith('audio/'))
      .sort((a, b) => {
        const aDefault = a.audioTrack?.audioIsDefault ? 2 : (a.audioTrack ? 0 : 1);
        const bDefault = b.audioTrack?.audioIsDefault ? 2 : (b.audioTrack ? 0 : 1);
        if (aDefault !== bDefault) return bDefault - aDefault;
        const codecTier = (mime) => {
          const m = String(mime || '').toLowerCase();
          if (m.includes('ec-3') || m.includes('ac-3') || m.includes('eac3')) return 0;
          if (m.includes('mp4a.40.') || (m.startsWith('audio/mp4') && !m.includes('ec-3') && !m.includes('ac-3'))) return 2;
          return 1;
        };
        const aTier = codecTier(a.mimeType);
        const bTier = codecTier(b.mimeType);
        if (aTier !== bTier) return bTier - aTier;
        return Number(b.bitrate || 0) - Number(a.bitrate || 0);
      });
    const bestAudio = audioList[0] || null;

    const videoByHeight = new Map();
    for (const f of adaptive) {
      if (!f?.url || typeof f.mimeType !== 'string' || !f.mimeType.startsWith('video/') || !f.height) continue;
      const h = Number(f.height);
      const lowMime = f.mimeType.toLowerCase();
      const isAvc = lowMime.includes('avc1') || lowMime.includes('h264');
      const isVp9 = lowMime.includes('vp9') || lowMime.includes('vp09');
      const isAv1 = lowMime.includes('av01') || lowMime.includes('av1');
      const isMp4 = lowMime.startsWith('video/mp4');
      const colorInfo = f.colorInfo || {};
      const transfer = String(colorInfo.transferCharacteristics || '').toLowerCase();
      const isHdr = lowMime.includes('vp09.02') ||
        /av01\.\d+\.\d+[mMhH]\.10/.test(lowMime) ||
        transfer.includes('smptest2084') ||
        transfer.includes('arib_std_b67');
      // Match LocalApiHelpers#scoreVideoCandidate: AVC -> VP9 -> AV1 (HarmonyOS hwdec is h264/hevc only,
      // so 1440p/4K VP9 WebM decodes far faster in software than AV1 MP4), and deprioritize HDR when SDR exists.
      let codecTier = isMp4 ? 5000 : 0;
      if (isAvc) codecTier = 30000;
      else if (isVp9) codecTier = 20000;
      else if (isAv1) codecTier = 10000;
      const hdrPenalty = isHdr ? -5000 : 0;
      const score = codecTier + hdrPenalty + Number(f.fps || 30) * 10 + Number(f.bitrate || 0) / 10000;
      const prev = videoByHeight.get(h);
      if (!prev || score > prev.score) {
        videoByHeight.set(h, { format: f, score });
      }
    }

    const bestMuxed = muxed
      .filter(f => f?.url && f.height)
      .sort((a, b) => Number(b.height || 0) - Number(a.height || 0))[0] || null;

    const heights = Array.from(videoByHeight.keys()).sort((a, b) => b - a);
    const qualityList = heights.map((h) => {
      const vf = videoByHeight.get(h).format;
      return {
        height: h,
        width: Number(vf.width || 0),
        fps: Number(vf.fps || 30),
        label: `${h}p${Number(vf.fps || 0) >= 50 ? Math.round(Number(vf.fps)) : ''}`,
        videoUrl: vf.url,
        audioUrl: bestAudio?.url || '',
        isHls: false,
        vcodec: String(vf.mimeType || ''),
        acodec: String(bestAudio?.mimeType || '')
      };
    });

    const chosen = qualityList.find(q => {
      const effectiveDim = (q.width > 0 && q.height > 0) ? Math.min(q.width, q.height) : q.height;
      return effectiveDim <= cappedHeight;
    }) || qualityList[qualityList.length - 1] || null;
    if (!hlsUrl && !chosen?.videoUrl && !bestMuxed?.url) {
      if (hasHttpsHls) {
        const solvedHls = this._decipherHlsUrl(rawHls, state?.preprocessedPlayer || '');
        const tracking = data?.playbackTracking || {};
        return {
          result: {
            id: videoId,
            title: String(vdInfo.title || ''),
            channel: String(vdInfo.author || ''),
            durationSec: 0,
            isLive: true,
            hlsUrl: solvedHls,
            videoUrl: '',
            audioUrl: '',
            videoIsHls: false,
            hlsAudioUrl: '',
            muxedUrl: '',
            height: 1080,
            aspect: 16 / 9,
            formats: [],
            playbackTrackingUrl: safeStatsTrackingUrl(tracking?.videostatsPlaybackUrl?.baseUrl),
            watchtimeTrackingUrl: safeStatsTrackingUrl(tracking?.videostatsWatchtimeUrl?.baseUrl),
            resolvedBy,
            resolvedAt: Date.now()
          },
          audioCandidates: []
        };
      }
      return null;
    }

    const width = Number(chosen?.width || 0);
    const height = Number(chosen?.height || bestMuxed?.height || 0);
    const aspect = width > 0 && height > 0 ? width / height : (16 / 9);

    const tracking = data?.playbackTracking || {};
    const playbackTrackingUrl = safeStatsTrackingUrl(tracking?.videostatsPlaybackUrl?.baseUrl);
    const watchtimeTrackingUrl = safeStatsTrackingUrl(tracking?.videostatsWatchtimeUrl?.baseUrl);

    return {
      result: {
        id: videoId,
        title: String(vdInfo.title || ''),
        channel: String(vdInfo.author || ''),
        durationSec: Number(vdInfo.lengthSeconds || 0),
        isLive,
        hlsUrl,
        videoUrl: chosen?.videoUrl || '',
        audioUrl: chosen?.audioUrl || bestAudio?.url || '',
        videoIsHls: false,
        hlsAudioUrl: '',
        muxedUrl: bestMuxed?.url || '',
        height,
        aspect,
        formats: qualityList.slice(0, 8),
        playbackTrackingUrl,
        watchtimeTrackingUrl,
        resolvedBy,
        resolvedAt: Date.now()
      },
      audioCandidates: audioList.slice(0, 6)
    };
  }

  _probeHeadersForClient(clientCfg, cookieHeader) {
    const headers = {
      'User-Agent': clientCfg.ua,
      'Accept': '*/*',
      'Accept-Encoding': 'identity'
    };
    if (clientCfg.sendWebOrigin) {
      headers['Origin'] = 'https://www.youtube.com';
      headers['Referer'] = 'https://www.youtube.com/';
      if (clientCfg.useCookie && cookieHeader) {
        headers['Cookie'] = cookieHeader;
      }
    }
    return headers;
  }

  async _probeSingleByte(targetUrl, bytePos, headers) {
    if (!targetUrl || bytePos < 0) return 206;
    try {
      const resp = await fetch(targetUrl, {
        method: 'GET',
        headers: { ...headers, Range: `bytes=${bytePos}-${bytePos}` },
        redirect: 'follow',
        signal: AbortSignal.timeout(LATE_PROBE_TIMEOUT_MS)
      });
      const status = resp.status;
      try { await resp.body?.cancel(); } catch (_) {}
      return status;
    } catch (_) {
      // Transient network errors shouldn't misclassify as 403 PO-token cutoff
      return 0;
    }
  }

  /**
   * Probes a single byte past YouTube's ~60-65s GVS PO-Token cutoff on both video and audio.
   * Rejects clients that return 206 for the first minute and 403 thereafter (e.g., IOS or
   * non-Premium WEB_CREATOR without PO Token), preventing mid-video ~50s playback freezes.
   */
  async _verifyVodPastCutoff(built, clientCfg, cookieHeader) {
    const { result, audioCandidates } = built;
    if (!result || result.isLive) return true;
    const dur = Number(result.durationSec || 0);
    const vClen = parseClenFromUrl(result.videoUrl);
    const aClen = parseClenFromUrl(result.audioUrl);
    const shouldCheckLate = dur >= LATE_CUTOFF_MIN_DURATION_SEC || aClen > 1200 * 1024;
    const headers = this._probeHeadersForClient(clientCfg, cookieHeader);
    if (!shouldCheckLate) {
      // Short VOD: still verify byte 0 on audio/video so immediate 403 streams fail over cleanly.
      const [v0, a0] = await Promise.all([
        result.videoUrl ? this._probeSingleByte(result.videoUrl, 0, headers) : Promise.resolve(206),
        result.audioUrl ? this._probeSingleByte(result.audioUrl, 0, headers) : Promise.resolve(206)
      ]);
      if (v0 === 403) {
        console.warn(`[FAST_SOLVER] ${clientCfg.key} rejected by short-VOD video byte-0 probe (HTTP 403, dur=${dur}s)`);
        return false;
      }
      if (a0 === 403) {
        if (Array.isArray(audioCandidates) && audioCandidates.length > 1) {
          const altList = audioCandidates
            .slice(1)
            .filter(alt => alt?.url && alt.url !== result.audioUrl)
            .slice(0, MAX_ALT_AUDIO_PROBES);
          const probed = await Promise.all(altList.map(async (alt) => ({
            alt,
            altStatus: await this._probeSingleByte(alt.url, 0, headers)
          })));
          const winner = probed.find(p => p.altStatus === 206 || p.altStatus === 200);
          if (winner) {
            result.audioUrl = winner.alt.url;
            for (const fmt of (result.formats || [])) {
              fmt.audioUrl = winner.alt.url;
              fmt.acodec = String(winner.alt.mimeType || fmt.acodec || '');
            }
            return true;
          }
        }
        console.warn(`[FAST_SOLVER] ${clientCfg.key} rejected by short-VOD audio byte-0 probe (HTTP 403, dur=${dur}s)`);
        return false;
      }
      return true;
    }

    const vPos = computeLateProbeByte(vClen, dur);
    const aPos = computeLateProbeByte(aClen, dur);

    const [vStatus, aStatus] = await Promise.all([
      result.videoUrl && vPos > 0 ? this._probeSingleByte(result.videoUrl, vPos, headers) : Promise.resolve(206),
      result.audioUrl && aPos > 0 ? this._probeSingleByte(result.audioUrl, aPos, headers) : Promise.resolve(206)
    ]);

    if (vStatus === 403) {
      console.warn(`[FAST_SOLVER] ${clientCfg.key} rejected by late-byte video probe (HTTP 403 @ ${vPos}/${vClen}, dur=${dur}s)`);
      return false;
    }

    if (aStatus === 403 && Array.isArray(audioCandidates) && audioCandidates.length > 1) {
      // Some TVHTML5 videos block default itag=140 while alternate xtags/opus tracks return 206 across 0..100%.
      // Cap at MAX_ALT_AUDIO_PROBES run in parallel so a flagged IP cannot stall 5x4s=20s per client.
      const altList = audioCandidates
        .slice(1)
        .filter(alt => alt?.url && alt.url !== result.audioUrl)
        .slice(0, MAX_ALT_AUDIO_PROBES);
      const probed = await Promise.all(altList.map(async (alt) => {
        const altClen = parseClenFromUrl(alt.url);
        const altPos = computeLateProbeByte(altClen, dur);
        const altStatus = altPos > 0 ? await this._probeSingleByte(alt.url, altPos, headers) : 206;
        return { alt, altPos, altStatus };
      }));
      const winner = probed.find(p => p.altStatus === 206 || p.altStatus === 200);
      if (winner) {
        result.audioUrl = winner.alt.url;
        for (const fmt of result.formats) {
          fmt.audioUrl = winner.alt.url;
          fmt.acodec = String(winner.alt.mimeType || fmt.acodec || '');
        }
        console.log(`[FAST_SOLVER] ${clientCfg.key} switched to verified audio itag=${winner.alt.itag} (HTTP ${winner.altStatus} @ ${winner.altPos})`);
        return true;
      }
      console.warn(`[FAST_SOLVER] ${clientCfg.key} rejected by late-byte audio probe (HTTP 403 @ ${aPos}/${aClen}, dur=${dur}s)`);
      return false;
    }

    if (aStatus === 403) {
      console.warn(`[FAST_SOLVER] ${clientCfg.key} rejected by late-byte audio probe (HTTP 403 @ ${aPos}/${aClen}, dur=${dur}s)`);
      return false;
    }

    return true;
  }

  async _verifyLiveHlsManifest(hlsUrl, clientCfg, cookieHeader) {
    if (!hlsUrl || !String(hlsUrl).startsWith('https://')) {
      return false;
    }
    const headers = this._probeHeadersForClient(clientCfg, cookieHeader);
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), LIVE_PROBE_TIMEOUT_MS);
    try {
      const resp = await fetch(hlsUrl, {
        method: 'GET',
        headers,
        redirect: 'follow',
        signal: ctrl.signal
      });
      const status = resp.status;
      if (status === 400 || status === 401 || status === 403 || status === 404 || status === 410 || status >= 500) {
        try { await resp.body?.cancel(); } catch (_) {}
        console.warn(`[FAST_SOLVER] ${clientCfg.key} live HLS probe rejected HTTP ${status}`);
        return false;
      }
      if (resp.body && typeof resp.body.getReader === 'function') {
        const reader = resp.body.getReader();
        const chunks = [];
        let got = 0;
        try {
          while (got < 4096) {
            const { done, value } = await reader.read();
            if (done) break;
            if (!value || value.byteLength === 0) continue;
            const take = Math.min(value.byteLength, 4096 - got);
            chunks.push(Buffer.from(value.subarray(0, take)));
            got += take;
            if (got >= 512) break;
          }
        } finally {
          try { await reader.cancel(); } catch (_) {}
          try { reader.releaseLock(); } catch (_) {}
        }
        if (got === 0) {
          console.warn(`[FAST_SOLVER] ${clientCfg.key} live HLS probe rejected empty manifest`);
          return false;
        }
        const head = Buffer.concat(chunks).toString('utf8').trimStart();
        if (!head.startsWith('#EXTM3U')) {
          console.warn(`[FAST_SOLVER] ${clientCfg.key} live HLS probe rejected non-EXTM3U body`);
          return false;
        }
        if (/#EXT-X-(?:SESSION-)?KEY:(?!METHOD=NONE(?:,|\r?$))/m.test(head)) {
          console.warn(`[FAST_SOLVER] ${clientCfg.key} live HLS probe rejected encrypted manifest`);
          return false;
        }
      }
      return true;
    } catch (_) {
      // Transient network error / timeout shouldn't falsely reject a valid client.
      return true;
    } finally {
      clearTimeout(timer);
    }
  }

  async _tryInnerTubeClient(clientCfg, videoId, cappedHeight, cookieHeader, visitorData, state, retried = false, timeoutMs = PLAYER_FETCH_TIMEOUT_MS) {
    if (this._isClientCooledDown(clientCfg.key)) {
      return null;
    }
    const headers = {
      'Content-Type': 'application/json',
      'User-Agent': clientCfg.ua,
      'X-YouTube-Client-Name': clientCfg.cid,
      'X-YouTube-Client-Version': clientCfg.ver
    };
    if (clientCfg.sendWebOrigin) {
      headers['Origin'] = 'https://www.youtube.com';
      headers['X-Origin'] = 'https://www.youtube.com';
      headers['Referer'] = 'https://www.youtube.com/';
    }
    if (visitorData && !clientCfg.useCookie) {
      headers['X-Goog-Visitor-Id'] = visitorData;
    }
    if (clientCfg.useCookie && cookieHeader) {
      headers['Cookie'] = cookieHeader;
      const auth = buildFullSapisidAuth(cookieHeader);
      if (auth) headers['Authorization'] = auth;
      headers['X-Goog-AuthUser'] = '0';
    }
    const clientObj = {
      clientName: clientCfg.name,
      clientVersion: clientCfg.ver,
      hl: 'en',
      gl: 'US',
      ...(clientCfg.extraClient || {})
    };
    if (visitorData && !clientCfg.useCookie) {
      clientObj.visitorData = visitorData;
    }
    const body = {
      videoId,
      context: { client: clientObj },
      contentCheckOk: true,
      racyCheckOk: true
    };
    if (clientCfg.useSts && state?.sts > 0) {
      body.playbackContext = {
        contentPlaybackContext: { signatureTimestamp: state.sts }
      };
    }

    const reqTimeout = Math.max(1200, Math.min(PLAYER_FETCH_TIMEOUT_MS, Number(timeoutMs) || PLAYER_FETCH_TIMEOUT_MS));
    const resp = await fetch('https://www.youtube.com/youtubei/v1/player?prettyPrint=false', {
      method: 'POST',
      headers,
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(reqTimeout)
    });
    if (!resp.ok) {
      try { await resp.body?.cancel(); } catch (_) {}
      if (!retried && !clientCfg.useCookie && resp.status === 400) {
        const freshVd = await this._ensureVisitorData(true);
        if (freshVd && freshVd !== visitorData) {
          return await this._tryInnerTubeClient(clientCfg, videoId, cappedHeight, cookieHeader, freshVd, state, true, reqTimeout);
        }
      }
      return null;
    }
    const data = await resp.json();
    const status = data?.playabilityStatus?.status;
    if (status !== 'OK') {
      const reason = String(data?.playabilityStatus?.reason || status || '');
      if (!retried && !clientCfg.useCookie && status === 'LOGIN_REQUIRED') {
        const freshVd = await this._ensureVisitorData(true);
        if (freshVd && freshVd !== visitorData) {
          return await this._tryInnerTubeClient(clientCfg, videoId, cappedHeight, cookieHeader, freshVd, state, true, reqTimeout);
        }
      }
      if (/not a bot|page needs to be reloaded/i.test(reason)) {
        this._coolDownClient(clientCfg.key, reason.slice(0, 60));
      }
      return null;
    }
    if (typeof this.onPlayerData === 'function') {
      try { this.onPlayerData(videoId, data); } catch (_) {}
    }
    let built;
    try {
      built = this._buildStreamResult(videoId, data, cappedHeight, clientCfg.resolvedBy, clientCfg.needsEjs ? state : null);
    } catch (err) {
      if (clientCfg.needsEjs && !retried) {
        const freshState = await this._ensureReady(clientCfg.playerVariant || 'tv', true);
        return await this._tryInnerTubeClient(clientCfg, videoId, cappedHeight, cookieHeader, visitorData, freshState, true);
      }
      throw err;
    }
    if (!built?.result) {
      return null;
    }

    if (built.result.isLive) {
      const liveOk = await this._verifyLiveHlsManifest(built.result.hlsUrl, clientCfg, cookieHeader);
      if (!liveOk) {
        return null;
      }
    } else {
      const passedLateCheck = await this._verifyVodPastCutoff(built, clientCfg, cookieHeader);
      if (!passedLateCheck) {
        if (clientCfg.cooldownOnLate403) {
          this._coolDownClient(clientCfg.key, 'GVS 403 past 60s cutoff');
        }
        return null;
      }
    }

    return built.result;
  }

  async resolve(videoId, cappedHeight = 1080, cookieHeader = '', meta = null) {
    // Defer visitorData fetch until a cookieless client actually needs it (saves 200-400ms on signed-in TV_DOWNGRADED fast path).
    let visitorData = this.visitorData || '';
    let visitorLoaded = Boolean(visitorData && (Date.now() - this.visitorDataAt < VISITOR_DATA_TTL_MS));

    const candidates = [];

    // 1. Authenticated TV_DOWNGRADED (yt-dlp 2026 _DEFAULT_AUTHED_CLIENTS; cools down progressively on late-403 so flagged nodes jump straight to VISIONOS!)
    if (cookieHeader) {
      candidates.push({
        key: 'TV_DOWNGRADED',
        name: 'TVHTML5',
        cid: '7',
        ver: TV_CLIENT_VERSION,
        ua: TV_COBALT_UA,
        useCookie: true,
        sendWebOrigin: false,
        useSts: true,
        needsEjs: true,
        playerVariant: 'tcl',
        cooldownOnLate403: true,
        resolvedBy: 'innertube-tv-downgraded-ejs'
      });
    }

    // 2. Cookieless VISIONOS 1.02 (yt-dlp 2026 _DEFAULT_CLIENTS: ~120ms, NO EJS, NO PO Token, full 0..100% 206!)
    candidates.push({
      key: 'VISIONOS',
      name: 'VISIONOS',
      cid: '101',
      ver: VISIONOS_CLIENT_VERSION,
      ua: VISIONOS_UA,
      useCookie: false,
      sendWebOrigin: false,
      useSts: false,
      needsEjs: false,
      cooldownOnLate403: false,
      extraClient: {
        deviceMake: 'Apple',
        deviceModel: 'RealityDevice17,1',
        osName: 'visionOS',
        osVersion: '26.5.23O471'
      },
      resolvedBy: 'innertube-visionos-102'
    });

    // 3. TV_SAMSUNG (yt-dlp 2026 _DEFAULT_CLIENTS: Tizen TVHTML5 + 5-digit tv-player EJS, NO PO Token!)
    candidates.push({
      key: 'TV_SAMSUNG',
      name: 'TVHTML5',
      cid: '7',
      ver: TV_CLIENT_VERSION,
      ua: TV_SAMSUNG_UA,
      useCookie: Boolean(cookieHeader),
      sendWebOrigin: false,
      useSts: true,
      needsEjs: true,
      playerVariant: 'tv',
      cooldownOnLate403: true,
      extraClient: {
        deviceMake: 'Samsung',
        deviceModel: 'UKS9800',
        osName: 'Tizen',
        osVersion: '2.4.0'
      },
      resolvedBy: 'innertube-tv-samsung-ejs'
    });

    // 4. Authenticated WEB_CREATOR (works for Premium & Live; non-Premium late-403 auto-detected & cooled down!)
    if (cookieHeader) {
      candidates.push({
        key: 'WEB_CREATOR',
        name: 'WEB_CREATOR',
        cid: '62',
        ver: WEB_CREATOR_VERSION,
        ua: WEB_UA,
        useCookie: true,
        sendWebOrigin: true,
        useSts: true,
        needsEjs: true,
        playerVariant: 'tv',
        cooldownOnLate403: true,
        resolvedBy: 'innertube-web-creator-ejs'
      });
    }

    // 5. Cookieless IOS (only accepted for short videos <= 65s, live streams, or if late-byte check passes!)
    candidates.push({
      key: 'IOS',
      name: 'IOS',
      cid: '5',
      ver: IOS_CLIENT_VERSION,
      ua: IOS_UA,
      useCookie: false,
      sendWebOrigin: false,
      useSts: false,
      needsEjs: false,
      cooldownOnLate403: false,
      extraClient: {
        deviceMake: 'Apple',
        deviceModel: 'iPhone16,2',
        osName: 'iPhone',
        osVersion: '18.3.2.22D82'
      },
      resolvedBy: 'innertube-ios'
    });

    // 5.5. Cookieless ANDROID_VR (matches LocalApiHelpers.ets fallback before WEB_SAFARI / yt-dlp)
    candidates.push({
      key: 'ANDROID_VR',
      name: 'ANDROID_VR',
      cid: '28',
      ver: ANDROID_VR_CLIENT_VERSION,
      ua: ANDROID_VR_UA,
      useCookie: false,
      sendWebOrigin: false,
      useSts: false,
      needsEjs: false,
      cooldownOnLate403: false,
      extraClient: {
        deviceMake: 'Oculus',
        deviceModel: 'Quest 3',
        osName: 'Android',
        osVersion: '12L',
        androidSdkVersion: 32
      },
      resolvedBy: 'innertube-android-vr'
    });

    // 6. Authenticated WEB_SAFARI (rescues live HLS when TVHTML5/WEB_CREATOR omit hlsManifestUrl and guest clients hit bot-check)
    if (cookieHeader) {
      candidates.push({
        key: 'WEB_SAFARI',
        name: 'WEB',
        cid: '1',
        ver: WEB_CLIENT_VERSION,
        ua: VISIONOS_UA,
        useCookie: true,
        sendWebOrigin: true,
        useSts: true,
        needsEjs: true,
        playerVariant: 'tv',
        cooldownOnLate403: true,
        resolvedBy: 'innertube-web-safari-ejs'
      });
    }

    // Fast-path ordering: when candidate[0] requires EJS and its solver is cold, promote the first
    // non-EJS client (VISIONOS) ahead of it while warming EJS in background (matches LocalStreamSolver.ets).
    if (candidates.length >= 2 && candidates[0].needsEjs) {
      const firstVariant = candidates[0].playerVariant || 'tv';
      const warmState = this.playerStates[firstVariant];
      const isWarm = Boolean(this.jsc && warmState && (Date.now() - warmState.savedAt < PLAYER_CACHE_TTL_MS));
      if (!isWarm) {
        this._ensureReady(firstVariant, false).catch(() => {});
        const fastIdx = candidates.findIndex(c => !c.needsEjs && !this._isClientCooledDown(c.key));
        if (fastIdx > 0) {
          const [fastCfg] = candidates.splice(fastIdx, 1);
          candidates.unshift(fastCfg);
        }
      }
    }

    const deadline = Date.now() + RESOLVE_BUDGET_MS;
    const ejsFailedVariants = new Set();
    let triedCookieless = false;
    for (const cfg of candidates) {
      if (this._isClientCooledDown(cfg.key)) {
        continue;
      }
      if (Date.now() >= deadline) {
        if (!cfg.useCookie && !cfg.needsEjs && !triedCookieless) {
          // Allow one fast non-EJS cookieless attempt even if EJS init exhausted the budget.
        } else {
          console.warn(`[FAST_SOLVER] Budget (${RESOLVE_BUDGET_MS}ms) exhausted before ${cfg.key} for ${videoId}`);
          break;
        }
      }
      try {
        let state = null;
        if (cfg.needsEjs) {
          const variant = cfg.playerVariant || 'tv';
          if (ejsFailedVariants.has(variant)) {
            continue;
          }
          try {
            state = await this._ensureReady(variant, false);
          } catch (err) {
            ejsFailedVariants.add(variant);
            console.error(`[FAST_SOLVER_INIT_${cfg.key}_ERR]`, err?.message || err);
            continue;
          }
        }
        if (!cfg.useCookie) {
          triedCookieless = true;
          if (!visitorLoaded) {
            visitorData = await this._ensureVisitorData(false).catch(() => '');
            visitorLoaded = true;
          }
        }
        if (cfg.key === 'VISIONOS' && meta && typeof meta === 'object') {
          meta.visionOsTried = true;
        }
        const remainingMs = Math.max(1200, deadline - Date.now());
        const res = await this._tryInnerTubeClient(cfg, videoId, cappedHeight, cookieHeader, visitorData, state, false, remainingMs);
        if (res && (res.hlsUrl || (res.videoUrl && res.audioUrl) || res.muxedUrl)) {
          this._clearClientCooldown(cfg.key);
          return res;
        }
      } catch (err) {
        console.error(`[FAST_SOLVER_${cfg.key}_ERR]`, videoId, err?.message || err);
      }
    }
    return null;
  }
}
