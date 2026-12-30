// @qseries/qlocalizationkit — Synchronous, Zero-Jank 24-Language Runtime I18n Engine.
// Unifies QgramI18n, TiktoqI18n, MusiqueI18n, QmartI18n, LanguageSettings, and Localization.ets:
// - Supports both per-locale rawfile dirs (`locales/<tag>.json`, `ui-locales/<tag>.json`, `i18n/<tag>.json`)
//   and single-bundle JSON (`ui-languages.json`).
// - Bridges `ar.json` and `ar-SA.json` transparently.
// - Lazily loads `en-US` fallback only on cache miss.
// - Prevents synchronous `ApplicationContext.setLanguage()` loops inside `onConfigurationUpdate()`.

import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { i18n } from '@kit.LocalizationKit';
import {
  formatLocalizedString,
  isRtlLocale,
  languageNativeName,
  localePackFileCandidates,
  normalizeLanguageChoice,
  resolveAppLocale,
  resolveSupportedSystemLanguage
} from './QLocalePolicy';
import { commonT } from './QCommonStrings';

export interface QRuntimeI18nConfig {
  /** Base language written in source code literals (default `'zh-Hans'`). */
  sourceLocale?: string;
  /**
   * When true, lookup keys are message IDs rather than display literals in `sourceLocale`:
   * - `sourceLocale` (e.g. `'zh-Hans'`) loads its own pack instead of short-circuiting.
   * - Every non-`'en-US'` locale (including `sourceLocale` and `'zh-Hant'`) falls back to `'en-US'` on missing keys.
   * Default `false`.
   */
  keyBasedMode?: boolean;
  /** Rawfile directory containing `<locale>.json` packs (default `'locales'`). */
  rawfileDir?: string;
  /** Optional single bundled JSON rawfile path mapping `{ "<locale>": { "<key>": "<val>" } }`. */
  singleBundleRawfile?: string;
  /** Optional AppStorage key for saved choice (`'system'` or tag). */
  choiceStorageKey?: string;
  /** Optional AppStorage key for resolved locale tag (e.g. `'en-US'`). */
  localeStorageKey?: string;
  /** Optional AppStorage key for boolean RTL flag. */
  rtlStorageKey?: string;
  /** Optional AppStorage revision counter bumped on every language switch. */
  revisionStorageKey?: string;
  /** Whether to synchronize `ApplicationContext.setLanguage()` on explicit switches (default `true`). */
  syncOsLanguage?: boolean;
  /** Optional display text overrides for source-locale literals (e.g. disambiguated keys). */
  sourceDisplayOverrides?: Record<string, string>;
  /** Optional persistence loader for saved choice. */
  loadSavedChoice?: () => string;
  /** Optional persistence writer for saved choice. */
  saveChoice?: (choice: string) => void;
  /** Optional callback notified whenever resolved locale changes. */
  onLocaleChanged?: (resolvedLocale: string, isRtl: boolean) => void;
}

export class QRuntimeI18n {
  private readonly sourceLocale: string;
  private readonly keyBasedMode: boolean;
  private readonly rawfileDir: string;
  private readonly singleBundleRawfile: string;
  private readonly choiceStorageKey: string;
  private readonly localeStorageKey: string;
  private readonly rtlStorageKey: string;
  private readonly revisionStorageKey: string;
  private readonly syncOsLanguage: boolean;
  private readonly sourceDisplayOverrides?: Record<string, string>;
  private readonly loadSavedChoice?: () => string;
  private readonly saveChoice?: (choice: string) => void;
  private readonly onLocaleChanged?: (resolvedLocale: string, isRtl: boolean) => void;

  private appCtx: common.ApplicationContext | null = null;
  private choice: string = 'system';
  private activeLocale: string = 'en-US';
  private lastAppliedOsLanguage: string = '';
  private revision: number = 0;
  private initialized: boolean = false;
  private initializedWithCtx: boolean = false;
  private applyingLanguage: boolean = false;
  private dictCache: Map<string, Record<string, string>> = new Map();
  private registeredPacks: Map<string, Record<string, string>> = new Map();
  private singleBundleCache: Record<string, Record<string, string>> | null = null;
  private singleBundleLoaded: boolean = false;
  private activeDict: Record<string, string> = {};
  private englishFallback: Record<string, string> = {};
  private englishFallbackNeeded: boolean = false;
  private englishFallbackLoaded: boolean = false;
  private readonly decoder: util.TextDecoder = util.TextDecoder.create('utf-8');

  constructor(config?: QRuntimeI18nConfig) {
    this.sourceLocale = config?.sourceLocale || 'zh-Hans';
    this.keyBasedMode = config?.keyBasedMode === true;
    this.rawfileDir = (config?.rawfileDir ?? 'locales').replace(/^\/+|\/+$/g, '');
    this.singleBundleRawfile = (config?.singleBundleRawfile || '').replace(/^\/+/, '');
    this.choiceStorageKey = config?.choiceStorageKey || 'qseriesAppLanguage';
    this.localeStorageKey = config?.localeStorageKey || 'qseriesLocale';
    this.rtlStorageKey = config?.rtlStorageKey || 'qseriesIsRtl';
    this.revisionStorageKey = config?.revisionStorageKey || 'qseriesLangRev';
    this.syncOsLanguage = config?.syncOsLanguage !== false;
    this.sourceDisplayOverrides = config?.sourceDisplayOverrides;
    this.loadSavedChoice = config?.loadSavedChoice;
    this.saveChoice = config?.saveChoice;
    this.onLocaleChanged = config?.onLocaleChanged;
  }

  getChoice(): string {
    return this.choice;
  }

  getLocale(): string {
    return this.activeLocale;
  }

  isRtl(): boolean {
    return isRtlLocale(this.activeLocale);
  }

  deviceLocale(): string {
    try {
      return resolveAppLocale(i18n.System.getSystemLanguage());
    } catch (_) {
      return 'en-US';
    }
  }

  private loadSingleBundle(): Record<string, Record<string, string>> | null {
    if (!this.singleBundleRawfile || !this.appCtx) {
      return null;
    }
    if (this.singleBundleLoaded) {
      return this.singleBundleCache;
    }
    this.singleBundleLoaded = true;
    try {
      const bytes = this.appCtx.resourceManager.getRawFileContentSync(this.singleBundleRawfile);
      const text = this.decoder.decodeToString(bytes);
      const parsed = JSON.parse(text) as Record<string, Record<string, string>>;
      if (parsed && typeof parsed === 'object') {
        this.singleBundleCache = parsed;
        return parsed;
      }
    } catch (_) {}
    return null;
  }

  private evictInactiveDictCache(keepLocale: string): void {
    const toDelete: string[] = [];
    this.dictCache.forEach((_dict: Record<string, string>, key: string) => {
      if (key !== keepLocale && key !== 'en-US') {
        toDelete.push(key);
      }
    });
    for (let i = 0; i < toDelete.length; i++) {
      this.dictCache.delete(toDelete[i]);
    }
  }

  private loadLocalePack(locale: string): Record<string, string> {
    if (!this.keyBasedMode && locale === this.sourceLocale) {
      return {};
    }
    const cached = this.dictCache.get(locale);
    if (cached) {
      return cached;
    }
    const registered = this.registeredPacks.get(locale);
    if (registered) {
      this.dictCache.set(locale, registered);
      return registered;
    }
    const candidates = localePackFileCandidates(locale);
    if (this.singleBundleRawfile) {
      const bundle = this.loadSingleBundle();
      if (bundle) {
        for (let i = 0; i < candidates.length; i++) {
          const pack = bundle[candidates[i]];
          if (pack && typeof pack === 'object') {
            this.dictCache.set(locale, pack);
            return pack;
          }
        }
      }
    }
    if (!this.appCtx) {
      return {};
    }
    for (let i = 0; i < candidates.length; i++) {
      const relPath = this.rawfileDir ? `${this.rawfileDir}/${candidates[i]}.json` : `${candidates[i]}.json`;
      try {
        const bytes = this.appCtx.resourceManager.getRawFileContentSync(relPath);
        const text = this.decoder.decodeToString(bytes);
        const parsed = JSON.parse(text) as Record<string, string>;
        if (parsed && typeof parsed === 'object') {
          this.dictCache.set(locale, parsed);
          return parsed;
        }
      } catch (_) {}
    }
    return {};
  }

  /**
   * Injects an in-memory dictionary for a locale (useful for tests or apps using TS dictionaries).
   */
  registerPack(locale: string, dict: Record<string, string>): void {
    const resolved = resolveAppLocale(locale);
    this.registeredPacks.set(resolved, dict);
    this.dictCache.set(resolved, dict);
    if (this.activeLocale === resolved) {
      this.activeDict = dict;
    }
    if (resolved === 'en-US') {
      this.englishFallback = dict;
      this.englishFallbackLoaded = true;
    }
  }

  init(ctx: common.Context, initialChoice?: string): string {
    this.appCtx = ctx.getApplicationContext();
    let saved = initialChoice ?? '';
    if (!saved && this.loadSavedChoice) {
      try {
        saved = this.loadSavedChoice();
      } catch (_) {
        saved = 'system';
      }
    }
    return this.applyLanguage(ctx, normalizeLanguageChoice(saved), false, undefined, false);
  }

  followSystemLanguage(ctx: common.Context, configLanguage?: string): void {
    if (this.applyingLanguage) {
      return;
    }
    if (this.choice === 'system') {
      this.applyLanguage(ctx, 'system', false, configLanguage, true);
    }
  }

  applyLanguage(
    ctx: common.Context | null,
    languageChoice: string,
    persist: boolean = true,
    preferredSystemLanguage?: string,
    fromConfigUpdate: boolean = false
  ): string {
    if (ctx) {
      this.appCtx = ctx.getApplicationContext();
    }
    const cleanChoice = normalizeLanguageChoice(languageChoice);
    const resolved = cleanChoice === 'system'
      ? (preferredSystemLanguage && preferredSystemLanguage.trim().length > 0
        ? resolveAppLocale(preferredSystemLanguage)
        : this.deviceLocale())
      : cleanChoice;

    const gainedCtx = !this.initializedWithCtx && this.appCtx !== null;
    if (this.initialized && !gainedCtx && !persist && cleanChoice === this.choice && resolved === this.activeLocale) {
      return resolved;
    }

    if (persist && this.saveChoice) {
      try {
        this.saveChoice(cleanChoice);
      } catch (_) {}
    }

    this.choice = cleanChoice;
    this.activeLocale = resolved;
    this.activeDict = this.loadLocalePack(resolved);
    this.evictInactiveDictCache(resolved);
    this.englishFallbackNeeded = this.keyBasedMode
      ? resolved !== 'en-US'
      : (resolved !== this.sourceLocale && resolved !== 'zh-Hant' && resolved !== 'en-US');
    this.englishFallbackLoaded = false;
    this.englishFallback = {};
    this.initialized = true;
    if (this.appCtx !== null) {
      this.initializedWithCtx = true;
    }

    const rtl = isRtlLocale(resolved);
    this.revision += 1;
    try {
      AppStorage.setOrCreate<string>(this.choiceStorageKey, cleanChoice);
      AppStorage.setOrCreate<string>(this.localeStorageKey, resolved);
      AppStorage.setOrCreate<boolean>(this.rtlStorageKey, rtl);
      AppStorage.setOrCreate<number>(this.revisionStorageKey, this.revision);
    } catch (_) {}

    if (this.onLocaleChanged) {
      try {
        this.onLocaleChanged(resolved, rtl);
      } catch (_) {}
    }

    // Synchronize OS-level ApplicationContext language when explicitly switching languages
    // (including returning to 'system' after a previous manual override), while strictly
    // skipping calls inside onConfigurationUpdate to prevent synchronous recursion loops.
    const maySyncOs = this.syncOsLanguage && !fromConfigUpdate && !this.applyingLanguage && this.appCtx !== null &&
      (cleanChoice !== 'system' || this.lastAppliedOsLanguage.length > 0);
    if (maySyncOs && this.appCtx) {
      let systemLangs: string[] = [];
      try {
        const raw: string[] = i18n.System.getSystemLanguages();
        if (raw && raw.length > 0) {
          systemLangs = raw;
        }
      } catch (_) {
        systemLangs = [];
      }
      const target = resolveSupportedSystemLanguage(resolved, systemLangs);
      if (cleanChoice !== 'system' || this.lastAppliedOsLanguage !== target) {
        this.applyingLanguage = true;
        try {
          this.appCtx.setLanguage(target);
          this.lastAppliedOsLanguage = target;
        } catch (_) {
          // Keep app-level runtime strings active even if system rejects an optional locale tag.
        } finally {
          this.applyingLanguage = false;
        }
      }
    }
    return resolved;
  }

  displayChoiceLabel(choice: string = this.choice): string {
    if (normalizeLanguageChoice(choice) === 'system') {
      return commonT(this.activeLocale, 'follow_system');
    }
    return languageNativeName(choice);
  }

  t(
    source: string,
    p0?: string | number,
    p1?: string | number,
    p2?: string | number,
    extra?: Array<string | number>
  ): string {
    let out = source;
    let isSourceFallback = true;
    if (!this.keyBasedMode && this.activeLocale === this.sourceLocale) {
      if (this.sourceDisplayOverrides !== undefined) {
        const override = this.sourceDisplayOverrides[source];
        if (typeof override === 'string' && override.length > 0) {
          out = override;
          isSourceFallback = false;
        }
      }
    } else {
      const hit = this.activeDict[source];
      if (typeof hit === 'string' && hit.length > 0) {
        out = hit;
        isSourceFallback = false;
      } else if (this.englishFallbackNeeded) {
        if (!this.englishFallbackLoaded) {
          this.englishFallbackLoaded = true;
          this.englishFallback = this.loadLocalePack('en-US');
        }
        const enHit = this.englishFallback[source];
        if (typeof enHit === 'string' && enHit.length > 0) {
          out = enHit;
          isSourceFallback = false;
        }
      }
      if (isSourceFallback && this.sourceDisplayOverrides !== undefined) {
        const override = this.sourceDisplayOverrides[source];
        if (typeof override === 'string' && override.length > 0) {
          out = override;
          isSourceFallback = false;
        }
      }
    }
    return formatLocalizedString(out, p0, p1, p2, extra, isSourceFallback);
  }

  tForLocale(
    source: string,
    explicitLocale: string,
    p0?: string | number,
    p1?: string | number,
    p2?: string | number,
    extra?: Array<string | number>
  ): string {
    const trimmed = (explicitLocale || '').trim();
    const targetLocale = trimmed.length === 0
      ? this.activeLocale
      : (trimmed.toLowerCase() === 'system' ? this.deviceLocale() : resolveAppLocale(trimmed));
    if (targetLocale === this.activeLocale) {
      return this.t(source, p0, p1, p2, extra);
    }
    let out = source;
    let isSourceFallback = true;
    if (!this.keyBasedMode && targetLocale === this.sourceLocale) {
      if (this.sourceDisplayOverrides !== undefined) {
        const override = this.sourceDisplayOverrides[source];
        if (typeof override === 'string' && override.length > 0) {
          out = override;
          isSourceFallback = false;
        }
      }
    } else {
      const dict = this.loadLocalePack(targetLocale);
      const hit = dict[source];
      if (typeof hit === 'string' && hit.length > 0) {
        out = hit;
        isSourceFallback = false;
      } else if (this.keyBasedMode ? targetLocale !== 'en-US' : (targetLocale !== 'zh-Hant' && targetLocale !== 'en-US')) {
        const enDict = this.loadLocalePack('en-US');
        const enHit = enDict[source];
        if (typeof enHit === 'string' && enHit.length > 0) {
          out = enHit;
          isSourceFallback = false;
        }
      }
      if (isSourceFallback && this.sourceDisplayOverrides !== undefined) {
        const override = this.sourceDisplayOverrides[source];
        if (typeof override === 'string' && override.length > 0) {
          out = override;
          isSourceFallback = false;
        }
      }
    }
    return formatLocalizedString(out, p0, p1, p2, extra, isSourceFallback);
  }
}

export class QLocalization {
  private static defaultInstance: QRuntimeI18n = new QRuntimeI18n();

  static configure(config: QRuntimeI18nConfig): QRuntimeI18n {
    QLocalization.defaultInstance = new QRuntimeI18n(config);
    return QLocalization.defaultInstance;
  }

  static getInstance(): QRuntimeI18n {
    return QLocalization.defaultInstance;
  }

  static init(ctx: common.Context, initialChoice?: string): string {
    return QLocalization.defaultInstance.init(ctx, initialChoice);
  }

  static followSystemLanguage(ctx: common.Context, configLanguage?: string): void {
    QLocalization.defaultInstance.followSystemLanguage(ctx, configLanguage);
  }

  static applyLanguage(
    ctx: common.Context | null,
    languageChoice: string,
    persist: boolean = true,
    preferredSystemLanguage?: string,
    fromConfigUpdate: boolean = false
  ): string {
    return QLocalization.defaultInstance.applyLanguage(
      ctx, languageChoice, persist, preferredSystemLanguage, fromConfigUpdate
    );
  }

  static getLocale(): string {
    return QLocalization.defaultInstance.getLocale();
  }

  static getChoice(): string {
    return QLocalization.defaultInstance.getChoice();
  }

  static isRtl(): boolean {
    return QLocalization.defaultInstance.isRtl();
  }

  static t(
    source: string,
    p0?: string | number,
    p1?: string | number,
    p2?: string | number,
    extra?: Array<string | number>
  ): string {
    return QLocalization.defaultInstance.t(source, p0, p1, p2, extra);
  }

  static tForLocale(
    source: string,
    explicitLocale: string,
    p0?: string | number,
    p1?: string | number,
    p2?: string | number,
    extra?: Array<string | number>
  ): string {
    return QLocalization.defaultInstance.tForLocale(source, explicitLocale, p0, p1, p2, extra);
  }
}
