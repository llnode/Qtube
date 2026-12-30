// @qseries/qdiagnosticskit — Secret-redacting ring-buffer diagnostics logger & HTTP trace bridge.

import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  QHttpPool,
  QHttpTraceEvent,
  QHttpTraceListener,
  redactSecretsInText,
  redactUrlForLog
} from '@qseries/qnetworkkit';

export type QDiagLogLevel = 'INFO' | 'WARN' | 'ERR';

export interface QDiagLogEntry {
  ts: number;
  tag: string;
  level: QDiagLogLevel;
  message: string;
}

export interface QDiagHttpTrace {
  ts: number;
  method: string;
  target: string;
  status: number;
  durationMs: number;
  transport: string;
  note: string;
}

export interface QDiagLoggerOptions {
  appName?: string;
  hilogDomain?: number;
  hilogTag?: string;
  maxLogs?: number;
  maxTraces?: number;
  storageRevKey?: string;
}

export type QDiagLogListener = (entry: QDiagLogEntry) => void;

const DEFAULT_MAX_LOGS: number = 150;
const DEFAULT_MAX_TRACES: number = 80;
const DEFAULT_HILOG_DOMAIN: number = 0xD030;
const DEFAULT_HILOG_TAG: string = 'QDiag';

export function redactDiagText(raw: string, maxLen: number = 320): string {
  const safe = redactSecretsInText(raw || '').replace(/[\r\n]+/g, ' ').trim();
  return safe.slice(0, Math.max(1, maxLen));
}

export function redactDiagUrl(rawUrl: string, maxLen: number = 140): string {
  return redactUrlForLog(rawUrl || '', Math.max(1, maxLen));
}

export class QDiagLogger {
  private static logs: QDiagLogEntry[] = [];
  private static traces: QDiagHttpTrace[] = [];
  private static listeners: Set<QDiagLogListener> = new Set();
  private static rev: number = 0;

  private static appName: string = 'QSeries';
  private static hilogDomain: number = DEFAULT_HILOG_DOMAIN;
  private static hilogTag: string = DEFAULT_HILOG_TAG;
  private static maxLogs: number = DEFAULT_MAX_LOGS;
  private static maxTraces: number = DEFAULT_MAX_TRACES;
  private static storageRevKey: string = '';

  private static httpPoolAttached: boolean = false;
  private static readonly httpTraceBridge: QHttpTraceListener = (event: QHttpTraceEvent): void => {
    QDiagLogger.recordHttpTrace(
      event.method,
      event.url,
      event.status,
      event.durationMs,
      event.note,
      event.transport
    );
  };

  static configure(options: QDiagLoggerOptions): void {
    if (options.appName !== undefined && options.appName.trim().length > 0) {
      QDiagLogger.appName = options.appName.trim().slice(0, 64);
    }
    if (options.hilogDomain !== undefined && Number.isFinite(options.hilogDomain)) {
      QDiagLogger.hilogDomain = Math.floor(options.hilogDomain);
    }
    if (options.hilogTag !== undefined && options.hilogTag.trim().length > 0) {
      QDiagLogger.hilogTag = options.hilogTag.trim().slice(0, 32);
    }
    if (options.maxLogs !== undefined && Number.isFinite(options.maxLogs)) {
      QDiagLogger.maxLogs = Math.max(10, Math.min(2000, Math.floor(options.maxLogs)));
      if (QDiagLogger.logs.length > QDiagLogger.maxLogs) {
        QDiagLogger.logs.length = QDiagLogger.maxLogs;
      }
    }
    if (options.maxTraces !== undefined && Number.isFinite(options.maxTraces)) {
      QDiagLogger.maxTraces = Math.max(10, Math.min(1000, Math.floor(options.maxTraces)));
      if (QDiagLogger.traces.length > QDiagLogger.maxTraces) {
        QDiagLogger.traces.length = QDiagLogger.maxTraces;
      }
    }
    if (options.storageRevKey !== undefined) {
      QDiagLogger.storageRevKey = options.storageRevKey.trim();
    }
  }

  private static bump(): void {
    QDiagLogger.rev += 1;
    if (QDiagLogger.storageRevKey.length > 0) {
      try {
        AppStorage.setOrCreate<number>(QDiagLogger.storageRevKey, QDiagLogger.rev);
      } catch (_) {}
    }
  }

  static getRevision(): number {
    return QDiagLogger.rev;
  }

  static addLogListener(listener: QDiagLogListener): void {
    QDiagLogger.listeners.add(listener);
  }

  static removeLogListener(listener: QDiagLogListener): void {
    QDiagLogger.listeners.delete(listener);
  }

  static attachToHttpPool(): void {
    if (QDiagLogger.httpPoolAttached) {
      return;
    }
    QHttpPool.addTraceListener(QDiagLogger.httpTraceBridge);
    QDiagLogger.httpPoolAttached = true;
  }

  static detachFromHttpPool(): void {
    if (!QDiagLogger.httpPoolAttached) {
      return;
    }
    QHttpPool.removeTraceListener(QDiagLogger.httpTraceBridge);
    QDiagLogger.httpPoolAttached = false;
  }

  static isAttachedToHttpPool(): boolean {
    return QDiagLogger.httpPoolAttached;
  }

  static log(tag: string, message: string): void {
    QDiagLogger.push('INFO', tag, message);
  }

  static warn(tag: string, message: string): void {
    QDiagLogger.push('WARN', tag, message);
  }

  static error(tag: string, message: string): void {
    QDiagLogger.push('ERR', tag, message);
  }

  private static push(level: QDiagLogLevel, tag: string, message: string): void {
    const cleanTag = (tag || 'app').trim().slice(0, 48) || 'app';
    const safeMsg = redactDiagText(message, 320);
    try {
      const formatted = `[${cleanTag}] ${safeMsg}`;
      if (level === 'ERR') {
        hilog.error(QDiagLogger.hilogDomain, QDiagLogger.hilogTag, '%{public}s', formatted);
      } else if (level === 'WARN') {
        hilog.warn(QDiagLogger.hilogDomain, QDiagLogger.hilogTag, '%{public}s', formatted);
      } else {
        hilog.info(QDiagLogger.hilogDomain, QDiagLogger.hilogTag, '%{public}s', formatted);
      }
    } catch (_) {}

    const entry: QDiagLogEntry = {
      ts: Date.now(),
      tag: cleanTag,
      level: level,
      message: safeMsg
    };
    QDiagLogger.logs.unshift(entry);
    if (QDiagLogger.logs.length > QDiagLogger.maxLogs) {
      QDiagLogger.logs.length = QDiagLogger.maxLogs;
    }
    QDiagLogger.bump();

    QDiagLogger.listeners.forEach((fn: QDiagLogListener) => {
      try {
        fn(entry);
      } catch (_) {}
    });
  }

  static recordHttpTrace(
    method: string,
    target: string,
    status: number,
    durationMs: number,
    note: string = '',
    transport: string = 'http'
  ): void {
    const cleanMethod = (method || 'GET').trim().toUpperCase().slice(0, 12) || 'GET';
    const cleanTarget = redactDiagUrl(target, 140);
    const safeStatus = Number.isFinite(status) ? Math.floor(status) : 0;
    const dur = Number.isFinite(durationMs) ? Math.max(0, Math.round(durationMs)) : 0;
    const safeNote = redactDiagText(note, 120);
    const safeTransport = (transport || 'http').trim().slice(0, 16) || 'http';

    try {
      const line = `[net:${safeTransport}] [${safeStatus}] ${cleanMethod} ${cleanTarget} (${dur}ms)${safeNote.length > 0 ? ' ' + safeNote : ''}`;
      if (safeStatus >= 200 && safeStatus < 300) {
        hilog.info(QDiagLogger.hilogDomain, QDiagLogger.hilogTag, '%{public}s', line);
      } else {
        hilog.warn(QDiagLogger.hilogDomain, QDiagLogger.hilogTag, '%{public}s', line);
      }
    } catch (_) {}

    const trace: QDiagHttpTrace = {
      ts: Date.now(),
      method: cleanMethod,
      target: cleanTarget,
      status: safeStatus,
      durationMs: dur,
      transport: safeTransport,
      note: safeNote
    };
    QDiagLogger.traces.unshift(trace);
    if (QDiagLogger.traces.length > QDiagLogger.maxTraces) {
      QDiagLogger.traces.length = QDiagLogger.maxTraces;
    }
    QDiagLogger.bump();
  }

  static getLogs(): QDiagLogEntry[] {
    return QDiagLogger.logs.slice();
  }

  static getTraces(): QDiagHttpTrace[] {
    return QDiagLogger.traces.slice();
  }

  static clear(): void {
    QDiagLogger.logs = [];
    QDiagLogger.traces = [];
    QDiagLogger.bump();
  }

  static reset(): void {
    QDiagLogger.detachFromHttpPool();
    QDiagLogger.listeners.clear();
    QDiagLogger.logs = [];
    QDiagLogger.traces = [];
    QDiagLogger.rev = 0;
    QDiagLogger.appName = 'QSeries';
    QDiagLogger.hilogDomain = DEFAULT_HILOG_DOMAIN;
    QDiagLogger.hilogTag = DEFAULT_HILOG_TAG;
    QDiagLogger.maxLogs = DEFAULT_MAX_LOGS;
    QDiagLogger.maxTraces = DEFAULT_MAX_TRACES;
    QDiagLogger.storageRevKey = '';
  }

  static exportReport(title?: string): string {
    const heading = (title || '').trim() || `${QDiagLogger.appName} Diagnostics`;
    const lines: string[] = [];
    lines.push(`=== ${heading} ===`);
    lines.push(`Timestamp: ${new Date().toISOString()}`);
    lines.push(`Traces: ${QDiagLogger.traces.length}, Logs: ${QDiagLogger.logs.length}`);
    lines.push('');
    lines.push('--- Recent HTTP Traces ---');
    const traceLimit = Math.min(25, QDiagLogger.traces.length);
    for (let i = 0; i < traceLimit; i++) {
      const t = QDiagLogger.traces[i];
      const suffix = t.note.length > 0 ? ` ${t.note}` : '';
      lines.push(`[${t.status}] ${t.method} ${t.target} (${t.durationMs}ms, ${t.transport})${suffix}`);
    }
    lines.push('');
    lines.push('--- Recent Logs ---');
    const logLimit = Math.min(50, QDiagLogger.logs.length);
    for (let i = 0; i < logLimit; i++) {
      const l = QDiagLogger.logs[i];
      lines.push(`[${l.level}] ${l.tag}: ${l.message}`);
    }
    return lines.join('\n');
  }

  static buildSnapshot(extra?: Record<string, Object>): Record<string, Object> {
    const recentTraces: string[] = [];
    const traceLimit = Math.min(20, QDiagLogger.traces.length);
    for (let i = 0; i < traceLimit; i++) {
      const t = QDiagLogger.traces[i];
      const suffix = t.note.length > 0 ? ` ${t.note}` : '';
      recentTraces.push(`[${t.status}] ${t.method} ${t.target} (${t.durationMs}ms, ${t.transport})${suffix}`);
    }
    const recentLogs: string[] = [];
    const logLimit = Math.min(30, QDiagLogger.logs.length);
    for (let i = 0; i < logLimit; i++) {
      const l = QDiagLogger.logs[i];
      recentLogs.push(`[${l.level}] ${l.tag}: ${l.message}`);
    }

    const out: Record<string, Object> = {};
    out['appName'] = QDiagLogger.appName;
    out['traceCount'] = QDiagLogger.traces.length;
    out['logCount'] = QDiagLogger.logs.length;
    out['recentTraces'] = recentTraces as Object;
    out['recentLogs'] = recentLogs as Object;

    if (extra) {
      const keys = Object.keys(extra);
      for (let i = 0; i < keys.length; i++) {
        const k = keys[i];
        out[k] = extra[k];
      }
    }
    return out;
  }
}
