# dotfiles: niri + DankMaterialShell on Arch Linux, managed with chezmoi

[![ci](https://github.com/martinvalentine/dotfiles/actions/workflows/ci.yml/badge.svg)](https://github.com/martinvalentine/dotfiles/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

A working niri + DankMaterialShell desktop and a zsh/Ghostty terminal on a fresh Arch install,
from one interactive script that backs up before it writes.

## Is this for you?

- **For:** Arch Linux, Wayland, a normal user with sudo.
- **Not for:** other distros, Hyprland, theming or ricing (out of scope here).

## Hardware / GPU drivers

x86_64 only. The repo installs no GPU driver on purpose; install yours before or after the script:

- **AMD:** `mesa`, `vulkan-radeon` (plus `lib32-vulkan-radeon` for Steam).
- **Intel:** `mesa`, `vulkan-intel` (plus `lib32-vulkan-intel`), and `intel-media-driver` for video decode.
- **NVIDIA:** `nvidia-open` (or `nvidia`) and `nvidia-utils` with kernel modesetting, plus extra
  niri/Wayland steps from the [niri wiki](https://github.com/YaLTeR/niri/wiki/Nvidia).

When pacman or yay asks you to choose a provider for `vulkan-driver` or `lib32-vulkan-driver`, pick
the one that matches your GPU. Never accept the default blindly.

## Quick install

```bash
git clone https://github.com/martinvalentine/dotfiles ~/dotfiles
~/dotfiles/install.sh --dry-run
~/dotfiles/install.sh
```

> [!CAUTION]
> - Read `install.sh` first.
> - It refuses to run as root, and refuses if you already use chezmoi with another repo.
> - Every file it would change is copied and verified into `~/.config_backup/dotfiles-<timestamp>/`
>   before anything is written. Keep your own backup anyway.

| Flag | Effect |
|---|---|
| `--all` | answer yes to every question (needs `--skip-aur` without a terminal) |
| `--dry-run` | show what would happen; change nothing and never call sudo |
| `--skip-aur` | do not install AUR packages (and do not bootstrap yay) |
| `--restore <dir>` | put back the files saved in a backup folder and stop chezmoi from managing them |
| `--help` | show the usage text |

## What's inside

DMS is the Arch package `dux-shell`. Pick any row; each component is independent.

| Component | Tools | Managed paths | File kind | Why |
|---|---|---|---|---|
| `niri-dms` (default) | niri, dux-shell, quickshell, matugen, greetd, `dux-greeter-git` (AUR), portals, cliphist, ghostty | `~/.config/niri`, `~/.config/dms`, `~/.config/environment.d/90-dms.conf` | regular; `create_` starters for the `dms/*.kdl` includes; `modify_` for DMS `settings.json` | the desktop |
| `terminal` (default) | zsh, Ghostty, starship, fzf, zoxide, eza, bat, fastfetch, neovim | `~/.zshrc`, `~/.config/ghostty`, `~/.config/starship` | regular; `create_` for the Ghostty color theme | the shell |
| `input-vi` | fcitx5 with Bamboo | `~/.config/fcitx5`, `~/.config/environment.d/ime.conf` | regular | Vietnamese typing |
| `fonts` | JetBrains Mono and Fira Code Nerd Fonts, Noto (UI, CJK, emoji) | none (packages only) | n/a | glyphs the configs expect |

`packages/base.txt` (git, chezmoi, gitleaks, jq) is installed with every component.
The package lists are `packages/*.txt`; `aur:` marks AUR packages.

## What `install.sh` does

1. Checks it is safe to run: not root, Arch, no foreign chezmoi setup.
2. Asks which components you want (`?` lists a component's packages).
3. Shows a plan: packages to install and files that would change.
4. Offers `sudo pacman -Syu`, installs the packages with pacman, then AUR packages with yay.
5. Backs up every file chezmoi would change, and verifies the copies.
6. Applies the configs with chezmoi, sets `core.hooksPath` to `.githooks`, and prints next steps.

Re-running it is safe, and adds or removes components. If the AUR step fails the configs are
still applied and the exit code is non-zero with a summary.

## Other way to install (advanced)

```bash
sudo pacman -S chezmoi jq gitleaks
chezmoi init <your-fork-url>
chezmoi diff
chezmoi apply
git -C "$(chezmoi source-path)/.." config core.hooksPath .githooks
```

This route **installs no packages and makes no backups**. Never use `init --apply` for a first run.
For unattended runs, add `--promptMultichoice "Components to install=niri-dms/terminal"`
(values are `/`-joined) or `--promptDefaults` to `chezmoi init`.

## Keybindings

Press `Mod+Shift+/` for niri's built-in overlay. The full list is in
[docs/keybindings.md](docs/keybindings.md), generated from `home/dot_config/niri/dms/binds.kdl`.

## Daily use

```bash
dots-save ["message"]   # copy this machine's changes into the repo, scan, commit, push
dots-sync [-y]          # pull the repo, show the diff, back up, apply (-y skips the question)
chezmoi add <file>      # start managing a new file
chezmoi diff            # what apply would change
chezmoi edit <file>     # edit the repo copy of a file
chezmoi cd              # go to the repo
```

- `dots-save` pushes to **your** origin, so fork first. The default message is
  `chore(dots): save <YYYY-MM-DD HH:MM>`.
- `dots-sync` installs nothing; it tells you when `packages/` changed, so re-run `install.sh`.
- After `chezmoi add`, also add the target to `tests/managed-all.txt`.

## How files are managed

Deliberate choices; please don't "fix" them.

- User configs are not templates, so `chezmoi re-add` keeps working.
- `create_` files are starters and never update an existing machine. Delete the target to get the
  new starter.
- DMS `settings.json` is merged (`modify_`): keys the repo lacks are kept, and machine keys
  (displays, wallpaper, paths) stay local.
- `~/.zshrc.local` is unmanaged.
- Copy mode, no symlinks.

## Make it yours

- Fork the repo, and set your own git identity with a noreply email.
- Machine-only shell lines go in `~/.zshrc.local` (sourced by `.zshrc`, never tracked):

  ```zsh
  export PATH="$HOME/tools/bin:$PATH"
  alias work='cd ~/projects/work'
  ```

- Put your monitors in `~/.config/niri/dms/outputs.kdl`. It is never tracked.
- **`binds.kdl` launches apps that no package list installs**: nemo, spotify-launcher, obsidian,
  brave, notion-app and code. Install them or edit `home/dot_config/niri/dms/binds.kdl`.
- Edit `packages/*.txt` to change what gets installed.

## Manual steps outside `$HOME`

Greeter, dual-boot clock, DMS plugins and fork settings: [docs/manual-steps.md](docs/manual-steps.md).

## Troubleshooting

- **`chezmoi diff` shows a fcitx5 `profile` change.** fcitx5 rewrites it; see the troubleshooting page.
- **A `create_` file did not update.** Starters never overwrite; delete the target and apply.
- **`install.sh` says chezmoi is set up for another source.** Move `~/.config/chezmoi` aside, as the message says.
- **A commit is blocked.** The leak check found something; read the `LEAK` line and fix it.
- **`dots-save` refuses.** Hooks are inactive, or the repo is behind its remote (run `dots-sync`).

More in [docs/troubleshooting.md](docs/troubleshooting.md). When you open an issue, paste your
`chezmoi doctor` output **after redacting paths and hostnames**.

## Undo / uninstall

```bash
~/dotfiles/install.sh --restore ~/.config_backup/dotfiles-<timestamp>
```

`RESTORE.txt` in the backup folder has the same one-liner. To stop managing your files while
keeping them, move its config aside:
`mv ~/.config/chezmoi ~/.config/chezmoi.disabled-$(date +%Y%m%d%H%M%S)`.

> [!WARNING]
> `chezmoi purge` also deletes the source clone, including any unpushed commits.

## Privacy and security

Never tracked: shell history, ssh and gnupg data, credentials, `*.env`, DMS machine state and
plugins, monitor config, and anything on your local denylist
(`~/.config/dotfiles/leak-denylist`, mode 600).

Layers, all running `scripts/check-leaks.sh`: a pre-commit hook (staged changes), a pre-push hook
(pushed commits), `dots-save`, and CI (full history). Checks: gitleaks, denylist names, niri
`output` blocks, the `outputs.kdl` placeholder, the DMS settings template, and local literals.
Hooks can be bypassed, so CI is the backstop. Report a leak through GitHub private vulnerability
reporting; see [SECURITY.md](SECURITY.md).

## Contributing

```bash
git config core.hooksPath .githooks   # once per clone; install.sh does it for its own clone
tests/run.sh                          # unit tests
docker run --rm -v "$PWD:/src:ro" archlinux:latest bash /src/tests/container-test.sh
```

The container test refuses to run outside a container; use `podman` in place of `docker` if you
prefer. Use atomic Conventional Commits, and never commit hardware info.

## Notice

The git history was rewritten on 2026-11-28. Re-clone any copy made before that date.

## Credits and license

Thanks to niri, DankMaterialShell, chezmoi, the hyprdots install idea and sabertaz/dotfiles.
MIT; see [LICENSE](LICENSE). niri, DankMaterialShell and matugen keep their own licenses.
