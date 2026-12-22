FROM node:22-alpine

RUN apk add --no-cache \
    ca-certificates \
    curl \
    python3 \
    tar \
    && (curl -4 -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp -o /usr/local/bin/yt-dlp \
        || curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp -o /usr/local/bin/yt-dlp) \
    && chmod a+rx /usr/local/bin/yt-dlp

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

RUN mkdir -p /data
VOLUME ["/data"]
EXPOSE 8788

CMD ["node", "src/bootstrap.mjs"]
