# coldrun — Agent Entrypoint

This repository is the single entrypoint for provisioning and enrolling Linux VMs across project scopes. When asked to set up or enroll a VM, the caller only supplies the VM's connection details (host/IP, user, SSH key, optional port) and desired steps — every checklist, config profile, decision rule, and upstream artifact link is in this repo.

## Required Inputs (Collect Before Touching the Host)

Confirm these inputs before making any changes on the remote VM. If any required value is missing, ask the user first:

1. **Target access:** `<host-or-ip>`, `<ssh-user>`, `<ssh-key-path>` (and `<ssh-port>`, default `22`).
2. **Step 1 mode** (mandatory — never infer silently if ambiguous):
   - **`scratch`** — brand-new VM with no existing workloads or custom configuration to preserve.
   - **`enroll`** — existing, already-in-use machine being enrolled into a scope; every change must be audited against live services and approved before applying.
3. **Optional steps requested:**
   - **Step 2 (`aegis`)?** If yes: `<base-domain>`, whether to enable optional **webpanel** (subdomain, default `aegis`; group, default `sudo`), whether to enable optional **sso** portal (subdomain, default `auth`), and whether to bootstrap an initial admin user/credential.
   - **Step 3 (`vault`)?** If yes: `<vault-host>` (e.g., `vault.<base-domain>`), local loopback port (default `3300`), Aegis auth mode (default `mtls`, or `sso`/`mtls,sso`), and allowed Aegis group(s) (e.g., `sudo` or `vault`).

## Execution Order

Always run steps strictly in order:

1. **Recon (Read-Only):** Run `scripts/recon.sh` over SSH to capture a complete snapshot of OS, updates/CVEs, users/sudoers/keys, `sshd`, listening ports, firewall, Docker/VPN, `sysctl`, logging, and time sync without mutating anything.
2. **Step 1 — VM Check & Hardening:** Follow `steps/01-vm-hardening/README.md` (with deep rationale in `steps/01-vm-hardening/RATIONALE.md` and templates in `steps/01-vm-hardening/profiles/`).
   - In **`scratch`** mode: proceed through the baseline automatically once a non-root key-authenticated `sudo` user is confirmed, stopping only on hard blockers (e.g., EOL OS or missing non-root admin user).
   - In **`enroll`** mode: present the recon findings and a concrete **change & risk plan** first, wait for explicit user approval on every potentially disruptive change (closing ports, altering firewall/SSH, upgrading/rebooting, removing users/keys), then apply surgically.
3. **Step 2 — Install Aegis (Optional):** Follow `steps/02-aegis/README.md` using the release URLs and prebuilt GHCR images in `ARTIFACTS.md`.
4. **Step 3 — Install Vault (Optional):** Follow `steps/03-vault/README.md` using the release URLs and prebuilt GHCR images in `ARTIFACTS.md`.
5. **Final Check:** Follow `steps/99-final-check/README.md`: reboot (with approval in `enroll` mode), then confirm every setting, service and site again. The VM is not done before this passes.

## Non-Negotiable Safety Rules

- **Never lock yourself out of SSH:**
  - Never disable `PermitRootLogin` or `PasswordAuthentication` until a non-root `sudo` user with a working SSH public key has been verified with a **fresh** SSH login.
  - Always run `sudo sshd -t` and inspect effective settings with `sudo sshd -T` before reloading `ssh`/`sshd`.
  - Always test a **new** SSH connection after reloading `sshd` or enabling UFW, before declaring success.
- **Never blind-fire a firewall:**
  - Detect the actual active SSH port from `sshd -T` and allow it in UFW *before* enabling UFW.
  - Check for existing firewall managers (`firewalld`, `nftables`, custom `iptables`) and cloud-provider firewalls before installing/enabling UFW; never run two conflicting host firewalls at once.
  - Check for Docker/Podman/WireGuard/Tailscale before changing `net.ipv4.ip_forward` or `ufw` routed defaults, and check for SLAAC IPv6 (`ip -6 route` with `proto ra`) before touching `net.ipv6.conf.*.accept_ra`.
- **Keep secrets and host specifics out of this public repo:**
  - Never commit IPs, hostnames, SSH keys, `.p12`/`.pem` certs, API tokens, `.env` files, recon dumps, or local machine paths into `coldrun`.
  - Any credentials generated during provisioning (e.g., Aegis mTLS `.p12`, tokens, host SSH configs) belong only in the target scope's local `.magic/` directory outside git.

## Repo Maintenance Rules

- Keep `AGENTS.md`, `CLAUDE.md`, and `GEMINI.md` at the repo root identical (three real files, no symlinks).
- Keep all upstream release URLs, pinned versions, and GHCR image references centralized in `ARTIFACTS.md`.
- Keep `scripts/recon.sh` strictly read-only (zero package installs, zero file writes, zero service restarts, never print password hashes or private keys).
