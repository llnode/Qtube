// @qseries/qclouddeploykit — First-Party qCloud VPS Deployment Orchestrator.
// Zero native shared libraries bundled: apps inject their SSH transport via IQCloudSshTransport.
// Enforces strict spec/target validation before any SSH exec/upload, hardens probe shell quoting,
// redacts secrets from UI deploy logs, and verifies remote versions on direct QID probes.

import { common } from '@kit.AbilityKit';
import { QHttpPool, redactSecretsInText } from '@qseries/qnetworkkit';
import {
  QidCloudServerCredentials,
  QidCloudServerSummary,
  QidCloudVault,
  QidDeployedAppInfo,
} from '@qseries/qaccountkit';
import { QCloudBridgeClient } from './QCloudBridgeClient';
import {
  buildSharedAppEndpoint,
  compareServerVersions,
  extractDeployFailureDetail,
  isServerUpgradeAvailable,
  mergeOwnerSubs,
  normalizeEndpointOrigin,
  parseInstallOutputJson,
  QCloudDeploySpecLike,
  QCloudSshTarget,
  shellSingleQuote,
  stripAnsiSequences,
  validateDeploySpec,
  validateDeployTarget,
  validateRemoteTarballPath,
} from './QCloudDeployPolicy';

export interface QCloudSshExecResult {
  ok: boolean;
  exitCode: number;
  stdout: string;
  stderr: string;
  error?: string;
  authMethods?: string;
  resolvedIp?: string;
  errorCode?: number;
}

export interface QCloudSshUploadResult {
  ok: boolean;
  bytesWritten?: number;
  error?: string;
}

export type QCloudSshConnection = QCloudSshTarget;

export interface QCloudSshTestResult {
  ok: boolean;
  banner?: string;
  error?: string;
  latencyMs?: number;
  authMethods?: string;
  resolvedIp?: string;
  errorCode?: number;
}

/**
 * Pluggable SSH transport interface so each first-party app injects its own native SSH binding
 * without bundling native binaries inside `@qseries/qclouddeploykit`.
 */
export interface IQCloudSshTransport {
  exec(
    target: QCloudSshTarget,
    cmd: string,
    timeoutMs?: number,
    onLog?: (line: string) => void
  ): Promise<QCloudSshExecResult>;
  uploadBytes(
    target: QCloudSshTarget,
    remotePath: string,
    bytes: Uint8Array,
    onLog?: (line: string) => void
  ): Promise<QCloudSshUploadResult>;
  /**
   * Optional single-session combined SFTP upload + remote exec fast path for native SSH bridges
   * (avoids authenticating twice on VPS targets).
   */
  uploadAndExec?(
    target: QCloudSshTarget,
    remotePath: string,
    bytes: Uint8Array,
    cmd: string,
    timeoutMs?: number,
    onLog?: (line: string) => void
  ): Promise<QCloudSshExecResult>;
  /**
   * Optional lightweight SSH handshake/authentication probe without running a remote shell command.
   */
  testConnection?(conn: QCloudSshConnection): Promise<QCloudSshTestResult>;
}

export interface QCloudAppDeploySpec extends QCloudDeploySpecLike {
  defaultPort?: number;
  probeCommand?: string;
  execTimeoutMs?: number;
  probeTimeoutMs?: number;
}

export interface QCloudProbeExistingOptions {
  /**
   * Optional phone-side external reachability probe for the parsed public endpoint after an SSH
   * probe finds a live local container on `127.0.0.1`. Returning `false` prevents returning an
   * unreachable endpoint so broken Caddy/TLS routes fall through to auto-heal deploy.
   */
  publicHealthChecker?: (endpoint: string) => Promise<boolean>;
}

export interface QCloudReuseOrDeployOptions extends QCloudProbeExistingOptions {
  forceRedeploy?: boolean;
  sharedGateway?: boolean;
  bearerToken?: string;
  issuer?: string;
  loadTarballBytes?: (rawfileName: string) => Promise<Uint8Array>;
  context?: common.Context;
  reportToVault?: boolean;
  tryDirectProbeFirst?: boolean;
  /**
   * Optional custom health checker for Vault-token zero-SSH Fast Path A.
   * When omitted, Fast Path A probes via `QCloudBridgeClient.checkHealth`.
   */
  healthChecker?: (endpoint: string, token: string) => Promise<boolean>;
}

export interface QCloudDirectProbeResult {
  ok: boolean;
  version: string;
}

export interface QCloudDeployOutcome {
  ok: boolean;
  endpoint: string;
  token: string;
  reusedExisting: boolean;
  directProbed: boolean;
  vaultReported: boolean;
  port: number;
  version: string;
  serverId: string;
  error: string;
}

function normalizePath(rawPath: string, fallback: string): string {
  const clean = (rawPath || '').trim() || fallback;
  return clean.startsWith('/') ? clean : `/${clean}`;
}

/**
 * Formats an SSH exec or connection-test error with optional `libssh2` diagnostic metadata
 * (e.g. `[libssh2=-18, IP=203.0.113.10, auth=publickey]`).
 */
export function formatSshDiagnosticError(
  result: QCloudSshExecResult | QCloudSshTestResult,
  fallback: string = 'SSH operation failed'
): string {
  const rawErr = (result.error || '').trim();
  let base = rawErr.length > 0 ? rawErr : fallback;
  const diagParts: string[] = [];
  const errorCode = typeof result.errorCode === 'number' && Number.isFinite(result.errorCode)
    ? Math.trunc(result.errorCode)
    : 0;
  const resolvedIp = (result.resolvedIp || '').trim();
  const authMethods = (result.authMethods || '').trim();
  if (errorCode !== 0 && !base.includes(String(errorCode))) {
    diagParts.push(`libssh2=${errorCode}`);
  }
  if (resolvedIp.length > 0 && !base.includes(resolvedIp)) {
    diagParts.push(`IP=${resolvedIp}`);
  }
  if (authMethods.length > 0 && !base.includes(authMethods)) {
    diagParts.push(`auth=${authMethods}`);
  }
  if (diagParts.length > 0) {
    base = `${base} [${diagParts.join(', ')}]`;
  }
  return base;
}

function findDeployedAppInfo(
  server: QidCloudServerSummary | undefined,
  appSlug: string
): QidDeployedAppInfo | undefined {
  if (!server || !server.deployedApps) {
    return undefined;
  }
  const rawSlug = (appSlug || '').trim();
  const lowerSlug = rawSlug.toLowerCase();
  if (rawSlug && server.deployedApps[rawSlug]) {
    return server.deployedApps[rawSlug];
  }
  if (lowerSlug && server.deployedApps[lowerSlug]) {
    return server.deployedApps[lowerSlug];
  }
  const keys = Object.keys(server.deployedApps);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    const info = server.deployedApps[k];
    if (!info) {
      continue;
    }
    const candidate = (info.appSlug || k).trim().toLowerCase();
    if (candidate === lowerSlug) {
      return info;
    }
  }
  return undefined;
}

function findVaultAppToken(
  appTokens: Record<string, string> | undefined,
  appSlug: string
): string {
  if (!appTokens) {
    return '';
  }
  const rawSlug = (appSlug || '').trim();
  const lowerSlug = rawSlug.toLowerCase();
  if (rawSlug && typeof appTokens[rawSlug] === 'string' && appTokens[rawSlug].trim().length > 0) {
    return appTokens[rawSlug].trim();
  }
  if (lowerSlug && typeof appTokens[lowerSlug] === 'string' && appTokens[lowerSlug].trim().length > 0) {
    return appTokens[lowerSlug].trim();
  }
  const keys = Object.keys(appTokens);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    if (k.trim().toLowerCase() === lowerSlug && typeof appTokens[k] === 'string') {
      const val = appTokens[k].trim();
      if (val.length > 0) {
        return val;
      }
    }
  }
  return '';
}

/**
 * Redacts `*_INSTALL_RESULT=...` and `QCLOUD_GATEWAY_RESULT=...` payloads, `--hub-secret` flags,
 * `BRIDGE_TOKEN=...`, bearer tokens, and JSON secrets so live bridge/OIDC credentials NEVER leak
 * into UI deploy logs.
 */
export function redactDeployLogLine(rawLine: string, extraMarkers?: string[]): string {
  const clean = stripAnsiSequences(rawLine || '');
  if (/[A-Z0-9_]+_INSTALL_RESULT=/.test(clean) || /\bQCLOUD_GATEWAY_RESULT=/.test(clean)) {
    return '[qcloud] Installer result received (credentials redacted)';
  }
  if (extraMarkers && extraMarkers.length > 0) {
    for (let i = 0; i < extraMarkers.length; i++) {
      const m = extraMarkers[i];
      if (m && clean.includes(m)) {
        return '[qcloud] Installer result received (credentials redacted)';
      }
    }
  }
  const masked = redactSecretsInText(clean)
    .replace(/\bBRIDGE_TOKEN\s*=\s*[^\s'"]+/gi, 'BRIDGE_TOKEN=[REDACTED]')
    .replace(/(--hub-secret(?:\s+|=))(?:'(?:[^']|'\\'')*'|"[^"]*"|\S+)/gi, '$1[REDACTED]');
  return masked;
}

function isInstallResultLogLine(rawLine: string, extraMarkers?: string[]): boolean {
  const clean = stripAnsiSequences(rawLine || '');
  if (/[A-Z0-9_]+_INSTALL_RESULT=/.test(clean) || /\bQCLOUD_GATEWAY_RESULT=/.test(clean)) {
    return true;
  }
  if (extraMarkers && extraMarkers.length > 0) {
    for (let i = 0; i < extraMarkers.length; i++) {
      const m = extraMarkers[i];
      if (m && clean.includes(m)) {
        return true;
      }
    }
  }
  return false;
}

function createRedactedLogHandler(
  onLog: (line: string) => void,
  extraMarkers?: string[],
  capturedResultLines?: string[]
): (line: string) => void {
  return (line: string): void => {
    if (capturedResultLines && line && isInstallResultLogLine(line, extraMarkers)) {
      const parts = line.split(/\r?\n/);
      for (let i = 0; i < parts.length; i++) {
        const sub = parts[i];
        if (sub && isInstallResultLogLine(sub, extraMarkers)) {
          capturedResultLines.push(sub);
          if (capturedResultLines.length > 16) {
            capturedResultLines.shift();
          }
        }
      }
    }
    const safeLine = redactDeployLogLine(line, extraMarkers);
    if (safeLine.length > 0) {
      onLog(safeLine);
    }
  };
}

/**
 * Builds a hardened POSIX shell probe command:
 * - Single-quotes `optDir`, `healthPath`, and `installResultMarker` (zero unescaped double-quote interpolation).
 * - Strictly validates `BP` is numeric digits before use.
 * - Escapes `\` and `"` in `PUB`, `TOK`, `VER` before emitting JSON via `printf`.
 */
export function buildDefaultProbeCommand(spec: QCloudAppDeploySpec): string {
  const marker = (spec.installResultMarker || 'QCLOUD_INSTALL_RESULT=').trim() || 'QCLOUD_INSTALL_RESULT=';
  const optDirArg = shellSingleQuote(spec.optDir.trim().replace(/\/+$/, ''));
  const healthPathArg = shellSingleQuote(normalizePath(spec.healthPath, '/health'));
  const markerArg = shellSingleQuote(marker);
  const defaultPort = spec.defaultPort && spec.defaultPort > 0 && spec.defaultPort <= 65535
    ? Math.floor(spec.defaultPort)
    : 8789;

  return (
    'SUDO=""; if [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then SUDO="sudo"; fi; ' +
    `ENVF=${optDirArg}/.env; ` +
    `HP=${healthPathArg}; ` +
    `MK=${markerArg}; ` +
    'if $SUDO test -f "$ENVF"; then ' +
    'BP=$($SUDO grep "^BRIDGE_PORT=" "$ENVF" | head -n 1 | cut -d= -f2- | tr -d "\\r\\n"); ' +
    `case "$BP" in ''|*[!0-9]*) BP=${defaultPort};; esac; ` +
    'HJ=$(curl -fsS "http://127.0.0.1:${BP}${HP}" 2>/dev/null || true); ' +
    'if [ -n "$HJ" ]; then ' +
    'TOK=$($SUDO grep "^BRIDGE_TOKEN=" "$ENVF" | head -n 1 | cut -d= -f2- | tr -d "\\r\\n" | sed \'s/\\\\/\\\\\\\\/g; s/"/\\\\"/g\'); ' +
    'PUB=$($SUDO grep "^PUBLIC_BASE_URL=" "$ENVF" | head -n 1 | cut -d= -f2- | tr -d "\\r\\n" | sed \'s/\\\\/\\\\\\\\/g; s/"/\\\\"/g\'); ' +
    'VER=$(printf "%s" "$HJ" | sed -n \'s/.*"version"[[:space:]]*:[[:space:]]*"\\([^"]*\\)".*/\\1/p\' | head -n 1 | tr -d "\\r\\n" | sed \'s/\\\\/\\\\\\\\/g; s/"/\\\\"/g\'); ' +
    'printf \'%s{"ok":true,"endpoint":"%s","token":"%s","port":%s,"version":"%s"}\\n\' "$MK" "$PUB" "$TOK" "$BP" "$VER"; ' +
    'else echo "QCLOUD_NOT_INSTALLED"; fi; ' +
    'else echo "QCLOUD_NOT_INSTALLED"; fi'
  );
}

function buildEffectiveInstallCommand(
  spec: QCloudAppDeploySpec,
  remoteTarballPath: string,
  domain: string,
  ownerSub: string,
  sharedGateway: boolean
): string {
  const tpl = (spec.installCommand || '').trim();
  const hasPlaceholders =
    tpl.includes('{{BUNDLE}}') ||
    tpl.includes('{{DOMAIN}}') ||
    tpl.includes('{{OWNER_SUB}}') ||
    tpl.includes('{{OPT_DIR}}') ||
    tpl.includes('{{PATH_PREFIX}}') ||
    tpl.includes('{{APP_SLUG}}') ||
    tpl.includes('{{SHARED_GATEWAY}}');

  if (hasPlaceholders) {
    return tpl
      .split('{{BUNDLE}}').join(shellSingleQuote(remoteTarballPath))
      .split('{{DOMAIN}}').join(shellSingleQuote(domain))
      .split('{{OWNER_SUB}}').join(shellSingleQuote(ownerSub))
      .split('{{OPT_DIR}}').join(shellSingleQuote(spec.optDir))
      .split('{{PATH_PREFIX}}').join(shellSingleQuote(spec.pathPrefix))
      .split('{{APP_SLUG}}').join(shellSingleQuote(spec.appSlug))
      .split('{{SHARED_GATEWAY}}').join(sharedGateway ? '1' : '0');
  }

  const envParts: string[] = [
    `QCLOUD_BUNDLE=${shellSingleQuote(remoteTarballPath)}`,
    `QCLOUD_APP_SLUG=${shellSingleQuote(spec.appSlug)}`,
    `QCLOUD_PATH_PREFIX=${shellSingleQuote(spec.pathPrefix)}`,
    `QCLOUD_OPT_DIR=${shellSingleQuote(spec.optDir)}`,
    `QCLOUD_SHARED_GATEWAY=${sharedGateway ? '1' : '0'}`,
  ];
  if (domain) {
    envParts.push(`QCLOUD_DOMAIN=${shellSingleQuote(domain)}`);
  }
  if (ownerSub) {
    envParts.push(`QCLOUD_OWNER_SUB=${shellSingleQuote(ownerSub)}`);
  }
  return `${envParts.join(' ')} ${tpl}`;
}

async function resolveTarballBytes(
  spec: QCloudAppDeploySpec,
  options?: QCloudReuseOrDeployOptions
): Promise<Uint8Array> {
  if (options && options.loadTarballBytes) {
    return await options.loadTarballBytes(spec.tarballRawfile);
  }
  if (options && options.context) {
    return await options.context.resourceManager.getRawFileContent(spec.tarballRawfile);
  }
  throw new Error(`No tarball loader or HarmonyOS context provided for ${spec.tarballRawfile}`);
}

/**
 * Zero-SSH fast path returning reachability and any remote version reported in JSON response body.
 */
export async function probeDirectWithQidTokenDetailed(
  endpointUrl: string,
  qidBearer: string,
  healthPath: string = '/api/v1/auth/me',
  timeoutMs: number = 5000
): Promise<QCloudDirectProbeResult> {
  const origin = normalizeEndpointOrigin(endpointUrl);
  const token = (qidBearer || '').trim();
  if (!origin || !token) {
    return { ok: false, version: '' };
  }
  const path = normalizePath(healthPath, '/api/v1/auth/me');
  const safeTimeout = Math.max(1000, Math.floor(timeoutMs));
  try {
    const resp = await QHttpPool.requestText(`${origin}${path}`, {
      pool: 'qcloud_deploy',
      method: 'GET',
      headers: {
        'Authorization': `Bearer ${token}`,
        'Accept': 'application/json',
      },
      connectTimeoutMs: safeTimeout,
      readTimeoutMs: safeTimeout,
    });
    if (resp.status < 200 || resp.status >= 300) {
      return { ok: false, version: '' };
    }
    let version = '';
    try {
      const parsed = JSON.parse(resp.body || '{}') as Record<string, Object | undefined>;
      const rawVer = parsed['version'] ?? parsed['server_version'] ?? parsed['app_version'];
      if (typeof rawVer === 'string') {
        version = rawVer.trim();
      }
    } catch (_) {}
    return { ok: true, version: version };
  } catch (_) {
    return { ok: false, version: '' };
  }
}

/**
 * Zero-SSH fast path: directly probes a candidate qCloud endpoint using the user's QID Bearer token
 * via `QHttpPool` (`@qseries/qnetworkkit`).
 */
export async function probeDirectWithQidToken(
  endpointUrl: string,
  qidBearer: string,
  healthPath: string = '/api/v1/auth/me',
  timeoutMs: number = 5000
): Promise<boolean> {
  const res = await probeDirectWithQidTokenDetailed(endpointUrl, qidBearer, healthPath, timeoutMs);
  return res.ok;
}

async function probeOrDeploySanitizedTarget(
  spec: QCloudAppDeploySpec,
  transport: IQCloudSshTransport,
  target: QCloudSshTarget,
  ownerSub: string,
  serverId: string,
  onLog: (line: string) => void,
  options?: QCloudReuseOrDeployOptions
): Promise<QCloudDeployOutcome> {
  const specCheck = validateDeploySpec(spec);
  if (!specCheck.ok) {
    return {
      ok: false,
      endpoint: '',
      token: '',
      reusedExisting: false,
      directProbed: false,
      vaultReported: false,
      port: 0,
      version: '',
      serverId: serverId,
      error: specCheck.error,
    };
  }

  const cleanSlugFile = spec.appSlug.trim().toLowerCase().replace(/[^a-z0-9._-]+/g, '-') || 'qcloud';
  const remoteTarballPath = (spec.remoteTarballPath || `/tmp/${cleanSlugFile}-bundle.tar.gz`).trim();
  if (!validateRemoteTarballPath(remoteTarballPath)) {
    return {
      ok: false,
      endpoint: '',
      token: '',
      reusedExisting: false,
      directProbed: false,
      vaultReported: false,
      port: 0,
      version: '',
      serverId: serverId,
      error: 'Invalid remoteTarballPath (must be under /tmp/)',
    };
  }

  const forceRedeploy = options?.forceRedeploy === true;
  const sharedGateway = options?.sharedGateway !== false;
  const defaultPort = spec.defaultPort && spec.defaultPort > 0 ? spec.defaultPort : 0;
  const markers: string[] = [];
  if (spec.installResultMarker && spec.installResultMarker.trim().length > 0) {
    markers.push(spec.installResultMarker.trim());
  }
  markers.push(`${spec.appSlug.trim().toUpperCase().replace(/[^A-Z0-9]+/g, '_')}_INSTALL_RESULT=`);
  markers.push('QCLOUD_INSTALL_RESULT=');

  const safeOnLog = createRedactedLogHandler(onLog, markers);

  // 1) Probe existing installation unless forceRedeploy
  if (!forceRedeploy) {
    onLog(`[STEP] Probing existing ${spec.appSlug} service on ${target.domain || target.host}...`);
    const probeCmd = spec.probeCommand && spec.probeCommand.trim().length > 0
      ? spec.probeCommand
      : buildDefaultProbeCommand(spec);
    const probeCapturedLines: string[] = [];
    const probeSafeOnLog = createRedactedLogHandler(onLog, markers, probeCapturedLines);
    const probeRes = await transport.exec(
      target,
      probeCmd,
      spec.probeTimeoutMs ?? 20000,
      probeSafeOnLog
    );
    const parsedProbe =
      parseInstallOutputJson(
        probeRes.stdout,
        markers,
        target.domain || '',
        target.host,
        defaultPort,
        spec.pathPrefix
      ) ||
      parseInstallOutputJson(
        probeCapturedLines.join('\n'),
        markers,
        target.domain || '',
        target.host,
        defaultPort,
        spec.pathPrefix
      );
    if (parsedProbe && parsedProbe.ok && parsedProbe.endpoint) {
      const remoteVer = (parsedProbe.version || '').trim();
      const targetVer = (spec.bundledVersion || '').trim();
      const isUpToDate = !targetVer || (remoteVer.length > 0 && compareServerVersions(remoteVer, targetVer) >= 0);
      if (isUpToDate) {
        let publicReachable = true;
        if (options && options.publicHealthChecker) {
          try {
            publicReachable = await options.publicHealthChecker(parsedProbe.endpoint);
          } catch (_) {
            publicReachable = false;
          }
        }
        if (publicReachable) {
          onLog(`[STEP] Reusing live ${spec.appSlug} ${remoteVer ? `v${remoteVer}` : ''} at ${parsedProbe.endpoint}`);
          return {
            ok: true,
            endpoint: parsedProbe.endpoint,
            token: parsedProbe.token,
            reusedExisting: true,
            directProbed: false,
            vaultReported: false,
            port: parsedProbe.port || defaultPort,
            version: remoteVer || targetVer,
            serverId: serverId,
            error: '',
          };
        }
        onLog(
          `[STEP] Local ${spec.appSlug} instance responded on 127.0.0.1, but public endpoint ${parsedProbe.endpoint} is unreachable; falling through to full deploy to auto-heal gateway/TLS route...`
        );
      } else {
        onLog(`[STEP] Upgrade available (${remoteVer || 'legacy'} -> v${targetVer}); proceeding to deploy...`);
      }
    } else if (
      !probeRes.ok &&
      probeRes.exitCode < 0 &&
      (Boolean(probeRes.error) || (typeof probeRes.errorCode === 'number' && probeRes.errorCode !== 0))
    ) {
      return {
        ok: false,
        endpoint: '',
        token: '',
        reusedExisting: false,
        directProbed: false,
        vaultReported: false,
        port: 0,
        version: '',
        serverId: serverId,
        error: formatSshDiagnosticError(probeRes, 'SSH probe failed'),
      };
    }
  }

  // 2) Load tarball bytes
  onLog(`[STEP] Loading deployment package ${spec.tarballRawfile} (v${spec.bundledVersion})...`);
  let tarballBytes: Uint8Array;
  try {
    tarballBytes = await resolveTarballBytes(spec, options);
  } catch (err) {
    return {
      ok: false,
      endpoint: '',
      token: '',
      reusedExisting: false,
      directProbed: false,
      vaultReported: false,
      port: 0,
      version: '',
      serverId: serverId,
      error: err instanceof Error ? err.message : String(err),
    };
  }
  if (!tarballBytes || tarballBytes.byteLength === 0) {
    return {
      ok: false,
      endpoint: '',
      token: '',
      reusedExisting: false,
      directProbed: false,
      vaultReported: false,
      port: 0,
      version: '',
      serverId: serverId,
      error: `Deployment package ${spec.tarballRawfile} is empty`,
    };
  }

  // 3 & 4) Upload tarball and execute remote installer (prefer single-session uploadAndExec when available)
  const installCmd = buildEffectiveInstallCommand(
    spec,
    remoteTarballPath,
    target.domain || '',
    ownerSub,
    sharedGateway
  );
  const installCapturedLines: string[] = [];
  const installSafeOnLog = createRedactedLogHandler(onLog, markers, installCapturedLines);
  let execRes: QCloudSshExecResult;
  if (transport.uploadAndExec) {
    onLog(`[STEP] Uploading ${tarballBytes.byteLength} bytes and running installer on ${target.domain || target.host}...`);
    execRes = await transport.uploadAndExec(
      target,
      remoteTarballPath,
      tarballBytes,
      installCmd,
      spec.execTimeoutMs ?? 300000,
      installSafeOnLog
    );
  } else {
    onLog(`[STEP] Uploading ${tarballBytes.byteLength} bytes to ${remoteTarballPath}...`);
    const uploadRes = await transport.uploadBytes(target, remoteTarballPath, tarballBytes, safeOnLog);
    if (!uploadRes.ok) {
      return {
        ok: false,
        endpoint: '',
        token: '',
        reusedExisting: false,
        directProbed: false,
        vaultReported: false,
        port: 0,
        version: '',
        serverId: serverId,
        error: uploadRes.error || `Failed to upload ${spec.tarballRawfile} to ${remoteTarballPath}`,
      };
    }

    onLog(`[STEP] Running installer on ${target.domain || target.host}...`);
    execRes = await transport.exec(
      target,
      installCmd,
      spec.execTimeoutMs ?? 300000,
      installSafeOnLog
    );
  }

  // 5) Parse JSON install result from noisy SSH stdout (falling back to raw streamed lines captured before redaction)
  const parsedInstall =
    parseInstallOutputJson(
      execRes.stdout,
      markers,
      target.domain || '',
      target.host,
      defaultPort,
      spec.pathPrefix
    ) ||
    parseInstallOutputJson(
      installCapturedLines.join('\n'),
      markers,
      target.domain || '',
      target.host,
      defaultPort,
      spec.pathPrefix
    );
  if (!parsedInstall || !parsedInstall.ok || !parsedInstall.endpoint) {
    const detail = parsedInstall && parsedInstall.error
      ? parsedInstall.error
      : extractDeployFailureDetail(execRes.stderr, execRes.stdout);
    const baseErr = formatSshDiagnosticError(execRes, 'Remote installer did not return a valid result');
    return {
      ok: false,
      endpoint: '',
      token: '',
      reusedExisting: false,
      directProbed: false,
      vaultReported: false,
      port: 0,
      version: '',
      serverId: serverId,
      error: detail && !baseErr.includes(detail) ? `${baseErr}: ${detail}` : baseErr,
    };
  }

  return {
    ok: true,
    endpoint: parsedInstall.endpoint,
    token: parsedInstall.token,
    reusedExisting: false,
    directProbed: false,
    vaultReported: false,
    port: parsedInstall.port || defaultPort,
    version: parsedInstall.version || spec.bundledVersion,
    serverId: serverId,
    error: '',
  };
}

/**
 * Full QID Cloud Vault reuse-or-deploy workflow.
 */
export async function reuseOrDeployVaultServer(
  spec: QCloudAppDeploySpec,
  transport: IQCloudSshTransport,
  serverId: string,
  serverDomain: string,
  ownerSubs: string[],
  onLog: (line: string) => void,
  options?: QCloudReuseOrDeployOptions
): Promise<QCloudDeployOutcome> {
  const specCheck = validateDeploySpec(spec);
  if (!specCheck.ok) {
    return {
      ok: false,
      endpoint: '',
      token: '',
      reusedExisting: false,
      directProbed: false,
      vaultReported: false,
      port: 0,
      version: '',
      serverId: (serverId || '').trim(),
      error: specCheck.error,
    };
  }

  const cleanServerId = (serverId || '').trim();
  if (!cleanServerId) {
    return {
      ok: false,
      endpoint: '',
      token: '',
      reusedExisting: false,
      directProbed: false,
      vaultReported: false,
      port: 0,
      version: '',
      serverId: '',
      error: 'Vault serverId is required',
    };
  }

  if (options && options.issuer && options.issuer.trim().length > 0) {
    QidCloudVault.setIssuer(options.issuer.trim());
  }

  // Optional zero-SSH fast path when caller requests direct probe before SSH decryption.
  // Never silently skips upgrades when direct probe reports an older version!
  if (
    options?.tryDirectProbeFirst === true &&
    options.forceRedeploy !== true &&
    serverDomain &&
    options.bearerToken
  ) {
    const candidateEndpoint = buildSharedAppEndpoint(serverDomain, spec.pathPrefix);
    if (candidateEndpoint) {
      const directProbe = await probeDirectWithQidTokenDetailed(
        candidateEndpoint,
        options.bearerToken,
        spec.healthPath
      );
      if (directProbe.ok) {
        if (
          spec.bundledVersion &&
          directProbe.version &&
          isServerUpgradeAvailable(directProbe.version, spec.bundledVersion)
        ) {
          onLog(
            `[STEP] Direct probe detected older version v${directProbe.version} (< v${spec.bundledVersion}); falling through to SSH upgrade...`
          );
        } else {
          onLog(`[STEP] Direct QID probe verified live ${spec.appSlug} at ${candidateEndpoint} (zero SSH)`);
          return {
            ok: true,
            endpoint: candidateEndpoint,
            token: '',
            reusedExisting: true,
            directProbed: true,
            vaultReported: false,
            port: spec.defaultPort ?? 0,
            version: directProbe.version,
            serverId: cleanServerId,
            error: '',
          };
        }
      }
    }
  }

  onLog('[STEP] Decrypting server credentials from QID Cloud Vault...');
  let creds: QidCloudServerCredentials;
  try {
    creds = await QidCloudVault.decryptServer(cleanServerId, options?.bearerToken);
  } catch (err) {
    return {
      ok: false,
      endpoint: '',
      token: '',
      reusedExisting: false,
      directProbed: false,
      vaultReported: false,
      port: 0,
      version: '',
      serverId: cleanServerId,
      error: err instanceof Error ? err.message : String(err),
    };
  }

  const effectiveDomain = (serverDomain || (creds.server ? creds.server.domain : '') || '').trim();
  const appInfo = findDeployedAppInfo(creds.server, spec.appSlug);
  const vaultToken = findVaultAppToken(creds.appTokens, spec.appSlug);
  const rawVaultEndpoint = (appInfo && appInfo.endpointUrl)
    ? appInfo.endpointUrl
    : (effectiveDomain ? QidCloudVault.buildSharedAppUrl(effectiveDomain, spec.appSlug) : '');
  const vaultEndpoint = normalizeEndpointOrigin(rawVaultEndpoint);

  // Vault-token zero-SSH Fast Path A: when decrypted Vault credentials already hold a valid
  // bridge token (>= 16 chars) for `spec.appSlug` and the Vault endpoint passes health checks,
  // return immediately with zero SSH traffic.
  if (options?.forceRedeploy !== true && vaultEndpoint && vaultToken.length >= 16) {
    onLog(`[STEP] Verifying QID Vault endpoint ${vaultEndpoint} with saved app token (zero SSH)...`);
    let vaultHealthy = false;
    let liveVersion = '';
    if (options && options.healthChecker) {
      try {
        vaultHealthy = await options.healthChecker(vaultEndpoint, vaultToken);
      } catch (_) {
        vaultHealthy = false;
      }
    } else {
      try {
        const bridgeClient = new QCloudBridgeClient({
          baseUrl: vaultEndpoint,
          bridgeToken: vaultToken,
          qidBearerProvider: options && options.bearerToken
            ? (): string | null => (options.bearerToken ? options.bearerToken : null)
            : undefined,
          poolName: 'qcloud_deploy',
        });
        const health = await bridgeClient.checkHealth(normalizePath(spec.healthPath, '/health'), {
          connectTimeoutMs: 6000,
          readTimeoutMs: 6000,
        });
        vaultHealthy = health.ok;
        liveVersion = health.version;
      } catch (_) {
        vaultHealthy = false;
      }
    }
    if (vaultHealthy) {
      if (
        spec.bundledVersion &&
        liveVersion &&
        isServerUpgradeAvailable(liveVersion, spec.bundledVersion)
      ) {
        onLog(
          `[STEP] Vault endpoint reported older version v${liveVersion} (< v${spec.bundledVersion}); falling through to SSH upgrade...`
        );
      } else {
        const resolvedVersion = liveVersion || (appInfo && appInfo.version ? appInfo.version.trim() : '');
        onLog(`[STEP] Reusing live QID Vault ${spec.appSlug} at ${vaultEndpoint} (zero SSH)`);
        return {
          ok: true,
          endpoint: vaultEndpoint,
          token: vaultToken,
          reusedExisting: true,
          directProbed: true,
          vaultReported: false,
          port: appInfo && appInfo.port > 0 ? appInfo.port : (spec.defaultPort ?? 0),
          version: resolvedVersion,
          serverId: cleanServerId,
          error: '',
        };
      }
    } else {
      onLog(`[STEP] Vault endpoint ${vaultEndpoint} did not pass health check; falling through to SSH probe/deploy...`);
    }
  }

  const rawTarget: QCloudSshTarget = {
    host: creds.sshHost,
    port: creds.sshPort > 0 ? creds.sshPort : 22,
    username: creds.sshUsername || 'root',
    password: creds.sshPassword,
    privateKey: creds.sshPrivateKey,
    domain: effectiveDomain,
  };
  const validated = validateDeployTarget(rawTarget);
  if (!validated.ok) {
    return {
      ok: false,
      endpoint: '',
      token: '',
      reusedExisting: false,
      directProbed: false,
      vaultReported: false,
      port: 0,
      version: '',
      serverId: cleanServerId,
      error: validated.error,
    };
  }

  const safeTarget: QCloudSshTarget = {
    host: validated.host,
    port: validated.port,
    username: validated.username,
    password: creds.sshPassword,
    privateKey: creds.sshPrivateKey,
    domain: validated.domain,
  };

  const subsToMerge: string[] = [];
  if (Array.isArray(ownerSubs)) {
    for (let i = 0; i < ownerSubs.length; i++) {
      subsToMerge.push(ownerSubs[i]);
    }
  }
  if (creds.hubOidc && creds.hubOidc.ownerSub) {
    subsToMerge.push(creds.hubOidc.ownerSub);
  }
  const mergedSubs = mergeOwnerSubs(subsToMerge);

  const outcome = await probeOrDeploySanitizedTarget(
    spec,
    transport,
    safeTarget,
    mergedSubs,
    cleanServerId,
    onLog,
    options
  );

  if (outcome.ok && options?.reportToVault !== false) {
    try {
      await QidCloudVault.reportDeployedApp(
        cleanServerId,
        spec.appSlug,
        {
          pathPrefix: normalizePath(spec.pathPrefix, `/${spec.appSlug}`),
          endpointUrl: outcome.endpoint,
          version: outcome.version || spec.bundledVersion,
          port: outcome.port > 0 ? outcome.port : undefined,
          status: 'running',
          bridgeToken: outcome.token || undefined,
        },
        options?.bearerToken
      );
      outcome.vaultReported = true;
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      onLog(`[WARN] Deployed successfully, but QID Vault metadata report failed: ${msg}`);
    }
  }
  return outcome;
}

/**
 * Direct SSH deployment to a user-owned VPS without QID Cloud Vault lookup or reporting.
 */
export async function deployDirectSsh(
  spec: QCloudAppDeploySpec,
  transport: IQCloudSshTransport,
  target: QCloudSshTarget,
  ownerSubs: string[],
  onLog: (line: string) => void,
  options?: QCloudReuseOrDeployOptions
): Promise<QCloudDeployOutcome> {
  const specCheck = validateDeploySpec(spec);
  if (!specCheck.ok) {
    return {
      ok: false,
      endpoint: '',
      token: '',
      reusedExisting: false,
      directProbed: false,
      vaultReported: false,
      port: 0,
      version: '',
      serverId: '',
      error: specCheck.error,
    };
  }
  const validated = validateDeployTarget(target);
  if (!validated.ok) {
    return {
      ok: false,
      endpoint: '',
      token: '',
      reusedExisting: false,
      directProbed: false,
      vaultReported: false,
      port: 0,
      version: '',
      serverId: '',
      error: validated.error,
    };
  }
  if (!target.password && !target.privateKey) {
    return {
      ok: false,
      endpoint: '',
      token: '',
      reusedExisting: false,
      directProbed: false,
      vaultReported: false,
      port: 0,
      version: '',
      serverId: '',
      error: 'SSH password or privateKey is required',
    };
  }
  const safeTarget: QCloudSshTarget = {
    host: validated.host,
    port: validated.port,
    username: validated.username,
    password: target.password,
    privateKey: target.privateKey,
    domain: validated.domain,
  };
  const directOptions: QCloudReuseOrDeployOptions = {
    forceRedeploy: options?.forceRedeploy,
    sharedGateway: options?.sharedGateway === true,
    loadTarballBytes: options?.loadTarballBytes,
    context: options?.context,
    reportToVault: false,
    publicHealthChecker: options?.publicHealthChecker,
  };
  return await probeOrDeploySanitizedTarget(
    spec,
    transport,
    safeTarget,
    mergeOwnerSubs(ownerSubs),
    '',
    onLog,
    directOptions
  );
}

/**
 * Zero-upload SSH probe on a target VPS to detect an already-running qCloud service without
 * uploading or rebuilding Docker.
 */
export async function probeExistingOnTarget(
  spec: QCloudAppDeploySpec,
  transport: IQCloudSshTransport,
  target: QCloudSshTarget,
  onLog: (line: string) => void,
  options?: QCloudProbeExistingOptions
): Promise<QCloudDeployOutcome | null> {
  const specCheck = validateDeploySpec(spec);
  if (!specCheck.ok) {
    return null;
  }
  const validated = validateDeployTarget(target);
  if (!validated.ok) {
    return null;
  }
  const safeTarget: QCloudSshTarget = {
    host: validated.host,
    port: validated.port,
    username: validated.username,
    password: target.password,
    privateKey: target.privateKey,
    domain: validated.domain,
  };
  const markers: string[] = [];
  if (spec.installResultMarker && spec.installResultMarker.trim().length > 0) {
    markers.push(spec.installResultMarker.trim());
  }
  markers.push(`${spec.appSlug.trim().toUpperCase().replace(/[^A-Z0-9]+/g, '_')}_INSTALL_RESULT=`);
  markers.push('QCLOUD_INSTALL_RESULT=');
  const capturedResultLines: string[] = [];
  const safeOnLog = createRedactedLogHandler(onLog, markers, capturedResultLines);
  const probeCmd = spec.probeCommand && spec.probeCommand.trim().length > 0
    ? spec.probeCommand
    : buildDefaultProbeCommand(spec);
  const probeRes = await transport.exec(
    safeTarget,
    probeCmd,
    spec.probeTimeoutMs ?? 20000,
    safeOnLog
  );
  if (!probeRes.ok) {
    return null;
  }
  const defaultPort = spec.defaultPort && spec.defaultPort > 0 ? spec.defaultPort : 0;
  const parsed =
    parseInstallOutputJson(
      probeRes.stdout,
      markers,
      safeTarget.domain || '',
      safeTarget.host,
      defaultPort,
      spec.pathPrefix
    ) ||
    parseInstallOutputJson(
      capturedResultLines.join('\n'),
      markers,
      safeTarget.domain || '',
      safeTarget.host,
      defaultPort,
      spec.pathPrefix
    );
  if (!parsed || !parsed.ok || !parsed.endpoint) {
    return null;
  }
  if (options && options.publicHealthChecker) {
    let publicReachable = false;
    try {
      publicReachable = await options.publicHealthChecker(parsed.endpoint);
    } catch (_) {
      publicReachable = false;
    }
    if (!publicReachable) {
      onLog(
        `[STEP] Local ${spec.appSlug} instance responded on 127.0.0.1, but public endpoint ${parsed.endpoint} is unreachable; skipping reuse so gateway/TLS route can auto-heal...`
      );
      return null;
    }
  }
  return {
    ok: true,
    endpoint: parsed.endpoint,
    token: parsed.token,
    reusedExisting: true,
    directProbed: false,
    vaultReported: false,
    port: parsed.port || defaultPort,
    version: parsed.version || '',
    serverId: '',
    error: '',
  };
}

/**
 * Static facade grouping qCloud deployment orchestration helpers.
 */
export class QCloudDeployOrchestrator {
  static formatSshDiagnosticError(
    result: QCloudSshExecResult | QCloudSshTestResult,
    fallback: string = 'SSH operation failed'
  ): string {
    return formatSshDiagnosticError(result, fallback);
  }

  static async probeExistingOnTarget(
    spec: QCloudAppDeploySpec,
    transport: IQCloudSshTransport,
    target: QCloudSshTarget,
    onLog: (line: string) => void,
    options?: QCloudProbeExistingOptions
  ): Promise<QCloudDeployOutcome | null> {
    return await probeExistingOnTarget(spec, transport, target, onLog, options);
  }
  static async probeDirectWithQidToken(
    endpointUrl: string,
    qidBearer: string,
    healthPath: string = '/api/v1/auth/me',
    timeoutMs: number = 5000
  ): Promise<boolean> {
    return await probeDirectWithQidToken(endpointUrl, qidBearer, healthPath, timeoutMs);
  }

  static async probeDirectWithQidTokenDetailed(
    endpointUrl: string,
    qidBearer: string,
    healthPath: string = '/api/v1/auth/me',
    timeoutMs: number = 5000
  ): Promise<QCloudDirectProbeResult> {
    return await probeDirectWithQidTokenDetailed(endpointUrl, qidBearer, healthPath, timeoutMs);
  }

  static async reuseOrDeployVaultServer(
    spec: QCloudAppDeploySpec,
    transport: IQCloudSshTransport,
    serverId: string,
    serverDomain: string,
    ownerSubs: string[],
    onLog: (line: string) => void,
    options?: QCloudReuseOrDeployOptions
  ): Promise<QCloudDeployOutcome> {
    return await reuseOrDeployVaultServer(spec, transport, serverId, serverDomain, ownerSubs, onLog, options);
  }

  static async deployDirectSsh(
    spec: QCloudAppDeploySpec,
    transport: IQCloudSshTransport,
    target: QCloudSshTarget,
    ownerSubs: string[],
    onLog: (line: string) => void,
    options?: QCloudReuseOrDeployOptions
  ): Promise<QCloudDeployOutcome> {
    return await deployDirectSsh(spec, transport, target, ownerSubs, onLog, options);
  }
}
