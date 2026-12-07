import { STREAM_QUALITIES } from './PlaybackPreferences';

export interface PlayerState {
  ready: boolean;
  isLive?: boolean;
  adShowing?: boolean;
  liveManifest?: string;
  livePlayerScript?: string;
  state: number;
  seconds: number;
  duration: number;
  error: number;
  rate: number;
  rates: number[];
  captionSize: number;
  pipReady: boolean;
  videoCodec: string;
  qualities?: string[];
  formatSummary?: string;
  sabrBootstrap?: string;
  pipStatus: string;
  pipDetail: string;
  pipSequence: number;
}

export const READ_PLAYER = 'JSON.stringify(window.videoLinkPlayer?.state() || null)';

export function decodePlayer(value: string): PlayerState | undefined {
  try {
    const body = value.startsWith('"') ? JSON.parse(value) as string : value;
    return (JSON.parse(body) as PlayerState | null) ?? undefined;
  } catch (_) {
    return undefined;
  }
}

export function playerPage(id: string, host: string, origin: string, officialControls: boolean,
  start: number, autoplay: boolean, enableCaptions: boolean, preferAvc: boolean, sourceOnly: boolean = false, locale: string = '',
  quality: string = '', desiredPosition: number = 0, fileDownload: boolean = false,
  tvMp4Relay: boolean = false, nativeSabr: boolean = false, startupQuality: string = ''): string {
  const requestedHeight = Number.parseInt(STREAM_QUALITIES.find(option => option.value === quality)?.label || '0');
  const flags: string[] = [];
  if (tvMp4Relay) {
    flags.push('qtube-mp4');
  } else if (preferAvc) {
    flags.push('qtube-avc');
  } else if (sourceOnly) {
    flags.push('qtube-mp4');
  }
  if (nativeSabr) {
    flags.push('qtube-sabr');
  }
  if (quality) {
    flags.push('qtube-quality=' + encodeURIComponent(quality));
  }
  if (startupQuality) {
    flags.push('qtube-start-quality=' + encodeURIComponent(startupQuality));
  }
  const src = host + '/embed/' + id + '?enablejsapi=1&amp;playsinline=1&amp;origin=' +
    encodeURIComponent(origin) + '&amp;start=' + Math.floor(start).toString() +
    '&amp;autoplay=' + (sourceOnly || autoplay ? '1' : '0') + (sourceOnly ? '&amp;mute=1' : '') +
    '&amp;controls=' + (officialControls ? '1' : '0') +
    '&amp;fs=' + (officialControls ? '1' : '0') + (enableCaptions ? '&amp;cc_load_policy=1' : '') +
    (locale ? '&amp;' + locale.replace(/&/g, '&amp;') : '') + (flags.length ? '#' + flags.join('&amp;') : '');
  return `<!doctype html>
<html><head><meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="strict-origin-when-cross-origin">
<style>html,body,iframe{width:100%;height:100%;margin:0;border:0;display:block;background:#000}body{overflow:hidden}</style></head>
<body><iframe id="player" src="${src}" title="YouTube" allow="autoplay; encrypted-media; picture-in-picture; fullscreen"
  referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe>
<script>
window.qtubeRequestedVideoHeight = ${requestedHeight};
window.qtubeTvMp4Relay = ${tvMp4Relay};
window.qtubeRequestedVideoStart = ${desiredPosition};
window.qtubeFileDownload = ${fileDownload};
const iframe = document.getElementById('player');
const embedHost = ${JSON.stringify(host)};
let qualities = [];
let formatSummary = '';
let sabrBootstrap = '';
window.qtubeTakeSabrBootstrap = () => {
  const value = sabrBootstrap;
  sabrBootstrap = '';
  return value;
};
let isLive = false, adShowing = false, liveManifest = '', livePlayerScript = '', iframeDuration = 0;
let videoCodec = '', pipReady = false, pipStatus = '', pipDetail = '', pipSequence = 0;
const allowedHosts = new Set([embedHost, 'https://www.youtube.com', 'https://m.youtube.com', 'https://www.youtube-nocookie.com']);
window.addEventListener('message', event => {
  if (event.source !== iframe.contentWindow || !allowedHosts.has(event.origin)) return;
  const status = event.data?.qtubePip;
  if (status === 'live') {
    isLive = true;
    window.qtubeLiveRelay = true;
  } else if (status === 'ad') {
    adShowing = event.data.detail === '1';
  } else if (status === 'duration') {
    const parsed = Number(event.data.detail);
    if (Number.isFinite(parsed) && parsed > 0) iframeDuration = parsed;
  } else if (status === 'live-manifest' && typeof event.data.detail === 'string') {
    liveManifest = event.data.detail;
  } else if (status === 'live-player-script' && typeof event.data.detail === 'string') {
    livePlayerScript = event.data.detail;
  } else if (status === 'codec') {
    videoCodec = ['avc', 'vp9', 'av1'].includes(event.data.detail) ? event.data.detail : 'other';
  } else if (status === 'qualities' && typeof event.data.detail === 'string') {
    qualities = event.data.detail.split(',');
  } else if (status === 'format-summary' && typeof event.data.detail === 'string') {
    formatSummary = event.data.detail.slice(0, 1300);
  } else if (status === 'sabr-source' && typeof event.data.detail === 'string' && event.data.detail.length <= 65536) {
    sabrBootstrap = event.data.detail;
  } else if (status === 'ready') {
    pipReady = true;
  } else if (['entered','left','fallback','gesture-needed'].includes(status)) {
    pipStatus = status;
    pipDetail = typeof event.data.detail === 'string' ? event.data.detail : '';
    pipSequence++;
  }
});
const sourceOnly = ${sourceOnly};
let sourceViewportLocked = false;
window.qtubeIdleSource = () => {
  if (sourceOnly && !sourceViewportLocked) {
    sourceViewportLocked = true;
    if (ready) player.pauseVideo();
    iframe.contentWindow?.postMessage({ qtubePip: 'idle' }, embedHost);
  }
};
const fitPlayer = () => {
  if (sourceViewportLocked) return;
  const w = document.documentElement.clientWidth, h = document.documentElement.clientHeight;
  if (!w || !h) return;
  // Preserve the embed's viewport when the visible in-app player becomes smaller.
  const scale = Math.min(1, w / 200, h / 200);
  iframe.style.width = Math.ceil(w / scale) + 'px';
  iframe.style.height = Math.ceil(h / scale) + 'px';
  iframe.style.transformOrigin = 'top left';
  iframe.style.transform = 'scale(' + scale + ')';
};
window.addEventListener('resize', fitPlayer);
fitPlayer();
let player, ready = false, error = 0;
let sourcePlaybackTimer;
window.qtubeSeekSourceForQuality = seconds => {
  if (sourceOnly && ready && !sourceViewportLocked && Number.isFinite(seconds)) {
    player.mute();
    player.seekTo(seconds, true);
  }
};
window.qtubeRequestMore = (seconds, refill = false) => {
  if (!sourceViewportLocked && !document.getElementById('qtubeNativeRelay')) return;
  if (!ready) {
    iframe.contentWindow?.postMessage({ qtubePip: 'seek', seconds, refill }, embedHost);
    return;
  }
  player.mute();
  if (sourceOnly && !refill) {
    player.pauseVideo();
    player.seekTo(seconds, true);
    return;
  }
  player.seekTo(seconds, true);
  if (refill && sourceViewportLocked) {
    player.playVideo();
    clearTimeout(sourcePlaybackTimer);
    sourcePlaybackTimer = setTimeout(() => {
      if (sourceViewportLocked) player.pauseVideo();
    }, 1800);
  }
};
let foregroundPlayer, handoffTimer;
window.qtubeStartRelay = url => {
  if (!ready || document.getElementById('qtubeNativeRelay')) return false;
  const previous = window.videoLinkPlayer;
  foregroundPlayer = previous;
  const video = document.createElement('video');
  video.id = 'qtubeNativeRelay';
  video.playsInline = true;
  video.autoplay = true;
  video.style.cssText = 'position:absolute;inset:0;width:100%;height:100%;background:#000';
  window.videoLinkPlayer = {
    ...previous,
    state() {
      const old = previous.state();
      const state = video.ended ? 0 : video.readyState < 2 ? 3 : video.paused ? 2 : 1;
      return {...old, ready: video.readyState >= 2, state, seconds: video.currentTime, error: video.error?.code || 0};
    },
    toggle() { return this.setPlaying(video.paused); },
    setPlaying(playing) { if (playing) video.play().catch(() => {}); else video.pause(); return true; },
    seek(seconds) { video.currentTime = seconds; return true; }
  };
  document.body.append(video);
  video.src = url;
  video.play().catch(() => {});
  handoffTimer = setTimeout(() => {
    if (document.hidden && document.getElementById('qtubeNativeRelay') === video &&
        player.getPlayerState() === 2 && !player.isMuted()) player.playVideo();
  }, 160);
  return true;
};
window.qtubeCommitBackground = (nativeSurface = false) => {
  clearTimeout(handoffTimer);
  if (nativeSurface) {
    sourceViewportLocked = true;
    iframe.contentWindow?.postMessage({ qtubePip: 'idle' }, embedHost);
  }
  if (!ready || (!nativeSurface && !document.getElementById('qtubeNativeRelay'))) return false;
  sourceViewportLocked = nativeSurface;
  player.mute();
  player.pauseVideo();
  return true;
};
window.qtubePrepareForeground = (seconds, playing) => {
  clearTimeout(handoffTimer);
  if (!foregroundPlayer || !ready) return false;
  player.mute();
  player.seekTo(seconds, true);
  if (playing) player.playVideo();
  else player.pauseVideo();
  return true;
};
window.qtubeCommitForeground = (seconds, playing) => {
  if (!foregroundPlayer || !ready) return false;
  const state = player.getPlayerState();
  if ((playing ? state !== 1 : state !== 2 && state !== 5) ||
      Math.abs(player.getCurrentTime() - seconds) > 2) return false;
  window.qtubeRollingProbe?.restart(seconds);
  window.videoLinkPlayer = foregroundPlayer;
  foregroundPlayer = undefined;
  player.unMute();
  document.getElementById('qtubeNativeRelay')?.remove();
  return true;
};
window.qtubeRelayDuration = () => ready ? player.getDuration() : 0;
window.qtubeRelayTime = () => document.getElementById('qtubeNativeRelay')?.currentTime || 0;
window.qtubeStopRelay = () => {
  clearTimeout(handoffTimer);
  const video = document.getElementById('qtubeNativeRelay');
  const time = video?.currentTime || 0;
  video?.remove();
  return time;
};
const supportsCaptionSize = () => ready && Boolean(player.getOptions?.('captions')?.includes('fontSize'));
window.videoLinkPlayer = {
  state() {
    const apiDuration = (!adShowing && ready) ? (player.getDuration() || 0) : 0;
    return { ready, isLive, adShowing, liveManifest, livePlayerScript, state: ready ? player.getPlayerState() : -1,
      seconds: ready ? player.getCurrentTime() || 0 : 0,
      duration: apiDuration || iframeDuration, error,
      rate: ready ? player.getPlaybackRate() || 1 : 1, rates: ready ? player.getAvailablePlaybackRates() : [1],
      captionSize: supportsCaptionSize() ? player.getOption('captions', 'fontSize') ?? 0 : -9,
      videoCodec, qualities, formatSummary, sabrBootstrap: sabrBootstrap ? 'ready' : '',
      pipReady, pipStatus, pipDetail, pipSequence };
  },
  requestPip() {
    iframe.contentWindow?.postMessage({ qtubePip: 'request' }, embedHost);
  },
  toggle() {
    if (!ready) return false;
    const state = player.getPlayerState();
    if (state === 1 || state === 3) player.pauseVideo();
    else player.playVideo();
    return true;
  },
  setPlaying(playing) {
    if (!ready) return false;
    const state = player.getPlayerState();
    if (playing && state !== 1 && state !== 3 && state !== 0) player.playVideo();
    if (!playing && (state === 1 || state === 3)) player.pauseVideo();
    return true;
  },
  setCaptionSize(size) {
    if (!supportsCaptionSize() || !Number.isInteger(size) || size < -1 || size > 3) return false;
    player.setOption('captions', 'fontSize', size);
    return true;
  },
  setRate(rate) {
    if (!ready || !player.getAvailablePlaybackRates().includes(rate)) return false;
    player.setPlaybackRate(rate);
    return true;
  },
  seek(seconds) {
    if (!ready) return false;
    player.seekTo(seconds, true);
    return true;
  }
};
window.onYouTubeIframeAPIReady = () => {
  player = new YT.Player('player', {events: {
    onReady: () => {
      ready = true;
      if (sourceOnly) {
        player.mute();
        if (sourceViewportLocked) player.pauseVideo();
        else player.playVideo();
      }
    },
    onError: event => { error = event.data; }
  }});
};
</script><script src="https://www.youtube.com/iframe_api"></script></body></html>`;
}
