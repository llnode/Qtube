#!/usr/bin/env bash
# Qtube Personal Cloud Bridge — App-Managed Deployer, Domain HTTPS & Lossless Service Upgrader
# Executed exclusively by the Qtube App (via SSH / QID Cloud Server) using an uploaded --bundle archive.
# Builds the container image inside an ephemeral temporary directory and removes all source/build artifacts
# from the host immediately after build so only runtime compose/Caddy orchestration and /data remain.

set -euo pipefail

INSTALL_DIR="${INSTALL_DIR:-/opt/qtube-bridge}"
IMAGE_TAG="${QTUBE_IMAGE_TAG:-qtube-bridge:local}"
DOMAIN=""
PORT="8788"
PORT_SET="0"
UPGRADE_DOMAIN="0"
UPGRADE_SERVICE="0"
NON_INTERACTIVE="1"
APP_MANAGED="0"
BUNDLE_PATH=""
BUILD_DIR=""
SUDO=""
INSTALLED_VERSION=""
KEEP_HTTP_PORT="0"
SHARED_GATEWAY="0"
SHARED_GATEWAY_SET="0"
LEGACY_STANDALONE_CADDY="0"
PATH_PREFIX="/qtube"
PATH_PREFIX_SET="0"
HUB_CLIENT_ID=""
HUB_OWNER_SUB=""
HUB_SECRET=""
QID_ISSUER="${QID_ISSUER:-https://account.qabc.net}"
LEGACY_ROOT_COMPAT="auto"
LEGACY_DAYS="7"
GATEWAY_INSTALLER_URL="${QCLOUD_GATEWAY_INSTALLER_URL:-https://mart.qabc.net/qcloud/install-gateway.sh}"

log()  { printf '[qtube-installer] %s\n' "$*"; }
step() { printf '[qtube-installer][STEP] %s\n' "$*"; }
warn() { printf '[qtube-installer][WARN] %s\n' "$*" >&2; }
fail() { printf '[qtube-installer][ERROR] %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --domain|-d)
      DOMAIN="${2:-}"
      shift 2
      ;;
    --port|-p)
      PORT="${2:-8788}"
      PORT_SET="1"
      shift 2
      ;;
    --dir)
      INSTALL_DIR="${2:-/opt/qtube-bridge}"
      shift 2
      ;;
    --bundle)
      BUNDLE_PATH="${2:-}"
      shift 2
      ;;
    --app-managed)
      APP_MANAGED="1"
      NON_INTERACTIVE="1"
      shift
      ;;
    --shared-gateway)
      SHARED_GATEWAY="1"
      SHARED_GATEWAY_SET="1"
      shift
      ;;
    --legacy-standalone-caddy)
      LEGACY_STANDALONE_CADDY="1"
      SHARED_GATEWAY="0"
      shift
      ;;
    --path-prefix)
      PATH_PREFIX="${2:-/qtube}"
      PATH_PREFIX_SET="1"
      shift 2
      ;;
    --hub-client-id)
      HUB_CLIENT_ID="${2:-}"
      shift 2
      ;;
    --hub-owner-sub)
      HUB_OWNER_SUB="${2:-}"
      shift 2
      ;;
    --hub-secret)
      HUB_SECRET="${2:-}"
      shift 2
      ;;
    --qid-issuer)
      QID_ISSUER="${2:-https://account.qabc.net}"
      shift 2
      ;;
    --legacy-root-compat)
      LEGACY_ROOT_COMPAT="${2:-auto}"
      shift 2
      ;;
    --legacy-days)
      LEGACY_DAYS="${2:-7}"
      shift 2
      ;;
    --upgrade-domain|--enable-https)
      UPGRADE_DOMAIN="1"
      shift
      ;;
    --upgrade-service|--upgrade)
      UPGRADE_SERVICE="1"
      NON_INTERACTIVE="1"
      shift
      ;;
    --keep-http-port)
      KEEP_HTTP_PORT="1"
      shift
      ;;
    --non-interactive|-y)
      NON_INTERACTIVE="1"
      shift
      ;;
    --help|-h)
      cat <<'USAGE'
Qtube Bridge App 托管部署、HTTPS 域名补绑与 API 无损升级程序（仅供 Qtube App 内调用）

用法:
  bash install.sh --app-managed --bundle <tar.gz> [选项]

选项:
  --app-managed                由 Qtube App 一键部署向导托管调用（必需）
  --bundle <tar.gz>            Qtube App 上传的部署包路径（必需，构建后自动清除）
  --domain, -d <域名>          绑定域名并开启 Caddy 自动 HTTPS（Let's Encrypt 自动签发与轮换，支持 Cloudflare 代理）
  --shared-gateway             接入 Q-Cloud 统一共享域名网关（挂载至 https://<域名>/qtube 并启用根路径 Web 后台）
  --legacy-standalone-caddy    强制使用旧版独立 qtube-caddy 模式
  --path-prefix <前缀>         共享网关挂载子路径（默认 /qtube）
  --hub-client-id <id>         Q-Cloud Hub OIDC 客户端 ID（传入 --domain 与此项时自动启用共享网关模式）
  --hub-owner-sub <sub>        Q-Cloud Hub 拥有者 QID sub
  --hub-secret <secret>        Q-Cloud Hub 会话密钥
  --qid-issuer <url>           QID 认证中心地址（默认 https://account.qabc.net）
  --legacy-root-compat <mode>  7 天老版本根路径兼容开关：auto|on|off（默认 auto）
  --legacy-days <天数>         老版本根路径兼容保留天数（默认 7）
  --upgrade-domain             为已部署的 IP 模式 VPS 补绑域名与 HTTPS（保留已有 Token、YouTube 登录态与 QID 保险库）
  --upgrade-service            无损原地升级服务端 API 至最新版（保留现有域名/HTTPS、Token、登录态与缓存）
  --port, -p <端口>            HTTP 监听端口（仅未绑域名时对外暴露，默认 8788）
  --keep-http-port             开启 HTTPS 时仍保留 8788 端口对外可访问（默认仅绑定 127.0.0.1）
  --non-interactive, -y        非交互模式
USAGE
      exit 0
      ;;
    *)
      warn "忽略未知参数: $1"
      shift
      ;;
  esac
done

normalize_domain() {
  local raw="$1"
  raw="$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]' | sed -E 's#^https?://##; s#/.*$##; s/:.*$//; s/^[[:space:]]+//; s/[[:space:]]+$//; s/\.$//')"
  if [ -z "$raw" ]; then
    printf ''
    return 0
  fi
  if ! printf '%s' "$raw" | grep -Eq '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$'; then
    fail "域名格式无效: $raw"
  fi
  printf '%s' "$raw"
}

normalize_prefix() {
  local raw="$1"
  raw="$(printf '%s' "$raw" | sed -E 's#^[[:space:]]+##; s#[[:space:]]+$##; s#^/+##; s#/+$##')"
  if [ -z "$raw" ]; then
    printf '/qtube'
    return 0
  fi
  if ! printf '%s' "$raw" | grep -Eq '^[a-zA-Z0-9_-]{1,32}$'; then
    fail "子路径前缀无效: $raw"
  fi
  printf '/%s' "$raw"
}

DOMAIN="$(normalize_domain "$DOMAIN")"
PATH_PREFIX="$(normalize_prefix "$PATH_PREFIX")"
QID_ISSUER="$(printf '%s' "$QID_ISSUER" | sed -E 's#^[[:space:]]+##; s#[[:space:]]+$##; s#/+$##')"
[ -z "$QID_ISSUER" ] && QID_ISSUER="https://account.qabc.net"

case "$LEGACY_ROOT_COMPAT" in
  auto|on|off) ;;
  *) fail "--legacy-root-compat 仅支持 auto|on|off: $LEGACY_ROOT_COMPAT" ;;
esac

if ! printf '%s' "$LEGACY_DAYS" | grep -Eq '^[0-9]{1,2}$' || [ "$LEGACY_DAYS" -lt 1 ] || [ "$LEGACY_DAYS" -gt 90 ]; then
  fail "--legacy-days 须为 1-90 的整数: $LEGACY_DAYS"
fi

if ! printf '%s' "$PORT" | grep -Eq '^[0-9]{2,5}$' || [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
  fail "端口号无效: $PORT"
fi

if [ "${QTUBE_ALLOW_MANUAL_INSTALL:-0}" != "1" ]; then
  if [ "$APP_MANAGED" != "1" ] || [ -z "$BUNDLE_PATH" ] || [ ! -s "$BUNDLE_PATH" ]; then
    fail "Qtube Bridge 仅支持通过 Qtube App 内「一键部署 / 升级」执行，不支持独立终端脚本安装。"
  fi
elif [ -z "$BUNDLE_PATH" ] || [ ! -s "$BUNDLE_PATH" ]; then
  fail "缺少部署包文件（--bundle），请通过 Qtube App 重新发起一键部署或升级。"
fi

if [ "$(id -u)" -ne 0 ]; then
  if command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
  else
    fail "需要 root 权限或 sudo 才能安装 Docker 与部署服务。"
  fi
else
  SUDO=""
fi

cleanup_ephemeral() {
  if [ -n "$BUILD_DIR" ] && [ -d "$BUILD_DIR" ]; then
    $SUDO rm -rf "$BUILD_DIR" >/dev/null 2>&1 || rm -rf "$BUILD_DIR" >/dev/null 2>&1 || true
  fi
  if [ "$APP_MANAGED" = "1" ] && [ -n "$BUNDLE_PATH" ] && [ -f "$BUNDLE_PATH" ] && [ "${QTUBE_KEEP_BUNDLE:-0}" != "1" ]; then
    $SUDO rm -f "$BUNDLE_PATH" >/dev/null 2>&1 || rm -f "$BUNDLE_PATH" >/dev/null 2>&1 || true
  fi
}
trap cleanup_ephemeral EXIT

if [ "$UPGRADE_DOMAIN" = "1" ] && [ -z "$DOMAIN" ]; then
  fail "补绑 HTTPS 必须通过 --domain 指定域名。"
fi

step "1/6 检查运行环境与基础工具"
detect_public_ip() {
  local ip=""
  for svc in "https://api.ipify.org" "https://ifconfig.me/ip" "https://ipv4.icanhazip.com"; do
    ip="$(curl -4 -fsSL --max-time 5 "$svc" 2>/dev/null | tr -d '[:space:]' || true)"
    if printf '%s' "$ip" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
      printf '%s' "$ip"
      return 0
    fi
  done
  hostname -I 2>/dev/null | awk '{print $1}' || true
}

ensure_curl_tar() {
  if command -v curl >/dev/null 2>&1 && command -v tar >/dev/null 2>&1; then
    return 0
  fi
  if command -v apt-get >/dev/null 2>&1; then
    $SUDO apt-get update -qq
    $SUDO apt-get install -y -qq curl tar ca-certificates openssl
  elif command -v dnf >/dev/null 2>&1; then
    $SUDO dnf install -y -q curl tar ca-certificates openssl
  elif command -v yum >/dev/null 2>&1; then
    $SUDO yum install -y -q curl tar ca-certificates openssl
  elif command -v apk >/dev/null 2>&1; then
    $SUDO apk add --no-cache curl tar ca-certificates openssl bash
  fi
}
ensure_curl_tar

detect_host_mem_mb() {
  local kb=""
  if [ -r /proc/meminfo ]; then
    kb="$(awk '/^MemTotal:/ { print $2; exit }' /proc/meminfo 2>/dev/null || true)"
  fi
  if printf '%s' "$kb" | grep -Eq '^[0-9]+$' && [ "$kb" -gt 0 ]; then
    printf '%s' "$((kb / 1024))"
  else
    printf '2048'
  fi
}

detect_host_swap_mb() {
  local kb=""
  if [ -r /proc/meminfo ]; then
    kb="$(awk '/^SwapTotal:/ { print $2; exit }' /proc/meminfo 2>/dev/null || true)"
  fi
  if printf '%s' "$kb" | grep -Eq '^[0-9]+$' && [ "$kb" -gt 0 ]; then
    printf '%s' "$((kb / 1024))"
  else
    printf '0'
  fi
}

ensure_low_mem_swap() {
  local mem_mb="$1"
  if [ "$mem_mb" -ge 900 ]; then
    return 0
  fi
  local swap_mb=""
  swap_mb="$(detect_host_swap_mb)"
  if [ "$swap_mb" -ge 512 ]; then
    log "检测到小内存主机（${mem_mb} MiB），已有 ${swap_mb} MiB Swap 保护，跳过自动创建。"
    return 0
  fi
  if ! command -v mkswap >/dev/null 2>&1 || ! command -v swapon >/dev/null 2>&1; then
    warn "检测到小内存主机（${mem_mb} MiB）且缺少 mkswap/swapon 工具，跳过自动创建 Swap；若构建 OOM 请先手动配置 1 GiB Swap。"
    return 0
  fi
  local avail_mb=""
  avail_mb="$(df -Pm / 2>/dev/null | awk 'NR==2 { print $4 }' || true)"
  if ! printf '%s' "$avail_mb" | grep -Eq '^[0-9]+$' || [ "$avail_mb" -lt 2560 ]; then
    warn "检测到小内存主机（${mem_mb} MiB），但根分区可用空间不足 2.5 GiB（当前 ${avail_mb:-0} MiB），为安全起见跳过自动创建 1 GiB Swap。"
    return 0
  fi
  local swap_file="/swapfile"
  if [ -e "$swap_file" ]; then
    swap_file="/swapfile-qtube"
  fi
  if [ -e "$swap_file" ]; then
    warn "检测到小内存主机（${mem_mb} MiB）且 ${swap_file} 已存在，跳过自动创建 Swap。"
    return 0
  fi
  log "检测到小内存主机（${mem_mb} MiB，当前 Swap ${swap_mb} MiB），正在自动创建 1 GiB Swap（${swap_file}）以防构建及峰值 OOM…"
  local fstype=""
  fstype="$(df -PT / 2>/dev/null | awk 'NR==2 { print $2 }' || true)"
  local used_fallocate="0"
  local created="0"
  if [ "$fstype" = "btrfs" ]; then
    $SUDO truncate -s 0 "$swap_file" >/dev/null 2>&1 || true
    $SUDO chattr +C "$swap_file" >/dev/null 2>&1 || true
    if $SUDO dd if=/dev/zero of="$swap_file" bs=1M count=1024 >/dev/null 2>&1; then
      created="1"
    fi
  elif command -v fallocate >/dev/null 2>&1 && $SUDO fallocate -l 1024M "$swap_file" >/dev/null 2>&1; then
    created="1"
    used_fallocate="1"
  elif $SUDO dd if=/dev/zero of="$swap_file" bs=1M count=1024 >/dev/null 2>&1; then
    created="1"
  fi
  if [ "$created" != "1" ]; then
    $SUDO rm -f "$swap_file" >/dev/null 2>&1 || true
    warn "自动创建 Swap 文件失败，已清理临时文件并继续安装。"
    return 0
  fi
  $SUDO chmod 600 "$swap_file" >/dev/null 2>&1 || true
  if ! $SUDO mkswap "$swap_file" >/dev/null 2>&1 || ! $SUDO swapon "$swap_file" >/dev/null 2>&1; then
    if [ "$used_fallocate" = "1" ]; then
      # Some filesystems reject fallocate swapfiles with holes; retry once with dd
      $SUDO rm -f "$swap_file" >/dev/null 2>&1 || true
      if $SUDO dd if=/dev/zero of="$swap_file" bs=1M count=1024 >/dev/null 2>&1 \
        && $SUDO chmod 600 "$swap_file" >/dev/null 2>&1 \
        && $SUDO mkswap "$swap_file" >/dev/null 2>&1 \
        && $SUDO swapon "$swap_file" >/dev/null 2>&1; then
        :
      else
        $SUDO rm -f "$swap_file" >/dev/null 2>&1 || true
        warn "当前虚拟化环境不允许启用 Swap，已自动回滚并继续安装；若构建 OOM 请在 VPS 面板开启 Swap 或使用 ≥ 1 GB 内存。"
        return 0
      fi
    else
      $SUDO rm -f "$swap_file" >/dev/null 2>&1 || true
      warn "当前虚拟化环境不允许启用 Swap，已自动回滚并继续安装；若构建 OOM 请在 VPS 面板开启 Swap 或使用 ≥ 1 GB 内存。"
      return 0
    fi
  fi
  if [ -f /etc/fstab ] && ! $SUDO grep -qF "${swap_file} " /etc/fstab 2>/dev/null; then
    printf '%s none swap sw 0 0\n' "$swap_file" | $SUDO tee -a /etc/fstab >/dev/null
  fi
  if command -v sysctl >/dev/null 2>&1; then
    $SUDO sysctl -w vm.swappiness=20 >/dev/null 2>&1 || true
  fi
  log "✓ 已成功启用 1 GiB Swap（${swap_file}）并写入 /etc/fstab 开机自动挂载。"
}

HOST_MEM_MB="$(detect_host_mem_mb)"
ensure_low_mem_swap "$HOST_MEM_MB"

PUBLIC_IP="$(detect_public_ip)"
log "检测到服务器 IP: ${PUBLIC_IP:-unknown}"

step "2/6 检查并安装 Docker 与 Docker Compose"
if ! command -v docker >/dev/null 2>&1; then
  log "未检测到 Docker，正在自动安装…"
  curl -fsSL https://get.docker.com | $SUDO sh
fi

if command -v systemctl >/dev/null 2>&1; then
  $SUDO systemctl enable --now docker >/dev/null 2>&1 || true
elif command -v service >/dev/null 2>&1; then
  $SUDO service docker start >/dev/null 2>&1 || true
fi

COMPOSE_CMD=""
if $SUDO docker compose version >/dev/null 2>&1; then
  COMPOSE_CMD="$SUDO docker compose"
else
  log "正在安装 Docker Compose v2 插件…"
  if command -v apt-get >/dev/null 2>&1; then
    $SUDO apt-get update -qq || true
    $SUDO apt-get install -y -qq docker-compose-plugin || true
  elif command -v dnf >/dev/null 2>&1; then
    $SUDO dnf install -y -q docker-compose-plugin || true
  elif command -v yum >/dev/null 2>&1; then
    $SUDO yum install -y -q docker-compose-plugin || true
  elif command -v apk >/dev/null 2>&1; then
    $SUDO apk add --no-cache docker-cli-compose || true
  fi
  if $SUDO docker compose version >/dev/null 2>&1; then
    COMPOSE_CMD="$SUDO docker compose"
  elif command -v docker-compose >/dev/null 2>&1; then
    COMPOSE_CMD="$SUDO docker-compose"
  else
    fail "Docker Compose 不可用，请先安装 docker-compose-plugin。"
  fi
fi
log "Docker 就绪 ($($SUDO docker --version 2>/dev/null || echo ok))"

step "3/6 构建 Qtube Bridge 运行镜像（临时构建，宿主机不保留源码）"
$SUDO mkdir -p "$INSTALL_DIR/data"

BUILD_DIR="$(mktemp -d)"
chmod 700 "$BUILD_DIR" 2>/dev/null || true
log "解压 Qtube App 下发的部署包至临时构建目录…"
if tar --help 2>&1 | grep -q -- '--no-same-owner'; then
  tar --no-same-owner -xzf "$BUNDLE_PATH" -C "$BUILD_DIR"
else
  tar -xzf "$BUNDLE_PATH" -C "$BUILD_DIR"
fi

STAGE_ROOT="$BUILD_DIR"
if [ ! -f "$STAGE_ROOT/Dockerfile" ] || [ ! -f "$STAGE_ROOT/src/server.mjs" ]; then
  NESTED_SERVER="$(find "$BUILD_DIR" -maxdepth 3 -type f -path '*/src/server.mjs' | head -n 1 || true)"
  if [ -n "$NESTED_SERVER" ]; then
    STAGE_ROOT="$(dirname "$(dirname "$NESTED_SERVER")")"
  fi
fi

if [ ! -f "$STAGE_ROOT/Dockerfile" ] || [ ! -f "$STAGE_ROOT/src/server.mjs" ] || [ ! -f "$STAGE_ROOT/docker-compose.yml" ]; then
  fail "部署包内容不完整，请在 Qtube App 内重试一键部署。"
fi

INSTALLED_VERSION="$(grep -Eo "BRIDGE_VERSION[[:space:]]*=[[:space:]]*['\"][0-9]+\.[0-9]+\.[0-9]+['\"]" "$STAGE_ROOT/src/server.mjs" 2>/dev/null | head -n 1 | sed -E "s/.*['\"]([0-9]+\.[0-9]+\.[0-9]+)['\"].*/\1/" || true)"
if [ -z "$INSTALLED_VERSION" ] && [ -f "$STAGE_ROOT/package.json" ]; then
  INSTALLED_VERSION="$(grep -Eo '"version"[[:space:]]*:[[:space:]]*"[0-9]+\.[0-9]+\.[0-9]+"' "$STAGE_ROOT/package.json" 2>/dev/null | head -n 1 | sed -E 's/.*"([0-9]+\.[0-9]+\.[0-9]+)".*/\1/' || true)"
fi

log "正在构建服务端运行镜像 (${IMAGE_TAG})…"
if ! $SUDO docker build --network=host -t "$IMAGE_TAG" "$STAGE_ROOT"; then
  warn "使用 --network=host 构建失败，回退默认 Docker 网络重试…"
  $SUDO docker build -t "$IMAGE_TAG" "$STAGE_ROOT"
fi

$SUDO cp "$STAGE_ROOT/docker-compose.yml" "$STAGE_ROOT/docker-compose.https.yml" "$STAGE_ROOT/Caddyfile" "$INSTALL_DIR/"

# Immediately remove ephemeral build directory, uploaded tarball, and any legacy host source/OTA plaintext files.
$SUDO rm -rf "$BUILD_DIR"
BUILD_DIR=""
if [ -f "$BUNDLE_PATH" ] && [ "${QTUBE_KEEP_BUNDLE:-0}" != "1" ]; then
  $SUDO rm -f "$BUNDLE_PATH" >/dev/null 2>&1 || rm -f "$BUNDLE_PATH" >/dev/null 2>&1 || true
fi
$SUDO rm -rf \
  "$INSTALL_DIR/src" \
  "$INSTALL_DIR/Dockerfile" \
  "$INSTALL_DIR/package.json" \
  "$INSTALL_DIR/package-lock.json" \
  "$INSTALL_DIR/install.sh" \
  "$INSTALL_DIR/README.md" \
  "$INSTALL_DIR/.env.example" \
  "$INSTALL_DIR/test" \
  "$INSTALL_DIR/scripts" \
  "$INSTALL_DIR/pack-bundle.sh" \
  "$INSTALL_DIR/data/live-app" \
  "$INSTALL_DIR/data/live-app-prev"
log "镜像构建完成，临时构建文件及历史宿主机源码已清理。"

step "4/6 生成/更新环境配置与访问密钥 (.env)"
ENV_FILE="$INSTALL_DIR/.env"
EXISTING_TOKEN=""
EXISTING_DOMAIN=""
EXISTING_PORT=""
EXISTING_BIND_ADDR=""
EXISTING_PUBLIC_URL=""
EXISTING_QID_ISSUER=""
if [ -f "$ENV_FILE" ]; then
  EXISTING_TOKEN="$($SUDO grep -E '^BRIDGE_TOKEN=' "$ENV_FILE" | head -n 1 | cut -d= -f2- | tr -d '[:space:]' || true)"
  EXISTING_DOMAIN="$($SUDO grep -E '^BRIDGE_DOMAIN=' "$ENV_FILE" | head -n 1 | cut -d= -f2- | tr -d '[:space:]' || true)"
  EXISTING_PORT="$($SUDO grep -E '^BRIDGE_PORT=' "$ENV_FILE" | head -n 1 | cut -d= -f2- | tr -d '[:space:]' || true)"
  EXISTING_BIND_ADDR="$($SUDO grep -E '^BRIDGE_BIND_ADDR=' "$ENV_FILE" | head -n 1 | cut -d= -f2- | tr -d '[:space:]' || true)"
  EXISTING_PUBLIC_URL="$($SUDO grep -E '^PUBLIC_BASE_URL=' "$ENV_FILE" | head -n 1 | cut -d= -f2- | tr -d '[:space:]' || true)"
  EXISTING_QID_ISSUER="$($SUDO grep -E '^QID_ISSUER=' "$ENV_FILE" | head -n 1 | cut -d= -f2- | tr -d '[:space:]' || true)"
fi

GATEWAY_DIR="${GATEWAY_DIR:-/opt/q-cloud-gateway}"
GATEWAY_CLOUD_DOMAIN=""
if [ -f "$GATEWAY_DIR/hub.env" ]; then
  GATEWAY_CLOUD_DOMAIN="$($SUDO grep -E '^CLOUD_DOMAIN=' "$GATEWAY_DIR/hub.env" | head -n 1 | cut -d= -f2- | tr -d "\"'[:space:]" || true)"
fi

if [ -z "$DOMAIN" ] && [ -n "$EXISTING_DOMAIN" ] && [ "$UPGRADE_SERVICE" = "1" ]; then
  DOMAIN="$(normalize_domain "$EXISTING_DOMAIN")"
  log "保留已有域名与 HTTPS 配置（${DOMAIN}），无损原地升级。"
fi

if [ "$LEGACY_STANDALONE_CADDY" = "1" ]; then
  SHARED_GATEWAY="0"
elif [ "$SHARED_GATEWAY_SET" = "1" ]; then
  SHARED_GATEWAY="1"
elif [ -n "$DOMAIN" ] && [ -n "$HUB_CLIENT_ID" ]; then
  SHARED_GATEWAY="1"
elif [ -n "$DOMAIN" ] && ($SUDO docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx 'q-cloud-caddy' || [ -f "$GATEWAY_DIR/hub.env" ]); then
  SHARED_GATEWAY="1"
elif [ "$UPGRADE_SERVICE" = "1" ] && (printf '%s' "$EXISTING_PUBLIC_URL" | grep -Eq '^https?://[^/]+/qtube(/|$)' || ([ -n "$EXISTING_DOMAIN" ] && ([ -f "$GATEWAY_DIR/routes.d/qtube.caddy" ] || [ -f "$GATEWAY_DIR/apps.d/qtube.json" ]))); then
  SHARED_GATEWAY="1"
fi

if [ -z "$DOMAIN" ] && [ "$SHARED_GATEWAY" = "1" ] && [ -n "$GATEWAY_CLOUD_DOMAIN" ]; then
  DOMAIN="$(normalize_domain "$GATEWAY_CLOUD_DOMAIN")"
fi

if [ "$SHARED_GATEWAY" = "1" ] && [ -z "$DOMAIN" ]; then
  fail "共享域名网关模式需要通过 --domain 指定域名。"
fi
if [ "$SHARED_GATEWAY" = "1" ] && [ "$PATH_PREFIX_SET" != "1" ] && [ -n "$EXISTING_PUBLIC_URL" ]; then
  EXISTING_PATH="$(printf '%s' "$EXISTING_PUBLIC_URL" | sed -nE 's#^https?://[^/]+/([a-zA-Z0-9_-]{1,32})/?$#\1#p' || true)"
  if [ -n "$EXISTING_PATH" ]; then
    PATH_PREFIX="/${EXISTING_PATH}"
  fi
fi

detect_https_port_conflict() {
  local other_container=""
  other_container="$($SUDO docker ps --format '{{.Names}}\t{{.Ports}}' 2>/dev/null \
    | awk -F'\t' '$1 != "qtube-caddy" && ($2 ~ /(:|^)80->/ || $2 ~ /(:|^)443->/) { print $1; exit }' || true)"
  if [ -n "$other_container" ]; then
    printf '%s' "$other_container"
    return 0
  fi
  if $SUDO docker ps --format '{{.Names}}' 2>/dev/null | grep -qx 'qtube-caddy'; then
    return 1
  fi
  local host_proc=""
  if command -v ss >/dev/null 2>&1; then
    host_proc="$($SUDO ss -tlnp '( sport = :80 or sport = :443 )' 2>/dev/null \
      | awk 'NR>1 { print $NF }' | sed -E 's/.*\(\("([^"]+)".*/\1/' | head -n 1 || true)"
  elif command -v netstat >/dev/null 2>&1; then
    host_proc="$($SUDO netstat -tlnp 2>/dev/null \
      | awk '$4 ~ /:(80|443)$/ { print $7; exit }' || true)"
  fi
  if [ -n "$host_proc" ]; then
    printf '%s' "$host_proc"
    return 0
  fi
  return 1
}

attach_to_existing_caddy() {
  local caddy_ctr="$1"
  local dom="$2"
  local target_port="$3"
  # Verify the conflicting container is Caddy 2 and has a host-mounted /etc/caddy/Caddyfile
  if ! $SUDO docker exec "$caddy_ctr" caddy version >/dev/null 2>&1; then
    return 1
  fi
  local host_caddyfile=""
  host_caddyfile="$($SUDO docker inspect "$caddy_ctr" --format '{{range .Mounts}}{{if eq .Destination "/etc/caddy/Caddyfile"}}{{.Source}}{{end}}{{end}}' 2>/dev/null || true)"
  if [ -z "$host_caddyfile" ] || [ ! -f "$host_caddyfile" ]; then
    return 1
  fi

  # Connect existing Caddy container to qtube-bridge's Docker network so it can reach qtube-bridge:8788 directly
  local qtube_net=""
  qtube_net="$($SUDO docker inspect qtube-bridge --format '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' 2>/dev/null | awk '{print $1}' || true)"
  if [ -n "$qtube_net" ]; then
    $SUDO docker network connect "$qtube_net" "$caddy_ctr" >/dev/null 2>&1 || true
  fi

  local backup_file="${host_caddyfile}.bak.qtube"
  local tmp_file=""
  tmp_file="$(mktemp)"
  $SUDO cp "$host_caddyfile" "$backup_file"

  # Strip any previous Qtube block cleanly, preserving all existing sites (e.g. relay.example.com)
  $SUDO awk '
    /^# BEGIN QTUBE BRIDGE/ { skip=1; next }
    /^# END QTUBE BRIDGE/   { skip=0; next }
    !skip { print }
  ' "$host_caddyfile" > "$tmp_file"

  cat >> "$tmp_file" <<QTUBE_CADDY_EOF

# BEGIN QTUBE BRIDGE (${dom})
https://${dom} {
	encode zstd gzip
	header {
		X-Content-Type-Options "nosniff"
		-Server
	}
	reverse_proxy qtube-bridge:${target_port} {
		flush_interval -1
		header_up X-Forwarded-Proto {scheme}
		header_up X-Forwarded-Host {host}
		header_up X-Real-IP {remote_host}
	}
}

http://${dom} {
	@cf_https header CF-Visitor *https*
	@cf_edge header CF-Connecting-IP *
	handle @cf_https {
		reverse_proxy qtube-bridge:${target_port} {
			flush_interval -1
			header_up X-Forwarded-Proto https
			header_up X-Forwarded-Host {host}
			header_up X-Real-IP {remote_host}
		}
	}
	handle @cf_edge {
		reverse_proxy qtube-bridge:${target_port} {
			flush_interval -1
			header_up X-Forwarded-Proto https
			header_up X-Forwarded-Host {host}
			header_up X-Real-IP {remote_host}
		}
	}
	handle {
		redir https://{host}{uri} 308
	}
}
# END QTUBE BRIDGE
QTUBE_CADDY_EOF

  # Write in-place (preserving inode when mounted) so host file stays persistent across future recreates
  $SUDO sh -c "cat '$tmp_file' > '$host_caddyfile'"
  rm -f "$tmp_file"

  # If the running Caddy container holds a stale single-file bind-mount inode (e.g. from an earlier tar extract),
  # stage the updated Caddyfile inside the container at /tmp/Caddyfile.qtube so live reload succeeds with 0ms downtime!
  local reload_cfg="/etc/caddy/Caddyfile"
  if ! $SUDO docker exec "$caddy_ctr" grep -q "BEGIN QTUBE BRIDGE (${dom})" /etc/caddy/Caddyfile 2>/dev/null; then
    reload_cfg="/tmp/Caddyfile.qtube"
    $SUDO sh -c "cat '$host_caddyfile'" | $SUDO docker exec -i "$caddy_ctr" sh -c "cat > '$reload_cfg'"
  fi

  if ! $SUDO docker exec "$caddy_ctr" caddy validate --config "$reload_cfg" --adapter caddyfile >/dev/null 2>&1; then
    warn "共享 Caddy 配置校验失败，已自动恢复原 ${host_caddyfile}。"
    $SUDO sh -c "cat '$backup_file' > '$host_caddyfile'"
    return 1
  fi

  if ! $SUDO docker exec "$caddy_ctr" caddy reload --config "$reload_cfg" --adapter caddyfile >/dev/null 2>&1; then
    warn "共享 Caddy 热重载失败，已自动恢复原 ${host_caddyfile}。"
    $SUDO sh -c "cat '$backup_file' > '$host_caddyfile'"
    return 1
  fi

  log "✓ 已自动将 ${dom} 增量接入同机共享 Caddy（${caddy_ctr}），原有站点不受影响。"
  return 0
}

if [ "$PORT_SET" != "1" ] && [ -n "$EXISTING_PORT" ] && printf '%s' "$EXISTING_PORT" | grep -Eq '^[0-9]{2,5}$'; then
  PORT="$EXISTING_PORT"
fi

if [ -n "$EXISTING_TOKEN" ] && [ "${#EXISTING_TOKEN}" -ge 16 ]; then
  BRIDGE_TOKEN="$EXISTING_TOKEN"
  log "保留已有访问令牌（BRIDGE_TOKEN），无损迁移 YouTube 登录态与 QID 保险库。"
else
  if command -v openssl >/dev/null 2>&1; then
    BRIDGE_TOKEN="qtb_$(openssl rand -hex 20)"
  else
    BRIDGE_TOKEN="qtb_$(head -c 20 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  fi
  log "已生成新的强随机访问令牌。"
fi

upsert_env() {
  local key="$1"
  local val="$2"
  $SUDO touch "$ENV_FILE"
  if $SUDO grep -qE "^${key}=" "$ENV_FILE"; then
    $SUDO sed -i.bak -E "s|^${key}=.*|${key}=${val}|" "$ENV_FILE"
    $SUDO rm -f "${ENV_FILE}.bak"
  else
    printf '%s=%s\n' "$key" "$val" | $SUDO tee -a "$ENV_FILE" >/dev/null
  fi
}

upsert_env "BRIDGE_TOKEN" "$BRIDGE_TOKEN"
upsert_env "BRIDGE_PORT" "$PORT"
if [ -n "$QID_ISSUER" ]; then
  upsert_env "QID_ISSUER" "$QID_ISSUER"
elif [ -n "$EXISTING_QID_ISSUER" ]; then
  upsert_env "QID_ISSUER" "$EXISTING_QID_ISSUER"
fi

# Auto-tune memory & RAM head-cache caps based on host RAM (preserves existing custom overrides in .env)
if [ "$HOST_MEM_MB" -le 640 ]; then
  DEFAULT_MEM_LIMIT="288m"
  DEFAULT_NODE_OPTS="--max-old-space-size=160"
  DEFAULT_HEAD_CACHE_MB="12"
elif [ "$HOST_MEM_MB" -le 1200 ]; then
  DEFAULT_MEM_LIMIT="384m"
  DEFAULT_NODE_OPTS="--max-old-space-size=224"
  DEFAULT_HEAD_CACHE_MB="32"
else
  DEFAULT_MEM_LIMIT="768m"
  DEFAULT_NODE_OPTS="--max-old-space-size=320"
  DEFAULT_HEAD_CACHE_MB="64"
fi
if ! $SUDO grep -qE '^BRIDGE_MEM_LIMIT=' "$ENV_FILE" 2>/dev/null; then
  upsert_env "BRIDGE_MEM_LIMIT" "$DEFAULT_MEM_LIMIT"
fi
if ! $SUDO grep -qE '^NODE_OPTIONS=' "$ENV_FILE" 2>/dev/null; then
  upsert_env "NODE_OPTIONS" "$DEFAULT_NODE_OPTS"
fi
if ! $SUDO grep -qE '^HEAD_CACHE_MAX_MB=' "$ENV_FILE" 2>/dev/null; then
  upsert_env "HEAD_CACHE_MAX_MB" "$DEFAULT_HEAD_CACHE_MB"
fi
ACTIVE_MEM_LIMIT="$($SUDO grep -E '^BRIDGE_MEM_LIMIT=' "$ENV_FILE" | head -n 1 | cut -d= -f2- || printf '%s' "$DEFAULT_MEM_LIMIT")"
ACTIVE_HEAD_CACHE_MB="$($SUDO grep -E '^HEAD_CACHE_MAX_MB=' "$ENV_FILE" | head -n 1 | cut -d= -f2- || printf '%s' "$DEFAULT_HEAD_CACHE_MB")"
log "宿主机内存约 ${HOST_MEM_MB} MiB，容器资源配额已生效（mem_limit=${ACTIVE_MEM_LIMIT}, head_cache=${ACTIVE_HEAD_CACHE_MB} MiB）。"

PORT_CONFLICT_OWNER=""
USE_OWN_CADDY="0"
SHARED_DOMAIN_PREVERIFIED="0"
if [ "$SHARED_GATEWAY" = "1" ]; then
  USE_OWN_CADDY="0"
  upsert_env "BRIDGE_DOMAIN" "$DOMAIN"
  upsert_env "PUBLIC_BASE_URL" "https://${DOMAIN}${PATH_PREFIX}"
  if [ "$KEEP_HTTP_PORT" = "1" ]; then
    upsert_env "BRIDGE_BIND_ADDR" "0.0.0.0"
  elif [ "$SHARED_GATEWAY_SET" = "1" ] || [ "$UPGRADE_DOMAIN" = "1" ] || [ -z "$EXISTING_BIND_ADDR" ]; then
    upsert_env "BRIDGE_BIND_ADDR" "127.0.0.1"
  else
    upsert_env "BRIDGE_BIND_ADDR" "$EXISTING_BIND_ADDR"
  fi
elif [ -n "$DOMAIN" ]; then
  PORT_CONFLICT_OWNER="$(detect_https_port_conflict || true)"
  if [ -n "$PORT_CONFLICT_OWNER" ]; then
    USE_OWN_CADDY="0"
    if [ "$EXISTING_DOMAIN" = "$DOMAIN" ] && curl -fsS --max-time 3 "https://${DOMAIN}/api/v1/health" 2>/dev/null | grep -q '"qtube-bridge"'; then
      SHARED_DOMAIN_PREVERIFIED="1"
      log "检测到同机共享反代（${PORT_CONFLICT_OWNER}）已承载 https://${DOMAIN}，直接保持域名配置原地无感升级。"
      upsert_env "BRIDGE_DOMAIN" "$DOMAIN"
      upsert_env "PUBLIC_BASE_URL" "https://${DOMAIN}"
      if [ "$KEEP_HTTP_PORT" = "1" ]; then
        upsert_env "BRIDGE_BIND_ADDR" "0.0.0.0"
      elif [ "$UPGRADE_SERVICE" = "1" ] && [ -n "$EXISTING_BIND_ADDR" ]; then
        upsert_env "BRIDGE_BIND_ADDR" "$EXISTING_BIND_ADDR"
      else
        upsert_env "BRIDGE_BIND_ADDR" "127.0.0.1"
      fi
    else
      warn "检测到端口 80/443 已被 ${PORT_CONFLICT_OWNER} 占用，跳过独立 qtube-caddy 容器以避免端口冲突。"
      upsert_env "BRIDGE_DOMAIN" ""
      if [ -n "$PUBLIC_IP" ]; then
        upsert_env "PUBLIC_BASE_URL" "http://${PUBLIC_IP}:${PORT}"
      else
        upsert_env "PUBLIC_BASE_URL" ""
      fi
      upsert_env "BRIDGE_BIND_ADDR" "0.0.0.0"
    fi
  else
    USE_OWN_CADDY="1"
    upsert_env "BRIDGE_DOMAIN" "$DOMAIN"
    upsert_env "PUBLIC_BASE_URL" "https://${DOMAIN}"
    if [ "$KEEP_HTTP_PORT" = "1" ]; then
      upsert_env "BRIDGE_BIND_ADDR" "0.0.0.0"
    elif [ "$UPGRADE_SERVICE" = "1" ] && [ -n "$EXISTING_BIND_ADDR" ]; then
      upsert_env "BRIDGE_BIND_ADDR" "$EXISTING_BIND_ADDR"
    else
      upsert_env "BRIDGE_BIND_ADDR" "127.0.0.1"
    fi
  fi
else
  upsert_env "BRIDGE_DOMAIN" ""
  if [ -n "$PUBLIC_IP" ]; then
    upsert_env "PUBLIC_BASE_URL" "http://${PUBLIC_IP}:${PORT}"
  else
    upsert_env "PUBLIC_BASE_URL" "${EXISTING_PUBLIC_URL}"
  fi
  upsert_env "BRIDGE_BIND_ADDR" "0.0.0.0"
fi
$SUDO chmod 600 "$ENV_FILE"

if command -v ufw >/dev/null 2>&1 && $SUDO ufw status 2>/dev/null | grep -qi "Status: active"; then
  if [ "$USE_OWN_CADDY" = "1" ] || [ "$SHARED_GATEWAY" = "1" ]; then
    $SUDO ufw allow 80/tcp >/dev/null 2>&1 || true
    $SUDO ufw allow 443/tcp >/dev/null 2>&1 || true
    $SUDO ufw allow 443/udp >/dev/null 2>&1 || true
  else
    $SUDO ufw allow "${PORT}/tcp" >/dev/null 2>&1 || true
  fi
elif command -v firewall-cmd >/dev/null 2>&1 && $SUDO firewall-cmd --state >/dev/null 2>&1; then
  if [ "$USE_OWN_CADDY" = "1" ] || [ "$SHARED_GATEWAY" = "1" ]; then
    $SUDO firewall-cmd --permanent --add-service=http >/dev/null 2>&1 || true
    $SUDO firewall-cmd --permanent --add-service=https >/dev/null 2>&1 || true
    $SUDO firewall-cmd --permanent --add-port=443/udp >/dev/null 2>&1 || true
  else
    $SUDO firewall-cmd --permanent --add-port="${PORT}/tcp" >/dev/null 2>&1 || true
  fi
  $SUDO firewall-cmd --reload >/dev/null 2>&1 || true
fi

step "5/6 启动容器服务与自动 HTTPS 证书轮换"
cd "$INSTALL_DIR"
run_compose_up() {
  local out_log=""
  out_log="$(mktemp)"
  if $COMPOSE_CMD "$@" >"$out_log" 2>&1; then
    cat "$out_log"
    rm -f "$out_log"
    return 0
  fi
  cat "$out_log" >&2
  if grep -Eqi 'container name "/?(qtube-bridge|qtube-caddy)" is already in use|Conflict' "$out_log"; then
    warn "检测到同名旧容器冲突，正在清理后重试启动…"
    $SUDO docker rm -f qtube-bridge >/dev/null 2>&1 || true
    if printf '%s ' "$@" | grep -q 'docker-compose\.https\.yml'; then
      $SUDO docker rm -f qtube-caddy >/dev/null 2>&1 || true
    fi
    if $COMPOSE_CMD "$@" >"$out_log" 2>&1; then
      cat "$out_log"
      rm -f "$out_log"
      return 0
    fi
    cat "$out_log" >&2
  fi
  if grep -Eqi 'pids|Range of CPUs|Unsupported config option|nano_cpus|cgroup|init' "$out_log"; then
    warn "当前宿主机内核或 Compose 版本不支持部分容器配额参数（pids_limit/cpus/init），自动降级兼容配置并重试…"
    for f in "$INSTALL_DIR/docker-compose.yml" "$INSTALL_DIR/docker-compose.https.yml"; do
      if [ -f "$f" ]; then
        $SUDO sed -i.bak -E '/^[[:space:]]*(pids_limit|cpus|init):/d' "$f"
        $SUDO rm -f "${f}.bak"
      fi
    done
    if $COMPOSE_CMD "$@" >"$out_log" 2>&1; then
      cat "$out_log"
      rm -f "$out_log"
      return 0
    fi
    cat "$out_log" >&2
  fi
  rm -f "$out_log"
  return 1
}

if [ "$SHARED_GATEWAY" = "1" ]; then
  log "启动 qtube-bridge（共享域名网关模式：https://${DOMAIN}${PATH_PREFIX}，不启动独立 qtube-caddy）…"
  # Preserve any legacy qtube-caddy container until install-gateway.sh migrates it with 7-day root compat.
  run_compose_up -f docker-compose.yml up -d --no-build --force-recreate qtube-bridge
  $SUDO docker network create q-cloud-net >/dev/null 2>&1 || true
  $SUDO docker network connect q-cloud-net qtube-bridge >/dev/null 2>&1 || true
elif [ "$USE_OWN_CADDY" = "1" ]; then
  log "启动 qtube-bridge + Caddy（自动签发 Let's Encrypt 证书并每 60 天自动轮换）…"
  run_compose_up -f docker-compose.yml -f docker-compose.https.yml up -d --no-build --force-recreate --remove-orphans
else
  log "启动 qtube-bridge（IP:${PORT} 模式）…"
  run_compose_up -f docker-compose.yml up -d --no-build --force-recreate --remove-orphans
fi

step "6/6 健康检查与 DNS / HTTPS 连通性验证"
LOCAL_OK="0"
HEALTH_JSON=""
for _ in $(seq 1 35); do
  HEALTH_JSON="$(curl -fsS --max-time 3 "http://127.0.0.1:${PORT}/api/v1/health" 2>/dev/null || true)"
  if printf '%s' "$HEALTH_JSON" | grep -q '"qtube-bridge"'; then
    LOCAL_OK="1"
    break
  fi
  sleep 1
done

if [ "$LOCAL_OK" != "1" ]; then
  warn "qtube-bridge 本地健康检查未通过，输出最近日志："
  $COMPOSE_CMD logs --tail=30 qtube-bridge >&2 || true
  fail "服务启动失败，请检查容器日志。"
fi
log "qtube-bridge 核心服务已就绪。"

log "自动清理悬空 Docker 镜像与 24 小时前构建缓存…"
$SUDO docker image prune -f >/dev/null 2>&1 || true
$SUDO docker builder prune -f --filter "until=24h" >/dev/null 2>&1 || true

HTTPS_VERIFIED="false"
SERVER_URL="http://${PUBLIC_IP:-127.0.0.1}:${PORT}"
HUB_URL=""
ACTIVE_PATH_PREFIX=""
SHARED_GATEWAY_OUT="false"
LEGACY_COMPAT_ACTIVE="false"
LEGACY_COMPAT_UNTIL=""

if [ "$SHARED_GATEWAY" = "1" ]; then
  SHARED_GATEWAY_OUT="true"
  ACTIVE_PATH_PREFIX="${PATH_PREFIX}"
  SERVER_URL="https://${DOMAIN}${PATH_PREFIX}"
  HUB_URL="https://${DOMAIN}/"

  GATEWAY_SCRIPT="/tmp/q-cloud-install-gateway.sh"
  SKIP_GW_EXEC="0"
  if curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 "$GATEWAY_INSTALLER_URL" -o "${GATEWAY_SCRIPT}.tmp"; then
    mv -f "${GATEWAY_SCRIPT}.tmp" "$GATEWAY_SCRIPT"
  else
    rm -f "${GATEWAY_SCRIPT}.tmp"
    if [ -s "$GATEWAY_SCRIPT" ]; then
      warn "下载最新网关脚本失败，复用本地缓存：${GATEWAY_SCRIPT}"
    elif [ "$UPGRADE_SERVICE" = "1" ] && [ -f "$GATEWAY_DIR/routes.d/qtube.caddy" ] && $SUDO docker ps --format '{{.Names}}' 2>/dev/null | grep -qx 'q-cloud-caddy'; then
      warn "下载网关脚本失败，保留现有 q-cloud-gateway 配置继续升级服务。"
      SKIP_GW_EXEC="1"
    else
      fail "下载统一共享网关脚本失败：${GATEWAY_INSTALLER_URL}"
    fi
  fi

  if [ "$SKIP_GW_EXEC" != "1" ]; then
    GW_ARGS=(
      --domain "$DOMAIN"
      --qid-issuer "$QID_ISSUER"
      --register-app "qtube"
      --port "$PORT"
      --path-prefix "$PATH_PREFIX"
      --env-file "$ENV_FILE"
      --compose-dir "$INSTALL_DIR"
      --legacy-root-compat "$LEGACY_ROOT_COMPAT"
      --legacy-days "$LEGACY_DAYS"
    )
    if [ -n "$HUB_CLIENT_ID" ]; then
      GW_ARGS+=(--hub-client-id "$HUB_CLIENT_ID")
    fi
    if [ -n "$HUB_OWNER_SUB" ]; then
      GW_ARGS+=(--hub-owner-sub "$HUB_OWNER_SUB")
    fi
    if [ -n "$HUB_SECRET" ]; then
      GW_ARGS+=(--hub-secret "$HUB_SECRET")
    fi

    log "正在注册 ${PATH_PREFIX} 到 Q-Cloud 共享域名网关并配置 Web 管理后台（${HUB_URL}）…"
    GW_LOG_TMP="$(mktemp)"
    if ! $SUDO bash "$GATEWAY_SCRIPT" "${GW_ARGS[@]}" | tee "$GW_LOG_TMP"; then
      rm -f "$GW_LOG_TMP"
      fail "Q-Cloud 共享域名网关配置失败，请检查上方日志。"
    fi
    GW_RESULT_LINE="$(grep -E '^QCLOUD_GATEWAY_RESULT=' "$GW_LOG_TMP" | tail -n 1 || true)"
    rm -f "$GW_LOG_TMP"
  else
    GW_RESULT_LINE=""
  fi

  $SUDO docker network connect q-cloud-net qtube-bridge >/dev/null 2>&1 || true

  if [ -n "$GW_RESULT_LINE" ]; then
    if printf '%s' "$GW_RESULT_LINE" | grep -q '"legacy_compat_active":true'; then
      LEGACY_COMPAT_ACTIVE="true"
      LEGACY_COMPAT_UNTIL="$(printf '%s' "$GW_RESULT_LINE" | sed -nE 's/.*"legacy_compat_until":"([^"]*)".*/\1/p' || true)"
    fi
  fi

  log "正在探测共享网关健康检查：${SERVER_URL}/api/v1/health（最多等待 45 秒）…"
  for i in $(seq 1 15); do
    if curl -fsS --max-time 5 "${SERVER_URL}/api/v1/health" 2>/dev/null | grep -q '"qtube-bridge"'; then
      HTTPS_VERIFIED="true"
      log "✓ 共享网关 HTTPS 已生效：${SERVER_URL}（Web 后台：${HUB_URL}）"
      break
    fi
    sleep 3
  done
  if [ "$HTTPS_VERIFIED" != "true" ]; then
    warn "暂未通过公网 HTTPS 验证（可能 DNS 尚未全局生效或端口 80/443 被安全组拦截）。Caddy 会持续在后台自动重试签发证书。"
  fi
elif [ -n "$DOMAIN" ]; then
  if [ "$USE_OWN_CADDY" = "1" ]; then
    SERVER_URL="https://${DOMAIN}"
    log "正在等待 Caddy 为 ${DOMAIN} 签发并验证 HTTPS 证书（最多等待 45 秒）…"
    for i in $(seq 1 15); do
      if curl -fsS --max-time 5 "https://${DOMAIN}/api/v1/health" 2>/dev/null | grep -q '"qtube-bridge"'; then
        HTTPS_VERIFIED="true"
        log "✓ HTTPS 证书已签发并生效：${SERVER_URL}"
        break
      fi
      sleep 3
    done
    if [ "$HTTPS_VERIFIED" != "true" ]; then
      warn "暂未通过公网 HTTPS 验证（可能 DNS 尚未全局生效或端口 80/443 被云安全组拦截）。Caddy 会持续在后台自动重试签发证书。"
    fi
  else
    # Co-hosted VPS where another proxy (e.g. qwitter-caddy / nginx) owns 80/443:
    # 1. Check whether that proxy already forwards https://${DOMAIN} to qtube-bridge.
    SHARED_CADDY_OK="0"
    if curl -fsS --max-time 5 "https://${DOMAIN}/api/v1/health" 2>/dev/null | grep -q '"qtube-bridge"'; then
      SHARED_CADDY_OK="1"
      HTTPS_VERIFIED="true"
      log "✓ 检测到现有反代（${PORT_CONFLICT_OWNER}）已将 https://${DOMAIN} 正确转发至 qtube-bridge！"
    elif attach_to_existing_caddy "$PORT_CONFLICT_OWNER" "$DOMAIN" "8788"; then
      SHARED_CADDY_OK="1"
      log "正在等待共享 Caddy（${PORT_CONFLICT_OWNER}）为 ${DOMAIN} 签发并验证 HTTPS 证书（最多等待 45 秒）…"
      for i in $(seq 1 15); do
        if curl -fsS --max-time 5 "https://${DOMAIN}/api/v1/health" 2>/dev/null | grep -q '"qtube-bridge"'; then
          HTTPS_VERIFIED="true"
          log "✓ 共享 Caddy HTTPS 证书已签发并生效：https://${DOMAIN}"
          break
        fi
        sleep 3
      done
      if [ "$HTTPS_VERIFIED" != "true" ]; then
        warn "共享 Caddy 已配置 ${DOMAIN}，暂未通过公网 HTTPS 验证（可能 DNS/证书仍在签发中），Caddy 会持续在后台自动完成签发。"
      fi
    fi

    if [ "$SHARED_CADDY_OK" = "1" ]; then
      SERVER_URL="https://${DOMAIN}"
      if [ "$SHARED_DOMAIN_PREVERIFIED" != "1" ]; then
        upsert_env "BRIDGE_DOMAIN" "$DOMAIN"
        upsert_env "PUBLIC_BASE_URL" "https://${DOMAIN}"
        $COMPOSE_CMD -f docker-compose.yml up -d --no-build >/dev/null 2>&1 || true
        # Refresh health json after container picks up updated BRIDGE_DOMAIN
        for _ in $(seq 1 10); do
          HEALTH_JSON="$(curl -fsS --max-time 3 "http://127.0.0.1:${PORT}/api/v1/health" 2>/dev/null || true)"
          if printf '%s' "$HEALTH_JSON" | grep -q '"qtube-bridge"'; then
            break
          fi
          sleep 1
        done
      fi
    else
      if [ "$UPGRADE_DOMAIN" = "1" ]; then
        fail "端口 80/443 已被 ${PORT_CONFLICT_OWNER} 占用，无法启动独立的 qtube-caddy；请在 ${PORT_CONFLICT_OWNER} 中为 ${DOMAIN} 添加反代指向 127.0.0.1:${PORT} 后重试，或继续使用 ${SERVER_URL}"
      fi
      warn "端口 80/443 已被 ${PORT_CONFLICT_OWNER} 占用且未能自动接入反代，已自动回退为纯 IP 模式 ${SERVER_URL}（服务已正常启动，零冲突）。"
      DOMAIN=""
    fi
  fi
elif [ -n "$EXISTING_PUBLIC_URL" ] && [ -z "$PUBLIC_IP" ]; then
  SERVER_URL="$EXISTING_PUBLIC_URL"
fi

OTA_CAPABLE="false"
if printf '%s' "$HEALTH_JSON" | grep -q '"otaCapable":true'; then
  OTA_CAPABLE="true"
fi

cat <<EOF

==========================================================
  Qtube Bridge 部署完成！
==========================================================
  服务地址 : ${SERVER_URL}
$([ -n "$HUB_URL" ] && printf '  Web 后台 : %s\n' "$HUB_URL" || true)
$([ "$LEGACY_COMPAT_ACTIVE" = "true" ] && printf '  旧版兼容 : 已开启 7 天根路径兼容（到期 %s）\n' "${LEGACY_COMPAT_UNTIL:-7天后}" || true)
  访问令牌 : ${BRIDGE_TOKEN}
  HTTPS    : $([ -n "$DOMAIN" ] && echo "已配置（Caddy Let's Encrypt 自动签发与轮换）" || echo "未启用（纯 IP 模式）")
  证书校验 : $([ "$HTTPS_VERIFIED" = "true" ] && echo "已通过" || ([ -n "$DOMAIN" ] && echo "等待 DNS/安全组生效，Caddy 将自动完成签发" || echo "不适用"))
==========================================================
  Cloudflare 提示：
  - 支持直接解析到 VPS IP（灰云），也支持开启代理保护（橙云）。
  - Cloudflare「SSL/TLS」保持「自动（Automatic）」「灵活（Flexible）」或「完全（Full）」均可直接兼容，无需改为严格模式。
  - 后续域名补绑或服务端升级请直接在 Qtube App 内「私人服务器与云端同步」一键完成（已自动支持免 SSH 云端热更新）。
==========================================================
EOF

if [ -z "${INSTALLED_VERSION:-}" ] && [ -n "${HEALTH_JSON:-}" ]; then
  INSTALLED_VERSION="$(printf '%s' "$HEALTH_JSON" | sed -nE 's/.*"version":"([0-9]+\.[0-9]+\.[0-9]+)".*/\1/p' | head -n 1 || true)"
fi
printf 'QTUBE_INSTALL_RESULT={"ok":true,"url":"%s","serverUrl":"%s","hubUrl":"%s","pathPrefix":"%s","sharedGateway":%s,"legacyCompatActive":%s,"legacyCompatUntil":"%s","token":"%s","domain":"%s","https":%s,"httpsVerified":%s,"otaCapable":%s,"ip":"%s","port":%s,"version":"%s"}\n' \
  "$SERVER_URL" "$SERVER_URL" "$HUB_URL" "$ACTIVE_PATH_PREFIX" "$SHARED_GATEWAY_OUT" "$LEGACY_COMPAT_ACTIVE" "$LEGACY_COMPAT_UNTIL" "$BRIDGE_TOKEN" "$DOMAIN" "$([ -n "$DOMAIN" ] && echo true || echo false)" "$HTTPS_VERIFIED" "$OTA_CAPABLE" "${PUBLIC_IP:-}" "$PORT" "${INSTALLED_VERSION:-}"
