import { tr, trf } from '../i18n/UiLanguage';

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

export function qtubeLegalTitle(docId: LegalDocId, locale: string): string {
  return tr(docId === 'privacy' ? '隐私条款' : '使用条款', locale);
}

export function qtubeLegalSubtitle(locale: string): string {
  return trf('Qtube · CEX LIMITED（香港） · 更新日期：{0}', [QTUBE_LEGAL_VERSION], locale);
}

export function qtubeLegalSections(docId: LegalDocId, locale: string): LegalSection[] {
  if (docId === 'privacy') {
    return [
      new LegalSection(
        tr('1. 适用范围与运营主体', locale),
        tr('Qtube 是由 CEX LIMITED（香港）提供的第三方鸿蒙 YouTube 客户端。应用支持本地原生播放、QID 统一通行证登录以及可选的自托管 qCloud 私有云服务。本条款说明 Qtube 如何处理你的信息以及你可以作出的选择。', locale)
      ),
      new LegalSection(
        tr('2. 与 YouTube 和 Google 服务的通信', locale),
        tr('当你浏览首页、搜索视频、查看评论或播放媒体时，设备会向 YouTube 及 Google 相关服务发起请求，服务提供方可接收搜索内容、视频标识及网络地址等请求信息。若你在应用内选择登录 Google / YouTube 账号，登录过程在系统 ArkWeb 中直接提交给 Google，会话 Cookie 仅保存在设备本地，相关服务侧数据处理适用 Google 隐私政策（policies.google.com/privacy）。', locale)
      ),
      new LegalSection(
        tr('3. QID 统一认证与云端配置保险库', locale),
        tr('你可以选择登录 QID（account.qabc.net）以同步账号身份与云端服务器配置。授权后，Qtube 仅获取你的 QID 基本资料（用户标识、昵称、邮箱、头像）用于展示与绑定验证。若你主动使用 QID 云主机托管或跨端一键部署功能，你的服务器连接信息与服务访问令牌会在端侧采用 AES-256-GCM 加密后存储于 QID 保险库，且仅你本人账号可解密读取。', locale)
      ),
      new LegalSection(
        tr('4. 可选 qCloud 私有云服务', locale),
        tr('如果你选择配置或一键部署个人 qCloud 节点，相关的播放解析、域名反代与凭据同步请求仅发往你指定的自有服务器地址。CEX LIMITED 不运营你的 qCloud 节点，不会向开发者服务器上传你的 YouTube 密码、网站 Cookie 或观看历史。', locale)
      ),
      new LegalSection(
        tr('5. 设备本地存储与鸿蒙系统能力', locale),
        tr('观看进度、首页与评论缓存、下载视频、外观与播放设置均保存在应用私有存储中。当你使用后台播放、画中画或跨设备接续功能时，应用会向鸿蒙系统提供当前媒体的标题、封面与播放进度，用于媒体控制中心、锁屏显示与窗口接续。', locale)
      ),
      new LegalSection(
        tr('6. 数据管理、删除与联系我们', locale),
        tr('你可以随时在“我的”页面退出 QID 或 YouTube 登录、清理首页缓存、删除已下载视频，或通过鸿蒙系统设置清除应用本地数据与卸载应用。如需行使隐私权利或咨询本条款，请联系 CEX LIMITED：legal@cexplus.com（请勿在邮件中发送密码、令牌或 Cookie）。', locale)
      )
    ];
  }
  return [
    new LegalSection(
      tr('1. 接受条款与独立声明', locale),
      tr('开始使用 Qtube 即表示你已阅读并同意本使用条款及《隐私条款》。Qtube 为独立第三方客户端，与 YouTube 或 Google LLC 无官方隶属或代理关系。使用 YouTube 平台内容与账号功能时，请同时遵守 YouTube 服务条款（youtube.com/t/terms）及社区准则。', locale)
    ),
    new LegalSection(
      tr('2. 合法合规使用', locale),
      tr('你应遵守所在司法管辖区的适用法律法规，仅使用你有权访问的 QID 通行证、Google 账号及自有服务器资源。在浏览、下载、缓存或分享任何内容时，请尊重内容创作者的著作权、商标权及其他合法权益。', locale)
    ),
    new LegalSection(
      tr('3. QID 账户与自建服务器责任', locale),
      tr('请妥善保管你的 QID 登录状态、qCloud 节点 SSH 凭据及访问令牌。通过自有服务器部署的网关域名、HTTPS 证书与流量转发完全归属于你个人控制，你需对自有服务器的合规运行与安全维护自行负责。', locale)
    ),
    new LegalSection(
      tr('4. 服务可用性与免责说明', locale),
      tr('Qtube 按“现状”提供。部分播放、检索或同步能力依赖网络连接、鸿蒙系统特性、YouTube 接口策略及你自建服务器的可用性；若因第三方接口变更或网络原因导致部分功能暂时不可用，我们将尽力适配但不构成不间断服务保证。', locale)
    ),
    new LegalSection(
      tr('5. 条款更新与终止使用', locale),
      tr('你可以随时退出账户、清除数据或卸载 Qtube 停止使用。我们可能随功能演进更新本条款，更新后可在应用“我的 → 应用信息”中随时查阅。本条款不影响适用法律赋予你的强制性消费者权利。法律与支持联系：legal@cexplus.com。', locale)
    )
  ];
}
