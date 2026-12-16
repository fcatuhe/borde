# borde

Declarative `mise bootstrap` configuration for all machines (`vps` + `workstation` across Debian 13 arm64, Omarchy Arch Linux, and macOS). Pairs with [estive](https://github.com/fcatuhe/estive) for Paseo plugins and shared agent skills.

## Bootstrap any machine

Install standalone `mise` first (if not already present):

```bash
curl https://mise.run | sh
export PATH="$HOME/.local/bin:$PATH"
```

Then bootstrap with the exact same command on every host (`miserc.toml` maps each hostname to its role + OS + host layers):

```bash
mise bootstrap \
  --from https://github.com/fcatuhe/borde.git \
  --from-dir ~/repos/borde \
  --config-dir . \
  -E "$(hostname -s)" \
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

Check manual post-bootstrap steps (also printed automatically at the end of `mise bootstrap`):

```bash
mise run manual-steps        # pending only
mise run manual-steps --all  # full host checklist
```

## Layout

| File / Directory | Scope |
| --- | --- |
| `miserc.toml` | `[env_sets]` mapping every host (`fc-vps`, `azade-vps`, `fc-thinkpad`, `azade-thinkpad`, `fc-macbook-air`) to its layers |
| `config.toml` | All 5 hosts: shared `mise` tools, minimal cross-tool/auto-update `[env]`, quiet Claude/Codex/`agy`/Pi defaults, common Paseo non-provider defaults, `~/repos/estive` + skills, `manual-steps` checklist |
| `config.vps.toml` | Debian 13 arm64 Hetzner VPSes: apt repos/pkgs, zram, sysstat, journald, `03:00`/`03:30`/`04:00` timers, `sshd AllowUsers`, `tailscale --operator`, Paseo systemd unit + Tailscale binding, plain `bash`, cleanup |
| `config.workstation.toml` | Interactive workstations: `node`, `npm`, `agent-browser`, Paseo desktop shortcut tasks |
| `config.omarchy.toml` | Omarchy Arch Linux: Bitwarden, Brave Origin, Paseo desktop tarball, Pyrenean goat branding, lid-close + battery idle suspend, UPower 5% hibernate |
| `config.macos.toml` | macOS: Homebrew casks, Ghostty, VSCodium, macOS keyboard/dock/hotkey defaults |
| `config.<host>.toml` | Per-host tools, dotfiles, `authorized_keys`, git signing, Bitwarden/Airial setup |
| `files/` | Tracked dotfiles and templates mirrored cleanly by layer (`common/`, `workstation/`, `omarchy/`, `macos/`, `fc/`, `hosts/<host>/`) |

## Secrets & Credentials

- **Zero plaintext secrets in git, zero `~/.paseo/env`.**
- **Workstations:** Bitwarden Desktop + Bitwarden SSH agent (`~/.bitwarden-ssh-agent.sock` on Linux, sandboxed container socket on macOS) + `fnox.toml` for local config templates.
- **VPSes (Bitwarden + Airial):** Bitwarden CLI (`bw` on EU server) + `systemd-creds --user` encrypted master credential (`~/.config/credstore.encrypted/bw-master.cred`) mounted into Paseo via `LoadCredentialEncrypted=bw-master` (`$CREDENTIALS_DIRECTORY/bw-master` in non-swappable RAM). `estive` unlocks `bw` with `bw unlock --raw --passwordfile` and injects SSH keys, HTTPS/GitHub tokens, env vars, and Telegram bot tokens directly from Bitwarden.
- **One-time Bitwarden credstore setup on a VPS:**
  ```bash
  bw login
  systemd-creds encrypt --user --name=bw-master - ~/.config/credstore.encrypted/bw-master.cred
  mise bootstrap --only task
  systemctl --user restart dev.mise.paseo
  ```
