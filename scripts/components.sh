# shellcheck shell=bash
# Component -> target-prefix mapping, sourced by install.sh and the tests.
# Mirrors the per-component blocks of home/.chezmoiignore; keep them in sync
# (tests/test-chezmoi-state.sh checks that they match).

# Prompt order. Default selection (set in home/.chezmoi.toml.tmpl): niri-dms, terminal.
# shellcheck disable=SC2034 # used by the sourcing scripts
COMPONENTS=(niri-dms terminal input-vi fonts)

# component_targets <name>: target prefixes (relative to $HOME), one per line.
component_targets() {
  case "$1" in
    niri-dms) printf '%s\n' .config/niri .config/dms .config/environment.d/90-dms.conf ;;
    terminal) printf '%s\n' .zshrc .config/ghostty .config/starship ;;
    input-vi) printf '%s\n' .config/fcitx5 .config/environment.d/ime.conf ;;
    fonts) ;; # packages only, no targets
    *)
      printf 'component_targets: unknown component: %s\n' "$1" >&2
      return 1
      ;;
  esac
}
