# Troubleshooting

## Inspect the state

```bash
chezmoi doctor        # redact paths and hostnames before pasting it in an issue
chezmoi status        # files that differ from the repo
chezmoi diff          # what apply would change
chezmoi managed       # every file chezmoi manages
```

## `chezmoi diff` shows a change in fcitx5 `profile`

fcitx5 rewrites `~/.config/fcitx5/profile` itself, so a diff there is normal. To keep the
change, run `dots-save`. To drop it, run `chezmoi apply ~/.config/fcitx5/profile`.

## A `create_` file did not update

`create_` files are starters: chezmoi writes them once and never again. Delete the target, then
apply:

```bash
rm ~/.config/niri/dms/layout.kdl
chezmoi apply
```

## `install.sh` refuses: chezmoi is set up for another source

The installer will not overwrite another chezmoi setup. Back it up and move it aside, as the
message says, then run `install.sh` again.

## `install.sh --all` stops about the AUR

Without a terminal it cannot let you review AUR packages. Add `--skip-aur`.

## A commit or push is blocked

`scripts/check-leaks.sh` prints one line per finding, `LEAK <check-id>: <path>: <detail>`, and never
echoes the matched text. Fix the file, or remove the entry from your local denylist if it is
wrong. Run it yourself:

```bash
scripts/check-leaks.sh --staged
```

## Hooks do nothing in my clone

Hooks only run after `core.hooksPath` is set, in every clone. `install.sh` sets it for its own
clone; set it by hand elsewhere:

```bash
git config core.hooksPath .githooks
```

## `dots-save` refuses to run

It stops when hooks are inactive, gitleaks lacks `--pre-commit`, other changes are staged, the
branch has no upstream, or the repo is behind its remote (run `dots-sync` first).

When it says "the repo has changes that are not applied to this machine yet", the repo holds
changes (for example pulled by hand) that `chezmoi apply` has not written to your files yet.
Saving now would overwrite them with the older live files. Run `dots-sync`, review and apply
them, then run `dots-save` again.

## `dots-sync` refuses to run

The repo has uncommitted changes: run `dots-save` or discard them. If the history was rewritten
upstream, move the clone aside and clone again.

## `chezmoi` created a `.git` in my copy of the repo

Running `install.sh` from a copy that is not a git clone makes chezmoi run `git init` there. Use
a real clone, or ignore the new `.git`.

## Undo a bad apply

```bash
~/dotfiles/install.sh --restore ~/.config_backup/dotfiles-<timestamp>
```

`dots-sync` backups live in `~/.config_backup/dots-sync-<timestamp>/`; each backup folder has a
`MANIFEST` and a `RESTORE.txt`.
