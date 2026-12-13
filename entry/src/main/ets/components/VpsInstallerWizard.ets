import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import {
  BRIDGE_OTA_CAPABLE_KEY,
  BRIDGE_SSH_HOST_KEY,
  BRIDGE_SSH_PASSWORD_KEY,
  BRIDGE_SSH_SAVE_CREDS_KEY,
  BRIDGE_SSH_USER_KEY,
  BRIDGE_URL_KEY,
  BridgePreferences,
  readBridgeConfigFromStorage
} from '../player/BridgePreferences';
import { RemoteBridgeClient } from '../player/RemoteBridgeClient';
import {
  buildStandaloneInstallCommand,
  deployBridgeViaSsh,
  DnsCheckResult,
  extractHostFromBridgeUrl,
  normalizeDomainInput,
  parseHostAndPort,
  testVpsSshConnection,
  verifyDomainDns,
  VpsInstallOutput
} from '../player/VpsDeployService';
import { QtubeQidService } from '../qid/QtubeQidService';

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
  @StorageProp(BRIDGE_URL_KEY) private existingBridgeUrl: string = '';
  @StorageProp(BRIDGE_SSH_HOST_KEY) private savedSshHost: string = '';
  @StorageProp(BRIDGE_SSH_USER_KEY) private savedSshUser: string = 'root';
  @StorageProp(BRIDGE_SSH_PASSWORD_KEY) private savedSshPassword: string = '';
  @StorageProp(BRIDGE_SSH_SAVE_CREDS_KEY) private savedSshKeepFlag: boolean = true;
  @Prop upgradeDomainOnly: boolean = false;
  onOpenLocalLogin: () => void = () => {};
  onCompleted: (url: string, token: string, version: string, otaCapable?: boolean) => void = () => {};

  // 1 = SSH + Domain + Consent
  // 2 = DNS Setup & Live Verification (skipped when no domain)
  // 3 = Automatic SSH Deployment + Caddy HTTPS Issuance + Pull Token
  // 4 = YouTube Session Sync & QID Cloud Binding
  // 5 = Review & Confirm Start Service
  @State private step: number = 1;
  @State private hostInput: string = '';
  @State private userInput: string = 'root';
  @State private passwordInput: string = '';
  @State private domainInput: string = '';
  @State private saveSshForAutoUpgrade: boolean = true;
  @State private consentAccepted: boolean = false;
  @State private showStandaloneCmd: boolean = false;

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

  @State private loginSyncBusy: boolean = false;
  @State private loginStatusNote: string = '';
  @State private loginSyncedAccount: string = '';
  @State private loginNeedLocalWeb: boolean = false;
  @State private finishing: boolean = false;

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
  }

  private copyText(content: string, label: string): void {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, content);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        this.getUIContext().getPromptAction().showToast({ message: label });
      }).catch(() => {});
    } catch (_) {}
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
    const safeLine = clean.startsWith('QTUBE_INSTALL_RESULT=')
      ? '[qtube-installer] 已拉取服务端配置与访问密钥'
      : clean;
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

  private async proceedFromStep1(): Promise<void> {
    if (this.sshTesting) return;
    const host = this.parsedHost();
    if (!host) {
      this.sshTestOk = false;
      this.sshTestNote = this.l10n('请填写 VPS IP 地址', 'Enter your VPS IP address');
      return;
    }
    if (!this.userInput.trim() || !this.passwordInput) {
      this.sshTestOk = false;
      this.sshTestNote = this.l10n('请填写 SSH 用户名与密码', 'Enter SSH username and password');
      return;
    }
    if (this.upgradeDomainOnly && !this.cleanDomain()) {
      this.sshTestOk = false;
      this.sshTestNote = this.l10n('请填写有效的域名（例如 yt.example.com）', 'Enter a valid domain (e.g. yt.example.com)');
      return;
    }
    if (this.domainInput.trim().length > 0 && !this.cleanDomain()) {
      this.sshTestOk = false;
      this.sshTestNote = this.l10n('域名格式无效，请填写如 yt.example.com 的域名', 'Invalid domain format (e.g. yt.example.com)');
      return;
    }
    if (!this.upgradeDomainOnly && !this.consentAccepted) {
      this.sshTestOk = false;
      this.sshTestNote = this.l10n('请先勾选确认将 YouTube 会话托管到你自己的 VPS', 'Please accept the privacy disclosure first');
      return;
    }

    this.sshTesting = true;
    this.sshTestNote = this.l10n('正在验证 SSH 连通性与登录凭据…', 'Verifying SSH connection & credentials...');
    this.sshTestOk = false;
    try {
      const res = await testVpsSshConnection(this.hostInput, this.userInput, this.passwordInput);
      if (!res.ok) {
        this.sshTestOk = false;
        this.sshTestNote = res.error || this.l10n('SSH 连接失败，请检查 IP、端口、用户名和密码', 'SSH connection failed');
        return;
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
    this.deployLogs = [];
    this.deployStage = this.upgradeDomainOnly
      ? this.l10n('正在为已有 VPS 部署 Caddy 自动 HTTPS 与证书轮换…', 'Configuring Caddy automatic HTTPS on your VPS...')
      : this.l10n('正在连接 VPS 并自动部署 Qtube Bridge…', 'Connecting to VPS and deploying Qtube Bridge...');

    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const usedHost = this.hostInput.trim();
      const usedUser = this.userInput.trim() || 'root';
      const usedPassword = this.passwordInput;
      const enteredDomain = this.cleanDomain();
      this.deployedSshHost = usedHost;
      this.deployedSshUser = usedUser;
      this.deployedSshPassword = this.saveSshForAutoUpgrade ? usedPassword : '';
      const out = await deployBridgeViaSsh(
        context,
        usedHost,
        usedUser,
        usedPassword,
        enteredDomain,
        this.upgradeDomainOnly,
        (line: string) => this.appendLog(line)
      );
      // Wipe SSH password from input field right after deployment finishes
      this.passwordInput = '';

      if (!out.ok || !out.token || !out.url) {
        this.deployError = out.error || this.l10n('自动部署失败，请检查日志后重试', 'Automatic deployment failed; check logs');
        return;
      }

      // Always prefer the resolved HTTPS domain URL if domain was configured & resolved/verified
      const resolvedDomain = out.domain || (enteredDomain && (this.dnsResult?.resolved || this.upgradeDomainOnly) ? enteredDomain : '');
      let finalUrl = out.url;
      let domainHealthOk = false;
      if (resolvedDomain) {
        const httpsCandidate = 'https://' + resolvedDomain;
        domainHealthOk = await RemoteBridgeClient.checkPublicHealth(httpsCandidate);
        if (domainHealthOk || out.https || out.httpsVerified || this.dnsResult?.resolved) {
          finalUrl = httpsCandidate;
          out.url = httpsCandidate;
          out.domain = resolvedDomain;
          out.https = true;
          if (domainHealthOk) {
            out.httpsVerified = true;
          }
        }
      }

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

      this.appendLog('[Qtube] ✓ 已拉取访问令牌并保存至本机安全配置');
      if (this.upgradeDomainOnly && existingAccount) {
        this.step = 5;
      } else {
        this.step = 4;
      }
    } catch (err) {
      this.passwordInput = '';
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
      }, this.installOutput.url, this.installOutput.token);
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
    const dom = out.domain || (this.dnsResult?.resolved ? this.cleanDomain() : '');
    if (dom && (out.https || out.httpsVerified || this.httpsHealthOk || this.dnsResult?.resolved)) {
      return 'https://' + dom;
    }
    return out.url;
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
  step1View() {
    Column({ space: 14 }) {
      Column({ space: 6 }) {
        Text(this.upgradeDomainOnly
          ? this.l10n('为已有 VPS 补绑域名与自动 HTTPS', 'Upgrade Existing VPS to Domain + HTTPS')
          : this.l10n('从 0 一键部署你的私人云端服务器（VPS）', 'Guided VPS Deployment from Scratch'))
          .fontSize(16).fontWeight(FontWeight.Bold).fontColor(INK)
        Text(this.upgradeDomainOnly
          ? this.l10n('将为你的既有 VPS 增量部署 Caddy + Let\'s Encrypt 自动证书与每 60 天自动轮换，完美兼容 Cloudflare 代理保护，保留已有访问令牌、YouTube 登录态与 QID 保险库，零数据丢失。',
            'Adds Caddy + Let\'s Encrypt auto-HTTPS (Cloudflare compatible) to your existing VPS without losing your token, YouTube session, or QID vault.')
          : this.l10n('输入你的 Linux VPS SSH 信息（Debian / Ubuntu / CentOS / Rocky 等），Qtube 将自动安装 Docker、部署服务端、配置域名与 HTTPS 证书并自动拉取访问密钥。',
            'Enter your Linux VPS SSH details. Qtube automatically installs Docker, deploys the bridge, issues HTTPS certs, and configures your access token.'))
          .fontSize(13).lineHeight(19).fontColor(MUTED)
      }
      .width('100%').alignItems(HorizontalAlign.Start)
      .padding(14).borderRadius(18).backgroundColor(CARD)
      .border({ width: 0.5, color: CARD_EDGE })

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
          TextInput({ text: this.passwordInput, placeholder: this.l10n('仅用于本机直连', 'Direct SSH only') })
            .type(InputType.Password)
            .width('100%').height(42).fontColor(INK).backgroundColor(CARD).borderRadius(12)
            .onChange((v: string) => { this.passwordInput = v; })
        }.layoutWeight(1.4).alignItems(HorizontalAlign.Start)
      }.width('100%')

      Column({ space: 6 }) {
        Text(this.upgradeDomainOnly
          ? this.l10n('绑定域名（必填，用于开启自动 HTTPS）', 'Custom Domain (required for HTTPS)')
          : this.l10n('绑定域名（可选，强烈推荐开启 HTTPS 与 Cloudflare 保护）', 'Custom Domain (optional, recommended for HTTPS)'))
          .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(INK)
        TextInput({ text: this.domainInput, placeholder: '例如 yt.example.com' })
          .width('100%').height(42).fontColor(INK).backgroundColor(CARD).borderRadius(12)
          .onChange((v: string) => { this.domainInput = v; })
      }.width('100%').alignItems(HorizontalAlign.Start)

      Row({ space: 8 }) {
        Checkbox({ name: 'qtube_vps_save_ssh' })
          .select(this.saveSshForAutoUpgrade)
          .selectedColor(this.accent)
          .onChange((checked: boolean) => { this.saveSshForAutoUpgrade = checked; })
        Text(this.l10n('仅在本机保存备用 SSH 信息（v1.3.0+ 日常升级已支持免 SSH 云端 API 热更新，SSH 仅作容器依赖重建兜底，绝不经云端同步）',
          'Save fallback SSH info locally only (v1.3.0+ upgrades via Zero-SSH Cloud OTA; SSH is only for Docker rebuilds and never synced)'))
          .fontSize(12.5).lineHeight(18).fontColor(INK).layoutWeight(1)
      }
      .width('100%').padding({ left: 10, right: 10, top: 8, bottom: 8 }).borderRadius(14).backgroundColor(CARD)
      .border({ width: 0.5, color: CARD_EDGE })
      .onClick(() => { this.saveSshForAutoUpgrade = !this.saveSshForAutoUpgrade; })

      if (!this.upgradeDomainOnly) {
        Column({ space: 8 }) {
          Text(this.l10n('隐私与安全告知', 'Privacy & Security Notice')).fontSize(14).fontWeight(FontWeight.Bold).fontColor('#B26A00')
          Text(this.l10n('1. 部署完成后，你可将本机 YouTube 登录信息上传至你自己提供的这台私人 VPS，以解锁个性化首页、Shorts 与点赞/评论。\n2. 你的 SSH 凭据仅用于本机直连你自己的 VPS（勾选上方选项后仅存于本机，绝不上传第三方）。',
            '1. After deployment, you can sync your YouTube session to your own VPS for personalized Home, Shorts, likes & comments.\n2. SSH credentials connect directly from this device to your VPS and are never uploaded externally.'))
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

      Column({ space: 8 }) {
        Row() {
          Text(this.l10n('想在服务器终端自行手动部署？（无需在 App 输入密码）', 'Prefer manual terminal install? (No SSH password needed)'))
            .fontSize(13).fontColor(this.accent).layoutWeight(1)
          Text(this.showStandaloneCmd ? '▲' : '▼').fontSize(11).fontColor(MUTED)
        }
        .width('100%')
        .onClick(() => { this.showStandaloneCmd = !this.showStandaloneCmd; })

        if (this.showStandaloneCmd) {
          Text(buildStandaloneInstallCommand(this.domainInput, this.upgradeDomainOnly))
            .fontSize(12).lineHeight(18).fontColor(INK)
            .padding(10).borderRadius(10).backgroundColor(SOFT)
            .border({ width: 0.5, color: RULE })
            .width('100%')
          Button(this.l10n('复制一键部署脚本命令', 'Copy One-Click Install Command'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
            .width('100%').height(36).fontSize(13)
            .fontColor(INK).backgroundColor(SOFT)
            .onClick(() => this.copyText(
              buildStandaloneInstallCommand(this.domainInput, this.upgradeDomainOnly),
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
        Text(this.l10n('请前往你的域名服务商（如 Cloudflare、DNSPod、阿里云等）添加如下 A 记录，解析生效后点击下方开始自动签发 HTTPS 证书：',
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
        Text(this.l10n('Cloudflare 保护兼容说明', 'Cloudflare Compatibility Notes')).fontSize(13.5).fontWeight(FontWeight.Bold).fontColor(INK)
        Text(this.l10n('• 支持「仅 DNS（灰云）」直连，也支持开启「代理（橙云）」隐藏源站 IP。\n• 开启橙云代理时，Cloudflare「SSL/TLS」保持「自动」「灵活」或「完全」均可直接兼容，无需改为严格模式，不影响同域名其他业务。\n• 请确认 VPS 安全组已放行 TCP 80 与 443 端口。',
          '• Works with both DNS-only (grey cloud) and Proxied (orange cloud).\n• Compatible with Cloudflare Automatic, Flexible, and Full SSL modes.\n• Ensure TCP ports 80 & 443 are open in your VPS firewall/security group.'))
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
            ? this.l10n('正在自动部署并签发证书…', 'Deploying & Issuing Certs...')
            : (this.deployError ? this.l10n('部署未完成', 'Deployment Failed') : this.l10n('部署已完成', 'Deployment Complete')))
            .fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.deployError ? '#C54A50' : INK)
          if (this.deployStage) {
            Text(this.deployStage).fontSize(13).fontColor(MUTED)
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.width('100%')

      Text(this.l10n('首次安装会拉取 Node 与 yt-dlp 镜像，通常耗时 1–2 分钟，请保持页面在前台。',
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
        Text(this.l10n('自动上传本机已登录的 YouTube 会话', 'Upload Local YouTube Session'))
          .fontSize(14.5).fontWeight(FontWeight.Bold).fontColor(INK)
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
          ? this.l10n('✓ 域名 HTTPS 与证书自动轮换已就绪', '✓ Domain HTTPS & Auto-Renewal Ready')
          : this.l10n('✓ 你的私人云端服务器已部署完成', '✓ Private Cloud Bridge Ready'))
          .fontSize(17).fontWeight(FontWeight.Bold).fontColor('#188038')
        Text(this.l10n('请确认以下连接信息，点击下方按钮立即启用云端双引擎并结束引导：',
          'Review your connection details and tap below to activate Cloud Dual-Engine:'))
          .fontSize(13).fontColor(MUTED)
      }.width('100%').alignItems(HorizontalAlign.Start)

      if (this.installOutput) {
        Column({ space: 10 }) {
          Row() {
            Text(this.l10n('服务地址', 'Server URL')).fontSize(13).fontColor(MUTED).width(78)
            Text(this.resolvedFinalUrl()).fontSize(14).fontWeight(FontWeight.Bold).fontColor(INK).layoutWeight(1)
          }.width('100%')
          Divider().color(RULE)
          Row() {
            Text(this.l10n('HTTPS 证书', 'HTTPS Cert')).fontSize(13).fontColor(MUTED).width(78)
            Text(this.installOutput.https
              ? (this.httpsHealthOk || this.installOutput.httpsVerified
                ? this.l10n('✓ Let\'s Encrypt 已签发（自动轮换）', '✓ Let\'s Encrypt Issued (Auto-renew)')
                : this.l10n('已配置自动签发与轮换（等待 DNS/安全组生效）', 'Configured (waiting for DNS/firewall)'))
              : this.l10n('纯 IP 模式（后续可随时补绑域名 HTTPS）', 'IP-only mode (can add HTTPS later)'))
              .fontSize(13).fontColor(this.installOutput.https ? '#188038' : MUTED).layoutWeight(1)
          }.width('100%')
          Divider().color(RULE)
          Row() {
            Text(this.l10n('访问令牌', 'Token')).fontSize(13).fontColor(MUTED).width(78)
            Text(this.installOutput.token.slice(0, 10) + '••••••' + this.installOutput.token.slice(-4))
              .fontSize(13).fontColor(INK).layoutWeight(1)
            Button(this.l10n('复制备份', 'Copy'), { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.TEXTUAL })
              .height(28).fontSize(12).fontColor(INK).backgroundColor(SOFT)
              .onClick(() => this.copyText(this.installOutput!.token, this.l10n('已复制访问令牌', 'Token copied')))
          }.width('100%').alignItems(VerticalAlign.Center)
          if (this.loginSyncedAccount) {
            Divider().color(RULE)
            Row() {
              Text(this.l10n('YouTube 账号', 'YouTube')).fontSize(13).fontColor(MUTED).width(78)
              Text(this.loginSyncedAccount).fontSize(14).fontWeight(FontWeight.Medium).fontColor('#188038').layoutWeight(1)
            }.width('100%')
          }
        }
        .width('100%').padding(14).borderRadius(18).backgroundColor(CARD)
        .border({ width: 0.5, color: CARD_EDGE })
      }

      Button(this.finishing
        ? this.l10n('正在启用…', 'Enabling...')
        : (this.upgradeDomainOnly ? this.l10n('确认切换为 HTTPS 域名服务', 'Switch to HTTPS Domain') : this.l10n('确认开始服务', 'Start Using Private Server')),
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
