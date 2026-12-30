// @qseries/qclouddeploykit — Pure TypeScript qCloud Deploy Policy & Sanitization Utilities.
// Zero HarmonyOS runtime imports so this module is directly unit-testable in Node.js.
// First-party-only kit (explicitly separate from third-party zero-SSH @qmart/qcloud-sdk).

import type { QidCloudServerSummary } from '@qseries/qaccountkit';

export interface QCloudSshTarget {
  host: string;
  port: number;
  username: string;
  password?: string;
  privateKey?: string;
  domain?: string;
}

export interface QCloudTargetValidationResult {
  ok: boolean;
  host: string;
  port: number;
  username: string;
  domain: string;
  error: string;
}

export interface QCloudDeploySpecLike {
  appSlug: string;
  pathPrefix: string;
  optDir: string;
  bundledVersion: string;
  tarballRawfile: string;
  installCommand: string;
  healthPath: string;
  remoteTarballPath?: string;
  installResultMarker?: string;
}

export interface QCloudSpecValidationResult {
  ok: boolean;
  error: string;
}

export interface QCloudInstallResult {
  ok: boolean;
  endpoint: string;
  token: string;
  port: number;
  version: string;
  mode: string;
  error: string;
}

interface RawInstallJson {
  ok?: boolean;
  endpoint?: string;
  token?: string;
  port?: number | string;
  version?: string;
  mode?: string;
  error?: string;
}

interface ParsedSemver {
  parts: number[];
  hasPrerelease: boolean;
  prerelease: string;
}

interface EndpointUrlMeta {
  scheme: string;
  host: string;
  port: number;
  path: string;
}

const SHELL_METACHAR_RE = /[;&|$`(){}<>\\'"!*?~#\s]/;

function hasControlChars(raw: string): boolean {
  for (let i = 0; i < raw.length; i++) {
    const code = raw.charCodeAt(i);
    if (code <= 0x1F || code === 0x7F) {
      return true;
    }
  }
  return false;
}

function parseSemver(raw: string): ParsedSemver {
  const clean = (raw || '').trim().replace(/^v/i, '');
  if (!clean) {
    return { parts: [0], hasPrerelease: false, prerelease: '' };
  }
  const plusIdx = clean.indexOf('+');
  const withoutBuild = plusIdx >= 0 ? clean.slice(0, plusIdx) : clean;
  const dashIdx = withoutBuild.indexOf('-');
  const core = dashIdx >= 0 ? withoutBuild.slice(0, dashIdx) : withoutBuild;
  const prerelease = dashIdx >= 0 ? withoutBuild.slice(dashIdx + 1) : '';
  const segments = core.split('.');
  const parts: number[] = [];
  for (let i = 0; i < segments.length; i++) {
    const n = Number.parseInt(segments[i], 10);
    parts.push(Number.isFinite(n) ? n : 0);
  }
  return {
    parts: parts.length > 0 ? parts : [0],
    hasPrerelease: prerelease.length > 0,
    prerelease: prerelease,
  };
}

/**
 * Compares two semantic server version strings (e.g. `v1.0.24` vs `1.0.9`).
 * Returns positive if `a > b`, negative if `a < b`, `0` if equal.
 */
export function compareServerVersions(a: string, b: string): number {
  const pa = parseSemver(a);
  const pb = parseSemver(b);
  const len = Math.max(pa.parts.length, pb.parts.length);
  for (let i = 0; i < len; i++) {
    const av = i < pa.parts.length ? pa.parts[i] : 0;
    const bv = i < pb.parts.length ? pb.parts[i] : 0;
    if (av !== bv) {
      return av - bv;
    }
  }
  if (pa.hasPrerelease && !pb.hasPrerelease) {
    return -1;
  }
  if (!pa.hasPrerelease && pb.hasPrerelease) {
    return 1;
  }
  if (pa.hasPrerelease && pb.hasPrerelease) {
    if (pa.prerelease < pb.prerelease) {
      return -1;
    }
    if (pa.prerelease > pb.prerelease) {
      return 1;
    }
  }
  return 0;
}

/**
 * Returns `true` when both versions are valid semver-like strings and `remoteVersion < targetVersion`.
 */
export function isServerUpgradeAvailable(remoteVersion: string, targetVersion: string): boolean {
  const cleanRemote = (remoteVersion || '').trim().replace(/^v/i, '');
  const cleanTarget = (targetVersion || '').trim().replace(/^v/i, '');
  if (!cleanRemote || !cleanTarget) {
    return false;
  }
  if (!/^\d+(?:\.\d+){0,3}(?:[-+][A-Za-z0-9._-]+)?$/.test(cleanRemote)) {
    return false;
  }
  if (!/^\d+(?:\.\d+){0,3}(?:[-+][A-Za-z0-9._-]+)?$/.test(cleanTarget)) {
    return false;
  }
  return compareServerVersions(cleanRemote, cleanTarget) < 0;
}

/**
 * Strips ANSI escape sequences and carriage returns from SSH command output.
 */
export function stripAnsiSequences(raw: string): string {
  return (raw || '').replace(/\x1b\[[0-9;?]*[ -/]*[@-~]/g, '').replace(/\r/g, '');
}

/**
 * Safe POSIX single-quote wrapper preventing shell interpolation inside remote SSH commands.
 * Strips CR, LF, and NUL control characters before quoting.
 */
export function shellSingleQuote(raw: string): string {
  const clean = (raw || '').replace(/[\r\n\0]/g, '');
  return `'${clean.replace(/'/g, "'\\''")}'`;
}

/**
 * Strictly validates a remote HTTP health path (`/health`, `/api/v1/auth/me`, etc.).
 */
export function validateHealthPath(healthPath: string): boolean {
  const s = (healthPath || '').trim();
  if (!s || hasControlChars(s) || s.includes('..')) {
    return false;
  }
  return /^\/[A-Za-z0-9._~/%-]*$/.test(s);
}

/**
 * Strictly validates an installer result marker prefix (e.g. `MUSIQUE_INSTALL_RESULT=`).
 */
export function validateInstallResultMarker(marker: string): boolean {
  const s = (marker || '').trim();
  if (!s || hasControlChars(s)) {
    return false;
  }
  return /^[A-Z0-9_]+=$/.test(s);
}

/**
 * Strictly validates a remote installation directory (must be absolute, non-root, no `..`).
 */
export function validateOptDir(optDir: string): boolean {
  const s = (optDir || '').trim();
  if (s.length <= 1 || !s.startsWith('/') || hasControlChars(s) || s.includes('..')) {
    return false;
  }
  return /^\/[A-Za-z0-9._/-]+$/.test(s);
}

/**
 * Strictly validates a shared-gateway URL path prefix (e.g. `/musique`, `/`).
 */
export function validatePathPrefix(pathPrefix: string): boolean {
  const s = (pathPrefix || '').trim();
  if (!s || hasControlChars(s) || s.includes('..')) {
    return false;
  }
  return /^\/[A-Za-z0-9._/-]*$/.test(s);
}

/**
 * Strictly validates a remote staging tarball path (must reside under `/tmp/`, no `..`).
 */
export function validateRemoteTarballPath(remotePath: string): boolean {
  const s = (remotePath || '').trim();
  if (s.length <= 5 || !s.startsWith('/tmp/') || hasControlChars(s) || s.includes('..')) {
    return false;
  }
  return /^\/tmp\/[A-Za-z0-9._/-]+$/.test(s);
}

/**
 * Strictly validates a rawfile archive basename (no path separators or `..`).
 */
export function validateTarballRawfile(rawfile: string): boolean {
  const s = (rawfile || '').trim();
  if (!s || s === '.' || s === '..' || s.includes('/') || s.includes('\\') || s.includes('..') || hasControlChars(s)) {
    return false;
  }
  return /^[A-Za-z0-9._-]+$/.test(s);
}

/**
 * Validates all security-critical spec fields before any SSH exec or upload occurs.
 */
export function validateDeploySpec(spec: QCloudDeploySpecLike): QCloudSpecValidationResult {
  const slug = (spec.appSlug || '').trim();
  if (!slug || !/^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$/.test(slug)) {
    return { ok: false, error: 'Invalid appSlug in deploy spec' };
  }
  if (!validatePathPrefix(spec.pathPrefix)) {
    return { ok: false, error: 'Invalid pathPrefix in deploy spec' };
  }
  if (!validateOptDir(spec.optDir)) {
    return { ok: false, error: 'Invalid optDir in deploy spec' };
  }
  if (!validateHealthPath(spec.healthPath)) {
    return { ok: false, error: 'Invalid healthPath in deploy spec' };
  }
  if (!validateTarballRawfile(spec.tarballRawfile)) {
    return { ok: false, error: 'Invalid tarballRawfile in deploy spec' };
  }
  if (spec.remoteTarballPath !== undefined && spec.remoteTarballPath.trim().length > 0) {
    if (!validateRemoteTarballPath(spec.remoteTarballPath)) {
      return { ok: false, error: 'Invalid remoteTarballPath in deploy spec (must be under /tmp/)' };
    }
  }
  if (spec.installResultMarker !== undefined && spec.installResultMarker.trim().length > 0) {
    if (!validateInstallResultMarker(spec.installResultMarker)) {
      return { ok: false, error: 'Invalid installResultMarker in deploy spec' };
    }
  }
  return { ok: true, error: '' };
}

function isValidHostnameOrIp(rawHost: string): boolean {
  const h = (rawHost || '').trim();
  if (!h || h.length > 253 || hasControlChars(h) || SHELL_METACHAR_RE.test(h)) {
    return false;
  }
  if (h.startsWith('-') || h.endsWith('-')) {
    return false;
  }
  if (h.includes(':')) {
    return /^[0-9a-fA-F:]+$/.test(h) && h.includes(':');
  }
  if (/^\d+(?:\.\d+){3}$/.test(h)) {
    const octets = h.split('.');
    for (let i = 0; i < 4; i++) {
      const n = Number.parseInt(octets[i], 10);
      if (!Number.isFinite(n) || n < 0 || n > 255) {
        return false;
      }
    }
    return true;
  }
  const labels = h.split('.');
  for (let i = 0; i < labels.length; i++) {
    const lbl = labels[i];
    if (!lbl || lbl.length > 63) {
      return false;
    }
    if (!/^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$/.test(lbl)) {
      return false;
    }
  }
  return true;
}

function parseEndpointMeta(normUrl: string): EndpointUrlMeta | null {
  const m = normUrl.match(/^(https?):\/\/([^/?#\s]+)(\/[^?#]*)?$/i);
  if (!m || !m[1] || !m[2]) {
    return null;
  }
  const scheme = m[1].toLowerCase();
  const authority = m[2];
  let host = '';
  let port = scheme === 'https' ? 443 : 80;
  if (authority.startsWith('[')) {
    const closeIdx = authority.indexOf(']');
    if (closeIdx <= 1) {
      return null;
    }
    host = authority.slice(1, closeIdx).toLowerCase();
    const rest = authority.slice(closeIdx + 1);
    if (rest.startsWith(':')) {
      const p = Number.parseInt(rest.slice(1), 10);
      if (!Number.isFinite(p) || p < 1 || p > 65535) {
        return null;
      }
      port = p;
    }
  } else {
    const colonIdx = authority.lastIndexOf(':');
    if (colonIdx > 0) {
      host = authority.slice(0, colonIdx).toLowerCase();
      const p = Number.parseInt(authority.slice(colonIdx + 1), 10);
      if (!Number.isFinite(p) || p < 1 || p > 65535) {
        return null;
      }
      port = p;
    } else {
      host = authority.toLowerCase();
    }
  }
  const path = (m[3] || '').replace(/\/+$/, '');
  return { scheme, host, port, path };
}

/**
 * Normalizes a qCloud endpoint base URL (lowercase scheme & host, strips default `:80`/`:443`,
 * removes `?query`, `#hash`, and trailing slashes, and rejects unsafe schemes or control characters).
 */
export function normalizeEndpointOrigin(rawUrl: string): string {
  let trimmed = (rawUrl || '').trim();
  if (!trimmed || hasControlChars(trimmed) || /\s/.test(trimmed)) {
    return '';
  }

  const schemeSep = trimmed.indexOf('://');
  if (schemeSep > 0) {
    const schemeCandidate = trimmed.slice(0, schemeSep).toLowerCase();
    if (schemeCandidate !== 'http' && schemeCandidate !== 'https') {
      return '';
    }
  } else {
    const colonIdx = trimmed.indexOf(':');
    if (colonIdx > 0) {
      const prefix = trimmed.slice(0, colonIdx);
      const afterColon = trimmed.slice(colonIdx + 1);
      if (/^[a-zA-Z][a-zA-Z0-9+.-]*$/.test(prefix) && !/^\d+(?:[/?#]|$)/.test(afterColon)) {
        return '';
      }
    }
    trimmed = `https://${trimmed}`;
  }

  const match = trimmed.match(/^(https?):\/\/([^/?#\s]+)(\/[^?#]*)?/i);
  if (!match || !match[1] || !match[2]) {
    return '';
  }
  const scheme = match[1].toLowerCase();
  const authority = match[2];
  if (authority.includes('@')) {
    return '';
  }

  let host = '';
  let portStr = '';
  if (authority.startsWith('[')) {
    const closeIdx = authority.indexOf(']');
    if (closeIdx <= 1) {
      return '';
    }
    host = authority.slice(1, closeIdx).toLowerCase();
    const rest = authority.slice(closeIdx + 1);
    if (rest.length > 0) {
      if (!rest.startsWith(':')) {
        return '';
      }
      portStr = rest.slice(1);
    }
  } else {
    const firstColon = authority.indexOf(':');
    const lastColon = authority.lastIndexOf(':');
    if (firstColon > 0 && firstColon === lastColon) {
      host = authority.slice(0, firstColon).toLowerCase();
      portStr = authority.slice(firstColon + 1);
    } else if (firstColon >= 0) {
      return '';
    } else {
      host = authority.toLowerCase();
    }
  }

  host = host.replace(/\.+$/, '');
  if (!isValidHostnameOrIp(host)) {
    return '';
  }

  let portSuffix = '';
  if (portStr.length > 0) {
    if (!/^\d{1,5}$/.test(portStr)) {
      return '';
    }
    const portNum = Number.parseInt(portStr, 10);
    if (portNum < 1 || portNum > 65535) {
      return '';
    }
    const isDefaultPort = (scheme === 'https' && portNum === 443) || (scheme === 'http' && portNum === 80);
    if (!isDefaultPort) {
      portSuffix = `:${portNum}`;
    }
  }

  const hostOut = host.includes(':') ? `[${host}]` : host;
  const rawPath = (match[3] || '').replace(/\/+$/, '');
  return `${scheme}://${hostOut}${portSuffix}${rawPath}`;
}

/**
 * Extracts the lowercased hostname/IP from a URL string.
 */
export function extractEndpointHost(rawUrl: string): string {
  const norm = normalizeEndpointOrigin(rawUrl);
  if (!norm) {
    return '';
  }
  const meta = parseEndpointMeta(norm);
  return meta ? meta.host : '';
}

/**
 * Builds a shared-gateway HTTPS endpoint URL from a domain and app path prefix
 * (e.g. `buildSharedAppEndpoint('cloud.example.com', '/musique')` -> `'https://cloud.example.com/musique'`).
 */
export function buildSharedAppEndpoint(domain: string, pathPrefix: string): string {
  let cleanDomain = (domain || '').trim().toLowerCase();
  if (!cleanDomain || hasControlChars(cleanDomain)) {
    return '';
  }
  cleanDomain = cleanDomain.replace(/^https?:\/\//, '');
  const slashIdx = cleanDomain.indexOf('/');
  if (slashIdx >= 0) {
    cleanDomain = cleanDomain.slice(0, slashIdx);
  }
  const colonIdx = cleanDomain.indexOf(':');
  if (colonIdx >= 0) {
    cleanDomain = cleanDomain.slice(0, colonIdx);
  }
  cleanDomain = cleanDomain.replace(/\.+$/, '');
  if (!isValidHostnameOrIp(cleanDomain)) {
    return '';
  }

  const cleanPrefix = (pathPrefix || '').trim().replace(/^\/+|\/+$/g, '');
  if (cleanPrefix.length === 0) {
    return `https://${cleanDomain}`;
  }
  if (
    hasControlChars(cleanPrefix) ||
    SHELL_METACHAR_RE.test(cleanPrefix) ||
    cleanPrefix.includes('..') ||
    !/^[a-zA-Z0-9._/-]+$/.test(cleanPrefix)
  ) {
    return '';
  }
  return `https://${cleanDomain}/${cleanPrefix}`;
}

function matchesAppEndpointUrl(normBase: string, candidateEndpoint: string): boolean {
  const ep = normalizeEndpointOrigin(candidateEndpoint);
  if (!ep) {
    return false;
  }
  const epMeta = parseEndpointMeta(ep);
  if (!epMeta) {
    return false;
  }
  // Root-only endpoints (e.g. https://cloud.example.com) require an EXACT match so they never steal /otherapp
  if (epMeta.path.length === 0) {
    return normBase === ep;
  }
  return normBase === ep || normBase.startsWith(`${ep}/`);
}

function serverHasExplicitApp(srv: QidCloudServerSummary, cleanSlug: string): boolean {
  if (!srv || !srv.deployedApps || !cleanSlug) {
    return false;
  }
  const keys = Object.keys(srv.deployedApps);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    const info = srv.deployedApps[k];
    if (!info) {
      continue;
    }
    const infoSlug = (info.appSlug || k).trim().toLowerCase().replace(/^\/+|\/+$/g, '');
    if (infoSlug === cleanSlug) {
      return true;
    }
  }
  return false;
}

/**
 * Matches a live endpoint URL back to the corresponding QID Cloud Vault server entry:
 * - Pass 1: checks explicit `deployedApps[appSlug]` endpointUrl and legacyRootUrl
 *   (requiring exact match for root-path URLs so `https://host` never steals `/otherapp`).
 * - Pass 2: falls back to domain/sshHost matching ONLY when no server explicitly lists `appSlug`
 *   and `baseUrl` does not use a conflicting non-default scheme or port.
 */
export function matchVaultServerForEndpoint(
  baseUrl: string,
  appSlug: string,
  servers: QidCloudServerSummary[]
): QidCloudServerSummary | null {
  const normBase = normalizeEndpointOrigin(baseUrl);
  if (!normBase || !Array.isArray(servers) || servers.length === 0) {
    return null;
  }
  const baseMeta = parseEndpointMeta(normBase);
  if (!baseMeta) {
    return null;
  }
  const cleanSlug = (appSlug || '').trim().toLowerCase().replace(/^\/+|\/+$/g, '');

  // Pass 1: exact or path-bounded deployedApps[appSlug] endpoint match
  let anyServerListsApp = false;
  if (cleanSlug.length > 0) {
    for (let i = 0; i < servers.length; i++) {
      const srv = servers[i];
      if (!srv || !srv.deployedApps) {
        continue;
      }
      const keys = Object.keys(srv.deployedApps);
      for (let k = 0; k < keys.length; k++) {
        const key = keys[k];
        const info = srv.deployedApps[key];
        if (!info) {
          continue;
        }
        const infoSlug = (info.appSlug || key).trim().toLowerCase().replace(/^\/+|\/+$/g, '');
        if (infoSlug !== cleanSlug) {
          continue;
        }
        anyServerListsApp = true;
        if (matchesAppEndpointUrl(normBase, info.endpointUrl || '')) {
          return srv;
        }
        if (matchesAppEndpointUrl(normBase, info.legacyRootUrl || '')) {
          return srv;
        }
      }
    }
  }

  // Pass 2: host/domain fallback — skip if another server already explicitly owns `appSlug`
  // or if `baseUrl` uses a conflicting non-default scheme or port.
  if (anyServerListsApp) {
    return null;
  }
  if (baseMeta.scheme !== 'https' || baseMeta.port !== 443) {
    return null;
  }

  const targetHost = baseMeta.host;
  if (targetHost) {
    for (let i = 0; i < servers.length; i++) {
      const srv = servers[i];
      if (!srv || serverHasExplicitApp(srv, cleanSlug)) {
        continue;
      }
      const dom = extractEndpointHost(srv.domain || '') || (srv.domain || '').trim().toLowerCase().replace(/\.+$/, '');
      const host = (srv.sshHost || '').trim().toLowerCase().replace(/^\[|\]$/g, '');
      if ((dom && dom === targetHost) || (host && host === targetHost)) {
        return srv;
      }
    }
  }
  return null;
}

/**
 * Deduplicates and merges comma-separated QID owner subject strings while preserving first-seen order.
 */
export function mergeOwnerSubs(rawSubs: string[]): string {
  if (!Array.isArray(rawSubs) || rawSubs.length === 0) {
    return '';
  }
  const out: string[] = [];
  for (let i = 0; i < rawSubs.length; i++) {
    const entry = rawSubs[i] || '';
    const parts = entry.split(',');
    for (let j = 0; j < parts.length; j++) {
      const clean = parts[j].trim();
      if (clean.length === 0 || hasControlChars(clean) || SHELL_METACHAR_RE.test(clean)) {
        continue;
      }
      if (!out.includes(clean)) {
        out.push(clean);
      }
    }
  }
  return out.join(',');
}

function finalizeParsedInstallJson(
  parsed: RawInstallJson,
  fallbackDomain: string,
  fallbackHost: string,
  defaultPort: number,
  defaultPathPrefix: string
): QCloudInstallResult | null {
  if (typeof parsed.ok !== 'boolean') {
    return null;
  }
  const parsedPort = typeof parsed.port === 'number'
    ? Math.floor(parsed.port)
    : (typeof parsed.port === 'string' && /^\d+$/.test(parsed.port.trim()) ? Number.parseInt(parsed.port.trim(), 10) : 0);
  const effectivePort = parsedPort > 0 && parsedPort <= 65535 ? parsedPort : (defaultPort > 0 ? defaultPort : 0);

  if (!parsed.ok) {
    return {
      ok: false,
      endpoint: '',
      token: '',
      port: effectivePort,
      version: (parsed.version || '').trim(),
      mode: (parsed.mode || '').trim(),
      error: (parsed.error || 'Remote installer reported failure').trim(),
    };
  }

  let rawEndpoint = (parsed.endpoint || '').trim();
  if (fallbackHost && rawEndpoint.includes('<SERVER_IP>')) {
    rawEndpoint = rawEndpoint.split('<SERVER_IP>').join(fallbackHost);
  }
  let endpoint = normalizeEndpointOrigin(rawEndpoint);
  if (!endpoint && fallbackDomain) {
    endpoint = buildSharedAppEndpoint(fallbackDomain, defaultPathPrefix);
  }
  if (!endpoint && fallbackHost && effectivePort > 0) {
    const cleanHost = fallbackHost.includes(':') && !fallbackHost.startsWith('[')
      ? `[${fallbackHost}]`
      : fallbackHost;
    const cleanPrefix = (defaultPathPrefix || '').trim().replace(/^\/+|\/+$/g, '');
    const suffix = cleanPrefix.length > 0 ? `/${cleanPrefix}` : '';
    endpoint = `http://${cleanHost}:${effectivePort}${suffix}`;
  }

  return {
    ok: true,
    endpoint: endpoint,
    token: (parsed.token || '').trim(),
    port: effectivePort,
    version: (parsed.version || '').trim(),
    mode: (parsed.mode || '').trim(),
    error: '',
  };
}

/**
 * Robustly extracts the final installer JSON payload from noisy SSH stdout.
 */
export function parseInstallOutputJson(
  stdout: string,
  markerPrefixes?: string[],
  fallbackDomain: string = '',
  fallbackHost: string = '',
  defaultPort: number = 0,
  defaultPathPrefix: string = ''
): QCloudInstallResult | null {
  if (!stdout) {
    return null;
  }
  const lines = stdout.split(/\r?\n/);

  for (let i = lines.length - 1; i >= 0; i--) {
    const line = stripAnsiSequences(lines[i]).trim();
    if (!line) {
      continue;
    }
    let jsonCandidate = '';
    if (markerPrefixes && markerPrefixes.length > 0) {
      for (let m = 0; m < markerPrefixes.length; m++) {
        const prefix = markerPrefixes[m];
        if (!prefix) {
          continue;
        }
        const idx = line.indexOf(prefix);
        if (idx >= 0) {
          jsonCandidate = line.slice(idx + prefix.length).trim();
          break;
        }
      }
    }
    if (!jsonCandidate) {
      const genericMatch = line.match(/[A-Z0-9_]+_INSTALL_RESULT=(\{.*\})\s*$/);
      if (genericMatch && genericMatch[1]) {
        jsonCandidate = genericMatch[1].trim();
      }
    }
    if (jsonCandidate.startsWith('{')) {
      try {
        const parsed = JSON.parse(jsonCandidate) as RawInstallJson;
        const result = finalizeParsedInstallJson(
          parsed,
          fallbackDomain,
          fallbackHost,
          defaultPort,
          defaultPathPrefix
        );
        if (result !== null) {
          return result;
        }
      } catch (_) {}
    }
  }

  for (let i = lines.length - 1; i >= 0; i--) {
    const line = stripAnsiSequences(lines[i]).trim();
    if (!line.startsWith('{') || !line.endsWith('}')) {
      continue;
    }
    try {
      const parsed = JSON.parse(line) as RawInstallJson;
      const hasResultField = parsed.endpoint !== undefined || parsed.token !== undefined || parsed.error !== undefined;
      if (typeof parsed.ok === 'boolean' && hasResultField) {
        const result = finalizeParsedInstallJson(
          parsed,
          fallbackDomain,
          fallbackHost,
          defaultPort,
          defaultPathPrefix
        );
        if (result !== null) {
          return result;
        }
      }
    } catch (_) {}
  }
  return null;
}

/**
 * Extracts the most relevant high-signal failure message from noisy SSH stderr/stdout logs.
 */
export function extractDeployFailureDetail(stderr: string, stdout: string): string {
  const combined = `${stderr || ''}\n${stdout || ''}`;
  const lines = combined.split(/\r?\n/);
  const isNoise = (t: string): boolean => {
    if (!t || /[A-Z0-9_]+_INSTALL_RESULT=/.test(t) || /[A-Z0-9_]+_ATTACH_MISSING/.test(t)) {
      return true;
    }
    if (t === '[STEP:BUILDING]' || t.includes('Ignoring unknown extended header keyword')) {
      return true;
    }
    return false;
  };
  const isHighSignal = (t: string): boolean => {
    return /\[ERROR\]|ERROR:|failed to solve|error:|cannot connect|permission denied|no space left|out of memory|oom|killed|timed out|exit code|health_check_timeout|EACCES|ENOSPC|ENOTFOUND/i.test(t);
  };

  for (let i = lines.length - 1; i >= 0; i--) {
    const t = stripAnsiSequences(lines[i]).trim();
    if (!isNoise(t) && isHighSignal(t)) {
      return t.slice(0, 220);
    }
  }
  for (let i = lines.length - 1; i >= 0; i--) {
    const t = stripAnsiSequences(lines[i]).trim();
    if (!isNoise(t)) {
      return t.slice(0, 220);
    }
  }
  return '';
}

/**
 * Validates and sanitizes an SSH deploy target, enforcing port range `1..65535` and blocking
 * shell metacharacters, control characters, and CLI option injection (leading `-`) in host, username, and domain.
 */
export function validateDeployTarget(target: QCloudSshTarget): QCloudTargetValidationResult {
  const rawHostInput = (target.host || '').trim().replace(/：/g, ':');
  if (!rawHostInput) {
    return { ok: false, host: '', port: 0, username: '', domain: '', error: 'SSH host is required' };
  }
  if (hasControlChars(rawHostInput) || SHELL_METACHAR_RE.test(rawHostInput)) {
    return { ok: false, host: '', port: 0, username: '', domain: '', error: 'SSH host contains invalid or unsafe characters' };
  }

  let hostPart = rawHostInput.replace(/^ssh:\/\//i, '');
  if (hostPart.includes('/')) {
    return { ok: false, host: '', port: 0, username: '', domain: '', error: 'SSH host must not contain a URL path' };
  }

  let username = (target.username || '').trim();
  const atIdx = hostPart.indexOf('@');
  if (atIdx >= 0) {
    const inlineUser = hostPart.slice(0, atIdx).trim();
    if (!inlineUser) {
      return { ok: false, host: '', port: 0, username: '', domain: '', error: 'SSH username before @ is empty' };
    }
    if (!username || username === 'root') {
      username = inlineUser;
    }
    hostPart = hostPart.slice(atIdx + 1).trim();
  }
  if (!username) {
    username = 'root';
  }

  let inlinePort = 0;
  let hasInlinePort = false;
  if (hostPart.startsWith('[')) {
    const closeIdx = hostPart.indexOf(']');
    if (closeIdx <= 1) {
      return { ok: false, host: '', port: 0, username: '', domain: '', error: 'Invalid bracketed IPv6 SSH host' };
    }
    const afterBracket = hostPart.slice(closeIdx + 1);
    hostPart = hostPart.slice(1, closeIdx);
    if (afterBracket.length > 0) {
      if (!afterBracket.startsWith(':') || !/^\d{1,5}$/.test(afterBracket.slice(1))) {
        return { ok: false, host: '', port: 0, username: '', domain: '', error: 'SSH port must be an integer between 1 and 65535' };
      }
      inlinePort = Number.parseInt(afterBracket.slice(1), 10);
      hasInlinePort = true;
    }
  } else {
    const firstColon = hostPart.indexOf(':');
    const lastColon = hostPart.lastIndexOf(':');
    if (firstColon > 0 && firstColon === lastColon) {
      const pStr = hostPart.slice(firstColon + 1);
      if (!/^\d{1,5}$/.test(pStr)) {
        return { ok: false, host: '', port: 0, username: '', domain: '', error: 'SSH port must be an integer between 1 and 65535' };
      }
      inlinePort = Number.parseInt(pStr, 10);
      hasInlinePort = true;
      hostPart = hostPart.slice(0, firstColon);
    }
  }

  if (!isValidHostnameOrIp(hostPart)) {
    return { ok: false, host: '', port: 0, username: '', domain: '', error: 'SSH host is not a valid hostname or IP address' };
  }

  if (
    hasControlChars(username) ||
    SHELL_METACHAR_RE.test(username) ||
    !/^[a-zA-Z_][a-zA-Z0-9._-]{0,63}$/.test(username)
  ) {
    return { ok: false, host: '', port: 0, username: '', domain: '', error: 'SSH username contains invalid or unsafe characters' };
  }

  const rawPort = target.port;
  let effectivePort = rawPort;
  if (hasInlinePort && (rawPort === 22 || rawPort === undefined)) {
    effectivePort = inlinePort;
  }
  if (
    typeof effectivePort !== 'number' ||
    !Number.isFinite(effectivePort) ||
    Math.floor(effectivePort) !== effectivePort ||
    effectivePort < 1 ||
    effectivePort > 65535
  ) {
    return { ok: false, host: '', port: 0, username: '', domain: '', error: 'SSH port must be an integer between 1 and 65535' };
  }

  let cleanDomain = (target.domain || '').trim();
  if (cleanDomain.length > 0) {
    if (hasControlChars(cleanDomain) || SHELL_METACHAR_RE.test(cleanDomain)) {
      return { ok: false, host: '', port: 0, username: '', domain: '', error: 'Domain contains invalid or unsafe characters' };
    }
    cleanDomain = cleanDomain.toLowerCase().replace(/^https?:\/\//, '');
    const slashIdx = cleanDomain.indexOf('/');
    if (slashIdx >= 0) {
      cleanDomain = cleanDomain.slice(0, slashIdx);
    }
    cleanDomain = cleanDomain.replace(/\.+$/, '');
    if (
      !cleanDomain ||
      cleanDomain.startsWith('-') ||
      !isValidHostnameOrIp(cleanDomain) ||
      cleanDomain.includes(':')
    ) {
      return { ok: false, host: '', port: 0, username: '', domain: '', error: 'Domain is not a valid FQDN or IPv4 host' };
    }
  }

  return {
    ok: true,
    host: hostPart,
    port: effectivePort,
    username: username,
    domain: cleanDomain,
    error: '',
  };
}
