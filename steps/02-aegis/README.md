# Step 2 — Install Aegis v2 *(Optional)*

Deploy [Aegis v2](https://github.com/noblephox/aegis) (single static Go binary + stock Caddy v2 reverse proxy, local ECDSA P-256 CA, mTLS / SSO / token access control) and optionally its **Web Panel** (`aegis-frontend`) and **SSO Login Portal** (`aegis-sso`).

All release URLs and prebuilt GHCR image links live in [ARTIFACTS.md](../../ARTIFACTS.md).

---

## Inputs Needed

Confirm before running:

1. **Base domain:** `<base-domain>` (e.g., `example.com`; all Aegis projects live on subdomains under it).
2. **Release version:** `latest` (default) or a pinned tag (e.g., `v2.0.0`).
3. **Optional Web Panel (`aegis-frontend`)?**
   - Subdomain (default `aegis` → `aegis.<base-domain>`)
   - Local port (default `3100`)
   - Allowed group (default `sudo`)
4. **Optional SSO Login Portal (`aegis-sso`)?**
   - Subdomain (default `auth` → `auth.<base-domain>`)
   - Local port (default `3200`)
   - Session TTL (default `24h`)
5. **Initial admin user / credentials?** (Optional: username, groups, and whether to issue mTLS `.p12`, SSO password, or API token — store generated credentials only in the target scope's local `.magic/`, never in git.)

---

## Pre-Flight Checks (Especially Important in `enroll` Mode)

Run these checks before installing:

1. **Step 1 completed:** Firewall allows `80/tcp`, `443/tcp` (and ideally `443/udp` for Caddy HTTP/3), NTP is synchronized (`timedatectl` shows `NTPSynchronized=yes`), and OS is Linux `amd64`/`arm64` with `systemd`.
2. **Ports `80` and `443` are free:**
   ```sh
   sudo ss -tulnp | grep -E ':(80|443)\b' || echo "ports 80/443 free"
   ```
   - If `nginx`, `apache2`, `traefik`, or `haproxy` is already listening on `80`/`443` in `enroll` mode, **stop and get approval** before migrating or stopping it.
   - If an existing `/etc/caddy/Caddyfile` is present, `install.sh` preserves it — inspect it and ensure it includes:
     - `admin unix//run/caddy/admin.sock|0660`
     - `import /etc/caddy/aegis/*.caddy`
     - the global `log` header filter deleting `request>headers>Aegis-Token` (see `install.sh` output).
3. **DNS points to this VM:**
   - Verify A / AAAA records for your subdomains (e.g., `aegis.<base-domain>`, `auth.<base-domain>`, or wildcard `*.<base-domain>`) resolve to this VM's public IP before expecting Caddy ACME TLS certificates to issue.
4. **Docker requirement:**
   - **Core Aegis + Caddy needs NO Docker.**
   - Docker Engine + Compose v2 (`docker compose`) is only required if enabling the optional **Web Panel** and/or **SSO Portal**.
   - Note: both optional containers use `network_mode: host` and bind strictly to `127.0.0.1` (`3100`, `3200`), so they never expose ports directly to the internet or trigger Docker's `PREROUTING` bridge bypass.

---

## 2.1 — Install Core Aegis + Stock Caddy

The official installer downloads `aegis` (verified via `SHA256SUMS`), downloads stock Caddy v2 if not present (verified via `SHA-512`), creates non-root `aegis` and `caddy` system users, writes `/etc/caddy/Caddyfile` (if absent), installs hardened systemd units, and initializes the database & CA when `--domain` is supplied:

```sh
# Latest release:
curl --proto '=https' --tlsv1.2 -fsSL \
  https://github.com/noblephox/aegis/releases/latest/download/install.sh \
  | sudo bash -s -- --domain "<base-domain>"
```

To pin a specific release tag (e.g., `v2.0.0`):

```sh
AEGIS_TAG="v2.0.0"
curl --proto '=https' --tlsv1.2 -fsSL \
  "https://github.com/noblephox/aegis/releases/download/${AEGIS_TAG}/install.sh" \
  | sudo bash -s -- --version "${AEGIS_TAG}" --domain "<base-domain>"
```

Verify core services immediately:

```sh
sudo systemctl is-active caddy.service aegis.service
sudo aegis status
```

---

## 2.2 — Install Docker Engine *(Only If Enabling Web Panel or SSO Portal)*

Skip this subsection if you are only running core Aegis + Caddy.

Check whether Docker + Compose v2 are already present:

```sh
docker --version && docker compose version
```

If missing on Debian/Ubuntu, install official Docker Engine + `docker-compose-plugin` from Docker's apt repository (do not install outdated distro `docker.io` / `docker-compose` v1), enable `docker.service`, and verify `sudo docker compose version`. Remember from Step 1: keep `net.ipv4.ip_forward = 1` if other containers use bridge networking.

---

## 2.3 — Optional: Web Panel (`/opt/aegis-frontend`)

Uses prebuilt multi-arch image `ghcr.io/noblephox/aegis-frontend:latest` (see [ARTIFACTS.md](../../ARTIFACTS.md)).

```sh
BASE_URL="https://github.com/noblephox/aegis/releases/latest/download"
# (Or pinned: BASE_URL="https://github.com/noblephox/aegis/releases/download/v2.0.0")

sudo install -d -m 0750 /opt/aegis-frontend
sudo curl --proto '=https' --tlsv1.2 -fsSL "${BASE_URL}/webpanel-docker-compose.yml" -o /opt/aegis-frontend/docker-compose.yml
sudo curl --proto '=https' --tlsv1.2 -fsSL "${BASE_URL}/webpanel.env.example" -o /opt/aegis-frontend/.env
sudo chmod 0600 /opt/aegis-frontend/.env

# Non-interactive registration (creates group if needed, writes secrets into /opt/aegis-frontend/.env, syncs Caddy):
sudo aegis init webpanel --subdomain "aegis" --port 3100 --group "sudo"

# Pull prebuilt image and start:
cd /opt/aegis-frontend && sudo docker compose pull && sudo docker compose up -d
```

Verify:

```sh
sudo aegis webpanel status
curl -fsS http://127.0.0.1:3100/healthz
```

---

## 2.4 — Optional: SSO Login Portal (`/opt/aegis-sso`)

Independent of the web panel; uses prebuilt multi-arch image `ghcr.io/noblephox/aegis-sso:latest` (see [ARTIFACTS.md](../../ARTIFACTS.md)).

```sh
BASE_URL="https://github.com/noblephox/aegis/releases/latest/download"
# (Or pinned: BASE_URL="https://github.com/noblephox/aegis/releases/download/v2.0.0")

sudo install -d -m 0750 /opt/aegis-sso
sudo curl --proto '=https' --tlsv1.2 -fsSL "${BASE_URL}/sso-docker-compose.yml" -o /opt/aegis-sso/docker-compose.yml
sudo curl --proto '=https' --tlsv1.2 -fsSL "${BASE_URL}/sso.env.example" -o /opt/aegis-sso/.env
sudo chmod 0600 /opt/aegis-sso/.env

# Non-interactive registration (registers auth.<base-domain>, writes secrets into /opt/aegis-sso/.env, syncs Caddy):
sudo aegis init sso --subdomain "auth" --port 3200 --ttl 24h

# Pull prebuilt image and start:
cd /opt/aegis-sso && sudo docker compose pull && sudo docker compose up -d
```

Verify:

```sh
sudo aegis sso status
curl -fsS http://127.0.0.1:3200/healthz
```

---

## 2.5 — Bootstrap Initial Admin User *(Optional)*

A fresh Aegis server starts with zero groups (unless `aegis init webpanel` created `sudo`) and zero users. Users with no groups cannot access any protected project.

```sh
# Create group if not already created by `aegis init webpanel`:
sudo aegis groups new sudo -d "Aegis administrators"

# Create user in that group:
sudo aegis users new <username> --groups sudo

# Issue client certificate (mTLS) — needed for default webpanel access:
sudo aegis users <username> --auth mtls -o /tmp/aegis-cert-out
# Securely transfer the generated .p12/.pem bundle into the scope's local .magic/
# and immediately shred/remove /tmp/aegis-cert-out on the VM!

# Optional: issue API token or SSO password:
# sudo aegis users <username> --auth token
# sudo aegis users <username> --auth sso --password-file <temp-0600-file>
```

---

## 2.6 — Post-Install Security Verification

- [ ] `sudo systemctl is-active caddy.service aegis.service` returns `active` for both.
- [ ] `aegis` daemon runs as non-root user `aegis` (`ps -o user,cmd -C aegis`).
- [ ] `/var/lib/aegis/ca.key` is `0600 aegis:aegis` and `/run/aegis/aegis.sock` is `0600 aegis:aegis`.
- [ ] `sudo ss -tulnp` confirms `aegis` (`127.0.0.1:18081`), web panel (`127.0.0.1:3100`), and SSO portal (`127.0.0.1:3200`) are bound **strictly to loopback**, while only Caddy listens publicly on `80` and `443`.
- [ ] HTTPS certificate issuance succeeded on configured subdomains (`curl -I https://auth.<base-domain>` or Caddy logs via `journalctl -u caddy -n 30`).
- [ ] No temporary `.p12`, `.pem`, password files, or tokens remain in `/tmp` or shell history.
