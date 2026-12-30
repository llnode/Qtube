import { bundleManager, common, Want } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import { isValidPublicHttpsUrl } from '@qseries/qnetworkkit';
import { QidEntitlementSummary, QidSdk, QMART_BROKER_BUNDLE } from './QidSdk';
import { qidT } from './QidI18n';

export const QMART_IAP_API_BASE = 'https://mart.qabc.net/api/v1/iap';
export const QMART_PAY_ABILITY = 'QmartPayAbility';
export const QMART_IAP_LINK = 'qmartpay://iap';

export interface QmartIapProduct {
  id: string;
  app_slug: string;
  sku_code: string;
  product_type: string;
  title: string;
  description: string;
  entitlement_key?: string;
  currency: string;
  unit_amount_minor: number;
  price_display: string;
  billing_interval?: string;
  billing_interval_count?: number;
  stripe_mode: string;
}

export interface QmartIapOrder {
  order_id: string;
  app_slug: string;
  sku_code: string;
  product_type: string;
  entitlement_key?: string;
  currency: string;
  amount_total_minor: number;
  status: string;
  stripe_subscription_id?: string;
  fulfilled_at?: string;
  created_at?: string;
}

export interface QmartIapSubscription {
  stripe_subscription_id: string;
  app_slug: string;
  sku_code: string;
  product_title: string;
  entitlement_key: string;
  tier: string;
  status: string;
  currency: string;
  unit_amount_minor: number;
  billing_interval?: string;
  billing_interval_count?: number;
  current_period_start?: string;
  current_period_end?: string;
  cancel_at_period_end: boolean;
  canceled_at?: string;
}

export interface QmartIapSummary {
  qid_user_id: string;
  email: string;
  display_name: string;
  stripe_mode: string;
  has_billing_customer: boolean;
  tier: string;
  active_subscription?: QmartIapSubscription | null;
  subscriptions: QmartIapSubscription[];
  recent_orders: QmartIapOrder[];
}

export interface QmartIapPurchaseOptions {
  /** Registered Qmart IAP app slug, defaults to 'qmart' for Q Pass Pro/Max */
  appSlug?: string;
  /** SKU code, e.g. 'q_pass_pro_monthly' or 'q_pass_max_monthly' */
  skuCode: string;
  /** Custom scheme return URI registered for this app, e.g. 'qly://iap/callback' */
  returnUri?: string;
  /** Optional caller idempotency key to prevent duplicate sessions on rapid taps */
  idempotencyKey?: string;
  /** Prefer launching Qmart native QmartPayAbility when Qmart is installed (default true) */
  preferQmartBroker?: boolean;
  /** Optional bearer token override (defaults to QidSdk.getBearerToken()) */
  bearerToken?: string;
}

export interface QmartIapPurchaseResult {
  via: 'qmart_broker' | 'browser';
  completed: boolean;
  /** True when Stripe charged the order (`status === 'paid'`) but QID entitlement sync is still catching up. */
  paidPendingSync?: boolean;
  cancelled: boolean;
  /** Internal broker signal when Qmart is not signed in / signed into a different QID account on a first-party call. */
  fallbackToBrowser?: boolean;
  orderId: string;
  orderStatus: string;
  checkoutUrl: string;
  entitlements: QidEntitlementSummary | null;
}

export interface QmartIapPlanChangeResult {
  changed: boolean;
  direction: string;
  subscription: QmartIapSubscription;
  entitlements: QidEntitlementSummary | null;
}

export interface QmartIapSyncResult {
  order: QmartIapOrder | null;
  entitlements: QidEntitlementSummary | null;
}

interface CatalogResponseJson {
  products?: QmartIapProduct[];
  detail?: string;
}

interface CheckoutRequestBody {
  app_slug: string;
  sku_code: string;
  idempotency_key?: string;
  return_uri?: string;
}

interface CheckoutResponseJson {
  order?: QmartIapOrder;
  checkout_token?: string;
  checkout_url?: string;
  qmart_broker_uri?: string;
  detail?: string;
}

interface OrderResponseJson {
  order?: QmartIapOrder;
  detail?: string;
}

interface ChangePlanBody {
  app_slug: string;
  target_sku_code: string;
  stripe_subscription_id?: string;
  caller_bundle_name?: string;
}

interface ChangePlanResponseJson {
  changed?: boolean;
  direction?: string;
  subscription?: QmartIapSubscription;
  detail?: string;
}

interface CancelToggleBody {
  app_slug: string;
  stripe_subscription_id?: string;
  cancel_at_period_end: boolean;
}

interface CancelToggleResponseJson {
  subscription?: QmartIapSubscription;
  detail?: string;
}

interface PortalBody {
  return_url?: string;
}

interface PortalResponseJson {
  portal_url?: string;
  detail?: string;
}

interface ValidationErrorItem {
  msg?: string;
}

interface ErrorJson {
  detail?: string | ValidationErrorItem[];
}

function extractApiErrorDetail(rawText: string, fallback: string): string {
  try {
    const parsed = JSON.parse(rawText) as ErrorJson;
    if (typeof parsed.detail === 'string' && parsed.detail.trim().length > 0) {
      return parsed.detail.trim();
    }
    if (Array.isArray(parsed.detail) && parsed.detail.length > 0) {
      const first = parsed.detail[0];
      if (first && typeof first.msg === 'string' && first.msg.trim().length > 0) {
        return first.msg.trim();
      }
    }
  } catch (_) {}
  return fallback;
}

/**
 * Qmart Unified IAP Helper for HarmonyOS NEXT apps.
 *
 * Works seamlessly with `@qseries/qaccountkit` QID SDK:
 * - Launches Qmart native `QmartPayAbility` (`qmartpay://iap`) when Qmart is installed
 * - Automatically falls back to Stripe Hosted Checkout in the system browser when Qmart is absent
 * - Supports in-place Pro <-> Max proration upgrade, renewal cancel/resume, and Stripe Billing Portal
 * - Automatically refreshes verified QID entitlements after purchase or plan change
 */
export class QmartIap {
  private static apiBase: string = QMART_IAP_API_BASE;

  static setApiBase(baseUrl: string): void {
    const clean = baseUrl.trim().replace(/\/+$/, '');
    if (!isValidPublicHttpsUrl(clean)) {
      throw new Error('QmartIap API base must be a valid public HTTPS URL');
    }
    QmartIap.apiBase = clean;
  }

  static getApiBase(): string {
    return QmartIap.apiBase;
  }

  static isQmartPayAvailable(): boolean {
    try {
      return bundleManager.canOpenLink(QMART_IAP_LINK);
    } catch (_) {
      return false;
    }
  }

  static async getCatalog(appSlug: string = 'qmart'): Promise<QmartIapProduct[]> {
    const url = `${QmartIap.apiBase}/catalog?app_slug=${encodeURIComponent(appSlug)}`;
    const res = await QmartIap.requestJson<CatalogResponseJson>(http.RequestMethod.GET, url, '', null);
    return res.products || [];
  }

  static async getSummary(appSlug: string = 'qmart', bearerToken?: string): Promise<QmartIapSummary> {
    const token = await QmartIap.resolveBearer(bearerToken);
    const url = `${QmartIap.apiBase}/me/summary?app_slug=${encodeURIComponent(appSlug)}`;
    return await QmartIap.requestJson<QmartIapSummary>(http.RequestMethod.GET, url, token, null);
  }

  /**
   * Starts a Qmart IAP / Q Pass purchase flow.
   * - Automatically detects third-party pairwise QID apps (`sub` starting with `qid_p_`) and delegates
   *   directly to Qmart native `QmartPayAbility` (`qmartpay://iap?app_slug=...&sku_code=...`) without sending
   *   pairwise tokens to `/checkout/sessions`.
   * - For first-party apps (`qid_usr_*`), uses Qmart native broker when installed or falls back to Stripe
   *   Hosted Checkout in the system browser when Qmart is absent.
   */
  static async purchase(
    context: common.UIAbilityContext,
    options: QmartIapPurchaseOptions
  ): Promise<QmartIapPurchaseResult> {
    const sessionSub = QidSdk.getSession()?.user?.sub || '';
    const isPairwise = sessionSub.startsWith('qid_p_');
    const appSlug = (options.appSlug || 'qmart').trim().toLowerCase();

    if (isPairwise && options.preferQmartBroker !== false) {
      return await QmartIap.purchaseViaBroker(context, options);
    }

    const skuCode = options.skuCode.trim().toLowerCase();
    const preferBroker = options.preferQmartBroker !== false;

    if (preferBroker && QmartIap.isQmartPayAvailable()) {
      try {
        const brokerRes = await QmartIap.purchaseViaBrokerInternal(context, options, sessionSub, true);
        if (!brokerRes.fallbackToBrowser) {
          return brokerRes;
        }
      } catch (_) {
        // Broker launch itself failed; fall through to browser Checkout with caller returnUri below
      }
    }

    const token = await QmartIap.resolveBearer(options.bearerToken);
    const body: CheckoutRequestBody = {
      app_slug: appSlug,
      sku_code: skuCode,
      idempotency_key: options.idempotencyKey,
      return_uri: options.returnUri,
    };
    const created = await QmartIap.requestJson<CheckoutResponseJson>(
      http.RequestMethod.POST,
      `${QmartIap.apiBase}/checkout/sessions`,
      token,
      body
    );
    const orderId = created.order?.order_id || '';
    const checkoutUrl = created.checkout_url || '';

    if (checkoutUrl.length === 0 || !isValidPublicHttpsUrl(checkoutUrl)) {
      throw new Error(qidT('iap_no_checkout_url'));
    }
    await context.openLink(checkoutUrl, { appLinkingOnly: false });
    return {
      via: 'browser',
      completed: false,
      paidPendingSync: false,
      cancelled: false,
      orderId,
      orderStatus: created.order?.status || 'checkout_open',
      checkoutUrl,
      entitlements: null,
    };
  }

  /**
   * Direct Qmart Broker purchase path for HarmonyOS apps.
   */
  static async purchaseViaBroker(
    context: common.UIAbilityContext,
    options: QmartIapPurchaseOptions
  ): Promise<QmartIapPurchaseResult> {
    return await QmartIap.purchaseViaBrokerInternal(context, options, '', false);
  }

  private static async purchaseViaBrokerInternal(
    context: common.UIAbilityContext,
    options: QmartIapPurchaseOptions,
    expectedSub: string,
    allowBrowserFallback: boolean
  ): Promise<QmartIapPurchaseResult> {
    if (!QmartIap.isQmartPayAvailable()) {
      throw new Error(qidT('iap_qmart_pay_missing'));
    }
    const appSlug = (options.appSlug || 'qmart').trim().toLowerCase();
    const skuCode = options.skuCode.trim().toLowerCase();
    const qsParts: string[] = [
      `app_slug=${encodeURIComponent(appSlug)}`,
      `sku_code=${encodeURIComponent(skuCode)}`,
    ];
    if (options.returnUri && options.returnUri.trim().length > 0) {
      qsParts.push(`return_uri=${encodeURIComponent(options.returnUri.trim())}`);
    }
    if (options.idempotencyKey && options.idempotencyKey.trim().length > 0) {
      qsParts.push(`idempotency_key=${encodeURIComponent(options.idempotencyKey.trim())}`);
    }
    const want: Want = {
      bundleName: QMART_BROKER_BUNDLE,
      abilityName: QMART_PAY_ABILITY,
      uri: `${QMART_IAP_LINK}?${qsParts.join('&')}`,
      parameters: {
        app_slug: appSlug,
        sku_code: skuCode,
        return_uri: options.returnUri || '',
        idempotency_key: options.idempotencyKey || '',
        expected_sub: expectedSub,
        allow_browser_fallback: allowBrowserFallback,
      },
    };
    const abilityResult = await context.startAbilityForResult(want);
    const params = abilityResult.want?.parameters as Record<string, Object> | undefined;
    if (allowBrowserFallback && Boolean(params && params['fallback_browser'])) {
      return {
        via: 'qmart_broker',
        completed: false,
        paidPendingSync: false,
        cancelled: false,
        fallbackToBrowser: true,
        orderId: '',
        orderStatus: '',
        checkoutUrl: '',
        entitlements: null,
      };
    }
    const rawStatus = params && typeof params['status'] === 'string' ? (params['status'] as string) : '';
    const cancelled = abilityResult.resultCode !== 0 || Boolean(params && params['cancelled']) || rawStatus.length === 0;
    const orderId = params && typeof params['order_id'] === 'string' ? (params['order_id'] as string) : '';
    const orderStatus = cancelled ? 'canceled' : rawStatus;
    let ents: QidEntitlementSummary | null = null;
    if (!cancelled) {
      try {
        ents = await QidSdk.refreshEntitlements();
      } catch (_) {}
    }
    return {
      via: 'qmart_broker',
      completed: !cancelled && orderStatus === 'fulfilled',
      paidPendingSync: !cancelled && orderStatus === 'paid',
      cancelled,
      orderId,
      orderStatus,
      checkoutUrl: '',
      entitlements: ents,
    };
  }

  /**
   * Call after returning from browser checkout (`onNewWant` / `onForeground`) to reconcile Stripe
   * immediately and refresh the cached RS256 QID entitlement JWT.
   */
  static async syncOrderAndRefreshEntitlements(
    orderId: string,
    bearerToken?: string
  ): Promise<QmartIapSyncResult> {
    const token = await QmartIap.resolveBearer(bearerToken);
    const resp = await QmartIap.requestJson<OrderResponseJson>(
      http.RequestMethod.GET,
      `${QmartIap.apiBase}/orders/${encodeURIComponent(orderId)}?sync=true`,
      token,
      null
    );
    let entitlements: QidEntitlementSummary | null = null;
    try {
      entitlements = await QidSdk.refreshEntitlements();
    } catch (_) {}
    const out: QmartIapSyncResult = {
      order: resp.order || null,
      entitlements,
    };
    return out;
  }

  /**
   * Smoothly upgrades or downgrades an active subscription (e.g., Q Pass Pro <-> Max) with Stripe proration
   * and refreshes QID entitlements immediately.
   */
  static async changeSubscription(
    appSlug: string,
    targetSkuCode: string,
    bearerToken?: string,
    callerBundleName?: string,
    stripeSubscriptionId?: string
  ): Promise<QmartIapPlanChangeResult> {
    const token = await QmartIap.resolveBearer(bearerToken);
    const body: ChangePlanBody = {
      app_slug: appSlug.trim().toLowerCase(),
      target_sku_code: targetSkuCode.trim().toLowerCase(),
      caller_bundle_name: callerBundleName && callerBundleName.trim().length > 0 ? callerBundleName.trim() : undefined,
      stripe_subscription_id: stripeSubscriptionId && stripeSubscriptionId.trim().length > 0 ? stripeSubscriptionId.trim() : undefined,
    };
    const resp = await QmartIap.requestJson<ChangePlanResponseJson>(
      http.RequestMethod.POST,
      `${QmartIap.apiBase}/me/subscriptions/change`,
      token,
      body
    );
    if (!resp.subscription) {
      throw new Error(resp.detail || qidT('iap_change_plan_failed'));
    }
    let entitlements: QidEntitlementSummary | null = null;
    try {
      entitlements = await QidSdk.refreshEntitlements();
    } catch (_) {}
    return {
      changed: Boolean(resp.changed),
      direction: resp.direction || 'upgrade',
      subscription: resp.subscription,
      entitlements,
    };
  }

  /**
   * Schedules cancel-at-period-end or resumes auto-renewal for the active subscription.
   */
  static async setCancelAtPeriodEnd(
    appSlug: string,
    cancelAtPeriodEnd: boolean,
    bearerToken?: string,
    stripeSubscriptionId?: string
  ): Promise<QmartIapSubscription> {
    const token = await QmartIap.resolveBearer(bearerToken);
    const body: CancelToggleBody = {
      app_slug: appSlug.trim().toLowerCase(),
      cancel_at_period_end: cancelAtPeriodEnd,
      stripe_subscription_id: stripeSubscriptionId && stripeSubscriptionId.trim().length > 0 ? stripeSubscriptionId.trim() : undefined,
    };
    const resp = await QmartIap.requestJson<CancelToggleResponseJson>(
      http.RequestMethod.POST,
      `${QmartIap.apiBase}/me/subscriptions/cancel`,
      token,
      body
    );
    if (!resp.subscription) {
      throw new Error(resp.detail || qidT('iap_update_renewal_failed'));
    }
    return resp.subscription;
  }

  /**
   * Opens Stripe Customer Portal in system browser for payment method updates, invoices, or cancellation.
   */
  static async openBillingPortal(
    context: common.UIAbilityContext,
    returnUrl?: string,
    bearerToken?: string
  ): Promise<string> {
    const token = await QmartIap.resolveBearer(bearerToken);
    const body: PortalBody = returnUrl ? { return_url: returnUrl } : {};
    const resp = await QmartIap.requestJson<PortalResponseJson>(
      http.RequestMethod.POST,
      `${QmartIap.apiBase}/me/portal`,
      token,
      body
    );
    const portalUrl = resp.portal_url || '';
    if (portalUrl.length === 0 || !isValidPublicHttpsUrl(portalUrl)) {
      throw new Error(resp.detail || qidT('iap_no_portal_url'));
    }
    await context.openLink(portalUrl, { appLinkingOnly: false });
    return portalUrl;
  }

  private static async resolveBearer(override?: string): Promise<string> {
    if (override && override.trim().length > 0) {
      return override.trim();
    }
    const token = await QidSdk.getBearerToken();
    if (!token) {
      throw new Error(qidT('iap_login_required'));
    }
    return token;
  }

  private static async requestJson<T>(
    method: http.RequestMethod,
    url: string,
    bearer: string,
    payload: Object | null
  ): Promise<T> {
    const client = http.createHttp();
    try {
      const headers: Record<string, string> = {};
      headers['Accept'] = 'application/json';
      if (bearer.length > 0) {
        headers['Authorization'] = `Bearer ${bearer}`;
      }
      if (payload !== null) {
        headers['Content-Type'] = 'application/json';
      }
      const resp = await client.request(url, {
        method,
        header: headers,
        extraData: payload !== null ? JSON.stringify(payload) : undefined,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 15000,
      });
      const text = typeof resp.result === 'string' ? resp.result : '{}';
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        const errMsg = extractApiErrorDetail(text, `HTTP ${resp.responseCode}`);
        throw new Error(errMsg);
      }
      try {
        return JSON.parse(text || '{}') as T;
      } catch (_) {
        throw new Error(qidT('iap_non_json_response', String(resp.responseCode)));
      }
    } finally {
      client.destroy();
    }
  }
}
