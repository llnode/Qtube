import { common } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import qtubeSsh, { SshExecResult, SshTestResult } from 'libqtube_ssh.so';

export const STANDALONE_INSTALL_SCRIPT_URL: string =
  'https://raw.githubusercontent.com/llnode/Qtube/main/bridge/install.sh';

// Must strictly match BRIDGE_VERSION in bridge/src/server.mjs
export const BUNDLED_BRIDGE_API_VERSION: string = '1.3.3';

export const VPS_INSTALLER_ROUTE: string = 'vps-installer';
export const VPS_UPGRADE_DOMAIN_ROUTE: string = 'vps-upgrade-domain';

export interface ParsedHostPort {
  host: string;
  port: number;
}

export interface DnsCheckResult {
  resolved: boolean;
  ips: string[];
  matchesVpsIp: boolean;
  likelyCloudflare: boolean;
  summary: string;
}

export interface VpsInstallOutput {
  ok: boolean;
  url: string;
  token: string;
  domain: string;
  https: boolean;
  httpsVerified: boolean;
  otaCapable?: boolean;
  ip: string;
  port: number;
  version: string;
  error: string;
}

export function compareSemver(a: string, b: string): number {
  const parse = (raw: string): number[] | null => {
    const clean = (raw || '').trim().replace(/^v/i, '').split(/[-+]/)[0];
    if (!/^\d+(?:\.\d+){0,2}$/.test(clean)) return null;
    const parts = clean.split('.').map((n: string) => Number(n));
    while (parts.length < 3) parts.push(0);
    return parts;
  };
  const pa = parse(a);
  const pb = parse(b);
  if (!pa || !pb) return 0;
  for (let i = 0; i < 3; i++) {
    if (pa[i] !== pb[i]) return pa[i] < pb[i] ? -1 : 1;
  }
  return 0;
}

export function isBridgeApiUpgradeAvailable(
  remoteVersion: string,
  targetVersion: string = BUNDLED_BRIDGE_API_VERSION
): boolean {
  const cleanRemote = (remoteVersion || '').trim().replace(/^v/i, '');
  const cleanTarget = (targetVersion || '').trim().replace(/^v/i, '');
  if (!cleanRemote || !cleanTarget) return false;
  if (!/^\d+(?:\.\d+){0,2}/.test(cleanRemote) || !/^\d+(?:\.\d+){0,2}/.test(cleanTarget)) return false;
  return compareSemver(cleanRemote, cleanTarget) < 0;
}

export function hasSavedVpsSshCredentials(rawHost: string, username: string, password: string): boolean {
  const parsed = parseHostAndPort(rawHost);
  return parsed.host.length > 0 && (username || '').trim().length > 0 && (password || '').length > 0;
}

type JsonMap = Record<string, Object | null | undefined>;

const DOMAIN_RE: RegExp = /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$/;
const IPV4_RE: RegExp = /^(?:\d{1,3}\.){3}\d{1,3}$/;

export function parseHostAndPort(rawInput: string): ParsedHostPort {
  const trimmed = (rawInput || '').trim();
  if (!trimmed) return { host: '', port: 22 };
  const cleaned = trimmed.replace(/^https?:\/\//i, '').replace(/\/.*$/, '');
  const v6Match = /^\[([^\]]+)\](?::(\d{1,5}))?$/.exec(cleaned);
  if (v6Match) {
    const p = v6Match[2] ? Number(v6Match[2]) : 22;
    return { host: v6Match[1], port: p >= 1 && p <= 65535 ? p : 22 };
  }
  const colonCount = cleaned.split(':').length - 1;
  if (colonCount === 1) {
    const idx = cleaned.lastIndexOf(':');
    const hostPart = cleaned.slice(0, idx).trim();
    const portPart = Number(cleaned.slice(idx + 1).trim());
    if (hostPart && Number.isInteger(portPart) && portPart >= 1 && portPart <= 65535) {
      return { host: hostPart, port: portPart };
    }
  }
  return { host: cleaned, port: 22 };
}

export function normalizeDomainInput(raw: string): string {
  const clean = (raw || '')
    .trim()
    .toLowerCase()
    .replace(/^https?:\/\//, '')
    .replace(/\/.*$/, '')
    .replace(/:.*$/, '')
    .replace(/\.$/, '');
  if (!clean) return '';
  if (!DOMAIN_RE.test(clean) || IPV4_RE.test(clean)) return '';
  return clean;
}

export function extractHostFromBridgeUrl(rawUrl: string): string {
  const trimmed = (rawUrl || '').trim();
  if (!trimmed) return '';
  const withoutScheme = trimmed.replace(/^https?:\/\//i, '');
  const hostPort = withoutScheme.split('/')[0] || '';
  if (hostPort.startsWith('[')) {
    const end = hostPort.indexOf(']');
    return end > 1 ? hostPort.slice(1, end) : '';
  }
  return hostPort.split(':')[0].trim();
}

export function isIpOnlyBridgeUrl(rawUrl: string): boolean {
  const trimmed = (rawUrl || '').trim().toLowerCase();
  if (!trimmed) return false;
  if (trimmed.startsWith('https://')) return false;
  const host = extractHostFromBridgeUrl(trimmed);
  return IPV4_RE.test(host) || host.includes(':');
}

export function isLikelyCloudflareIp(ip: string): boolean {
  if (!IPV4_RE.test(ip)) return false;
  const parts = ip.split('.').map((n: string) => Number(n));
  if (parts.length !== 4) return false;
  const a = parts[0];
  const b = parts[1];
  if (a === 104 && b >= 16 && b <= 31) return true;
  if (a === 172 && b >= 64 && b <= 71) return true;
  if (a === 188 && b === 114) return true;
  if (a === 162 && (b === 158 || b === 159)) return true;
  if (a === 198 && b === 41) return true;
  if (a === 108 && b === 162) return true;
  if (a === 141 && b === 101) return true;
  if (a === 173 && b === 245) return true;
  if (a === 190 && b === 93) return true;
  if (a === 197 && b === 234) return true;
  if (a === 131 && b === 0) return true;
  return false;
}

export function buildStandaloneInstallCommand(domain: string, upgradeDomain: boolean): string {
  const cleanDomain = normalizeDomainInput(domain);
  if (cleanDomain && upgradeDomain) {
    return `curl -fsSL ${STANDALONE_INSTALL_SCRIPT_URL} | sudo bash -s -- --domain ${cleanDomain} --upgrade-domain`;
  }
  if (cleanDomain) {
    return `curl -fsSL ${STANDALONE_INSTALL_SCRIPT_URL} | sudo bash -s -- --domain ${cleanDomain}`;
  }
  return `curl -fsSL ${STANDALONE_INSTALL_SCRIPT_URL} | sudo bash`;
}

export function buildStandaloneUpgradeCommand(): string {
  return `curl -fsSL ${STANDALONE_INSTALL_SCRIPT_URL} | sudo bash -s -- --upgrade-service`;
}

export function buildRemoteDeployCommand(
  domain: string,
  upgradeDomain: boolean,
  bundlePath: string,
  upgradeService: boolean = false
): string {
  const cleanDomain = normalizeDomainInput(domain);
  const safeBundle = /^\/tmp\/[a-zA-Z0-9._-]+$/.test(bundlePath) ? bundlePath : '/tmp/qtube-bridge.tar.gz';
  const args: string[] = ['--non-interactive', '--bundle', safeBundle];
  if (upgradeService) {
    args.push('--upgrade-service');
  }
  if (cleanDomain) {
    args.push('--domain', cleanDomain);
  }
  if (upgradeDomain) {
    args.push('--upgrade-domain');
  }
  const argStr = args.join(' ');
  return `set -e; TMPD=$(mktemp -d); trap 'rm -rf "$TMPD" ${safeBundle}' EXIT; (tar -xzf ${safeBundle} -C "$TMPD" ./install.sh 2>/dev/null || tar -xzf ${safeBundle} -C "$TMPD" install.sh); chmod +x "$TMPD/install.sh"; if [ "$(id -u)" -eq 0 ]; then bash "$TMPD/install.sh" ${argStr}; else sudo bash "$TMPD/install.sh" ${argStr}; fi`;
}

export function summarizeSshError(execRes: SshExecResult, fallback: string): string {
  const base = (execRes.error || '').trim() || fallback;
  const rawLines = ((execRes.stderr || '') + '\n' + (execRes.stdout || ''))
    .split(/\r?\n/)
    .map((s: string) => s.trim())
    .filter((s: string) => s.length > 0 && !s.includes('Ignoring unknown extended header keyword'));
  let bestLine = '';
  for (let i = rawLines.length - 1; i >= 0; i--) {
    const line = rawLines[i];
    if (line.includes('[ERROR]')) {
      bestLine = line.replace(/^.*\[ERROR\]\s*/, '').trim();
      break;
    }
  }
  if (!bestLine && rawLines.length > 0) {
    bestLine = rawLines[rawLines.length - 1];
  }
  if (bestLine && !base.includes(bestLine) && !bestLine.startsWith('QTUBE_INSTALL_RESULT=')) {
    return `${base}：${bestLine.slice(0, 180)}`;
  }
  return base;
}

export function parseInstallerResultLine(stdout: string): VpsInstallOutput | null {
  if (!stdout) return null;
  const lines = stdout.split(/\r?\n/);
  for (let i = lines.length - 1; i >= 0; i--) {
    const line = lines[i].trim();
    const prefix = 'QTUBE_INSTALL_RESULT=';
    const idx = line.indexOf(prefix);
    if (idx < 0) continue;
    const jsonText = line.slice(idx + prefix.length).trim();
    try {
      const m = JSON.parse(jsonText) as JsonMap;
      if (!m || typeof m !== 'object') continue;
      return {
        ok: m['ok'] === true,
        url: typeof m['url'] === 'string' ? m['url'] : '',
        token: typeof m['token'] === 'string' ? m['token'] : '',
        domain: typeof m['domain'] === 'string' ? m['domain'] : '',
        https: m['https'] === true,
        httpsVerified: m['httpsVerified'] === true,
        otaCapable: m['otaCapable'] === true,
        ip: typeof m['ip'] === 'string' ? m['ip'] : '',
        port: typeof m['port'] === 'number' ? m['port'] : 8788,
        version: typeof m['version'] === 'string' ? m['version'] : '',
        error: typeof m['error'] === 'string' ? m['error'] : ''
      };
    } catch (_) {}
  }
  return null;
}

async function queryDohA(url: string): Promise<string[]> {
  const client = http.createHttp();
  try {
    const resp = await client.request(url, {
      method: http.RequestMethod.GET,
      header: { 'Accept': 'application/dns-json' },
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 6000,
      readTimeout: 6000
    });
    if (resp.responseCode !== 200 || typeof resp.result !== 'string') return [];
    const parsed = JSON.parse(resp.result) as JsonMap;
    const answers = parsed ? parsed['Answer'] : undefined;
    if (!Array.isArray(answers)) return [];
    const ips: string[] = [];
    for (let i = 0; i < answers.length; i++) {
      const rec = answers[i] as JsonMap;
      if (rec && Number(rec['type']) === 1 && typeof rec['data'] === 'string') {
        const ip = rec['data'].trim();
        if (IPV4_RE.test(ip) && !ips.includes(ip)) {
          ips.push(ip);
        }
      }
    }
    return ips;
  } catch (_) {
    return [];
  } finally {
    client.destroy();
  }
}

export async function verifyDomainDns(rawDomain: string, expectedVpsIp: string = ''): Promise<DnsCheckResult> {
  const domain = normalizeDomainInput(rawDomain);
  if (!domain) {
    return {
      resolved: false,
      ips: [],
      matchesVpsIp: false,
      likelyCloudflare: false,
      summary: '请输入有效的域名（例如 yt.example.com）'
    };
  }
  const cleanIp = (expectedVpsIp || '').trim();
  const q = encodeURIComponent(domain);
  let ips = await queryDohA(`https://dns.alidns.com/resolve?name=${q}&type=1`);
  if (ips.length === 0) {
    ips = await queryDohA(`https://cloudflare-dns.com/dns-query?name=${q}&type=A`);
  }
  if (ips.length === 0) {
    return {
      resolved: false,
      ips: [],
      matchesVpsIp: false,
      likelyCloudflare: false,
      summary: `暂未查到 ${domain} 的 A 记录（如刚添加请等待 30–60 秒后重试）`
    };
  }
  const matchesVpsIp = Boolean(cleanIp && ips.includes(cleanIp));
  const likelyCloudflare = ips.some((ip: string) => isLikelyCloudflareIp(ip));
  let summary = '';
  if (matchesVpsIp) {
    summary = `✓ DNS 已生效，${domain} 已直连解析到 ${cleanIp}`;
  } else if (likelyCloudflare) {
    summary = `✓ 检测到 Cloudflare 代理 IP（${ips.join(', ')}），可直接部署 HTTPS（兼容 CF 自动/灵活/完全模式，无需改严格模式）`;
  } else if (cleanIp) {
    summary = `已解析到 ${ips.join(', ')}（与当前 VPS IP ${cleanIp} 不同；若使用了 CDN/反代请确认源站已指向 ${cleanIp}）`;
  } else {
    summary = `✓ DNS 已解析到 ${ips.join(', ')}`;
  }
  return {
    resolved: true,
    ips,
    matchesVpsIp,
    likelyCloudflare,
    summary
  };
}

export async function testVpsSshConnection(
  rawHost: string,
  username: string,
  password: string
): Promise<SshTestResult> {
  const parsed = parseHostAndPort(rawHost);
  if (!parsed.host) {
    return { ok: false, banner: '', error: '请输入 VPS IP 地址' };
  }
  return await qtubeSsh.testConnection(
    parsed.host,
    parsed.port,
    (username || 'root').trim(),
    password || ''
  );
}

export async function deployBridgeViaSsh(
  context: common.UIAbilityContext,
  rawHost: string,
  username: string,
  password: string,
  rawDomain: string,
  upgradeDomain: boolean,
  onLog?: (line: string) => void
): Promise<VpsInstallOutput> {
  const parsed = parseHostAndPort(rawHost);
  if (!parsed.host) {
    return {
      ok: false, url: '', token: '', domain: '', https: false, httpsVerified: false, ip: '', port: 8788, version: '',
      error: '请输入有效的 VPS IP 地址'
    };
  }
  const cleanDomain = normalizeDomainInput(rawDomain);
  if (rawDomain.trim().length > 0 && !cleanDomain) {
    return {
      ok: false, url: '', token: '', domain: '', https: false, httpsVerified: false, ip: '', port: 8788, version: '',
      error: '域名格式无效，请填写如 yt.example.com 的域名'
    };
  }

  let bundleBytes: Uint8Array;
  try {
    bundleBytes = await context.resourceManager.getRawFileContent('qtube-bridge.tar.gz');
  } catch (_) {
    return {
      ok: false, url: '', token: '', domain: cleanDomain, https: false, httpsVerified: false, ip: '', port: 8788, version: '',
      error: '读取内置服务端源码包失败'
    };
  }

  const remoteBundle = '/tmp/qtube-bridge.tar.gz';
  const cmd = buildRemoteDeployCommand(cleanDomain, upgradeDomain, remoteBundle, false);
  const execRes: SshExecResult = await qtubeSsh.uploadAndExec(
    parsed.host,
    parsed.port,
    (username || 'root').trim(),
    password || '',
    remoteBundle,
    bundleBytes,
    cmd,
    onLog
  );

  const parsedOut = parseInstallerResultLine(execRes.stdout);
  if (parsedOut && parsedOut.ok && parsedOut.token) {
    const finalUrl = parsedOut.url && !parsedOut.url.includes('127.0.0.1')
      ? parsedOut.url
      : (cleanDomain ? `https://${cleanDomain}` : `http://${parsed.host}:${parsedOut.port || 8788}`);
    parsedOut.url = finalUrl;
    return parsedOut;
  }

  return {
    ok: false,
    url: '',
    token: '',
    domain: cleanDomain,
    https: Boolean(cleanDomain),
    httpsVerified: false,
    ip: parsed.host,
    port: 8788,
    version: '',
    error: summarizeSshError(execRes, '远程部署未返回有效结果，请展开日志查看详情')
  };
}

export async function upgradeBridgeServiceViaSsh(
  context: common.UIAbilityContext,
  rawHost: string,
  username: string,
  password: string,
  onLog?: (line: string) => void
): Promise<VpsInstallOutput> {
  const parsed = parseHostAndPort(rawHost);
  if (!parsed.host || !(username || '').trim() || !password) {
    return {
      ok: false, url: '', token: '', domain: '', https: false, httpsVerified: false, ip: parsed.host, port: 8788, version: '',
      error: '缺少完整的 VPS SSH 服务器信息（IP、用户名与密码）'
    };
  }

  let bundleBytes: Uint8Array;
  try {
    bundleBytes = await context.resourceManager.getRawFileContent('qtube-bridge.tar.gz');
  } catch (_) {
    return {
      ok: false, url: '', token: '', domain: '', https: false, httpsVerified: false, ip: parsed.host, port: 8788, version: '',
      error: '读取内置服务端源码包失败'
    };
  }

  const remoteBundle = '/tmp/qtube-bridge.tar.gz';
  const cmd = buildRemoteDeployCommand('', false, remoteBundle, true);
  const execRes: SshExecResult = await qtubeSsh.uploadAndExec(
    parsed.host,
    parsed.port,
    username.trim(),
    password,
    remoteBundle,
    bundleBytes,
    cmd,
    onLog
  );

  const parsedOut = parseInstallerResultLine(execRes.stdout);
  if (parsedOut && parsedOut.ok) {
    if (!parsedOut.version) parsedOut.version = BUNDLED_BRIDGE_API_VERSION;
    return parsedOut;
  }

  return {
    ok: false,
    url: '',
    token: '',
    domain: '',
    https: false,
    httpsVerified: false,
    ip: parsed.host,
    port: 8788,
    version: '',
    error: summarizeSshError(execRes, '自动升级 VPS API 未完成，请检查 SSH 凭据或稍后重试')
  };
}
