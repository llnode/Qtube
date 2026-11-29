export const PIP_ORIGINS: string[] = ['https://www.youtube.com', 'https://www.youtube-nocookie.com'];

export const PIP_FRAME_SCRIPT = `
(() => {
  const host = 'https://com.cex.qtube';
  if (window.parent === window || !location.pathname.startsWith('/embed/')) return;
  if (new URLSearchParams(location.search).get('origin') !== host) return;
  const send = (status, detail = '') => parent.postMessage({ qtubePip: status, detail }, host);
  const videoTypes = new Map();
  const isOtherVideoCodec = type => typeof type === 'string' &&
    (/^video\\/webm(?:\\s*;|\\s*$)/i.test(type) ||
      /(?:^|[\\s,="'])(?:vp0?[89]|av01|av1)(?=[.\\s,"';]|$)/i.test(type));
  const flags = new URLSearchParams(location.hash.slice(1));
  const mp4Relay = flags.has('qtube-mp4');
  const nativeSabr = flags.has('qtube-sabr');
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
  const preferredQuality = explicitQuality || globalThis.qtubePreferredQuality;
  const qualities = ['highres', 'hd2160', 'hd1440', 'hd1080', 'hd720', 'large', 'medium', 'small', 'tiny'];
  let reportedLevels = '';
  let reportedFormatSummary = '';
  let reportedSabrUrl = '';
  let selectedQuality = '';
  function selectQuality() {
    const player = document.getElementById('movie_player');
    const available = player?.getAvailableQualityLevels?.();
    if (!Array.isArray(available)) return;
    const response = player.getPlayerResponse?.() || window.ytInitialPlayerResponse;
    const streaming = response?.streamingData;
    const formats = streaming?.adaptiveFormats;
    const isMp4Format = format => /^video\\/mp4;.*(?:avc[13]|vp09|av01)/i.test(format.mimeType || '');
    const has4320 = Array.isArray(formats) && formats.some(format => isMp4Format(format) &&
      (Number.parseInt(format.qualityLabel) === 4320 || Math.min(format.width, format.height) >= 4320));
    const allowed = qualities.filter(level => available.includes(level) && (!mp4Relay || level !== 'highres' || has4320));
    const sabrUrl = streaming?.serverAbrStreamingUrl;
    const sabrConfig = response?.playerConfig?.mediaCommonConfig?.mediaUstreamerRequestConfig?.videoPlaybackUstreamerConfig;
    const configClient = window.ytcfg?.get?.('INNERTUBE_CONTEXT')?.client;
    const clientVersion = configClient?.clientVersion || window.ytcfg?.get?.('INNERTUBE_CLIENT_VERSION');
    if (nativeSabr && sabrUrl && sabrConfig && clientVersion && sabrUrl !== reportedSabrUrl &&
        response?.playabilityStatus?.status === 'OK' && response?.videoDetails?.isLiveContent !== true &&
        !player.classList.contains('ad-showing') && Array.isArray(formats)) {
      const playerScript = [...document.scripts].map(script => script.src)
        .find(src => /^https:\\/\\/www\\.youtube\\.com\\/s\\/player\\/[A-Za-z0-9_./-]+\\/base\\.js$/.test(src)) || '';
      reportedSabrUrl = sabrUrl;
      send('sabr-source', JSON.stringify({
        videoId: response.videoDetails?.videoId || '',
        playbackNonce: player.getStatsForNerds?.()?.cpn || '',
        clientVersion, visitorData: response.responseContext?.visitorData || configClient?.visitorData,
        url: sabrUrl, config: sabrConfig, playerScript,
        formats: formats.map(format => ({
          itag: format.itag, mimeType: format.mimeType, width: format.width, height: format.height, fps: format.fps,
          bitrate: format.bitrate, lastModified: format.lastModified, xtags: format.xtags,
          qualityLabel: format.qualityLabel, colorTransfer: format.colorInfo?.transferCharacteristics, contentLength: Number(format.contentLength) || undefined,
          approxDurationMs: Number(format.approxDurationMs) || undefined,
          targetDurationSec: format.targetDurationSec,
          audioTrackId: format.audioTrack?.id, isOriginalAudio: format.audioTrack?.audioIsDefault,
          isAudio: /^audio\\//i.test(format.mimeType || ''), isVideo: /^video\\//i.test(format.mimeType || '')
        }))
      }));
    }
    if (nativeSabr && globalThis.qtubeLogTvFormats) {
      const highVariants = (Array.isArray(formats) ? formats : []).filter(format => {
        const height = Number.parseInt(format.qualityLabel) || Math.min(format.width, format.height);
        return height > 1080 && /^video\\/(mp4|webm);/i.test(format.mimeType || '');
      }).map(format => (format.qualityLabel || String(format.height)) + ':' + format.mimeType)
        .filter((variant, index, all) => all.indexOf(variant) === index).slice(0, 12);
      const summary = 'levels=' + available.join(',') + ' high=' + highVariants.join('|') +
        ' direct=' + (formats || []).filter(format => format.url).length +
        ' cipher=' + (formats || []).filter(format => format.signatureCipher || format.cipher).length +
        ' sabr=' + Number(Boolean(sabrUrl)) + ' config=' + Number(Boolean(sabrConfig)) +
        ' client=' + Number(Boolean(clientVersion)) + ' status=' + (response?.playabilityStatus?.status || '-') +
        ' bootstrap=' + Number(Boolean(reportedSabrUrl)) +
        ' av1mp4=' + Number(window.MediaSource?.isTypeSupported('video/mp4; codecs="av01.0.12M.10"')) +
        ' vp9mp4=' + Number(window.MediaSource?.isTypeSupported('video/mp4; codecs="vp09.02.51.10"'));
      if (summary !== reportedFormatSummary) {
        reportedFormatSummary = summary;
        send('format-summary', summary);
      }
    }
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
        const start = Number(new URLSearchParams(location.search).get('start'));
        if (explicitQuality && start > 0) {
          player.seekTo?.(start, true);
        }
      } catch (_) {
        // A later media event can retry once the embed is ready.
      }
    }
  }
  let reportedLive = false;
  let lastManifest = '';
  let requestedMobileManifest = false;
  function reportManifest(manifest) {
    if (typeof manifest === 'string' && manifest !== lastManifest &&
        manifest.startsWith('https://manifest.googlevideo.com/api/manifest/hls_')) {
      lastManifest = manifest;
      const playerScript = [...document.scripts].map(script => script.src)
        .find(src => /^https:\\/\\/www\\.youtube\\.com\\/s\\/player\\/[A-Za-z0-9_./-]+\\/base\\.js$/.test(src));
      if (playerScript) send('live-player-script', playerScript);
      send('live-manifest', manifest);
    }
  }
  async function requestMobileManifest() {
    if (requestedMobileManifest || lastManifest) return;
    const videoId = location.pathname.split('/')[2];
    if (!/^[A-Za-z0-9_-]{11}$/.test(videoId)) return;
    const config = window.ytcfg;
    const clientVersion = config?.get?.('INNERTUBE_CONTEXT_CLIENT_VERSION') ||
      config?.get?.('INNERTUBE_CLIENT_VERSION');
    if (!clientVersion) return;
    requestedMobileManifest = true;
    const context = config?.get?.('INNERTUBE_CONTEXT');
    const client = {
      clientName: 'MWEB', clientVersion,
      hl: context?.client?.hl || 'en', gl: context?.client?.gl || 'US',
      visitorData: context?.client?.visitorData || config?.get?.('VISITOR_DATA') || undefined
    };
    const playback = { html5Preference: 'HTML5_PREF_WANTS' };
    const timestamp = Number(config?.get?.('STS'));
    if (Number.isInteger(timestamp) && timestamp > 0) playback.signatureTimestamp = timestamp;
    try {
      const result = await fetch('/youtubei/v1/player?prettyPrint=false', {
        method: 'POST',
        credentials: 'omit',
        headers: {
          'Content-Type': 'application/json', 'X-YouTube-Client-Name': '2',
          'X-YouTube-Client-Version': clientVersion
        },
        body: JSON.stringify({ context: { client }, videoId,
          playbackContext: { contentPlaybackContext: playback } })
      });
      if (!result.ok) return;
      const response = await result.json();
      if (response.playabilityStatus?.status === 'OK') {
        reportManifest(response.streamingData?.hlsManifestUrl);
      }
    } catch (_) {
      // Keep the existing source active for segment collection.
    }
  }
  function reportLive() {
    const player = document.getElementById('movie_player');
    if (!player || player.classList.contains('ad-showing')) return;
    try {
      const response = player.getPlayerResponse?.() || window.ytInitialPlayerResponse;
      const video = player.querySelector('video');
      const data = player.getVideoData?.();
      const live = data?.isLive === true || response?.videoDetails?.isLive === true ||
        response?.microformat?.playerMicroformatRenderer?.liveBroadcastDetails?.isLiveNow === true ||
        video?.duration === Infinity || player.classList.contains('ytp-live');
      const manifest = response?.streamingData?.hlsManifestUrl || window.ytInitialPlayerResponse?.streamingData?.hlsManifestUrl;
      if (live && !reportedLive) {
        reportedLive = true;
        send('live');
      }
      if (reportedLive || data?.isLiveContent === true || response?.videoDetails?.isLiveContent === true) {
        reportManifest(manifest);
      }
      if (reportedLive && !lastManifest) {
        for (const resource of performance.getEntriesByType('resource')) {
          reportManifest(resource.name);
          if (lastManifest) break;
        }
        requestMobileManifest();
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
    if (e.origin === host && e.source === parent && e.data?.qtubePip === 'request') request();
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
