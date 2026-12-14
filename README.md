# Qtube

<img src="AppScope/resources/base/media/qtube_icon.png" alt="Qtube 图标" width="96">

Qtube 是面向 **HarmonyOS NEXT（API 24–26）** 手机、平板、智慧屏/车机超级桌面与 PC / 2in1 设备的开源原生视频客户端。基于 **ArkUI + C++ 原生影音引擎（libmpv）+ 本地 / 私人云端双引擎架构** 构建，支持推荐流、分类筛选、频道、搜索、分层评论与点赞/订阅互动、Shorts 连续预加载与后台/画中画连播、24 款液态玻璃应用图标与 14 种界面语言。

> 最新安装包下载：[GitHub Releases](https://github.com/llnode/Qtube/releases/latest)

## 核心特性

### 1. 超级功能：双引擎模式（本地原生极速引擎 + 私人云端中继 VPS）
- **本地原生极速引擎（0 后台 WebView）**：不启用云端 VPS 时同样 0 后台抓取网页，端侧 ArkTS 原生 InnerTube HTTP（完整支持首页/分类/Shorts/搜索/订阅/频道/评论/互动与下拉翻页）+ 端侧 `WEB_CREATOR + libqtube_live_solver.so`（EJS）与 `IOS / VISIONOS / ANDROID_VR / TVHTML5` 多客户端直连解析 + 本地 `127.0.0.1` 有界分片回环代理（含直播 HLS 裁剪与 12 MB RAM 首片缓存），无 VPS 亦可获得极速秒开与 Shorts 滑动窗口预加载体验。
- **私人云端中继 VPS**：启用私人云端中继（配套 [`qtube-bridge v1.3.7`](bridge/README.md)，基于 `node:22-alpine` 精简镜像，支持 512 MB 起步 VPS 自适应内存配额、自动 Swap 保护、同 QID 多终端子令牌授权、共享域名 `/qtube/` 挂载与 Q-Cloud Web 后台、频道详情页与直播 HLS 毫秒级解析）后，首页推荐、分类切换、Shorts、搜索联想与结果、频道/订阅/历史/播放列表、评论与回复、点赞/点踩/订阅/发评及点播/直播流全部走自有 VPS，手机端无需常驻代理。
- **极速秒开流解析与首片内存预热**：服务端内置多客户端直连解析链（登录态 `WEB_CREATOR` + 免登录 `IOS` + `TVHTML5`，最后串行兜底 `yt-dlp`）与流式 HTTP Range / HLS 代理、RAM 首片预热，普通视频与首条 Shorts 冷启动毫秒级起播，清晰度切换无缝不断流。
- **用户自定义域名共享部署 + 7 天旧版兼容 + QID 加密云主机托管**：登录 QID 后自动同步已在其他 Q 系列应用托管的 VPS 与自定义域名（AES-256-GCM 加密存储），无需重填 IP/密码/域名即可一键部署至 `https://<用户自定义域名>/qtube/` 并自动在 `https://<用户自定义域名>/` 启用 QID Web 管理后台；同时自动迁移旧版单应用 Caddy 并保留 7 天根路径兼容，完美兼容已保存旧根路径 `https://<域名>` 配置的客户端。
- **免 SSH 云端 API 热更新（OTA）**：`qtube-bridge v1.3.0+` 内置 `bootstrap.mjs` 守护与 `POST /api/v1/system/upgrade`，App 更新打开后自动检测版本并通过加密接口推送代码包，完成路径安全检查、依赖校验、全量语法预检与 ~2 秒无感热重启（异常 8 秒内自动回滚）。
- **QID 云端加密凭据库 & 免登录模式**：支持本地登录 YouTube 后一键上传加密凭据并绑定 QID，多端登录同一 QID 即可免手动填写令牌一键拉取凭据与云端账号列表（`GET /api/v1/qid/accounts`）；未登录 YouTube 时亦可通过云端免登录模式完整浏览首页、Shorts、搜索与秒开播放。

### 2. 影音体验与 Shorts 连续播放
- **libmpv 原生播放内核**：接入 HarmonyOS `XComponent`，支持清晰度无缝切换、后台播放、系统媒体播控（AVSession）、自动续播下一个、画中画（PiP）与本地离线下载。
- **Shorts 激进预加载与 20 条滚动进度记忆**：按网络环境自动滚动预加载 5–10 条 Shorts（播完一条同步补预加载一条），冷开首条自动让路抢占带宽；后台/画中画支持连续自动播下一条，回前台极速复画，上下滑动切回最近 20 条内视频自动恢复上次播放进度。

### 3. 多形态与系统融合
- **HarmonyOS PC / 2in1 沉浸式无边框标题栏融合**：右上角系统三键避让、左侧边栏常驻、子页无整屏右滑动画。
- **手机 / 平板 / 超级桌面自适应**：自动识别本机屏幕、无线投屏与超级桌面，避免录屏误横屏。
- **设置与「我的」页统一视觉**：全量对齐现代分组卡片质感、顶部与底部安全区状态栏融合、24 款离线可切换桌面图标与深浅色主题自适应。

## 快速部署私人云端中继（可选）

可在 Qtube 内 **「我的 → 私人服务器与云端同步 → 从 0 一键部署私人 VPS」** 图形化完成，或在任意 Linux VPS 终端运行：

```bash
# 带域名与自动 HTTPS（推荐，兼容 Cloudflare 灰云/橙云及同机已有 Caddy）
curl -fsSL https://raw.githubusercontent.com/llnode/Qtube/main/bridge/install.sh | sudo bash -s -- --domain yt.example.com

# 纯 IP 模式（默认端口 8788，后续可随时 --upgrade-domain 无损补绑域名）
curl -fsSL https://raw.githubusercontent.com/llnode/Qtube/main/bridge/install.sh | sudo bash

# 无损原地升级服务端 API（保留域名、HTTPS、Token、YouTube 登录态与 QID 保险库）
curl -fsSL https://raw.githubusercontent.com/llnode/Qtube/main/bridge/install.sh | sudo bash -s -- --upgrade-service
```

更多接口与部署说明见 [bridge/README.md](bridge/README.md)。

## 构建

使用支持 HarmonyOS SDK 26.0.0 的 DevEco Studio 或 HarmonyOS Command Line Tools（原生依赖面向 `arm64-v8a`）。在项目根目录运行：

```sh
./tools/fetch-mpv.sh
./bridge/pack-bundle.sh
ohpm install --all
hvigorw assembleHap --mode module -p product=default -p buildMode=release --no-daemon
```

构建产物输出至 `entry/build/default/outputs/default/entry-default-unsigned.hap`。统一构建目标为 API 26，最低兼容 API 24。真机安装前请使用个人签名证书签名。

## 许可证与鸣谢

Qtube 源代码采用 [GNU GPL v3.0](LICENSE)。播放器依赖、libssh2/mbedTLS 和图标的来源见 [第三方声明](THIRD_PARTY_NOTICES.md)。Qtube 是独立项目。YouTube 及 YouTube Premium 的商标归各自权利人所有。

[隐私政策 / Privacy Policy](docs/privacy.md)
