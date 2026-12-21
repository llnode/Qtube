import { common, bundleManager } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { bugT } from './BugReporterI18n';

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

export interface BugDraftState {
  title: string;
  description: string;
  category: BugCategory;
  severity: BugSeverity;
  contact: string;
  includeDiagnostics: boolean;
}

export interface QmartBugSdkConfig {
  /** Qmart API base URL, e.g. https://mart.qabc.net */
  endpoint: string;
  /** Write-only per-app SDK Ingest Key (qmb_live_...) created in Qmart Developer Console */
  ingestKey: string;
  /** Optional hook returning structured app diagnostics (recent logs, active screen, etc., <= 32 KB JSON) */
  diagnosticProvider?: () => Promise<Record<string, Object>> | Record<string, Object>;
  /** Optional QID / user Bearer token provider (omit for pure anonymous reporting; enables QID tier & fix push) */
  authTokenProvider?: () => Promise<string | null>;
  /** Optional locale string provider (defaults to zh-Hans) */
  localeProvider?: () => string;
}

export interface QmartBugSdkServerInitOptions {
  /** Optional fallback ingestKey if server bootstrap endpoint is unavailable */
  fallbackIngestKey?: string;
  diagnosticProvider?: () => Promise<Record<string, Object>> | Record<string, Object>;
  authTokenProvider?: () => Promise<string | null>;
  localeProvider?: () => string;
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

const MAX_BREADCRUMBS = 30;
const MAX_ERRORS = 10;
const MAX_IMAGE_OR_LOG_BYTES = 25 * 1024 * 1024;
const MAX_VIDEO_BYTES = 50 * 1024 * 1024;

export class QmartBugSdk {
  static readonly SDK_VERSION: string = '1.1.0';
  private static config: QmartBugSdkConfig | null = null;
  private static appContext: common.Context | null = null;
  private static bootstrapEndpoint: string = '';
  private static bootstrapOptions: QmartBugSdkServerInitOptions | null = null;
  private static bootstrapInFlight: Promise<boolean> | null = null;
  private static breadcrumbs: BugBreadcrumb[] = [];
  private static recentErrors: BugCapturedError[] = [];
  private static draftState: BugDraftState | null = null;

  static init(context: common.Context, config: QmartBugSdkConfig): void {
    QmartBugSdk.appContext = context.getApplicationContext();
    QmartBugSdk.config = {
      endpoint: config.endpoint.replace(/\/+$/, ''),
      ingestKey: config.ingestKey.trim(),
      diagnosticProvider: config.diagnosticProvider,
      authTokenProvider: config.authTokenProvider,
      localeProvider: config.localeProvider,
    };
  }

  /**
   * Configure the SDK to bootstrap Qmart's write-only ingestKey dynamically from
   * `GET /api/v1/bugs/self-sdk-config` (non-blocking; automatically retried on ensureReady()).
   */
  static initFromServer(
    context: common.Context,
    endpoint: string,
    options?: QmartBugSdkServerInitOptions
  ): void {
    QmartBugSdk.appContext = context.getApplicationContext();
    const cleanEndpoint = endpoint.replace(/\/+$/, '');
    QmartBugSdk.bootstrapEndpoint = cleanEndpoint;
    QmartBugSdk.bootstrapOptions = options || {};
    if (options && options.fallbackIngestKey && options.fallbackIngestKey.trim().length > 0) {
      QmartBugSdk.init(context, {
        endpoint: cleanEndpoint,
        ingestKey: options.fallbackIngestKey.trim(),
        diagnosticProvider: options.diagnosticProvider,
        authTokenProvider: options.authTokenProvider,
        localeProvider: options.localeProvider,
      });
    }
    QmartBugSdk.ensureReady().catch(() => {});
  }

  static isInitialized(): boolean {
    return QmartBugSdk.config !== null && QmartBugSdk.config.ingestKey.length > 0;
  }

  /**
   * Record a lightweight action/navigation breadcrumb (ring buffer, last 30 events).
   * Automatically attached to diagnostics when the user consents to attach diagnostic info.
   */
  static addBreadcrumb(category: string, message: string, data?: Record<string, string>): void {
    const entry: BugBreadcrumb = {
      at: new Date().toISOString(),
      category: (category || 'app').trim().slice(0, 40),
      message: (message || '').trim().slice(0, 240),
      data: data,
    };
    if (QmartBugSdk.breadcrumbs.length >= MAX_BREADCRUMBS) {
      QmartBugSdk.breadcrumbs = QmartBugSdk.breadcrumbs.slice(-(MAX_BREADCRUMBS - 1));
    }
    QmartBugSdk.breadcrumbs.push(entry);
  }

  /**
   * Record a handled or unhandled runtime error (ring buffer, last 10 errors).
   */
  static recordError(err: Object | string, context?: string): void {
    const msg = typeof err === 'string' ? err : String(err);
    const entry: BugCapturedError = {
      at: new Date().toISOString(),
      message: msg.trim().slice(0, 320),
      context: context ? context.trim().slice(0, 120) : undefined,
    };
    if (QmartBugSdk.recentErrors.length >= MAX_ERRORS) {
      QmartBugSdk.recentErrors = QmartBugSdk.recentErrors.slice(-(MAX_ERRORS - 1));
    }
    QmartBugSdk.recentErrors.push(entry);
  }

  static getBreadcrumbCount(): number {
    return QmartBugSdk.breadcrumbs.length;
  }

  static getCapturedErrorCount(): number {
    return QmartBugSdk.recentErrors.length;
  }

  static saveDraft(draft: BugDraftState): void {
    QmartBugSdk.draftState = {
      title: draft.title,
      description: draft.description,
      category: draft.category,
      severity: draft.severity,
      contact: draft.contact,
      includeDiagnostics: draft.includeDiagnostics,
    };
  }

  static loadDraft(): BugDraftState | null {
    return QmartBugSdk.draftState;
  }

  static clearDraft(): void {
    QmartBugSdk.draftState = null;
  }

  /**
   * Recommended HarmonyOS native `bindSheet` options for presenting `QmartBugReporterSheet`.
   * Example:
   *   `.bindSheet($$this.bugSheetOpen, this.BugSheetBuilder(), QmartBugSdk.nativeSheetOptions(this.darkMode, isWide, () => { this.bugSheetOpen = false; }))`
   */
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
      onDisappear: () => {
        if (onDisappear) {
          onDisappear();
        }
      },
    };
  }

  static async ensureReady(): Promise<boolean> {
    if (QmartBugSdk.isInitialized()) {
      return true;
    }
    if (!QmartBugSdk.bootstrapEndpoint || !QmartBugSdk.appContext) {
      return false;
    }
    if (QmartBugSdk.bootstrapInFlight) {
      return await QmartBugSdk.bootstrapInFlight;
    }
    const loader: Promise<boolean> = QmartBugSdk.fetchSelfSdkConfig();
    QmartBugSdk.bootstrapInFlight = loader;
    try {
      return await loader;
    } finally {
      if (QmartBugSdk.bootstrapInFlight === loader) {
        QmartBugSdk.bootstrapInFlight = null;
      }
    }
  }

  private static async fetchSelfSdkConfig(): Promise<boolean> {
    const endpoint = QmartBugSdk.bootstrapEndpoint;
    const opts = QmartBugSdk.bootstrapOptions;
    if (!endpoint) {
      return false;
    }
    const req = http.createHttp();
    try {
      const resp = await req.request(`${endpoint}/api/v1/bugs/self-sdk-config`, {
        method: http.RequestMethod.GET,
        header: { 'Accept': 'application/json' },
        connectTimeout: 8000,
        readTimeout: 12000,
      });
      if (resp.responseCode < 200 || resp.responseCode >= 300 || typeof resp.result !== 'string') {
        return false;
      }
      const parsed = JSON.parse(resp.result) as SelfSdkConfigResponse;
      if (parsed.enabled && parsed.ingest_key && parsed.ingest_key.trim().length > 0) {
        const resolvedEndpoint = (parsed.endpoint && parsed.endpoint.trim().length > 0)
          ? parsed.endpoint.replace(/\/+$/, '')
          : endpoint;
        QmartBugSdk.config = {
          endpoint: resolvedEndpoint,
          ingestKey: parsed.ingest_key.trim(),
          diagnosticProvider: opts?.diagnosticProvider,
          authTokenProvider: opts?.authTokenProvider,
          localeProvider: opts?.localeProvider,
        };
        return true;
      }
      return false;
    } catch {
      return false;
    } finally {
      req.destroy();
    }
  }

  static async collectTelemetry(): Promise<BugDeviceTelemetry> {
    let versionName = '';
    let versionCode = 0;
    try {
      const info = await bundleManager.getBundleInfoForSelf(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      versionName = info.versionName || '';
      versionCode = info.versionCode || 0;
    } catch {
      // ignore if unavailable in previewer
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
    let locale = 'zh-Hans';
    if (QmartBugSdk.config?.localeProvider) {
      try {
        const customLocale = QmartBugSdk.config.localeProvider();
        if (customLocale && customLocale.trim().length > 0) {
          locale = customLocale.trim();
        }
      } catch {
        // fallback to zh-Hans
      }
    }

    return {
      appVersionName: versionName,
      appVersionCode: versionCode,
      deviceType: normalizedType,
      deviceModel: model,
      osVersion: osVersion,
      locale: locale,
    };
  }

  static detectMimeType(uriOrName: string): string {
    const lower = (uriOrName || '').toLowerCase();
    if (lower.endsWith('.mp4')) return 'video/mp4';
    if (lower.endsWith('.mov')) return 'video/quicktime';
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.heic') || lower.endsWith('.heif')) return 'image/heic';
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.json')) return 'application/json';
    if (lower.endsWith('.log') || lower.endsWith('.txt')) return 'text/plain';
    return 'application/octet-stream';
  }

  /**
   * Upload a local file (image, screen recording video, or text log) to Qmart.
   * All uploaded files are stored in private Cloudflare R2 / Qmart storage and automatically purged once resolved.
   */
  static async uploadAttachmentFromUri(
    fileUriOrPath: string,
    fileName: string,
    mimeType: string
  ): Promise<BugAttachmentUploadResult> {
    await QmartBugSdk.ensureReady();
    const cfg = QmartBugSdk.requireConfig();
    const isVideo = mimeType.startsWith('video/');
    const maxBytes = isVideo ? MAX_VIDEO_BYTES : MAX_IMAGE_OR_LOG_BYTES;
    const bytes = QmartBugSdk.readBytesFromUri(fileUriOrPath, maxBytes);
    return await QmartBugSdk.uploadAttachmentBytes(bytes, fileName, mimeType, cfg);
  }

  static async uploadAttachmentBytes(
    bytes: Uint8Array,
    fileName: string,
    mimeType: string,
    cfgOverride?: QmartBugSdkConfig
  ): Promise<BugAttachmentUploadResult> {
    if (!cfgOverride) {
      await QmartBugSdk.ensureReady();
    }
    const cfg = cfgOverride || QmartBugSdk.requireConfig();
    const boundary = `----QmartBugSdk${Date.now()}`;
    const safeName = fileName.replace(/"/g, '_');
    const encoder = new util.TextEncoder();

    const headerPart = encoder.encodeInto(
      `--${boundary}\r\n` +
        `Content-Disposition: form-data; name="file"; filename="${safeName}"\r\n` +
        `Content-Type: ${mimeType || 'application/octet-stream'}\r\n\r\n`
    );
    const footerPart = encoder.encodeInto(`\r\n--${boundary}--\r\n`);

    const totalLen = headerPart.byteLength + bytes.byteLength + footerPart.byteLength;
    const body = new Uint8Array(totalLen);
    body.set(headerPart, 0);
    body.set(bytes, headerPart.byteLength);
    body.set(footerPart, headerPart.byteLength + bytes.byteLength);

    const req = http.createHttp();
    try {
      const resp = await req.request(`${cfg.endpoint}/api/v1/bugs/attachments`, {
        method: http.RequestMethod.POST,
        header: {
          'Content-Type': `multipart/form-data; boundary=${boundary}`,
          'X-Qmart-Bug-Key': cfg.ingestKey,
        },
        extraData: body.buffer,
        connectTimeout: 30000,
        readTimeout: 120000,
      });

      const rawText = typeof resp.result === 'string' ? resp.result : '';
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        const friendly = QmartBugSdk.extractServerErrorMessage(
          rawText,
          bugT(QmartBugSdk.getCurrentLocale(), 'err_upload_http', `${resp.responseCode}`)
        );
        throw new Error(friendly);
      }
      return JSON.parse(rawText) as BugAttachmentUploadResult;
    } finally {
      req.destroy();
    }
  }

  /**
   * Convenience wrapper accepting local file URIs/paths (`attachmentPaths`), uploading each automatically
   * before calling `submitReport`.
   */
  static async submitBug(options: BugSubmitWithPathsOptions): Promise<BugSubmitResponse> {
    const tokens: string[] = [];
    const paths = options.attachmentPaths || [];
    for (let i = 0; i < paths.length; i++) {
      const uri = paths[i];
      if (!uri || uri.trim().length === 0) continue;
      const parts = uri.split('/');
      const rawName = parts.length > 0 ? parts[parts.length - 1] : `attachment_${i}`;
      const mime = QmartBugSdk.detectMimeType(uri);
      const uploaded = await QmartBugSdk.uploadAttachmentFromUri(uri, rawName, mime);
      tokens.push(uploaded.upload_token);
    }
    return await QmartBugSdk.submitReport({
      title: options.title,
      description: options.description,
      severity: options.severity,
      category: options.category,
      reporterContact: options.reporterContact,
      attachmentTokens: tokens,
      includeDiagnostics: options.includeDiagnostics,
      extraDiagnostics: options.extraDiagnostics,
    });
  }

  /**
   * Submit a bug report directly to Qmart Developer Console using the write-only SDK Ingest Key.
   * Anonymous submission is supported by default (no user login required).
   */
  static async submitReport(options: BugSubmitOptions): Promise<BugSubmitResponse> {
    await QmartBugSdk.ensureReady();
    const cfg = QmartBugSdk.requireConfig();
    const telemetry = await QmartBugSdk.collectTelemetry();
    const attachDiag = options.includeDiagnostics !== false;

    let diagnostics: Record<string, Object> | undefined = undefined;
    if (attachDiag) {
      const baseDiag: Record<string, Object> = {};
      baseDiag['sdk_version'] = QmartBugSdk.SDK_VERSION;
      baseDiag['sdk_api_version'] = deviceInfo.sdkApiVersion || 0;
      if (QmartBugSdk.breadcrumbs.length > 0) {
        baseDiag['breadcrumbs'] = QmartBugSdk.breadcrumbs as Object;
      }
      if (QmartBugSdk.recentErrors.length > 0) {
        baseDiag['recent_errors'] = QmartBugSdk.recentErrors as Object;
      }
      diagnostics = baseDiag;
      if (cfg.diagnosticProvider) {
        try {
          const customDiag = await cfg.diagnosticProvider();
          if (customDiag) {
            diagnostics = QmartBugSdk.mergeDiagnostics(diagnostics, customDiag);
          }
        } catch {
          // ignore diagnostic provider failure
        }
      }
    }
    if (options.extraDiagnostics) {
      diagnostics = diagnostics
        ? QmartBugSdk.mergeDiagnostics(diagnostics, options.extraDiagnostics)
        : options.extraDiagnostics;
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
      attachment_tokens: options.attachmentTokens || [],
    };

    const reqHeaders: Record<string, string> = {
      'Content-Type': 'application/json',
      'X-Qmart-Bug-Key': cfg.ingestKey,
    };
    if (cfg.authTokenProvider) {
      try {
        const bearer = await cfg.authTokenProvider();
        if (bearer && bearer.trim().length > 0) {
          reqHeaders['Authorization'] = `Bearer ${bearer.trim()}`;
        }
      } catch {
        // fallback cleanly to anonymous submission
      }
    }

    const req = http.createHttp();
    try {
      const resp = await req.request(`${cfg.endpoint}/api/v1/sdk/bugs`, {
        method: http.RequestMethod.POST,
        header: reqHeaders,
        extraData: JSON.stringify(payload),
        connectTimeout: 15000,
        readTimeout: 30000,
      });

      const rawText = typeof resp.result === 'string' ? resp.result : '';
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        const friendly = QmartBugSdk.extractServerErrorMessage(
          rawText,
          bugT(QmartBugSdk.getCurrentLocale(), 'err_submit_http', `${resp.responseCode}`)
        );
        throw new Error(friendly);
      }
      QmartBugSdk.clearDraft();
      return JSON.parse(rawText) as BugSubmitResponse;
    } finally {
      req.destroy();
    }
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
    } catch {
      // plain text fallback
    }
    return fallback;
  }

  static getCurrentLocale(): string {
    try {
      const provided = QmartBugSdk.config?.localeProvider ? QmartBugSdk.config.localeProvider() : '';
      if (provided && provided.trim().length > 0 && provided.trim().toLowerCase() !== 'system') {
        return provided.trim();
      }
    } catch (_) {
      // ignore provider failure
    }
    return 'en-US';
  }

  private static requireConfig(): QmartBugSdkConfig {
    if (!QmartBugSdk.config || !QmartBugSdk.config.ingestKey) {
      throw new Error(bugT(QmartBugSdk.getCurrentLocale(), 'err_not_initialized'));
    }
    return QmartBugSdk.config;
  }

  private static readBytesFromUri(uriOrPath: string, maxBytes: number): Uint8Array {
    const file = fileIo.openSync(uriOrPath, fileIo.OpenMode.READ_ONLY);
    try {
      const stat = fileIo.statSync(file.fd);
      if (stat.size <= 0) {
        throw new Error(bugT(QmartBugSdk.getCurrentLocale(), 'err_empty_file'));
      }
      if (stat.size > maxBytes) {
        const limitMb = Math.round(maxBytes / (1024 * 1024));
        throw new Error(bugT(QmartBugSdk.getCurrentLocale(), 'err_file_too_large', `${limitMb}`));
      }
      const buf = new ArrayBuffer(stat.size);
      fileIo.readSync(file.fd, buf);
      return new Uint8Array(buf);
    } finally {
      fileIo.closeSync(file);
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
