#!/usr/bin/env bash
# Interactive installer: packages, then dotfiles through chezmoi, with a
# verified backup of every file it is about to change. Run it as your normal
# user on Arch Linux; it asks for sudo only when it installs packages.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: install.sh [--all] [--dry-run] [--skip-aur] [--restore <dir>] [--help]

  --all            answer yes to every question (needs --skip-aur without a terminal)
  --dry-run        show what would happen; change nothing and never call sudo
  --skip-aur       do not install AUR packages (and do not bootstrap yay)
  --restore <dir>  put back the files saved in a backup folder and stop
                   chezmoi from managing them
  --help           show this text
EOF
}

ALL=0
DRY_RUN=0
SKIP_AUR=0
RESTORE_DIR=""
FAILURES=()
SELECTED=()
TMP_DIR=""
BACKUP_DIR=""
BACKUP_SHOWN=0

say() { printf '%s\n' "$*"; }
warn() { printf 'Warning: %s\n' "$*" >&2; }
die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

# On any failure after a backup exists, always tell the user how to undo.
cleanup() {
  local rc=$?
  [[ -z "$TMP_DIR" ]] || rm -rf -- "$TMP_DIR"
  if [[ $rc -ne 0 && -n "${BACKUP_DIR:-}" && $BACKUP_SHOWN -eq 0 ]]; then
    show_backup >&2
  fi
}

show_backup() {
  BACKUP_SHOWN=1
  say ""
  say "Your previous files are saved in: $BACKUP_DIR"
  say "To put them back:  $REPO/install.sh --restore $BACKUP_DIR"
}
trap cleanup EXIT

# confirm <question> <y|n>: the default is used on an empty answer; end of
# input counts as "no". --all answers yes.
confirm() {
  local question=$1 default=$2 hint ans
  if [[ $ALL -eq 1 ]]; then
    return 0
  fi
  if [[ "$default" == y ]]; then hint='[Y/n]'; else hint='[y/N]'; fi
  printf '%s %s ' "$question" "$hint"
  read -r ans || {
    printf '\n'
    return 1
  }
  case "${ans,,}" in
    y | yes) return 0 ;;
    n | no) return 1 ;;
    '') [[ "$default" == y ]] ;;
    *) return 1 ;;
  esac
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --all) ALL=1 ;;
      --dry-run) DRY_RUN=1 ;;
      --skip-aur) SKIP_AUR=1 ;;
      --restore)
        [[ $# -ge 2 && -n "$2" ]] || {
          usage >&2
          exit 2
        }
        RESTORE_DIR=$2
        shift
        ;;
      --help | -h)
        usage
        exit 0
        ;;
      *)
        printf 'Unknown option: %s\n\n' "$1" >&2
        usage >&2
        exit 2
        ;;
    esac
    shift
  done
}

refuse_root() {
  [[ "$(id -u)" -ne 0 ]] || die "do not run this as root. Run it as your normal user; it uses sudo only for package installs."
}

# ---------------------------------------------------------------- restore

restore_backup() {
  local dir=$1 manifest entry count=0 stamp config_dir
  manifest="$dir/MANIFEST"
  [[ -f "$manifest" ]] || die "$dir has no MANIFEST file. Is it a backup made by this installer?"

  say "Files in this backup:"
  while IFS= read -r entry || [[ -n "$entry" ]]; do
    [[ -n "$entry" ]] || continue
    case "$entry" in
      /* | .. | ../* | */../* | */..) die "unsafe path in MANIFEST: $entry" ;;
    esac
    [[ -e "$dir/$entry" || -L "$dir/$entry" ]] || die "backup is incomplete, missing: $entry"
    say "  ~/$entry"
    count=$((count + 1))
  done <"$manifest"
  [[ $count -gt 0 ]] || die "the backup's MANIFEST is empty"

  if [[ $DRY_RUN -eq 1 ]]; then
    say "Dry run: nothing was restored."
    return 0
  fi
  confirm "Copy these $count files back into $HOME (existing files are overwritten)?" n || die "aborted, nothing was restored."

  while IFS= read -r entry || [[ -n "$entry" ]]; do
    [[ -n "$entry" ]] || continue
    mkdir -p -- "$(dirname -- "$HOME/$entry")"
    cp -a --remove-destination -- "$dir/$entry" "$HOME/$entry"
  done <"$manifest"
  say "Restored $count files."

  config_dir="${XDG_CONFIG_HOME:-$HOME/.config}/chezmoi"
  if [[ -e "$config_dir" ]]; then
    stamp=$(date +%Y%m%d-%H%M%S)
    if confirm "Stop chezmoi from managing these files (move $config_dir to $config_dir.disabled-$stamp)?" n; then
      mv -- "$config_dir" "$config_dir.disabled-$stamp"
      say "chezmoi no longer manages your files. Its old config is in $config_dir.disabled-$stamp."
    else
      say "Left $config_dir in place. The next 'chezmoi apply' will overwrite the restored files again."
    fi
  fi
}

# --------------------------------------------------------------- preflight

find_repo() {
  REPO=$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")
  [[ -f "$REPO/.chezmoiroot" ]] || die "$REPO does not look like the dotfiles repo (no .chezmoiroot file)."
  # shellcheck source=/dev/null
  source "$REPO/scripts/components.sh"
}

# Refuse to continue when chezmoi already manages some other source.
check_foreign_chezmoi() {
  local conf_dir="${XDG_CONFIG_HOME:-$HOME/.config}/chezmoi" data_dir="${XDG_DATA_HOME:-$HOME/.local/share}/chezmoi"
  local cfg found="" source_dir how
  for cfg in "$conf_dir"/chezmoi.{toml,yaml,yml,json,jsonc}; do
    [[ -e "$cfg" ]] && found=$cfg
  done

  how="Back it up and move it aside first, for example:
    cp -a \"$conf_dir\" \"$conf_dir.bak\" && mv \"$conf_dir\" \"$conf_dir.old\"
  Then run this installer again. It will not overwrite another chezmoi setup."

  if [[ -n "$found" ]]; then
    command -v chezmoi >/dev/null 2>&1 || die "found a chezmoi config ($found) but chezmoi is not installed, so I cannot tell whether it is yours.
  $how"
    # No jq here: it may not be installed yet.
    source_dir=$(chezmoi dump-config --format=json 2>/dev/null | sed -n 's/^[[:space:]]*"sourceDir":[[:space:]]*"\(.*\)",\{0,1\}$/\1/p' | head -n 1) || source_dir=""
    if [[ -z "$source_dir" || "$(readlink -f -- "$source_dir" 2>/dev/null || true)" != "$REPO" ]]; then
      die "chezmoi is already set up for a different source (${source_dir:-unknown}).
  $how"
    fi
  elif [[ -d "$data_dir" && -n "$(ls -A -- "$data_dir" 2>/dev/null)" ]]; then
    die "$data_dir already holds a chezmoi source directory.
  Back it up and move it aside, then run this installer again."
  fi
}

preflight() {
  refuse_root
  [[ -f "${DOTFILES_ARCH_RELEASE:-/etc/arch-release}" ]] || die "this installer only supports Arch Linux."
  command -v git >/dev/null 2>&1 || die "git is required. Install it with: sudo pacman -S git"
  command -v sudo >/dev/null 2>&1 || die "sudo is required."
  find_repo
  check_foreign_chezmoi
  if [[ $ALL -eq 1 && $SKIP_AUR -eq 0 && $DRY_RUN -eq 0 && ! -t 0 ]]; then
    die "--all without a terminal cannot review AUR packages. Add --skip-aur, or run it in a terminal."
  fi
}

# ------------------------------------------------------------- components

component_description() {
  case "$1" in
    niri-dms) say "niri compositor with the DankMaterialShell desktop" ;;
    terminal) say "zsh, Ghostty terminal, starship prompt and CLI tools" ;;
    input-vi) say "Vietnamese input method (fcitx5 with Bamboo)" ;;
    fonts) say "coding, UI and CJK/emoji fonts" ;;
  esac
}

# package_names <component>: names from packages/<component>.txt, one per line.
package_names() {
  { grep -vE '^[[:space:]]*(#|$)' "$REPO/packages/$1.txt" || true; } |
    sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
}

choose_components() {
  local c default ans count
  say ""
  say "Choose what to install (y = yes, n = no, ? = list the packages):"
  for c in "${COMPONENTS[@]}"; do
    default=n
    [[ "$c" == niri-dms || "$c" == terminal ]] && default=y
    count=$(package_names "$c" | wc -l)
    while true; do
      if [[ $ALL -eq 1 ]]; then
        ans=y
      else
        printf '  %s: %s (%s packages) [%s/?] ' "$c" "$(component_description "$c")" "$count" "$([[ $default == y ]] && echo Y/n || echo y/N)"
        read -r ans || ans=n
        [[ -n "$ans" ]] || ans=$default
      fi
      case "${ans,,}" in
        '?')
          package_names "$c" | sed 's/^/      /'
          continue
          ;;
        y | yes) SELECTED+=("$c") ;;
      esac
      break
    done
  done
  [[ ${#SELECTED[@]} -gt 0 ]] || die "select at least one component."
}

selected_includes() {
  local c
  for c in "${SELECTED[@]}"; do
    [[ "$c" == "$1" ]] && return 0
  done
  return 1
}

# Fills REPO_PKGS and AUR_PKGS from the selected components.
collect_packages() {
  local c name
  REPO_PKGS=()
  AUR_PKGS=()
  while IFS= read -r name; do
    if [[ "$name" == aur:* ]]; then AUR_PKGS+=("${name#aur:}"); else REPO_PKGS+=("$name"); fi
  done < <(for c in "${SELECTED[@]}"; do package_names "$c"; done | awk '!seen[$0]++')
}

# ----------------------------------------------------------------- plan

join_selected() {
  local IFS=/
  printf '%s' "${SELECTED[*]}"
}

# True when REPO is itself the root of a git work tree.
repo_is_git_root() {
  local top
  top=$(git -C "$REPO" rev-parse --show-toplevel 2>/dev/null) || return 1
  [[ "$(readlink -f -- "$top")" == "$REPO" ]]
}

# Runs chezmoi against a throwaway config; nothing is written outside TMP_DIR.
cz_throwaway() {
  chezmoi --no-tty --config "$TMP_DIR/chezmoi.toml" --persistent-state "$TMP_DIR/state.boltdb" \
    --cache "$TMP_DIR/cache" "$@"
}

show_plan() {
  local missing aur_missing c plan_src targets=""
  say ""
  say "Plan"
  say "----"
  missing=$(pacman -T -- "${REPO_PKGS[@]}" 2>/dev/null || true)
  if [[ -n "$missing" ]]; then
    say "Packages to install from the repositories:"
    printf '%s\n' "$missing" | sed 's/^/  /'
  else
    say "Packages from the repositories: nothing missing (or the check could not run)."
  fi
  if [[ ${#AUR_PKGS[@]} -gt 0 ]]; then
    if [[ $SKIP_AUR -eq 1 ]]; then
      say "AUR packages: skipped (--skip-aur): ${AUR_PKGS[*]}"
    else
      aur_missing=$(pacman -T -- "${AUR_PKGS[@]}" 2>/dev/null || true)
      say "AUR packages to build (you review each PKGBUILD):"
      printf '%s\n' "${aur_missing:-"(all installed already)"}" | sed 's/^/  /'
    fi
  fi

  say "Files that will change in $HOME:"
  if command -v chezmoi >/dev/null 2>&1; then
    TMP_DIR=${TMP_DIR:-$(mktemp -d)}
    plan_src=$REPO
    if ! repo_is_git_root; then
      # chezmoi init runs "git init" in a source that is not a repository; do
      # that in a copy so a dry run never writes into the repo.
      plan_src=$TMP_DIR/source
      mkdir -p "$plan_src"
      cp -a -- "$REPO/." "$plan_src/"
    fi
    cz_throwaway init --source "$plan_src" --working-tree "$plan_src" --data=false \
      --promptMultichoice "Components to install=$(join_selected)" >/dev/null
    targets=$(cz_throwaway status -i files | cut -c4-)
    if [[ -n "$targets" ]]; then printf '%s\n' "$targets" | sed 's/^/  /'; else say "  (none, everything is up to date)"; fi
  else
    say "  (exact diff needs chezmoi, which is not installed yet; these paths may change)"
    for c in "${SELECTED[@]}"; do
      component_targets "$c" | sed 's/^/  ~\//'
    done
  fi
}

# ------------------------------------------------------------- installing

pacman_install() {
  local flags=(-S --needed)
  [[ $ALL -eq 0 ]] || flags+=(--noconfirm)
  sudo pacman "${flags[@]}" -- "$@"
}

bootstrap_yay() {
  local build
  pacman_install base-devel || return 1
  build=$(mktemp -d)
  git clone --depth 1 https://aur.archlinux.org/yay-bin.git "$build/yay-bin" || return 1
  (cd -- "$build/yay-bin" && makepkg -si) || return 1
  rm -rf -- "$build"
}

install_aur() {
  [[ ${#AUR_PKGS[@]} -gt 0 && $SKIP_AUR -eq 0 ]] || return 0
  if ! command -v yay >/dev/null 2>&1; then
    if confirm "yay is needed for the AUR packages. Build yay-bin from the AUR now?" n; then
      bootstrap_yay || {
        FAILURES+=("could not install yay; AUR packages not installed: ${AUR_PKGS[*]}")
        return 0
      }
    else
      FAILURES+=("yay is not installed; AUR packages not installed: ${AUR_PKGS[*]}")
      return 0
    fi
  fi
  yay -S --needed -- "${AUR_PKGS[@]}" || FAILURES+=("yay failed for: ${AUR_PKGS[*]}")
}

offer_full_upgrade() {
  say ""
  say "Installing packages on a stale system risks a partial upgrade on Arch."
  if confirm "Run 'sudo pacman -Syu' first?" y; then
    if [[ $ALL -eq 1 ]]; then sudo pacman -Syu --noconfirm; else sudo pacman -Syu; fi
  fi
}

# ----------------------------------------------------------- chezmoi steps

init_chezmoi() {
  chezmoi init --source "$REPO" --working-tree "$REPO" --data=false \
    --promptMultichoice "Components to install=$(join_selected)"
}

# Sets BACKUP_DIR (empty when nothing needed saving).
backup_changed_files() {
  local changed
  BACKUP_DIR=""
  changed=$(chezmoi status -i files | cut -c4-) || die "could not list the files chezmoi will change. Nothing was written."
  BACKUP_DIR=$(printf '%s\n' "$changed" | tr '\n' '\0' |
    "$REPO/scripts/backup-targets.sh" "$HOME/.config_backup/dotfiles-$(date +%Y%m%d-%H%M%S)") ||
    die "the backup failed, so nothing was changed. Fix the problem above and run the installer again."
}

apply_dotfiles() {
  if [[ $ALL -eq 1 ]]; then chezmoi apply --force; else chezmoi apply; fi
}

# Only when REPO is itself the root of a git work tree.
enable_hooks() {
  repo_is_git_root && [[ -d "$REPO/.githooks" ]] || return 0
  git -C "$REPO" config core.hooksPath .githooks
  say "Set core.hooksPath=.githooks in $REPO (a pre-commit hook checks for leaked secrets)."
}

# ------------------------------------------------------------------ finish

finish() {
  local zsh_path doctor
  say ""
  say "Done."

  if selected_includes terminal && zsh_path=$(command -v zsh) && [[ "$(basename -- "${SHELL:-}")" != zsh ]]; then
    if [[ $ALL -eq 0 && -t 0 && -t 1 ]] && confirm "Make zsh your login shell?" n; then
      chsh -s "$zsh_path" || warn "chsh failed; run it yourself: chsh -s $zsh_path"
    else
      say "To make zsh your login shell, run: chsh -s $zsh_path"
    fi
  fi

  if selected_includes niri-dms; then
    mkdir -p "$HOME/Pictures/Wallpaper/Desktop" "$HOME/Pictures/Wallpaper/Lock"
  fi

  say ""
  say "chezmoi doctor:"
  doctor=$(chezmoi doctor --no-network 2>&1 | grep -E '^(error|warning|failed)' || true)
  if [[ -n "$doctor" ]]; then printf '%s\n' "$doctor" | sed 's/^/  /'; else say "  no problems reported"; fi

  say ""
  say "Next steps:"
  if selected_includes niri-dms; then
    say "  - Put your monitor setup in ~/.config/niri/dms/outputs.kdl (it is never tracked)."
    say "  - ~/.config/niri/dms/binds.kdl launches apps that no package list installs; edit it."
  fi
  say "  - Use a noreply address for git commits in this repo, for example:"
  say "      git -C \"$REPO\" config user.email '<id>+<name>@users.noreply.github.com'"

  if [[ -n "$BACKUP_DIR" ]]; then
    show_backup
  fi

  if [[ ${#FAILURES[@]} -gt 0 ]]; then
    say ""
    say "Some steps failed (the rest was applied):" >&2
    printf '  - %s\n' "${FAILURES[@]}" >&2
    exit 1
  fi
}

# -------------------------------------------------------------------- main

main() {
  local base_pkgs
  parse_args "$@"
  if [[ -n "$RESTORE_DIR" ]]; then
    refuse_root
    restore_backup "$RESTORE_DIR"
    return 0
  fi
  preflight

  say "This installer sets up the dotfiles in $REPO."
  say "It installs packages with pacman (sudo), applies the configs with chezmoi, and"
  say "copies every file it would change to ~/.config_backup/ first."
  [[ $DRY_RUN -eq 0 ]] || say "(dry run: nothing will be changed)"
  confirm "Continue?" n || die "aborted, nothing was changed."

  choose_components
  collect_packages

  if [[ $DRY_RUN -eq 1 ]]; then
    show_plan
    say ""
    say "Dry run finished: nothing was changed."
    return 0
  fi

  offer_full_upgrade
  say ""
  say "Installing base tools..."
  mapfile -t base_pkgs < <(package_names base)
  pacman_install "${base_pkgs[@]}"

  show_plan
  say ""
  confirm "Proceed?" n || die "aborted. Base tools are installed; nothing else was changed."

  [[ ${#REPO_PKGS[@]} -eq 0 ]] || pacman_install "${REPO_PKGS[@]}"
  install_aur
  init_chezmoi
  backup_changed_files
  apply_dotfiles
  enable_hooks
  finish
}

main "$@"
