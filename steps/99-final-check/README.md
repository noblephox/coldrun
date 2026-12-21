# Final Check — Reboot & Re-Verify

Run this last, after every requested step. Some settings look right until the first reboot, so a VM that was never rebooted is not verified. In `enroll` mode, reboot only with explicit approval; otherwise report this check as not done.

## 1. Reboot and wait for the *new* boot

SSH can still answer from the old boot for up to a minute, so compare boot IDs. From your workstation:

```sh
vm() { ssh -i <ssh-key-path> -p <port> -o ControlPath=none -o ConnectTimeout=5 <ssh-user>@<host> "$@"; }
OLD=$(vm cat /proc/sys/kernel/random/boot_id)
vm 'sudo systemctl reboot'
for _ in $(seq 1 40); do
  sleep 3
  NEW=$(vm cat /proc/sys/kernel/random/boot_id 2>/dev/null)
  [ -n "$NEW" ] && [ "$NEW" != "$OLD" ] && break
done
[ -n "$NEW" ] && [ "$NEW" != "$OLD" ] && echo "new boot" || echo "STILL THE OLD BOOT OR UNREACHABLE"
```

## 2. Every kernel setting still holds

On the VM. It must print only `checked`:

```sh
awk -F= '!/^[[:space:]]*(#|$)/ {gsub(/[[:space:]]/, "", $1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $1, $2}' /etc/sysctl.d/99-coldrun.conf |
while read -r key want; do
  have=$(sudo sysctl -n "$key" | tr -s '[:space:]' ' ' | sed 's/ $//')
  [ "$have" = "$want" ] || echo "MISMATCH $key want=$want have=$have"
done; echo checked
```

A mismatch means something overwrites the value at boot; see Step 1, Domain 6.

## 3. Everything came back by itself

- [ ] `systemctl is-system-running` prints `running` (allow a minute), and `systemctl --failed` is empty.
- [ ] `sudo ufw status` is `active` and `sudo fail2ban-client status sshd` answers.
- [ ] Step 2, if installed: `sudo aegis status` answers, and `caddy`, `aegis` and `docker` are active.
- [ ] All containers are healthy: `sudo docker ps --format '{{.Names}} {{.Status}}'`.
- [ ] From outside the VM: each site answers for an allowed user and refuses everyone else (2.5, 3.3).
- [ ] Generated credentials are in the scope's local `.magic/`, and none are left on the VM.
