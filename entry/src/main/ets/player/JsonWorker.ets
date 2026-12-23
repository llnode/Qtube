import { taskpool } from '@kit.ArkTS';

const WORKER_PARSE_MIN_BYTES = 131072; // 128 KiB

@Concurrent
function parseJsonConcurrent(raw: string): Object {
  return JSON.parse(raw) as Object;
}

/**
 * Offloads large InnerTube JSON deserialization (>= 128 KiB) to a background ArkTS `taskpool`
 * worker thread so the UI thread stays jitter-free during Home/Watch/Search loads.
 */
export async function parseJsonOffThread(raw: string): Promise<Record<string, Object | null | undefined>> {
  if (!raw) {
    return {};
  }
  if (raw.length < WORKER_PARSE_MIN_BYTES) {
    return JSON.parse(raw) as Record<string, Object | null | undefined>;
  }
  try {
    const parsed = await taskpool.execute(parseJsonConcurrent, raw);
    if (parsed && typeof parsed === 'object') {
      return parsed as Record<string, Object | null | undefined>;
    }
  } catch (_) {
    // Fall back to main-thread JSON.parse if taskpool rejects transfer/runtime error.
  }
  return JSON.parse(raw) as Record<string, Object | null | undefined>;
}
