// @qseries/qlocalizationkit — Public API Barrel Export

export const QLOCALIZATIONKIT_VERSION: string = '1.1.0';

export {
  QAppLanguage,
  Q_SUPPORTED_LANGUAGES,
  resolveAppLocale,
  validLanguageChoice,
  normalizeLanguageChoice,
  languageNativeName,
  isRtlLocale,
  localePackFileCandidates,
  formatLocalizedString
} from './src/main/ets/QLocalePolicy';

export {
  QCommonStringKey,
  commonT
} from './src/main/ets/QCommonStrings';

export {
  QRuntimeI18nConfig,
  QRuntimeI18n,
  QLocalization
} from './src/main/ets/QRuntimeI18n';
