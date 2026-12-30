// @qseries/qnetworkkit — Strict RFC 3986 / RFC 6890 URL, 128-bit IPv6 SSRF/FakeIP, Header & Redaction Utilities.
// Pure TypeScript (zero HarmonyOS runtime imports) for direct Node.js unit testing.

export interface QParsedHttpUrl {
  raw: string;
  scheme: string;
  host: string;
  port: number;
  hasUserinfo: boolean;
  pathAndQuery: string;
}

function hasControlOrWhitespace(str: string): boolean {
  for (let i = 0; i < str.length; i++) {
    const code = str.charCodeAt(i);
    if (code <= 0x20 || code === 0x7F) {
      return true;
    }
  }
  return false;
}

/**
 * Strictly parses an `http://` or `https://` URL, rejecting backslashes (`\`), control chars,
 * whitespace, empty hosts, invalid ports, and malformed IPv6 brackets.
 */
export function parseStrictHttpUrl(rawUrl: string): QParsedHttpUrl | null {
  const trimmed = (rawUrl || '').trim();
  if (!trimmed || hasControlOrWhitespace(trimmed) || trimmed.includes('\\')) {
    return null;
  }
  const schemeMatch = trimmed.match(/^(https?):\/\//i);
  if (!schemeMatch) {
    return null;
  }
  const scheme = schemeMatch[1].toLowerCase();
  const rest = trimmed.slice(schemeMatch[0].length);
  if (!rest) {
    return null;
  }

  let authEnd = rest.length;
  for (let i = 0; i < rest.length; i++) {
    const ch = rest.charAt(i);
    if (ch === '/' || ch === '?' || ch === '#') {
      authEnd = i;
      break;
    }
  }
  let authority = rest.slice(0, authEnd);
  if (!authority) {
    return null;
  }

  let hasUserinfo = false;
  const atIdx = authority.lastIndexOf('@');
  if (atIdx >= 0) {
    hasUserinfo = true;
    authority = authority.slice(atIdx + 1);
  }
  if (!authority) {
    return null;
  }

  let host = '';
  let port = scheme === 'https' ? 443 : 80;
  if (authority.startsWith('[')) {
    const closeIdx = authority.indexOf(']');
    if (closeIdx <= 1) {
      return null;
    }
    host = authority.slice(1, closeIdx).toLowerCase();
    const tail = authority.slice(closeIdx + 1);
    if (tail.length > 0) {
      if (!tail.startsWith(':')) {
        return null;
      }
      const portStr = tail.slice(1);
      if (!/^\d{1,5}$/.test(portStr)) {
        return null;
      }
      const p = Number.parseInt(portStr, 10);
      if (p < 1 || p > 65535) {
        return null;
      }
      port = p;
    }
  } else {
    const firstColon = authority.indexOf(':');
    const lastColon = authority.lastIndexOf(':');
    if (firstColon !== lastColon) {
      // Multiple colons outside brackets are invalid in authority
      return null;
    }
    if (firstColon === 0) {
      // Empty host before port (e.g. https://:443/)
      return null;
    }
    if (firstColon > 0) {
      host = authority.slice(0, firstColon).toLowerCase();
      const portStr = authority.slice(firstColon + 1);
      if (!/^\d{1,5}$/.test(portStr)) {
        return null;
      }
      const p = Number.parseInt(portStr, 10);
      if (p < 1 || p > 65535) {
        return null;
      }
      port = p;
    } else {
      host = authority.toLowerCase();
    }
    if (host.includes('[') || host.includes(']')) {
      return null;
    }
  }

  if (!host) {
    return null;
  }

  const tailPath = rest.slice(authEnd);
  const hashIdx = tailPath.indexOf('#');
  const pathAndQuery = hashIdx >= 0 ? tailPath.slice(0, hashIdx) : tailPath;

  return {
    raw: trimmed,
    scheme,
    host,
    port,
    hasUserinfo,
    pathAndQuery: pathAndQuery.length > 0 ? pathAndQuery : '/'
  };
}

export function resolveSafeHttpUrl(rawUrl: string, fallbackUrl: string = ''): string {
  const parsed = parseStrictHttpUrl(rawUrl);
  return parsed ? parsed.raw : fallbackUrl;
}

export function extractDisplayHost(rawUrl: string, fallbackHost: string = ''): string {
  const parsed = parseStrictHttpUrl(rawUrl);
  return parsed ? parsed.host : fallbackHost;
}

/**
 * Rejects decimal (`2130706433`), hex (`0x7f000001`), octal (`0177.0.0.1`), and shorthand (`127.1`)
 * non-canonical IPv4 literals commonly used to bypass SSRF host filters.
 */
export function isNonCanonicalNumericHost(host: string): boolean {
  const clean = (host || '').trim().replace(/\.+$/, '');
  if (!clean || clean.includes(':')) {
    return false;
  }
  const labels = clean.split('.');
  if (labels.length === 0) {
    return true;
  }
  let allNumeric = true;
  for (let i = 0; i < labels.length; i++) {
    const lbl = labels[i];
    if (!lbl) {
      return true;
    }
    const isHex = (lbl.startsWith('0x') || lbl.startsWith('0X')) &&
      lbl.length > 2 && /^[0-9a-fA-F]+$/.test(lbl.slice(2));
    const isDec = /^[0-9]+$/.test(lbl);
    if (!isHex && !isDec) {
      allNumeric = false;
      break;
    }
  }
  if (!allNumeric) {
    return false;
  }
  if (labels.length !== 4) {
    return true;
  }
  for (let i = 0; i < 4; i++) {
    const lbl = labels[i];
    if (!/^[0-9]+$/.test(lbl)) {
      return true;
    }
    if (lbl.length > 1 && lbl.startsWith('0')) {
      return true;
    }
    const n = Number.parseInt(lbl, 10);
    if (!Number.isFinite(n) || n < 0 || n > 255) {
      return true;
    }
  }
  return false;
}

export function parseCanonicalIpv4(host: string): number[] | null {
  const clean = (host || '').trim();
  const parts = clean.split('.');
  if (parts.length !== 4) {
    return null;
  }
  const out: number[] = [];
  for (let i = 0; i < 4; i++) {
    const p = parts[i];
    if (!/^[0-9]+$/.test(p) || (p.length > 1 && p.startsWith('0'))) {
      return null;
    }
    const v = Number.parseInt(p, 10);
    if (v < 0 || v > 255) {
      return null;
    }
    out.push(v);
  }
  return out;
}

function isForbiddenIpv4Octets(a: number, b: number, c: number, _d: number): boolean {
  if (a === 0 || a === 10 || a === 127 || a >= 224) return true;
  if (a === 100 && b >= 64 && b <= 127) return true; // CGNAT 100.64.0.0/10
  if (a === 169 && b === 254) return true; // Link-local
  if (a === 172 && b >= 16 && b <= 31) return true; // RFC1918
  if (a === 192 && b === 168) return true; // RFC1918
  if (a === 192 && b === 0 && (c === 0 || c === 2)) return true; // IETF / TEST-NET-1
  if (a === 192 && b === 88 && c === 99) return true; // 6to4 relay
  if (a === 198 && (b === 18 || b === 19)) return true; // 198.18.0.0/15 FakeIP / benchmark
  if (a === 198 && b === 51 && c === 100) return true; // TEST-NET-2
  if (a === 203 && b === 0 && c === 113) return true; // TEST-NET-3
  return false;
}

/**
 * Checks whether an IPv4 address falls in RFC 6890 non-global / private / loopback / CGNAT / FakeIP space.
 */
export function isForbiddenIpv4(host: string): boolean {
  const octets = parseCanonicalIpv4(host);
  if (!octets) {
    return false;
  }
  return isForbiddenIpv4Octets(octets[0], octets[1], octets[2], octets[3]);
}

/**
 * Full 128-bit RFC 4291 / RFC 5952 IPv6 parser returning 8 canonical 16-bit hextets (0..0xffff),
 * handling `::` compression and embedded IPv4 tails, while rejecting zone IDs (`%`) and invalid literals.
 */
export function parseIpv6Hextets(rawHost: string): number[] | null {
  const clean = (rawHost || '').trim().toLowerCase().replace(/^\[|\]$/g, '');
  if (!clean || !clean.includes(':') || clean.includes('%')) {
    return null;
  }

  let normalized = clean;
  // Convert trailing embedded IPv4 (e.g. ::ffff:127.0.0.1 or 0:0:0:0:0:ffff:198.18.0.1) to two hex groups
  const lastColon = normalized.lastIndexOf(':');
  const tail = normalized.slice(lastColon + 1);
  if (tail.includes('.')) {
    const v4 = parseCanonicalIpv4(tail);
    if (!v4) {
      return null;
    }
    const hi = ((v4[0] << 8) | v4[1]).toString(16);
    const lo = ((v4[2] << 8) | v4[3]).toString(16);
    normalized = `${normalized.slice(0, lastColon + 1)}${hi}:${lo}`;
  }

  const dblIdx = normalized.indexOf('::');
  if (dblIdx >= 0 && normalized.indexOf('::', dblIdx + 2) >= 0) {
    return null; // At most one '::'
  }

  const parseGroups = (segStr: string): number[] | null => {
    if (!segStr) {
      return [];
    }
    const parts = segStr.split(':');
    const nums: number[] = [];
    for (let i = 0; i < parts.length; i++) {
      const p = parts[i];
      if (!/^[0-9a-f]{1,4}$/.test(p)) {
        return null;
      }
      nums.push(Number.parseInt(p, 16));
    }
    return nums;
  };

  if (dblIdx >= 0) {
    const left = parseGroups(normalized.slice(0, dblIdx));
    const right = parseGroups(normalized.slice(dblIdx + 2));
    if (!left || !right) {
      return null;
    }
    const missing = 8 - (left.length + right.length);
    if (missing < 1) {
      return null;
    }
    const out: number[] = [];
    for (let i = 0; i < left.length; i++) out.push(left[i]);
    for (let i = 0; i < missing; i++) out.push(0);
    for (let i = 0; i < right.length; i++) out.push(right[i]);
    return out;
  }

  const full = parseGroups(normalized);
  if (!full || full.length !== 8) {
    return null;
  }
  return full;
}

/**
 * Strict RFC 6890 IPv6 blocklist over canonical 128-bit hextets (matches Qast Rust `is_forbidden_ipv6`).
 */
export function isForbiddenIpv6(host: string): boolean {
  const s = parseIpv6Hextets(host);
  if (!s) {
    return true; // Any malformed colon-containing literal is forbidden
  }
  const s0 = s[0];
  const s1 = s[1];
  const s2 = s[2];
  const s3 = s[3];
  const s4 = s[4];
  const s5 = s[5];
  const s6 = s[6];
  const s7 = s[7];

  // Unspecified ::/128 or loopback ::1/128 or deprecated IPv4-compatible ::/96
  if (s0 === 0 && s1 === 0 && s2 === 0 && s3 === 0 && s4 === 0 && s5 === 0) {
    return true;
  }
  // IPv4-mapped ::ffff:0:0/96 -> validate embedded IPv4 (and block non-global)
  if (s0 === 0 && s1 === 0 && s2 === 0 && s3 === 0 && s4 === 0 && s5 === 0xffff) {
    return isForbiddenIpv4Octets((s6 >> 8) & 0xff, s6 & 0xff, (s7 >> 8) & 0xff, s7 & 0xff);
  }
  // IPv4-translated ::ffff:0:0:0/96
  if (s0 === 0 && s1 === 0 && s2 === 0 && s3 === 0 && s4 === 0xffff && s5 === 0) {
    return true;
  }
  // NAT64 local-use 64:ff9b:1::/48 -> always block
  if (s0 === 0x0064 && s1 === 0xff9b && s2 === 0x0001) {
    return true;
  }
  // NAT64 well-known 64:ff9b::/96 -> validate embedded IPv4
  if (s0 === 0x0064 && s1 === 0xff9b && s2 === 0 && s3 === 0 && s4 === 0 && s5 === 0) {
    return isForbiddenIpv4Octets((s6 >> 8) & 0xff, s6 & 0xff, (s7 >> 8) & 0xff, s7 & 0xff);
  }
  // Only RFC 4291 Global Unicast 2000::/3 is permitted outside validated NAT64/IPv4-mapped
  // (This blocks ULA fc00::/7, link-local fe80::/10, site-local fec0::/10, multicast ff00::/8, discard 100::/64)
  if ((s0 & 0xe000) !== 0x2000) {
    return true;
  }
  // 2001:0000::/23 (Teredo 2001::/32, benchmarking 2001:2::/48, ORCHID 2001:10::/28, 2001:20::/28)
  if (s0 === 0x2001 && (s1 & 0xfe00) === 0x0000) {
    return true;
  }
  // 2001:db8::/32 documentation
  if (s0 === 0x2001 && s1 === 0x0db8) {
    return true;
  }
  // 2002::/16 6to4
  if (s0 === 0x2002) {
    return true;
  }
  // 3fff::/20 RFC 9637 documentation
  if (s0 === 0x3fff && (s1 & 0xf000) === 0x0000) {
    return true;
  }
  return false;
}

/**
 * Detects VPN FakeDNS / FakeIP ranges across IPv4 (`198.18.0.0/15`), IPv4-mapped IPv6
 * (both dotted `::ffff:198.18.x.x` and RFC 5952 hex `::ffff:c612:xxxx`), IPv6 `fc00::/18`,
 * and Mihomo/Clash ULA pool `fdfe:dcba:9876::/48`.
 */
export function isFakeIpAddress(ip: string): boolean {
  const clean = (ip || '').trim().toLowerCase().replace(/^\[|\]$/g, '');
  if (!clean) {
    return false;
  }
  const v4 = parseCanonicalIpv4(clean);
  if (v4) {
    return v4[0] === 198 && (v4[1] === 18 || v4[1] === 19);
  }
  const s = parseIpv6Hextets(clean);
  if (!s) {
    return false;
  }
  // IPv4-mapped ::ffff:198.18.0.0/111 (c612:0000 .. c613:ffff)
  if (s[0] === 0 && s[1] === 0 && s[2] === 0 && s[3] === 0 && s[4] === 0 && s[5] === 0xffff) {
    const a = (s[6] >> 8) & 0xff;
    const b = s[6] & 0xff;
    return a === 198 && (b === 18 || b === 19);
  }
  // fc00::/18 -> s[0] === 0xfc00 and top 2 bits of s[1] are 0
  if (s[0] === 0xfc00 && (s[1] & 0xc000) === 0) {
    return true;
  }
  // Mihomo / Clash / Sing-box IPv6 FakeIP ULA pool: fdfe:dcba:9876::/48
  if (s[0] === 0xfdfe && s[1] === 0xdcba && s[2] === 0x9876) {
    return true;
  }
  return false;
}

/**
 * Validates that a URL is a public HTTPS URL (rejects non-HTTPS, userinfo `@`, backslashes,
 * trailing-dot `localhost.`/`.local.`/`.internal`/`.home.arpa`/`.lan`, non-canonical IPv4,
 * RFC 6890 non-global IPv4/IPv6, and control characters). Suitable for SSRF-safe cover/media/config fetches.
 */
export function isValidPublicHttpsUrl(rawUrl: string): boolean {
  const parsed = parseStrictHttpUrl(rawUrl);
  if (!parsed || parsed.scheme !== 'https' || parsed.hasUserinfo) {
    return false;
  }
  const host = parsed.host;
  if (host.includes(':')) {
    return !isForbiddenIpv6(host);
  }
  const canonicalHost = host.replace(/\.+$/, '');
  if (!canonicalHost || canonicalHost === 'localhost' ||
    canonicalHost.endsWith('.localhost') || canonicalHost.endsWith('.local') ||
    canonicalHost === 'internal' || canonicalHost.endsWith('.internal') ||
    canonicalHost === 'home.arpa' || canonicalHost.endsWith('.home.arpa') ||
    canonicalHost === 'lan' || canonicalHost.endsWith('.lan')) {
    return false;
  }
  if (isNonCanonicalNumericHost(canonicalHost)) {
    return false;
  }
  if (isForbiddenIpv4(canonicalHost)) {
    return false;
  }
  return true;
}

/**
 * Resolves an HTTP Location header against a base URL per RFC 3986, rejecting unsafe schemes,
 * backslashes, and control characters.
 */
export function resolveRedirectUrl(baseUrl: string, location: string): string {
  const loc = (location || '').trim();
  if (!loc || hasControlOrWhitespace(loc) || loc.includes('\\')) {
    return '';
  }
  if (/^https?:\/\//i.test(loc)) {
    return resolveSafeHttpUrl(loc, '');
  }
  const base = parseStrictHttpUrl(baseUrl);
  if (!base) {
    return '';
  }
  const colonIdx = loc.indexOf(':');
  if (colonIdx > 0 && !loc.startsWith('//')) {
    const prefix = loc.slice(0, colonIdx);
    if (/^[a-zA-Z][a-zA-Z0-9+.-]*$/.test(prefix)) {
      return '';
    }
  }
  const defaultPort = base.scheme === 'https' ? 443 : 80;
  const hostPart = base.host.includes(':') ? `[${base.host}]` : base.host;
  const authority = base.port === defaultPort ? hostPart : `${hostPart}:${base.port}`;
  const basePath = base.pathAndQuery.split('?')[0] || '/';

  if (loc.startsWith('//')) {
    return resolveSafeHttpUrl(`${base.scheme}:${loc}`, '');
  }
  if (loc.startsWith('/')) {
    return `${base.scheme}://${authority}${loc}`;
  }
  if (loc.startsWith('?')) {
    return `${base.scheme}://${authority}${basePath}${loc}`;
  }
  if (loc.startsWith('#')) {
    return base.raw;
  }
  const lastSlash = basePath.lastIndexOf('/');
  const dir = lastSlash >= 0 ? basePath.slice(0, lastSlash + 1) : '/';
  return `${base.scheme}://${authority}${dir}${loc}`;
}

export function normalizeHeaders(raw: Object | undefined): Record<string, string> {
  const out: Record<string, string> = {};
  if (!raw || typeof raw !== 'object') {
    return out;
  }
  const rec = raw as Record<string, Object | null | undefined>;
  const keys = Object.keys(rec);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    const v = rec[k];
    if (typeof v === 'string') {
      out[k.toLowerCase()] = v;
    } else if (Array.isArray(v)) {
      const items = v as Object[];
      const parts: string[] = [];
      for (let j = 0; j < items.length; j++) {
        parts.push(String(items[j]));
      }
      out[k.toLowerCase()] = parts.join(', ');
    } else if (v !== undefined && v !== null) {
      out[k.toLowerCase()] = String(v);
    }
  }
  return out;
}

export function getHeaderCaseInsensitive(
  headers: Record<string, string> | undefined,
  name: string
): string {
  if (!headers || !name) {
    return '';
  }
  const target = name.toLowerCase();
  if (typeof headers[target] === 'string') {
    return headers[target];
  }
  const keys = Object.keys(headers);
  for (let i = 0; i < keys.length; i++) {
    if (keys[i].toLowerCase() === target) {
      return headers[keys[i]] || '';
    }
  }
  return '';
}

/**
 * Splits a potentially comma-joined `Set-Cookie` header string into individual cookie strings
 * without breaking on commas inside `Expires=Wed, 23 Dec 2026 ...` date clauses or quoted values.
 */
export function splitSetCookieHeaders(raw: string): string[] {
  const input = (raw || '').trim();
  if (!input) {
    return [];
  }
  const parts: string[] = [];
  let start = 0;
  let inExpires = false;
  let inQuotes = false;
  for (let i = 0; i < input.length; i++) {
    const ch = input.charAt(i);
    if (ch === '"' && (i === 0 || input.charAt(i - 1) !== '\\')) {
      inQuotes = !inQuotes;
      continue;
    }
    if (inQuotes) {
      continue;
    }
    if (ch === ';') {
      inExpires = false;
      continue;
    }
    if (!inExpires && (ch === 'e' || ch === 'E')) {
      const prev = i > 0 ? input.charAt(i - 1) : '';
      if (prev === ';' || prev === ' ' || prev === '\t') {
        const slice = input.slice(i, i + 8).toLowerCase();
        if (slice === 'expires=') {
          inExpires = true;
        }
      }
    }
    if (ch === ',') {
      const after = input.slice(i + 1).replace(/^\s+/, '');
      if (inExpires) {
        inExpires = false;
        // Skip the day-of-week comma inside `Expires=Wed, 23 Dec 2026 ...`, while still
        // splitting if `Expires=...` was the final attribute before `, nextCookie=...`.
        if (!/^[A-Za-z0-9_!#$%&'*+\-.^`|~]+=/.test(after)) {
          continue;
        }
      }
      // Only split when the segment after `,` looks like `<cookie-name>=` (not a bare attribute word).
      if (/^[A-Za-z0-9_!#$%&'*+\-.^`|~]+=/.test(after)) {
        const piece = input.slice(start, i).trim();
        if (piece) {
          parts.push(piece);
        }
        start = i + 1;
      }
    }
  }
  const tail = input.slice(start).trim();
  if (tail) {
    parts.push(tail);
  }
  return parts;
}

export function redactSecretsInText(raw: string): string {
  return (raw || '')
    .replace(/:\/\/[^/@\s]+@/g, '://[REDACTED]@')
    .replace(/\b(Bearer|Basic|Digest|Token)\s+[A-Za-z0-9._~+/=-]+/gi, '$1 [REDACTED]')
    .replace(/\b(Cookie|Set-Cookie|X-API-Key|X-Qmart-Bug-Key|X-Bridge-Token)\s*:\s*[^\r\n]+/gi, '$1: [REDACTED]')
    .replace(/cookie=[^;\s]+/gi, 'cookie=[REDACTED]')
    .replace(/([?&#](?:token|access_token|refresh_token|id_token|api[_-]?key|key|secret|sig|signature|auth|password|code)=)[^&#\s]+/gi, '$1[REDACTED]')
    .replace(/\b(token|access_token|refresh_token|api[_-]?key|ingest_key|password|secret|bridge_token)=[^&\s;]+/gi, '$1=[REDACTED]')
    .replace(/("(?:password|token|access_token|refresh_token|id_token|api_key|apiKey|ingest_key|ingestKey|secret|sshPassword|sshPrivateKey|privateKey|bridgeToken|bridge_token)"\s*:\s*)"(?:[^"\\]|\\.)*"/gi, '$1"[REDACTED]"')
    .replace(/\bsk-[A-Za-z0-9_-]{8,}/g, 'sk-[REDACTED]')
    .replace(/\bqmb_live_[A-Za-z0-9_-]{6,}/g, 'qmb_live_[REDACTED]')
    .replace(/\bqcs1_[A-Za-z0-9_-]{6,}/g, 'qcs1_[REDACTED]')
    .replace(/\bqwb_[A-Za-z0-9_-]{6,}/g, 'qwb_[REDACTED]');
}

export function redactUrlForLog(rawUrl: string, maxLen: number = 140): string {
  const noFrag = (rawUrl || '').split('#')[0];
  const noQuery = noFrag.split('?')[0];
  return redactSecretsInText(noQuery).slice(0, maxLen);
}
