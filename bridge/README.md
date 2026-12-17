# Qtube Personal Cloud Relay Bridge (`qtube-bridge` v1.3.13)

Self-hosted personal YouTube relay bridge for **Qtube (HarmonyOS)**.
Runs a lightweight `node:22-alpine` + `youtubei.js` (InnerTube) + in-process multi-client fast stream solver + `yt-dlp` fallback + streaming HTTP Range/HLS media proxy + Zero-SSH OTA supervisor on your own Linux VPS, enabling Qtube's **Dual-Engine Mode** with **0 background WebViews** on your HarmonyOS device.

## Highlights

- **Ultra-Fast In-Process Stream Resolution**: Multi-client cascade (`WEB_CREATOR` with full SAPISID/EJS → cookieless `IOS` → `TVHTML5`, with serialized `yt-dlp` fallback) + configurable RAM head pre-warming (`HEAD_CACHE_MAX_MB`) for instant playback and seamless quality switching.
- **Slim Alpine Footprint & Bounded Memory (`v1.3.1`)**: Built on `node:22-alpine` (~21% smaller than Debian), with strict LRU caps + periodic TTL sweeps on every cache (continuations, comments, InnerTube clients, media head buffers), V8 heap cap (`NODE_OPTIONS`), automatic 3-tier host-RAM sizing in `install.sh` (`288m` / `160 MiB` heap / `12 MiB` head cache on 512 MB VPS with automatic 1 GiB Swapfile protection when Swap is missing and ≥ 2.5 GiB disk is free; `384m` / `32 MiB` on 1 GB VPS; `768m` / `64 MiB` on ≥ 2 GB VPS), plus post-upgrade Docker image/build-cache pruning.
- **Zero-SSH Cloud API OTA Updates (`bootstrap.mjs` + `POST /api/v1/system/upgrade`)**: Validates gzip tarballs, blocks path traversal, checks `package.json` dependency compatibility (returning HTTP 409 if container rebuild is required), runs `node --check` on every `.mjs` file before atomic swap into `/data/live-app`, hot-reloads in ~1–2 s, and auto-rolls back if a new version crashes within 8 seconds.
- **Shared-Domain Q-Cloud Gateway (`v1.3.7`)**: Supports `--shared-gateway` / `--path-prefix /qtube` behind `q-cloud-gateway` (`https://<domain>/qtube/` + QID-authenticated Web Admin Hub at `https://<domain>/`), honoring `PUBLIC_BASE_URL` and `X-Forwarded-Prefix` across `/status`, `/version`, `/tokens`, `/stream*`, `master.m3u8`, and HLS `media/proxy`, with automatic 7-day legacy root-path compatibility.
- **QID Encrypted Credential Vault & Loginless Mode**: AES-256-GCM encrypted YouTube credential vault bound to your verified QID `sub` (`POST /api/v1/session/pull`, `GET /api/v1/qid/accounts`). All read/search/Shorts/stream APIs also work cleanly without YouTube sign-in.

## App-Managed Deployment & Lossless Upgrades

`qtube-bridge` is deployed and upgraded exclusively from within the **Qtube HarmonyOS App** (**Me → Personal Server & Cloud Sync**):

1. **QID-Managed Server One-Click Deploy**: Sign in with QID to automatically reuse your encrypted cloud server profile and deploy to `https://<your-domain>/qtube/` (with the Q-Cloud Web Hub at `https://<your-domain>/`).
2. **In-App SSH One-Click Deploy**: Enter your Linux VPS host, SSH username, and password/key inside Qtube to build and start `qtube-bridge` automatically (ephemeral build directory; zero source files retained on the VPS host).
3. **Zero-SSH OTA & In-App Lossless Upgrades**: Subsequent bridge API updates are pushed directly from Qtube via `POST /api/v1/system/upgrade` (no SSH needed, preserving your domain, HTTPS certificates, tokens, cookies, and QID vault), with in-app SSH fallback when a container rebuild or domain upgrade is required.

Default HTTP port is `8788`.

## Key API Endpoints

Authenticated JSON routes accept `Authorization: Bearer <BRIDGE_TOKEN>` or `X-Bridge-Token: <BRIDGE_TOKEN>` headers only (URL `?token=` is restricted strictly to `/api/v1/media/proxy` and `/api/v1/stream/:id/master.m3u8`; set `ALLOW_LEGACY_QUERY_TOKEN=1` only for temporary legacy rollback). Secondary `qtc_...` client tokens also support continuous `X-QID-Token` / `X-QID-Id-Token` / `X-QID-Access-Token` re-verification (`REQUIRE_CLIENT_QID_REVERIFY=1` enforces it strictly after client rollout). CORS omits wildcard `*` by default and only reflects `PUBLIC_BASE_URL` / `BRIDGE_DOMAIN` same-origin or explicit `CORS_ALLOW_ORIGIN` entries. In `--shared-gateway` mode, `BRIDGE_BIND_ADDR` defaults to `127.0.0.1` (`0.0.0.0` is retained for standalone IP mode).

- **Health, Version & Zero-SSH OTA**
  - `GET /health` / `GET /api/v1/health` — Public health, `version`, `otaCapable`, `otaActive`, `domain`, `httpsConfigured`
  - `GET /api/v1/version` — Authenticated version, OTA capability & upgrade info
  - `GET /api/v1/status` — Service version, OTA status, memory, `yt-dlp` version, login, accounts, QID vault & head-cache stats
  - `POST /api/v1/system/upgrade` — Zero-SSH Cloud API OTA upgrade (`Content-Type: application/gzip` or JSON `{ bundleBase64 }`, uploaded by Qtube App)
- **QID Cloud Vault, Same-QID Terminal Tokens & Session Sync**
  - `GET /api/v1/qid/accounts` — QID-authenticated cloud account list (verified against QID JWKS / `userinfo` & bound `sub`, or `BRIDGE_TOKEN`)
  - `GET /api/v1/tokens` / `POST /api/v1/tokens` / `POST /api/v1/tokens/revoke` / `DELETE /api/v1/tokens/:id` — Issue & manage per-terminal `qtc_...` access tokens (requires Admin `BRIDGE_TOKEN` + verified same QID)
  - `POST /api/v1/tokens/activate` — Activate a `qtc_...` terminal token on another Qtube device (succeeds ONLY when the target device is signed into the identical QID)
  - `POST /api/v1/session/sync` / `POST /api/v1/session/pull` / `GET /api/v1/vault/credentials` / `POST /api/v1/vault/bind-qid` / `POST /api/v1/vault/unbind-qid` / `POST /api/v1/session/logout`
- **Feeds, Search, Browse & Watch**
  - `GET /api/v1/feed/home?hl=&gl=&chip=&refresh=&more=` — Home feed (`All` default, `Custom feed` filtered), category chips & infinite pagination (signed-in & guest)
  - `GET /api/v1/feed/shorts?hl=&gl=&refresh=&more=` — Personalized Shorts feed & infinite pagination (signed-in & guest)
  - `GET /api/v1/search/suggest?q=&hl=&gl=` / `GET /api/v1/search?q=&sp=&hl=&gl=&more=`
  - `GET /api/v1/browse?path=&hl=&gl=&more=` — Channels, playlists, subscriptions, history & library
  - `GET /api/v1/watch/:id`, `/comments`, `/replies`
- **Bidirectional Interactions**
  - `POST /api/v1/interact/rating` / `subscribe` / `comment` / `comment/reply` / `comment/action`
- **Streams & Media Proxy**
  - `GET /api/v1/stream/:id?maxHeight=1080` / `GET /api/v1/stream/:id/master.m3u8` / `POST /api/v1/stream/preload`
  - `GET /api/v1/media/proxy?url=...&token=...` — Strict `*.googlevideo.com` / `*.ytimg.com` / `*.ggpht.com` / `*.googleusercontent.com` allowlist with HTTP Range & HLS `.m3u8` rewriting
