# borde

Declarative `mise bootstrap` configuration for all machines (`workstation`, `agent`, and `services` across Debian 13 arm64, Omarchy Arch Linux, and macOS). Pairs with [estive](https://github.com/fcatuhe/estive) for Paseo plugins and shared agent skills.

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
| `miserc.toml` | `[env_sets]` mapping every host (`fc-vps`, `azade-vps`, `crooz`, `fc-thinkpad`, `azade-thinkpad`, `fc-macbook-air`) to its layers |
| `config.toml` | All hosts: `experimental = true`, `DO_NOT_TRACK`, `bootstrap` and `manual-steps` tasks |
| `config.dev.toml` | Developer and agent hosts (`workstation` + `agent`): shared `mise` tools (`agy`, `claude`, `codex`, `gdu`, `gh`, `ruby`), `~/repos/estive` + skills, shared Paseo/Claude/Codex/Agy defaults |
| `config.server.toml` | All Linux servers (`agent` + `services`): base apt pkgs, zram, sysstat, journald cap, masked `tmp.mount`, `99-hostname.cfg`, `unattended-upgrades` (no auto-reboot by default), `sshd AllowUsers`, plain `bash` |
| `config.agent.toml` | Headless Debian 13 arm64 agent hosts (`fc-vps`, `azade-vps`): Brave Origin + Xvfb + Openbox, Node 26, Tailscale, Bubblewrap/Airial, Paseo systemd unit, Bitwarden `systemd-creds`, 03:30 auto-reboot, cleanup |
| `config.services.toml` | Public Docker service servers (`crooz`, later `patoumatic`): Docker CE + daemon log/live-restore config, `ufw`, `fail2ban`, SSH hardening |
| `config.workstation.toml` | Interactive workstations: `node`, `npm`, `agent-browser`, Paseo desktop shortcut tasks |
| `config.omarchy.toml` | Omarchy Arch Linux: Bitwarden, Brave Origin, Paseo desktop tarball, Pyrenean goat branding, lid-close + battery idle suspend, UPower 5% hibernate |
| `config.macos.toml` | macOS: Homebrew casks, Ghostty, VSCodium, macOS keyboard/dock/hotkey defaults |
| `config.<host>.toml` | Per-host tools, dotfiles, `authorized_keys`, git signing, Bitwarden/Airial, or Docker stacks (`crooz`) |
| `files/` | Tracked dotfiles, templates, and stacks mirrored by layer (`common/`, `agent/`, `workstation/`, `omarchy/`, `macos/`, `fc/`, `hosts/<host>/`) |

## Secrets & Credentials

- **Zero plaintext secrets in git, zero `~/.paseo/env`.**
- **Workstations:** Bitwarden Desktop + Bitwarden SSH agent (`~/.bitwarden-ssh-agent.sock` on Linux, sandboxed container socket on macOS) + `fnox.toml` for local config templates.
- **VPSes (`systemd-creds` + Bitwarden/Airial):** All host-level Paseo secrets live encrypted via `systemd-creds --user` in `~/.config/credstore.encrypted/<name>.cred` and are decrypted on `dev.mise.paseo` startup into RAM tmpfs (`$CREDENTIALS_DIRECTORY/<name>`, i.e. `/run/user/<uid>/paseo-creds/<name>`). Use `mise run cred:set <name>` to add/update a credential (`bw-master`, `slack-mcp-client-secret`, etc.) and `mise run cred:list` to inspect.
- **One-time Bitwarden credstore setup on a VPS:**
  ```bash
  bw login
  mise run cred:set bw-master
  systemctl --user restart dev.mise.paseo
  ```
