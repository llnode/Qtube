/**
 * Resolves externally reachable base URLs for qtube-bridge behind shared-domain
 * reverse proxies (e.g. https://domain.com/qtube) as well as root-path and direct IP setups.
 */

export function normalizeForwardedPrefix(rawPrefix) {
  const raw = Array.isArray(rawPrefix) ? rawPrefix[0] : rawPrefix;
  const first = String(raw || '').split(',')[0].trim();
  if (!first) return '';
  const pathOnly = first.split(/[?#\s]/)[0];
  const segments = pathOnly
    .split('/')
    .map((s) => s.trim())
    .filter((s) => s && s !== '.' && s !== '..');
  if (segments.length === 0) return '';
  return `/${segments.join('/')}`;
}

export function buildProxyOrigin(req, {
  publicBaseUrl = '',
  bridgeDomain = '',
  bindHost = '0.0.0.0',
  port = 8788,
  preferBridgeDomainWhenNoForwardedHost = false,
} = {}) {
  const configured = String(publicBaseUrl || '').trim().replace(/\/+$/, '');
  if (configured) {
    return configured;
  }

  const headers = req?.headers || {};
  const cfVisitor = String(headers['cf-visitor'] || '');
  const forwardedProtoRaw = Array.isArray(headers['x-forwarded-proto'])
    ? headers['x-forwarded-proto'][0]
    : headers['x-forwarded-proto'];
  const forwardedProto = String(forwardedProtoRaw || '').split(',')[0].trim().toLowerCase();
  const forwardedHostRaw = Array.isArray(headers['x-forwarded-host'])
    ? headers['x-forwarded-host'][0]
    : headers['x-forwarded-host'];
  const forwardedHost = String(forwardedHostRaw || '').split(',')[0].trim();
  const rawHost = String(headers.host || '').split(',')[0].trim();
  const cleanDomain = String(bridgeDomain || '').trim().replace(/^https?:\/\//i, '').replace(/\/+$/, '');

  let host = forwardedHost || rawHost;
  if (preferBridgeDomainWhenNoForwardedHost && !forwardedHost && cleanDomain) {
    host = cleanDomain;
  }
  if (!host) {
    host = `${bindHost}:${port}`;
  }

  let proto = forwardedProto === 'https' || forwardedProto === 'http' ? forwardedProto : '';
  if (!proto && cfVisitor.includes('"https"')) {
    proto = 'https';
  }
  const hostNoPort = host.replace(/^\[|\]$/g, '').split(':')[0].toLowerCase();
  if (!proto && cleanDomain && hostNoPort === cleanDomain.toLowerCase()) {
    proto = 'https';
  }
  if (!proto) {
    proto = 'http';
  }

  const prefix = normalizeForwardedPrefix(headers['x-forwarded-prefix']);
  return `${proto}://${host}${prefix}`;
}

export function buildMediaProxyUrl(origin, targetUrl, token) {
  const cleanOrigin = String(origin || '').trim().replace(/\/+$/, '');
  return `${cleanOrigin}/api/v1/media/proxy?url=${encodeURIComponent(targetUrl)}&token=${encodeURIComponent(token)}`;
}

export function buildMasterPlaylistUrl(origin, videoId, maxHeight, token) {
  const cleanOrigin = String(origin || '').trim().replace(/\/+$/, '');
  return `${cleanOrigin}/api/v1/stream/${encodeURIComponent(videoId)}/master.m3u8?maxHeight=${maxHeight}&token=${encodeURIComponent(token)}`;
}

export function buildStreamPlayUrl(origin, videoId, data, { maxHeight = 1080, token = '' } = {}) {
  if (!data) return '';
  if (data.isLive && data.hlsUrl) {
    return buildMediaProxyUrl(origin, data.hlsUrl, token);
  }
  if (data.videoIsHls && data.videoUrl) {
    return buildMasterPlaylistUrl(origin, videoId, maxHeight, token);
  }
  if (data.muxedUrl) {
    return buildMediaProxyUrl(origin, data.muxedUrl, token);
  }
  if (data.videoUrl) {
    return buildMediaProxyUrl(origin, data.videoUrl, token);
  }
  return '';
}

export function buildMasterPlaylistContent(origin, data, token) {
  const proxyWrap = (u) => buildMediaProxyUrl(origin, u, token);
  const lines = ['#EXTM3U', '#EXT-X-VERSION:3'];
  if (data?.videoIsHls && data?.videoUrl) {
    if (data.hlsAudioUrl) {
      lines.push(`#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Default",DEFAULT=YES,AUTOSELECT=YES,URI="${proxyWrap(data.hlsAudioUrl)}"`);
      lines.push(`#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x${data.height || 1080},AUDIO="aud"`);
    } else {
      lines.push(`#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x${data.height || 1080}`);
    }
    lines.push(proxyWrap(data.videoUrl));
    return `${lines.join('\n')}\n`;
  }
  if (data?.hlsUrl) {
    lines.push('#EXT-X-STREAM-INF:BANDWIDTH=4000000');
    lines.push(proxyWrap(data.hlsUrl));
    return `${lines.join('\n')}\n`;
  }
  return '';
}
