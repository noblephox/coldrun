# Step 1 — Hardening Rationale & Real-World Pitfalls

This document explains **why** each control in [Step 1](README.md) exists, what attack or operational failure it prevents, and the modern Linux / cloud-image pitfalls that routinely break naive hardening scripts.

---

## 1. OS Lifecycle, Updates & Known Vulnerabilities

### Why it matters
Hardening configs cannot compensate for unpatched kernel, `glibc`, `OpenSSL`, or `OpenSSH` vulnerabilities. Internet-facing VMs are scanned for high-profile CVEs within minutes of booting.

### Key nuances & pitfalls
- **EOL distributions are a hard stop:** Once a distro leaves standard/LTS security maintenance, `apt upgrade` reports "0 upgraded" while leaving dozens of critical CVEs unpatched. Always check `/etc/os-release` against vendor support dates first.
- **Disk upgrades don't patch running memory:** Upgrading `openssl`, `glibc`, or the kernel on disk leaves running daemons linked against the old vulnerable libraries until restarted (or rebooted for the kernel). Check `/var/run/reboot-required` (Debian/Ubuntu) or `needs-restarting -r` (RHEL) and `needrestart`.
- **`needrestart` CVE-2024-48990:** Versions of `needrestart` older than `3.8` contained local privilege escalation flaws via interpreter environment handling. Always upgrade `needrestart` before trusting it in multi-user environments.
- **CVE scanners vs package cache:** `apt-get -s upgrade` only shows packages with a newer version in configured repos. Tools like `pro cves --fixable` (Ubuntu), `debsecan --only-fixed` (Debian), and `dnf updateinfo list cves` (RHEL/Rocky) map installed versions directly to CVEs, including unpatched or ESM-gated issues.
- **Unattended upgrades vs surprise reboots:** Automating security-only upgrades (`*-security` origin) closes the exposure window on routine CVEs. However, enabling `Automatic-Reboot "true"` blindly on an `enroll`ed VM can drop live workloads mid-request — keep auto-reboot `false` by default and handle kernel reboots intentionally.

---

## 2. Accounts, Sudoers & SSH Key Hygiene

### Why it matters
Credential abuse and misconfigured privilege escalation are the fastest paths from a minor foothold to full host takeover.

### Key nuances & pitfalls
- **UID 0 audit:** Any account with UID `0` in `/etc/passwd` *is* `root`, regardless of username.
- **Shadow status without leaking hashes:** Checking whether accounts have empty passwords (`""`), active passwords, or locked passwords (`!`, `*`) should never print `/etc/shadow` hashes into terminal logs or agent transcripts.
- **`docker` group == root:** Any user in the `docker` group can mount `/` into a privileged container and become `root` trivially. Always inventory `docker` group members alongside `sudo`/`wheel`.
- **Cloud-init default users:** Cloud images create provider users (`ubuntu`, `debian`, `admin`, `ec2-user`, etc.) with `NOPASSWD: ALL` in `/etc/sudoers.d/90-cloud-init-users`. In `scratch` mode you can replace or tighten this; in `enroll` mode, never delete an existing user or `sudoers.d` file without confirming no automation or human depends on it.
- **Weak SSH keys:** Legacy `ssh-dss` (DSA) and short RSA (`< 2048` bits) keys are deprecated/insecure; prefer `ssh-ed25519` (or RSA `>= 4096` / ECDSA P-256).

---

## 3. OpenSSH (`sshd`) — Drop-In Precedence & Socket Activation Traps

### Why it matters
SSH is the primary management plane exposed to the public internet. Disabling root login and password/keyboard-interactive auth eliminates brute-force and credential-stuffing attacks entirely.

### Real-world pitfalls
1. **`sshd_config.d` first-match-wins + Cloud-Init override:**
   - Modern Debian 12+ and Ubuntu 22.04/24.04 place `Include /etc/ssh/sshd_config.d/*.conf` at the **top** of `/etc/ssh/sshd_config`.
   - OpenSSH uses **first-match-wins** semantics across included files in lexicographical order.
   - Cloud providers commonly drop `/etc/ssh/sshd_config.d/50-cloud-init.conf` or `60-cloudimg-settings.conf` setting `PasswordAuthentication yes`.
   - **Trap:** Naming your hardening file `99-hardening.conf` causes cloud-init's `50-cloud-init.conf` to win silently!
   - **Fix:** Name our drop-in **`00-coldrun.conf`**, audit/clean cloud-init drop-ins, persist `ssh_pwauth: false` in `/etc/cloud/cloud.cfg.d/`, and **always verify live parsed config with `sudo sshd -T`**.
2. **Ubuntu 22.10+ / 24.04 `ssh.socket` activation:**
   - Ubuntu switched OpenSSH to systemd socket activation (`ssh.socket`). Editing `Port` in `sshd_config` alone does not change the port bound by `ssh.socket` unless you override `ListenStream` in `ssh.socket` and restart it.
3. **Version-specific directives break startup:**
   - Newer OpenSSH 9.8+ options (e.g. `PerSourcePenalties` tweaks) fail syntax checks on Ubuntu 24.04's OpenSSH 9.6 or Debian 12's OpenSSH 9.2. Keep the baseline portable across OpenSSH 8.9–10.x and always run `sudo sshd -t` before reloading.
4. **Modern crypto defaults:**
   - OpenSSH 9.x already defaults to strong AEAD ciphers (`chacha20-poly1305`, `aes256-gcm`), modern KEX (`sntrup761x25519`, `curve25519`), and disables `ssh-rsa` SHA-1. Hardcoding cipher lists needlessly can *downgrade* future post-quantum KEX upgrades; only pin algorithms if auditing an older OpenSSH (`< 8.9`).
5. **`AllowTcpForwarding` trade-off:**
   - Disabling forwarding (`AllowTcpForwarding no`, `AllowAgentForwarding no`, `PermitTunnel no`) reduces lateral movement if an account is compromised, **but** breaks `ssh -L` port forwarding and VS Code / jump-host tunnels. Decide explicitly per VM rather than breaking operator workflows silently.

---

## 4. Host Firewall (`ufw`) & The Docker Bypass Trap

### Why it matters
Default-deny ingress ensures that an accidentally misconfigured service binding to `0.0.0.0` (databases, admin UIs, metrics exporters, dev servers) is not exposed to the internet.

### Real-world pitfalls
1. **Docker bypasses UFW completely:**
   - Publishing a port with `docker run -p 8080:80` inserts `DNAT` rules into `PREROUTING` and `ACCEPT` rules into `FORWARD`. Traffic to containers never traverses UFW's `INPUT` chain, so port `8080` is wide open to the internet even when `ufw status` says only `22, 80, 443` are allowed.
   - **Primary defense:** Always publish internal container ports to loopback (`-p 127.0.0.1:8080:80`) or use `network_mode: host` listening strictly on `127.0.0.1` (the pattern used by Aegis's optional web panel and SSO portal), letting Caddy terminate TLS on `80`/`443`.
   - **Defense-in-depth (`DOCKER-USER` chain):** Docker explicitly reserves the `DOCKER-USER` chain to run *before* Docker's own `FORWARD` rules. Adding a `DOCKER-USER` block in `/etc/ufw/after.rules` (and `/etc/ufw/after6.rules` for IPv6) blocks unapproved external ingress to Docker bridges while preserving container outbound and inter-container traffic:
     ```text
     # BEGIN UFW AND DOCKER
     *filter
     :ufw-user-forward - [0:0]
     :DOCKER-USER - [0:0]
     -A DOCKER-USER -j ufw-user-forward
     -A DOCKER-USER -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN
     -A DOCKER-USER -m conntrack --ctstate INVALID -j DROP
     -A DOCKER-USER -i docker0 -o docker0 -j ACCEPT
     -A DOCKER-USER -s 10.0.0.0/8 -j RETURN
     -A DOCKER-USER -s 172.16.0.0/12 -j RETURN
     -A DOCKER-USER -s 192.168.0.0/16 -j RETURN
     -A DOCKER-USER -j DROP
     COMMIT
     # END UFW AND DOCKER
     ```
     *(Adjust private subnets / interfaces in `enroll` mode if containers intentionally expose public ports, and verify externally — never test firewall blocks from `localhost`!)*
   - **Never set `"iptables": false` in `/etc/docker/daemon.json`:** it breaks container egress and bridge DNS/routing unless you manually reimplement Docker NAT.
2. **Competing firewall managers:**
   - Running `ufw` alongside `firewalld` or custom `nftables` tables causes nondeterministic rule drops on reboot. Always detect what is active first.
3. **IPv6 exposure:**
   - Many cloud VMs have a public IPv6 address automatically. If `/etc/default/ufw` has `IPV6=no`, all IPv6 ports stay wide open. Always keep `IPV6=yes`.
4. **HTTP/3 (QUIC) on UDP 443:**
   - Stock Caddy v2 (used by Aegis in Step 2) serves HTTP/3 over `443/udp` by default. Allowing `443/udp` alongside `443/tcp` enables QUIC; omitting it gracefully falls back to TCP HTTP/2.
5. **`ufw limit` vs `ufw allow` on SSH:**
   - `ufw limit 22/tcp` drops new connections exceeding 6 per 30 seconds from one IP. That can throttle automated agents or Ansible/CI opening rapid consecutive SSH commands without `ControlMaster`. Pairing `ufw allow 22/tcp` with `fail2ban` blocks abusive failed auths without punishing valid key-authenticated automation.

---

## 5. Brute-Force Protection (`fail2ban`) & The `journald` Pitfall

### Why it matters
Even when password login is disabled, bots continuously hammer port 22, filling logs and risking `MaxStartups` connection-slot exhaustion.

### The Debian 12+ / Ubuntu 24.04+ trap
Modern minimal cloud images often omit `rsyslog`, so `/var/log/auth.log` does not exist — OpenSSH logs exclusively to `systemd-journald`. Default `fail2ban` configs expecting `/var/log/auth.log` either crash on startup (`Have not found any log file for sshd jail`) or silently ban nothing.

**Fix:** Install `python3-systemd` alongside `fail2ban` and set `backend = systemd` on the `[sshd]` jail (see [profiles/fail2ban-sshd.local](profiles/fail2ban-sshd.local)).

---

## 6. Kernel & Network `sysctl` Hardening

### Why it matters
Hardens the TCP/IP stack against spoofing, ICMP redirects, SYN floods, and source-routed packets, and hardens userland/kernel boundaries against local privilege escalation (`ASLR`, `suid_dumpable`, `protected_hardlinks/symlinks`, `ptrace_scope`, `kptr_restrict`, `dmesg_restrict`, `unprivileged_bpf_disabled`).

### Context-dependent knobs that break real servers if applied blindly
| Sysctl | What breaks if blindly set | Rule |
|---|---|---|
| `net.ipv4.ip_forward = 0` / `net.ipv6.conf.all.forwarding = 0` | Breaks Docker bridge networking, Kubernetes, WireGuard, Tailscale subnet routers, and NAT gateways. | Only set `0` on hosts with **no** container bridges or VPN routing. |
| `net.ipv6.conf.*.accept_ra = 0` | Breaks IPv6 completely on cloud providers (Hetzner, GCP, DO, AWS, Vultr) that advertise the default IPv6 gateway via SLAAC Router Advertisements (`proto ra`). | Check `ip -6 route show default` first; skip if `proto ra` is present. |
| `net.ipv4.conf.*.rp_filter = 1` | Strict reverse-path filtering can drop valid packets on multi-homed VMs or WireGuard/Tailscale asymmetric routes. | Use `1` on standard single-NIC VMs; use `2` (loose) if multi-homed/VPN. |

---

## 7. Time Sync, Logging, MAC & Operational Hygiene

- **NTP / Time Sync (`chrony` or `systemd-timesyncd`):** Clock drift breaks ACME/TLS validation, mTLS certificate `NotBefore`/`NotAfter` checks (Aegis), SSO cookie expiry, forensic log correlation, and RFC 6238 TOTP codes (Vault).
- **Persistent, bounded `journald`:** Volatile-only journals vanish on reboot (destroying incident evidence); unbounded persistent journals can fill `/` and crash SQLite/Caddy/Docker. Setting `Storage=persistent`, `SystemMaxUse=500M`, and `MaxRetentionSec=30day` solves both.
- **AppArmor / SELinux:** Keep enabled and enforcing; never disable MAC to work around a misconfigured path or permission.
- **Swap on small VMs:** Cloud VMs with `512 MiB–2 GiB` RAM often ship with zero swap. Adding a small `0600` swapfile or `zram` prevents sudden OOM kills during `apt` upgrades or container image pulls.
