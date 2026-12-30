// @qseries/qdiagnosticskit — Evolved Qmart Bug Ingest SDK with streaming multipart upload,
// async file reads, 32 KB diagnostics capping, and integrated auto-diagnostics.

import { bundleManager, common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { deviceInfo } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { rcp } from '@kit.RemoteCommunicationKit';
import { QLocalization, QLOCALIZATIONKIT_VERSION } from '@qseries/qlocalizationkit';
import {
  isValidPublicHttpsUrl,
  QHttpPool,
  QNETWORKKIT_VERSION,
  redactSecretsInText
} from '@qseries/qnetworkkit';
import { bugT } from './QBugReporterI18n';
import { QCrashMonitor, QCrashMonitorOptions, QFaultCallback } from './QCrashMonitor';
import { QDiagLogEntry, QDiagLogger, QDiagLoggerOptions, QDiagLogListener } from './QDiagLogger';
import { QThermalListener, QThermalMonitor, QThermalTier } from './QThermalMonitor';

export type BugSeverity = 'blocker' | 'high' | 'normal' | 'low';
export type BugCategory = 'crash' | 'ui' | 'network' | 'performance' | 'feature' | 'other';

export interface BugBreadcrumb {
  at: string;
  category: string;
  message: string;
  data?: Record<string, string>;
}

export interface BugCapturedError {
  at: string;
  message: string;
  context?: string;
}

export interface BugUploadedAttachment {
  uri: string;
  name: string;
  token: string;
  kind: 'image' | 'video' | 'log';
  sizeMb: string;
}

export interface BugDraftState {
  title: string;
  description: string;
  category: BugCategory;
  severity: BugSeverity;
  contact: string;
  includeDiagnostics: boolean;
  attachments?: BugUploadedAttachment[];
}

export interface QBugReporterConfig {
  /** Qmart API base URL, e.g. https://mart.qabc.net */
  endpoint: string;
  /** Write-only per-app SDK Ingest Key (qmb_live_...) created in Qmart Developer Console */
  ingestKey: string;
  /** Optional hook returning structured app diagnostics (recent logs, active screen, etc., <= 32 KB JSON) */
  diagnosticProvider?: () => Promise<Record<string, Object>> | Record<string, Object>;
  /** Optional QID / user Bearer token provider (omit for pure anonymous reporting) */
  authTokenProvider?: () => Promise<string | null>;
  /** Optional locale string provider (falls back through bootstrapOptions & QLocalization) */
  localeProvider?: () => string;
}

export interface QBugReporterServerInitOptions {
  /** Optional fallback ingestKey if server bootstrap endpoint is unavailable */
  fallbackIngestKey?: string;
  diagnosticProvider?: () => Promise<Record<string, Object>> | Record<string, Object>;
  authTokenProvider?: () => Promise<string | null>;
  localeProvider?: () => string;
}

export interface QAutoDiagnosticsOptions {
  appName?: string;
  hilogDomain?: number;
  hilogTag?: string;
  storageRevKey?: string;
  watcherName?: string;
  crashLogDir?: string;
  scanExistingLogs?: boolean;
  enableHttpTracing?: boolean;
  enableThermalMonitor?: boolean;
  onFault?: QFaultCallback;
}

export type QmartBugSdkConfig = QBugReporterConfig;
export type QmartBugSdkServerInitOptions = QBugReporterServerInitOptions;

export interface QKitVersionInfo {
  version: string;
  sha256?: string;
  openness?: string;
}

export interface QKitVersionsSnapshot {
  monorepo_commit?: string;
  synced_at?: string;
  kits: Record<string, QKitVersionInfo>;
}

interface RawKitManifestEntry {
  version?: string;
  sha256?: string;
  openness?: string;
}

interface RawKitVersionsManifest {
  schemaVersion?: number;
  monorepoCommit?: string;
  monorepo_commit?: string;
  syncedAt?: string;
  synced_at?: string;
  kits?: Record<string, RawKitManifestEntry>;
}

interface SelfSdkConfigResponse {
  enabled?: boolean;
  endpoint?: string;
  ingest_key?: string;
  app_name?: string;
}

interface ServerErrorPayload {
  detail?: string | Object;
  message?: string;
}

export interface BugDeviceTelemetry {
  appVersionName: string;
  appVersionCode: number;
  deviceType: string;
  deviceModel: string;
  osVersion: string;
  locale: string;
}

export interface BugAttachmentUploadResult {
  id: number;
  upload_token: string;
  kind: 'image' | 'video' | 'log';
  storage_backend: 'local' | 'r2';
  mime_type: string;
  file_size: number;
}

export interface BugSubmitOptions {
  title: string;
  description: string;
  severity?: BugSeverity;
  category?: BugCategory;
  reporterContact?: string;
  attachmentTokens?: string[];
  includeDiagnostics?: boolean;
  extraDiagnostics?: Record<string, Object>;
}

export interface BugSubmitWithPathsOptions {
  title: string;
  description: string;
  severity?: BugSeverity;
  category?: BugCategory;
  reporterContact?: string;
  attachmentPaths?: string[];
  includeDiagnostics?: boolean;
  extraDiagnostics?: Record<string, Object>;
}

export interface BugSubmitResponse {
  id: number;
  public_key: string;
  status: string;
  created_at?: string;
}

interface PendingDraftPayload {
  title: string;
  description: string;
  severity: string;
  category: string;
  source: string;
  app_version_name: string;
  app_version_code: number;
  device_type: string;
  device_model: string;
  os_version: string;
  locale: string;
  reporter_contact?: string;
  diagnostics?: Record<string, Object>;
  attachment_tokens: string[];
}

interface StreamingUploadAttempt {
  handled: boolean;
  status: number;
  body: string;
}

const MAX_BREADCRUMBS: number = 30;
const MAX_ERRORS: number = 10;
const MAX_IMAGE_OR_LOG_BYTES: number = 25 * 1024 * 1024;
const MAX_VIDEO_BYTES: number = 50 * 1024 * 1024;
const MAX_DIAGNOSTICS_BYTES: number = 32 * 1024;
const ASYNC_READ_CHUNK_BYTES: number = 256 * 1024;
const BUG_HTTP_POOL: string = 'qdiagnostics';
const SELF_PACKAGE_NAME: string = '@qseries/qdiagnosticskit';
const KIT_VERSIONS_MANIFEST_RAWFILE: string = 'qseries-kits-manifest.json';
const MIME_TYPE_REGEX: RegExp = /^[a-z0-9!#$&^_.+-]+\/[a-z0-9!#$&^_.+-]+$/i;

function encodeUtf8(str: string): Uint8Array {
  const encoder = new util.TextEncoder();
  return encoder.encodeInto(str);
}

function utf8ByteLength(str: string): number {
  return encodeUtf8(str).byteLength;
}

export function sanitizeMultipartFileName(fileName: string): string {
  const cleaned = (fileName || '')
    .replace(/[\r\n"\\]/g, '_')
    .replace(/[\x00-\x1f\x7f]/g, '')
    .trim();
  return cleaned.length > 0 ? cleaned.slice(0, 180) : 'attachment.bin';
}

export function sanitizeMultipartMimeType(mimeType: string): string {
  const cleaned = (mimeType || '').trim().split(';')[0].trim();
  if (MIME_TYPE_REGEX.test(cleaned)) {
    return cleaned.toLowerCase();
  }
  return 'application/octet-stream';
}

function isLocalFilePath(uriOrPath: string): boolean {
  const clean = (uriOrPath || '').trim();
  if (!clean.startsWith('/')) {
    return false;
  }
  for (let i = 0; i < clean.length; i++) {
    const code = clean.charCodeAt(i);
    if (code <= 0x1F || code === 0x7F) {
      return false;
    }
  }
  return true;
}

function copyRecord(src: Record<string, Object>): Record<string, Object> {
  const out: Record<string, Object> = {};
  const keys = Object.keys(src);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    out[k] = src[k];
  }
  return out;
}

function dropRecordKey(src: Record<string, Object>, omitKey: string): Record<string, Object> {
  const out: Record<string, Object> = {};
  const keys = Object.keys(src);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    if (k !== omitKey) {
      out[k] = src[k];
    }
  }
  return out;
}

/**
 * Ensures serialized diagnostics JSON stays within `maxBytes` UTF-8 bytes (default 32 KB),
 * progressively trimming verbose arrays/snapshots before pruning large custom fields.
 */
export function capDiagnosticsPayload(
  diagnostics: Record<string, Object>,
  maxBytes: number = MAX_DIAGNOSTICS_BYTES
): Record<string, Object> {
  const safeCap = Math.max(512, Math.floor(maxBytes));
  if (utf8ByteLength(JSON.stringify(diagnostics)) <= safeCap) {
    return diagnostics;
  }

  let cur: Record<string, Object> = copyRecord(diagnostics);
  cur['diagnostics_truncated'] = true;

  // Step 1: Trim verbose diag_snapshot arrays first, then drop diag_snapshot if still oversized
  const rawSnap = cur['diag_snapshot'];
  if (rawSnap && typeof rawSnap === 'object' && !Array.isArray(rawSnap)) {
    const snap = copyRecord(rawSnap as Record<string, Object>);
    if (Array.isArray(snap['recentLogs'])) {
      snap['recentLogs'] = (snap['recentLogs'] as Object[]).slice(0, 10) as Object;
    }
    if (Array.isArray(snap['recentTraces'])) {
      snap['recentTraces'] = (snap['recentTraces'] as Object[]).slice(0, 8) as Object;
    }
    cur['diag_snapshot'] = snap as Object;
    if (utf8ByteLength(JSON.stringify(cur)) <= safeCap) {
      return cur;
    }
    cur = dropRecordKey(cur, 'diag_snapshot');
    if (utf8ByteLength(JSON.stringify(cur)) <= safeCap) {
      return cur;
    }
  }

  // Step 2: Trim recent_faults stack excerpts, then drop recent_faults
  if (Array.isArray(cur['recent_faults'])) {
    const faults = cur['recent_faults'] as Object[];
    const compact: Object[] = [];
    const limit = Math.min(2, faults.length);
    for (let i = 0; i < limit; i++) {
      const f = faults[i];
      if (f && typeof f === 'object') {
        const rec = copyRecord(f as Record<string, Object>);
        if (typeof rec['stackExcerpt'] === 'string') {
          rec['stackExcerpt'] = (rec['stackExcerpt'] as string).slice(0, 200);
        }
        compact.push(rec as Object);
      }
    }
    cur['recent_faults'] = compact as Object;
    if (utf8ByteLength(JSON.stringify(cur)) <= safeCap) {
      return cur;
    }
    cur = dropRecordKey(cur, 'recent_faults');
    if (utf8ByteLength(JSON.stringify(cur)) <= safeCap) {
      return cur;
    }
  }

  // Step 3: Trim breadcrumbs
  if (Array.isArray(cur['breadcrumbs'])) {
    const crumbs = cur['breadcrumbs'] as Object[];
    cur['breadcrumbs'] = crumbs.slice(-8) as Object;
    if (utf8ByteLength(JSON.stringify(cur)) <= safeCap) {
      return cur;
    }
    cur = dropRecordKey(cur, 'breadcrumbs');
    if (utf8ByteLength(JSON.stringify(cur)) <= safeCap) {
      return cur;
    }
  }

  // Step 4: Trim recent_errors
  if (Array.isArray(cur['recent_errors'])) {
    const errs = cur['recent_errors'] as Object[];
    cur['recent_errors'] = errs.slice(-3) as Object;
    if (utf8ByteLength(JSON.stringify(cur)) <= safeCap) {
      return cur;
    }
    cur = dropRecordKey(cur, 'recent_errors');
    if (utf8ByteLength(JSON.stringify(cur)) <= safeCap) {
      return cur;
    }
  }

  // Step 5: Drop largest non-core keys until within budget
  const protectedKeys: string[] = [
    'sdk_version',
    'sdk_api_version',
    'qseries_kits',
    'qseries_kits_summary',
    'thermal_tier',
    'diagnostics_truncated'
  ];
  while (utf8ByteLength(JSON.stringify(cur)) > safeCap) {
    const keys = Object.keys(cur);
    let largestKey = '';
    let largestSize = -1;
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      if (protectedKeys.indexOf(k) >= 0) {
        continue;
      }
      const sz = utf8ByteLength(JSON.stringify(cur[k]));
      if (sz > largestSize) {
        largestSize = sz;
        largestKey = k;
      }
    }
    if (largestKey.length === 0) {
      break;
    }
    cur = dropRecordKey(cur, largestKey);
  }
  return cur;
}

export class QBugReporter {
  static readonly SDK_VERSION: string = '@qseries/qdiagnosticskit@1.1.0';
  private static config: QBugReporterConfig | null = null;
  private static appContext: common.Context | null = null;
  private static bootstrapEndpoint: string = '';
  private static bootstrapOptions: QBugReporterServerInitOptions | null = null;
  private static bootstrapInFlight: Promise<boolean> | null = null;
  private static breadcrumbs: BugBreadcrumb[] = [];
  private static recentErrors: BugCapturedError[] = [];
  private static draftState: BugDraftState | null = null;
  private static autoDiagInstalled: boolean = false;
  private static thermalListenerAttached: boolean = false;
  private static kitVersions: Record<string, QKitVersionInfo> = {};
  private static kitMonorepoCommit: string = '';
  private static kitSyncedAt: string = '';

  private static readonly diagLogForwarder: QDiagLogListener = (entry: QDiagLogEntry): void => {
    if (entry.tag.startsWith('CrashMonitor.')) {
      return;
    }
    if (entry.level === 'ERR') {
      QBugReporter.recordError(entry.message, entry.tag);
    } else if (entry.level === 'WARN') {
      QBugReporter.addBreadcrumb(entry.tag, `[WARN] ${entry.message}`);
    } else {
      QBugReporter.addBreadcrumb(entry.tag, entry.message);
    }
  };

  private static readonly thermalDiagListener: QThermalListener = (tier: QThermalTier, level: number): void => {
    QDiagLogger.warn('Thermal', `tier=${tier} level=${level}`);
  };

  static init(context: common.Context, config: QBugReporterConfig): void {
    QBugReporter.appContext = context.getApplicationContext();
    QBugReporter.config = {
      endpoint: config.endpoint.replace(/\/+$/, ''),
      ingestKey: config.ingestKey.trim(),
      diagnosticProvider: config.diagnosticProvider,
      authTokenProvider: config.authTokenProvider,
      localeProvider: config.localeProvider
    };
    QBugReporter.loadKitVersionsManifestFromContext(context);
  }

  /**
   * Configure the SDK to bootstrap Qmart's write-only ingestKey dynamically from
   * `GET /api/v1/bugs/self-sdk-config` (non-blocking; automatically retried on ensureReady()).
   */
  static initFromServer(
    context: common.Context,
    endpoint: string,
    options?: QBugReporterServerInitOptions
  ): void {
    QBugReporter.appContext = context.getApplicationContext();
    const cleanEndpoint = endpoint.replace(/\/+$/, '');
    QBugReporter.bootstrapEndpoint = cleanEndpoint;
    QBugReporter.bootstrapOptions = options ? options : {};
    if (options && options.fallbackIngestKey && options.fallbackIngestKey.trim().length > 0) {
      QBugReporter.init(context, {
        endpoint: cleanEndpoint,
        ingestKey: options.fallbackIngestKey.trim(),
        diagnosticProvider: options.diagnosticProvider,
        authTokenProvider: options.authTokenProvider,
        localeProvider: options.localeProvider
      });
    } else {
      QBugReporter.loadKitVersionsManifestFromContext(context);
    }
    QBugReporter.ensureReady().catch(() => {});
  }

  static registerKitVersion(
    packageName: string,
    version: string,
    sha256?: string,
    openness?: string
  ): void {
    const cleanPkg = (packageName || '').trim().slice(0, 80);
    const cleanVer = (version || '').trim().slice(0, 40);
    if (cleanPkg.length === 0 || cleanVer.length === 0) {
      return;
    }
    const existing = QBugReporter.kitVersions[cleanPkg];
    const info: QKitVersionInfo = { version: cleanVer };
    const cleanSha = sha256 ? sha256.trim().slice(0, 64) : '';
    if (cleanSha.length > 0) {
      info.sha256 = cleanSha;
    } else if (existing && existing.version === cleanVer && existing.sha256) {
      info.sha256 = existing.sha256;
    }
    const cleanOpenness = openness ? openness.trim().slice(0, 64) : '';
    if (cleanOpenness.length > 0) {
      info.openness = cleanOpenness;
    } else if (existing && existing.version === cleanVer && existing.openness) {
      info.openness = existing.openness;
    }
    QBugReporter.kitVersions[cleanPkg] = info;
  }

  static registerKitVersions(entries: Record<string, QKitVersionInfo>): void {
    if (!entries || typeof entries !== 'object') {
      return;
    }
    const keys = Object.keys(entries);
    for (let i = 0; i < keys.length; i++) {
      const pkg = keys[i];
      const entry = entries[pkg];
      if (entry && typeof entry === 'object' && typeof entry.version === 'string') {
        QBugReporter.registerKitVersion(pkg, entry.version, entry.sha256, entry.openness);
      }
    }
  }

  static loadKitVersionsManifestFromContext(context: common.Context): boolean {
    try {
      if (!context) {
        return false;
      }
      const appCtx = context.getApplicationContext();
      if (!appCtx || !appCtx.resourceManager) {
        return false;
      }
      const bytes = appCtx.resourceManager.getRawFileContentSync(KIT_VERSIONS_MANIFEST_RAWFILE);
      if (!bytes || bytes.byteLength === 0) {
        return false;
      }
      const decoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
      const rawText = decoder.decodeToString(bytes);
      const text = rawText.startsWith('\uFEFF') ? rawText.slice(1) : rawText;
      const parsed = JSON.parse(text) as RawKitVersionsManifest;
      if (!parsed || typeof parsed !== 'object') {
        return false;
      }
      const commit = typeof parsed.monorepoCommit === 'string'
        ? parsed.monorepoCommit.trim()
        : (typeof parsed.monorepo_commit === 'string' ? parsed.monorepo_commit.trim() : '');
      const synced = typeof parsed.syncedAt === 'string'
        ? parsed.syncedAt.trim()
        : (typeof parsed.synced_at === 'string' ? parsed.synced_at.trim() : '');
      let registeredCount = 0;
      if (parsed.kits && typeof parsed.kits === 'object') {
        const keys = Object.keys(parsed.kits);
        for (let i = 0; i < keys.length; i++) {
          const pkg = keys[i];
          const entry = parsed.kits[pkg];
          if (entry && typeof entry === 'object' && typeof entry.version === 'string' && entry.version.trim().length > 0) {
            const sha = typeof entry.sha256 === 'string' ? entry.sha256 : undefined;
            const openness = typeof entry.openness === 'string' ? entry.openness : undefined;
            QBugReporter.registerKitVersion(pkg, entry.version, sha, openness);
            registeredCount++;
          }
        }
      }
      if (commit.length > 0) {
        QBugReporter.kitMonorepoCommit = commit.slice(0, 40);
      }
      if (synced.length > 0) {
        QBugReporter.kitSyncedAt = synced.slice(0, 64);
      }
      return registeredCount > 0 || commit.length > 0;
    } catch (_) {
      return false;
    }
  }

  private static getSelfVersion(): string {
    const prefix = `${SELF_PACKAGE_NAME}@`;
    if (QBugReporter.SDK_VERSION.startsWith(prefix)) {
      return QBugReporter.SDK_VERSION.slice(prefix.length);
    }
    return QBugReporter.SDK_VERSION;
  }

  private static cloneKitVersionInfo(src: QKitVersionInfo): QKitVersionInfo {
    const out: QKitVersionInfo = { version: src.version };
    if (src.sha256 && src.sha256.length > 0) {
      out.sha256 = src.sha256;
    }
    if (src.openness && src.openness.length > 0) {
      out.openness = src.openness;
    }
    return out;
  }

  private static mergeBuiltInKitVersion(
    target: Record<string, QKitVersionInfo>,
    packageName: string,
    compiledVersion: string
  ): void {
    const existing = target[packageName];
    const info: QKitVersionInfo = { version: compiledVersion };
    if (existing) {
      if (existing.sha256 && existing.sha256.length > 0) {
        info.sha256 = existing.sha256;
      }
      if (existing.openness && existing.openness.length > 0) {
        info.openness = existing.openness;
      }
    }
    target[packageName] = info;
  }

  static getKitVersionsSnapshot(): QKitVersionsSnapshot {
    const merged: Record<string, QKitVersionInfo> = {};
    const regKeys = Object.keys(QBugReporter.kitVersions);
    for (let i = 0; i < regKeys.length; i++) {
      const pkg = regKeys[i];
      const info = QBugReporter.kitVersions[pkg];
      if (info && info.version) {
        merged[pkg] = QBugReporter.cloneKitVersionInfo(info);
      }
    }
    QBugReporter.mergeBuiltInKitVersion(merged, SELF_PACKAGE_NAME, QBugReporter.getSelfVersion());
    QBugReporter.mergeBuiltInKitVersion(merged, '@qseries/qnetworkkit', QNETWORKKIT_VERSION);
    QBugReporter.mergeBuiltInKitVersion(merged, '@qseries/qlocalizationkit', QLOCALIZATIONKIT_VERSION);

    const sortedKeys = Object.keys(merged).sort();
    const sortedKits: Record<string, QKitVersionInfo> = {};
    for (let i = 0; i < sortedKeys.length; i++) {
      const pkg = sortedKeys[i];
      sortedKits[pkg] = merged[pkg];
    }

    const snapshot: QKitVersionsSnapshot = { kits: sortedKits };
    if (QBugReporter.kitMonorepoCommit.length > 0) {
      snapshot.monorepo_commit = QBugReporter.kitMonorepoCommit;
    }
    if (QBugReporter.kitSyncedAt.length > 0) {
      snapshot.synced_at = QBugReporter.kitSyncedAt;
    }
    return snapshot;
  }

  static formatKitVersionsSummary(): string {
    const snap = QBugReporter.getKitVersionsSnapshot();
    const keys = Object.keys(snap.kits);
    const parts: string[] = [];
    for (let i = 0; i < keys.length; i++) {
      const pkg = keys[i];
      const info = snap.kits[pkg];
      if (info && info.version) {
        parts.push(`${pkg}@${info.version}`);
      }
    }
    const joined = parts.join(', ');
    if (snap.monorepo_commit && snap.monorepo_commit.length > 0) {
      return `${joined} (commit ${snap.monorepo_commit})`;
    }
    return joined;
  }

  /**
   * One-call convenience installer wiring:
   * - `QDiagLogger` configuration & breadcrumb/error forwarding into `QBugReporter`
   * - `QHttpPool` automatic HTTP tracing into `QDiagLogger`
   * - `QCrashMonitor` OS crash/freeze/killed + JS error/rejection capture into `QDiagLogger` & `QBugReporter`
   * - `QThermalMonitor` dedicated listener (without wiping external listeners on uninstall)
   */
  static installAutoDiagnostics(
    context?: common.Context,
    options?: QAutoDiagnosticsOptions
  ): void {
    if (context) {
      try {
        QBugReporter.appContext = context.getApplicationContext();
      } catch (_) {}
    }

    if (options) {
      const logOpts: QDiagLoggerOptions = {};
      if (options.appName !== undefined) logOpts.appName = options.appName;
      if (options.hilogDomain !== undefined) logOpts.hilogDomain = options.hilogDomain;
      if (options.hilogTag !== undefined) logOpts.hilogTag = options.hilogTag;
      if (options.storageRevKey !== undefined) logOpts.storageRevKey = options.storageRevKey;
      QDiagLogger.configure(logOpts);
    }

    QCrashMonitor.setErrorRecorder((msg: string, ctx: string): void => {
      QBugReporter.recordError(msg, ctx);
    });

    if (!QBugReporter.autoDiagInstalled) {
      QDiagLogger.addLogListener(QBugReporter.diagLogForwarder);
      QBugReporter.autoDiagInstalled = true;
    }

    if (!options || options.enableHttpTracing !== false) {
      QDiagLogger.attachToHttpPool();
    }

    if ((!options || options.enableThermalMonitor !== false) && !QBugReporter.thermalListenerAttached) {
      QThermalMonitor.addListener(QBugReporter.thermalDiagListener);
      QBugReporter.thermalListenerAttached = true;
    }

    const crashOpts: QCrashMonitorOptions = {
      watcherName: options?.watcherName,
      crashLogDir: options?.crashLogDir,
      scanExistingLogs: options?.scanExistingLogs,
      onFault: options?.onFault
    };
    QCrashMonitor.start(crashOpts);
  }

  static uninstallAutoDiagnostics(): void {
    QCrashMonitor.stop();
    QDiagLogger.detachFromHttpPool();
    if (QBugReporter.autoDiagInstalled) {
      QDiagLogger.removeLogListener(QBugReporter.diagLogForwarder);
      QBugReporter.autoDiagInstalled = false;
    }
    // Remove ONLY our own thermal listener — never call global QThermalMonitor.shutdown()
    // so external listeners registered by the host app remain intact!
    if (QBugReporter.thermalListenerAttached) {
      QThermalMonitor.removeListener(QBugReporter.thermalDiagListener);
      QBugReporter.thermalListenerAttached = false;
    }
  }

  static isInitialized(): boolean {
    return QBugReporter.config !== null && QBugReporter.config.ingestKey.length > 0;
  }

  static addBreadcrumb(category: string, message: string, data?: Record<string, string>): void {
    let safeData: Record<string, string> | undefined = undefined;
    if (data) {
      safeData = {};
      const keys = Object.keys(data);
      for (let i = 0; i < keys.length; i++) {
        const k = keys[i];
        safeData[k] = redactSecretsInText(data[k] || '').slice(0, 120);
      }
    }
    const entry: BugBreadcrumb = {
      at: new Date().toISOString(),
      category: (category || 'app').trim().slice(0, 40),
      message: redactSecretsInText((message || '').trim()).slice(0, 240),
      data: safeData
    };
    if (QBugReporter.breadcrumbs.length >= MAX_BREADCRUMBS) {
      QBugReporter.breadcrumbs = QBugReporter.breadcrumbs.slice(-(MAX_BREADCRUMBS - 1));
    }
    QBugReporter.breadcrumbs.push(entry);
  }

  static recordError(err: Object | string, context?: string): void {
    const rawMsg = typeof err === 'string' ? err : (err instanceof Error ? (err.message || String(err)) : String(err));
    const entry: BugCapturedError = {
      at: new Date().toISOString(),
      message: redactSecretsInText(rawMsg.trim()).slice(0, 320),
      context: context ? context.trim().slice(0, 120) : undefined
    };
    if (QBugReporter.recentErrors.length >= MAX_ERRORS) {
      QBugReporter.recentErrors = QBugReporter.recentErrors.slice(-(MAX_ERRORS - 1));
    }
    QBugReporter.recentErrors.push(entry);
  }

  static getBreadcrumbCount(): number {
    return QBugReporter.breadcrumbs.length;
  }

  static getCapturedErrorCount(): number {
    return QBugReporter.recentErrors.length;
  }

  static getBreadcrumbs(): BugBreadcrumb[] {
    return QBugReporter.breadcrumbs.slice();
  }

  static getCapturedErrors(): BugCapturedError[] {
    return QBugReporter.recentErrors.slice();
  }

  static saveDraft(draft: BugDraftState): void {
    const copiedAttachments: BugUploadedAttachment[] = [];
    if (draft.attachments && draft.attachments.length > 0) {
      for (let i = 0; i < draft.attachments.length; i++) {
        const a = draft.attachments[i];
        copiedAttachments.push({
          uri: a.uri,
          name: a.name,
          token: a.token,
          kind: a.kind,
          sizeMb: a.sizeMb
        });
      }
    }
    QBugReporter.draftState = {
      title: draft.title,
      description: draft.description,
      category: draft.category,
      severity: draft.severity,
      contact: draft.contact,
      includeDiagnostics: draft.includeDiagnostics,
      attachments: copiedAttachments
    };
  }

  static loadDraft(): BugDraftState | null {
    if (!QBugReporter.draftState) {
      return null;
    }
    const d = QBugReporter.draftState;
    const copiedAttachments: BugUploadedAttachment[] = [];
    if (d.attachments) {
      for (let i = 0; i < d.attachments.length; i++) {
        const a = d.attachments[i];
        copiedAttachments.push({
          uri: a.uri,
          name: a.name,
          token: a.token,
          kind: a.kind,
          sizeMb: a.sizeMb
        });
      }
    }
    return {
      title: d.title,
      description: d.description,
      category: d.category,
      severity: d.severity,
      contact: d.contact,
      includeDiagnostics: d.includeDiagnostics,
      attachments: copiedAttachments
    };
  }

  static clearDraft(): void {
    QBugReporter.draftState = null;
  }

  static reset(): void {
    QBugReporter.uninstallAutoDiagnostics();
    QBugReporter.config = null;
    QBugReporter.appContext = null;
    QBugReporter.bootstrapEndpoint = '';
    QBugReporter.bootstrapOptions = null;
    QBugReporter.bootstrapInFlight = null;
    QBugReporter.breadcrumbs = [];
    QBugReporter.recentErrors = [];
    QBugReporter.draftState = null;
    QBugReporter.kitVersions = {};
    QBugReporter.kitMonorepoCommit = '';
    QBugReporter.kitSyncedAt = '';
  }

  static nativeSheetOptions(
    darkMode: boolean,
    preferCenter: boolean = false,
    onDisappear?: () => void
  ): SheetOptions {
    return {
      detents: [SheetSize.LARGE],
      preferType: preferCenter ? SheetType.CENTER : SheetType.BOTTOM,
      dragBar: true,
      showClose: false,
      enableOutsideInteractive: false,
      backgroundColor: darkMode ? '#0D0E12' : '#F1F3F5',
      blurStyle: BlurStyle.COMPONENT_THICK,
      onDisappear: (): void => {
        if (onDisappear) {
          onDisappear();
        }
      }
    };
  }

  static async ensureReady(): Promise<boolean> {
    if (QBugReporter.isInitialized()) {
      return true;
    }
    if (!QBugReporter.bootstrapEndpoint || !QBugReporter.appContext) {
      return false;
    }
    if (QBugReporter.bootstrapInFlight) {
      return await QBugReporter.bootstrapInFlight;
    }
    const loader: Promise<boolean> = QBugReporter.fetchSelfSdkConfig();
    QBugReporter.bootstrapInFlight = loader;
    try {
      return await loader;
    } finally {
      if (QBugReporter.bootstrapInFlight === loader) {
        QBugReporter.bootstrapInFlight = null;
      }
    }
  }

  private static async fetchSelfSdkConfig(): Promise<boolean> {
    const endpoint = QBugReporter.bootstrapEndpoint;
    const opts = QBugReporter.bootstrapOptions;
    if (!endpoint) {
      return false;
    }
    try {
      const resp = await QHttpPool.requestText(`${endpoint}/api/v1/bugs/self-sdk-config`, {
        pool: BUG_HTTP_POOL,
        method: 'GET',
        headers: { 'Accept': 'application/json' },
        connectTimeoutMs: 8000,
        readTimeoutMs: 12000
      });
      if (resp.status < 200 || resp.status >= 300 || resp.body.length === 0) {
        return false;
      }
      const parsed = JSON.parse(resp.body) as SelfSdkConfigResponse;
      if (parsed.enabled && parsed.ingest_key && parsed.ingest_key.trim().length > 0) {
        let resolvedEndpoint = endpoint;
        if (parsed.endpoint && parsed.endpoint.trim().length > 0) {
          const candidate = parsed.endpoint.trim().replace(/\/+$/, '');
          if (!isValidPublicHttpsUrl(candidate)) {
            return false;
          }
          resolvedEndpoint = candidate;
        }
        QBugReporter.config = {
          endpoint: resolvedEndpoint,
          ingestKey: parsed.ingest_key.trim(),
          diagnosticProvider: opts?.diagnosticProvider,
          authTokenProvider: opts?.authTokenProvider,
          localeProvider: opts?.localeProvider
        };
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  static async collectTelemetry(): Promise<BugDeviceTelemetry> {
    let versionName = '';
    let versionCode = 0;
    try {
      const info = await bundleManager.getBundleInfoForSelf(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      versionName = info.versionName || '';
      versionCode = info.versionCode || 0;
    } catch (_) {
      // ignore if unavailable in previewer or tests
    }

    const rawType = (deviceInfo.deviceType || 'phone').toLowerCase();
    let normalizedType = 'phone';
    if (rawType.includes('tablet')) {
      normalizedType = 'tablet';
    } else if (rawType.includes('2in1') || rawType.includes('pc')) {
      normalizedType = 'pc_2in1';
    }

    const model = deviceInfo.marketName || deviceInfo.productModel || 'HarmonyOS Device';
    const osVersion = `${deviceInfo.osFullName || 'HarmonyOS'} (API ${deviceInfo.sdkApiVersion || 0})`;
    const locale = QBugReporter.getCurrentLocale();

    return {
      appVersionName: versionName,
      appVersionCode: versionCode,
      deviceType: normalizedType,
      deviceModel: model,
      osVersion: osVersion,
      locale: locale
    };
  }

  static detectMimeType(uriOrName: string): string {
    const clean = (uriOrName || '').split('#')[0].split('?')[0].trim().toLowerCase();
    if (clean.endsWith('.mp4')) return 'video/mp4';
    if (clean.endsWith('.mov')) return 'video/quicktime';
    if (clean.endsWith('.mkv')) return 'video/x-matroska';
    if (clean.endsWith('.webm')) return 'video/webm';
    if (clean.endsWith('.3gp') || clean.endsWith('.3gpp')) return 'video/3gpp';
    if (clean.endsWith('.m4v')) return 'video/x-m4v';
    if (clean.endsWith('.png')) return 'image/png';
    if (clean.endsWith('.webp')) return 'image/webp';
    if (clean.endsWith('.gif')) return 'image/gif';
    if (clean.endsWith('.heic') || clean.endsWith('.heif')) return 'image/heic';
    if (clean.endsWith('.jpg') || clean.endsWith('.jpeg')) return 'image/jpeg';
    if (clean.endsWith('.json')) return 'application/json';
    if (clean.endsWith('.log') || clean.endsWith('.txt')) return 'text/plain';
    return 'application/octet-stream';
  }

  /**
   * Upload a local file or media URI without freezing the UI thread:
   * - Validates size asynchronously via `fileIo.open`/`fileIo.stat`.
   * - For local POSIX paths, prefers zero-copy native streaming multipart (`rcp.MultipartForm`
   *   with `contentOrPath`, then `@kit.NetworkKit` `multiFormDataList` with `filePath`) so large
   *   videos never balloon JS heap memory.
   * - Falls back cleanly to async chunked reading (`readBytesFromUriAsync`) + `uploadAttachmentBytes`
   *   only for non-POSIX URIs or when streaming multipart APIs are unavailable.
   */
  static async uploadAttachmentFromUri(
    fileUriOrPath: string,
    fileName: string,
    mimeType: string
  ): Promise<BugAttachmentUploadResult> {
    await QBugReporter.ensureReady();
    const cfg = QBugReporter.requireConfig();
    const safeName = sanitizeMultipartFileName(fileName);
    const safeMime = sanitizeMultipartMimeType(mimeType);
    const isVideo = safeMime.startsWith('video/');
    const maxBytes = isVideo ? MAX_VIDEO_BYTES : MAX_IMAGE_OR_LOG_BYTES;

    await QBugReporter.validateAttachmentSizeAsync(fileUriOrPath, maxBytes);

    if (isLocalFilePath(fileUriOrPath)) {
      const rcpAttempt = await QBugReporter.tryUploadStreamingRcp(cfg, fileUriOrPath, safeName, safeMime);
      if (rcpAttempt.handled) {
        return QBugReporter.parseAttachmentResponse(rcpAttempt.status, rcpAttempt.body);
      }

      const httpAttempt = await QBugReporter.tryUploadStreamingHttp(cfg, fileUriOrPath, safeName, safeMime);
      if (httpAttempt.handled) {
        return QBugReporter.parseAttachmentResponse(httpAttempt.status, httpAttempt.body);
      }
    }

    const bytes = await QBugReporter.readBytesFromUriAsync(fileUriOrPath, maxBytes);
    return await QBugReporter.uploadAttachmentBytes(bytes, safeName, safeMime, cfg);
  }

  private static async tryUploadStreamingRcp(
    cfg: QBugReporterConfig,
    filePath: string,
    safeName: string,
    safeMime: string
  ): Promise<StreamingUploadAttempt> {
    let session: rcp.Session | null = null;
    let request: rcp.Request | null = null;
    try {
      session = rcp.createSession();
      const formFields: rcp.MultipartFormFields = {};
      const filePart: rcp.FormFieldFileValue = {
        contentType: safeMime,
        remoteFileName: safeName,
        contentOrPath: filePath
      };
      formFields['file'] = filePart;
      const form = new rcp.MultipartForm(formFields);
      const reqHeaders: rcp.RequestHeaders = {
        'X-Qmart-Bug-Key': cfg.ingestKey
      };
      const reqCfg: rcp.Configuration = {
        transfer: {
          timeout: {
            connectMs: 30000,
            transferMs: 120000
          }
        }
      };
      request = new rcp.Request(
        `${cfg.endpoint}/api/v1/bugs/attachments`,
        'POST',
        reqHeaders,
        form,
        undefined,
        undefined,
        reqCfg
      );
    } catch (_) {
      if (session !== null) {
        try {
          session.close();
        } catch (_) {}
      }
      return { handled: false, status: 0, body: '' };
    }

    try {
      const resp = await session.fetch(request);
      const body = resp.toString() ?? '';
      return { handled: true, status: resp.statusCode, body: body };
    } catch (err) {
      const rec = err as Record<string, Object | undefined>;
      const code = Number(rec ? rec['code'] : 0);
      if (code === 801 || code === 1007900002) {
        return { handled: false, status: 0, body: '' };
      }
      throw err instanceof Error ? err : new Error(String(err));
    } finally {
      try {
        session.close();
      } catch (_) {}
    }
  }

  private static async tryUploadStreamingHttp(
    cfg: QBugReporterConfig,
    filePath: string,
    safeName: string,
    safeMime: string
  ): Promise<StreamingUploadAttempt> {
    let client: http.HttpRequest | null = null;
    try {
      client = http.createHttp();
    } catch (_) {
      return { handled: false, status: 0, body: '' };
    }
    try {
      const formPart: http.MultiFormData = {
        name: 'file',
        contentType: safeMime,
        filePath: filePath,
        remoteFileName: safeName
      };
      const opts: http.HttpRequestOptions = {
        method: http.RequestMethod.POST,
        header: {
          'Content-Type': 'multipart/form-data',
          'X-Qmart-Bug-Key': cfg.ingestKey
        },
        multiFormDataList: [formPart],
        expectDataType: http.HttpDataType.STRING,
        usingCache: false,
        connectTimeout: 30000,
        readTimeout: 120000
      };
      const resp = await client.request(`${cfg.endpoint}/api/v1/bugs/attachments`, opts);
      const body = typeof resp.result === 'string' ? resp.result : '';
      return { handled: true, status: resp.responseCode, body: body };
    } catch (err) {
      const rec = err as Record<string, Object | undefined>;
      const code = Number(rec ? rec['code'] : 0);
      const msg = String(rec ? rec['message'] : err).toLowerCase();
      if (code === 801 || msg.includes('unsupported') || msg.includes('not supported') || msg.includes('not implemented')) {
        return { handled: false, status: 0, body: '' };
      }
      throw err instanceof Error ? err : new Error(String(err));
    } finally {
      try {
        client.destroy();
      } catch (_) {}
    }
  }

  private static parseAttachmentResponse(status: number, body: string): BugAttachmentUploadResult {
    if (status < 200 || status >= 300) {
      const friendly = QBugReporter.extractServerErrorMessage(
        body,
        bugT(QBugReporter.getCurrentLocale(), 'err_upload_http', `${status}`)
      );
      throw new Error(friendly);
    }
    return JSON.parse(body) as BugAttachmentUploadResult;
  }

  static async uploadAttachmentBytes(
    bytes: Uint8Array,
    fileName: string,
    mimeType: string,
    cfgOverride?: QBugReporterConfig
  ): Promise<BugAttachmentUploadResult> {
    if (!cfgOverride) {
      await QBugReporter.ensureReady();
    }
    const cfg = cfgOverride || QBugReporter.requireConfig();
    const boundary = `----QBugReporter${Date.now()}`;
    const safeName = sanitizeMultipartFileName(fileName);
    const safeMime = sanitizeMultipartMimeType(mimeType);

    const headerPart = encodeUtf8(
      `--${boundary}\r\n` +
        `Content-Disposition: form-data; name="file"; filename="${safeName}"\r\n` +
        `Content-Type: ${safeMime}\r\n\r\n`
    );
    const footerPart = encodeUtf8(`\r\n--${boundary}--\r\n`);

    const totalLen = headerPart.byteLength + bytes.byteLength + footerPart.byteLength;
    const body = new Uint8Array(totalLen);
    body.set(headerPart, 0);
    body.set(bytes, headerPart.byteLength);
    body.set(footerPart, headerPart.byteLength + bytes.byteLength);

    const resp = await QHttpPool.requestText(`${cfg.endpoint}/api/v1/bugs/attachments`, {
      pool: BUG_HTTP_POOL,
      method: 'POST',
      headers: {
        'Content-Type': `multipart/form-data; boundary=${boundary}`,
        'X-Qmart-Bug-Key': cfg.ingestKey
      },
      body: body.buffer,
      connectTimeoutMs: 30000,
      readTimeoutMs: 120000
    });

    return QBugReporter.parseAttachmentResponse(resp.status, resp.body);
  }

  static async submitWithPaths(options: BugSubmitWithPathsOptions): Promise<BugSubmitResponse> {
    const tokens: string[] = [];
    const paths = options.attachmentPaths || [];
    for (let i = 0; i < paths.length; i++) {
      const uri = paths[i];
      if (!uri || uri.trim().length === 0) {
        continue;
      }
      const cleanPath = uri.split('#')[0].split('?')[0];
      const parts = cleanPath.split('/');
      const rawName = parts.length > 0 ? parts[parts.length - 1] : `attachment_${i}`;
      const mime = QBugReporter.detectMimeType(uri);
      const uploaded = await QBugReporter.uploadAttachmentFromUri(uri, rawName, mime);
      tokens.push(uploaded.upload_token);
    }
    return await QBugReporter.submit({
      title: options.title,
      description: options.description,
      severity: options.severity,
      category: options.category,
      reporterContact: options.reporterContact,
      attachmentTokens: tokens,
      includeDiagnostics: options.includeDiagnostics,
      extraDiagnostics: options.extraDiagnostics
    });
  }

  static async submitBug(options: BugSubmitWithPathsOptions): Promise<BugSubmitResponse> {
    return await QBugReporter.submitWithPaths(options);
  }

  static async submit(options: BugSubmitOptions): Promise<BugSubmitResponse> {
    await QBugReporter.ensureReady();
    const cfg = QBugReporter.requireConfig();
    const telemetry = await QBugReporter.collectTelemetry();
    const attachDiag = options.includeDiagnostics !== false;

    let diagnostics: Record<string, Object> | undefined = undefined;
    if (attachDiag) {
      const baseDiag: Record<string, Object> = {};
      baseDiag['sdk_version'] = QBugReporter.SDK_VERSION;
      baseDiag['sdk_api_version'] = deviceInfo.sdkApiVersion || 0;
      baseDiag['qseries_kits'] = QBugReporter.getKitVersionsSnapshot() as Object;
      baseDiag['qseries_kits_summary'] = QBugReporter.formatKitVersionsSummary();
      try {
        baseDiag['thermal_tier'] = QThermalMonitor.peekTier();
      } catch (_) {}
      if (QBugReporter.breadcrumbs.length > 0) {
        baseDiag['breadcrumbs'] = QBugReporter.breadcrumbs as Object;
      }
      if (QBugReporter.recentErrors.length > 0) {
        baseDiag['recent_errors'] = QBugReporter.recentErrors as Object;
      }
      const diagLogs = QDiagLogger.getLogs();
      const diagTraces = QDiagLogger.getTraces();
      if (diagLogs.length > 0 || diagTraces.length > 0) {
        baseDiag['diag_snapshot'] = QDiagLogger.buildSnapshot() as Object;
      }
      const faults = QCrashMonitor.getRecentFaults();
      if (faults.length > 0) {
        baseDiag['recent_faults'] = faults.slice(0, 5) as Object;
      }
      diagnostics = baseDiag;
      if (cfg.diagnosticProvider) {
        try {
          const customDiag = await cfg.diagnosticProvider();
          if (customDiag) {
            diagnostics = QBugReporter.mergeDiagnostics(diagnostics, customDiag);
          }
        } catch (_) {
          // ignore diagnostic provider failure
        }
      }
    }
    if (options.extraDiagnostics) {
      diagnostics = diagnostics
        ? QBugReporter.mergeDiagnostics(diagnostics, options.extraDiagnostics)
        : options.extraDiagnostics;
    }
    if (diagnostics) {
      diagnostics = capDiagnosticsPayload(diagnostics, MAX_DIAGNOSTICS_BYTES);
    }

    const payload: PendingDraftPayload = {
      title: options.title.trim(),
      description: options.description.trim(),
      severity: options.severity || 'normal',
      category: options.category || 'other',
      source: 'app_sdk',
      app_version_name: telemetry.appVersionName,
      app_version_code: telemetry.appVersionCode,
      device_type: telemetry.deviceType,
      device_model: attachDiag ? telemetry.deviceModel : '',
      os_version: attachDiag ? telemetry.osVersion : '',
      locale: telemetry.locale,
      reporter_contact: options.reporterContact?.trim() || undefined,
      diagnostics: diagnostics,
      attachment_tokens: options.attachmentTokens || []
    };

    const reqHeaders: Record<string, string> = {
      'Content-Type': 'application/json',
      'X-Qmart-Bug-Key': cfg.ingestKey
    };
    if (cfg.authTokenProvider) {
      try {
        const bearer = await cfg.authTokenProvider();
        if (bearer && bearer.trim().length > 0) {
          reqHeaders['Authorization'] = `Bearer ${bearer.trim()}`;
        }
      } catch (_) {
        // fallback cleanly to anonymous submission
      }
    }

    const resp = await QHttpPool.requestText(`${cfg.endpoint}/api/v1/sdk/bugs`, {
      pool: BUG_HTTP_POOL,
      method: 'POST',
      headers: reqHeaders,
      body: JSON.stringify(payload),
      connectTimeoutMs: 15000,
      readTimeoutMs: 30000
    });

    if (resp.status < 200 || resp.status >= 300) {
      const friendly = QBugReporter.extractServerErrorMessage(
        resp.body,
        bugT(QBugReporter.getCurrentLocale(), 'err_submit_http', `${resp.status}`)
      );
      throw new Error(friendly);
    }
    QBugReporter.clearDraft();
    return JSON.parse(resp.body) as BugSubmitResponse;
  }

  static async submitReport(options: BugSubmitOptions): Promise<BugSubmitResponse> {
    return await QBugReporter.submit(options);
  }

  private static extractServerErrorMessage(rawText: string, fallback: string): string {
    const trimmed = (rawText || '').trim();
    if (trimmed.length === 0) {
      return fallback;
    }
    try {
      const parsed = JSON.parse(trimmed) as ServerErrorPayload;
      if (typeof parsed.detail === 'string' && parsed.detail.trim().length > 0) {
        return parsed.detail.trim();
      }
      if (typeof parsed.message === 'string' && parsed.message.trim().length > 0) {
        return parsed.message.trim();
      }
    } catch (_) {
      // plain text fallback
    }
    return fallback;
  }

  static getCurrentLocale(): string {
    const cfgProvider = QBugReporter.config?.localeProvider;
    if (cfgProvider) {
      try {
        const provided = cfgProvider();
        if (provided && provided.trim().length > 0 && provided.trim().toLowerCase() !== 'system') {
          return provided.trim();
        }
      } catch (_) {}
    }
    const bootProvider = QBugReporter.bootstrapOptions?.localeProvider;
    if (bootProvider) {
      try {
        const provided = bootProvider();
        if (provided && provided.trim().length > 0 && provided.trim().toLowerCase() !== 'system') {
          return provided.trim();
        }
      } catch (_) {}
    }
    try {
      const runtimeLoc = QLocalization.getLocale();
      if (runtimeLoc && runtimeLoc.trim().length > 0 && runtimeLoc.trim().toLowerCase() !== 'system') {
        return runtimeLoc.trim();
      }
    } catch (_) {}
    return 'en-US';
  }

  private static requireConfig(): QBugReporterConfig {
    if (!QBugReporter.config || !QBugReporter.config.ingestKey) {
      throw new Error(bugT(QBugReporter.getCurrentLocale(), 'err_not_initialized'));
    }
    return QBugReporter.config;
  }

  private static async validateAttachmentSizeAsync(uriOrPath: string, maxBytes: number): Promise<number> {
    const file = await fileIo.open(uriOrPath, fileIo.OpenMode.READ_ONLY);
    try {
      const stat = await fileIo.stat(file.fd);
      if (stat.size <= 0) {
        throw new Error(bugT(QBugReporter.getCurrentLocale(), 'err_empty_file'));
      }
      if (stat.size > maxBytes) {
        const limitMb = Math.round(maxBytes / (1024 * 1024));
        throw new Error(bugT(QBugReporter.getCurrentLocale(), 'err_file_too_large', `${limitMb}`));
      }
      return stat.size;
    } finally {
      try {
        await fileIo.close(file);
      } catch (_) {}
    }
  }

  static async readBytesFromUriAsync(uriOrPath: string, maxBytes: number): Promise<Uint8Array> {
    const file = await fileIo.open(uriOrPath, fileIo.OpenMode.READ_ONLY);
    try {
      const stat = await fileIo.stat(file.fd);
      if (stat.size <= 0) {
        throw new Error(bugT(QBugReporter.getCurrentLocale(), 'err_empty_file'));
      }
      if (stat.size > maxBytes) {
        const limitMb = Math.round(maxBytes / (1024 * 1024));
        throw new Error(bugT(QBugReporter.getCurrentLocale(), 'err_file_too_large', `${limitMb}`));
      }
      const expectedSize = stat.size;
      const out = new Uint8Array(expectedSize);
      const chunkSize = Math.min(expectedSize, ASYNC_READ_CHUNK_BYTES);
      const chunkBuf = new ArrayBuffer(chunkSize);
      const chunkView = new Uint8Array(chunkBuf);
      let totalRead = 0;

      while (totalRead < expectedSize) {
        const remaining = expectedSize - totalRead;
        const toRead = Math.min(chunkSize, remaining);
        const bytesRead = await fileIo.read(file.fd, chunkBuf, { offset: totalRead, length: toRead });
        if (bytesRead <= 0) {
          break;
        }
        const actual = Math.min(bytesRead, remaining);
        out.set(chunkView.subarray(0, actual), totalRead);
        totalRead += actual;
      }

      if (totalRead <= 0) {
        throw new Error(bugT(QBugReporter.getCurrentLocale(), 'err_empty_file'));
      }
      return totalRead === expectedSize ? out : out.slice(0, totalRead);
    } finally {
      try {
        await fileIo.close(file);
      } catch (_) {}
    }
  }

  private static mergeDiagnostics(
    base: Record<string, Object>,
    extra: Record<string, Object>
  ): Record<string, Object> {
    const out: Record<string, Object> = {};
    const baseKeys = Object.keys(base);
    for (let i = 0; i < baseKeys.length; i++) {
      const k = baseKeys[i];
      out[k] = base[k];
    }
    const extraKeys = Object.keys(extra);
    for (let i = 0; i < extraKeys.length; i++) {
      const k = extraKeys[i];
      out[k] = extra[k];
    }
    return out;
  }
}

// Automatically connect QCrashMonitor faults to QBugReporter.recordError without circular module imports.
QCrashMonitor.setErrorRecorder((msg: string, ctx: string): void => {
  QBugReporter.recordError(msg, ctx);
});
