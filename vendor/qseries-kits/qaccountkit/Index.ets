// @qseries/qaccountkit — Public API Barrel Export

export const QACCOUNTKIT_VERSION: string = '1.4.0';

export {
  QidSdk,
  QidConfig,
  QidCapability,
  QPassTier,
  QidUser,
  QidSession,
  QidEntitlementSummary,
  QidNativePollHandle,
  QidQrInspectResult,
  QidQrConfirmResult,
  QidSignInResult,
  QidAppPrfResult,
  QMART_BROKER_BUNDLE,
  QMART_BROKER_ABILITY,
  QMART_BROKER_LINK,
} from './src/main/ets/QidSdk';

export {
  QmartIap,
  QMART_IAP_API_BASE,
  QMART_PAY_ABILITY,
  QMART_IAP_LINK,
  QmartIapProduct,
  QmartIapOrder,
  QmartIapSubscription,
  QmartIapSummary,
  QmartIapPurchaseOptions,
  QmartIapPurchaseResult,
  QmartIapPlanChangeResult,
  QmartIapSyncResult,
} from './src/main/ets/QmartIap';

export {
  QidJwk,
  QidJwtHeader,
  QidVerifiedJwt,
  bytesToBase64Url,
  base64UrlToBytes,
  generateRandomBase64Url,
  sha256Base64Url,
  decodeJwtPayload,
  verifyRs256JwtOffline,
} from './src/main/ets/QidCrypto';

export {
  QidCloudVault,
  QID_CLOUD_VAULT_DEFAULT_ISSUER,
  QidDeployedAppInfo,
  QidCloudServerSummary,
  QidCloudHubOidc,
  QidCloudServerCredentials,
  QidCloudServerSaveInput,
  QidDeployedAppReport,
} from './src/main/ets/QidCloudVault';

export {
  x25519ScalarMult,
  buildCloudShareEnvelopeAad,
  OpenShareEnvelopeInput,
  openCloudShareEnvelopeJson,
} from './src/main/ets/QidShareCrypto';

export {
  QidFriends,
  QID_FRIENDS_DEFAULT_ISSUER,
  QidFriendQrInfo,
  QidFriendQrInspectResult,
  QidFriendRequestItem,
  QidFriendRequestsResult,
  QidFriendSummary,
} from './src/main/ets/QidFriends';

export {
  QidCloudShares,
  QID_CLOUD_SHARES_DEFAULT_ISSUER,
  QidShareKeyPair,
  QidCloudShareEnvelope,
  QidIncomingCloudShare,
  QidDecryptedCloudShare,
} from './src/main/ets/QidCloudShares';

export {
  resolveQidLocale,
  setQidSdkLocale,
  qidT,
} from './src/main/ets/QidI18n';

export {
  QID_DEFAULT_ISSUER,
  QID_DEFAULT_QPUSH_BASE,
  QID_DEFAULT_SCOPE,
  QidProfileSnapshot,
  QidProfileFallback,
  QidDiscoveredCloud,
  QPushDeviceStatus,
  QidDiscoverCloudOptions,
  QidAppSessionConfig,
  buildAppRedirectUri,
  matchDeployedAppEndpoint,
  normalizeQidAvatarUrl,
  extractProfileSnapshot,
  isLegacyClientId,
  sortServersForApp,
  parseQPushStatusResponse,
  resolveWorkingClientId,
  clearResolvedClientIdCache,
  discoverCloudServers,
  checkQPushStatus,
  QidAppSessionHelper,
} from './src/main/ets/QidAppSessionHelper';

export {
  HUKS_ERR_ITEM_NOT_EXIST,
  HUKS_ERR_KEY_ALREADY_EXIST,
  QSealedBox,
  QVaultError,
  QAssetSecretStore,
  QHuksSealedVault,
} from './src/main/ets/QSecureVault';

export {
  QOAuthAuthorizeParams,
  QOAuthPkcePair,
  QOAuthCallbackResult,
  QOAuthTokenExchangeParams,
  QOAuthRefreshTokenParams,
  generatePkcePair,
  buildAuthorizeUrl,
  parseOAuthQueryParam,
  isOAuthCallbackUri,
  parseOAuthCallbackUrl,
  verifyOAuthState,
  isOAuthSessionExpired,
  buildTokenExchangeBody,
  buildRefreshTokenBody,
} from './src/main/ets/QOAuthPkceHelper';
