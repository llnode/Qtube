// @qseries/qmediakit — Pure network & thermal preload budgeting, ISO BMFF header validation,
// and LRU eviction math. Reuses canonical QNetworkTier from @qseries/qnetworkkit.

import { QNetworkTier } from '@qseries/qnetworkkit';
import { QThermalTier } from '../policy/QThermalGuard';

export { QNetworkTier };

export interface QPreloadProfile {
  tier: string;
  windowAhead: number;
  diskAhead: number;
  warmBytes: number;
  maxDiskFileBytes: number;
  concurrency: number;
  diskCacheCapBytes: number;
}

export interface QDiskIndexEntry {
  key: string;
  path: string;
  size: number;
  mtime: number;
}

export function baseProfileForNetwork(netTier: QNetworkTier): QPreloadProfile {
  if (netTier === 'offline') {
    return {
      tier: 'offline',
      windowAhead: 0,
      diskAhead: 0,
      warmBytes: 0,
      maxDiskFileBytes: 0,
      concurrency: 0,
      diskCacheCapBytes: 0
    };
  }
  if (netTier === 'wifi') {
    return {
      tier: 'wifi',
      windowAhead: 5,
      diskAhead: 2,
      warmBytes: 512 * 1024,
      maxDiskFileBytes: 10 * 1024 * 1024,
      concurrency: 1,
      diskCacheCapBytes: 64 * 1024 * 1024
    };
  }
  if (netTier === 'cellular-slow') {
    return {
      tier: 'cellular-slow',
      windowAhead: 3,
      diskAhead: 1,
      warmBytes: 256 * 1024,
      maxDiskFileBytes: 5 * 1024 * 1024,
      concurrency: 1,
      diskCacheCapBytes: 24 * 1024 * 1024
    };
  }
  if (netTier === 'cellular-fast') {
    return {
      tier: 'cellular-fast',
      windowAhead: 4,
      diskAhead: 1,
      warmBytes: 384 * 1024,
      maxDiskFileBytes: 8 * 1024 * 1024,
      concurrency: 1,
      diskCacheCapBytes: 40 * 1024 * 1024
    };
  }
  return {
    tier: 'default',
    windowAhead: 4,
    diskAhead: 1,
    warmBytes: 384 * 1024,
    maxDiskFileBytes: 8 * 1024 * 1024,
    concurrency: 1,
    diskCacheCapBytes: 36 * 1024 * 1024
  };
}

export function applyThermalBudgetToPreload(base: QPreloadProfile, thermalTier: QThermalTier): QPreloadProfile {
  if (base.tier === 'offline') {
    return base;
  }
  if (thermalTier === 'hot') {
    return {
      tier: `${base.tier}-hot`,
      windowAhead: Math.min(2, base.windowAhead),
      diskAhead: 0,
      warmBytes: Math.min(256 * 1024, base.warmBytes),
      maxDiskFileBytes: 0,
      concurrency: 0,
      diskCacheCapBytes: base.diskCacheCapBytes
    };
  }
  if (thermalTier === 'warm') {
    return {
      tier: `${base.tier}-warm`,
      windowAhead: Math.min(3, base.windowAhead),
      diskAhead: Math.min(1, base.diskAhead),
      warmBytes: Math.min(384 * 1024, base.warmBytes),
      maxDiskFileBytes: Math.min(8 * 1024 * 1024, base.maxDiskFileBytes),
      concurrency: Math.min(1, base.concurrency),
      diskCacheCapBytes: base.diskCacheCapBytes
    };
  }
  return base;
}

export function sanitizePreloadCacheKey(mediaId: string): string {
  return (mediaId || '').replace(/[^A-Za-z0-9_-]/g, '_').slice(0, 64);
}

/**
 * Validates that a downloaded video buffer starts with a standard ISO BMFF / MP4 box
 * ('ftyp', 'moov', 'mdat', 'styp', 'free'), rejecting HTML error pages or truncated junk.
 */
export function isValidIsoBmffHeader(bytes: Uint8Array): boolean {
  if (bytes.byteLength < 12) return false;
  const b4 = bytes[4];
  const b5 = bytes[5];
  const b6 = bytes[6];
  const b7 = bytes[7];
  const isFtyp = b4 === 0x66 && b5 === 0x74 && b6 === 0x79 && b7 === 0x70;
  const isMoov = b4 === 0x6d && b5 === 0x6f && b6 === 0x6f && b7 === 0x76;
  const isMdat = b4 === 0x6d && b5 === 0x64 && b6 === 0x61 && b7 === 0x74;
  const isStyp = b4 === 0x73 && b5 === 0x74 && b6 === 0x79 && b7 === 0x70;
  const isFree = b4 === 0x66 && b5 === 0x72 && b6 === 0x65 && b7 === 0x65;
  return isFtyp || isMoov || isMdat || isStyp || isFree;
}

/**
 * Selects oldest LRU disk entries to evict until total cached bytes <= capBytes.
 */
export function selectLruEvictions(entries: QDiskIndexEntry[], capBytes: number): QDiskIndexEntry[] {
  if (capBytes <= 0 || entries.length === 0) return [];
  let total = 0;
  for (let i = 0; i < entries.length; i++) {
    total += entries[i].size;
  }
  if (total <= capBytes) return [];
  const sorted = entries.slice().sort((a: QDiskIndexEntry, b: QDiskIndexEntry) => a.mtime - b.mtime);
  const evicted: QDiskIndexEntry[] = [];
  for (let i = 0; i < sorted.length && total > capBytes; i++) {
    evicted.push(sorted[i]);
    total -= sorted[i].size;
  }
  return evicted;
}
