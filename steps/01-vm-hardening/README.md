# Step 1 — VM Check & Hardening

Baseline security audit and hardening for Linux VMs (primary target: Debian 12+ / Ubuntu 22.04–24.04 LTS; RHEL/Rocky/Alma equivalents noted where they differ).

Read [RATIONALE.md](RATIONALE.md) for the security reasoning, threat model, and cloud-specific pitfalls behind every control in this playbook.

---

## Mode Contract: `scratch` vs `enroll`

Before applying **any** change, confirm the mode with the caller:

| Aspect | `scratch` (brand-new VM) | `enroll` (existing in-use VM) |
|---|---|---|
| **Risk posture** | Nothing on the VM to break; apply full baseline opinionated hardening. | Live services, users, ports, tunnels, or firewall rules may exist; breaking them causes an outage. |
| **Approval gate** | Proceed directly after Recon unless a hard blocker appears (EOL OS, missing non-root SSH user). | **Stop after Recon.** Present the Risk & Diff Plan and get explicit approval before mutating SSH, users, firewall, packages, or kernel settings. |
| **Open ports** | Lock down strictly to SSH (detected port) + `80/tcp` + `443/tcp` (+ optional `443/udp` for HTTP/3). | Inventory every exposed socket first; explicitly classify each extra port as *keep*, *move behind reverse proxy (`127.0.0.1`)*, or *close*. |
| **Users & keys** | Ensure dedicated non-root sudo user; lock `root` password; remove unused/cloud default accounts only if confirmed. | Never delete existing users, SSH keys, or sudo rules without explicit sign-off; flag weak/unknown keys and `NOPASSWD: ALL`. |
| **Updates & reboot** | Upgrade all packages; reboot if kernel/core libs require it. | Report pending & security updates; apply only with approved maintenance window; **never reboot unannounced**. |
| **Firewall** | Install & enable `ufw` cleanly. | If `firewalld`, custom `nftables`, or Docker bridge rules are active, plan migration or adapt — never stack two firewall managers. |

---

## Golden Anti-Lockout Rules (Both Modes)

1. **Non-root key access before lockdown:** Never set `PermitRootLogin no` or `PasswordAuthentication no` until a non-root `sudo`-capable user has been verified with a **fresh** key-only SSH login.
2. **Validate before reload:** Run `sudo sshd -t` AND inspect effective config with `sudo sshd -T` before reloading `ssh`/`sshd`.
3. **Allow the real SSH port before enabling UFW:** Read the effective port from `sudo sshd -T | awk '/^port / {print $2}'` (never blindly assume `22`) and add the UFW allow/limit rule *before* `ufw --force enable`.
4. **Live verification in a fresh, non-multiplexed SSH session:** After reloading `sshd` or enabling `ufw`, test a brand-new SSH connection with `-o ControlMaster=no -o ControlPath=none` (otherwise `ControlMaster auto` silently reuses your existing socket and produces false positives!).

---

## Phase A — Read-Only Recon & Audit

Run the zero-mutation recon script over SSH:

```sh
ssh -i <ssh-key-path> -p <port> <ssh-user>@<host> 'sudo bash -s' < scripts/recon.sh
```

*(If initial login is `root` without `sudo`, omit `sudo` and run `'bash -s'`.)*

Review all 7 sections of the output and record every finding:
1. **OS & Lifecycle:** Distro, version, EOL status, running vs latest installed kernel, `reboot-required`, CPU/RAM/swap/disk.
2. **Updates & CVEs:** Pending upgrades, security upgrades, `unattended-upgrades`, `needrestart` version, `pro security-status` / `debsecan` / `dnf updateinfo`.
3. **Accounts & Access:** UID 0 accounts, interactive shells, empty/set passwords, `sudo`/`wheel`/`docker` members, `sudoers.d` rules, all `authorized_keys` files & key types.
4. **OpenSSH:** Version, `ssh.socket` vs `ssh.service`, existing drop-ins in `/etc/ssh/sshd_config.d/` (especially `50-cloud-init.conf` / `60-cloudimg-settings.conf`), effective `sshd -T` settings.
5. **Network & Firewall:** Public/private IPs, IPv6 default route (`proto ra` check!), every `0.0.0.0`/`::` listener in `ss -tulnp`, active firewall (`ufw`/`firewalld`/`nftables`), Docker/Podman/WireGuard/Tailscale presence & exposed container ports.
6. **Kernel & Sysctl:** Current values of forwarding, `rp_filter`, redirects, `accept_ra`, ASLR, `kptr_restrict`, `dmesg_restrict`, `yama.ptrace_scope`, BPF hardening.
7. **Daemons & Hygiene:** `fail2ban`/`sshguard`, `rsyslog` vs `journald` persistence, AppArmor/SELinux, NTP time sync, existing web proxies (`caddy`, `nginx`, `apache2`, `traefik`), existing `aegis`.

---

## Phase B — Decision Gate (`enroll` Mandatory, `scratch` Blocker Check)

### Hard Blockers (Stop in BOTH modes)
- **End-of-Life OS** (no active security patches, e.g. Debian 10, Ubuntu 20.04 Standard without ESM, CentOS 7/8): advise rebuilding on a supported LTS release instead of polishing an unpatchable OS.
- **UID 0 non-root account** or **empty password in `/etc/shadow`** or **unknown suspicious listener/cron**: halt and investigate before proceeding.
- **No non-root admin user yet** (logged in as `root`): create and verify a non-root `sudo` user with SSH key *first* (Domain 2).

### `enroll` Mode Risk & Diff Plan
Before making any change in `enroll` mode, summarize to the user:
1. Current OS, pending security updates, known CVEs, and whether a reboot will be needed.
2. Every currently exposed public port (`0.0.0.0`/`::`) outside `22`/`80`/`443` and what process owns it.
3. Existing users, SSH keys, and `sudoers` rules (noting any anomalies).
4. Detected firewall manager, Docker/VPN routing dependencies (`ip_forward`, `DOCKER-USER`), and IPv6 SLAAC (`proto ra`) status.
5. Exact list of changes you plan to apply, grouped into **safe/non-disruptive** vs **needs confirmation**.

Proceed to Phase C only after the user approves.

---

## Phase C — Apply Hardening (7 Domains)

### Domain 1 — OS Updates, Vulnerability Check & Auto Security Patching

1. **Refresh metadata and inspect pending security updates & CVEs:**
   - **Debian / Ubuntu:**
     ```sh
     sudo apt-get update
     apt-get -s upgrade | grep -i '^Inst .*security' || true
     ```
     For CVE visibility:
     - Ubuntu: `sudo pro cves --fixable` (if `ubuntu-advantage-tools` is installed)
     - Debian: `sudo apt-get install -y debsecan && debsecan --suite "$(. /etc/os-release && echo "$VERSION_CODENAME")" --only-fixed`
   - **RHEL / Rocky / Alma:**
     ```sh
     sudo dnf updateinfo list security
     sudo dnf updateinfo list cves
     ```
2. **Apply updates:**
   - **Debian / Ubuntu:**
     ```sh
     sudo DEBIAN_FRONTEND=noninteractive apt-get upgrade -y
     ```
     *(In `scratch` mode, `apt-get full-upgrade -y` is also fine for fresh cloud images; in `enroll` mode, prefer `upgrade` and review any held-back/removed packages first.)*
   - **RHEL / Rocky / Alma:** `sudo dnf upgrade --security -y` (or full `dnf upgrade -y` if approved).
3. **Check stale libraries & reboot requirement:**
   - Inspect `/var/run/reboot-required` (Debian/Ubuntu) or `needs-restarting -r` (RHEL).
   - If `needrestart` is installed, verify its version is `>= 3.8` (fixes CVE-2024-48990) before relying on it; run `sudo needrestart -r l` (list-only) to see services holding deleted libraries.
4. **Enable automatic security-only updates:**
   - **Debian / Ubuntu:**
     ```sh
     sudo DEBIAN_FRONTEND=noninteractive apt-get install -y unattended-upgrades apt-listchanges
     ```
     Ensure `/etc/apt/apt.conf.d/20auto-upgrades` enables daily updates and security upgrades:
     ```text
     APT::Periodic::Update-Package-Lists "1";
     APT::Periodic::Unattended-Upgrade "1";
     APT::Periodic::AutocleanInterval "7";
     ```
     Keep `Unattended-Upgrade::Automatic-Reboot "false";` by default (especially in `enroll` mode; only enable scheduled reboots if explicitly desired in `scratch`).
   - **RHEL / Rocky / Alma:** install `dnf-automatic`, set `upgrade_type = security` and `apply_updates = yes`, enable `dnf-automatic.timer`.

### Domain 2 — Users, Sudoers & SSH Key Hygiene

1. **Ensure a dedicated non-root admin user exists** (if currently logging in as `root` in `scratch` mode):
   ```sh
   NEW_USER="<admin-user>"
   sudo useradd -m -s /bin/bash -G sudo "$NEW_USER"
   sudo install -d -m 0700 -o "$NEW_USER" -g "$NEW_USER" "/home/${NEW_USER}/.ssh"
   # Copy or write the operator's public key to /home/${NEW_USER}/.ssh/authorized_keys (mode 0600)
   ```
   Configure sudo for `$NEW_USER` (prefer explicit sudoers drop-in validated with `visudo -cf /etc/sudoers.d/<file>`). **Immediately verify** a fresh SSH login + `sudo -n true` (or `sudo id`) as `$NEW_USER` before continuing.
2. **Audit & fix permissions:**
   - `.ssh` directories: `0700`; `authorized_keys`: `0600`.
   - Reject/remove weak keys (`ssh-dss`, RSA `< 2048` bits) after confirming replacement keys work.
   - Verify `/etc/passwd` (`0644`), `/etc/shadow` (`0640` or `0600`), `/etc/ssh/ssh_host_*_key` (`0600`).
3. **Lock `root` password** (optional in `enroll` if cloud console recovery relies on root password — check provider console behavior first; standard in `scratch`):
   ```sh
   sudo passwd -l root
   ```
4. **Audit privileged groups:**
   - Confirm every member of `sudo`, `wheel`, and `docker` (remember: `docker` group membership is root-equivalent).

### Domain 3 — OpenSSH Hardening (`sshd`)

1. **Check drop-in precedence & cloud-init overrides:**
   - OpenSSH evaluates `Include /etc/ssh/sshd_config.d/*.conf` **first-match-wins** in lexicographical order.
   - Install [profiles/00-coldrun-sshd.conf](profiles/00-coldrun-sshd.conf) as `/etc/ssh/sshd_config.d/00-coldrun.conf` so it takes precedence over `50-cloud-init.conf` and `60-cloudimg-settings.conf`.
   - Also check `/etc/ssh/sshd_config` to confirm `Include /etc/ssh/sshd_config.d/*.conf` appears near the top (above any `PasswordAuthentication` / `PermitRootLogin` lines).
   - If `/etc/ssh/sshd_config.d/50-cloud-init.conf` sets `PasswordAuthentication yes`, remove or override it and add `/etc/cloud/cloud.cfg.d/99-coldrun-ssh.cfg` with `ssh_pwauth: false` so cloud-init does not re-enable passwords on reboot.
2. **Adjust deliberate trade-offs in `00-coldrun.conf` before reloading:**
   - `AllowUsers` / `AllowGroups`: leave commented out unless the caller names the allowed users; login is key-only either way. If you set it, it **must include every legitimate SSH user**, including users a cloud console adds on the fly (e.g. GCP browser SSH).
   - `AllowTcpForwarding`: default `no` in strict profile; set to `local` if operators/agents use SSH port forwarding (`ssh -L`).
   - Do **not** blindly change `Port 22` unless explicitly requested; if you do on Ubuntu 22.10+/24.04 with `ssh.socket`, you must also update/override `ssh.socket` (`systemctl edit ssh.socket` + `daemon-reload` + `restart ssh.socket`).
3. **Validate, reload, and live-test:**
   ```sh
   sudo sshd -t
   sudo sshd -T | grep -E '^(port|permitrootlogin|passwordauthentication|pubkeyauthentication|kbdinteractiveauthentication|permitemptypasswords|authenticationmethods|allowtcpforwarding|x11forwarding|loglevel) '
   sudo systemctl reload ssh 2>/dev/null || sudo systemctl reload sshd
   ```
   **Mandatory verification:** from your workstation, open a **fresh, non-multiplexed** SSH session (`-o ControlMaster=no -o ControlPath=none`) with the non-root user + key and confirm it succeeds; confirm `root` login and password auth are both rejected:
   ```sh
   ssh -i <ssh-key-path> -p <port> -o ControlMaster=no -o ControlPath=none <ssh-user>@<host> 'echo "SSH OK as $(id -un)"'
   try() { ssh -F /dev/null -p <port> -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "$@" true; }
   try -o PubkeyAuthentication=no -o PasswordAuthentication=yes <ssh-user>@<host>
   try -i <ssh-key-path> root@<host>
   ```
   Both must print `Permission denied (publickey)`; any other error (timeout, host key) proves nothing. If root never had this key, the second one passes regardless, so `sshd -T` showing `permitrootlogin no` is the real proof.

### Domain 4 — Host Firewall (`ufw`) & Network Exposure

1. **Check for conflicting firewalls first:**
   - If `firewalld` is active (RHEL/Rocky/Alma or custom Debian), either manage rules with `firewall-cmd` instead of installing `ufw`, or explicitly migrate in `enroll` mode only with approval. Never run `ufw` and `firewalld` simultaneously.
2. **Install UFW (Debian/Ubuntu) and ensure IPv6 parity:**
   ```sh
   sudo DEBIAN_FRONTEND=noninteractive apt-get install -y ufw
   ```
   Verify `/etc/default/ufw` has `IPV6=yes` if the VM has any IPv6 interface.
3. **Apply default-deny policy and allow required ports BEFORE enabling:**
   ```sh
   SSH_PORT=$(sudo sshd -T | awk '/^port / {print $2; exit}')
   sudo ufw default deny incoming
   sudo ufw default allow outgoing
   # Use 'allow' (paired with fail2ban) to avoid false rate-limit drops on parallel agent/CI SSH sessions;
   # or use 'limit' if fail2ban is not installed.
   sudo ufw allow "${SSH_PORT}/tcp" comment 'SSH'
   sudo ufw allow 80/tcp comment 'HTTP (ACME / redirect)'
   sudo ufw allow 443/tcp comment 'HTTPS'
   # Optional: enable UDP 443 if Caddy HTTP/3 (QUIC) is desired (recommended for Step 2 Aegis)
   sudo ufw allow 443/udp comment 'HTTP/3 QUIC'
   ```
   - In **`enroll`** mode: also add explicit `ufw allow` rules for every approved active service port from Phase B *before* enabling UFW!
4. **Enable and verify:**
   ```sh
   sudo ufw --force enable
   sudo ufw status verbose
   ```
   Trust `ufw status`: `systemctl is-active ufw` can say `inactive` until the next reboot.
   **Mandatory verification:** test a fresh, non-multiplexed SSH connection (`-o ControlMaster=no -o ControlPath=none`) immediately after enabling UFW.
5. **Docker + UFW bypass defense (if Docker is installed or planned):**
   - Remember: Docker's `-p 8080:80` writes `PREROUTING`/`FORWARD` DNAT rules that **bypass UFW's `INPUT` chain**.
   - **Primary rule:** Always bind local-only containers to `127.0.0.1` (`-p 127.0.0.1:PORT:PORT`) or use `network_mode: host` bound to `127.0.0.1` (as Aegis panel/SSO do).
   - **Defense-in-depth:** If the host runs arbitrary Docker containers with bridge ports, wire UFW into the `DOCKER-USER` chain in `/etc/ufw/after.rules` (and `/etc/ufw/after6.rules` for IPv6) as documented in [RATIONALE.md](RATIONALE.md#4-host-firewall-ufw--the-docker-bypass-trap). Never set `"iptables": false` in `daemon.json`.
6. **Cloud-level firewall note:** Remind the operator that cloud security groups / VPC firewalls (GCP, AWS, Hetzner, etc.) act *outside* the VM — ensure ports `22`, `80`, `443` match there too and unused cloud-level ports are closed.

### Domain 5 — Brute-Force Protection (`fail2ban`)

Even with key-only SSH, `fail2ban` stops connection-slot exhaustion (`MaxStartups` DoS) and log flooding.

1. **Install `fail2ban` and systemd journal bindings** (Debian 12+ / Ubuntu 24.04+ often omit `rsyslog` and have no `/var/log/auth.log`!):
   ```sh
   sudo DEBIAN_FRONTEND=noninteractive apt-get install -y fail2ban python3-systemd
   ```
2. **Install [profiles/fail2ban-sshd.local](profiles/fail2ban-sshd.local)** to `/etc/fail2ban/jail.d/coldrun-sshd.local` (adjust `port` if SSH uses a non-22 port).
3. **Validate, enable, and restart** *(explicitly `restart` — `apt-get install fail2ban` starts the unit before `coldrun-sshd.local` exists, so `enable --now` alone does not load the new jail settings!)*:
   ```sh
   sudo fail2ban-client -t
   sudo systemctl enable fail2ban
   sudo systemctl restart fail2ban
   # fail2ban.service is Type=simple; wait briefly for its socket to bind
   for _ in 1 2 3 4 5; do sudo fail2ban-client ping >/dev/null 2>&1 && break; sleep 1; done
   sudo fail2ban-client status sshd
   sudo fail2ban-client get sshd bantime
   ```
   Confirm `fail2ban-client status sshd` reports `Journal matches` (not a crash on missing `/var/log/auth.log`) and `bantime` matches `3600`.

### Domain 6 — Kernel & Network Hardening (`sysctl`)

Install [profiles/99-coldrun-sysctl.conf](profiles/99-coldrun-sysctl.conf) to `/etc/sysctl.d/99-coldrun.conf`, **checking the three context-dependent knobs first**:

1. **`net.ipv4.ip_forward` & `net.ipv6.conf.all.forwarding`:**
   - **DO NOT set to `0`** if Docker, Podman, Kubernetes, WireGuard, Tailscale, or VPN/router forwarding is installed or planned (including Docker for Aegis webpanel/SSO or Vault).
   - **Cloud-image caveat (e.g. GCP `60-gce-network-security.conf`):** Some cloud images ship a lower-numbered sysctl file setting `net.ipv4.ip_forward = 0`. If Docker is installed or planned on such a host, explicitly set `net.ipv4.ip_forward = 1` in `/etc/sysctl.d/99-coldrun.conf` so a future `sysctl --system` does not reset forwarding back to `0` and break Docker bridges.
2. **`net.ipv4.conf.*.rp_filter = 1`:**
   - Safe on single-homed VMs. Use `2` (loose) if the host has asymmetric routing, multiple NICs, or WireGuard/Tailscale policy routing.
3. **`net.ipv6.conf.*.accept_ra = 0`:**
   - **DO NOT set to `0`** if `ip -6 route show default` contains `proto ra` (cloud SLAAC IPv6) — doing so kills IPv6 connectivity!

Apply and verify:
```sh
sudo sysctl --system
sudo sysctl net.ipv4.tcp_syncookies net.ipv4.conf.all.accept_redirects kernel.randomize_va_space fs.suid_dumpable
```

**Make it survive a reboot (Debian/Ubuntu).** Two services write their own values after `sysctl.d` is applied at boot:

```sh
# ufw loads /etc/ufw/sysctl.conf, which turns log_martians back off:
sudo sed -i -E 's#^(net/ipv4/conf/(all|default)/log_martians)=0#\1=1#' /etc/ufw/sysctl.conf
# Ubuntu's crash reporter sets fs.suid_dumpable=2 when it starts:
if systemctl cat apport.service >/dev/null 2>&1; then sudo systemctl disable --now apport.service; fi
```

In `enroll` mode, ask before disabling `apport`: it stops local crash reports. Only the reboot in the [final check](../99-final-check/README.md) proves these values stick.

### Domain 7 — System Hygiene: Time Sync, Logging, MAC, Swap & Services

1. **Time synchronization (critical for TLS/ACME, mTLS, SSO sessions, and TOTP):**
   - Confirm `timedatectl show -p NTPSynchronized --value` is `yes` (via `systemd-timesyncd` or `chrony`). If not, install/enable `chrony` or `systemd-timesyncd` and verify sync.
2. **Journald persistence & disk cap:**
   - Create `/etc/systemd/journald.conf.d/coldrun.conf`:
     ```ini
     [Journal]
     Storage=persistent
     SystemMaxUse=500M
     MaxRetentionSec=30day
     ```
   - Apply: `sudo systemctl restart systemd-journald`.
3. **Mandatory Access Control:**
   - Verify AppArmor (`sudo aa-status`) on Debian/Ubuntu or SELinux (`getenforce`) on RHEL/Rocky is enabled and enforcing. Do not disable it.
4. **Unused listening services:**
   - Re-check `ss -tulnp`. Disable unused legacy services (`rpcbind`, `avahi-daemon`, `cups`, etc.) if present (with approval in `enroll` mode).
5. **Swap / OOM safety (low-RAM VMs <= 2 GiB):**
   - If `free -h` shows `0B` swap on a `<= 2 GiB` VM, recommend adding a small swapfile (`1–2G`, mode `0600`) or `zram-tools` so `apt`/Docker builds don't trigger the OOM killer.
6. **Reboot if required:**
   - If `/var/run/reboot-required` exists (new kernel/libc):
     - In `scratch`: reboot and wait for SSH to return cleanly.
     - In `enroll`: report that a reboot is required and reboot only if explicitly approved.

---

## Phase D — Post-Hardening Verification Checklist

Run and report all checks before moving to Step 2:

- [ ] **Fresh SSH test:** New SSH connection as non-root user with key succeeds.
- [ ] **Root & password rejected:** `sshd -T` confirms `permitrootlogin no`, `passwordauthentication no`, `kbdinteractiveauthentication no`, `permitemptypasswords no`, `pubkeyauthentication yes`.
- [ ] **Firewall active:** `sudo ufw status verbose` is `active`, default `deny (incoming)`, and only approved ports (`SSH`, `80/tcp`, `443/tcp`, optional `443/udp`, plus approved `enroll` ports) are open.
- [ ] **Listening sockets clean:** `sudo ss -tulnp` shows no unexpected public (`0.0.0.0`/`::`) listeners.
- [ ] **Fail2ban healthy:** `sudo fail2ban-client status sshd` is active and reading `systemd` journal.
- [ ] **Updates & CVEs addressed:** Pending security updates = `0` (or documented exception in `enroll`), `unattended-upgrades` active, reboot state resolved or clearly reported.
- [ ] **Sysctl & NTP & MAC:** `sysctl` applied without breaking IPv6/Docker, NTP synchronized (`yes`), AppArmor/SELinux active, journald persistent and bounded.
