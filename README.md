# coldrun

Agentic entrypoint and step-by-step runbooks for checking, hardening, and provisioning Linux VMs across project scopes.

Give an agent only the target VM's **IP/host**, **SSH user**, and **SSH key** (plus which mode and optional steps to run) — everything else (audit script, hardening baselines, decision gates, upstream installers, and prebuilt image links) lives in this repository.

## Pipeline

Every VM run follows up to three sequential steps. Step 1 is always required; Steps 2 and 3 are optional.

| Step | Name | Status | Required | Entry Doc |
|---|---|---|---|---|
| **1** | **VM Check & Hardening** | Ready | Yes | [steps/01-vm-hardening/README.md](steps/01-vm-hardening/README.md) |
| **2** | **Install Aegis** *(CA, Caddy proxy, optional panel & SSO)* | Ready | Optional | [steps/02-aegis/README.md](steps/02-aegis/README.md) |
| **3** | **Install Vault** *(zero-knowledge credentials & TOTP vault)* | Ready | Optional | [steps/03-vault/README.md](steps/03-vault/README.md) |

## Step 1 Modes

Step 1 supports two explicit modes — never guess which one applies:

- **`scratch`** — Brand-new VM with no existing workloads or custom configuration to preserve. Runs recon, applies the full hardening baseline (updates, SSH lockdown, UFW firewall, fail2ban, kernel/network `sysctl`, logging/NTP hygiene), and verifies live access.
- **`enroll`** — Existing, already-in-use machine being enrolled into a scope. Runs read-only recon first, produces a **risk & diff plan** highlighting running services, non-standard open ports, existing users/keys, Docker/VPN routing, and firewall conflicts, waits for explicit approval on anything destructive, and applies changes surgically without breaking active workloads.

## Repository Layout

- [AGENTS.md](AGENTS.md) (`CLAUDE.md`, `GEMINI.md`) — Agent entrypoint, input contract, mode rules, and execution loop.
- [ARTIFACTS.md](ARTIFACTS.md) — Single source of truth for upstream release URLs, installers, SHA-256 verification, and prebuilt container images.
- [scripts/recon.sh](scripts/recon.sh) — Read-only, zero-mutation Linux host audit script (pipe over SSH in one round-trip).
- [steps/01-vm-hardening/](steps/01-vm-hardening/README.md) — Step 1 playbook, deep research [RATIONALE.md](steps/01-vm-hardening/RATIONALE.md), and reference config templates in `profiles/`.
- [steps/02-aegis/](steps/02-aegis/README.md) — Optional Step 2 playbook for deploying [Aegis v2](https://github.com/noblephox/aegis) (+ optional web panel and SSO portal).
- [steps/03-vault/](steps/03-vault/README.md) — Optional Step 3 playbook for deploying [Vault](https://github.com/noblephox/vault) behind Aegis.
- [steps/99-final-check/](steps/99-final-check/README.md) — Reboot and re-verify everything; always the last step.

## Quick Start (for an Agent or Operator)

1. Provide the target connection details: `<host-or-ip>`, `<ssh-user>`, `<ssh-key-path>` (and optional `<ssh-port>`, default `22`), plus the Step 1 mode (`scratch` or `enroll`) and which optional steps to run (Step 2 `aegis` with `<base-domain>` and optional `webpanel`/`sso`; Step 3 `vault` with `<vault-host>`, auth mode, and groups).
2. Follow [AGENTS.md](AGENTS.md) from top to bottom.
3. Start with a read-only recon pass:
   ```sh
   ssh -i <ssh-key-path> -p <port> <ssh-user>@<host> 'sudo bash -s' < scripts/recon.sh
   ```
4. Execute Step 1 ([steps/01-vm-hardening/README.md](steps/01-vm-hardening/README.md)), then optionally Step 2 ([steps/02-aegis/README.md](steps/02-aegis/README.md)) and Step 3 ([steps/03-vault/README.md](steps/03-vault/README.md)).

## License

MIT — see [LICENSE](LICENSE).
