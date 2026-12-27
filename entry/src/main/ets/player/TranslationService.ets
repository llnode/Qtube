import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { tr } from '../i18n/UiLanguage';
import { isBridgeActiveNow } from './BridgePreferences';
import { RemoteBridgeClient } from './RemoteBridgeClient';
import {
  BingTranslatorSession,
  buildBingTranslateFormBody,
  buildBingTranslateUrl,
  buildOpenAiTranslationPayload,
  defaultTranslationConfig,
  extractBingCookieHeader,
  isBingCaptchaResponse,
  isBingSessionErrorResponse,
  maskTranslationSecret,
  normalizeBingOrigin,
  normalizeTranslationProvider,
  normalizeTranslationTargetPref,
  parseBingTranslateJson,
  parseBingTranslatorSessionHtml,
  parseOpenAiTranslationResponse,
  resolveTranslationTargetCode,
  TranslationConfig,
  TranslationProvider,
  translationProviderLabel,
  validateOpenAiCompletionsUrl
} from './TranslationConfig';

const TAG = 'QtubeTranslate';
const STORE = 'qtube-translation';
const BING_DEFAULT_PAGE_URL = 'https://www.bing.com/translator';
const BING_DESKTOP_UA =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/132.0.0.0 Safari/537.36';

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
  private static bingSession: BingTranslatorSession | null = null;
  private static bingReqSeq: number = 0;

  static activeProviderLabel(cfg: TranslationConfig, uiLocale: string): string {
    if (cfg.provider === 'openai_compatible' && cfg.aiModel.trim().length > 0) {
      return cfg.aiModel.trim();
    }
    return tr(translationProviderLabel(cfg.provider), uiLocale);
  }

  private static formatHttpError(err: Object, uiLocale: string): string {
    const rec = err as Record<string, Object>;
    const code = Number(rec?.['code'] ?? 0);
    const msg = err instanceof Error
      ? err.message
      : (typeof rec?.['message'] === 'string' ? (rec['message'] as string).trim() : '');
    if (code === 2300028) {
      return tr('连接翻译服务超时', uiLocale);
    }
    if (code === 2300006 || code === 2300007) {
      return tr('无法连接翻译服务，请检查网络或代理', uiLocale);
    }
    if (msg) {
      return maskTranslationSecret(msg);
    }
    return tr('翻译失败，请重试', uiLocale);
  }

  private static extractLocationHeader(headerObj: Object | null | undefined): string {
    if (!headerObj || typeof headerObj !== 'object') {
      return '';
    }
    const map = headerObj as Record<string, Object | null | undefined>;
    const keys = Object.keys(map);
    for (let i = 0; i < keys.length; i++) {
      if (keys[i].toLowerCase() === 'location') {
        const val = map[keys[i]];
        if (typeof val === 'string') return val.trim();
        if (Array.isArray(val) && val.length > 0 && typeof val[0] === 'string') {
          return (val[0] as string).trim();
        }
      }
    }
    return '';
  }

  private static async fetchBingSession(forceFresh: boolean): Promise<BingTranslatorSession | null> {
    if (!forceFresh && TranslationService.bingSession && Date.now() < TranslationService.bingSession.expiresAtMs) {
      return TranslationService.bingSession;
    }
    let currentUrl = BING_DEFAULT_PAGE_URL;
    let cookieHeader = '';
    for (let hop = 0; hop < 3; hop++) {
      const client = http.createHttp();
      try {
        const reqHeaders: Record<string, string> = {
          'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          'Accept-Language': 'en-US,en;q=0.9',
          'User-Agent': BING_DESKTOP_UA
        };
        if (cookieHeader) {
          reqHeaders['Cookie'] = cookieHeader;
        }
        const resp = await client.request(currentUrl, {
          method: http.RequestMethod.GET,
          header: reqHeaders,
          expectDataType: http.HttpDataType.STRING,
          usingCache: false,
          connectTimeout: 8000,
          readTimeout: 10000
        });
        cookieHeader = extractBingCookieHeader(cookieHeader, resp.header);
        if (resp.responseCode >= 300 && resp.responseCode < 400) {
          const loc = TranslationService.extractLocationHeader(resp.header);
          if (loc) {
            const next = loc.startsWith('http')
              ? loc
              : normalizeBingOrigin(currentUrl) + (loc.startsWith('/') ? '' : '/') + loc;
            if (!/^https:\/\/(?:www\.|global\.|cn\.)?bing\.com(?:[/:?#]|$)/i.test(next)) {
              return null;
            }
            currentUrl = next;
            continue;
          }
        }
        const html = typeof resp.result === 'string' ? resp.result : '';
        if (resp.responseCode >= 200 && resp.responseCode < 300 && html.length > 200) {
          const session = parseBingTranslatorSessionHtml(html, normalizeBingOrigin(currentUrl), Date.now(), cookieHeader);
          if (session) {
            TranslationService.bingSession = session;
            TranslationService.bingReqSeq = 0;
            return session;
          }
          return null;
        }
        return null;
      } catch (err) {
        hilog.warn(0x0, TAG, 'Bing session fetch failed: %{public}s',
          maskTranslationSecret(String((err as Error)?.message || err)));
        return null;
      } finally {
        try { client.destroy(); } catch (_) {}
      }
    }
    return null;
  }

  private static async translateViaBingDirect(text: string, targetCode: string, uiLocale: string): Promise<TranslationResult> {
    const label = tr(translationProviderLabel('bing'), uiLocale);
    for (let attempt = 0; attempt < 2; attempt++) {
      const session = await TranslationService.fetchBingSession(attempt > 0);
      if (!session) {
        return {
          ok: false,
          translatedText: '',
          provider: 'bing',
          providerLabel: label,
          targetLang: targetCode,
          error: tr('无法获取 Microsoft 翻译凭证', uiLocale)
        };
      }
      TranslationService.bingReqSeq = Math.min(999, TranslationService.bingReqSeq + 1);
      const url = buildBingTranslateUrl(session, TranslationService.bingReqSeq);
      const body = buildBingTranslateFormBody(text, targetCode, session);
      const reqHeaders: Record<string, string> = {
        'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
        'Accept': 'application/json, text/plain, */*',
        'Origin': session.origin,
        'Referer': session.origin + '/translator',
        'User-Agent': BING_DESKTOP_UA
      };
      if (session.cookieHeader) {
        reqHeaders['Cookie'] = session.cookieHeader;
      }
      const client = http.createHttp();
      try {
        const resp = await client.request(url, {
          method: http.RequestMethod.POST,
          header: reqHeaders,
          extraData: body,
          expectDataType: http.HttpDataType.STRING,
          usingCache: false,
          connectTimeout: 8000,
          readTimeout: 12000
        });
        session.cookieHeader = extractBingCookieHeader(session.cookieHeader, resp.header);
        const rawText = typeof resp.result === 'string' ? resp.result : '';
        if (resp.responseCode >= 200 && resp.responseCode < 300) {
          const out = parseBingTranslateJson(rawText);
          if (out) {
            return {
              ok: true,
              translatedText: out,
              provider: 'bing',
              providerLabel: label,
              targetLang: targetCode,
              error: ''
            };
          }
          if (isBingCaptchaResponse(rawText)) {
            return {
              ok: false,
              translatedText: '',
              provider: 'bing',
              providerLabel: label,
              targetLang: targetCode,
              error: tr('Microsoft 翻译触发验证，请稍后重试或切换引擎', uiLocale)
            };
          }
          if (attempt === 0 && isBingSessionErrorResponse(rawText)) {
            TranslationService.bingSession = null;
            continue;
          }
        } else if (attempt === 0 && (resp.responseCode === 400 || resp.responseCode === 401 || resp.responseCode === 403)) {
          TranslationService.bingSession = null;
          continue;
        }
        return {
          ok: false,
          translatedText: '',
          provider: 'bing',
          providerLabel: label,
          targetLang: targetCode,
          error: tr('翻译失败，请重试', uiLocale) + ' (HTTP ' + resp.responseCode.toString() + ')'
        };
      } catch (err) {
        return {
          ok: false,
          translatedText: '',
          provider: 'bing',
          providerLabel: label,
          targetLang: targetCode,
          error: TranslationService.formatHttpError(err as Object, uiLocale)
        };
      } finally {
        try { client.destroy(); } catch (_) {}
      }
    }
    return {
      ok: false,
      translatedText: '',
      provider: 'bing',
      providerLabel: label,
      targetLang: targetCode,
      error: tr('翻译失败，请重试', uiLocale)
    };
  }

  private static async translateViaOpenAi(
    text: string,
    targetCode: string,
    cfg: TranslationConfig,
    uiLocale: string
  ): Promise<TranslationResult> {
    const label = cfg.aiModel.trim() || tr(translationProviderLabel('openai_compatible'), uiLocale);
    const check = validateOpenAiCompletionsUrl(cfg.aiBaseUrl);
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
    const payload = buildOpenAiTranslationPayload(text, targetCode, cfg.aiModel, cfg.aiSystemPrompt);
    const headers: Record<string, string> = {
      'Content-Type': 'application/json',
      'Accept': 'application/json'
    };
    const key = cfg.aiApiKey.trim();
    if (key) {
      headers['Authorization'] = 'Bearer ' + key;
    }
    const client = http.createHttp();
    try {
      const resp = await client.request(check.url, {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: JSON.stringify(payload),
        expectDataType: http.HttpDataType.STRING,
        usingCache: false,
        connectTimeout: 10000,
        readTimeout: 25000
      });
      const rawBody = typeof resp.result === 'string' ? resp.result : '';
      if (resp.responseCode >= 200 && resp.responseCode < 300) {
        const out = parseOpenAiTranslationResponse(rawBody);
        if (out) {
          return {
            ok: true,
            translatedText: out,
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
          error: tr('AI 翻译返回内容为空，请检查模型名称与端点', uiLocale)
        };
      }
      return {
        ok: false,
        translatedText: '',
        provider: 'openai_compatible',
        providerLabel: label,
        targetLang: targetCode,
        error: tr('AI 翻译请求失败', uiLocale) + ' (HTTP ' + resp.responseCode.toString() + ')'
      };
    } catch (err) {
      return {
        ok: false,
        translatedText: '',
        provider: 'openai_compatible',
        providerLabel: label,
        targetLang: targetCode,
        error: TranslationService.formatHttpError(err as Object, uiLocale)
      };
    } finally {
      try { client.destroy(); } catch (_) {}
    }
  }

  static async translateWithConfig(
    text: string,
    cfg: TranslationConfig,
    uiLocale: string,
    sourceLang: string = 'auto'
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
      return await TranslationService.translateViaOpenAi(text, targetCode, cfg, uiLocale);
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
      return await TranslationService.translateViaBingDirect(text, targetCode, uiLocale);
    }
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
        error: TranslationService.formatHttpError(err as Object, uiLocale)
      };
    }
  }

  static async translate(text: string, uiLocale: string, sourceLang: string = 'auto'): Promise<TranslationResult> {
    const cfg = TranslationPreferences.get();
    return await TranslationService.translateWithConfig(text, cfg, uiLocale, sourceLang);
  }
}
