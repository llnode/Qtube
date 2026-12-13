import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import crypto from 'node:crypto';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';

const execFileAsync = promisify(execFile);

const TV_UA = 'Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version';
const TV_CLIENT_VERSION = '5.20251105';
const WEB_UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36';
const WEB_CREATOR_VERSION = '1.20260401.00.00';
const IOS_UA = 'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)';
const IOS_CLIENT_VERSION = '20.10.4';
const PLAYER_CACHE_TTL_MS = 6 * 60 * 60 * 1000; // 6 hours
const CLIENT_COOLDOWN_MS = 10 * 60 * 1000; // Skip a bot-flagged/unplayable client for 10 min

function buildFullSapisidAuth(cookieHeader) {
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

export class FastTvSolver {
  constructor(dataDir) {
    this.dataDir = dataDir;
    this.ejsLibPath = path.join(dataDir, 'ejs_lib.js');
    this.ejsCorePath = path.join(dataDir, 'ejs_core.js');
    this.playerCachePath = path.join(dataDir, 'tv_player_cache.json');
    this.jsc = null;
    this.playerState = null; // { playerPath, sts, preprocessedPlayer, savedAt }
    this.initPromise = null;
    this.clientCooldownUntil = new Map(); // clientName -> epochMs
  }

  warmup() {
    this._ensureReady(false).catch((err) => {
      console.error('[FAST_TV_WARMUP_ERR]', err?.message || err);
    });
  }

  isReady() {
    return Boolean(this.jsc && this.playerState?.preprocessedPlayer);
  }

  _isClientCooledDown(name) {
    return Date.now() < (this.clientCooldownUntil.get(name) || 0);
  }

  _coolDownClient(name, reason = '') {
    this.clientCooldownUntil.set(name, Date.now() + CLIENT_COOLDOWN_MS);
    console.warn(`[FAST_SOLVER] Cooling down ${name} for 10m (${reason})`);
  }

  async _ensureEjsScripts() {
    if (this.jsc) return this.jsc;
    if (!fs.existsSync(this.ejsLibPath) || !fs.existsSync(this.ejsCorePath)) {
      const py = [
        'import zipfile, sys',
        'with zipfile.ZipFile("/usr/local/bin/yt-dlp") as z:',
        '  open(sys.argv[1], "wb").write(z.read("yt_dlp_ejs/yt/solver/lib.min.js"))',
        '  open(sys.argv[2], "wb").write(z.read("yt_dlp_ejs/yt/solver/core.min.js"))'
      ].join('\n');
      await execFileAsync('python3', ['-c', py, this.ejsLibPath, this.ejsCorePath], { timeout: 15_000 });
    }
    const libCode = fs.readFileSync(this.ejsLibPath, 'utf8');
    const coreCode = fs.readFileSync(this.ejsCorePath, 'utf8');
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
  }

  async _discoverTvPlayerPath() {
    try {
      const resp = await fetch('https://www.youtube.com/tv', {
        headers: { 'User-Agent': TV_UA },
        signal: AbortSignal.timeout(10_000)
      });
      if (resp.ok) {
        const html = await resp.text();
        const m = /(\/s\/player\/[0-9a-f]{8}\/[^"'<> ]*tv-player[^"'<> ]*\.js)/.exec(html) ||
          /(\/s\/player\/[0-9a-f]{8}\/[^"'<> ]+\.js)/.exec(html);
        if (m && m[1]) return m[1];
      }
    } catch (_) {}
    const iframeResp = await fetch('https://www.youtube.com/iframe_api', { signal: AbortSignal.timeout(10_000) });
    const txt = await iframeResp.text();
    const m2 = /\/s\/player\/([0-9a-f]{8})\//.exec(txt) || /([0-9a-f]{8})\/www-widgetapi/.exec(txt);
    const id = m2 ? m2[1] : 'b6fad11a';
    return `/s/player/${id}/tv-player-ias.vflset/tv-player-ias.js`;
  }

  async _ensureReady(forceRefresh = false) {
    if (!forceRefresh && this.jsc && this.playerState && (Date.now() - this.playerState.savedAt < PLAYER_CACHE_TTL_MS)) {
      return this.playerState;
    }
    if (this.initPromise && !forceRefresh) {
      return await this.initPromise;
    }
    const task = (async () => {
      const t0 = Date.now();
      const solve = await this._ensureEjsScripts();

      // Load disk-cached preprocessed player instantly across container restarts
      if (!forceRefresh && !this.playerState && fs.existsSync(this.playerCachePath)) {
        try {
          const parsed = JSON.parse(fs.readFileSync(this.playerCachePath, 'utf8'));
          if (parsed?.preprocessedPlayer && parsed?.sts > 0 && (Date.now() - Number(parsed.savedAt || 0) < PLAYER_CACHE_TTL_MS)) {
            this.playerState = parsed;
            console.log(`[FAST_TV] Loaded cached player ${parsed.playerPath} sts=${parsed.sts} in ${Date.now() - t0}ms`);
            return this.playerState;
          }
        } catch (_) {}
      }

      const playerPath = await this._discoverTvPlayerPath();
      const playerResp = await fetch(`https://www.youtube.com${playerPath}`, {
        headers: { 'User-Agent': TV_UA },
        signal: AbortSignal.timeout(15_000)
      });
      if (!playerResp.ok) {
        throw new Error(`Player JS fetch failed: HTTP ${playerResp.status}`);
      }
      const playerJs = await playerResp.text();
      const stsMatch = /signatureTimestamp:(\d+)/.exec(playerJs);
      const sts = stsMatch ? Number(stsMatch[1]) : 0;
      const pre = solve({
        type: 'player',
        player: playerJs,
        requests: [],
        output_preprocessed: true
      });
      if (!pre?.preprocessed_player) {
        throw new Error('EJS player preprocessing returned empty output');
      }
      const state = {
        playerPath,
        sts,
        preprocessedPlayer: pre.preprocessed_player,
        savedAt: Date.now()
      };
      this.playerState = state;
      try {
        fs.writeFileSync(this.playerCachePath, JSON.stringify(state), 'utf8');
      } catch (_) {}
      console.log(`[FAST_TV] Preprocessed ${playerPath} sts=${sts} in ${Date.now() - t0}ms`);
      return state;
    })().finally(() => {
      this.initPromise = null;
    });
    this.initPromise = task;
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
      if (oldN && nMap[oldN]) {
        item.u.searchParams.set('n', nMap[oldN]);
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
    const isLive = Boolean(vdInfo.isLive || (vdInfo.isLiveContent && Number(vdInfo.lengthSeconds || 0) === 0));
    const hlsUrl = isLive ? this._decipherHlsUrl(String(sd.hlsManifestUrl || ''), state?.preprocessedPlayer || '') : '';

    const adaptive = this._decipherFormats(Array.isArray(sd.adaptiveFormats) ? sd.adaptiveFormats : [], state?.preprocessedPlayer || '');
    const muxed = this._decipherFormats(Array.isArray(sd.formats) ? sd.formats : [], state?.preprocessedPlayer || '');

    // Prefer original audio track (not auto-dubbed) & mp4a AAC for instant hardware compatibility
    const audioList = adaptive
      .filter(f => f?.url && typeof f.mimeType === 'string' && f.mimeType.startsWith('audio/'))
      .sort((a, b) => {
        const aDefault = a.audioTrack?.audioIsDefault ? 2 : (a.audioTrack ? 0 : 1);
        const bDefault = b.audioTrack?.audioIsDefault ? 2 : (b.audioTrack ? 0 : 1);
        if (aDefault !== bDefault) return bDefault - aDefault;
        const aMp4 = a.mimeType.startsWith('audio/mp4') ? 1 : 0;
        const bMp4 = b.mimeType.startsWith('audio/mp4') ? 1 : 0;
        if (aMp4 !== bMp4) return bMp4 - aMp4;
        return Number(b.bitrate || 0) - Number(a.bitrate || 0);
      });
    const bestAudio = audioList[0] || null;

    const videoByHeight = new Map();
    for (const f of adaptive) {
      if (!f?.url || typeof f.mimeType !== 'string' || !f.mimeType.startsWith('video/') || !f.height) continue;
      const h = Number(f.height);
      const isAvc = /avc1/i.test(f.mimeType);
      const isMp4 = f.mimeType.startsWith('video/mp4');
      const score = (isAvc ? 20000 : 0) + (isMp4 ? 5000 : 0) + Number(f.fps || 30) * 10 + Number(f.bitrate || 0) / 10000;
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

    const chosen = qualityList.find(q => q.height <= cappedHeight) || qualityList[qualityList.length - 1] || null;
    if (!hlsUrl && !chosen?.videoUrl && !bestMuxed?.url) {
      return null;
    }

    const width = Number(chosen?.width || 0);
    const height = Number(chosen?.height || bestMuxed?.height || 0);
    const aspect = width > 0 && height > 0 ? width / height : (16 / 9);

    return {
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
      resolvedBy,
      resolvedAt: Date.now()
    };
  }

  async _tryInnerTubeClient(clientCfg, videoId, cappedHeight, cookieHeader, state, retried = false) {
    if (this._isClientCooledDown(clientCfg.key)) {
      return null;
    }
    const headers = {
      'Content-Type': 'application/json',
      'User-Agent': clientCfg.ua,
      'Origin': 'https://www.youtube.com',
      'X-Origin': 'https://www.youtube.com',
      'Referer': 'https://www.youtube.com/',
      'X-YouTube-Client-Name': clientCfg.cid,
      'X-YouTube-Client-Version': clientCfg.ver
    };
    if (clientCfg.useCookie && cookieHeader) {
      headers['Cookie'] = cookieHeader;
      const auth = buildFullSapisidAuth(cookieHeader);
      if (auth) headers['Authorization'] = auth;
      headers['X-Goog-AuthUser'] = '0';
    }
    const body = {
      videoId,
      context: {
        client: {
          clientName: clientCfg.name,
          clientVersion: clientCfg.ver,
          hl: 'en',
          gl: 'US',
          ...(clientCfg.extraClient || {})
        }
      },
      contentCheckOk: true,
      racyCheckOk: true
    };
    if (clientCfg.useSts && state?.sts > 0) {
      body.playbackContext = {
        contentPlaybackContext: { signatureTimestamp: state.sts }
      };
    }

    const resp = await fetch('https://www.youtube.com/youtubei/v1/player?prettyPrint=false', {
      method: 'POST',
      headers,
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(8_000)
    });
    if (!resp.ok) {
      return null;
    }
    const data = await resp.json();
    const status = data?.playabilityStatus?.status;
    if (status !== 'OK') {
      const reason = String(data?.playabilityStatus?.reason || status || '');
      if (/not a bot|page needs to be reloaded/i.test(reason)) {
        this._coolDownClient(clientCfg.key, reason.slice(0, 60));
      }
      return null;
    }
    try {
      return this._buildStreamResult(videoId, data, cappedHeight, clientCfg.resolvedBy, clientCfg.needsEjs ? state : null);
    } catch (err) {
      if (clientCfg.needsEjs && !retried) {
        const freshState = await this._ensureReady(true);
        return await this._tryInnerTubeClient(clientCfg, videoId, cappedHeight, cookieHeader, freshState, true);
      }
      throw err;
    }
  }

  async resolve(videoId, cappedHeight = 1080, cookieHeader = '') {
    let state = null;
    try {
      state = await this._ensureReady(false);
    } catch (err) {
      console.error('[FAST_SOLVER_INIT_ERR]', err?.message || err);
    }

    const candidates = [];
    if (cookieHeader) {
      // 1. Authenticated WEB_CREATOR (~55-175ms, full 4K/Shorts/account access + EJS n-param decipher)
      candidates.push({
        key: 'WEB_CREATOR',
        name: 'WEB_CREATOR',
        cid: '62',
        ver: WEB_CREATOR_VERSION,
        ua: WEB_UA,
        useCookie: true,
        useSts: true,
        needsEjs: true,
        resolvedBy: 'innertube-web-creator-ejs'
      });
    }
    // 2. Cookieless IOS (~95ms, direct HTTP 206 URLs without JS n-param challenge; works even signed out)
    candidates.push({
      key: 'IOS',
      name: 'IOS',
      cid: '5',
      ver: IOS_CLIENT_VERSION,
      ua: IOS_UA,
      useCookie: false,
      useSts: false,
      needsEjs: false,
      extraClient: {
        deviceModel: 'iPhone16,2',
        osName: 'iPhone',
        osVersion: '18.3.2.22D82'
      },
      resolvedBy: 'innertube-ios'
    });
    if (cookieHeader && state) {
      // 3. Authenticated TVHTML5 + EJS fallback (auto-skipped for 10m if YouTube flags reload/bot)
      candidates.push({
        key: 'TVHTML5',
        name: 'TVHTML5',
        cid: '7',
        ver: TV_CLIENT_VERSION,
        ua: TV_UA,
        useCookie: true,
        useSts: true,
        needsEjs: true,
        resolvedBy: 'innertube-tv-ejs'
      });
    }

    for (const cfg of candidates) {
      try {
        const res = await this._tryInnerTubeClient(cfg, videoId, cappedHeight, cookieHeader, state);
        if (res && (res.hlsUrl || (res.videoUrl && res.audioUrl) || res.muxedUrl)) {
          return res;
        }
      } catch (err) {
        console.error(`[FAST_SOLVER_${cfg.key}_ERR]`, videoId, err?.message || err);
      }
    }
    return null;
  }
}
