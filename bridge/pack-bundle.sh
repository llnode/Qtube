#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUT_PATH="${ROOT_DIR}/entry/src/main/resources/rawfile/qtube-bridge.tar.gz"
TOOLS_DIR="${SCRIPT_DIR}/.build-tools"

mkdir -p "$(dirname "${OUT_PATH}")"
chmod +x "${SCRIPT_DIR}/install.sh"

if [ ! -d "${TOOLS_DIR}/node_modules/esbuild" ] || [ ! -d "${TOOLS_DIR}/node_modules/javascript-obfuscator" ]; then
  echo "[pack-bundle] Installing dev-only bundle tools (esbuild + javascript-obfuscator) into bridge/.build-tools..."
  mkdir -p "${TOOLS_DIR}"
  if [ ! -f "${TOOLS_DIR}/package.json" ]; then
    cat > "${TOOLS_DIR}/package.json" <<'EOF'
{
  "name": "qtube-pack-tools",
  "private": true,
  "type": "module"
}
EOF
  fi
  (cd "${TOOLS_DIR}" && npm install --no-audit --no-fund esbuild javascript-obfuscator)
fi

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "${STAGE_DIR}"' EXIT

node "${SCRIPT_DIR}/scripts/build-bundle.mjs" "${STAGE_DIR}"

cd "${STAGE_DIR}"
if tar --version 2>&1 | grep -qi 'bsdtar'; then
  COPYFILE_DISABLE=1 tar --no-xattrs --no-mac-metadata --exclude='.DS_Store' --exclude='._*' -czf "${OUT_PATH}" \
    Dockerfile \
    package.json \
    docker-compose.yml \
    docker-compose.https.yml \
    Caddyfile \
    install.sh \
    .env.example \
    src/bootstrap.mjs \
    src/server.mjs
else
  COPYFILE_DISABLE=1 tar --exclude='.DS_Store' --exclude='._*' -czf "${OUT_PATH}" \
    Dockerfile \
    package.json \
    docker-compose.yml \
    docker-compose.https.yml \
    Caddyfile \
    install.sh \
    .env.example \
    src/bootstrap.mjs \
    src/server.mjs
fi

ls -lh "${OUT_PATH}"
