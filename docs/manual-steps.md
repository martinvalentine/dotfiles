# Manual steps outside `$HOME`

`install.sh` only writes to your home directory and installs packages. These steps need root
or a decision from you.

## Display manager: greetd with `dux-greeter-git`

The `niri-dms` component installs `greetd` and the AUR package `dux-greeter-git`, but does not
enable or configure them. Follow the greeter's own setup instructions, then enable the service:

```bash
sudo systemctl enable greetd.service
```

### Migrating from `greetd-dms-greeter-git`

That package was removed from the AUR; `dux-greeter-git` replaces it. Do this once:

```bash
yay -Rns greetd-dms-greeter-git      # only if it is still installed
yay -S dux-greeter-git
```

Then point the `command` line of `/etc/greetd/config.toml` at the new greeter, as its
documentation describes. Keep a copy of the old file until you can log in.

## Dual boot: hardware clock

When Windows and Linux share a machine, set the hardware clock to local time on one side, or
the clock jumps by your UTC offset at every boot. On Linux:

```bash
sudo timedatectl set-local-rtc 1 --adjust-system-clock
```

Or make Windows use UTC instead. Pick one; do not do both.

## DMS plugins

Plugins are machine state and are not tracked, but the pinned list is in
`~/.config/dms/plugins.lock.json`. Install them with:

```bash
dms plugins restore ~/.config/dms/plugins.lock.json
```

Add `--prune` to also remove plugins that are not in the lockfile.

## Existing monitor setup in niri

If your old `~/.config/niri/config.kdl` had `output` blocks, the installer's backup holds the
original in `~/.config_backup/dotfiles-<timestamp>/`. The new `config.kdl` has none. Copy them
into `~/.config/niri/dms/outputs.kdl`, which is never tracked:

```bash
cp ~/.config_backup/dotfiles-<timestamp>/.config/niri/config.kdl /tmp/old-config.kdl
$EDITOR /tmp/old-config.kdl ~/.config/niri/dms/outputs.kdl
```

Move only the `output "..." { ... }` blocks. Never put them in the repo.

## Forks

If you fork this repository, enable these in the fork's GitHub settings before you push:

- Secret scanning and push protection (Settings, Code security).
- Private vulnerability reporting (Settings, Code security), which `SECURITY.md` points to.
- Email privacy: "Keep my email addresses private" and "Block command line pushes that expose
  my email" (Settings, Emails), then commit with your noreply address.
