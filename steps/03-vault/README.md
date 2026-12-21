# Step 3 — Install Vault *(Optional)*

Deploy [Vault](https://github.com/noblephox/vault) — a zero-knowledge encrypted credentials and TOTP vault (`vault-backend` Rust/SQLite storage server + `vault-web` Next.js 16 Ashy UI) — behind Aegis (or an existing TLS reverse proxy).

All release URLs and prebuilt GHCR image links live in [ARTIFACTS.md](../../ARTIFACTS.md).

---

## Inputs Needed

Confirm before running:

1. **Deployment mode:** Docker Compose stack in `/opt/vault` (recommended default) or bare-metal `vault-server` (`--binary`, backend-only).
2. **Release version:** the verified baseline tag in [ARTIFACTS.md](../../ARTIFACTS.md) (default), or another tag the caller names.
3. **Public hostname:** `<vault-host>` (e.g., `vault.<base-domain>`).
4. **Local loopback port:** `<port>` (default `3300` → `127.0.0.1:3300`).
5. **Aegis enrollment policy** *(when Aegis from Step 2 is installed)*:
   - Project name (default `vault`)
   - Auth mode (default `mtls`, or e.g. `sso`, `mtls,sso`)
   - Allowed Aegis group(s) (e.g., `sudo` or a dedicated `vault` group — create the group first if it does not exist; remember Aegis denies all users when a protected project has zero groups!).

---

## Pre-Flight Checks

1. **Step 1 & Step 2 completed:** Firewall allows `80/tcp` and `443/tcp` (and `443/udp`), NTP is synchronized (critical for RFC 6238 TOTP codes!), and Aegis + Caddy are active (`sudo aegis status`).
2. **Docker Engine + Compose v2 installed** (for the standard Docker stack):
   ```sh
   sudo docker --version && sudo docker compose version
   ```
   *(If not installed yet because Step 2 ran core Aegis without webpanel/SSO, follow the official Docker Engine `.sources` install snippet in [Step 2.2](../02-aegis/README.md#22--install-docker-engine-only-if-enabling-web-panel-or-sso-portal).)*
3. **Loopback port is free:**
   ```sh
   sudo ss -tulnp | grep -E ':3300\b' || echo "port 3300 free"
   ```
4. **DNS points to this VM:**
   - Verify A / AAAA record for `<vault-host>` (e.g., `vault.<base-domain>`) resolves to this VM's public IP so Caddy ACME TLS issuance succeeds.
5. **Existing Vault data warning (`enroll` mode):**
   - If `/opt/vault/.env` or Docker volume `vault_data` already exists, **do not delete or overwrite them** (`install.sh` preserves an existing `/opt/vault/.env` automatically).

---

## 3.1 — Download, Verify & Run the Vault Installer

Per [ARTIFACTS.md](../../ARTIFACTS.md), download and verify `install.sh` against `SHA256SUMS` before executing it. `install.sh` then verifies `docker-compose.yml` and `env.example` against `SHA256SUMS`, creates `/opt/vault` (`0750 root:root`), generates a random 64-hex `VAULT_API_TOKEN` in `/opt/vault/.env` (`0600 root:root`), and pulls both prebuilt GHCR images (`vault-backend` and `vault-web`):

```sh
VAULT_TAG="<tag>"   # verified tag from ARTIFACTS.md, or the one the caller asked for
BASE_URL="https://github.com/noblephox/vault/releases/download/${VAULT_TAG}"
TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

curl --proto '=https' --tlsv1.2 -fsSL "${BASE_URL}/install.sh" -o "${TMPDIR}/install.sh"
curl --proto '=https' --tlsv1.2 -fsSL "${BASE_URL}/SHA256SUMS" -o "${TMPDIR}/SHA256SUMS"
(cd "$TMPDIR" && awk '$2 == "install.sh" {found=1; print} END {exit !found}' SHA256SUMS | sha256sum -c -)

sudo bash "${TMPDIR}/install.sh" --version "${VAULT_TAG}" --port 3300
```

*(For bare-metal backend-only install instead of Docker Compose, pass `--binary`; this installs `/usr/local/bin/vault-server`, `/etc/vault/server.env`, `/var/lib/vault` (`0700 vault:vault`), and `vault-server.service` on `127.0.0.1:18080`.)*

---

## 3.2 — Enroll Vault in Aegis & Wire `PROXY_SECRET`

Ensure the target Aegis group exists, register the project, and write `AUTH_MODE` and `PROXY_SECRET` from Aegis directly into `/opt/vault/.env` without printing the secret to terminal logs:

```sh
VAULT_HOST="vault.<base-domain>"
VAULT_AUTH="mtls"          # or sso / mtls,sso
VAULT_GROUPS="sudo"        # ensure group exists first: sudo aegis groups new <group>

# Create the group if it does not already exist (ignore "already exists" if reusing sudo):
sudo aegis groups list | awk 'NR>1 {print $1}' | grep -qx "${VAULT_GROUPS}" \
  || sudo aegis groups new "${VAULT_GROUPS}" -d "Vault access"

# Register Vault in Aegis (reloads Caddy automatically; filter PROXY_SECRET from terminal output):
sudo aegis projects add vault \
  --host "${VAULT_HOST}" \
  --upstream "127.0.0.1:3300" \
  --auth "${VAULT_AUTH}" \
  --groups "${VAULT_GROUPS}" \
  | grep -v '^PROXY_SECRET='
# It ends with "Add these lines to the app's .env"; the next command does that.
# AUTH_MODE=headers is right for every --auth value: it means "trust Aegis's headers".

# Sync AUTH_MODE and PROXY_SECRET from Aegis into /opt/vault/.env (preserving VAULT_API_TOKEN and mode 0600):
sudo bash -c '
  set -euo pipefail
  ENV_FILE="/opt/vault/.env"
  TMP_ENV=$(mktemp /opt/vault/.env.XXXXXX)
  trap "rm -f \"$TMP_ENV\"" EXIT
  grep -Ev "^(AUTH_MODE|PROXY_SECRET)=" "$ENV_FILE" > "$TMP_ENV"
  aegis projects env vault >> "$TMP_ENV"
  chmod 0600 "$TMP_ENV"
  chown root:root "$TMP_ENV"
  mv "$TMP_ENV" "$ENV_FILE"
'
```

Verify `/opt/vault/.env` has both `VAULT_API_TOKEN` and `PROXY_SECRET` populated (without printing values):

```sh
sudo awk -F= '/^(VAULT_API_TOKEN|PROXY_SECRET|AUTH_MODE|VAULT_LISTEN|IMAGE_TAG)=/ {
  if ($1 ~ /TOKEN|SECRET/) printf "%s=(set, len=%d)\n", $1, length($2);
  else print $0;
}' /opt/vault/.env
```

---

## 3.3 — Start Vault Stack & Verify

Always pass `--project-directory /opt/vault` (since `/opt/vault` is `0750 root:root`, `cd /opt/vault` fails for non-root sudo users):

```sh
sudo docker compose --project-directory /opt/vault up -d --wait
sudo docker compose --project-directory /opt/vault ps
```

Check local health and fail-closed proxy boundary:

```sh
# Healthcheck must succeed on loopback:
curl -fsS --retry 5 --retry-delay 1 --retry-all-errors http://127.0.0.1:3300/healthz

# Direct API request without X-Proxy-Secret must fail closed (403):
curl -sS -o /dev/null -w '%{http_code}\n' http://127.0.0.1:3300/api/v1/vault/status
```

Check external HTTPS & Aegis protection:

```sh
# For --auth mtls: curl must exit 56 ("alert certificate required"). That refusal is the pass;
#   with the certificate from Step 2.5 (--cert <username>.crt --key <username>.key) expect 200.
# For --auth sso:  https://<vault-host> must redirect (302/307) to https://auth.<base-domain>/login.
curl -sSI --max-time 8 "https://${VAULT_HOST}"
```

---

## 3.4 — Post-Install Security Verification

- [ ] `vault-backend` and `vault-web` are both `Up (healthy)` in `sudo docker compose --project-directory /opt/vault ps`.
- [ ] `vault-backend` is attached **only** to the internal Compose network (`vault_vault_internal`, `Internal=true`, zero internet egress, no published host ports).
- [ ] `sudo ss -tulnp` confirms `vault-web` listens strictly on `127.0.0.1:3300` (not `0.0.0.0:3300`).
- [ ] `/opt/vault/.env` is `0600 root:root` with non-empty `VAULT_API_TOKEN` and `PROXY_SECRET`.
- [ ] `http://127.0.0.1:3300/healthz` returns `200`, and `http://127.0.0.1:3300/api/v1/vault/status` without `X-Proxy-Secret` fails closed (`403`).
- [ ] `sudo aegis projects list` shows `vault` pointing to `127.0.0.1:3300` with the intended auth mode and non-empty group(s), and Caddy issued a valid Let's Encrypt certificate for `<vault-host>`.
- [ ] External access enforces Aegis auth (mTLS rejection or SSO redirect), and an allowed user's certificate or login does open it.
- [ ] Backups note communicated to operator: encrypted database lives in Docker volume `vault_vault_data` (`/data/vault.db` is strictly client-encrypted ciphertext); in-app **Settings → Export encrypted backup** also produces portable `.encrypted.json` snapshots.

---

## 3.5 — Updating an Existing Install

The database volume, `VAULT_API_TOKEN` and `PROXY_SECRET` are kept:

```sh
VAULT_TAG="<tag>"
sudo sed -i "s/^IMAGE_TAG=.*/IMAGE_TAG=${VAULT_TAG}/" /opt/vault/.env
sudo docker compose --project-directory /opt/vault pull -q
sudo docker compose --project-directory /opt/vault up -d --wait
```
