# Upstream Artifacts & Prebuilt Links

Single source of truth for all external installers, release binaries, compose templates, and prebuilt container images referenced by `coldrun`. Agents must pull URLs from this file instead of guessing tags or building from source on target VMs.

> **Verification rule:** Every downloaded installer or binary must be fetched over HTTPS (`--proto '=https' --tlsv1.2`) and verified against its published checksum (`SHA256SUMS` / `SHA512SUMS`) before execution. `aegis`'s `install.sh` performs SHA-256 verification for `aegis` and SHA-512 verification for stock Caddy automatically.

---

## Step 2 — Aegis v2

- **Repository:** `https://github.com/noblephox/aegis`
- **Latest release:** `https://github.com/noblephox/aegis/releases/latest`
- **Current verified baseline tag:** `v2.1.0` (`https://github.com/noblephox/aegis/releases/tag/v2.1.0`)
- **Supported target OS / arch:** Linux `amd64` (`x86_64`) and `arm64` (`aarch64`) with `systemd`.

### Release Assets (`latest` or pinned `<tag>`)

Base URL:
- Latest: `https://github.com/noblephox/aegis/releases/latest/download`
- Pinned: `https://github.com/noblephox/aegis/releases/download/<tag>`

| Asset | Purpose |
|---|---|
| `install.sh` | One-line installer for `aegis`, stock Caddy v2, system users, `/etc/caddy/Caddyfile`, and systemd units |
| `SHA256SUMS` | SHA-256 checksums for `aegis-linux-*.tar.gz` and `install.sh` |
| `aegis-linux-amd64.tar.gz` | Static Go binary for `linux/amd64` (pulled automatically by `install.sh`) |
| `aegis-linux-arm64.tar.gz` | Static Go binary for `linux/arm64` (pulled automatically by `install.sh`) |
| `webpanel-docker-compose.yml` | Compose file for optional web panel (`/opt/aegis-frontend/docker-compose.yml`) |
| `webpanel.env.example` | Environment template for optional web panel (`/opt/aegis-frontend/.env`) |
| `sso-docker-compose.yml` | Compose file for optional SSO portal (`/opt/aegis-sso/docker-compose.yml`) |
| `sso.env.example` | Environment template for optional SSO portal (`/opt/aegis-sso/.env`) |

### Prebuilt Container Images (GHCR, public, multi-arch `linux/amd64` + `linux/arm64`)

Docker is **not** needed for core `aegis` + Caddy. Pull these only when enabling the optional services:

| Service | Image | Default Local Port |
|---|---|---|
| Optional Web Panel | `ghcr.io/noblephox/aegis-frontend:latest` *(or `:<tag>`, e.g. `:v2.1.0`)* | `127.0.0.1:3100` |
| Optional SSO Login Portal | `ghcr.io/noblephox/aegis-sso:latest` *(or `:<tag>`, e.g. `:v2.1.0`)* | `127.0.0.1:3200` |

### Stock Caddy v2 (installed by `aegis` `install.sh`)

`install.sh` downloads the official stock Caddy release from `https://github.com/caddyserver/caddy/releases` and verifies its `SHA-512` checksum automatically (unless `--skip-caddy` is passed or `caddy` is already installed).

---

## Step 3 — Vault

- **Repository:** `https://github.com/noblephox/vault`
- **Latest release:** `https://github.com/noblephox/vault/releases/latest`
- **Current verified baseline tag:** `v0.2.0` (`https://github.com/noblephox/vault/releases/tag/v0.2.0`)
- **Supported target OS / arch:** Linux `amd64` (`x86_64`) and `arm64` (`aarch64`).

### Release Assets (`latest` or pinned `<tag>`)

Base URL:
- Latest: `https://github.com/noblephox/vault/releases/latest/download`
- Pinned: `https://github.com/noblephox/vault/releases/download/<tag>`

| Asset | Purpose |
|---|---|
| `install.sh` | One-line SHA-256-verified installer for Docker Compose stack in `/opt/vault` (or `--binary` bare-metal `vault-server.service`) |
| `SHA256SUMS` | SHA-256 checksums for `install.sh`, `docker-compose.yml`, `env.example`, and `vault-server-linux-*.tar.gz` |
| `docker-compose.yml` | Production Compose stack (`vault-backend` on internal-only network + `vault-web` on `127.0.0.1:3300`) |
| `env.example` | Environment template for `/opt/vault/.env` |
| `vault-server-linux-amd64.tar.gz` | Static musl Rust backend binary for `linux/amd64` (bare-metal `--binary` mode) |
| `vault-server-linux-arm64.tar.gz` | Static musl Rust backend binary for `linux/arm64` (bare-metal `--binary` mode) |

### Prebuilt Container Images (GHCR, public, multi-arch `linux/amd64` + `linux/arm64`)

| Service | Image | Default Binding |
|---|---|---|
| Rust Storage Backend | `ghcr.io/noblephox/vault-backend:latest` *(or `:<tag>`, e.g. `:v0.2.0`)* | Internal Docker network only (`backend:8080`, zero host port, zero egress) |
| Next.js Ashy Web UI | `ghcr.io/noblephox/vault-web:latest` *(or `:<tag>`, e.g. `:v0.2.0`)* | `127.0.0.1:3300` (behind Caddy/Aegis) |
