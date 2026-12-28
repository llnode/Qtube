export interface MpvSnapshot {
  position: number;
  started: boolean;
  paused: boolean;
  buffering: boolean;
  seeking?: boolean;
  completed: boolean;
  droppedFrames: number;
  decoderDroppedFrames: number;
  avsync?: number;
  height: number;
  displayHeight?: number;
  hdrOutput: boolean;
  aspect: number;
  error: number;
}
export const preloadEngine: () => boolean;
export const supportsNativeStreamEngine: () => boolean;
export const registerNativeStream: (url: string, userAgent: string, contentLength: number,
  mimeType: string, cookieHeader: string, sendWebOrigin: boolean) => string;
export const hasNativeStream: (uri: string) => boolean;
export const warmNativeStreamHead: (uri: string, bytes: number) => boolean;
export const clearNativeStreams: () => boolean;
export const resetNativeStreamSession: () => boolean;
export const create: (url: string, surfaceId: string, autoplay: boolean, offset: number, width: number, height: number,
  hardwareDecode: boolean, muted?: boolean, outputFrameRateLimit?: number, shaderCacheDir?: string,
  videoOutputEnabled?: boolean, audioUrl?: string, audioDelay?: number) => number;
export const setEventCallback: (id: number, cb: () => void) => boolean;
export const swapSurface: (id: number, surfaceId: string, width: number, height: number) => boolean;
export const poll: (id: number) => MpvSnapshot;
export const setPlaying: (id: number, playing: boolean) => boolean;
export const setVolume: (id: number, volume: number) => boolean;
export const setSpeed: (id: number, speed: number) => boolean;
export const setAudioDelay: (id: number, seconds: number) => boolean;
export const resize: (id: number, width: number, height: number) => boolean;
export const release: (id: number) => boolean;
export const setCover: (id: number, enabled: boolean) => boolean;
export const setZoom: (id: number, zoom: number) => boolean;
export const setVideoOutput: (id: number, enabled: boolean) => boolean;
export const seek: (id: number, seconds: number, exact?: boolean) => boolean;
export const replaceMedia: (id: number, url: string, audioUrl: string, startSeconds: number) => boolean;
export const detachSurface: (id: number) => boolean;

export function supportsVideoHardware(codec: string, width: number, height: number, fps: number): boolean;
