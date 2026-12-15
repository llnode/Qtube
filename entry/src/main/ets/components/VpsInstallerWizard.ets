import { common, Want } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import {
  BRIDGE_OTA_CAPABLE_KEY,
  BRIDGE_SSH_HOST_KEY,
  BRIDGE_SSH_PASSWORD_KEY,
  BRIDGE_SSH_SAVE_CREDS_KEY,
  BRIDGE_SSH_USER_KEY,
  BRIDGE_URL_KEY,
  BridgePreferences,
  normalizeBridgeUrl,
  readBridgeConfigFromStorage
} from '../player/BridgePreferences';
import { RemoteBridgeClient } from '../player/RemoteBridgeClient';
import {
  buildHubUrlFromBridgeUrl,
  buildStandaloneInstallCommand,
  BUNDLED_BRIDGE_API_VERSION,
  deployBridgeViaSsh,
  DnsCheckResult,
  extractHostFromBridgeUrl,
  formatSshHostWithPort,
  normalizeDomainInput,
  parseHostAndPort,
  QTUBE_APP_SLUG,
  QTUBE_DEFAULT_PORT,
  QTUBE_PATH_PREFIX,
  SharedGatewayDeployOptions,
  testVpsSshConnection,
  verifyDomainDns,
  VpsInstallOutput
} from '../player/VpsDeployService';
import {
  QidCloudHubOidc,
  QidCloudServerSummary,
  QidCloudVault,
  QidDeployedAppInfo
} from '../qid/QidCloudVault';
import { QID_ISSUER, QID_SIGNED_IN_KEY, QtubeQidService } from '../qid/QtubeQidService';

const INK = $r('app.color.page_text');
const MUTED = $r('app.color.page_secondary');
const CARD = $r('app.color.settings_group_surface');
const CARD_EDGE = $r('app.color.settings_group_edge');
const SOFT = $r('app.color.page_raised');
const RULE = $r('app.color.page_rule');
const SURFACE = '#FFFFFF';

@Component
export struct VpsInstallerWizard {
  @StorageProp('videoLinkAccent') private accent: string = '#175EE8';
  @StorageProp('qtubeUiLocale') private uiLocale: string = 'zh-Hans';
  @StorageProp(QID_SIGNED_IN_KEY) @Watch('onQidAuthStateChanged') private qidSignedIn: boolean = false;
  @StorageProp(BRIDGE_URL_KEY) private existingBridgeUrl: string = '';
  @StorageProp(BRIDGE_SSH_HOST_KEY) private savedSshHost: string = '';
  @StorageProp(BRIDGE_SSH_USER_KEY) private savedSshUser: string = 'root';
  @StorageProp(BRIDGE_SSH_PASSWORD_KEY) private savedSshPassword: string = '';
  @StorageProp(BRIDGE_SSH_SAVE_CREDS_KEY) private savedSshKeepFlag: boolean = true;
  @Prop upgradeDomainOnly: boolean = false;
  onOpenLocalLogin: () => void = () => {};
  onRequestQidLogin: () => void = () => {};
  onCompleted: (url: string, token: string, version: string, otaCapable?: boolean) => void = () => {};

  // 1 = QID Cloud Server / SSH + Domain + Consent
  // 2 = DNS Setup & Live Verification (skipped when no domain or DNS already verified)
  // 3 = Automatic SSH Deployment + Shared Gateway / Caddy HTTPS Issuance + Pull Token
  // 4 = YouTube Session Sync & QID Cloud Binding
  // 5 = Review & Confirm Start Service + Web Hub Console
  @State private step: number = 1;
  @State private hostInput: string = '';
  @State private userInput: string = 'root';
  @State private passwordInput: string = '';
  @State private domainInput: string = '';
  @State private saveSshForAutoUpgrade: boolean = true;
  @State private saveToQidVault: boolean = true;
  @State private consentAccepted: boolean = false;
  @State private showStandaloneCmd: boolean = false;

  @State private qidServerLoading: boolean = false;
  @State private qidServers: QidCloudServerSummary[] = [];
  @State private selectedQidServer: QidCloudServerSummary | null = null;
  @State private qidServerError: string = '';
  @State private showManualForm: boolean = true;
  @State private editingQidServerId: string = '';
  @State private directConnectBusy: boolean = false;
  @State private directConnectNote: string = '';

  @State private sshTesting: boolean = false;
  @State private sshTestNote: string = '';
  @State private sshTestOk: boolean = false;

  @State private dnsChecking: boolean = false;
  @State private dnsResult: DnsCheckResult | null = null;

  @State private deploying: boolean = false;
  @State private deployStage: string = '';
  @State private deployLogs: string[] = [];
  @State private deployError: string = '';
  @State private installOutput: VpsInstallOutput | null = null;
  @State private httpsHealthOk: boolean = false;
  @State private deployedSshHost: string = '';
  @State private deployedSshUser: string = 'root';
  @State private deployedSshPassword: string = '';
  @State private deployedHubUrl: string = '';
  @State private qidReportNote: string = '';

  @State private loginSyncBusy: boolean = false;
  @State private loginStatusNote: string = '';
  @State private loginSyncedAccount: string = '';
  @State private loginNeedLocalWeb: boolean = false;
  @State private finishing: boolean = false;

  private activeQidServerId: string = '';
  private activeHubOidc: QidCloudHubOidc | null = null;
  private activeHubSecret: string = '';
  private effectiveDeployPassword: string = '';
  private readonly logScroller: Scroller = new Scroller();

  private l10n(zh: string, en: string): string {
    return this.uiLocale.startsWith('zh') ? zh : en;
  }

  aboutToAppear(): void {
    this.saveSshForAutoUpgrade = this.savedSshKeepFlag;
    if (this.savedSshHost) {
      this.hostInput = this.savedSshHost;
    } else if (this.upgradeDomainOnly && this.existingBridgeUrl) {
      this.hostInput = extractHostFromBridgeUrl(this.existingBridgeUrl);
    }
    if (this.savedSshUser) {
      this.userInput = this.savedSshUser;
    }
    if (this.savedSshPassword) {
      this.passwordInput = this.savedSshPassword;
    }
    if (this.upgradeDomainOnly) {
      this.consentAccepted = true;
    }
    if (this.qidSignedIn) {
      this.loadQidCloudServers().catch(() => {});
    }
  }

  onQidAuthStateChanged(): void {
    if (this.qidSignedIn) {
      this.loadQidCloudServers().catch(() => {});
    } else {
      this.qidServers = [];
      this.selectedQidServer = null;
      this.editingQidServerId = '';
      this.activeQidServerId = '';
      this.activeHubOidc = null;
      this.activeHubSecret = '';
      this.showManualForm = true;
    }
  }

  private async loadQidCloudServers(): Promise<void> {
    if (!this.qidSignedIn || this.qidServerLoading) return;
    this.qidServerLoading = true;
    this.qidServerError = '';
    try {
      const defSrv = await QidCloudVault.getDefaultServer();
      let list: QidCloudServerSummary[] = [];
      try {
        list = await QidCloudVault.listServers();
      } catch (_) {
        if (defSrv) {
          list = [defSrv];
        }
      }
      if (list.length === 0 && defSrv) {
        list = [defSrv];
      }
      this.qidServers = list;

      let chosen: QidCloudServerSummary | null = defSrv;
      if (this.upgradeDomainOnly && this.existingBridgeUrl && list.length > 0) {
        const curHost = extractHostFromBridgeUrl(this.existingBridgeUrl).toLowerCase();
        for (let i = 0; i < list.length; i++) {
          if (list[i].sshHost.toLowerCase() === curHost || list[i].domain.toLowerCase() === curHost) {
            chosen = list[i];
            break;
          }
        }
      }
      if (!chosen && list.length > 0) {
        chosen = list[0];
      }
      this.selectedQidServer = chosen;
      if (chosen) {
        this.applyQidServerToDraft(chosen);
        this.showManualForm = false;
      } else {
        this.showManualForm = true;
      }
    } catch (err) {
      this.qidServerError = (err as Error)?.message || this.l10n('读取 QID 托管服务器失败', 'Failed to load QID servers');
      this.showManualForm = true;
    } finally {
      this.qidServerLoading = false;
    }
  }

  private applyQidServerToDraft(srv: QidCloudServerSummary): void {
    this.editingQidServerId = srv.id;
    this.hostInput = formatSshHostWithPort(srv.sshHost, srv.sshPort);
    this.userInput = srv.sshUsername || 'root';
    this.passwordInput = '';
    if (srv.domain) {
      this.domainInput = srv.domain;
    }
    this.directConnectNote = '';
    this.sshTestNote = '';
  }

  private deployedAppList(srv: QidCloudServerSummary): string[] {
    if (!srv.deployedApps) return [];
    return Object.keys(srv.deployedApps);
  }

  private deployedQtubeInfo(srv: QidCloudServerSummary | null): QidDeployedAppInfo | null {
    if (!srv || !srv.deployedApps) return null;
    const info = srv.deployedApps[QTUBE_APP_SLUG];
    return info ? info : null;
  }

  private copyText(content: string, label: string): void {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, content);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        this.getUIContext().getPromptAction().showToast({ message: label });
      }).catch(() => {});
    } catch (_) {}
  }

  private openExternalUrl(url: string): void {
    const clean = (url || '').trim();
    if (!clean) return;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const want: Want = { action: 'ohos.want.action.viewData', uri: clean };
      context.startAbility(want).catch(() => {
        this.copyText(clean, this.l10n('已复制管理后台地址', 'Copied Admin URL'));
      });
    } catch (_) {
      this.copyText(clean, this.l10n('已复制管理后台地址', 'Copied Admin URL'));
    }
  }

  private cleanDomain(): string {
    return normalizeDomainInput(this.domainInput);
  }

  private parsedHost(): string {
    return parseHostAndPort(this.hostInput).host;
  }

  private appendLog(line: string): void {
    const clean = (line || '').trim();
    if (!clean) return;
    let safeLine = clean;
    if (clean.startsWith('QTUBE_INSTALL_RESULT=') || clean.startsWith('QCLOUD_GATEWAY_RESULT=')) {
      safeLine = '[qtube-installer] 已拉取服务端配置与访问密钥';
    } else if (clean.includes('--hub-secret')) {
      safeLine = '[qtube-installer] 正在应用 Q-Cloud Hub OIDC 认证配置…';
    }
    if (safeLine.includes('[STEP]')) {
      this.deployStage = safeLine.replace(/^.*\[STEP\]\s*/, '');
    }
    const next = this.deployLogs.slice(-140);
    next.push(safeLine);
    this.deployLogs = next;
    setTimeout(() => {
      try {
        this.logScroller.scrollEdge(Edge.Bottom);
      } catch (_) {}
    }, 30);
  }

  private async connectExistingQidQtube(): Promise<void> {
    if (this.directConnectBusy || !this.selectedQidServer) return;
    const srv = this.selectedQidServer;
    const deployed = this.deployedQtubeInfo(srv);
    if (!deployed || !deployed.hasToken) return;

    this.directConnectBusy = true;
    this.directConnectNote = this.l10n('正在从 QID 解密 /qtube 连接密钥并验证服务…', 'Decrypting /qtube token from QID & verifying...');
    try {
      const creds = await QidCloudVault.decryptServer(srv.id);
      const token = (creds.appTokens[QTUBE_APP_SLUG] || '').trim();
      if (token.length < 16) {
        this.directConnectNote = this.l10n('QID 中暂无有效的 Qtube 连接密钥，请改用下方一键部署。', 'No valid Qtube token in QID; deploy below.');
        return;
      }

      const dom = creds.server.domain || srv.domain;
      const primaryUrl = normalizeBridgeUrl(deployed.endpointUrl || (dom ? QidCloudVault.buildSharedAppUrl(dom, QTUBE_APP_SLUG) : ''));
      const legacyUrl = normalizeBridgeUrl(deployed.legacyRootUrl || '');
      let targetUrl = primaryUrl;
      if (primaryUrl) {
        const primaryOk = await RemoteBridgeClient.checkPublicHealth(primaryUrl);
        if (!primaryOk && legacyUrl) {
          const legacyOk = await RemoteBridgeClient.checkPublicHealth(legacyUrl);
          if (legacyOk) {
            targetUrl = legacyUrl;
          }
        }
      } else if (legacyUrl) {
        targetUrl = legacyUrl;
      }
      if (!targetUrl) {
        this.directConnectNote = this.l10n('未找到有效的服务端地址，请使用下方一键部署。', 'No valid endpoint URL found.');
        return;
      }

      const qid = await QtubeQidService.getValidTokens();
      const status = await RemoteBridgeClient.testConnection(
        targetUrl,
        token,
        qid?.idToken,
        qid?.accessToken,
        QtubeQidService.deviceLabel()
      );

      let pulledSignedIn = status.signedIn;
      let pulledAccountName = status.vault?.account?.name || '';
      try {
        const pulled = await RemoteBridgeClient.pullCredentials({
          serverUrl: targetUrl,
          bridgeToken: token,
          qidIdToken: qid?.idToken || '',
          qidAccessToken: qid?.accessToken || ''
        });
        if (pulled.cookie) {
          QtubeQidService.applyPulledYouTubeCookies(pulled.cookie);
        }
        if (pulled.signedIn) {
          pulledSignedIn = true;
          pulledAccountName = pulled.account?.name || pulledAccountName || 'YouTube';
        }
      } catch (_) {}

      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const sshHostPort = formatSshHostWithPort(creds.sshHost, creds.sshPort);
      const sshUser = creds.sshUsername || 'root';
      const sshPwd = creds.sshPassword || '';
      this.deployedSshHost = sshHostPort;
      this.deployedSshUser = sshUser;
      this.deployedSshPassword = this.saveSshForAutoUpgrade ? sshPwd : '';

      await BridgePreferences.save(context, {
        enabled: true,
        serverUrl: targetUrl,
        token,
        sshSaveCreds: this.saveSshForAutoUpgrade,
        sshHost: this.saveSshForAutoUpgrade ? sshHostPort : '',
        sshUser: this.saveSshForAutoUpgrade ? sshUser : 'root',
        sshPassword: this.saveSshForAutoUpgrade ? sshPwd : ''
      });

      const hubUrl = creds.server.hubUrl || buildHubUrlFromBridgeUrl(targetUrl);
      this.deployedHubUrl = hubUrl;
      this.httpsHealthOk = targetUrl.startsWith('https://');
      AppStorage.setOrCreate(BRIDGE_OTA_CAPABLE_KEY, Boolean(status.otaCapable));
      this.installOutput = {
        ok: true,
        url: targetUrl,
        serverUrl: targetUrl,
        hubUrl,
        pathPrefix: deployed.pathPrefix || QTUBE_PATH_PREFIX,
        sharedGateway: targetUrl.includes(QTUBE_PATH_PREFIX),
        token,
        domain: dom,
        https: targetUrl.startsWith('https://'),
        httpsVerified: targetUrl.startsWith('https://'),
        otaCapable: Boolean(status.otaCapable),
        ip: creds.sshHost,
        port: deployed.port || QTUBE_DEFAULT_PORT,
        version: status.version || deployed.version || BUNDLED_BRIDGE_API_VERSION,
        error: ''
      };
      if (pulledSignedIn) {
        this.loginSyncedAccount = pulledAccountName || 'YouTube';
        this.step = 5;
      } else {
        this.step = 4;
      }
      this.directConnectNote = '';
    } catch (err) {
      this.directConnectNote = this.l10n('连接已部署服务失败：', 'Direct connect failed: ') + ((err as Error)?.message || '');
    } finally {
      this.directConnectBusy = false;
    }
  }

  private async deployWithSelectedQidServer(): Promise<void> {
    if (this.sshTesting || !this.selectedQidServer) return;
    if (!this.upgradeDomainOnly && !this.consentAccepted) {
      this.sshTestOk = false;
      this.sshTestNote = this.l10n('请先勾选确认将 YouTube 会话托管到你自己的 VPS', 'Please accept the privacy disclosure first');
      return;
    }

    const srv = this.selectedQidServer;
    this.sshTesting = true;
    this.sshTestOk = false;
    this.sshTestNote = this.l10n('正在从 QID 安全解密服务器凭据并验证 SSH…', 'Decrypting server credentials from QID & verifying SSH...');
    try {
      const creds = await QidCloudVault.decryptServer(srv.id);
      const formattedHost = formatSshHostWithPort(creds.sshHost, creds.sshPort);
      const sshUser = creds.sshUsername || 'root';
      const dom = creds.server.domain || srv.domain;

      this.hostInput = formattedHost;
      this.userInput = sshUser;
      this.domainInput = dom;
      this.editingQidServerId = creds.server.id;
      this.activeQidServerId = creds.server.id;
      this.activeHubOidc = creds.hubOidc;
      this.activeHubSecret = creds.hubAdminSecret;

      if (!creds.sshPassword) {
        this.showManualForm = true;
        this.sshTestOk = false;
        this.sshTestNote = creds.sshPrivateKey
          ? this.l10n('该 QID 服务器仅保存了 SSH 私钥，HarmonyOS 端暂仅支持密码登录，请补充 SSH 密码后部署。',
            'This QID server only has a private key; please enter an SSH password below to deploy.')
          : this.l10n('该 QID 服务器未保存 SSH 密码，请在下方补充密码后部署。',
            'No SSH password stored for this server; please enter it below.');
        return;
      }

      if (!dom) {
        this.showManualForm = true;
        this.passwordInput = creds.sshPassword;
        this.sshTestOk = false;
        this.sshTestNote = this.l10n('请先补充用户自定义域名（如 cloud.yourdomain.com）以启用共享部署与 Web 后台。',
          'Please enter your custom domain below before deploying.');
        return;
      }

      const res = await testVpsSshConnection(formattedHost, sshUser, creds.sshPassword);
      if (!res.ok) {
        this.sshTestOk = false;
        this.sshTestNote = res.error || this.l10n('SSH 连接失败，请点击「编辑服务器信息」核对 IP、端口或密码', 'SSH connection failed');
        return;
      }

      this.effectiveDeployPassword = creds.sshPassword;
      this.passwordInput = '';
      this.sshTestOk = true;
      this.sshTestNote = this.l10n('✓ SSH 连接验证通过', '✓ SSH connection verified');

      const dns = await verifyDomainDns(dom, parseHostAndPort(formattedHost).host);
      this.dnsResult = dns;
      if (dns.resolved && (dns.matchesVpsIp || dns.likelyCloudflare)) {
        this.step = 3;
        this.runAutoDeploy();
      } else {
        this.step = 2;
      }
    } catch (err) {
      this.sshTestOk = false;
      this.sshTestNote = (err as Error)?.message || this.l10n('读取 QID 服务器凭据失败', 'Failed to decrypt QID server');
    } finally {
      this.sshTesting = false;
    }
  }

  private async proceedFromStep1(): Promise<void> {
    if (this.sshTesting) return;
    const host = this.parsedHost();
    if (!host) {
      this.sshTestOk = false;
      this.sshTestNote = this.l10n('请填写 VPS IP 地址', 'Enter your VPS IP address');
      return;
    }
    const cleanUser = this.userInput.trim();
    if (!cleanUser) {
      this.sshTestOk = false;
      this.sshTestNote = this.l10n('请填写 SSH 用户名', 'Enter SSH username');
      return;
    }
    if (this.upgradeDomainOnly && !this.cleanDomain()) {
      this.sshTestOk = false;
      this.sshTestNote = this.l10n('请填写有效的域名（例如 cloud.yourdomain.com）', 'Enter a valid domain (e.g. cloud.yourdomain.com)');
      return;
    }
    if (this.domainInput.trim().length > 0 && !this.cleanDomain()) {
      this.sshTestOk = false;
      this.sshTestNote = this.l10n('域名格式无效，请填写如 cloud.yourdomain.com 的域名', 'Invalid domain format (e.g. cloud.yourdomain.com)');
      return;
    }
    if (!this.upgradeDomainOnly && !this.consentAccepted) {
      this.sshTestOk = false;
      this.sshTestNote = this.l10n('请先勾选确认将 YouTube 会话托管到你自己的 VPS', 'Please accept the privacy disclosure first');
      return;
    }

    this.sshTesting = true;
    this.sshTestOk = false;
    try {
      let pwdToUse = this.passwordInput;
      let preDecryptedSecret = '';
      let preDecryptedHubOidc: QidCloudHubOidc | null = null;
      if (!pwdToUse && this.qidSignedIn && this.editingQidServerId && this.selectedQidServer?.hasPassword) {
        this.sshTestNote = this.l10n('正在从 QID 读取已保存密码并验证 SSH…', 'Loading saved password from QID & verifying SSH...');
        const creds = await QidCloudVault.decryptServer(this.editingQidServerId);
        pwdToUse = creds.sshPassword;
        preDecryptedSecret = creds.hubAdminSecret;
        preDecryptedHubOidc = creds.hubOidc;
      } else {
        this.sshTestNote = this.l10n('正在验证 SSH 连通性与登录凭据…', 'Verifying SSH connection & credentials...');
      }

      if (!pwdToUse) {
        this.sshTestOk = false;
        this.sshTestNote = this.l10n('请填写 SSH 密码', 'Enter SSH password');
        return;
      }

      const res = await testVpsSshConnection(this.hostInput, cleanUser, pwdToUse);
      if (!res.ok) {
        this.sshTestOk = false;
        this.sshTestNote = res.error || this.l10n('SSH 连接失败，请检查 IP、端口、用户名和密码', 'SSH connection failed');
        return;
      }

      this.effectiveDeployPassword = pwdToUse;
      this.activeQidServerId = this.editingQidServerId;
      this.activeHubOidc = preDecryptedHubOidc;
      this.activeHubSecret = preDecryptedSecret;

      if (this.qidSignedIn && this.saveToQidVault) {
        this.sshTestNote = this.l10n('SSH 验证通过，正在加密保存服务器配置到 QID…', 'SSH verified, encrypting server config to QID...');
        try {
          const parsed = parseHostAndPort(this.hostInput);
          const saved = await QidCloudVault.saveServer({
            id: this.editingQidServerId || undefined,
            domain: this.cleanDomain() || undefined,
            sshHost: parsed.host,
            sshPort: parsed.port,
            sshUsername: cleanUser,
            sshPassword: this.passwordInput ? this.passwordInput : undefined,
            upsertByDomain: true
          });
          this.selectedQidServer = saved;
          this.editingQidServerId = saved.id;
          this.activeQidServerId = saved.id;
          const dec = await QidCloudVault.decryptServer(saved.id);
          this.activeHubOidc = dec.hubOidc;
          this.activeHubSecret = dec.hubAdminSecret;
        } catch (vaultErr) {
          this.qidReportNote = this.l10n('QID 服务器同步提示：', 'QID Vault notice: ') + ((vaultErr as Error)?.message || '');
        }
      }

      this.sshTestOk = true;
      this.sshTestNote = this.l10n('✓ SSH 连接验证通过', '✓ SSH connection verified');
      if (this.cleanDomain()) {
        this.step = 2;
        this.runDnsCheck();
      } else {
        this.step = 3;
        this.runAutoDeploy();
      }
    } catch (err) {
      this.sshTestOk = false;
      this.sshTestNote = (err as Error)?.message || this.l10n('验证过程发生异常', 'Verification error');
    } finally {
      this.sshTesting = false;
    }
  }

  private async runDnsCheck(): Promise<void> {
    if (this.dnsChecking) return;
    const dom = this.cleanDomain();
    if (!dom) return;
    this.dnsChecking = true;
    try {
      this.dnsResult = await verifyDomainDns(dom, this.parsedHost());
    } finally {
      this.dnsChecking = false;
    }
  }

  private async runAutoDeploy(): Promise<void> {
    if (this.deploying) return;
    this.deploying = true;
    this.deployError = '';
    this.installOutput = null;
    this.httpsHealthOk = false;
    this.deployedHubUrl = '';
    this.deployLogs = [];
    this.deployStage = this.upgradeDomainOnly
      ? this.l10n('正在为已有 VPS 接入共享域名网关与自动 HTTPS…', 'Configuring shared-domain gateway & HTTPS on your VPS...')
      : this.l10n('正在连接 VPS 并自动部署 Qtube Bridge…', 'Connecting to VPS and deploying Qtube Bridge...');

    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const usedHost = this.hostInput.trim();
      const usedUser = this.userInput.trim() || 'root';
      const usedPassword = this.effectiveDeployPassword || this.passwordInput;
      const enteredDomain = this.cleanDomain();
      this.deployedSshHost = usedHost;
      this.deployedSshUser = usedUser;
      this.deployedSshPassword = this.saveSshForAutoUpgrade ? usedPassword : '';

      let gatewayOpts: SharedGatewayDeployOptions | undefined = undefined;
      if (enteredDomain) {
        gatewayOpts = {
          sharedGateway: true,
          pathPrefix: QTUBE_PATH_PREFIX,
          hubClientId: this.activeHubOidc?.clientId || '',
          hubOwnerSub: this.activeHubOidc?.ownerSub || '',
          hubSecret: this.activeHubSecret || '',
          qidIssuer: this.activeHubOidc?.issuer || QID_ISSUER,
          legacyRootCompat: 'auto',
          legacyDays: 7
        };
      }

      const out = await deployBridgeViaSsh(
        context,
        usedHost,
        usedUser,
        usedPassword,
        enteredDomain,
        this.upgradeDomainOnly,
        (line: string) => this.appendLog(line),
        gatewayOpts
      );
      // Wipe SSH password & Hub secret from transient memory right after deployment finishes
      this.passwordInput = '';
      this.effectiveDeployPassword = '';
      this.activeHubSecret = '';

      if (!out.ok || !out.token || !out.url) {
        this.deployError = out.error || this.l10n('自动部署失败，请检查日志后重试', 'Automatic deployment failed; check logs');
        return;
      }

      const resolvedDomain = out.domain || (enteredDomain && (this.dnsResult?.resolved || this.upgradeDomainOnly) ? enteredDomain : '');
      const activePrefix = out.pathPrefix || (out.sharedGateway ? QTUBE_PATH_PREFIX : (enteredDomain ? QTUBE_PATH_PREFIX : ''));
      let finalUrl = out.serverUrl || out.url;
      let domainHealthOk = false;
      if (resolvedDomain) {
        const httpsCandidate = `https://${resolvedDomain}${activePrefix}`;
        domainHealthOk = await RemoteBridgeClient.checkPublicHealth(httpsCandidate);
        if (domainHealthOk || out.https || out.httpsVerified || this.dnsResult?.resolved) {
          finalUrl = httpsCandidate;
          out.url = httpsCandidate;
          out.serverUrl = httpsCandidate;
          out.domain = resolvedDomain;
          out.https = true;
          if (domainHealthOk) {
            out.httpsVerified = true;
          }
        }
      }

      const hubUrl = out.hubUrl || (resolvedDomain && activePrefix ? `https://${resolvedDomain}/` : '');
      out.hubUrl = hubUrl;
      this.deployedHubUrl = hubUrl;
      this.installOutput = out;
      this.deployStage = this.l10n('正在检测 HTTPS 连通性并拉取服务状态…', 'Checking HTTPS health & fetching status...');

      await BridgePreferences.save(context, {
        serverUrl: finalUrl,
        token: out.token,
        sshSaveCreds: this.saveSshForAutoUpgrade,
        sshHost: this.saveSshForAutoUpgrade ? usedHost : '',
        sshUser: this.saveSshForAutoUpgrade ? usedUser : 'root',
        sshPassword: this.saveSshForAutoUpgrade ? usedPassword : ''
      });

      this.httpsHealthOk = domainHealthOk || await RemoteBridgeClient.checkPublicHealth(finalUrl);
      let existingAccount = '';
      let detectedOtaCapable = Boolean(out.otaCapable);
      try {
        const st = await RemoteBridgeClient.testConnection(finalUrl, out.token);
        if (st.otaCapable) {
          detectedOtaCapable = true;
        }
        if (st.signedIn) {
          existingAccount = st.vault?.account?.name || 'YouTube';
          this.loginSyncedAccount = existingAccount;
        }
      } catch (_) {}
      out.otaCapable = detectedOtaCapable;
      AppStorage.setOrCreate(BRIDGE_OTA_CAPABLE_KEY, detectedOtaCapable);

      if (this.qidSignedIn && this.activeQidServerId) {
        try {
          const reported = await QidCloudVault.reportDeployedApp(this.activeQidServerId, QTUBE_APP_SLUG, {
            pathPrefix: activePrefix || '/',
            endpointUrl: finalUrl,
            legacyRootUrl: resolvedDomain ? `https://${resolvedDomain}` : '',
            version: out.version || BUNDLED_BRIDGE_API_VERSION,
            port: out.port || QTUBE_DEFAULT_PORT,
            status: 'active',
            bridgeToken: out.token,
            legacyCompatUntil: out.legacyCompatUntil || undefined
          });
          this.selectedQidServer = reported;
          this.qidReportNote = this.l10n('✓ 已上报 /qtube 子路径与加密连接密钥至 QID', '✓ Synced /qtube endpoint & encrypted token to QID');
        } catch (repErr) {
          this.qidReportNote = this.l10n('上报部署结果到 QID 时出现提示：', 'QID report notice: ') + ((repErr as Error)?.message || '');
        }
      }

      this.appendLog('[Qtube] ✓ 已拉取访问令牌并保存至本机安全配置');
      if (this.upgradeDomainOnly && existingAccount) {
        this.step = 5;
      } else {
        this.step = 4;
      }
    } catch (err) {
      this.passwordInput = '';
      this.effectiveDeployPassword = '';
      this.activeHubSecret = '';
      this.deployError = (err as Error)?.message || this.l10n('远程部署过程发生异常', 'Deployment error');
    } finally {
      this.deploying = false;
    }
  }

  private async uploadLocalCookiesToVps(): Promise<void> {
    if (this.loginSyncBusy || !this.installOutput) return;
    this.loginSyncBusy = true;
    this.loginNeedLocalWeb = false;
    this.loginStatusNote = this.l10n('正在将本机 YouTube 登录态上传至你的私人 VPS…', 'Uploading local YouTube session to your VPS...');
    try {
      const cookie = QtubeQidService.readLocalYouTubeCookies();
      if (!cookie) {
        this.loginStatusNote = this.l10n('本机尚未登录 YouTube，请先点击下方按钮完成本地登录后再一键上传。', 'No local YouTube login found. Sign in locally first.');
        this.loginNeedLocalWeb = true;
        return;
      }
      const qid = await QtubeQidService.getValidTokens();
      const cfg = readBridgeConfigFromStorage();
      const res = await RemoteBridgeClient.syncSessionCredentials({
        cookie,
        qidIdToken: qid?.idToken || '',
        qidAccessToken: qid?.accessToken || '',
        proxyMedia: cfg.proxyMedia,
        maxHeight: cfg.maxHeight,
        sourceDevice: QtubeQidService.deviceLabel()
      }, this.resolvedFinalUrl(), this.installOutput.token);
      if (!res.signedIn) {
        this.loginStatusNote = this.l10n('已上传 Cookie，但未检测到有效 YouTube 登录态，请先在本地重新登录。', 'Uploaded cookies, but no valid YouTube session found.');
        this.loginNeedLocalWeb = true;
        return;
      }
      this.loginSyncedAccount = res.account?.name || 'YouTube';
      const qidNote = res.vault?.qidBound ? this.l10n(' · 已自动绑定 QID 云端保险库', ' · QID vault bound') : '';
      this.loginStatusNote = this.l10n('✓ 已上传 YouTube 登录态：', '✓ Synced YouTube session: ') + this.loginSyncedAccount + qidNote;
      this.step = 5;
    } catch (err) {
      this.loginStatusNote = (err as Error)?.message || this.l10n('上传登录态失败，请重试', 'Upload failed; retry');
    } finally {
      this.loginSyncBusy = false;
    }
  }

  private resolvedFinalUrl(): string {
    const out = this.installOutput;
    if (!out) return '';
    const candidate = out.serverUrl || out.url;
    if (candidate && candidate.startsWith('https://')) {
      return candidate;
    }
    const dom = out.domain || (this.dnsResult?.resolved ? this.cleanDomain() : '');
    const prefix = out.pathPrefix || (out.sharedGateway ? QTUBE_PATH_PREFIX : '');
    if (dom && (out.https || out.httpsVerified || this.httpsHealthOk || this.dnsResult?.resolved)) {
      return `https://${dom}${prefix}`;
    }
    return candidate;
  }

  private resolvedHubUrl(): string {
    if (this.deployedHubUrl) return this.deployedHubUrl;
    if (this.installOutput?.hubUrl) return this.installOutput.hubUrl;
    return buildHubUrlFromBridgeUrl(this.resolvedFinalUrl());
  }

  private async confirmStartService(): Promise<void> {
    if (this.finishing || !this.installOutput) return;
    this.finishing = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const finalUrl = this.resolvedFinalUrl();
      const finalToken = this.installOutput.token.trim();
      await BridgePreferences.save(context, {
        enabled: true,
        serverUrl: finalUrl,
        token: finalToken,
        sshSaveCreds: this.saveSshForAutoUpgrade,
        sshHost: this.saveSshForAutoUpgrade ? (this.deployedSshHost || this.savedSshHost) : '',
        sshUser: this.saveSshForAutoUpgrade ? (this.deployedSshUser || this.savedSshUser || 'root') : 'root',
        sshPassword: this.saveSshForAutoUpgrade ? (this.deployedSshPassword || this.savedSshPassword) : ''
      });
      this.deployedSshPassword = '';
      this.getUIContext().getPromptAction().showToast({
        message: finalUrl.startsWith('https://')
          ? this.l10n('✓ 已保存并切换至 HTTPS 域名服务：', '✓ Switched to HTTPS domain: ') + finalUrl
          : this.l10n('✓ 私人云端中继服务器已启用！', '✓ Private cloud bridge enabled!')
      });
      this.onCompleted(finalUrl, finalToken, this.installOutput.version, Boolean(this.installOutput.otaCapable));
    } finally {
      this.finishing = false;
    }
  }

  @Builder
  stepHeader() {
    Row({ space: 6 }) {
      ForEach([1, 2, 3, 4, 5], (idx: number) => {
        Column()
          .layoutWeight(1)
          .height(4)
          .borderRadius(2)
          .backgroundColor(this.step >= idx ? this.accent : RULE)
      }, (idx: number) => idx.toString())
    }.width('100%').margin({ bottom: 6 })
  }

  @Builder
  qidSyncedServerCard(srv: QidCloudServerSummary) {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.checkmark_shield')).fontSize(21).fontColor([INK])
        Column({ space: 3 }) {
          Text(srv.domain
            ? this.l10n(`已从 QID 同步服务器：https://${srv.domain}/`, `Synced from QID: https://${srv.domain}/`)
            : this.l10n(`已从 QID 同步服务器：${srv.sshHost}`, `Synced from QID: ${srv.sshHost}`))
            .fontSize(15).fontWeight(FontWeight.Bold).fontColor(INK)
          Text(`${srv.sshUsername}@${srv.sshHost}:${srv.sshPort}` +
            (srv.hasPassword
              ? this.l10n(' · SSH 密码已加密托管', ' · SSH password encrypted')
              : (srv.hasPrivateKey ? this.l10n(' · 仅私钥（需补充密码）', ' · Key only (password needed)') : '')))
            .fontSize(12.5).fontColor(MUTED)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)

        Text('QID')
          .fontSize(11).fontWeight(FontWeight.Bold).fontColor(this.accent)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .borderRadius(10).backgroundColor(SOFT)
      }.width('100%')

      if (this.deployedAppList(srv).length > 0) {
        Row({ space: 6 }) {
          Text(this.l10n('同域名已部署：', 'Deployed:'))
            .fontSize(12).fontColor(MUTED)
          ForEach(this.deployedAppList(srv), (slug: string) => {
            Text(`/${slug}`)
              .fontSize(11.5).fontWeight(FontWeight.Medium).fontColor(INK)
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
              .borderRadius(8).backgroundColor(SOFT)
          }, (slug: string) => slug)
        }.width('100%')
      }

      if (this.qidServers.length > 1) {
        Scroll() {
          Row({ space: 8 }) {
            ForEach(this.qidServers, (item: QidCloudServerSummary) => {
              Button(item.domain || item.sshHost, { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                .height(30).fontSize(12)
                .fontWeight(srv.id === item.id ? FontWeight.Bold : FontWeight.Medium)
                .fontColor(srv.id === item.id ? SURFACE : INK)
                .backgroundColor(srv.id === item.id ? this.accent : SOFT)
                .padding({ left: 12, right: 12 })
                .onClick(() => {
                  this.selectedQidServer = item;
                  this.applyQidServerToDraft(item);
                })
            }, (item: QidCloudServerSummary) => item.id)
          }
        }.width('100%').scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
      }

      if (!this.upgradeDomainOnly && this.deployedQtubeInfo(srv)?.hasToken) {
        Column({ space: 8 }) {
          Text(this.l10n(
            `检测到同域名已部署 /qtube 服务（${this.deployedQtubeInfo(srv)?.endpointUrl || ('https://' + srv.domain + '/qtube')}）`,
            `Existing /qtube service found (${this.deployedQtubeInfo(srv)?.endpointUrl || ('https://' + srv.domain + '/qtube')})`
          )).fontSize(12.5).fontWeight(FontWeight.Medium).fontColor('#188038').width('100%')

          Button(this.directConnectBusy
            ? this.l10n('正在解密并连接…', 'Connecting...')
            : this.l10n('直接连接已部署服务（自动拉取加密 Token）', 'Connect Existing /qtube Service'),
            { type: ButtonType.Capsule })
            .width('100%').height(42).fontSize(14).fontWeight(FontWeight.Medium)
            .fontColor(SURFACE).backgroundColor('#188038')
            .enabled(!this.directConnectBusy && !this.sshTesting)
            .onClick(() => this.connectExistingQidQtube())

          if (this.directConnectNote) {
            Text(this.directConnectNote).fontSize(12).lineHeight(17).fontColor('#C54A50').width('100%')
          }
        }
        .width('100%').padding(12).borderRadius(14).backgroundColor(SOFT)
      }

      if (!this.upgradeDomainOnly) {
        Row({ space: 8 }) {
          Checkbox({ name: 'qtube_qid_vps_consent' })
            .select(this.consentAccepted)
            .selectedColor(this.accent)
            .onChange((checked: boolean) => { this.consentAccepted = checked; })
          Text(this.l10n('我已知晓并同意将 YouTube 会话托管到我自己提供的 VPS', 'I understand and agree to host my session on my own VPS'))
            .fontSize(12.5).lineHeight(18).fontColor(INK).layoutWeight(1)
        }
        .width('100%')
        .onClick(() => { this.consentAccepted = !this.consentAccepted; })
      }

      if (this.sshTestNote) {
        Text(this.sshTestNote)
          .fontSize(13).lineHeight(18)
          .fontColor(this.sshTestOk ? '#188038' : '#C54A50')
          .width('100%')
      }

      Button(this.sshTesting
        ? this.l10n('正在解密凭据并验证部署…', 'Verifying & deploying...')
        : this.l10n(
          `使用 QID 已托管服务器（${srv.domain || srv.sshHost}）一键部署`,
          `One-Click Deploy with QID Server (${srv.domain || srv.sshHost})`
        ),
        { type: ButtonType.Capsule })
        .width('100%').height(44).fontSize(14.5).fontWeight(FontWeight.Bold)
        .fontColor(SURFACE).backgroundColor(this.accent)
        .enabled(!this.sshTesting && !this.directConnectBusy)
        .onClick(() => this.deployWithSelectedQidServer())

      Row({ space: 8 }) {
        Button(this.l10n('编辑服务器信息', 'Edit Server'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
          .layoutWeight(1).height(36).fontSize(12.5)
          .fontColor(INK).backgroundColor(SOFT)
          .onClick(() => {
            this.applyQidServerToDraft(srv);
            this.showManualForm = true;
          })

        Button(this.l10n('换一台 / 新服务器', 'Use Another Server'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
          .layoutWeight(1).height(36).fontSize(12.5)
          .fontColor(INK).backgroundColor(SOFT)
          .onClick(() => {
            this.editingQidServerId = '';
            this.hostInput = '';
            this.userInput = 'root';
            this.passwordInput = '';
            this.domainInput = '';
            this.sshTestNote = '';
            this.showManualForm = true;
          })
      }.width('100%')
    }
    .width('100%').alignItems(HorizontalAlign.Start)
    .padding(14).borderRadius(18).backgroundColor(CARD)
    .border({ width: 0.8, color: this.accent })
  }

  @Builder
  step1View() {
    Column({ space: 14 }) {
      Column({ space: 6 }) {
        Row({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.cloud')).fontSize(21).fontColor([INK])
          Text(this.upgradeDomainOnly
            ? this.l10n('为已有 VPS 补绑共享域名与自动 HTTPS', 'Upgrade Existing VPS to Shared Domain + HTTPS')
            : this.l10n('从 0 一键部署你的私人云端服务器（VPS）', 'Guided VPS Deployment from Scratch'))
            .fontSize(16).fontWeight(FontWeight.Bold).fontColor(INK).layoutWeight(1)
        }.width('100%').alignItems(VerticalAlign.Center)
        Text(this.upgradeDomainOnly
          ? this.l10n('将接入 Q-Cloud 统一域名网关（https://域名/qtube）与 Web 管理后台（https://域名/），自动平滑迁移旧版证书并保留 7 天根路径兼容，零数据丢失。',
            'Connects your VPS to Q-Cloud shared gateway (https://domain/qtube) and Web Admin Console (https://domain/) with 7-day legacy root-path compatibility.')
          : this.l10n('输入或同步你的 Linux VPS SSH 与自定义域名，Qtube 将自动部署服务并挂载至 https://域名/qtube，同时启用 https://域名/ QID Web 管理后台。',
            'Enter or sync your Linux VPS SSH & custom domain. Qtube deploys under https://domain/qtube and enables the https://domain/ Web Admin Console.'))
          .fontSize(13).lineHeight(19).fontColor(MUTED)
      }
      .width('100%').alignItems(HorizontalAlign.Start)
      .padding(14).borderRadius(18).backgroundColor(CARD)
      .border({ width: 0.5, color: CARD_EDGE })

      if (this.qidSignedIn && this.qidServerLoading) {
        Row({ space: 10 }) {
          LoadingProgress().width(18).height(18).color(this.accent)
          Text(this.l10n('正在从 QID 同步已托管的云主机配置…', 'Syncing saved server config from QID...'))
            .fontSize(13).fontColor(MUTED).layoutWeight(1)
        }
        .width('100%').padding(14).borderRadius(16).backgroundColor(CARD)
        .border({ width: 0.5, color: CARD_EDGE })
      } else if (this.qidSignedIn && this.selectedQidServer && !this.showManualForm) {
        this.qidSyncedServerCard(this.selectedQidServer)
      }

      if (!this.qidSignedIn) {
        Row({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.person')).fontSize(21).fontColor([INK])
          Column({ space: 2 }) {
            Text(this.l10n('登录 QID 共享同一域名一键部署', 'Sign in with QID for Shared-Domain Deploy'))
              .fontSize(13.5).fontWeight(FontWeight.Bold).fontColor(INK)
            Text(this.l10n('登录后可读取已保存的 VPS（免重填 IP/密码/域名），并在 https://域名/ 启用 QID Web 后台。',
              'Sync saved VPS credentials across Q apps and unlock the https://domain/ Web Console.'))
              .fontSize(12).lineHeight(17).fontColor(MUTED)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)

          Button(this.l10n('登录 QID', 'Sign in'), { type: ButtonType.Capsule })
            .height(34).fontSize(12.5).fontColor(SURFACE).backgroundColor(this.accent)
            .padding({ left: 14, right: 14 })
            .onClick(() => this.onRequestQidLogin())
        }
        .width('100%').padding(14).borderRadius(16).backgroundColor(CARD)
        .border({ width: 0.5, color: CARD_EDGE })
      }

      if (this.qidServerError && this.showManualForm) {
        Text(this.qidServerError)
          .fontSize(12).fontColor('#B26A00').width('100%')
      }

      if (!this.qidSignedIn || !this.selectedQidServer || this.showManualForm) {
        if (this.qidSignedIn && this.selectedQidServer) {
          Button(this.l10n(
            `← 返回使用 QID 已托管服务器（${this.selectedQidServer.domain || this.selectedQidServer.sshHost}）`,
            `← Back to QID Server (${this.selectedQidServer.domain || this.selectedQidServer.sshHost})`
          ), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
            .width('100%').height(36).fontSize(12.5)
            .fontColor(this.accent).backgroundColor(CARD)
            .border({ width: 0.5, color: CARD_EDGE })
            .onClick(() => {
              if (this.selectedQidServer) {
                this.applyQidServerToDraft(this.selectedQidServer);
              }
              this.showManualForm = false;
            })
        }

        Column({ space: 6 }) {
          Text(this.l10n('VPS IP 地址（非 22 端口可写 IP:端口）', 'VPS IP Address (or IP:Port)')).fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(INK)
          TextInput({ text: this.hostInput, placeholder: '例如 203.0.113.10 或 203.0.113.10:2222' })
            .width('100%').height(42).fontColor(INK).backgroundColor(CARD).borderRadius(12)
            .onChange((v: string) => { this.hostInput = v; })
        }.width('100%').alignItems(HorizontalAlign.Start)

        Row({ space: 10 }) {
          Column({ space: 6 }) {
            Text(this.l10n('SSH 用户名', 'SSH User')).fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(INK)
            TextInput({ text: this.userInput, placeholder: 'root' })
              .width('100%').height(42).fontColor(INK).backgroundColor(CARD).borderRadius(12)
              .onChange((v: string) => { this.userInput = v; })
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)

          Column({ space: 6 }) {
            Text(this.l10n('SSH 密码', 'SSH Password')).fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(INK)
            TextInput({
              text: this.passwordInput,
              placeholder: (this.editingQidServerId && this.selectedQidServer?.hasPassword)
                ? this.l10n('留空沿用 QID 已加密密码', 'Leave blank to reuse QID password')
                : this.l10n('仅用于本机直连', 'Direct SSH only')
            })
              .type(InputType.Password)
              .width('100%').height(42).fontColor(INK).backgroundColor(CARD).borderRadius(12)
              .onChange((v: string) => { this.passwordInput = v; })
          }.layoutWeight(1.4).alignItems(HorizontalAlign.Start)
        }.width('100%')

        Column({ space: 6 }) {
          Text(this.upgradeDomainOnly
            ? this.l10n('用户自定义域名（必填，将挂载至 https://域名/qtube）', 'Custom Domain (required, mounts at https://domain/qtube)')
            : this.l10n('用户自定义域名（推荐，将挂载至 https://域名/qtube 并启用 Web 后台）', 'Custom Domain (recommended, mounts at https://domain/qtube)'))
            .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(INK)
          TextInput({ text: this.domainInput, placeholder: '例如 cloud.yourdomain.com' })
            .width('100%').height(42).fontColor(INK).backgroundColor(CARD).borderRadius(12)
            .onChange((v: string) => { this.domainInput = v; })
        }.width('100%').alignItems(HorizontalAlign.Start)

        if (this.qidSignedIn) {
          Row({ space: 8 }) {
            Checkbox({ name: 'qtube_save_to_qid_vault' })
              .select(this.saveToQidVault)
              .selectedColor(this.accent)
              .onChange((checked: boolean) => { this.saveToQidVault = checked; })
            Text(this.l10n(
              '加密保存至 QID，方便 Q 系列其他应用共享同一域名一键部署',
              'Encrypt & save to QID so other Q-series apps can share this domain with one tap'
            )).fontSize(12.5).lineHeight(18).fontColor(INK).layoutWeight(1)
          }
          .width('100%').padding({ left: 10, right: 10, top: 8, bottom: 8 }).borderRadius(14).backgroundColor(CARD)
          .border({ width: 0.5, color: CARD_EDGE })
          .onClick(() => { this.saveToQidVault = !this.saveToQidVault; })
        }

        Row({ space: 8 }) {
          Checkbox({ name: 'qtube_vps_save_ssh' })
            .select(this.saveSshForAutoUpgrade)
            .selectedColor(this.accent)
            .onChange((checked: boolean) => { this.saveSshForAutoUpgrade = checked; })
          Text(this.l10n('仅在本机保存备用 SSH 信息（v1.3.0+ 日常升级已支持免 SSH 云端 API 热更新，SSH 仅作容器依赖重建兜底）',
            'Save fallback SSH info locally only (v1.3.0+ upgrades via Zero-SSH Cloud OTA; SSH is only for Docker rebuilds)'))
            .fontSize(12.5).lineHeight(18).fontColor(INK).layoutWeight(1)
        }
        .width('100%').padding({ left: 10, right: 10, top: 8, bottom: 8 }).borderRadius(14).backgroundColor(CARD)
        .border({ width: 0.5, color: CARD_EDGE })
        .onClick(() => { this.saveSshForAutoUpgrade = !this.saveSshForAutoUpgrade; })

        if (!this.upgradeDomainOnly) {
          Column({ space: 8 }) {
            Text(this.l10n('隐私与安全告知', 'Privacy & Security Notice')).fontSize(14).fontWeight(FontWeight.Bold).fontColor('#B26A00')
            Text(this.l10n('1. 部署完成后，你可将本机 YouTube 登录信息上传至你自己提供的这台私人 VPS，以解锁个性化首页、Shorts 与点赞/评论。\n2. 若勾选「加密保存至 QID」，服务器连接信息将采用 AES-256-GCM 独立密钥加密托管于你的 QID 账号，仅限第一方官方应用访问。',
              '1. After deployment, you can sync your YouTube session to your own VPS for personalized Home, Shorts, likes & comments.\n2. When saved to QID, server details are encrypted with AES-256-GCM and accessible only by first-party Q Studio apps signed in to your account.'))
              .fontSize(12.5).lineHeight(18).fontColor(INK)
            Row({ space: 8 }) {
              Checkbox({ name: 'qtube_vps_consent' })
                .select(this.consentAccepted)
                .selectedColor(this.accent)
                .onChange((checked: boolean) => { this.consentAccepted = checked; })
              Text(this.l10n('我已知晓并同意将 YouTube 会话托管到我自己提供的 VPS', 'I understand and agree to host my session on my own VPS'))
                .fontSize(13).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
            }
            .width('100%')
            .onClick(() => { this.consentAccepted = !this.consentAccepted; })
          }
          .width('100%').alignItems(HorizontalAlign.Start)
          .padding(14).borderRadius(18).backgroundColor(CARD)
          .border({ width: 0.5, color: CARD_EDGE })
        }

        if (this.sshTestNote) {
          Text(this.sshTestNote)
            .fontSize(13).lineHeight(18)
            .fontColor(this.sshTestOk ? '#188038' : '#C54A50')
            .width('100%')
        }

        Button(this.sshTesting
          ? this.l10n('正在连接并验证 SSH…', 'Verifying SSH...')
          : (this.cleanDomain() ? this.l10n('下一步：配置域名解析', 'Next: Configure DNS') : this.l10n('下一步：开始自动部署', 'Next: Start Auto Deploy')),
          { type: ButtonType.Capsule })
          .width('100%').height(44).fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor(SURFACE).backgroundColor(this.accent)
          .enabled(!this.sshTesting)
          .onClick(() => this.proceedFromStep1())
      }

      Column({ space: 8 }) {
        Row({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.doc_plaintext')).fontSize(20).fontColor([INK])
          Text(this.l10n('想在服务器终端自行手动部署？（无需在 App 输入密码）', 'Prefer manual terminal install? (No SSH password needed)'))
            .fontSize(13).fontColor(INK).layoutWeight(1)
          SymbolGlyph(this.showStandaloneCmd ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
            .fontSize(13).fontColor([MUTED])
        }
        .width('100%').alignItems(VerticalAlign.Center)
        .onClick(() => { this.showStandaloneCmd = !this.showStandaloneCmd; })

        if (this.showStandaloneCmd) {
          Text(buildStandaloneInstallCommand(this.domainInput, this.upgradeDomainOnly, true))
            .fontSize(12).lineHeight(18).fontColor(INK)
            .padding(10).borderRadius(10).backgroundColor(SOFT)
            .border({ width: 0.5, color: RULE })
            .width('100%')
          Button(this.l10n('复制一键部署脚本命令', 'Copy One-Click Install Command'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
            .width('100%').height(36).fontSize(13)
            .fontColor(INK).backgroundColor(SOFT)
            .onClick(() => this.copyText(
              buildStandaloneInstallCommand(this.domainInput, this.upgradeDomainOnly, true),
              this.l10n('已复制一键部署命令', 'Install command copied')
            ))
        }
      }
      .width('100%').alignItems(HorizontalAlign.Start)
      .padding(14).borderRadius(18).backgroundColor(CARD)
      .border({ width: 0.5, color: CARD_EDGE })
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  step2DnsView() {
    Column({ space: 14 }) {
      Column({ space: 6 }) {
        Text(this.l10n('第 2 步 · 添加域名 DNS 解析', 'Step 2 · Add Domain DNS Record')).fontSize(16).fontWeight(FontWeight.Bold).fontColor(INK)
        Text(this.l10n('请前往你的域名服务商（如 Cloudflare、DNSPod、阿里云等）添加如下 A 记录，解析生效后点击下方开始自动部署与签发 HTTPS 证书：',
          'Add the following A record at your DNS provider (Cloudflare, DNSPod, Aliyun, etc.), then tap Start Deploy to issue HTTPS certs:'))
          .fontSize(13).lineHeight(19).fontColor(MUTED)
      }.width('100%').alignItems(HorizontalAlign.Start)

      Column({ space: 10 }) {
        Row() {
          Text(this.l10n('记录类型', 'Type')).fontSize(13).fontColor(MUTED).width(76)
          Text('A').fontSize(14).fontWeight(FontWeight.Bold).fontColor(INK)
        }.width('100%')
        Divider().color(RULE)
        Row() {
          Text(this.l10n('域名', 'Domain')).fontSize(13).fontColor(MUTED).width(76)
          Text(this.cleanDomain()).fontSize(14).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
        }.width('100%')
        Divider().color(RULE)
        Row() {
          Text(this.l10n('指向 IP', 'Target IP')).fontSize(13).fontColor(MUTED).width(76)
          Text(this.parsedHost()).fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.accent).layoutWeight(1)
          Button(this.l10n('复制 IP', 'Copy IP'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
            .height(30).fontSize(12).fontColor(INK).backgroundColor(SOFT)
            .onClick(() => this.copyText(this.parsedHost(), this.l10n('已复制 VPS IP', 'VPS IP copied')))
        }.width('100%').alignItems(VerticalAlign.Center)
      }
      .width('100%').padding(14).borderRadius(18).backgroundColor(CARD)
      .border({ width: 0.5, color: CARD_EDGE })

      Column({ space: 4 }) {
        Text(this.l10n('共享域名与 Cloudflare 说明', 'Shared Domain & Cloudflare Notes')).fontSize(13.5).fontWeight(FontWeight.Bold).fontColor(INK)
        Text(this.l10n('• 同一域名可同时挂载 /qtube/、/qwitter/、/qly/，并在根路径 / 自动启用 QID 登录 Web 管理后台。\n• 支持 Cloudflare「仅 DNS（灰云）」与「代理（橙云）」，SSL/TLS 保持自动/灵活/完全均可直接兼容。\n• 请确认 VPS 安全组已放行 TCP 80 与 443 端口。',
          '• One domain hosts /qtube/, /qwitter/, /qly/ plus the QID Web Admin Console at /.\n• Works with both Cloudflare DNS-only and Proxied modes.\n• Ensure TCP ports 80 & 443 are open in your VPS firewall/security group.'))
          .fontSize(12.5).lineHeight(18).fontColor(MUTED)
      }
      .width('100%').alignItems(HorizontalAlign.Start)
      .padding(14).borderRadius(18).backgroundColor(CARD)
      .border({ width: 0.5, color: CARD_EDGE })

      if (this.dnsResult) {
        Text(this.dnsResult.summary)
          .fontSize(13).lineHeight(19)
          .fontColor(this.dnsResult.matchesVpsIp || this.dnsResult.likelyCloudflare ? '#188038' : '#B26A00')
          .width('100%').padding(12).borderRadius(14).backgroundColor(CARD)
          .border({ width: 0.5, color: CARD_EDGE })
      }

      Row({ space: 10 }) {
        Button(this.dnsChecking ? this.l10n('检测中…', 'Checking...') : this.l10n('检测 DNS 是否生效', 'Check DNS'),
          { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
          .layoutWeight(1).height(42).fontSize(14)
          .fontColor(INK).backgroundColor(CARD)
          .border({ width: 0.5, color: CARD_EDGE })
          .enabled(!this.dnsChecking)
          .onClick(() => this.runDnsCheck())

        Button(this.l10n('我已添加解析，开始部署', 'DNS Ready, Start Deploy'), { type: ButtonType.Capsule })
          .layoutWeight(1.3).height(42).fontSize(14).fontWeight(FontWeight.Medium)
          .fontColor(SURFACE).backgroundColor(this.accent)
          .onClick(() => {
            this.step = 3;
            this.runAutoDeploy();
          })
      }.width('100%')

      Button(this.l10n('返回修改信息', 'Back'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
        .width('100%').height(38).fontSize(13).fontColor(MUTED).backgroundColor(Color.Transparent)
        .onClick(() => { this.step = 1; })
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  step3DeployView() {
    Column({ space: 14 }) {
      Row({ space: 10 }) {
        if (this.deploying) {
          LoadingProgress().width(22).height(22).color(this.accent)
        }
        Column({ space: 2 }) {
          Text(this.deploying
            ? this.l10n('正在自动部署并配置共享网关…', 'Deploying & Configuring Gateway...')
            : (this.deployError ? this.l10n('部署未完成', 'Deployment Failed') : this.l10n('部署已完成', 'Deployment Complete')))
            .fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.deployError ? '#C54A50' : INK)
          if (this.deployStage) {
            Text(this.deployStage).fontSize(13).fontColor(MUTED)
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.width('100%')

      Text(this.l10n('首次安装会拉取 Node、yt-dlp 与共享网关镜像，通常耗时 1–2 分钟，请保持页面在前台。',
        'First install pulls Docker images (1–2 min). Please keep this screen in the foreground.'))
        .fontSize(12.5).fontColor(MUTED)

      Scroll(this.logScroller) {
        Column({ space: 3 }) {
          ForEach(this.deployLogs, (line: string, idx: number) => {
            Text(line)
              .fontSize(11.5)
              .lineHeight(16)
              .fontColor('#D0D7DE')
              .width('100%')
          }, (_line: string, idx: number) => idx.toString())
        }.width('100%').alignItems(HorizontalAlign.Start).padding(10)
      }
      .width('100%')
      .height(260)
      .borderRadius(14)
      .backgroundColor('#161B22')
      .scrollBar(BarState.Auto)

      if (this.deployError) {
        Text(this.deployError)
          .fontSize(13).lineHeight(18).fontColor('#C54A50').width('100%')
        Row({ space: 8 }) {
          Button(this.l10n('复制日志', 'Copy Logs'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
            .layoutWeight(0.9).height(40).fontSize(13.5).fontColor(INK).backgroundColor(CARD)
            .border({ width: 0.5, color: CARD_EDGE })
            .onClick(() => this.copyText(this.deployLogs.join('\n'), this.l10n('已复制部署诊断日志', 'Deploy logs copied')))
          Button(this.l10n('返回修改', 'Back'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
            .layoutWeight(0.9).height(40).fontSize(13.5).fontColor(INK).backgroundColor(CARD)
            .border({ width: 0.5, color: CARD_EDGE })
            .onClick(() => { this.step = 1; })
          Button(this.l10n('重试', 'Retry'), { type: ButtonType.Capsule })
            .layoutWeight(1).height(40).fontSize(13.5)
            .fontColor(SURFACE).backgroundColor(this.accent)
            .onClick(() => { this.step = 1; })
        }.width('100%')
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  step4LoginView() {
    Column({ space: 14 }) {
      Column({ space: 4 }) {
        Text(this.l10n('第 4 步 · 同步 YouTube 登录态', 'Step 4 · Sync YouTube Account')).fontSize(16).fontWeight(FontWeight.Bold).fontColor(INK)
        Text(this.l10n('服务端代码、HTTPS 证书与访问密钥已全部就绪！上传本机 YouTube 登录态后，首页推荐、个性化 Shorts 与点赞/评论即可完整生效：',
          'Your server, HTTPS cert, and token are ready! Upload your local YouTube session for personalized Home, Shorts, likes & comments:'))
          .fontSize(13).lineHeight(19).fontColor(MUTED)
      }.width('100%').alignItems(HorizontalAlign.Start)

      Column({ space: 10 }) {
        Row({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.person')).fontSize(21).fontColor([INK])
          Text(this.l10n('自动上传本机已登录的 YouTube 会话', 'Upload Local YouTube Session'))
            .fontSize(14.5).fontWeight(FontWeight.Bold).fontColor(INK).layoutWeight(1)
        }.width('100%').alignItems(VerticalAlign.Center)
        Text(this.l10n('若已在 Qtube 内登录过 YouTube，点击下方按钮即可一键上传至私人 VPS（若已登录 QID 将同步加密绑定至云端保险库）。',
          'If signed in to YouTube locally, tap below to sync to your VPS (auto-binds QID vault if signed in to QID).'))
          .fontSize(12.5).lineHeight(18).fontColor(MUTED)
        Button(this.loginSyncBusy ? this.l10n('正在上传本机登录态…', 'Uploading...') : this.l10n('一键上传本机 YouTube 登录态到 VPS', 'Upload Local YouTube Session'),
          { type: ButtonType.Capsule })
          .width('100%').height(42).fontSize(14).fontWeight(FontWeight.Medium)
          .fontColor(SURFACE).backgroundColor(this.accent)
          .enabled(!this.loginSyncBusy)
          .onClick(() => this.uploadLocalCookiesToVps())

        if (this.loginStatusNote) {
          Text(this.loginStatusNote).fontSize(12.5).lineHeight(18).fontColor(MUTED)
        }
        if (this.loginNeedLocalWeb) {
          Button(this.l10n('前往本机登录 YouTube', 'Sign in to YouTube Locally'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
            .width('100%').height(38).fontSize(13.5)
            .fontColor(INK).backgroundColor(SOFT)
            .onClick(() => this.onOpenLocalLogin())
        }
      }
      .width('100%').alignItems(HorizontalAlign.Start)
      .padding(14).borderRadius(18).backgroundColor(CARD)
      .border({ width: 0.5, color: CARD_EDGE })

      Button(this.l10n('稍后再登录，先确认并启用服务', 'Skip for now & Enable Service'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
        .width('100%').height(38).fontSize(13).fontColor(MUTED).backgroundColor(Color.Transparent)
        .onClick(() => { this.step = 5; })
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  step5ConfirmView() {
    Column({ space: 14 }) {
      Column({ space: 6 }) {
        Text(this.upgradeDomainOnly
          ? this.l10n('✓ 共享域名 HTTPS 与证书自动轮换已就绪', '✓ Shared Domain HTTPS & Auto-Renewal Ready')
          : this.l10n('✓ 你的私人云端服务器已部署完成', '✓ Private Cloud Bridge Ready'))
          .fontSize(17).fontWeight(FontWeight.Bold).fontColor('#188038')
        Text(this.l10n('请确认以下连接信息，点击下方按钮立即启用云端双引擎并结束引导：',
          'Review your connection details and tap below to activate Cloud Dual-Engine:'))
          .fontSize(13).fontColor(MUTED)
      }.width('100%').alignItems(HorizontalAlign.Start)

      if (this.installOutput) {
        Column({ space: 10 }) {
          Row() {
            Text(this.l10n('服务地址', 'Server URL')).fontSize(13).fontColor(MUTED).width(84)
            Text(this.resolvedFinalUrl()).fontSize(14).fontWeight(FontWeight.Bold).fontColor(INK).layoutWeight(1)
            Button(this.l10n('复制', 'Copy'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
              .height(28).fontSize(12).fontColor(INK).backgroundColor(SOFT)
              .onClick(() => this.copyText(this.resolvedFinalUrl(), this.l10n('已复制服务地址', 'Server URL copied')))
          }.width('100%').alignItems(VerticalAlign.Center)
          Divider().color(RULE)
          Row() {
            Text(this.l10n('HTTPS 证书', 'HTTPS Cert')).fontSize(13).fontColor(MUTED).width(84)
            Text(this.installOutput.https
              ? (this.httpsHealthOk || this.installOutput.httpsVerified
                ? this.l10n('✓ Let\'s Encrypt 已签发（自动轮换）', '✓ Let\'s Encrypt Issued (Auto-renew)')
                : this.l10n('已配置自动签发与轮换（等待 DNS/安全组生效）', 'Configured (waiting for DNS/firewall)'))
              : this.l10n('纯 IP 模式（后续可随时补绑域名 HTTPS）', 'IP-only mode (can add HTTPS later)'))
              .fontSize(13).fontColor(this.installOutput.https ? '#188038' : MUTED).layoutWeight(1)
          }.width('100%')
          Divider().color(RULE)
          Row() {
            Text(this.l10n('访问令牌', 'Token')).fontSize(13).fontColor(MUTED).width(84)
            Text(this.installOutput.token.slice(0, 10) + '••••••' + this.installOutput.token.slice(-4))
              .fontSize(13).fontColor(INK).layoutWeight(1)
            Button(this.l10n('复制备份', 'Copy'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
              .height(28).fontSize(12).fontColor(INK).backgroundColor(SOFT)
              .onClick(() => this.copyText(this.installOutput!.token, this.l10n('已复制访问令牌', 'Token copied')))
          }.width('100%').alignItems(VerticalAlign.Center)
          if (this.loginSyncedAccount) {
            Divider().color(RULE)
            Row() {
              Text(this.l10n('YouTube 账号', 'YouTube')).fontSize(13).fontColor(MUTED).width(84)
              Text(this.loginSyncedAccount).fontSize(14).fontWeight(FontWeight.Medium).fontColor('#188038').layoutWeight(1)
            }.width('100%')
          }
          if (this.installOutput.legacyCompatActive) {
            Divider().color(RULE)
            Text(this.l10n(
              `✓ 已自动开启 7 天老版本根路径兼容（到期时间：${this.installOutput.legacyCompatUntil || '7 天后'} 自动关闭）`,
              `✓ 7-day legacy root compatibility enabled (until ${this.installOutput.legacyCompatUntil || '7 days'})`
            )).fontSize(12).lineHeight(17).fontColor('#188038').width('100%')
          }
          if (this.qidReportNote) {
            Divider().color(RULE)
            Text(this.qidReportNote).fontSize(12).lineHeight(17).fontColor(MUTED).width('100%')
          }
        }
        .width('100%').padding(14).borderRadius(18).backgroundColor(CARD)
        .border({ width: 0.5, color: CARD_EDGE })

        if (this.resolvedHubUrl()) {
          Column({ space: 8 }) {
            Row({ space: 10 }) {
              SymbolGlyph($r('sys.symbol.link')).fontSize(21).fontColor([INK])
              Text(this.l10n('Q-Cloud Web 管理后台（QID 登录）', 'Q-Cloud Web Admin Console (QID Sign-In)'))
                .fontSize(14.5).fontWeight(FontWeight.Bold).fontColor(INK).layoutWeight(1)
            }.width('100%').alignItems(VerticalAlign.Center)
            Text(this.resolvedHubUrl())
              .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(this.accent)
            Text(this.l10n(
              '使用你的 QID 账号登录，即可在浏览器查看/修改各 App .env 配置、查看日志、重启容器与管理 7 天旧版根路径兼容。',
              'Sign in with your QID in browser to inspect/edit app configs, view logs, restart services, and manage 7-day legacy compat.'
            )).fontSize(12).lineHeight(17).fontColor(MUTED)
            Row({ space: 8 }) {
              Button(this.l10n(`打开 Web 管理后台：${this.resolvedHubUrl()}`, `Open Web Console`), { type: ButtonType.Capsule })
                .layoutWeight(1.5).height(38).fontSize(13).fontWeight(FontWeight.Medium)
                .fontColor(SURFACE).backgroundColor(this.accent)
                .onClick(() => this.openExternalUrl(this.resolvedHubUrl()))
              Button(this.l10n('复制地址', 'Copy URL'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
                .layoutWeight(0.8).height(38).fontSize(12.5)
                .fontColor(INK).backgroundColor(SOFT)
                .onClick(() => this.copyText(this.resolvedHubUrl(), this.l10n('已复制 Web 管理后台地址', 'Web Console URL copied')))
            }.width('100%')
          }
          .width('100%').alignItems(HorizontalAlign.Start)
          .padding(14).borderRadius(18).backgroundColor(CARD)
          .border({ width: 0.5, color: CARD_EDGE })
        }
      }

      Button(this.finishing
        ? this.l10n('正在启用…', 'Enabling...')
        : (this.upgradeDomainOnly ? this.l10n('确认切换为共享域名服务', 'Switch to Shared Domain') : this.l10n('确认开始服务', 'Start Using Private Server')),
        { type: ButtonType.Capsule })
        .width('100%').height(46).fontSize(15).fontWeight(FontWeight.Bold)
        .fontColor(SURFACE).backgroundColor(this.accent)
        .enabled(!this.finishing)
        .onClick(() => this.confirmStartService())
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  build() {
    Column({ space: 12 }) {
      this.stepHeader()
      if (this.step === 1) {
        this.step1View()
      } else if (this.step === 2) {
        this.step2DnsView()
      } else if (this.step === 3) {
        this.step3DeployView()
      } else if (this.step === 4) {
        this.step4LoginView()
      } else {
        this.step5ConfirmView()
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 16, right: 16, top: 10, bottom: 28 })
  }
}
