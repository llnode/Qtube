import { YTCoreLogger } from '../common/YTCoreLogger';
import { preferences } from '@kit.ArkData';
import { url } from '@kit.ArkTS';
import { isAccountCookieName } from '../auth/AuthCookieNames';

const logger = YTCoreLogger.getInstance('CookieJar');

/**
 * 用于持久化的 Cookie 数据类
 */
export class CookieData {
  name: string;
  value: string;
  domain: string;
  path: string;
  expires?: number;
  secure: boolean;
  httpOnly: boolean;
  sameSite?: string;
  hostOnly: boolean;

  constructor(
    name: string,
    value: string,
    domain: string = '',
    path: string = '/',
    expires?: number,
    secure: boolean = false,
    httpOnly: boolean = false,
    sameSite?: string,
    hostOnly: boolean = false
  ) {
    this.name = name;
    this.value = value;
    this.domain = domain;
    this.path = path;
    this.expires = expires;
    this.secure = secure;
    this.httpOnly = httpOnly;
    this.sameSite = sameSite;
    this.hostOnly = hostOnly;
  }
}

/**
 * Cookie 数据结构
 */
export class Cookie {
  name: string;
  value: string;
  domain: string;
  path: string;
  expires?: number; // 过期时间戳（毫秒）
  secure: boolean;
  httpOnly: boolean;
  sameSite?: string;
  /** 无 Domain 属性设置的 cookie（RFC 6265 host-only）：仅精确主机匹配，不下发子域 */
  hostOnly: boolean;

  constructor(
    name: string,
    value: string,
    domain: string = '',
    path: string = '/',
    expires?: number,
    secure: boolean = false,
    httpOnly: boolean = false,
    sameSite?: string,
    hostOnly: boolean = false
  ) {
    this.name = name;
    this.value = value;
    this.domain = domain;
    this.path = path;
    this.expires = expires;
    this.secure = secure;
    this.httpOnly = httpOnly;
    this.sameSite = sameSite;
    this.hostOnly = hostOnly;
  }

  /**
   * 检查 Cookie 是否过期
   */
  isExpired(): boolean {
    if (this.expires === undefined) {
      return false; // 会话 Cookie，不过期
    }
    return Date.now() >= this.expires;
  }

  /**
   * 检查 Cookie 是否匹配指定 URL
   */
  matches(targetUrl: string): boolean {
    try {
      const urlObj = new url.URL(targetUrl);

      // 检查 Domain
      if (this.domain) {
        const host = urlObj.hostname.toLowerCase();
        const domain = this.domain.toLowerCase();
        if (this.hostOnly) {
          // host-only cookie（设置时无 Domain 属性）：RFC 6265 要求精确主机匹配
          if (host !== domain) {
            return false;
          }
        } else if (domain.startsWith('.')) {
          // 点前缀域：host 必须等于裸域或是其子域，防止后缀撞名（如 notyoutube.com 命中 .youtube.com）
          const bareDomain = domain.substring(1);
          if (host !== bareDomain && !host.endsWith('.' + bareDomain)) {
            return false;
          }
        } else if (host !== domain && !host.endsWith('.' + domain)) {
          return false;
        }
      }

      // 检查 Path（RFC 6265 路径边界匹配：/watch 不得匹配 /watch_later）
      if (this.path) {
        const pathname = urlObj.pathname || '/';
        if (pathname !== this.path &&
          !(pathname.startsWith(this.path) &&
            (this.path.endsWith('/') || pathname.charAt(this.path.length) === '/'))) {
          return false;
        }
      }

      // 检查 Secure（如果是 https，总是允许；如果是 http，要求 cookie 不是 secure）
      if (this.secure && urlObj.protocol !== 'https:') {
        return false;
      }

      return true;
    } catch (e) {
      return false;
    }
  }

  /**
   * 转换为 Cookie 字符串（name=value 格式）
   */
  toString(): string {
    return `${this.name}=${this.value}`;
  }
}

/** Cookie 持久化 preferences 存储名（"清除所有数据"需要按此名擦除，entry 侧经 Index 导出引用）。 */
export const YOUTUBE_COOKIE_STORAGE_NAME = 'youtube_cookies';

/**
 * RFC 6265 风格切分逗号拼接的 Set-Cookie 头值：netstack 可能把多个 Set-Cookie
 * 头合并成一个逗号分隔字符串。只在逗号后（跳过空白）出现的 token 在 ';' 之前
 * 含 '=' 时视为新 cookie 起点——expires 的 HTTP-date（"Wed, 21 Oct 2015 ..."）
 * 里的逗号不满足该条件，不会误切。AuthSessionManager.mergeAccountSetCookies 共用。
 */
export function splitSetCookieHeader(headerValue: string): string[] {
  const out: string[] = [];
  let start = 0;
  for (let i = 0; i < headerValue.length; i++) {
    if (headerValue.charAt(i) !== ',') {
      continue;
    }
    let j = i + 1;
    while (j < headerValue.length && (headerValue.charAt(j) === ' ' || headerValue.charAt(j) === '\t')) {
      j++;
    }
    let isNewCookie = false;
    for (let k = j; k < headerValue.length; k++) {
      const c = headerValue.charAt(k);
      if (c === ';' || c === ',') {
        break;
      }
      if (c === '=') {
        isNewCookie = true;
        break;
      }
    }
    if (isNewCookie) {
      out.push(headerValue.substring(start, i).trim());
      start = i + 1;
    }
  }
  const tail = headerValue.substring(start).trim();
  if (tail.length > 0) {
    out.push(tail);
  }
  return out;
}

/**
 * CookieJar - 管理 HTTP Cookie 的存储和检索
 */
export class CookieJar {
  private static sharedPrefs?: Promise<preferences.Preferences>;
  private cookies: Map<string, Cookie> = new Map();
  private deletedKeys: Set<string> = new Set();
  private deletedNames: Set<string> = new Set();
  private clearedBeforeLoad: boolean = false;
  private storageName: string = YOUTUBE_COOKIE_STORAGE_NAME;
  private context: Context;
  private loaded: boolean = false;
  private loadingPromise?: Promise<void>;
  private saveChain: Promise<void> = Promise.resolve();

  constructor(context: Context) {
    this.context = context;
  }

  private getPrefs(): Promise<preferences.Preferences> {
    if (!CookieJar.sharedPrefs) {
      CookieJar.sharedPrefs = preferences.getPreferences(this.context, { name: this.storageName })
        .catch((err: Error) => {
          CookieJar.sharedPrefs = undefined;
          throw err;
        });
    }
    return CookieJar.sharedPrefs;
  }

  /**
   * 从 Set-Cookie 响应头解析并存储 Cookie
   * @param setCookieHeader Set-Cookie 头值（可能包含多个，用逗号分隔）
   * @param url 请求 URL（用于提取默认 domain 和 path）
   */
  parseSetCookie(setCookieHeader: string | string[], requestUrl: string): void {
    if (!setCookieHeader) {
      return;
    }

    // 处理数组或字符串
    const headerValues = Array.isArray(setCookieHeader) ? setCookieHeader : [setCookieHeader];

    for (const headerValue of headerValues) {
      // netstack 可能把多个 Set-Cookie 逗号拼接成一个字符串，先切分再逐条解析
      const cookieStrings = splitSetCookieHeader(headerValue);
      for (const cookieString of cookieStrings) {
      // 按 ";" 分割属性
      const parts = cookieString.split(';');
      if (parts.length === 0) continue;

      // 第一部分是 name=value
      const nameValue = parts[0].trim();
      const equalIndex = nameValue.indexOf('=');
      if (equalIndex === -1) continue;

      const name = nameValue.substring(0, equalIndex).trim();
      const value = nameValue.substring(equalIndex + 1).trim();
      if (!name) {
        continue;
      }

      // Account cookies are credential material, not anonymous jar state. They
      // are merged into AuthSessionManager separately; storing them here would
      // leak the account onto every later withAuth=false request (the jar is
      // attached unconditionally in YouTubeHttpClient.prepareHeaders).
      if (isAccountCookieName(name)) {
        logger.debug(`Skip account cookie in anonymous jar: ${name}`);
        continue;
      }

      // 解析其他属性
      let domain = '';
      let path = '/';
      let expires: number | undefined;
      let hasMaxAge = false;
      let secure = false;
      let httpOnly = false;
      let sameSite: string | undefined;

      for (let i = 1; i < parts.length; i++) {
        const part = parts[i].trim();
        const eqIdx = part.indexOf('=');
        const attrName = (eqIdx >= 0 ? part.substring(0, eqIdx) : part).trim();
        const attrValue = eqIdx >= 0 ? part.substring(eqIdx + 1).trim() : '';
        const lowerAttrName = attrName.toLowerCase();

        switch (lowerAttrName) {
          case 'domain':
            domain = attrValue || '';
            break;
          case 'path':
            path = attrValue && attrValue.startsWith('/') ? attrValue : '/';
            break;
          case 'expires':
            if (!hasMaxAge && attrValue) {
              // 解析 HTTP-date 格式（RFC 6265：Max-Age 优先于 Expires）
              const date = new Date(attrValue);
              if (!isNaN(date.getTime())) {
                expires = date.getTime();
              }
            }
            break;
          case 'max-age':
            if (attrValue) {
              const maxAge = parseInt(attrValue, 10);
              if (!isNaN(maxAge)) {
                hasMaxAge = true;
                expires = maxAge <= 0 ? 0 : Date.now() + maxAge * 1000;
              }
            }
            break;
          case 'secure':
            secure = true;
            break;
          case 'httponly':
            httpOnly = true;
            break;
          case 'samesite':
            sameSite = attrValue || 'Lax';
            break;
        }
      }

      let requestHost = '';
      try {
        requestHost = new url.URL(requestUrl).hostname.toLowerCase();
      } catch (_e) {
        requestHost = '';
      }

      // 如果没有指定 domain，从 URL 提取，并标记为 host-only（RFC 6265：不下发子域）
      let hostOnly = false;
      if (!requestHost) {
        continue;
      }
      if (!domain) {
        hostOnly = true;
        domain = requestHost;
      } else {
        const normalizedDomain = domain.toLowerCase();
        const bareDomain = normalizedDomain.startsWith('.') ? normalizedDomain.substring(1) : normalizedDomain;
        if (!bareDomain || !bareDomain.includes('.') ||
          (requestHost !== bareDomain && !requestHost.endsWith('.' + bareDomain))) {
          logger.debug(`Reject cross-domain cookie ${name} domain=${domain} from host=${requestHost}`);
          continue;
        }
        // RFC 6265: strip leading '.' so .youtube.com and youtube.com share one canonical key.
        domain = bareDomain;
      }

      // 创建 Cookie 对象并存储（若已过期则立即删除已有条目）
      const cookie = new Cookie(name, value, domain, path, expires, secure, httpOnly, sameSite, hostOnly);
      const key = `${name}:${domain}:${path}`;
      if (cookie.isExpired()) {
        this.cookies.delete(key);
        this.deletedKeys.add(key);
        logger.debug(`Deleted expired cookie: ${name}, domain=${domain}, path=${path}`);
      } else {
        this.deletedKeys.delete(key);
        this.cookies.set(key, cookie);
        logger.debug(`Stored cookie: ${name}, domain=${domain}, path=${path}`);
      }
      }
    }
  }

  /**
   * 获取匹配指定 URL 的 Cookie 字符串
   * @param targetUrl 目标 URL
   * @returns Cookie 头字符串，如 "name1=value1; name2=value2"
   */
  getCookieHeader(targetUrl: string): string {
    const matchingCookies: Cookie[] = [];

    for (const cookie of this.cookies.values()) {
      // Defense in depth for jars persisted by older builds: never replay
      // account cookies on the anonymous path, even if they are still stored.
      if (isAccountCookieName(cookie.name)) {
        continue;
      }
      if (!cookie.isExpired() && cookie.matches(targetUrl)) {
        matchingCookies.push(cookie);
      }
    }

    // 按路径长度排序（更具体的路径优先）
    matchingCookies.sort((a, b) => b.path.length - a.path.length);

    return matchingCookies.map(c => c.toString()).join('; ');
  }

  /**
   * 获取特定名称的 Cookie 值
   */
  getCookie(name: string): Cookie | undefined {
    for (const cookie of this.cookies.values()) {
      if (cookie.name === name && !cookie.isExpired()) {
        return cookie;
      }
    }
    return undefined;
  }

  /**
   * 设置 Cookie（手动添加）
   */
  setCookie(cookie: Cookie): void {
    if (!cookie.name) {
      return;
    }
    if (!cookie.hostOnly && cookie.domain.startsWith('.')) {
      cookie.domain = cookie.domain.substring(1).toLowerCase();
    } else if (cookie.domain) {
      cookie.domain = cookie.domain.toLowerCase();
    }
    const key = `${cookie.name}:${cookie.domain}:${cookie.path}`;
    this.deletedKeys.delete(key);
    this.cookies.set(key, cookie);
  }

  /**
   * 删除 Cookie
   */
  deleteCookie(name: string, domain?: string, path?: string): void {
    if (domain && path) {
      const normalized = domain.startsWith('.') ? domain.substring(1).toLowerCase() : domain.toLowerCase();
      const key = `${name}:${normalized}:${path}`;
      this.cookies.delete(key);
      this.deletedKeys.add(key);
    } else {
      // 删除所有同名 Cookie
      const keysToDelete: string[] = [];
      this.cookies.forEach((cookie, key) => {
        if (cookie.name === name) {
          keysToDelete.push(key);
        }
      });
      keysToDelete.forEach(key => {
        this.cookies.delete(key);
        this.deletedKeys.add(key);
      });
      this.deletedNames.add(name);
    }
  }

  /**
   * 清空所有 Cookie
   */
  clearAll(): void {
    this.cookies.clear();
    this.deletedKeys.clear();
    this.deletedNames.clear();
    this.clearedBeforeLoad = true;
    this.loaded = true;
    logger.debug('All cookies cleared');
  }

  /**
   * 获取所有 Cookie 数量
   */
  getCookieCount(): number {
    return this.cookies.size;
  }

  /**
   * 保存到持久化存储（Local Storage，串行排队避免并发写互相覆盖）
   */
  async save(): Promise<void> {
    const task = this.saveChain.then(async () => {
      await this.saveInner();
    });
    this.saveChain = task.catch(() => {});
    return task;
  }

  private async saveInner(): Promise<void> {
    try {
      if (!this.loaded) {
        await this.load();
      }
      const storage = await this.getPrefs();

      // 转换为可序列化的数组
      const cookieArray: CookieData[] = [];
      for (const cookie of this.cookies.values()) {
        if (!cookie.isExpired()) {
          cookieArray.push(new CookieData(
            cookie.name,
            cookie.value,
            cookie.domain,
            cookie.path,
            cookie.expires,
            cookie.secure,
            cookie.httpOnly,
            cookie.sameSite,
            cookie.hostOnly
          ));
        }
      }

      await storage.put('cookies', JSON.stringify(cookieArray));
      await storage.flush();
      logger.debug(`Saved ${cookieArray.length} cookies to storage`);
    } catch (e) {
      logger.error('Failed to save cookies:', e);
    }
  }

  /**
   * 从持久化存储加载（Local Storage，异步非阻塞；保留已在内存中解析的新 Cookie）
   */
  async load(): Promise<void> {
    if (this.loaded) {
      return;
    }
    if (this.loadingPromise) {
      return this.loadingPromise;
    }
    this.loadingPromise = this.loadInner().finally(() => {
      this.loadingPromise = undefined;
    });
    return this.loadingPromise;
  }

  private async loadInner(): Promise<void> {
    try {
      const storage = await this.getPrefs();
      const cookieString = await storage.get('cookies', '[]') as string;
      const cookieArray = JSON.parse(cookieString) as object[];

      for (const obj of cookieArray) {
        if (this.clearedBeforeLoad) {
          break;
        }
        const data = obj as CookieData;
        if (!data.name) {
          continue;
        }
        if (data.expires !== undefined && Date.now() >= data.expires) {
          continue;
        }
        const hostOnly = data.hostOnly ?? false;
        let normDomain = (data.domain || '').toLowerCase();
        if (!hostOnly && normDomain.startsWith('.')) {
          normDomain = normDomain.substring(1);
        }
        const key = `${data.name}:${normDomain}:${data.path}`;
        if (this.deletedKeys.has(key) || this.deletedNames.has(data.name)) {
          continue;
        }
        // 不覆盖内存中刚从网络响应更新的同名 Cookie
        if (!this.cookies.has(key)) {
          this.cookies.set(key, new Cookie(
            data.name,
            data.value,
            normDomain,
            data.path,
            data.expires,
            data.secure,
            data.httpOnly,
            data.sameSite,
            hostOnly
          ));
        }
      }
      this.deletedKeys.clear();
      this.deletedNames.clear();
      this.loaded = true;
      logger.debug(`Loaded ${this.cookies.size} cookies from storage`);
    } catch (e) {
      this.loaded = true;
      logger.error('Failed to load cookies:', e);
    }
  }
}
