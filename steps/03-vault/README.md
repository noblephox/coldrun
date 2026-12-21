# Step 3 — Install Vault *(Optional — Not Ready Yet)*

> **Status: Skipped / Planned.**
>
> [Vault](https://github.com/noblephox/vault) (zero-knowledge encrypted credentials and TOTP vault) does not have finalized release artifacts or a production deployment flow yet. **Skip this step for now.**

## Planned Scope (Future)

Once Vault publishes verified releases and prebuilt container images (tracked in [ARTIFACTS.md](../../ARTIFACTS.md)), this step will cover:

1. Pulling pinned Vault backend + frontend release artifacts / GHCR images.
2. Deploying behind Aegis (`127.0.0.1` loopback binding, `PROXY_SECRET` + `BACKEND_TOKEN`, SQLite volume persistence and encrypted backup policy).
3. Registering the Vault project in Aegis (`sudo aegis projects add vault ...`) with appropriate auth mode and groups.
4. Post-deploy health and security verification.
