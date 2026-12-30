// @qseries/qaccountkit — RFC 7636 PKCE (S256) + CSRF State OAuth 2.0 Helper.
// Reusable across third-party OAuth integrations (Qdrive, Qly, Qoom, etc.).

import { isValidPublicHttpsUrl } from '@qseries/qnetworkkit';
import { generateRandomBase64Url, sha256Base64Url } from './QidCrypto';

export interface QOAuthAuthorizeParams {
  authorizeEndpoint: string;
  clientId: string;
  redirectUri: string;
  state: string;
  codeChallenge: string;
  codeChallengeMethod?: string;
  scope?: string;
  responseType?: string;
  extraParams?: Record<string, string>;
}

export interface QOAuthPkcePair {
  state: string;
  codeVerifier: string;
  codeChallenge: string;
  codeChallengeMethod: string;
  createdAtMs: number;
}

export interface QOAuthCallbackResult {
  matched: boolean;
  code: string;
  state: string;
  error: string;
  errorDescription: string;
  params: Record<string, string>;
}

export interface QOAuthTokenExchangeParams {
  code: string;
  clientId: string;
  redirectUri: string;
  codeVerifier: string;
  clientSecret?: string;
  extraParams?: Record<string, string>;
}

export interface QOAuthRefreshTokenParams {
  refreshToken: string;
  clientId: string;
  scope?: string;
  clientSecret?: string;
  extraParams?: Record<string, string>;
}

const RESERVED_AUTHORIZE_PARAMS: string[] = [
  'response_type',
  'client_id',
  'redirect_uri',
  'scope',
  'state',
  'code_challenge',
  'code_challenge_method',
];

const RESERVED_TOKEN_PARAMS: string[] = [
  'grant_type',
  'code',
  'client_id',
  'redirect_uri',
  'code_verifier',
  'refresh_token',
  'client_secret',
];

const FORBIDDEN_REDIRECT_SCHEMES: string[] = [
  'javascript',
  'data',
  'file',
  'vbscript',
  'blob',
  'about',
];

const PROTO_POLLUTION_KEYS: string[] = [
  '__proto__',
  'constructor',
  'prototype',
];

function hasControlOrWhitespace(raw: string): boolean {
  for (let i = 0; i < raw.length; i++) {
    const code = raw.charCodeAt(i);
    if (code <= 0x20 || code === 0x7F) {
      return true;
    }
  }
  return false;
}

function isReservedKey(key: string, reservedList: string[]): boolean {
  const lower = (key || '').trim().toLowerCase();
  for (let i = 0; i < reservedList.length; i++) {
    if (reservedList[i] === lower) {
      return true;
    }
  }
  return false;
}

function isSafeRedirectUri(rawUri: string): boolean {
  const clean = (rawUri || '').trim();
  if (!clean || hasControlOrWhitespace(clean)) {
    return false;
  }
  const colonIdx = clean.indexOf(':');
  if (colonIdx <= 0) {
    return false;
  }
  const scheme = clean.slice(0, colonIdx).toLowerCase();
  if (!/^[a-z][a-z0-9+.-]*$/.test(scheme)) {
    return false;
  }
  for (let i = 0; i < FORBIDDEN_REDIRECT_SCHEMES.length; i++) {
    if (scheme === FORBIDDEN_REDIRECT_SCHEMES[i]) {
      return false;
    }
  }
  return true;
}

function safeDecodeQueryComponent(raw: string): string {
  try {
    return decodeURIComponent(raw.replace(/\+/g, ' '));
  } catch (_) {
    return raw;
  }
}

function matchesRedirectPrefix(uri: string, expected: string): boolean {
  const cleanExpected = (expected || '').trim();
  if (!cleanExpected) {
    return false;
  }
  if (uri === cleanExpected || uri.startsWith(`${cleanExpected}#`)) {
    return true;
  }
  if (cleanExpected.includes('?')) {
    return uri.startsWith(`${cleanExpected}&`);
  }
  return uri.startsWith(`${cleanExpected}?`);
}

/**
 * Generates a fresh RFC 7636 PKCE S256 verifier/challenge pair and CSRF state token.
 */
export async function generatePkcePair(
  verifierBytes: number = 48,
  stateBytes: number = 24
): Promise<QOAuthPkcePair> {
  const safeVerifierBytes = Math.max(32, Math.min(96, Math.floor(verifierBytes)));
  const safeStateBytes = Math.max(16, Math.min(64, Math.floor(stateBytes)));
  const state = await generateRandomBase64Url(safeStateBytes);
  const codeVerifier = await generateRandomBase64Url(safeVerifierBytes);
  const codeChallenge = await sha256Base64Url(codeVerifier);
  return {
    state: state,
    codeVerifier: codeVerifier,
    codeChallenge: codeChallenge,
    codeChallengeMethod: 'S256',
    createdAtMs: Date.now(),
  };
}

/**
 * Builds an RFC 7636 PKCE S256 OAuth 2.0 authorization URL.
 * - Enforces public HTTPS on `authorizeEndpoint` and rejects fragments (`#`) and control chars.
 * - Enforces `codeChallengeMethod === 'S256'`.
 * - Rejects dangerous `redirectUri` schemes (`javascript:`, `data:`, `file:`, etc.).
 * - Rejects `extraParams` colliding with reserved OAuth 2.0 / PKCE parameters.
 */
export function buildAuthorizeUrl(params: QOAuthAuthorizeParams): string {
  const endpoint = (params.authorizeEndpoint || '').trim();
  if (!endpoint || endpoint.includes('#') || !isValidPublicHttpsUrl(endpoint)) {
    throw new Error('OAuth authorizeEndpoint must be a valid public HTTPS URL without fragments');
  }
  const clientId = (params.clientId || '').trim();
  const redirectUri = (params.redirectUri || '').trim();
  const state = (params.state || '').trim();
  const codeChallenge = (params.codeChallenge || '').trim();
  if (!clientId) {
    throw new Error('OAuth clientId is required');
  }
  if (!redirectUri || !isSafeRedirectUri(redirectUri)) {
    throw new Error('OAuth redirectUri is missing or uses a forbidden scheme');
  }
  if (!state) {
    throw new Error('OAuth state is required');
  }
  if (!codeChallenge) {
    throw new Error('OAuth codeChallenge is required');
  }

  const method = params.codeChallengeMethod !== undefined ? params.codeChallengeMethod.trim() : 'S256';
  if (method !== 'S256') {
    throw new Error('OAuth codeChallengeMethod must be S256');
  }
  const responseType = (params.responseType || 'code').trim() || 'code';
  const queryParts: string[] = [
    `client_id=${encodeURIComponent(clientId)}`,
    `redirect_uri=${encodeURIComponent(redirectUri)}`,
    `response_type=${encodeURIComponent(responseType)}`,
    `state=${encodeURIComponent(state)}`,
    `code_challenge=${encodeURIComponent(codeChallenge)}`,
    'code_challenge_method=S256',
  ];

  const scope = (params.scope || '').trim();
  if (scope.length > 0) {
    queryParts.push(`scope=${encodeURIComponent(scope)}`);
  }

  if (params.extraParams) {
    const keys = Object.keys(params.extraParams);
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      if (!k) {
        continue;
      }
      if (isReservedKey(k, RESERVED_AUTHORIZE_PARAMS)) {
        throw new Error(`OAuth extraParams must not override reserved parameter: ${k}`);
      }
      const v = params.extraParams[k];
      if (v !== undefined && v !== null && v !== '') {
        queryParts.push(`${encodeURIComponent(k)}=${encodeURIComponent(v)}`);
      }
    }
  }

  const sep = endpoint.indexOf('?') >= 0 ? '&' : '?';
  return `${endpoint}${sep}${queryParts.join('&')}`;
}

/**
 * Extracts a single decoded query parameter from an OAuth callback URI.
 */
export function parseOAuthQueryParam(uri: string, key: string): string {
  const raw = (uri || '').trim();
  const qIdx = raw.indexOf('?');
  if (qIdx < 0 || !key) {
    return '';
  }
  const query = raw.slice(qIdx + 1).split('#')[0];
  const parts = query.split('&');
  for (let i = 0; i < parts.length; i++) {
    const eq = parts[i].indexOf('=');
    if (eq > 0) {
      const k = safeDecodeQueryComponent(parts[i].slice(0, eq));
      if (k === key) {
        return safeDecodeQueryComponent(parts[i].slice(eq + 1));
      }
    }
  }
  return '';
}

/**
 * Checks whether a URI matches any expected OAuth redirect URI (or optional RFC 8252 loopback callback).
 */
export function isOAuthCallbackUri(
  uri: string,
  expectedRedirectUris: string[],
  allowLoopbackCallback: boolean = false
): boolean {
  const raw = (uri || '').trim();
  if (!raw) {
    return false;
  }
  if (allowLoopbackCallback && /^http:\/\/127\.0\.0\.1:\d{1,5}\/oauth\/callback([?#]|$)/.test(raw)) {
    return true;
  }
  for (let i = 0; i < expectedRedirectUris.length; i++) {
    if (matchesRedirectPrefix(raw, expectedRedirectUris[i])) {
      return true;
    }
  }
  return false;
}

/**
 * Parses an OAuth 2.0 redirect callback URL and optionally enforces an exact redirect URI prefix.
 * Blocks prototype pollution keys (`__proto__`, `constructor`, `prototype`).
 */
export function parseOAuthCallbackUrl(
  callbackUrl: string,
  expectedRedirectUri?: string
): QOAuthCallbackResult {
  const raw = (callbackUrl || '').trim();
  const emptyParams: Record<string, string> = {};
  if (!raw) {
    return {
      matched: false,
      code: '',
      state: '',
      error: 'empty_callback_url',
      errorDescription: '',
      params: emptyParams,
    };
  }
  if (expectedRedirectUri && expectedRedirectUri.trim().length > 0) {
    if (!matchesRedirectPrefix(raw, expectedRedirectUri)) {
      return {
        matched: false,
        code: '',
        state: '',
        error: 'redirect_uri_mismatch',
        errorDescription: '',
        params: emptyParams,
      };
    }
  }

  const parsedParams: Record<string, string> = {};
  const qIdx = raw.indexOf('?');
  let rawSegment = '';
  if (qIdx >= 0) {
    rawSegment = raw.slice(qIdx + 1).split('#')[0];
  } else {
    const hashIdx = raw.indexOf('#');
    if (hashIdx >= 0) {
      rawSegment = raw.slice(hashIdx + 1);
    }
  }
  if (rawSegment.length > 0) {
    const pairs = rawSegment.split('&');
    for (let i = 0; i < pairs.length; i++) {
      const part = pairs[i];
      if (!part) {
        continue;
      }
      const eq = part.indexOf('=');
      if (eq > 0) {
        const k = safeDecodeQueryComponent(part.slice(0, eq));
        const v = safeDecodeQueryComponent(part.slice(eq + 1));
        if (k && !PROTO_POLLUTION_KEYS.includes(k)) {
          parsedParams[k] = v;
        }
      }
    }
  }

  return {
    matched: true,
    code: parsedParams['code'] || '',
    state: parsedParams['state'] || '',
    error: parsedParams['error'] || '',
    errorDescription: parsedParams['error_description'] || '',
    params: parsedParams,
  };
}

/**
 * Constant-time CSRF state comparison for OAuth 2.0 callbacks.
 */
export function verifyOAuthState(expectedState: string, returnedState: string): boolean {
  if (!expectedState || !returnedState || expectedState.length !== returnedState.length) {
    return false;
  }
  let diff = 0;
  for (let i = 0; i < expectedState.length; i++) {
    diff |= expectedState.charCodeAt(i) ^ returnedState.charCodeAt(i);
  }
  return diff === 0;
}

/**
 * Checks whether a pending OAuth PKCE session has exceeded its TTL (default 10 minutes).
 */
export function isOAuthSessionExpired(
  createdAtMs: number,
  ttlMs: number = 10 * 60 * 1000,
  nowMs: number = Date.now()
): boolean {
  if (!Number.isFinite(createdAtMs) || createdAtMs <= 0) {
    return true;
  }
  const safeTtl = Math.max(1000, ttlMs);
  return nowMs - createdAtMs > safeTtl || createdAtMs > nowMs + 60_000;
}

/**
 * Builds an `application/x-www-form-urlencoded` body for RFC 7636 PKCE authorization_code exchange.
 */
export function buildTokenExchangeBody(params: QOAuthTokenExchangeParams): string {
  const code = (params.code || '').trim();
  const clientId = (params.clientId || '').trim();
  const redirectUri = (params.redirectUri || '').trim();
  const codeVerifier = (params.codeVerifier || '').trim();
  if (!code) {
    throw new Error('OAuth authorization code is required');
  }
  if (!clientId) {
    throw new Error('OAuth clientId is required');
  }
  if (!redirectUri || !isSafeRedirectUri(redirectUri)) {
    throw new Error('OAuth redirectUri is missing or uses a forbidden scheme');
  }
  if (!codeVerifier) {
    throw new Error('OAuth codeVerifier is required');
  }

  const fields: string[] = [
    'grant_type=authorization_code',
    `code=${encodeURIComponent(code)}`,
    `client_id=${encodeURIComponent(clientId)}`,
    `redirect_uri=${encodeURIComponent(redirectUri)}`,
    `code_verifier=${encodeURIComponent(codeVerifier)}`,
  ];

  const clientSecret = (params.clientSecret || '').trim();
  if (clientSecret.length > 0) {
    fields.push(`client_secret=${encodeURIComponent(clientSecret)}`);
  }

  if (params.extraParams) {
    const keys = Object.keys(params.extraParams);
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      if (!k) {
        continue;
      }
      if (isReservedKey(k, RESERVED_TOKEN_PARAMS)) {
        throw new Error(`OAuth extraParams must not override reserved parameter: ${k}`);
      }
      const v = params.extraParams[k];
      if (v !== undefined && v !== null && v !== '') {
        fields.push(`${encodeURIComponent(k)}=${encodeURIComponent(v)}`);
      }
    }
  }
  return fields.join('&');
}

/**
 * Builds an `application/x-www-form-urlencoded` body for OAuth 2.0 refresh_token grant.
 */
export function buildRefreshTokenBody(params: QOAuthRefreshTokenParams): string {
  const refreshToken = (params.refreshToken || '').trim();
  const clientId = (params.clientId || '').trim();
  if (!refreshToken) {
    throw new Error('OAuth refreshToken is required');
  }
  if (!clientId) {
    throw new Error('OAuth clientId is required');
  }

  const fields: string[] = [
    'grant_type=refresh_token',
    `refresh_token=${encodeURIComponent(refreshToken)}`,
    `client_id=${encodeURIComponent(clientId)}`,
  ];

  const scope = (params.scope || '').trim();
  if (scope.length > 0) {
    fields.push(`scope=${encodeURIComponent(scope)}`);
  }

  const clientSecret = (params.clientSecret || '').trim();
  if (clientSecret.length > 0) {
    fields.push(`client_secret=${encodeURIComponent(clientSecret)}`);
  }

  if (params.extraParams) {
    const keys = Object.keys(params.extraParams);
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      if (!k) {
        continue;
      }
      if (isReservedKey(k, RESERVED_TOKEN_PARAMS)) {
        throw new Error(`OAuth extraParams must not override reserved parameter: ${k}`);
      }
      const v = params.extraParams[k];
      if (v !== undefined && v !== null && v !== '') {
        fields.push(`${encodeURIComponent(k)}=${encodeURIComponent(v)}`);
      }
    }
  }
  return fields.join('&');
}
