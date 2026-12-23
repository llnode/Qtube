import fs from 'node:fs';
import path from 'node:path';

/**
 * Crash-safe atomic file write: write temp file -> fsync -> rename -> chmod.
 * Prevents truncated or corrupted JSON/cookie/vault state on OOM-kill or sudden power loss.
 */
export function atomicWriteFileSync(filePath, content, mode = 0o600) {
  const dir = path.dirname(filePath);
  fs.mkdirSync(dir, { recursive: true });
  const tmpPath = `${filePath}.tmp.${process.pid}.${Date.now()}.${Math.random().toString(36).slice(2, 8)}`;
  let fd = null;
  try {
    fd = fs.openSync(tmpPath, 'w', mode);
    if (typeof content === 'string') {
      fs.writeFileSync(fd, content, 'utf8');
    } else {
      fs.writeFileSync(fd, content);
    }
    try {
      fs.fsyncSync(fd);
    } catch (_) {}
    fs.closeSync(fd);
    fd = null;
    fs.renameSync(tmpPath, filePath);
    try {
      fs.chmodSync(filePath, mode);
    } catch (_) {}
  } catch (err) {
    if (fd !== null) {
      try { fs.closeSync(fd); } catch (_) {}
    }
    try { fs.unlinkSync(tmpPath); } catch (_) {}
    throw err;
  }
}
