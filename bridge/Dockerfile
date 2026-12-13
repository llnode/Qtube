FROM node:22-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    python3 \
    && curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp -o /usr/local/bin/yt-dlp \
    && chmod a+rx /usr/local/bin/yt-dlp \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

ENV NODE_ENV=production \
    PORT=8788 \
    BIND_HOST=0.0.0.0 \
    DATA_DIR=/data

COPY package.json ./
RUN npm install --omit=dev --no-audit --no-fund \
    && rm -rf /root/.npm /root/.cache

COPY src ./src

RUN mkdir -p /data
VOLUME ["/data"]
EXPOSE 8788

CMD ["node", "src/bootstrap.mjs"]
