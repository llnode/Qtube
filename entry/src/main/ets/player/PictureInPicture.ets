export const PIP_ORIGINS: string[] = ['https://www.youtube.com', 'https://m.youtube.com', 'https://www.youtube-nocookie.com'];

export const PIP_FRAME_SCRIPT = `
(() => {
  const host = 'https://com.cex.qtube';
  const params = new URLSearchParams(location.search);
  const flags = new URLSearchParams(location.hash.slice(1));
  const clipId = params.get('v');
  const firstParty = window.parent === window &&
    (location.host === 'www.youtube.com' || location.host === 'm.youtube.com') &&
    location.pathname === '/watch' &&
    /^[A-Za-z0-9_-]{11}$/.test(clipId || '') && flags.get('qtube-source') === clipId;
  if (!firstParty && (window.parent === window || !location.pathname.startsWith('/embed/') || params.get('origin') !== host)) return;
  let sourceLocked = false;
  let refillPauseTimer = 0;
  const local = { live: false, manifest: '', script: '', codec: '', qualities: [], summary: '', sabr: '' };
  const send = (status, detail = '') => {
    if (!firstParty) {
      parent.postMessage({ qtubePip: status, detail }, host);
      return;
    }
    if (status === 'live') local.live = true;
    if (status === 'live-manifest') local.manifest = detail;
    if (status === 'live-player-script') local.script = detail;
    if (status === 'codec') local.codec = detail;
    if (status === 'qualities') local.qualities = detail.split(',');
    if (status === 'format-summary') local.summary = detail;
    if (status === 'sabr-source') local.sabr = detail;
  };
  const videoTypes = new Map();
  const isOtherVideoCodec = type => typeof type === 'string' &&
    (/^video\\/webm(?:\\s*;|\\s*$)/i.test(type) ||
      /(?:^|[\\s,="'])(?:vp0?[89]|av01|av1)(?=[.\\s,"';]|$)/i.test(type));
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
  const preferredQuality = explicitQuality || flags.get('qtube-start-quality') || globalThis.qtubePreferredQuality;
  const qualities = ['highres', 'hd2160', 'hd1440', 'hd1080', 'hd720', 'large', 'medium', 'small', 'tiny'];
  let reportedLevels = '';
  let reportedFormatSummary = '';
  let reportedSabr = '';
  let selectedQuality = '';
  function selectQuality() {
    const player = document.getElementById('movie_player');
    if (!player) return;
    const available = player?.getAvailableQualityLevels?.();
    const videoId = firstParty ? clipId : location.pathname.split('/')[2];
    const responses = [player.getPlayerResponse?.(), window.ytInitialPlayerResponse].filter(candidate =>
      candidate?.videoDetails?.videoId === videoId && candidate?.playabilityStatus?.status === 'OK');
    const countUhd = candidate => candidate.streamingData?.adaptiveFormats?.filter(format =>
      (Number.parseInt(format.qualityLabel) || Math.min(format.width, format.height)) > 1080).length || 0;
    const hasSabr = candidate => candidate.streamingData?.serverAbrStreamingUrl &&
      candidate.playerConfig?.mediaCommonConfig?.mediaUstreamerRequestConfig?.videoPlaybackUstreamerConfig &&
      Array.isArray(candidate.streamingData?.adaptiveFormats);
    const response = responses.filter(hasSabr).sort((a, b) => countUhd(b) - countUhd(a))[0] || responses[0];
    const streaming = response?.streamingData;
    const formats = streaming?.adaptiveFormats;
    const isMp4Format = format => /^video\\/mp4;.*(?:avc[13]|vp09|av01)/i.test(format.mimeType || '');
    const has4320 = Array.isArray(formats) && formats.some(format => isMp4Format(format) &&
      (Number.parseInt(format.qualityLabel) === 4320 || Math.min(format.width, format.height) >= 4320));
    const allowed = qualities.filter(level => Array.isArray(available) && available.includes(level) &&
      (!mp4Relay || level !== 'highres' || has4320));
    const sabrUrl = streaming?.serverAbrStreamingUrl;
    const sabrConfig = response?.playerConfig?.mediaCommonConfig?.mediaUstreamerRequestConfig?.videoPlaybackUstreamerConfig;
    const configClient = window.ytcfg?.get?.('INNERTUBE_CONTEXT')?.client;
    const clientVersion = configClient?.clientVersion || window.ytcfg?.get?.('INNERTUBE_CLIENT_VERSION');
    let playbackNonce = player.getStatsForNerds?.()?.cpn || '';
    if (firstParty && !playbackNonce && sabrUrl) {
      try {
        const allowed = new URL(sabrUrl);
        const mediaRequests = performance.getEntriesByType('resource');
        for (let index = mediaRequests.length - 1; index >= 0; index--) {
          let request;
          try {
            request = new URL(mediaRequests[index].name);
          } catch (_) {
            continue;
          }
          if (request.protocol !== 'https:' || !request.hostname.endsWith('.googlevideo.com') ||
              request.pathname !== '/videoplayback') continue;
          const resourceId = request.searchParams.get('id');
          if (resourceId && allowed.searchParams.get('id') !== resourceId) continue;
          const nonce = request.searchParams.get('cpn');
          if (/^[A-Za-z0-9_-]{16}$/.test(nonce || '')) {
            playbackNonce = nonce;
            break;
          }
        }
      } catch (_) {}
    }
    const sabrIdentity = sabrUrl && Array.isArray(formats) ? JSON.stringify([sabrUrl, playbackNonce,
      formats.map(format => [format.itag, format.width, format.height, format.fps, format.mimeType])]) : '';
    if (nativeSabr && sabrIdentity && sabrConfig && clientVersion && sabrIdentity !== reportedSabr &&
        response?.playabilityStatus?.status === 'OK' && response?.videoDetails?.isLiveContent !== true &&
        !player.classList.contains('ad-showing') && Array.isArray(formats)) {
      const playerScript = [...document.scripts].map(script => script.src)
        .find(src => /^https:\\/\\/(?:www\\.youtube\\.com|m\\.youtube\\.com|www\\.youtube-nocookie\\.com)\\/s\\/player\\/[A-Za-z0-9_./-]+\\/base\\.js$/.test(src)) || '';
      const hasOriginalAudioTag = formats.some(f => f.audioTrack?.id && /\\.4$/i.test(f.audioTrack.id));
      reportedSabr = sabrIdentity;
      send('sabr-source', JSON.stringify({
        videoId: response.videoDetails?.videoId || '',
        playbackNonce,
        clientVersion, visitorData: response.responseContext?.visitorData || configClient?.visitorData,
        userAgent: navigator.userAgent, hl: configClient?.hl, gl: configClient?.gl,
        url: sabrUrl, config: sabrConfig, playerScript,
        formats: formats.map(format => ({
          itag: format.itag, mimeType: format.mimeType, width: format.width, height: format.height, fps: format.fps,
          bitrate: format.bitrate, lastModified: format.lastModified, xtags: format.xtags,
          drc: format.isDrc === true || (typeof format.xtags === 'string' && format.xtags.includes('drc=1')),
          qualityLabel: format.qualityLabel, colorTransfer: format.colorInfo?.transferCharacteristics, contentLength: Number(format.contentLength) || undefined,
          approxDurationMs: Number(format.approxDurationMs) || undefined,
          targetDurationSec: format.targetDurationSec,
          audioTrackId: format.audioTrack?.id,
          isOriginalAudio: format.audioTrack?.id
            ? (hasOriginalAudioTag ? /\\.4$/i.test(format.audioTrack.id) : format.audioTrack?.audioIsDefault)
            : format.audioTrack?.audioIsDefault,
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
      const summary = 'levels=' + (Array.isArray(available) ? available.join(',') : '') + ' high=' + highVariants.join('|') +
        ' direct=' + (formats || []).filter(format => format.url).length +
        ' cipher=' + (formats || []).filter(format => format.signatureCipher || format.cipher).length +
        ' sabr=' + Number(Boolean(sabrUrl)) + ' config=' + Number(Boolean(sabrConfig)) +
        ' client=' + Number(Boolean(clientVersion)) + ' status=' + (response?.playabilityStatus?.status || '-') +
        ' bootstrap=' + Number(Boolean(reportedSabr)) +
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
  let lastManifest = '';
  let requestedMobileManifest = false;
  let playerScriptReported = false;
  function reportPlayerScript() {
    if (playerScriptReported) return;
    const playerScript = [...document.scripts].map(script => script.src)
      .find(src => /^https:\\/\\/(?:www\\.youtube\\.com|m\\.youtube\\.com|www\\.youtube-nocookie\\.com)\\/s\\/player\\/[A-Za-z0-9_./-]+\\/base\\.js$/.test(src));
    if (playerScript) {
      playerScriptReported = true;
      send('live-player-script', playerScript);
    }
  }
  function reportManifest(manifest) {
    if (typeof manifest === 'string' && manifest !== lastManifest &&
        manifest.startsWith('https://manifest.googlevideo.com/api/manifest/hls_')) {
      lastManifest = manifest;
      reportPlayerScript();
      send('live-manifest', manifest);
    }
  }
  async function requestMobileManifest() {
    if (requestedMobileManifest || lastManifest) return;
    const videoId = firstParty ? clipId : location.pathname.split('/')[2];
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
    reportPlayerScript();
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

  if (firstParty) {
    const playerNode = () => document.getElementById('movie_player');
    const media = () => playerNode()?.querySelector('video');
    const sourceActive = () => new URLSearchParams(location.search).get('v') === clipId &&
      !playerNode()?.classList.contains('ad-showing');
    let started = false;
    window.qtubeTakeSabrBootstrap = () => {
      const value = local.sabr;
      local.sabr = '';
      return value;
    };
    window.qtubeIdleSource = () => {
      sourceLocked = true;
      clearTimeout(refillPauseTimer);
      playerNode()?.pauseVideo?.();
      media()?.pause();
    };
    window.qtubeCommitBackground = window.qtubeIdleSource;
    window.qtubeRequestMore = (seconds, refill = false) => {
      if (!sourceLocked || !sourceActive() || !Number.isFinite(seconds)) return;
      const video = media();
      if (video && Number.isFinite(video.duration)) {
        video.muted = true;
        if (!refill) {
          video.pause();
          video.currentTime = seconds;
        } else {
          video.currentTime = seconds;
          video.play().catch(() => {});
          clearTimeout(refillPauseTimer);
          refillPauseTimer = setTimeout(() => {
            if (sourceLocked) {
              playerNode()?.pauseVideo?.();
              media()?.pause();
            }
          }, 1800);
        }
      }
    };
    window.videoLinkPlayer = {
      sourceId: clipId,
      qualitySourceKey: flags.get('qtube-capture') || '',
      state() {
        const node = playerNode();
        const video = media();
        const isAd = node?.classList?.contains('ad-showing') === true;
        if (sourceActive()) {
          selectQuality();
          reportLive();
          if (video && !sourceLocked && !started) {
            started = true;
            video.muted = true;
            video.play().catch(() => { started = false; });
          }
        }
        const ready = !!video?.readyState;
        const response = node?.getPlayerResponse?.() || window.ytInitialPlayerResponse;
        const fallbackDur = response?.videoDetails?.videoId === clipId ? Number(response?.videoDetails?.lengthSeconds) || 0 : 0;
        const duration = !isAd && Number.isFinite(video?.duration) && video.duration > 0 ? video.duration : fallbackDur;
        return { ready, isLive: local.live, adShowing: isAd, liveManifest: local.manifest, livePlayerScript: local.script,
          state: video?.ended ? 0 : !ready ? 3 : video.paused ? 2 : 1,
          seconds: video?.currentTime || 0, duration,
          error: sourceActive() ? video?.error?.code || 0 : 0, rate: video?.playbackRate || 1,
          rates: node?.getAvailablePlaybackRates?.() || [1], captionSize: -9, videoCodec: local.codec,
          qualities: local.qualities, formatSummary: local.summary, sabrBootstrap: local.sabr ? 'ready' : '',
          pipReady: false, pipStatus: '', pipDetail: '', pipSequence: 0 };
      },
      setRate(rate) { if (media()) media().playbackRate = rate; }
    };
    return;
  }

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
