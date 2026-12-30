// @qseries/qclouddeploykit — Public API Barrel Export (First-Party Only)

export const QCLOUDDEPLOYKIT_VERSION: string = '1.1.0';

export {
  QCloudSshTarget,
  QCloudTargetValidationResult,
  QCloudDeploySpecLike,
  QCloudSpecValidationResult,
  QCloudInstallResult,
  compareServerVersions,
  isServerUpgradeAvailable,
  stripAnsiSequences,
  shellSingleQuote,
  validateHealthPath,
  validateInstallResultMarker,
  validateOptDir,
  validatePathPrefix,
  validateRemoteTarballPath,
  validateTarballRawfile,
  validateDeploySpec,
  normalizeEndpointOrigin,
  extractEndpointHost,
  buildSharedAppEndpoint,
  matchVaultServerForEndpoint,
  mergeOwnerSubs,
  parseInstallOutputJson,
  extractDeployFailureDetail,
  validateDeployTarget,
} from './src/main/ets/QCloudDeployPolicy';

export {
  QCloudSshExecResult,
  QCloudSshUploadResult,
  IQCloudSshTransport,
  QCloudAppDeploySpec,
  QCloudReuseOrDeployOptions,
  QCloudDirectProbeResult,
  QCloudDeployOutcome,
  redactDeployLogLine,
  buildDefaultProbeCommand,
  probeExistingOnTarget,
  probeDirectWithQidTokenDetailed,
  probeDirectWithQidToken,
  reuseOrDeployVaultServer,
  deployDirectSsh,
  QCloudDeployOrchestrator,
} from './src/main/ets/QCloudDeployOrchestrator';

export {
  QCloudBridgeError,
  QCloudBridgeClientConfig,
  QCloudBridgeRequestOptions,
  QCloudHealthResult,
  isUnauthorizedAuthError,
  QCloudBridgeClient,
} from './src/main/ets/QCloudBridgeClient';
