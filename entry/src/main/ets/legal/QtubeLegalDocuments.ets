export type LegalDocId = 'privacy' | 'terms';

export class LegalSection {
  readonly title: string;
  readonly body: string;

  constructor(title: string, body: string) {
    this.title = title;
    this.body = body;
  }
}

export const QTUBE_LEGAL_VERSION: string = '2026-12-13';

function isChineseLocale(locale: string): boolean {
  return (locale || '').toLowerCase().startsWith('zh');
}

export function qtubeLegalTitle(docId: LegalDocId, locale: string): string {
  if (isChineseLocale(locale)) {
    return docId === 'privacy' ? '隐私条款' : '使用条款';
  }
  return docId === 'privacy' ? 'Privacy Policy' : 'Terms of Use';
}

export function qtubeLegalSubtitle(locale: string): string {
  if (isChineseLocale(locale)) {
    return `Qtube · CEX LIMITED（香港） · 更新日期：${QTUBE_LEGAL_VERSION}`;
  }
  return `Qtube · CEX LIMITED (Hong Kong) · Updated ${QTUBE_LEGAL_VERSION}`;
}

export function qtubeLegalSections(docId: LegalDocId, locale: string): LegalSection[] {
  if (isChineseLocale(locale)) {
    if (docId === 'privacy') {
      return [
        new LegalSection(
          '1. 适用范围与运营主体',
          'Qtube 是由 CEX LIMITED（香港）提供的第三方鸿蒙 YouTube 客户端。应用支持本地原生播放、QID 统一通行证登录以及可选的自建私人中继服务器（VPS Bridge）。本条款说明 Qtube 如何处理你的信息以及你可以作出的选择。'
        ),
        new LegalSection(
          '2. 与 YouTube 和 Google 服务的通信',
          '当你浏览首页、搜索视频、查看评论或播放媒体时，设备会向 YouTube 及 Google 相关服务发起请求，服务提供方可接收搜索内容、视频标识及网络地址等请求信息。若你在应用内选择登录 Google / YouTube 账号，登录过程在系统 ArkWeb 中直接提交给 Google，会话 Cookie 仅保存在设备本地，相关服务侧数据处理适用 Google 隐私政策（policies.google.com/privacy）。'
        ),
        new LegalSection(
          '3. QID 统一认证与云端配置保险库',
          '你可以选择登录 QID（account.qabc.net）以同步账号身份与云端服务器配置。授权后，Qtube 仅获取你的 QID 基本资料（用户标识、昵称、邮箱、头像）用于展示与绑定验证。若你主动使用 QID 云主机托管或跨端一键部署功能，你的服务器连接信息与服务访问令牌会在端侧采用 AES-256-GCM 加密后存储于 QID 保险库，且仅你本人账号可解密读取。'
        ),
        new LegalSection(
          '4. 可选私人中继服务器（VPS Bridge）',
          '如果你选择配置或一键部署个人中继服务器，相关的播放解析、域名反代与凭据同步请求仅发往你指定的自有服务器地址。CEX LIMITED 不运营你的私人中继节点，不会向开发者服务器上传你的 YouTube 密码、网站 Cookie 或观看历史。'
        ),
        new LegalSection(
          '5. 设备本地存储与鸿蒙系统能力',
          '观看进度、首页与评论缓存、下载视频、外观与播放设置均保存在应用私有存储中。当你使用后台播放、画中画或跨设备接续功能时，应用会向鸿蒙系统提供当前媒体的标题、封面与播放进度，用于媒体控制中心、锁屏显示与窗口接续。'
        ),
        new LegalSection(
          '6. 数据管理、删除与联系我们',
          '你可以随时在“我的”页面退出 QID 或 YouTube 登录、清理首页缓存、删除已下载视频，或通过鸿蒙系统设置清除应用本地数据与卸载应用。如需行使隐私权利或咨询本条款，请联系 CEX LIMITED：legal@cexplus.com（请勿在邮件中发送密码、令牌或 Cookie）。'
        )
      ];
    }
    return [
      new LegalSection(
        '1. 接受条款与独立声明',
        '开始使用 Qtube 即表示你已阅读并同意本使用条款及《隐私条款》。Qtube 为独立第三方客户端，与 YouTube 或 Google LLC 无官方隶属或代理关系。使用 YouTube 平台内容与账号功能时，请同时遵守 YouTube 服务条款（youtube.com/t/terms）及社区准则。'
      ),
      new LegalSection(
        '2. 合法合规使用',
        '你应遵守所在司法管辖区的适用法律法规，仅使用你有权访问的 QID 通行证、Google 账号及自有服务器资源。在浏览、下载、缓存或分享任何内容时，请尊重内容创作者的著作权、商标权及其他合法权益。'
      ),
      new LegalSection(
        '3. QID 账户与自建服务器责任',
        '请妥善保管你的 QID 登录状态、私人服务器 SSH 凭据及访问令牌。通过自有服务器部署的网关域名、HTTPS 证书与流量转发完全归属于你个人控制，你需对自有服务器的合规运行与安全维护自行负责。'
      ),
      new LegalSection(
        '4. 服务可用性与免责说明',
        'Qtube 按“现状”提供。部分播放、检索或同步能力依赖网络连接、鸿蒙系统特性、YouTube 接口策略及你自建服务器的可用性；若因第三方接口变更或网络原因导致部分功能暂时不可用，我们将尽力适配但不构成不间断服务保证。'
      ),
      new LegalSection(
        '5. 条款更新与终止使用',
        '你可以随时退出账户、清除数据或卸载 Qtube 停止使用。我们可能随功能演进更新本条款，更新后可在应用“我的 → 应用信息”中随时查阅。本条款不影响适用法律赋予你的强制性消费者权利。法律与支持联系：legal@cexplus.com。'
      )
    ];
  }

  if (docId === 'privacy') {
    return [
      new LegalSection(
        '1. Scope & Operator',
        'Qtube is a third-party YouTube client for HarmonyOS published by CEX LIMITED (Hong Kong). It supports local native playback, QID unified sign-in, and an optional self-hosted VPS Bridge. This policy explains what information Qtube handles and the choices available to you.'
      ),
      new LegalSection(
        '2. YouTube & Google Requests',
        'When you browse, search, read comments, or play videos, your device sends requests to YouTube and related Google services, which may receive search queries, video identifiers, and your network address. If you sign in to a Google/YouTube account inside Qtube, credentials are submitted directly to Google inside ArkWeb and session cookies stay on your device under the Google Privacy Policy (policies.google.com/privacy).'
      ),
      new LegalSection(
        '3. QID Sign-In & Encrypted Cloud Vault',
        'You may sign in with QID (account.qabc.net) to identify your account and sync server deployments across devices. Qtube retrieves your basic QID profile (user ID, display name, email, and avatar). If you use QID Cloud Vault to store private server details or app tokens, credentials are encrypted with AES-256-GCM before storage and can only be decrypted by your own QID account.'
      ),
      new LegalSection(
        '4. Optional Self-Hosted VPS Bridge',
        'If you configure or deploy a private VPS Bridge, playback and credential-sync requests go only to the server address you control. CEX LIMITED does not operate your private bridge and does not collect your YouTube password, cookies, or watch history on developer servers.'
      ),
      new LegalSection(
        '5. Local Storage & HarmonyOS Features',
        'Playback progress, feed and comment caches, downloaded videos, and preferences are stored in private on-device app storage. When background playback, picture-in-picture, or cross-device continuation is active, Qtube shares the current title, artwork, and playback position with HarmonyOS system controls.'
      ),
      new LegalSection(
        '6. Managing Data & Contact',
        'You can sign out of QID or YouTube, clear caches, delete downloads, or clear app storage / uninstall Qtube via HarmonyOS settings at any time. For privacy inquiries or rights requests, contact CEX LIMITED at legal@cexplus.com (never include passwords, tokens, or cookies in email).'
      )
    ];
  }
  return [
    new LegalSection(
      '1. Acceptance & Independence',
      'By using Qtube, you agree to these Terms of Use and acknowledge our Privacy Policy. Qtube is an independent third-party client and is not affiliated with or endorsed by YouTube or Google LLC. Your use of YouTube services remains subject to the YouTube Terms of Service (youtube.com/t/terms).'
    ),
    new LegalSection(
      '2. Acceptable Use',
      'You agree to comply with applicable laws and use only QID accounts, Google accounts, and servers you are authorized to access. Respect copyright, intellectual property, and privacy rights when viewing, downloading, or sharing content.'
    ),
    new LegalSection(
      '3. QID Account & Self-Hosted Servers',
      'You are responsible for safeguarding your QID session, private server credentials, and bridge access tokens. Domains, TLS certificates, and traffic routed through any self-hosted server you deploy are operated under your own control and responsibility.'
    ),
    new LegalSection(
      '4. Availability & Disclaimer',
      'Qtube is provided on an "as is" basis. Certain playback, search, or sync features depend on network conditions, HarmonyOS capabilities, third-party YouTube interfaces, and your own server infrastructure, and may be temporarily affected by upstream changes.'
    ),
    new LegalSection(
      '5. Updates & Termination',
      'You may stop using Qtube at any time by signing out or uninstalling the app. Updated terms remain accessible inside Settings -> About. These terms do not limit mandatory rights granted under applicable law. Contact: legal@cexplus.com.'
    )
  ];
}
