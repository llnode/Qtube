FROM node:22-alpine

RUN apk add --no-cache \
    ca-certificates \
    curl \
    python3 \
    tar \
    && (curl -4 -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp -o /usr/local/bin/yt-dlp \
        || curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp -o /usr/local/bin/yt-dlp) \
    && chmod a+rx /usr/local/bin/yt-dlp \
    && mkdir -p /app/ejs \
    && python3 -c "import zipfile; z=zipfile.ZipFile('/usr/local/bin/yt-dlp'); open('/app/ejs/ejs_lib.js','wb').write(z.read('yt_dlp_ejs/yt/solver/lib.min.js')); open('/app/ejs/ejs_core.js','wb').write(z.read('yt_dlp_ejs/yt/solver/core.min.js'))"

WORKDIR /app

ENV NODE_ENV=production \
    NODE_OPTIONS="--max-old-space-size=320 --dns-result-order=ipv4first" \
    HEAD_CACHE_MAX_MB=64 \
    PORT=8788 \
    BIND_HOST=0.0.0.0 \
    DATA_DIR=/data

COPY package.json ./
RUN (NODE_OPTIONS="${NODE_OPTIONS} --dns-result-order=ipv4first" \
      npm install --omit=dev --no-audit --no-fund --maxsockets=4 --fetch-timeout=30000 --fetch-retries=2 --fetch-retry-mintimeout=2000 --fetch-retry-maxtimeout=8000 \
    || NODE_OPTIONS="${NODE_OPTIONS} --dns-result-order=ipv4first" \
      npm install --omit=dev --no-audit --no-fund --maxsockets=4 --registry=https://registry.npmmirror.com --fetch-timeout=30000 --fetch-retries=2) \
    && rm -rf /root/.npm /root/.cache

COPY src ./src

# Zero-RAM (~1 MB) POSIX sh OTA supervisor replacing permanently resident second Node process (~40 MB RSS saved).
# Preserves src/bootstrap.mjs for legacy OTA containers and unit tests.
RUN printf '%s\n' \
  '#!/bin/sh' \
  'set -u' \
  'BAKED_DIR="/app"' \
  'DATA_DIR="${DATA_DIR:-/data}"' \
  'CHILD_PID=""' \
  'STOPPING=0' \
  'FAST_CRASHES=0' \
  'on_sig() { STOPPING=1; [ -n "$CHILD_PID" ] && kill -TERM "$CHILD_PID" 2>/dev/null || true; }' \
  'trap on_sig TERM INT' \
  'while [ "$STOPPING" = "0" ]; do' \
  '  APP_DIR="$BAKED_DIR"; OTA_ACTIVE=0' \
  '  if [ -f "$DATA_DIR/live-app/src/server.mjs" ]; then' \
  '    if [ ! -e "$DATA_DIR/live-app/node_modules" ] && [ -d "$BAKED_DIR/node_modules" ]; then ln -s "$BAKED_DIR/node_modules" "$DATA_DIR/live-app/node_modules" 2>/dev/null || true; fi' \
  '    APP_DIR="$DATA_DIR/live-app"; OTA_ACTIVE=1' \
  '  fi' \
  '  START_TS=$(date +%s)' \
  '  (cd "$APP_DIR" && QTUBE_OTA_SUPERVISED=1 QTUBE_BAKED_DIR="$BAKED_DIR" QTUBE_OTA_ACTIVE="$OTA_ACTIVE" DATA_DIR="$DATA_DIR" exec node "$APP_DIR/src/server.mjs") &' \
  '  CHILD_PID=$!' \
  '  wait "$CHILD_PID"; CODE=$?; CHILD_PID=""' \
  '  [ "$STOPPING" = "1" ] && exit 0' \
  '  if [ "$CODE" = "75" ]; then FAST_CRASHES=0; sleep 0.15; continue; fi' \
  '  ALIVE=$(($(date +%s) - START_TS))' \
  '  if [ "$ALIVE" -gt 30 ]; then FAST_CRASHES=0; rm -rf "$DATA_DIR/live-app-prev" 2>/dev/null || true; else FAST_CRASHES=$((FAST_CRASHES + 1)); fi' \
  '  if [ "$OTA_ACTIVE" = "1" ] && [ "$ALIVE" -lt 8 ]; then' \
  '    rm -rf "$DATA_DIR/live-app" 2>/dev/null || true' \
  '    [ -d "$DATA_DIR/live-app-prev" ] && mv "$DATA_DIR/live-app-prev" "$DATA_DIR/live-app" 2>/dev/null || true' \
  '    sleep 0.5; continue' \
  '  fi' \
  '  DELAY=$((FAST_CRASHES * 2)); [ "$DELAY" -gt 30 ] && DELAY=30; [ "$DELAY" -lt 1 ] && DELAY=1' \
  '  sleep "$DELAY"' \
  'done' > /app/entrypoint.sh && chmod +x /app/entrypoint.sh

RUN mkdir -p /data
VOLUME ["/data"]
EXPOSE 8788

CMD ["/app/entrypoint.sh"]
