#!/usr/bin/env bash
# coldrun read-only Linux VM recon & audit snapshot.
#
# Usage (from operator workstation — never mutates the target host):
#   ssh -i <key> <user>@<host> 'sudo bash -s' < scripts/recon.sh
#
# Strictly read-only: installs nothing, writes nothing, restarts nothing,
# and never prints password hashes, private keys, or secret files.

set -u
export LC_ALL=C

have() { command -v "$1" >/dev/null 2>&1; }

section() {
  printf '\n========================================================================\n'
  printf '## %s\n' "$1"
  printf '========================================================================\n'
}

kv() {
  printf '%-26s %s\n' "$1:" "$2"
}

IS_ROOT=0
[ "$(id -u)" -eq 0 ] && IS_ROOT=1

section "0. META & PRIVILEGES"
kv "timestamp_utc" "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
kv "hostname" "$(hostname -f 2>/dev/null || hostname)"
kv "running_as" "$(id -un) (uid=$(id -u))$([ "$IS_ROOT" -eq 0 ] && printf ' [WARN: non-root — sshd -T, shadow, ufw, ss -p may be incomplete]')"
kv "uptime" "$(uptime -p 2>/dev/null || uptime)"

section "1. OS, KERNEL, HARDWARE & REBOOT STATE"
if [ -r /etc/os-release ]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  kv "distro" "${PRETTY_NAME:-unknown}"
  kv "id_version" "${ID:-unknown} ${VERSION_ID:-unknown} (${VERSION_CODENAME:-n/a})"
else
  kv "distro" "unknown (/etc/os-release missing)"
fi
kv "arch" "$(uname -m)"
kv "running_kernel" "$(uname -r)"

# Compare running kernel with latest installed kernel (Debian/Ubuntu or RHEL)
if have dpkg-query; then
  LATEST_KERN=$(dpkg-query -W -f='${Status}\t${Package}\n' 'linux-image-[0-9]*' 2>/dev/null \
    | awk -F'\t' '$1=="install ok installed" {print $2}' \
    | sed 's/^linux-image-//' | sort -V | tail -n1)
  [ -n "${LATEST_KERN:-}" ] && kv "latest_installed_kernel" "$LATEST_KERN"
elif have rpm; then
  LATEST_KERN=$(rpm -q kernel-core kernel 2>/dev/null | grep -v 'not installed' | sort -V | tail -n1 || true)
  [ -n "${LATEST_KERN:-}" ] && kv "latest_installed_kernel" "$LATEST_KERN"
fi

if have systemd-detect-virt; then
  kv "virtualization" "$(systemd-detect-virt 2>/dev/null || echo none)"
fi
kv "cloud_init" "$([ -d /etc/cloud ] && echo present || echo absent)"

if [ -f /var/run/reboot-required ]; then
  kv "reboot_required" "YES (/var/run/reboot-required)"
  if [ -r /var/run/reboot-required.pkgs ]; then
    printf '  reboot_pkgs: %s\n' "$(tr '\n' ' ' < /var/run/reboot-required.pkgs)"
  fi
elif have needs-restarting; then
  if needs-restarting -r >/dev/null 2>&1; then
    kv "reboot_required" "no"
  else
    kv "reboot_required" "YES (needs-restarting -r)"
  fi
else
  kv "reboot_required" "no flag detected"
fi

printf '\n-- CPU / RAM / Swap --\n'
kv "cpus" "$(nproc 2>/dev/null || echo unknown)"
have free && free -h
printf '\n-- Disk Usage --\n'
df -h -x tmpfs -x devtmpfs -x squashfs 2>/dev/null || df -h

section "2. PACKAGES, PENDING UPDATES & KNOWN VULNERABILITIES"
if have apt-get; then
  kv "pkg_manager" "apt"
  # Read-only simulation against local apt cache (does NOT run apt-get update)
  APT_STAMP=""
  if [ -f /var/lib/apt/periodic/update-success-stamp ]; then
    APT_STAMP=$(date -u -r /var/lib/apt/periodic/update-success-stamp '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || true)
  elif [ -d /var/lib/apt/lists ]; then
    APT_STAMP=$(stat -c '%y' /var/lib/apt/lists 2>/dev/null | cut -d. -f1 || true)
  fi
  kv "apt_cache_mtime" "${APT_STAMP:-unknown}"
  UPG_OUT=$(apt-get -s upgrade 2>/dev/null || true)
  UPG_CNT=$(printf '%s\n' "$UPG_OUT" | grep -c '^Inst ' || true)
  SEC_CNT=$(printf '%s\n' "$UPG_OUT" | grep '^Inst ' | grep -ci 'security' || true)
  kv "pending_upgrades_cached" "$UPG_CNT (security: $SEC_CNT)"
  if [ "$SEC_CNT" -gt 0 ]; then
    printf -- '-- Security packages (cached) --\n'
    printf '%s\n' "$UPG_OUT" | grep '^Inst ' | grep -i 'security' | head -n 30
  fi
  if dpkg-query -W -f='${Status}' unattended-upgrades 2>/dev/null | grep -q 'install ok installed'; then
    kv "unattended_upgrades" "installed ($(systemctl is-active unattended-upgrades 2>/dev/null || echo inactive))"
    [ -r /etc/apt/apt.conf.d/20auto-upgrades ] && sed 's/^/  /' /etc/apt/apt.conf.d/20auto-upgrades
  else
    kv "unattended_upgrades" "NOT installed"
  fi
  if have needrestart; then
    NR_VER=$(dpkg-query -W -f='${Version}' needrestart 2>/dev/null || echo unknown)
    kv "needrestart_version" "$NR_VER"
  fi
  if have pro; then
    printf -- '-- Ubuntu Pro fixable CVEs (read-only) --\n'
    PRO_OUT=$(pro cves --fixable 2>/dev/null || true)
    if [ -n "$PRO_OUT" ]; then
      printf '%s\n' "$PRO_OUT" | head -n 30
    else
      pro security-status --format tabular 2>/dev/null | head -n 25 || true
    fi
  fi
  if have debsecan; then
    printf -- '-- debsecan fixed CVEs (top 20) --\n'
    SUITE="${VERSION_CODENAME:-}"
    if [ -n "$SUITE" ]; then
      debsecan --suite "$SUITE" --only-fixed 2>/dev/null | head -n 20 || true
    else
      debsecan --only-fixed 2>/dev/null | head -n 20 || true
    fi
  fi
elif have dnf; then
  kv "pkg_manager" "dnf"
  dnf -q --cacheonly updateinfo summary security 2>/dev/null || true
  kv "dnf_automatic" "$(systemctl is-enabled dnf-automatic.timer 2>/dev/null || echo not-configured)"
elif have apk; then
  kv "pkg_manager" "apk"
  apk version -l '<' 2>/dev/null | head -n 30 || true
else
  kv "pkg_manager" "other/unknown"
fi

section "3. USERS, PRIVILEGED GROUPS, SUDOERS & SSH KEYS"
printf -- '-- UID 0 accounts (should ONLY be root) --\n'
awk -F: '$3 == 0 {print "  " $1 " (uid=" $3 ", shell=" $7 ")"}' /etc/passwd

printf -- '\n-- Interactive login accounts --\n'
awk -F: '$7 !~ /(nologin|false|sync|halt|shutdown)$/ {print "  " $1 " (uid=" $3 ", home=" $6 ", shell=" $7 ")"}' /etc/passwd

printf -- '\n-- Password status (hashes NEVER printed) --\n'
if [ "$IS_ROOT" -eq 1 ] && [ -r /etc/shadow ]; then
  awk -F: '
    {
      u=$1; p=$2;
      if (p == "") state="EMPTY_PASSWORD_CRITICAL";
      else if (p ~ /^!/ || p == "*" || p == "!!") state="locked";
      else state="password_set";
      if (state != "locked" || u == "root") print "  " u ": " state;
    }
  ' /etc/shadow
else
  echo "  (skipped: requires root to read /etc/shadow)"
fi

printf -- '\n-- Privileged groups --\n'
for grp in sudo wheel admin docker lxd adm; do
  if getent group "$grp" >/dev/null 2>&1; then
    printf '  %s\n' "$(getent group "$grp")"
  fi
done

printf -- '\n-- Sudoers drop-ins & active rules --\n'
if [ "$IS_ROOT" -eq 1 ]; then
  ls -la /etc/sudoers.d/ 2>/dev/null || true
  grep -rnE '^[^#[:space:]]' /etc/sudoers /etc/sudoers.d/ 2>/dev/null | grep -E 'NOPASSWD|ALL=|Defaults' | head -n 40 || true
else
  echo "  (skipped: requires root)"
fi

printf -- '\n-- Authorized SSH keys inventory --\n'
for ak in /root/.ssh/authorized_keys /home/*/.ssh/authorized_keys; do
  [ -e "$ak" ] || continue
  PERM=$(stat -c '%a %U:%G' "$ak" 2>/dev/null || true)
  DIR_PERM=$(stat -c '%a %U:%G' "$(dirname "$ak")" 2>/dev/null || true)
  COUNT=$(grep -vcE '^[[:space:]]*(#|$)' "$ak" 2>/dev/null || true)
  COUNT="${COUNT:-0}"
  printf '  %s (file=%s, dir=%s, keys=%s)\n' "$ak" "$PERM" "$DIR_PERM" "$COUNT"
  awk '!/^[[:space:]]*(#|$)/ {
    type=$1; comment=(NF>=3 ? $3 : "(no-comment)");
    if ($1 ~ /^(from=|command=|restrict|no-)/) { type=$2; comment=(NF>=4 ? $4 : "(opts)"); }
    printf "    - %s %s\n", type, comment;
  }' "$ak" 2>/dev/null || true
done

section "4. OPENSSH DAEMON (sshd)"
kv "ssh_version" "$(ssh -V 2>&1 || echo unknown)"
if have systemctl; then
  for unit in ssh.service ssh.socket sshd.service sshd.socket; do
    STATE=$(systemctl is-active "$unit" 2>/dev/null || true)
    EN=$(systemctl is-enabled "$unit" 2>/dev/null || true)
    if [ "$STATE" != "inactive" ] && [ -n "$STATE" ] || [ "$EN" = "enabled" ]; then
      kv "unit_${unit}" "active=${STATE:-unknown} enabled=${EN:-unknown}"
    fi
  done
fi

printf -- '\n-- Drop-ins in /etc/ssh/sshd_config.d/ (evaluated first-match-wins!) --\n'
if [ -d /etc/ssh/sshd_config.d ]; then
  ls -la /etc/ssh/sshd_config.d/ 2>/dev/null || true
  for f in /etc/ssh/sshd_config.d/*.conf; do
    [ -r "$f" ] || continue
    printf '  >>> %s\n' "$f"
    grep -vE '^[[:space:]]*(#|$)' "$f" 2>/dev/null | sed 's/^/    /' || true
  done
else
  echo "  (no /etc/ssh/sshd_config.d directory)"
fi

printf -- '\n-- Effective sshd -T security parameters --\n'
if [ "$IS_ROOT" -eq 1 ] && have sshd; then
  sshd -T 2>/dev/null | grep -E '^(port|listenaddress|permitrootlogin|pubkeyauthentication|passwordauthentication|kbdinteractiveauthentication|challengeresponseauthentication|permitemptypasswords|authenticationmethods|allowusers|allowgroups|denyusers|denygroups|maxauthtries|logingracetime|clientaliveinterval|clientalivecountmax|x11forwarding|allowtcpforwarding|allowagentforwarding|permittunnel|permituserenvironment|loglevel) ' | sort
else
  echo "  (skipped: requires root and sshd)"
fi

printf -- '\n-- SSH Host Keys --\n'
ls -la /etc/ssh/ssh_host_*_key 2>/dev/null || true

section "5. NETWORK, ROUTES, LISTENING PORTS & FIREWALL"
printf -- '-- Interfaces & IPs --\n'
if have ip; then
  ip -brief addr show 2>/dev/null || true
  printf -- '\n-- IPv6 default routes (check for "proto ra" SLAAC before disabling accept_ra!) --\n'
  ip -6 route show default 2>/dev/null || echo "  (none)"
fi

printf -- '\n-- Listening sockets (ss -tulnp) --\n'
if have ss; then
  ss -tulnp 2>/dev/null || true
elif have netstat; then
  netstat -tulnp 2>/dev/null || true
fi

printf -- '\n-- Firewall managers --\n'
if have ufw; then
  kv "ufw" "installed"
  if [ "$IS_ROOT" -eq 1 ]; then
    ufw status verbose 2>/dev/null | sed 's/^/  /' || true
    [ -r /etc/default/ufw ] && grep -E '^(IPV6|DEFAULT_.*_POLICY)=' /etc/default/ufw | sed 's/^/  default: /'
  fi
else
  kv "ufw" "NOT installed"
fi

if have firewall-cmd; then
  kv "firewalld" "$(systemctl is-active firewalld 2>/dev/null || echo installed)"
  [ "$IS_ROOT" -eq 1 ] && firewall-cmd --list-all 2>/dev/null | sed 's/^/  /' || true
fi

if have nft && [ "$IS_ROOT" -eq 1 ]; then
  NFT_TABLES=$(nft list tables 2>/dev/null | tr '\n' '; ')
  kv "nftables_tables" "${NFT_TABLES:-none}"
fi

if have iptables && [ "$IS_ROOT" -eq 1 ]; then
  if iptables -L DOCKER-USER -n >/dev/null 2>&1; then
    kv "iptables_DOCKER_USER" "present"
    iptables -L DOCKER-USER -n -v 2>/dev/null | sed 's/^/  /'
  fi
fi

printf -- '\n-- Containers & VPNs (routing/forwarding dependencies) --\n'
for bin in docker podman containerd wg tailscale zerotier-cli; do
  if have "$bin"; then
    kv "tool_${bin}" "installed ($(command -v "$bin"))"
  fi
done
if have docker && [ "$IS_ROOT" -eq 1 ]; then
  docker ps --format '  container={{.Names}} image={{.Image}} ports={{.Ports}}' 2>/dev/null || true
fi

section "6. KERNEL & NETWORK SYSCTL STATE"
SYSCTL_KEYS=(
  net.ipv4.ip_forward
  net.ipv6.conf.all.forwarding
  net.ipv4.conf.all.rp_filter
  net.ipv4.tcp_syncookies
  net.ipv4.conf.all.accept_redirects
  net.ipv6.conf.all.accept_redirects
  net.ipv4.conf.all.send_redirects
  net.ipv4.conf.all.accept_source_route
  net.ipv6.conf.all.accept_source_route
  net.ipv4.icmp_echo_ignore_broadcasts
  net.ipv4.icmp_ignore_bogus_error_responses
  net.ipv4.conf.all.log_martians
  net.ipv6.conf.all.accept_ra
  kernel.randomize_va_space
  fs.suid_dumpable
  fs.protected_hardlinks
  fs.protected_symlinks
  kernel.kptr_restrict
  kernel.dmesg_restrict
  kernel.yama.ptrace_scope
  kernel.unprivileged_bpf_disabled
)
for k in "${SYSCTL_KEYS[@]}"; do
  val=$(sysctl -n "$k" 2>/dev/null || echo "n/a")
  printf '  %-42s = %s\n' "$k" "$val"
done

section "7. SECURITY DAEMONS, LOGGING, TIME SYNC & EXISTING STACK"
for svc in fail2ban sshguard crowdsec auditd rsyslog apparmor systemd-timesyncd chrony chronyd ntpd; do
  if have systemctl && systemctl list-unit-files "${svc}.service" 2>/dev/null | grep -q "^${svc}\.service"; then
    kv "svc_${svc}" "active=$(systemctl is-active "$svc" 2>/dev/null || true) enabled=$(systemctl is-enabled "$svc" 2>/dev/null || true)"
  fi
done

if have aa-status && [ "$IS_ROOT" -eq 1 ]; then
  if aa-status --enabled 2>/dev/null; then
    AA_PROFILES=$(aa-status --show=profiles --count 2>/dev/null | awk '/^[0-9]+$/ {print; exit}')
    if [ -z "${AA_PROFILES:-}" ]; then
      AA_PROFILES=$(aa-status 2>/dev/null | awk '/profiles are loaded/ {print $1; exit}')
    fi
    kv "apparmor_status" "enabled (profiles=${AA_PROFILES:-unknown})"
  else
    kv "apparmor_status" "disabled"
  fi
fi
if have getenforce; then
  kv "selinux" "$(getenforce 2>/dev/null || echo unknown)"
fi

if have timedatectl; then
  kv "time_sync" "$(timedatectl show -p NTPSynchronized -p Timezone --value 2>/dev/null | tr '\n' ' ')"
fi

if have journalctl; then
  kv "journal_disk_usage" "$(journalctl --disk-usage 2>/dev/null || true)"
  kv "journal_persistent" "$([ -d /var/log/journal ] && echo yes || echo volatile)"
fi
kv "auth_log_file" "$([ -f /var/log/auth.log ] && echo present || echo absent)"

printf -- '\n-- Existing Web Proxies / Aegis / Vault --\n'
for svc in caddy nginx apache2 httpd traefik haproxy aegis vault-server; do
  if have "$svc" || (have systemctl && systemctl list-unit-files "${svc}.service" 2>/dev/null | grep -q "^${svc}\.service"); then
    kv "stack_${svc}" "bin=$(command -v "$svc" 2>/dev/null || echo none) svc=$(systemctl is-active "$svc" 2>/dev/null || echo inactive)"
  fi
done
[ -f /etc/caddy/Caddyfile ] && kv "caddyfile" "present (/etc/caddy/Caddyfile)"
[ -d /opt/aegis-frontend ] && kv "aegis_frontend_dir" "present (/opt/aegis-frontend)"
[ -d /opt/aegis-sso ] && kv "aegis_sso_dir" "present (/opt/aegis-sso)"
[ -d /opt/vault ] && kv "vault_dir" "present (/opt/vault)"

printf '\n-- Recon complete (read-only) --\n'
