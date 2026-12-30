// @qseries/qdiagnosticskit — Public API Barrel Export

export const QDIAGNOSTICSKIT_VERSION: string = '1.1.0';

export {
  QDiagLogLevel,
  QDiagLogEntry,
  QDiagHttpTrace,
  QDiagLoggerOptions,
  QDiagLogListener,
  redactDiagText,
  redactDiagUrl,
  QDiagLogger
} from './src/main/ets/QDiagLogger';

export {
  QThermalTier,
  QThermalListener,
  mapThermalLevelToTier,
  QThermalMonitor
} from './src/main/ets/QThermalMonitor';

export {
  QFaultKind,
  QFaultRecord,
  QCrashLogIdentity,
  QFaultCallback,
  QFaultErrorRecorder,
  QCrashMonitorOptions,
  sanitizeFaultText,
  extractFaultStackExcerpt,
  isSafeCrashLogPath,
  isCrashLogFileName,
  parseCrashLogFileName,
  sortCrashLogFileNames,
  QCrashMonitor
} from './src/main/ets/QCrashMonitor';

export {
  BUG_I18N_KEYS,
  BUG_I18N_SUPPORTED_LOCALES,
  normalizeBugLocale,
  isBugReporterRtl,
  isBugSdkRtlLocale,
  bugT
} from './src/main/ets/QBugReporterI18n';

export {
  BugSeverity,
  BugCategory,
  BugBreadcrumb,
  BugCapturedError,
  BugUploadedAttachment,
  BugDraftState,
  QBugReporterConfig,
  QBugReporterServerInitOptions,
  QAutoDiagnosticsOptions,
  QmartBugSdkConfig,
  QmartBugSdkServerInitOptions,
  QKitVersionInfo,
  QKitVersionsSnapshot,
  BugDeviceTelemetry,
  BugAttachmentUploadResult,
  BugSubmitOptions,
  BugSubmitWithPathsOptions,
  BugSubmitResponse,
  sanitizeMultipartFileName,
  sanitizeMultipartMimeType,
  capDiagnosticsPayload,
  QBugReporter
} from './src/main/ets/QBugReporter';

export { QBugReporterSheet } from './src/main/ets/QBugReporterSheet';
