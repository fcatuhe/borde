# vps-bootstrap

Declarative `mise bootstrap` configuration for Debian 13 (trixie) arm64 agent VPSes across Hetzner CAX11–CAX41.

## Layout

- `config.toml` — shared across every VPS (base packages, NodeSource 26, Tailscale, unattended-upgrades, zram, journald, sysstat, Paseo + daily mise upgrade units, shared CLI tools).
- `config.<hostname>.toml` — per-host tools and setup tasks (`config.fc-agents.toml`, `config.azade-vps.toml`).
- `miserc.local.toml` (git-ignored) — written by `--save-env` so each host remembers its `-E <hostname>` automatically.

## Bootstrap a VPS

Install standalone `mise` first:

```bash
curl https://mise.run | sh
export PATH="$HOME/.local/bin:$PATH"
```

Then link `~/.config/mise` to this repository and bootstrap for the host:

```bash
mise bootstrap \
  --from https://github.com/fcatuhe/vps-bootstrap.git \
  --config-dir . \
  -E "$(hostname)" \
  --save-env
```

Preview without applying:

```bash
mise bootstrap --dry-run
mise bootstrap plan
```

Re-apply after pushing changes:

```bash
mise bootstrap --update
```

## Conventions & Rules

- **Upgrades (Europe/Paris):**
  - `03:00 (+5m)` `apt-daily.timer` — refresh package lists
  - `03:30 (+5m)` `apt-daily-upgrade.timer` — `unattended-upgrades` (Debian + Tailscale + NodeSource), auto-clean unused kernels/deps, auto-reboot `now` (with users) if needed
  - `04:00 (+5m)` `dev.mise.mise-upgrade-daily.timer` — `mise self-update -y` + `mise upgrade -y`, then restart `dev.mise.paseo` if `daemonVersion != paseo --version`
- **Swap (`zram`):** `zstd`, `min(100% RAM, 8 GiB)` across CAX11–CAX41 (`PERCENT=100` on ≤8 GiB, `SIZE=8192` on >8 GiB), `vm.swappiness=150`, `vm.page-cluster=0`, `tmp.mount` masked.
- **Logs & metrics:** `journald` capped at `256M` / `1month`; `sysstat` sampling every 1 minute with 28-day retention (`sar`).
- **Security & networking:** relies on Hetzner Cloud firewall + Tailscale (no host `ufw` or `fail2ban`), restricts SSH via `AllowUsers $USER`, grants `tailscale --operator=$USER`, configures `gh auth setup-git` when logged in, allows Paseo to accept both short and Tailscale MagicDNS hostnames in `daemon.hostnames`, and keeps login + Paseo on `bash`.
- **CLI updates:** `AGY_CLI_DISABLE_AUTO_UPDATE=true` and `DISABLE_AUTOUPDATER=1` keep `mise` as the single owner of CLI upgrades; fast-moving agent CLIs bypass the 24h release-age delay via `minimum_release_age_excludes`.
