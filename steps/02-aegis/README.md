# Step 2 — Install Aegis v2 *(Optional)*

Deploy [Aegis v2](https://github.com/noblephox/aegis) (single static Go binary + stock Caddy v2 reverse proxy, local ECDSA P-256 CA, mTLS / SSO / token access control) and optionally its **Web Panel** (`aegis-frontend`) and **SSO Login Portal** (`aegis-sso`).

All release URLs and prebuilt GHCR image links live in [ARTIFACTS.md](../../ARTIFACTS.md).

---

## Inputs Needed

Confirm before running:

1. **Base domain:** `<base-domain>` (e.g., `example.com`; all Aegis projects live on subdomains under it).
2. **Release version:** the verified baseline tag in [ARTIFACTS.md](../../ARTIFACTS.md) (default), or another tag the caller names. Use the same tag for the binary and both images.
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
   - Verify A / AAAA records for your subdomains (e.g., `aegis.<base-domain>`, `auth.<base-domain>`, or wildcard `*.<base-domain>`) resolve to this VM's public IP before expecting Caddy ACME TLS certificates to issue:
     ```sh
     for s in aegis auth; do echo "$s: $(getent ahosts "$s.<base-domain>" | awk '{print $1}' | sort -u | tr '\n' ' ')"; done
     curl -4 -fsS https://api.ipify.org; echo
     ```
   - A records alone are enough. Add AAAA only if the VM's IPv6 is reachable on `80`/`443`; a wrong AAAA breaks issuance.
   - **Rebuilding a VM? Mind the rate limit.** Let's Encrypt allows only about 5 certificates per week for the same hostname. Before wiping a host, copy `/var/lib/caddy` and restore it (owner `caddy:caddy`) after 2.1. Never delete it to retry a failed step.
4. **Docker requirement:**
   - **Core Aegis + Caddy needs NO Docker.**
   - Docker Engine + Compose v2 (`docker compose`) is only required if enabling the optional **Web Panel** and/or **SSO Portal**.
   - Note: both optional containers use `network_mode: host` and bind strictly to `127.0.0.1` (`3100`, `3200`), so they never expose ports directly to the internet or trigger Docker's `PREROUTING` bridge bypass.

---

## 2.1 — Install Core Aegis + Stock Caddy

The official installer downloads `aegis` (verified via `SHA256SUMS`), downloads stock Caddy v2 if not present (verified via `SHA-512`), creates non-root `aegis` and `caddy` system users, writes `/etc/caddy/Caddyfile` (if absent), installs hardened systemd units, and initializes the database & CA when `--domain` is supplied.

Per [ARTIFACTS.md](../../ARTIFACTS.md), download and verify `install.sh` against `SHA256SUMS` before executing it:

```sh
AEGIS_TAG="<tag>"   # verified tag from ARTIFACTS.md, or the one the caller asked for
BASE_URL="https://github.com/noblephox/aegis/releases/download/${AEGIS_TAG}"
TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

curl --proto '=https' --tlsv1.2 -fsSL "${BASE_URL}/install.sh" -o "${TMPDIR}/install.sh"
curl --proto '=https' --tlsv1.2 -fsSL "${BASE_URL}/SHA256SUMS" -o "${TMPDIR}/SHA256SUMS"
(cd "$TMPDIR" && grep '  install\.sh$' SHA256SUMS | sha256sum -c -)

sudo bash "${TMPDIR}/install.sh" --version "${AEGIS_TAG}" --domain "<base-domain>"
```

Verify core services immediately (`aegis.service` is `Type=simple`, so wait briefly for `/run/aegis/aegis.sock` if scripting):

```sh
sudo systemctl is-active caddy.service aegis.service
for _ in 1 2 3 4 5; do [ -S /run/aegis/aegis.sock ] && break; sleep 1; done
sudo aegis status
```

---

## 2.2 — Install Docker Engine *(Only If Enabling Web Panel or SSO Portal)*

Skip this subsection if you are only running core Aegis + Caddy.

Check whether Docker + Compose v2 are already present:

```sh
docker --version && docker compose version
```

If missing on Debian/Ubuntu, install official Docker Engine + `docker-compose-plugin` from Docker's apt repository (do not install outdated distro `docker.io` / `docker-compose` v1):

```sh
sudo DEBIAN_FRONTEND=noninteractive apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y ca-certificates curl
sudo install -m 0755 -d /etc/apt/keyrings

. /etc/os-release
DOCKER_DISTRO="${ID}"   # ubuntu or debian
DOCKER_CODENAME="${UBUNTU_CODENAME:-$VERSION_CODENAME}"

sudo curl --proto '=https' --tlsv1.2 -fsSL "https://download.docker.com/linux/${DOCKER_DISTRO}/gpg" -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc

sudo tee /etc/apt/sources.list.d/docker.sources >/dev/null <<EOF
Types: deb
URIs: https://download.docker.com/linux/${DOCKER_DISTRO}
Suites: ${DOCKER_CODENAME}
Components: stable
Signed-By: /etc/apt/keyrings/docker.asc
EOF

sudo DEBIAN_FRONTEND=noninteractive apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
sudo systemctl enable --now docker
sudo docker --version && sudo docker compose version
```

Remember from Step 1: if the host uses a cloud sysctl drop-in that disables forwarding (e.g., GCP's `60-gce-network-security.conf`), explicitly set `net.ipv4.ip_forward = 1` in `/etc/sysctl.d/99-coldrun.conf` and run `sudo sysctl --system`.

---

## 2.3 — Optional: Web Panel (`/opt/aegis-frontend`)

Uses prebuilt multi-arch image `ghcr.io/noblephox/aegis-frontend:<tag>` (see [ARTIFACTS.md](../../ARTIFACTS.md)).

```sh
AEGIS_TAG="<tag>"   # verified tag from ARTIFACTS.md, or the one the caller asked for
BASE_URL="https://github.com/noblephox/aegis/releases/download/${AEGIS_TAG}"

sudo install -d -m 0755 /opt/aegis-frontend
sudo curl --proto '=https' --tlsv1.2 -fsSL "${BASE_URL}/webpanel-docker-compose.yml" -o /opt/aegis-frontend/docker-compose.yml
sudo curl --proto '=https' --tlsv1.2 -fsSL "${BASE_URL}/webpanel.env.example" -o /opt/aegis-frontend/.env
sudo chmod 0600 /opt/aegis-frontend/.env
sudo sed -i "s/^IMAGE_TAG=.*/IMAGE_TAG=${AEGIS_TAG}/" /opt/aegis-frontend/.env

# Non-interactive registration (creates group if needed, writes secrets into /opt/aegis-frontend/.env, syncs Caddy).
# Pull the image first so Caddy routes don't see transient 502s while the image downloads:
sudo docker pull "ghcr.io/noblephox/aegis-frontend:${AEGIS_TAG}"
sudo aegis init webpanel --subdomain "aegis" --port 3100 --group "sudo"
sudo docker compose --project-directory /opt/aegis-frontend up -d --wait
```

Verify:

```sh
sudo aegis webpanel status
curl -fsS --retry 5 --retry-delay 1 --retry-all-errors http://127.0.0.1:3100/healthz
```

---

## 2.4 — Optional: SSO Login Portal (`/opt/aegis-sso`)

Independent of the web panel; uses prebuilt multi-arch image `ghcr.io/noblephox/aegis-sso:<tag>` (see [ARTIFACTS.md](../../ARTIFACTS.md)).

```sh
AEGIS_TAG="<tag>"   # verified tag from ARTIFACTS.md, or the one the caller asked for
BASE_URL="https://github.com/noblephox/aegis/releases/download/${AEGIS_TAG}"

sudo install -d -m 0755 /opt/aegis-sso
sudo curl --proto '=https' --tlsv1.2 -fsSL "${BASE_URL}/sso-docker-compose.yml" -o /opt/aegis-sso/docker-compose.yml
sudo curl --proto '=https' --tlsv1.2 -fsSL "${BASE_URL}/sso.env.example" -o /opt/aegis-sso/.env
sudo chmod 0600 /opt/aegis-sso/.env
sudo sed -i "s/^IMAGE_TAG=.*/IMAGE_TAG=${AEGIS_TAG}/" /opt/aegis-sso/.env

# Pull image first, then register auth.<base-domain>, write secrets into .env, sync Caddy, and start:
sudo docker pull "ghcr.io/noblephox/aegis-sso:${AEGIS_TAG}"
sudo aegis init sso --subdomain "auth" --port 3200 --ttl 24h
sudo docker compose --project-directory /opt/aegis-sso up -d --wait
```

Verify:

```sh
sudo aegis sso status
curl -fsS --retry 5 --retry-delay 1 --retry-all-errors http://127.0.0.1:3200/healthz
```

---

## 2.5 — Bootstrap Initial Admin User *(Optional)*

> **Agents:** run `aegis` over plain `ssh` (no `-t`) and pass every value. In a terminal, `aegis` opens menus and asks for whatever is missing; without one it never waits for input. People can just run `sudo aegis`.

A fresh Aegis server starts with zero groups (unless `aegis init webpanel` created `sudo`) and zero users. Users with no groups cannot access any protected project.

```sh
# `aegis init webpanel` already created `sudo`; create it only if it is missing:
sudo aegis groups list | awk 'NR>1 {print $1}' | grep -qx sudo \
  || sudo aegis groups new sudo -d "Aegis administrators"

# Create user in that group:
sudo aegis users new <username> --groups sudo

# Issue a client certificate (mTLS), needed for the default web panel and Vault access.
# The command prints the .p12 password once, so send its output to a file, not to your log:
sudo sh -c 'umask 077; mkdir /root/aegis-cert-out \
  && aegis users <username> --auth mtls -o /root/aegis-cert-out > /root/aegis-cert-out/issue.txt'
```

Copy the bundle from your workstation (`/root` is not readable by plain `scp`), into the scope's local `.magic/`:

```sh
install -d -m 0700 <dest>
ssh -i <ssh-key-path> -p <port> <ssh-user>@<host> 'sudo tar -C /root/aegis-cert-out -cf - .' | tar -C <dest> -xf -
chmod 0600 <dest>/*
ls <dest>   # <username>.p12, .crt, .key, ca.pem, issue.txt (holds the .p12 password)

# The certificate must open the panel (200). Without it, curl must exit 56:
# that is the expected refusal ("alert certificate required"; macOS curl says "reason(1116)").
curl -sS -o /dev/null -w '%{http_code}\n' --cert <dest>/<username>.crt --key <dest>/<username>.key https://aegis.<base-domain>
curl -sS -o /dev/null https://aegis.<base-domain>; echo "exit $?"
```

Only then remove it from the VM:

```sh
sudo sh -c 'shred -u /root/aegis-cert-out/* && rmdir /root/aegis-cert-out'
```

Tell the operator:
- The browser needs `<username>.p12`; its password is in `issue.txt`.
- The certificate expires after **90 days** (`--days <n>` changes that). To replace it, repeat this step with `--yes`; the old one stops working at once. This needs only SSH, so an expired certificate never locks anyone out for good.

```sh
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
- [ ] If a client certificate was issued: it opens `https://aegis.<base-domain>` (`200`), and a request without it is refused.
- [ ] No temporary `.p12`, `.pem`, password files, or tokens remain in `/root/aegis-cert-out`, `/tmp` or shell history.

---

## 2.7 — Updating an Existing Install

Users, projects, certificates and secrets are kept. Take a backup first, then move the binary and both images to the same tag:

```sh
AEGIS_TAG="<tag>"
# Encrypted backup of the database and CA key. Copy both files into the scope's .magic/
# (same tar command as in 2.5), then shred them on the VM:
sudo sh -c 'umask 077; mkdir -p /root/aegis-backup && cd /root/aegis-backup \
  && openssl rand -base64 24 > passphrase && aegis backup -o aegis-backup.enc --passphrase-file passphrase'

# Repeat the download, checksum and install commands from 2.1, without --domain:
#   sudo bash "${TMPDIR}/install.sh" --version "${AEGIS_TAG}"
for d in /opt/aegis-frontend /opt/aegis-sso; do
  sudo test -f "$d/.env" || continue
  sudo sed -i "s/^IMAGE_TAG=.*/IMAGE_TAG=${AEGIS_TAG}/" "$d/.env"
  sudo docker compose --project-directory "$d" pull -q
  sudo docker compose --project-directory "$d" up -d --wait
done
sudo aegis status
```

The installer ends with first-time setup hints (`aegis init`, ...); ignore them on an update. Restarting Caddy interrupts the sites for a few seconds. Afterwards, re-run the checks in 2.6.
