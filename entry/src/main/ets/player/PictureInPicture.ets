export const PIP_ORIGINS: string[] = ['https://www.youtube.com', 'https://m.youtube.com', 'https://www.youtube-nocookie.com'];

/**
 * Minimal CSS cleanup injected strictly inside YouTube /embed/ pages (both top-level
 * usingDirectPlayer and iframe officialControls) to hide pause "More videos" shelves,
 * endscreen recommendation cards, info-card teasers, paid-content banners, watermark
 * logos, and non-video overlay banner ads while preserving all playback controls,
 * captions, and ad-skip buttons.
 */
export const EMBED_CLEAN_UI_SCRIPT = `
(() => {
  if (!location.pathname.startsWith('/embed/')) return;
  const styleId = 'qtube-embed-clean-style';
  const css = [
    '.ytp-pause-overlay',
    '.ytp-pause-overlay-container',
    '.ytp-scroll-min',
    '.ytp-expand-pause-overlay',
    '.ytp-fullscreen-grid',
    '.ytp-fullscreen-grid-hover-overlay',
    '.ytp-fullscreen-grid-stills-container',
    '.ytp-fullscreen-grid-expand-button',
    '.ytp-endscreen-content',
    '.html5-endscreen',
    '.ytp-videowall-still',
    '.ytp-ce-element',
    '.ytp-ce-covering-overlay',
    '.ytp-cards-teaser',
    '.ytp-cards-button',
    '.ytp-cards-button-title',
    '.ytp-suggested-action',
    '.ytp-suggested-action-badge',
    '.ytp-paid-content-overlay',
    '.ytp-impression-link',
    '.ytp-watermark',
    '.ytp-youtube-button',
    '.ytp-ad-overlay-container',
    '.ytp-ad-image-overlay',
    '.ytp-ad-text-overlay',
    '.ytm-paid-content-overlay',
    '.ytm-pause-overlay',
    '.ytm-endscreen-content',
    'ytm-endscreen-renderer',
    'ytm-companion-ad-renderer',
    'ytm-promoted-sparkles-web-renderer'
  ].join(',') + '{display:none!important;visibility:hidden!important;pointer-events:none!important;}';
  let timer = 0;
  const stop = () => {
    if (timer) {
      clearInterval(timer);
      timer = 0;
    }
  };
  const inject = () => {
    if (document.getElementById(styleId)) {
      stop();
      return true;
    }
    const root = document.head || document.documentElement;
    if (!root) return false;
    const style = document.createElement('style');
    style.id = styleId;
    style.textContent = css;
    root.appendChild(style);
    stop();
    return true;
  };
  if (!inject()) {
    document.addEventListener('DOMContentLoaded', () => {
      inject();
      stop();
    }, { once: true });
    let tries = 0;
    timer = setInterval(() => {
      tries++;
      if (inject() || tries >= 20) {
        stop();
      }
    }, 100);
  }
})();
`;

export const PIP_FRAME_SCRIPT = `
(() => {
  const host = 'https://com.cex.qtube';
  const params = new URLSearchParams(location.search);
  const flags = new URLSearchParams(location.hash.slice(1));
  if (window.parent === window || !location.pathname.startsWith('/embed/') || params.get('origin') !== host) return;
  let sourceLocked = false;
  let refillPauseTimer = 0;
  const send = (status, detail = '') => {
    parent.postMessage({ qtubePip: status, detail }, host);
  };
  const videoTypes = new Map();
  const isOtherVideoCodec = type => typeof type === 'string' &&
    (/^video\\/webm(?:\\s*;|\\s*$)/i.test(type) ||
      /(?:^|[\\s,="'])(?:vp0?[89]|av01|av1)(?=[.\\s,"';]|$)/i.test(type));
  const mp4Relay = flags.has('qtube-mp4');
  if (flags.has('qtube-avc') || mp4Relay) {
    const rejectVideo = type => mp4Relay ? typeof type === 'string' && /^video\\/webm/i.test(type) :
      isOtherVideoCodec(type);
    const mediaSource = window.MediaSource;
    const isTypeSupported = mediaSource?.isTypeSupported;
    if (typeof isTypeSupported === 'function') {
      mediaSource.isTypeSupported = function(type) {
        return !rejectVideo(type) && isTypeSupported.apply(this, arguments);
      };
    }
    const media = HTMLMediaElement.prototype;
    const canPlayType = media.canPlayType;
    media.canPlayType = function(type) {
      return rejectVideo(type) ? '' : canPlayType.apply(this, arguments);
    };
    const capabilities = navigator.mediaCapabilities;
    const decodingInfo = capabilities?.decodingInfo;
    if (typeof decodingInfo === 'function') {
      capabilities.decodingInfo = function(config) {
        if (rejectVideo(config?.video?.contentType)) {
          return Promise.resolve({ supported: false, smooth: false, powerEfficient: false,
            keySystemAccess: null, configuration: config });
        }
        return decodingInfo.apply(this, arguments);
      };
    }
  }
  const reportCodec = () => {
    const avc = [...videoTypes.values()].some(type => /\\bavc[13]\\b/i.test(type));
    if (avc) send('codec', 'avc');
    else if ([...videoTypes.values()].some(type => /\\b(vp09|vp9)\\b/i.test(type))) send('codec', 'vp9');
    else if ([...videoTypes.values()].some(type => /\\b(av01|av1)\\b/i.test(type))) send('codec', 'av1');
    else if ([...videoTypes.values()].some(isOtherVideoCodec)) send('codec', 'other');
  };
  const observeSourceBuffer = (prototype) => {
    if (!prototype || typeof prototype.addSourceBuffer !== 'function') return;
    const add = prototype.addSourceBuffer;
    prototype.addSourceBuffer = function(type) {
      const buffer = add.call(this, type);
      if (/^video\\//i.test(type)) { videoTypes.set(buffer, type); reportCodec(); }
      return buffer;
    };
  };
  observeSourceBuffer(window.MediaSource?.prototype);
  const changeType = window.SourceBuffer?.prototype.changeType;
  if (typeof changeType === 'function') {
    SourceBuffer.prototype.changeType = function(type) {
      changeType.apply(this, arguments);
      if (videoTypes.has(this)) { videoTypes.set(this, type); reportCodec(); }
    };
  }

  const explicitQuality = flags.get('qtube-quality');
  const preferredQuality = explicitQuality || flags.get('qtube-start-quality') || globalThis.qtubePreferredQuality;
  const qualities = ['highres', 'hd2160', 'hd1440', 'hd1080', 'hd720', 'large', 'medium', 'small', 'tiny'];
  let reportedLevels = '';
  let selectedQuality = '';
  function selectQuality() {
    const player = document.getElementById('movie_player');
    if (!player) return;
    const available = player?.getAvailableQualityLevels?.();
    const allowed = qualities.filter(level => Array.isArray(available) && available.includes(level));
    const report = allowed.join(',');
    if (!report) return;
    if (report !== reportedLevels) {
      reportedLevels = report;
      send('qualities', report);
    }
    if (!preferredQuality || preferredQuality === 'auto') return;
    const targetIndex = qualities.indexOf(preferredQuality);
    if (targetIndex < 0) return;
    const selected = explicitQuality ? (allowed.includes(preferredQuality) ? preferredQuality : '') :
      qualities.slice(targetIndex).find(level => allowed.includes(level));
    if (selected && selected !== selectedQuality && typeof player.setPlaybackQualityRange === 'function') {
      try {
        player.setPlaybackQualityRange(selected, selected);
        selectedQuality = selected;
        const searchParams = new URLSearchParams(location.search);
        const start = Number(searchParams.get('start') || searchParams.get('t'));
        if (explicitQuality && !sourceLocked && Number.isFinite(start) && start > 0) {
          player.seekTo?.(start, true);
        }
      } catch (_) {
        // A later media event can retry once the embed is ready.
      }
    }
  }
  let reportedLive = false;
  let reportedAd = false;
  let reportedDuration = 0;
  function reportLive() {
    const player = document.getElementById('movie_player');
    if (!player) return;
    const isAd = player.classList.contains('ad-showing');
    if (isAd !== reportedAd) {
      reportedAd = isAd;
      send('ad', isAd ? '1' : '0');
    }
    if (isAd) return;
    try {
      const response = player.getPlayerResponse?.() || window.ytInitialPlayerResponse;
      const video = player.querySelector('video');
      const data = player.getVideoData?.();
      const live = data?.isLive === true || response?.videoDetails?.isLive === true ||
        response?.microformat?.playerMicroformatRenderer?.liveBroadcastDetails?.isLiveNow === true ||
        video?.duration === Infinity || player.classList.contains('ytp-live');
      const durationSeconds = Number.isFinite(video?.duration) && video.duration > 0 ? video.duration :
        Number(response?.videoDetails?.lengthSeconds) || 0;
      if (!live && durationSeconds > 0 && Math.abs(durationSeconds - reportedDuration) >= 0.5) {
        reportedDuration = durationSeconds;
        send('duration', String(durationSeconds));
      }
      if (live && !reportedLive) {
        reportedLive = true;
        send('live');
      }
    } catch (_) {
      // The player can still be initializing during the first media event.
    }
  }
  addEventListener('loadedmetadata', reportLive, true);
  addEventListener('durationchange', reportLive, true);
  addEventListener('canplay', reportLive, true);
  addEventListener('playing', reportLive, true);

  addEventListener('loadedmetadata', selectQuality, true);
  addEventListener('canplay', selectQuality, true);
  addEventListener('playing', selectQuality, true);

  let armedUntil = 0;
  let starting = false;
  const request = async () => {
    if (starting || document.pictureInPictureElement) return;
    const video = document.querySelector('video');
    if (!video || !video.readyState || video.paused || !document.pictureInPictureEnabled ||
      video.disablePictureInPicture || typeof video.requestPictureInPicture !== 'function') {
      send('fallback', 'unavailable');
      return;
    }
    if (!videoTypes.size || ![...videoTypes.values()].every(type => /\\b(avc[13]|hvc1|hev1)\\b/i.test(type))) {
      send('fallback', videoTypes.size ? 'codec' : 'unknown-codec');
      return;
    }
    if (!navigator.userActivation?.isActive) {
      armedUntil = Date.now() + 5000;
      send('gesture-needed');
      return;
    }
    starting = true;
    try {
      await video.requestPictureInPicture();
      video.addEventListener('leavepictureinpicture', () => send('left'), { once: true });
      send('entered');
    } catch (error) {
      send('fallback', error.name || 'unavailable');
    } finally {
      starting = false;
    }
  };
  addEventListener('message', e => {
    if (e.origin !== host || e.source !== parent) return;
    if (e.data?.qtubePip === 'request') request();
    else if (e.data?.qtubePip === 'idle') {
      sourceLocked = true;
      clearTimeout(refillPauseTimer);
      document.getElementById('movie_player')?.pauseVideo?.();
      document.querySelector('video')?.pause();
    } else if (e.data?.qtubePip === 'seek' && Number.isFinite(e.data.seconds)) {
      const video = document.querySelector('video');
      if (video && Number.isFinite(video.duration)) {
        video.muted = true;
        video.currentTime = e.data.seconds;
        if (e.data.refill) {
          video.play().catch(() => {});
          clearTimeout(refillPauseTimer);
          refillPauseTimer = setTimeout(() => {
            if (sourceLocked) {
              document.getElementById('movie_player')?.pauseVideo?.();
              document.querySelector('video')?.pause();
            }
          }, 1800);
        } else {
          video.pause();
        }
      }
    }
  });
  addEventListener('click', e => {
    if (!(e.isTrusted && Date.now() <= armedUntil)) return;
    armedUntil = 0;
    e.preventDefault();
    e.stopImmediatePropagation();
    request();
  }, true);
  send('ready');
})();
`;
