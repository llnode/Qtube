// @qseries/qdiagnosticskit — Automatic OS crash/freeze/killed & JS unhandled error/rejection monitor.

import { errorManager } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { hiAppEvent, hilog } from '@kit.PerformanceAnalysisKit';
import { redactSecretsInText } from '@qseries/qnetworkkit';
import { QDiagLogger } from './QDiagLogger';

const DOMAIN: number = 0xD032;
const TAG: string = 'QCrashMonitor';
const DEFAULT_WATCHER_NAME: string = 'qdiagnostics_fault_watcher';
const DEFAULT_CRASH_LOG_DIR: string = '/data/storage/el2/log/hiappevent';
const DEFAULT_MAX_CRASH_FILES: number = 3;
const MAX_READ_SLICE_BYTES: number = 65536;
const MAX_RECENT_FAULTS: number = 20;
const MAX_WATCHER_DRAIN_BATCHES: number = 20;
const JS_ERROR_DEDUP_WINDOW_MS: number = 500;

export type QFaultKind =
  'app_crash'
  | 'app_freeze'
  | 'app_killed'
  | 'unhandled_exception'
  | 'exception'
  | 'unhandled_rejection'
  | 'crash_log';

export interface QFaultRecord {
  kind: QFaultKind;
  at: string;
  summary: string;
  pid: number;
  eventTime: number;
  stackExcerpt: string;
  sourceFile?: string;
}

export interface QCrashLogIdentity {
  kind: QFaultKind;
  timestamp: number;
  pid: number;
}

export type QFaultCallback = (fault: QFaultRecord) => void;
export type QFaultErrorRecorder = (message: string, context: string) => void;

export interface QCrashMonitorOptions {
  watcherName?: string;
  crashLogDir?: string;
  maxCrashFiles?: number;
  /** Maximum bytes read per crash log slice (defaults to 64 KB; files larger than this are safely sliced). */
  maxCrashFileBytes?: number;
  scanExistingLogs?: boolean;
  onFault?: QFaultCallback;
}

export function sanitizeFaultText(raw: string, maxLen: number = 320): string {
  const safe = redactSecretsInText(raw || '')
    .replace(/[\r\n\t]+/g, ' ')
    .replace(/[ ]{2,}/g, ' ')
    .trim();
  return safe.slice(0, Math.max(1, maxLen));
}

export function extractFaultStackExcerpt(
  rawLogText: string,
  maxLines: number = 40,
  maxLineLen: number = 240
): string {
  const text = rawLogText || '';
  if (text.length === 0) {
    return '';
  }
  const allLines = text.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n');
  const selected: string[] = [];
  const lineMatcher = /^(?:Reason:|Fault time:|Module name:|Version:|Pid:|Uid:|Tid:|Thread name:|Error name:|Error message:|Stacktrace:|#\d+|\s+at\s|[A-Za-z_$][\w$]*Error(?::|\s|$)|Uncaught\s+)/i;
  for (let i = 0; i < allLines.length; i++) {
    const line = allLines[i];
    if (!lineMatcher.test(line)) {
      continue;
    }
    const clean = redactSecretsInText(line).trim().slice(0, Math.max(16, maxLineLen));
    if (clean.length > 0) {
      selected.push(clean);
      if (selected.length >= maxLines) {
        break;
      }
    }
  }
  return selected.join('\n');
}

export function isSafeCrashLogPath(
  filePath: string,
  allowedDir: string = DEFAULT_CRASH_LOG_DIR
): boolean {
  const cleanPath = (filePath || '').trim();
  const cleanDir = (allowedDir || DEFAULT_CRASH_LOG_DIR).trim().replace(/\/+$/, '');
  if (cleanPath.length === 0 || cleanDir.length === 0) {
    return false;
  }
  for (let i = 0; i < cleanPath.length; i++) {
    const code = cleanPath.charCodeAt(i);
    if (code <= 0x1F || code === 0x7F) {
      return false;
    }
  }
  if (cleanPath.indexOf('..') >= 0) {
    return false;
  }
  const prefix = `${cleanDir}/`;
  if (!cleanPath.startsWith(prefix)) {
    return false;
  }
  return cleanPath.length > prefix.length;
}

export function isCrashLogFileName(name: string): boolean {
  const clean = (name || '').trim();
  return /^APP_(?:CRASH|FREEZE|KILLED)_[\w.-]+\.log$/i.test(clean);
}

export function parseCrashLogFileName(name: string): QCrashLogIdentity | null {
  const clean = (name || '').trim();
  const m = /^APP_(CRASH|FREEZE|KILLED)_(\d+)_(\d+)(?:[\w.-]*)\.log$/i.exec(clean);
  if (!m) {
    return null;
  }
  const tag = m[1].toUpperCase();
  let kind: QFaultKind = 'crash_log';
  if (tag === 'CRASH') {
    kind = 'app_crash';
  } else if (tag === 'FREEZE') {
    kind = 'app_freeze';
  } else if (tag === 'KILLED') {
    kind = 'app_killed';
  }
  return {
    kind: kind,
    timestamp: Number(m[2]) || 0,
    pid: Number(m[3]) || 0
  };
}

export function sortCrashLogFileNames(names: string[]): string[] {
  const copy = names.slice();
  copy.sort((a: string, b: string): number => {
    const idA = parseCrashLogFileName(a);
    const idB = parseCrashLogFileName(b);
    const tsA = idA ? idA.timestamp : 0;
    const tsB = idB ? idB.timestamp : 0;
    if (tsA !== tsB) {
      return tsA - tsB;
    }
    return a < b ? -1 : (a > b ? 1 : 0);
  });
  return copy;
}

export class QCrashMonitor {
  private static started: boolean = false;
  private static watcherName: string = DEFAULT_WATCHER_NAME;
  private static crashLogDir: string = DEFAULT_CRASH_LOG_DIR;
  private static maxCrashFiles: number = DEFAULT_MAX_CRASH_FILES;
  private static maxReadSliceBytes: number = MAX_READ_SLICE_BYTES;
  private static watcherRegistered: boolean = false;
  private static errorObserverId: number = -1;
  private static rejectionObserverRegistered: boolean = false;
  private static faultCallback: QFaultCallback | null = null;
  private static errorRecorder: QFaultErrorRecorder | null = null;
  private static recentFaults: QFaultRecord[] = [];
  private static seenLogFiles: Set<string> = new Set();
  private static lastJsErrorSummary: string = '';
  private static lastJsErrorStack: string = '';
  private static lastJsErrorAtMs: number = 0;

  private static readonly unhandledRejectionObserver: errorManager.UnhandledRejectionObserver = (
    reason: Error | Object
  ): void => {
    const rawMsg = reason instanceof Error
      ? (reason.stack || reason.message || 'UnhandledPromiseRejection')
      : String(reason ?? 'UnhandledPromiseRejection');
    const summary = sanitizeFaultText(rawMsg, 320);
    QCrashMonitor.emitFault({
      kind: 'unhandled_rejection',
      at: new Date().toISOString(),
      summary: summary,
      pid: 0,
      eventTime: Date.now(),
      stackExcerpt: extractFaultStackExcerpt(rawMsg, 20, 240)
    });
  };

  static setErrorRecorder(recorder: QFaultErrorRecorder | null): void {
    QCrashMonitor.errorRecorder = recorder;
  }

  static isRunning(): boolean {
    return QCrashMonitor.started;
  }

  static isWatcherRegistered(): boolean {
    return QCrashMonitor.watcherRegistered;
  }

  static getRecentFaults(): QFaultRecord[] {
    return QCrashMonitor.recentFaults.slice();
  }

  static clearRecentFaults(): void {
    QCrashMonitor.recentFaults = [];
    QCrashMonitor.seenLogFiles.clear();
    QCrashMonitor.lastJsErrorSummary = '';
    QCrashMonitor.lastJsErrorStack = '';
    QCrashMonitor.lastJsErrorAtMs = 0;
  }

  private static isDuplicateJsError(summary: string, stackExcerpt: string, nowMs: number): boolean {
    if (QCrashMonitor.lastJsErrorAtMs <= 0) {
      return false;
    }
    if ((nowMs - QCrashMonitor.lastJsErrorAtMs) > JS_ERROR_DEDUP_WINDOW_MS) {
      return false;
    }
    const prevSum = QCrashMonitor.lastJsErrorSummary;
    const prevStack = QCrashMonitor.lastJsErrorStack;
    if (prevSum.length > 0 && summary.length > 0) {
      if (summary === prevSum || summary.indexOf(prevSum) >= 0 || prevSum.indexOf(summary) >= 0) {
        return true;
      }
    }
    if (prevStack.length > 0 && stackExcerpt.length > 0 && stackExcerpt === prevStack) {
      return true;
    }
    return false;
  }

  private static markJsErrorRecorded(summary: string, stackExcerpt: string, nowMs: number): void {
    QCrashMonitor.lastJsErrorSummary = summary;
    QCrashMonitor.lastJsErrorStack = stackExcerpt;
    QCrashMonitor.lastJsErrorAtMs = nowMs;
  }

  static start(options?: QCrashMonitorOptions): void {
    if (options && options.onFault !== undefined) {
      QCrashMonitor.faultCallback = options.onFault;
    }
    if (QCrashMonitor.started) {
      return;
    }
    QCrashMonitor.watcherName = (options && options.watcherName && options.watcherName.trim().length > 0)
      ? options.watcherName.trim().slice(0, 32)
      : DEFAULT_WATCHER_NAME;
    QCrashMonitor.crashLogDir = (options && options.crashLogDir && options.crashLogDir.trim().length > 0)
      ? options.crashLogDir.trim().replace(/\/+$/, '')
      : DEFAULT_CRASH_LOG_DIR;
    QCrashMonitor.maxCrashFiles = (options && options.maxCrashFiles !== undefined && options.maxCrashFiles > 0)
      ? Math.min(20, Math.floor(options.maxCrashFiles))
      : DEFAULT_MAX_CRASH_FILES;
    QCrashMonitor.maxReadSliceBytes = (options && options.maxCrashFileBytes !== undefined && options.maxCrashFileBytes > 0)
      ? Math.min(256 * 1024, Math.max(4096, Math.floor(options.maxCrashFileBytes)))
      : MAX_READ_SLICE_BYTES;

    QCrashMonitor.started = true;
    QCrashMonitor.registerHiAppEventWatcher();
    QCrashMonitor.registerErrorManagerHooks();

    if (!options || options.scanExistingLogs !== false) {
      QCrashMonitor.scanCrashLogFiles();
    }
  }

  static stop(): void {
    if (QCrashMonitor.watcherRegistered) {
      try {
        hiAppEvent.removeWatcher({ name: QCrashMonitor.watcherName });
      } catch (_) {}
      QCrashMonitor.watcherRegistered = false;
    }

    if (QCrashMonitor.errorObserverId >= 0) {
      const id = QCrashMonitor.errorObserverId;
      QCrashMonitor.errorObserverId = -1;
      try {
        errorManager.off('error', id).catch(() => {});
      } catch (_) {}
    }

    if (QCrashMonitor.rejectionObserverRegistered) {
      QCrashMonitor.rejectionObserverRegistered = false;
      try {
        errorManager.off('unhandledRejection', QCrashMonitor.unhandledRejectionObserver);
      } catch (_) {}
    }

    QCrashMonitor.faultCallback = null;
    QCrashMonitor.lastJsErrorSummary = '';
    QCrashMonitor.lastJsErrorStack = '';
    QCrashMonitor.lastJsErrorAtMs = 0;
    QCrashMonitor.started = false;
  }

  private static registerHiAppEventWatcher(): void {
    try {
      const holder = hiAppEvent.addWatcher({
        name: QCrashMonitor.watcherName,
        appEventFilters: [{
          domain: hiAppEvent.domain.OS,
          names: [
            hiAppEvent.event.APP_CRASH,
            hiAppEvent.event.APP_FREEZE,
            hiAppEvent.event.APP_KILLED
          ]
        }],
        onReceive: (_domain: string, groups: hiAppEvent.AppEventGroup[]): void => {
          if (!Array.isArray(groups)) {
            return;
          }
          for (let i = 0; i < groups.length; i++) {
            const infos = groups[i].appEventInfos;
            if (!Array.isArray(infos)) {
              continue;
            }
            for (let j = 0; j < infos.length; j++) {
              QCrashMonitor.handleAppEvent(infos[j]);
            }
          }
        }
      });
      QCrashMonitor.watcherRegistered = holder !== null && holder !== undefined;

      if (holder) {
        try {
          holder.setRow(10);
          for (let batch = 0; batch < MAX_WATCHER_DRAIN_BATCHES; batch++) {
            const previous = holder.takeNext();
            if (!previous || !Array.isArray(previous.appEventInfos) || previous.appEventInfos.length === 0) {
              break;
            }
            for (let i = 0; i < previous.appEventInfos.length; i++) {
              QCrashMonitor.handleAppEvent(previous.appEventInfos[i]);
            }
          }
        } catch (_) {}
      }
    } catch (err) {
      QCrashMonitor.watcherRegistered = false;
      try {
        hilog.warn(DOMAIN, TAG, 'hiAppEvent watcher unavailable: %{public}s', String(err));
      } catch (_) {}
    }
  }

  private static registerErrorManagerHooks(): void {
    try {
      QCrashMonitor.errorObserverId = errorManager.on('error', {
        onUnhandledException: (errMsg: string): void => {
          const nowMs = Date.now();
          const summary = sanitizeFaultText(errMsg || 'UnhandledException', 320);
          const excerpt = extractFaultStackExcerpt(errMsg || '', 20, 240);
          if (QCrashMonitor.isDuplicateJsError(summary, excerpt, nowMs)) {
            return;
          }
          QCrashMonitor.markJsErrorRecorded(summary, excerpt, nowMs);
          QCrashMonitor.emitFault({
            kind: 'unhandled_exception',
            at: new Date(nowMs).toISOString(),
            summary: summary,
            pid: 0,
            eventTime: nowMs,
            stackExcerpt: excerpt
          });
        },
        onException: (errObj: Error): void => {
          const nowMs = Date.now();
          const raw = errObj ? (errObj.stack || errObj.message || String(errObj)) : 'Exception';
          const summary = sanitizeFaultText(errObj ? (errObj.message || String(errObj)) : 'Exception', 320);
          const excerpt = extractFaultStackExcerpt(raw, 20, 240);
          if (QCrashMonitor.isDuplicateJsError(summary, excerpt, nowMs)) {
            return;
          }
          QCrashMonitor.markJsErrorRecorded(summary, excerpt, nowMs);
          QCrashMonitor.emitFault({
            kind: 'exception',
            at: new Date(nowMs).toISOString(),
            summary: summary,
            pid: 0,
            eventTime: nowMs,
            stackExcerpt: excerpt
          });
        }
      });
    } catch (err) {
      try {
        hilog.warn(DOMAIN, TAG, 'errorManager.on error failed: %{public}s', String(err));
      } catch (_) {}
    }

    try {
      errorManager.on('unhandledRejection', QCrashMonitor.unhandledRejectionObserver);
      QCrashMonitor.rejectionObserverRegistered = true;
    } catch (err) {
      try {
        hilog.warn(DOMAIN, TAG, 'errorManager.on unhandledRejection failed: %{public}s', String(err));
      } catch (_) {}
    }
  }

  private static handleAppEvent(event: hiAppEvent.AppEventInfo): void {
    if (!event) {
      return;
    }
    const nameUpper = (event.name || '').toUpperCase();
    let kind: QFaultKind = 'app_crash';
    if (nameUpper === 'APP_FREEZE') {
      kind = 'app_freeze';
    } else if (nameUpper === 'APP_KILLED') {
      kind = 'app_killed';
    }

    const fields: Record<string, Object | undefined> = event.params
      ? (event.params as Record<string, Object | undefined>)
      : {};
    const pid = typeof fields['pid'] === 'number' ? (fields['pid'] as number) : 0;
    const eventTime = typeof fields['time'] === 'number' ? (fields['time'] as number) : Date.now();
    const parts: string[] = [nameUpper || 'OS_FAULT'];
    if (typeof fields['reason'] === 'string' && (fields['reason'] as string).trim().length > 0) {
      parts.push(sanitizeFaultText(fields['reason'] as string, 140));
    }
    if (typeof fields['kill_reason'] === 'number') {
      parts.push(`kill_reason=${fields['kill_reason'] as number}`);
    }

    const detailKeys: string[] = ['exception', 'error', 'fault'];
    for (let i = 0; i < detailKeys.length; i++) {
      const candidate = fields[detailKeys[i]];
      if (candidate && typeof candidate === 'object') {
        const rec = candidate as Record<string, Object | undefined>;
        if (typeof rec['message'] === 'string' && (rec['message'] as string).trim().length > 0) {
          parts.push(sanitizeFaultText(rec['message'] as string, 160));
        }
      }
    }

    const excerptParts: string[] = [];
    let firstSourceFile: string | undefined = undefined;
    const extLogs = fields['external_log'];
    if (Array.isArray(extLogs)) {
      const logArr = extLogs as Object[];
      const limit = Math.min(2, logArr.length);
      for (let i = 0; i < limit; i++) {
        const p = logArr[i];
        if (typeof p !== 'string') {
          continue;
        }
        if (isSafeCrashLogPath(p, QCrashMonitor.crashLogDir)) {
          QCrashMonitor.seenLogFiles.add(p);
        }
        const safeExcerpt = QCrashMonitor.readSafeLogExcerpt(p, QCrashMonitor.crashLogDir);
        if (safeExcerpt.length > 0) {
          if (firstSourceFile === undefined) {
            firstSourceFile = p;
          }
          excerptParts.push(safeExcerpt);
        }
      }
    }

    QCrashMonitor.emitFault({
      kind: kind,
      at: new Date(eventTime > 0 ? eventTime : Date.now()).toISOString(),
      summary: sanitizeFaultText(parts.join(' | '), 320),
      pid: pid,
      eventTime: eventTime,
      stackExcerpt: excerptParts.join('\n---\n'),
      sourceFile: firstSourceFile
    });
  }

  private static isRegularNonSymlinkFile(fullPath: string): number {
    try {
      const lstat = fileIo.lstatSync(fullPath);
      if (lstat && lstat.isSymbolicLink()) {
        return -1;
      }
    } catch (_) {
      // lstatSync may be unavailable in older previewers/mocks; fall through to statSync
    }
    try {
      const stat = fileIo.statSync(fullPath);
      if (!stat || stat.size <= 0) {
        return -1;
      }
      if (!stat.isFile()) {
        return -1;
      }
      if (stat.isSymbolicLink()) {
        return -1;
      }
      return stat.size;
    } catch (_) {
      return -1;
    }
  }

  private static readSafeLogExcerpt(fullPath: string, allowedDir: string): string {
    if (!isSafeCrashLogPath(fullPath, allowedDir)) {
      return '';
    }
    const fileSize = QCrashMonitor.isRegularNonSymlinkFile(fullPath);
    if (fileSize <= 0) {
      return '';
    }
    try {
      const sliceLen = Math.min(fileSize, QCrashMonitor.maxReadSliceBytes);
      const rawText = fileIo.readTextSync(fullPath, { offset: 0, length: sliceLen });
      return extractFaultStackExcerpt(rawText, 40, 240);
    } catch (_) {
      return '';
    }
  }

  static scanCrashLogFiles(dir?: string, maxFiles?: number): QFaultRecord[] {
    const targetDir = (dir && dir.trim().length > 0)
      ? dir.trim().replace(/\/+$/, '')
      : QCrashMonitor.crashLogDir;
    const limit = (maxFiles !== undefined && maxFiles > 0)
      ? Math.min(20, Math.floor(maxFiles))
      : QCrashMonitor.maxCrashFiles;
    const found: QFaultRecord[] = [];

    try {
      const allFiles = fileIo.listFileSync(targetDir);
      const matching: string[] = [];
      for (let i = 0; i < allFiles.length; i++) {
        if (isCrashLogFileName(allFiles[i])) {
          matching.push(allFiles[i]);
        }
      }
      const sorted = sortCrashLogFileNames(matching);
      const startIdx = Math.max(0, sorted.length - limit);
      for (let i = startIdx; i < sorted.length; i++) {
        const fileName = sorted[i];
        const fullPath = `${targetDir}/${fileName}`;
        if (QCrashMonitor.seenLogFiles.has(fullPath)) {
          continue;
        }
        if (!isSafeCrashLogPath(fullPath, targetDir)) {
          continue;
        }
        const fileSize = QCrashMonitor.isRegularNonSymlinkFile(fullPath);
        if (fileSize <= 0) {
          continue;
        }
        try {
          const sliceLen = Math.min(fileSize, QCrashMonitor.maxReadSliceBytes);
          const rawText = fileIo.readTextSync(fullPath, {
            offset: 0,
            length: sliceLen
          });
          QCrashMonitor.seenLogFiles.add(fullPath);
          const identity = parseCrashLogFileName(fileName);
          const excerpt = extractFaultStackExcerpt(rawText, 40, 240);
          let headline = fileName;
          if (excerpt.length > 0) {
            const exLines = excerpt.split('\n');
            headline = exLines[0];
            for (let k = 0; k < exLines.length; k++) {
              if (/^(?:Reason:|Error message:|[A-Za-z_$][\w$]*Error(?::|\s|$)|Uncaught\s+)/i.test(exLines[k])) {
                headline = exLines[k];
                break;
              }
            }
          }
          const record: QFaultRecord = {
            kind: identity ? identity.kind : 'crash_log',
            at: new Date(identity && identity.timestamp > 0 ? identity.timestamp : Date.now()).toISOString(),
            summary: sanitizeFaultText(`${fileName}: ${headline}`, 320),
            pid: identity ? identity.pid : 0,
            eventTime: identity ? identity.timestamp : Date.now(),
            stackExcerpt: excerpt,
            sourceFile: fullPath
          };
          found.push(record);
          QCrashMonitor.emitFault(record);
        } catch (_) {}
      }
    } catch (_) {
      // Directory may not exist yet before any OS crash has occurred.
    }
    return found;
  }

  private static emitFault(record: QFaultRecord): void {
    QCrashMonitor.recentFaults.unshift(record);
    if (QCrashMonitor.recentFaults.length > MAX_RECENT_FAULTS) {
      QCrashMonitor.recentFaults.length = MAX_RECENT_FAULTS;
    }

    const context = `CrashMonitor.${record.kind}`;
    QDiagLogger.error(context, record.summary);

    if (QCrashMonitor.errorRecorder !== null) {
      try {
        QCrashMonitor.errorRecorder(record.summary, context);
      } catch (_) {}
    }

    if (QCrashMonitor.faultCallback !== null) {
      try {
        QCrashMonitor.faultCallback(record);
      } catch (_) {}
    }
  }
}
