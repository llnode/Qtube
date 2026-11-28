export interface PlaybackSample {
  width: number;
  height: number;
  position: number;
  playing: boolean;
  total: number;
  dropped: number;
  videoError: number;
  playerError: string;
}

export const SAMPLE_SCRIPT: string = `
(() => {
  if (location.origin !== 'https://www.youtube.com' || !location.pathname.startsWith('/embed/')) return '';
  const v = document.querySelector('#movie_player video') || document.querySelector('video');
  const q = v?.getVideoPlaybackQuality?.();
  const error = document.querySelector('.ytp-error-content-wrap');
  const errorText = error && error.getClientRects().length ? (error.textContent || '').trim().slice(0, 160) : '';
  return JSON.stringify({
    width: v?.videoWidth || 0, height: v?.videoHeight || 0, position: v?.currentTime || 0,
    playing: Boolean(v && !v.paused && !v.ended && v.readyState >= 2 && !document.querySelector('.ad-showing')),
    total: q?.totalVideoFrames ?? -1, dropped: q?.droppedVideoFrames ?? -1,
    videoError: v?.error?.code || 0, playerError: errorText,
  });
})()
`;

export function decodeSample(result: string): PlaybackSample | undefined {
  if (!result) {
    return undefined;
  }
  try {
    const text = result.startsWith('"') ? JSON.parse(result) as string : result;
    return text ? JSON.parse(text) as PlaybackSample : undefined;
  } catch (_) {
    return undefined;
  }
}
