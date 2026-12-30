import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  QOpenAiTranslateOptions,
  QTranslateClient,
  QTranslateConfig,
  validateOpenAiCompletionsUrl as validateKitOpenAiUrl
} from '@qseries/qtranslatekit';
import { tr } from '../i18n/UiLanguage';
import { isBridgeActiveNow } from './BridgePreferences';
import { RemoteBridgeClient } from './RemoteBridgeClient';
import {
  defaultTranslationConfig,
  maskTranslationSecret,
  normalizeTranslationProvider,
  normalizeTranslationTargetPref,
  resolveTranslationTargetCode,
  TranslationConfig,
  TranslationProvider,
  translationProviderLabel
} from './TranslationConfig';

const TAG = 'QtubeTranslate';
const STORE = 'qtube-translation';

export const TRANSLATION_PROVIDER_KEY = 'qtubeTranslationProvider';
export const TRANSLATION_TARGET_KEY = 'qtubeTranslationTargetLang';
export const TRANSLATION_AI_BASE_URL_KEY = 'qtubeTranslationAiBaseUrl';
export const TRANSLATION_AI_MODEL_KEY = 'qtubeTranslationAiModel';
export const TRANSLATION_AI_API_KEY_KEY = 'qtubeTranslationAiApiKey';
export const TRANSLATION_AI_PROMPT_KEY = 'qtubeTranslationAiPrompt';

export interface TranslationResult {
  ok: boolean;
  translatedText: string;
  provider: TranslationProvider;
  providerLabel: string;
  targetLang: string;
  error: string;
}

export interface TranslationConfigPatch {
  provider?: TranslationProvider;
  targetLang?: string;
  aiBaseUrl?: string;
  aiModel?: string;
  aiApiKey?: string;
  aiSystemPrompt?: string;
}

function publishTranslationConfig(cfg: TranslationConfig): void {
  AppStorage.setOrCreate(TRANSLATION_PROVIDER_KEY, cfg.provider);
  AppStorage.setOrCreate(TRANSLATION_TARGET_KEY, cfg.targetLang);
  AppStorage.setOrCreate(TRANSLATION_AI_BASE_URL_KEY, cfg.aiBaseUrl);
  AppStorage.setOrCreate(TRANSLATION_AI_MODEL_KEY, cfg.aiModel);
  AppStorage.setOrCreate(TRANSLATION_AI_API_KEY_KEY, cfg.aiApiKey);
  AppStorage.setOrCreate(TRANSLATION_AI_PROMPT_KEY, cfg.aiSystemPrompt);
}

export function readTranslationConfigFromStorage(): TranslationConfig {
  const provider = normalizeTranslationProvider(AppStorage.get<string>(TRANSLATION_PROVIDER_KEY) ?? 'google');
  const targetLang = normalizeTranslationTargetPref(AppStorage.get<string>(TRANSLATION_TARGET_KEY) ?? 'auto');
  const aiBaseUrl = AppStorage.get<string>(TRANSLATION_AI_BASE_URL_KEY) ?? '';
  const aiModel = AppStorage.get<string>(TRANSLATION_AI_MODEL_KEY) ?? '';
  const aiApiKey = AppStorage.get<string>(TRANSLATION_AI_API_KEY_KEY) ?? '';
  const aiSystemPrompt = AppStorage.get<string>(TRANSLATION_AI_PROMPT_KEY) ?? '';
  return { provider, targetLang, aiBaseUrl, aiModel, aiApiKey, aiSystemPrompt };
}

export class TranslationPreferences {
  private static loaded: boolean = false;
  private static cached: TranslationConfig = defaultTranslationConfig();

  static get(): TranslationConfig {
    return TranslationPreferences.loaded ? TranslationPreferences.cached : readTranslationConfigFromStorage();
  }

  static async load(context: common.Context): Promise<TranslationConfig> {
    try {
      const store = await preferences.getPreferences(context, { name: STORE });
      const all = await store.getAll() as Record<string, Object>;
      const cfg: TranslationConfig = {
        provider: normalizeTranslationProvider(typeof all['provider'] === 'string' ? all['provider'] as string : 'google'),
        targetLang: normalizeTranslationTargetPref(typeof all['targetLang'] === 'string' ? all['targetLang'] as string : 'auto'),
        aiBaseUrl: typeof all['aiBaseUrl'] === 'string' ? (all['aiBaseUrl'] as string).trim() : '',
        aiModel: typeof all['aiModel'] === 'string' ? (all['aiModel'] as string).trim() : '',
        aiApiKey: typeof all['aiApiKey'] === 'string' ? (all['aiApiKey'] as string).trim() : '',
        aiSystemPrompt: typeof all['aiSystemPrompt'] === 'string' ? (all['aiSystemPrompt'] as string).trim() : ''
      };
      TranslationPreferences.cached = cfg;
      TranslationPreferences.loaded = true;
      publishTranslationConfig(cfg);
      return cfg;
    } catch (_) {
      const fallback = defaultTranslationConfig();
      TranslationPreferences.cached = fallback;
      publishTranslationConfig(fallback);
      return fallback;
    }
  }

  static async save(context: common.Context, patch: TranslationConfigPatch): Promise<TranslationConfig> {
    const cur = TranslationPreferences.get();
    const next: TranslationConfig = {
      provider: patch.provider !== undefined ? normalizeTranslationProvider(patch.provider) : cur.provider,
      targetLang: patch.targetLang !== undefined ? normalizeTranslationTargetPref(patch.targetLang) : cur.targetLang,
      aiBaseUrl: patch.aiBaseUrl !== undefined ? patch.aiBaseUrl.trim() : cur.aiBaseUrl,
      aiModel: patch.aiModel !== undefined ? patch.aiModel.trim() : cur.aiModel,
      aiApiKey: patch.aiApiKey !== undefined ? patch.aiApiKey.trim() : cur.aiApiKey,
      aiSystemPrompt: patch.aiSystemPrompt !== undefined ? patch.aiSystemPrompt.trim() : cur.aiSystemPrompt
    };
    TranslationPreferences.cached = next;
    TranslationPreferences.loaded = true;
    publishTranslationConfig(next);
    const store = await preferences.getPreferences(context, { name: STORE });
    await store.put('provider', next.provider);
    await store.put('targetLang', next.targetLang);
    await store.put('aiBaseUrl', next.aiBaseUrl);
    await store.put('aiModel', next.aiModel);
    await store.put('aiApiKey', next.aiApiKey);
    await store.put('aiSystemPrompt', next.aiSystemPrompt);
    await store.flush();
    return next;
  }
}

export class TranslationService {
  static activeProviderLabel(cfg: TranslationConfig, uiLocale: string): string {
    if (cfg.provider === 'openai_compatible' && cfg.aiModel.trim().length > 0) {
      return cfg.aiModel.trim();
    }
    return tr(translationProviderLabel(cfg.provider), uiLocale);
  }

  private static formatErrorMessage(rawMessage: string, provider: TranslationProvider, uiLocale: string): string {
    const trimmed = (rawMessage || '').trim();
    const lower = trimmed.toLowerCase();
    if (lower.includes('2300028') || lower.includes('1007900028') ||
      lower.includes('timed out') || lower.includes('timeout')) {
      return tr('连接翻译服务超时', uiLocale);
    }
    if (lower.includes('2300006') || lower.includes('2300007') ||
      lower.includes('2300035') || lower.includes('2300052') ||
      lower.includes('2300055') || lower.includes('2300056') ||
      lower.includes('1007900006') || lower.includes('1007900007') ||
      lower.includes('1007900035') || lower.includes('1007900052') ||
      lower.includes('1007900055') || lower.includes('1007900056') ||
      lower.includes('could not connect') || lower.includes('could not resolve') ||
      lower.includes('connection reset') || lower.includes('broken pipe') ||
      lower.includes('srcipnotequal') || lower.includes('netidchange')) {
      return tr('无法连接翻译服务，请检查网络或代理', uiLocale);
    }
    if (provider === 'bing') {
      if (lower.includes('obtain bing translator session')) {
        return tr('无法获取 Microsoft 翻译凭证', uiLocale);
      }
      if (lower.includes('captcha')) {
        return tr('Microsoft 翻译触发验证，请稍后重试或切换引擎', uiLocale);
      }
      const bingHttp = /^Bing Translator HTTP (\d+)$/i.exec(trimmed);
      if (bingHttp) {
        return tr('翻译失败，请重试', uiLocale) + ' (HTTP ' + bingHttp[1] + ')';
      }
    }
    if (provider === 'openai_compatible') {
      if (lower.includes('failed to parse openai-compatible response')) {
        return tr('AI 翻译返回内容为空，请检查模型名称与端点', uiLocale);
      }
      const aiHttp = /^OpenAI-compatible HTTP (\d+)$/i.exec(trimmed);
      if (aiHttp) {
        return tr('AI 翻译请求失败', uiLocale) + ' (HTTP ' + aiHttp[1] + ')';
      }
    }
    if (provider === 'google') {
      const gHttp = /^Google (?:GTX|clients5) HTTP (\d+)$/i.exec(trimmed);
      if (gHttp) {
        return tr('翻译失败，请重试', uiLocale) + ' (HTTP ' + gHttp[1] + ')';
      }
    }
    if (trimmed.length > 0) {
      return maskTranslationSecret(trimmed);
    }
    return tr('翻译失败，请重试', uiLocale);
  }

  private static formatHttpError(err: Object, uiLocale: string, provider: TranslationProvider = 'google'): string {
    const rec = err as Record<string, Object>;
    const code = Number(rec?.['code'] ?? 0);
    const msg = err instanceof Error
      ? err.message
      : (typeof rec?.['message'] === 'string' ? (rec['message'] as string).trim() : '');
    if (code === 2300028 || code === 1007900028) {
      return tr('连接翻译服务超时', uiLocale);
    }
    if (code === 2300006 || code === 2300007 || code === 2300035 ||
      code === 2300052 || code === 2300055 || code === 2300056 ||
      code === 1007900006 || code === 1007900007 || code === 1007900035 ||
      code === 1007900052 || code === 1007900055 || code === 1007900056) {
      return tr('无法连接翻译服务，请检查网络或代理', uiLocale);
    }
    return TranslationService.formatErrorMessage(msg, provider, uiLocale);
  }

  private static async translateViaBingDirect(
    text: string,
    targetCode: string,
    uiLocale: string,
    sourceLang: string,
    bypassCache: boolean
  ): Promise<TranslationResult> {
    const label = tr(translationProviderLabel('bing'), uiLocale);
    const qCfg: QTranslateConfig = {
      providers: ['bing'],
      targetLocale: targetCode,
      uiLocale: uiLocale,
      sourceLangHint: sourceLang,
      connectTimeoutMs: 8000,
      readTimeoutMs: 12000,
      bypassCache: bypassCache,
      manualProbe: true,
      skipLanguageGuard: false
    };
    try {
      const res = await QTranslateClient.shared.translateText(text, qCfg);
      if (res.ok && res.text.trim().length > 0) {
        return {
          ok: true,
          translatedText: res.text,
          provider: 'bing',
          providerLabel: label,
          targetLang: targetCode,
          error: ''
        };
      }
      return {
        ok: false,
        translatedText: '',
        provider: 'bing',
        providerLabel: label,
        targetLang: targetCode,
        error: TranslationService.formatErrorMessage(res.error, 'bing', uiLocale)
      };
    } catch (err) {
      return {
        ok: false,
        translatedText: '',
        provider: 'bing',
        providerLabel: label,
        targetLang: targetCode,
        error: TranslationService.formatHttpError(err as Object, uiLocale, 'bing')
      };
    }
  }

  private static async translateViaGoogleDirect(
    text: string,
    targetCode: string,
    uiLocale: string,
    sourceLang: string,
    bypassCache: boolean
  ): Promise<TranslationResult> {
    const label = tr(translationProviderLabel('google'), uiLocale);
    const qCfg: QTranslateConfig = {
      providers: ['google_gtx', 'google_clients5'],
      targetLocale: targetCode,
      uiLocale: uiLocale,
      sourceLangHint: sourceLang,
      connectTimeoutMs: 8000,
      readTimeoutMs: 12000,
      bypassCache: bypassCache,
      manualProbe: true,
      skipLanguageGuard: false
    };
    try {
      const res = await QTranslateClient.shared.translateText(text, qCfg);
      if (res.ok && res.text.trim().length > 0) {
        return {
          ok: true,
          translatedText: res.text,
          provider: 'google',
          providerLabel: label,
          targetLang: targetCode,
          error: ''
        };
      }
      return {
        ok: false,
        translatedText: '',
        provider: 'google',
        providerLabel: label,
        targetLang: targetCode,
        error: TranslationService.formatErrorMessage(res.error, 'google', uiLocale)
      };
    } catch (err) {
      return {
        ok: false,
        translatedText: '',
        provider: 'google',
        providerLabel: label,
        targetLang: targetCode,
        error: TranslationService.formatHttpError(err as Object, uiLocale, 'google')
      };
    }
  }

  private static async translateViaOpenAi(
    text: string,
    targetCode: string,
    cfg: TranslationConfig,
    uiLocale: string,
    sourceLang: string,
    bypassCache: boolean
  ): Promise<TranslationResult> {
    const label = cfg.aiModel.trim() || tr(translationProviderLabel('openai_compatible'), uiLocale);
    const check = validateKitOpenAiUrl(cfg.aiBaseUrl, true);
    if (!check.ok) {
      let msg = tr('请先填写有效的 API 地址', uiLocale);
      if (check.errorCode === 'https_required') {
        msg = tr('远程 AI API 地址必须使用 HTTPS', uiLocale);
      } else if (check.errorCode === 'embedded_credentials') {
        msg = tr('API 地址不可包含账号密码', uiLocale);
      }
      return {
        ok: false,
        translatedText: '',
        provider: 'openai_compatible',
        providerLabel: label,
        targetLang: targetCode,
        error: msg
      };
    }
    if (!cfg.aiModel.trim()) {
      return {
        ok: false,
        translatedText: '',
        provider: 'openai_compatible',
        providerLabel: label,
        targetLang: targetCode,
        error: tr('请先填写模型名称', uiLocale)
      };
    }
    const openAiOpts: QOpenAiTranslateOptions = {
      baseUrl: cfg.aiBaseUrl.trim(),
      apiKey: cfg.aiApiKey.trim(),
      model: cfg.aiModel.trim(),
      systemPrompt: cfg.aiSystemPrompt.trim(),
      temperature: 0.2,
      allowLanHttp: true,
      allowEmptyApiKey: true,
      plainSingleText: true
    };
    const qCfg: QTranslateConfig = {
      providers: ['openai_compatible'],
      targetLocale: targetCode,
      uiLocale: uiLocale,
      sourceLangHint: sourceLang,
      openai: openAiOpts,
      openaiConnectTimeoutMs: 10000,
      openaiReadTimeoutMs: 25000,
      bypassCache: bypassCache,
      manualProbe: true,
      skipLanguageGuard: false
    };
    try {
      const res = await QTranslateClient.shared.translateText(text, qCfg);
      if (res.ok && res.text.trim().length > 0) {
        return {
          ok: true,
          translatedText: res.text,
          provider: 'openai_compatible',
          providerLabel: label,
          targetLang: targetCode,
          error: ''
        };
      }
      return {
        ok: false,
        translatedText: '',
        provider: 'openai_compatible',
        providerLabel: label,
        targetLang: targetCode,
        error: TranslationService.formatErrorMessage(res.error, 'openai_compatible', uiLocale)
      };
    } catch (err) {
      return {
        ok: false,
        translatedText: '',
        provider: 'openai_compatible',
        providerLabel: label,
        targetLang: targetCode,
        error: TranslationService.formatHttpError(err as Object, uiLocale, 'openai_compatible')
      };
    }
  }

  private static async runTranslate(
    text: string,
    cfg: TranslationConfig,
    uiLocale: string,
    sourceLang: string,
    bypassCache: boolean
  ): Promise<TranslationResult> {
    const clean = (text || '').trim();
    const targetCode = resolveTranslationTargetCode(cfg.targetLang, uiLocale);
    if (!clean) {
      return {
        ok: true,
        translatedText: '',
        provider: cfg.provider,
        providerLabel: TranslationService.activeProviderLabel(cfg, uiLocale),
        targetLang: targetCode,
        error: ''
      };
    }
    if (cfg.provider === 'openai_compatible') {
      return await TranslationService.translateViaOpenAi(text, targetCode, cfg, uiLocale, sourceLang, bypassCache);
    }
    if (cfg.provider === 'bing') {
      if (isBridgeActiveNow()) {
        try {
          const relayed = await RemoteBridgeClient.translateText(text, targetCode, sourceLang, 'bing');
          if (relayed.translatedBy === 'microsoft-translate' && relayed.translatedText) {
            return {
              ok: true,
              translatedText: relayed.translatedText,
              provider: 'bing',
              providerLabel: tr(translationProviderLabel('bing'), uiLocale),
              targetLang: targetCode,
              error: ''
            };
          }
        } catch (err) {
          hilog.warn(0x0, TAG, 'qCloud Bing relay unavailable; trying direct: %{public}s',
            maskTranslationSecret(String((err as Error)?.message || err)));
        }
      }
      return await TranslationService.translateViaBingDirect(text, targetCode, uiLocale, sourceLang, bypassCache);
    }
    if (isBridgeActiveNow()) {
      try {
        const res = await RemoteBridgeClient.translateText(text, targetCode, sourceLang, 'google');
        return {
          ok: true,
          translatedText: res.translatedText || text,
          provider: 'google',
          providerLabel: tr(translationProviderLabel('google'), uiLocale),
          targetLang: targetCode,
          error: ''
        };
      } catch (err) {
        return {
          ok: false,
          translatedText: '',
          provider: 'google',
          providerLabel: tr(translationProviderLabel('google'), uiLocale),
          targetLang: targetCode,
          error: TranslationService.formatHttpError(err as Object, uiLocale, 'google')
        };
      }
    }
    return await TranslationService.translateViaGoogleDirect(text, targetCode, uiLocale, sourceLang, bypassCache);
  }

  static async translateWithConfig(
    text: string,
    cfg: TranslationConfig,
    uiLocale: string,
    sourceLang: string = 'auto'
  ): Promise<TranslationResult> {
    return await TranslationService.runTranslate(text, cfg, uiLocale, sourceLang, true);
  }

  static async translate(text: string, uiLocale: string, sourceLang: string = 'auto'): Promise<TranslationResult> {
    const cfg = TranslationPreferences.get();
    return await TranslationService.runTranslate(text, cfg, uiLocale, sourceLang, false);
  }
}
