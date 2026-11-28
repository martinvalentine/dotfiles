#!/usr/bin/env bash
# Tests for install.sh. It only ever runs against a temporary $HOME, with the
# shims in tests/shims first on PATH: no real sudo, pacman, yay or chsh.
# shellcheck source=tests/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# Tools install.sh needs, for a PATH that has no chezmoi.
BASE_TOOLS="bash sh env git jq cp cmp diff mkdir mktemp date dirname basename readlink sed grep awk sort cat rm rmdir
  mv tr paste find stat touch head tail cut wc ln chmod uname ls rev tee sleep realpath"

# setup: shims (all of them) first on PATH, a fake /etc/arch-release, a log,
# and a fresh git copy of the repo in $R (used by the test as the repo).
setup() {
  SHIMS="$TEST_TMP/shim-bin.$$.$RANDOM"
  mkdir -p "$SHIMS"
  local s
  for s in "$REPO"/tests/shims/*; do ln -s "$s" "$SHIMS/$(basename -- "$s")"; done
  export SHIM_LOG="$TEST_TMP/shim.log.$$.$RANDOM"
  : >"$SHIM_LOG"
  export DOTFILES_ARCH_RELEASE="$TEST_TMP/arch-release"
  : >"$DOTFILES_ARCH_RELEASE"
  export PATH="$SHIMS:$PATH"
  export SHELL=/bin/bash
  R=$(mktemp -d "$TEST_TMP/repo.XXXXXX")/dotfiles
  mkdir -p "$R"
  tar -C "$REPO" --exclude=./.superpowers -cf - . | tar -C "$R" -xf -
}

# run_install <args...>: stdin comes from $IN (default: empty).
run_install() {
  OUT=$("$R/install.sh" "$@" 2>&1 <"${IN:-/dev/null}") && RC=0 || RC=$?
}

# Fingerprint of a tree: names, types, link targets and file contents.
tree_hash() {
  (
    cd -- "$1"
    find . -printf '%p %y %l\n' | LC_ALL=C sort
    find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum
  ) | sha256sum
}

# tree_hash of $HOME without chezmoi's own state (its database is rewritten on every run).
managed_hash() {
  local copy="$TEST_TMP/home-copy.$RANDOM"
  mkdir -p "$copy"
  tar -C "$HOME" --exclude=./.config/chezmoi --exclude=./.cache -cf - . | tar -C "$copy" -xf -
  tree_hash "$copy"
}

log_line() { grep -n -m1 -- "$1" "$SHIM_LOG" | cut -d: -f1; }

# Keep only the real chezmoi call lines (not the throwaway --config ones).
real_chezmoi_calls() { grep -E '^chezmoi (init|status|apply)' "$SHIM_LOG" || true; }

answers() { printf '%s\n' "$@" >"$TEST_TMP/answers"; IN="$TEST_TMP/answers"; }

test_install_refuses_root() {
  setup
  SHIM_UID=0 run_install --all --skip-aur
  assert_eq 1 "$RC" "exit status"
  assert_contains "$OUT" "root"
  assert_eq "" "$(cat "$SHIM_LOG")" "nothing was called"
}

test_install_aborts_on_foreign_chezmoi() {
  setup
  mkdir -p "$HOME/.config/chezmoi"
  printf 'sourceDir = "/somewhere/else"\n' >"$HOME/.config/chezmoi/chezmoi.toml"
  run_install --all --skip-aur
  assert_eq 1 "$RC" "exit status"
  assert_contains "$OUT" "different source"
  assert_not_contains "$(cat "$SHIM_LOG")" "pacman"
  assert_not_contains "$(cat "$SHIM_LOG")" "sudo"
}

test_install_aborts_on_leftover_chezmoi_source_dir() {
  setup
  mkdir -p "$HOME/.local/share/chezmoi"
  : >"$HOME/.local/share/chezmoi/something"
  run_install --all --skip-aur
  assert_eq 1 "$RC" "exit status"
  assert_contains "$OUT" "chezmoi source directory"
  assert_not_contains "$(cat "$SHIM_LOG")" "sudo"
}

test_dry_run_without_chezmoi_never_calls_sudo() {
  local bin="$TEST_TMP/bin-no-chezmoi" t before_home before_repo
  setup
  mkdir -p "$bin"
  for t in $BASE_TOOLS; do ln -sf "$(command -v "$t")" "$bin/$t"; done
  rm -f "$SHIMS/chezmoi"
  before_home=$(tree_hash "$HOME")
  before_repo=$(tree_hash "$R")
  OUT=$(PATH="$SHIMS:$bin" "$R/install.sh" --dry-run --all </dev/null 2>&1) && RC=0 || RC=$?
  assert_eq 0 "$RC" "exit status: $OUT"
  assert_not_contains "$(cat "$SHIM_LOG")" "sudo"
  assert_contains "$OUT" "exact diff needs chezmoi"
  assert_contains "$OUT" ".config/niri"
  assert_eq "$before_home" "$(tree_hash "$HOME")" "HOME unchanged"
  assert_eq "$before_repo" "$(tree_hash "$R")" "repo unchanged"
}

test_dry_run_with_chezmoi_writes_nothing() {
  local before_home before_repo
  setup
  before_home=$(tree_hash "$HOME")
  before_repo=$(tree_hash "$R")
  run_install --dry-run --all
  assert_eq 0 "$RC" "exit status: $OUT"
  assert_not_contains "$(cat "$SHIM_LOG")" "sudo"
  assert_contains "$OUT" ".config/niri/config.kdl"
  assert_contains "$OUT" "Dry run finished"
  assert_eq "$before_home" "$(tree_hash "$HOME")" "HOME unchanged"
  assert_eq "$before_repo" "$(tree_hash "$R")" "repo unchanged"
}

test_dry_run_non_git_copy_writes_nothing() {
  local before_home before_repo
  setup
  rm -rf "$R/.git"
  before_home=$(tree_hash "$HOME")
  before_repo=$(tree_hash "$R")
  run_install --dry-run --all
  assert_eq 0 "$RC" "exit status: $OUT"
  assert_contains "$OUT" ".config/niri/config.kdl"
  assert_eq "$before_home" "$(tree_hash "$HOME")" "HOME unchanged"
  assert_eq "$before_repo" "$(tree_hash "$R")" "repo unchanged"
}

test_install_order() {
  local base plan comp init status apply
  setup
  run_install --all --skip-aur
  assert_eq 0 "$RC" "exit status: $OUT"
  base=$(log_line 'sudo pacman -S --needed --noconfirm -- git chezmoi gitleaks jq')
  plan=$(log_line 'pacman -T')
  comp=$(log_line 'sudo pacman -S --needed --noconfirm -- niri')
  init=$(log_line '^chezmoi init --source')
  status=$(log_line '^chezmoi status')
  apply=$(log_line '^chezmoi apply')
  [[ -n "$base" && -n "$plan" && -n "$comp" && -n "$init" && -n "$status" && -n "$apply" ]] ||
    fail "missing steps in log:"$'\n'"$(cat "$SHIM_LOG")"
  [[ $base -lt $plan && $plan -lt $comp && $comp -lt $init && $init -lt $status && $status -lt $apply ]] ||
    fail "wrong order:"$'\n'"$(cat "$SHIM_LOG")"
  [[ -f "$HOME/.config/niri/config.kdl" ]] || fail "config was not applied"
}

test_all_is_noninteractive() {
  local zsh_bin="$TEST_TMP/zsh-bin"
  setup
  mkdir -p "$zsh_bin"
  printf '#!/bin/sh\nexit 0\n' >"$zsh_bin/zsh"
  chmod +x "$zsh_bin/zsh"
  PATH="$zsh_bin:$PATH" run_install --all --skip-aur
  assert_eq 0 "$RC" "exit status: $OUT"
  assert_contains "$(cat "$SHIM_LOG")" "pacman -S --needed --noconfirm"
  assert_not_contains "$(cat "$SHIM_LOG")" "chsh"
  assert_not_contains "$(cat "$SHIM_LOG")" "yay"
  assert_contains "$OUT" "chsh -s $zsh_bin/zsh"
}

test_all_without_tty_requires_skip_aur() {
  setup
  run_install --all
  assert_eq 1 "$RC" "exit status"
  assert_contains "$OUT" "--skip-aur"
  assert_eq "" "$(cat "$SHIM_LOG")" "nothing was called"
}

test_plan_survives_missing_packages() {
  setup
  SHIM_PACMAN_T_RC=127 SHIM_PACMAN_T_OUT=somepkg run_install --all --skip-aur
  assert_eq 0 "$RC" "exit status: $OUT"
  assert_contains "$OUT" "somepkg"
  [[ -f "$HOME/.config/niri/config.kdl" ]] || fail "config was not applied"
}

test_install_backs_up_existing_config_kdl() {
  local bk
  setup
  mkdir -p "$HOME/.config/niri"
  printf '%s\n' "$(leak_str monitor)" "}" >"$HOME/.config/niri/config.kdl"
  cp "$HOME/.config/niri/config.kdl" "$TEST_TMP/original.kdl"
  run_install --all --skip-aur
  assert_eq 0 "$RC" "exit status: $OUT"
  bk=$(find "$HOME/.config_backup" -mindepth 1 -maxdepth 1 -type d -name 'dotfiles-*')
  [[ -n "$bk" ]] || fail "no backup directory"
  cmp "$TEST_TMP/original.kdl" "$bk/.config/niri/config.kdl"
  assert_contains "$(cat "$bk/MANIFEST")" ".config/niri/config.kdl"
  assert_contains "$OUT" "install.sh --restore $bk"
  if cmp -s "$TEST_TMP/original.kdl" "$HOME/.config/niri/config.kdl"; then fail "config.kdl was not replaced"; fi
}

test_install_repo_path_with_spaces() {
  local before_repo link="$HOME/dots link"
  setup
  mkdir -p "$TEST_TMP/dir with spaces"
  mv "$R" "$TEST_TMP/dir with spaces/dotfiles"
  R="$TEST_TMP/dir with spaces/dotfiles"
  ln -s "$R" "$link"
  before_repo=$(tree_hash "$R")
  OUT=$("$link/install.sh" --dry-run --all 2>&1 </dev/null) && RC=0 || RC=$?
  assert_eq 0 "$RC" "dry run: $OUT"
  assert_eq "$before_repo" "$(tree_hash "$R")" "repo unchanged"
  OUT=$("$link/install.sh" --all --skip-aur 2>&1 </dev/null) && RC=0 || RC=$?
  assert_eq 0 "$RC" "install: $OUT"
  [[ -f "$HOME/.config/niri/config.kdl" ]] || fail "config was not applied"
  assert_eq "$R" "$(chezmoi dump-config --format=json | jq -r .sourceDir)" "sourceDir"
  assert_eq .githooks "$(git -C "$R" config core.hooksPath)" "hooksPath"
}

test_install_continues_after_aur_failure() {
  setup
  answers y y n n n n y
  SHIM_YAY_RC=1 run_install
  assert_eq 1 "$RC" "exit status"
  assert_contains "$OUT" "yay failed for: dux-greeter-git"
  assert_contains "$(cat "$SHIM_LOG")" "yay -S --needed -- dux-greeter-git"
  [[ -f "$HOME/.config/niri/config.kdl" ]] || fail "config was not applied after the AUR failure"
}

test_second_run_is_noop() {
  local first n
  setup
  run_install --all --skip-aur
  assert_eq 0 "$RC" "first run: $OUT"
  n=$(find "$HOME/.config_backup" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)
  first=$(managed_hash)
  : >"$SHIM_LOG"
  run_install --all --skip-aur
  assert_eq 0 "$RC" "second run: $OUT"
  assert_eq "$n" "$(find "$HOME/.config_backup" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)" "no new backup"
  assert_eq "$first" "$(managed_hash)" "files unchanged"
}

test_restore_uses_manifest_and_stops_management() {
  local bk
  setup
  mkdir -p "$HOME/.config/niri"
  printf 'my own config\n' >"$HOME/.config/niri/config.kdl"
  run_install --all --skip-aur
  assert_eq 0 "$RC" "install: $OUT"
  bk=$(find "$HOME/.config_backup" -mindepth 1 -maxdepth 1 -type d -name 'dotfiles-*')
  printf 'unrelated\n' >"$bk/stray.txt"
  answers y y
  run_install --restore "$bk"
  assert_eq 0 "$RC" "restore: $OUT"
  assert_eq "my own config" "$(cat "$HOME/.config/niri/config.kdl")" "restored content"
  [[ ! -e "$HOME/stray.txt" && ! -e "$HOME/RESTORE.txt" && ! -e "$HOME/MANIFEST" ]] || fail "copied files outside the manifest"
  [[ ! -e "$HOME/.config/chezmoi" ]] || fail "chezmoi config still in place"
  compgen -G "$HOME/.config/chezmoi.disabled-*" >/dev/null || fail "chezmoi config was not moved aside"
}

test_preflight_does_not_need_jq() {
  local bin="$TEST_TMP/bin-no-jq" t
  setup
  mkdir -p "$bin"
  for t in ${BASE_TOOLS/jq/}; do ln -sf "$(command -v "$t")" "$bin/$t"; done
  ln -sf "$(PATH=${PATH#"$SHIMS:"} command -v chezmoi)" "$bin/chezmoi"
  OUT=$(PATH="$SHIMS:$bin" "$R/install.sh" --dry-run --all </dev/null 2>&1) && RC=0 || RC=$?
  assert_eq 0 "$RC" "no jq, no config: $OUT"
  # An existing config of our own is still recognised without jq.
  PATH="$SHIMS:$bin" "$R/install.sh" --all --skip-aur >/dev/null 2>&1 </dev/null || fail "install without jq"
  OUT=$(PATH="$SHIMS:$bin" "$R/install.sh" --dry-run --all </dev/null 2>&1) && RC=0 || RC=$?
  assert_eq 0 "$RC" "no jq, own config: $OUT"
}

test_apply_failure_shows_backup_and_restore() {
  local fail_bin="$TEST_TMP/failapply"
  setup
  mkdir -p "$HOME/.config/niri" "$fail_bin"
  printf 'mine\n' >"$HOME/.config/niri/config.kdl"
  cat >"$fail_bin/chezmoi" <<'SH'
#!/bin/sh
[ "$1" = apply ] && exit 1
me=$(cd "$(dirname "$0")" && pwd -P)
PATH=$(printf '%s' "$PATH" | tr ':' '\n' | grep -vxF "$me" | paste -sd: -)
exec chezmoi "$@"
SH
  chmod +x "$fail_bin/chezmoi"
  PATH="$fail_bin:$PATH" run_install --all --skip-aur
  [[ $RC -ne 0 ]] || fail "expected non-zero exit"
  assert_contains "$OUT" "install.sh --restore $HOME/.config_backup/dotfiles-"
  assert_eq mine "$(cat "$(find "$HOME/.config_backup" -path '*/.config/niri/config.kdl')")" "backup content"
}

run_tests "$@"
