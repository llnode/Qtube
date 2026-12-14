#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUT_PATH="${ROOT_DIR}/entry/src/main/resources/rawfile/qtube-bridge.tar.gz"

mkdir -p "$(dirname "${OUT_PATH}")"
chmod +x "${SCRIPT_DIR}/install.sh"

cd "${SCRIPT_DIR}"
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
    src/otaUpdater.mjs \
    src/server.mjs \
    src/youtubeEngine.mjs \
    src/mediaProxy.mjs \
    src/publicUrl.mjs \
    src/qidVault.mjs \
    src/tokenStore.mjs \
    src/fastTvSolver.mjs \
    src/captions.mjs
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
    src/otaUpdater.mjs \
    src/server.mjs \
    src/youtubeEngine.mjs \
    src/mediaProxy.mjs \
    src/publicUrl.mjs \
    src/qidVault.mjs \
    src/tokenStore.mjs \
    src/fastTvSolver.mjs \
    src/captions.mjs
fi

ls -lh "${OUT_PATH}"
