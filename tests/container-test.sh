#!/usr/bin/env bash
# shellcheck disable=SC2329 # step functions are called indirectly
# End-to-end test in a clean Arch container. No arguments.
#
#   docker run --rm -v "$PWD:/src:ro" archlinux:latest bash /src/tests/container-test.sh
#
# Phase 1 (root): update the system and add diffutils (a real Arch base has
# it, the docker image does not), create the user `tester` with passwordless
# sudo, copy /src to the user's home and hand it over.
# Phase 2 (tester): run the dry-run case before chezmoi exists, install the
# tools, run tests/run.sh and the end-to-end install checks.
set -u

TEST_USER=tester
SRC=${SRC:-/src}

# ------------------------------------------------------------------- guard
# The steps overwrite files in $HOME. Never run them outside a throwaway
# container. CONTAINER_TEST_MARKERS exists so tests/test-container-guard.sh can
# exercise this check on the host.
in_container() {
  local m
  for m in ${CONTAINER_TEST_MARKERS:-/.dockerenv /run/.containerenv}; do
    [[ -e "$m" ]] && return 0
  done
  return 1
}

# shellcheck disable=SC2016 # the $ signs in the messages are literal
in_container || {
  printf 'container-test.sh: refusing to run outside a container (no /.dockerenv or /run/.containerenv).\n' >&2
  printf 'It overwrites files in $HOME. Run it with:\n' >&2
  printf '  docker run --rm -v "$PWD:/src:ro" archlinux:latest bash /src/tests/container-test.sh\n' >&2
  exit 1
}
if [[ "$(id -u)" -ne 0 && "$(id -un)" != "$TEST_USER" ]]; then
  printf 'container-test.sh: refusing to run as %s; only root (phase 1) or %s (phase 2) are allowed.\n' "$(id -un)" "$TEST_USER" >&2
  exit 1
fi

# ------------------------------------------------------------------ phase 1
if [[ "$(id -u)" -eq 0 ]]; then
  set -e
  pacman -Syu --noconfirm git sudo diffutils
  id "$TEST_USER" >/dev/null 2>&1 || useradd -m "$TEST_USER"
  printf '%s ALL=(ALL) NOPASSWD: ALL\n' "$TEST_USER" >"/etc/sudoers.d/$TEST_USER"
  chmod 440 "/etc/sudoers.d/$TEST_USER"
  rm -rf "/home/$TEST_USER/dotfiles"
  cp -a "$SRC" "/home/$TEST_USER/dotfiles"
  chown -R "$TEST_USER:$TEST_USER" "/home/$TEST_USER"
  exec runuser -u "$TEST_USER" -- env HOME="/home/$TEST_USER" bash "/home/$TEST_USER/dotfiles/tests/container-test.sh"
fi

# ------------------------------------------------------------------ phase 2
# zinit and the zshrc fail with TERM=dumb, which docker and CI containers set.
export TERM=xterm-256color
REPO="$HOME/dotfiles"
INSTALL="$REPO/install.sh"
STARTED=$SECONDS
PASSED=0
FAILED=()

fail() {
  printf '    FAIL: %s\n' "$*" >&2
  exit 1
}

# step <name> <function>: run the function in a subshell with `set -e`.
step() {
  local name=$1 rc
  shift
  printf '\n=== %s\n' "$name"
  (
    set -eo pipefail
    "$@"
  )
  rc=$?
  if [[ $rc -eq 0 ]]; then
    PASSED=$((PASSED + 1))
    printf -- '--- PASS: %s\n' "$name"
  else
    FAILED+=("$name")
    printf -- '--- FAIL: %s\n' "$name" >&2
  fi
}

# Hash of every path, type, size, mtime and link target below $HOME.
tree_hash() {
  find "$HOME" -printf '%p %y %s %T@ %l\n' | sort | sha256sum
}

fresh_home() {
  mktemp -d "${TMPDIR:-/tmp}/home.XXXXXX"
}

backup_count() {
  find "$HOME/.config_backup" -maxdepth 1 -name 'dotfiles-*' 2>/dev/null | wc -l
}

# ---- C1: dry run before chezmoi and jq exist -------------------------------
case_dry_run_without_chezmoi() {
  command -v chezmoi >/dev/null 2>&1 && fail "chezmoi is installed already; the case needs a clean system"
  command -v jq >/dev/null 2>&1 && fail "jq is installed already; the case needs a clean system"
  local before after out
  before=$(tree_hash)
  out=$(bash "$INSTALL" --all --dry-run 2>&1) || fail "dry run failed: $out"
  after=$(tree_hash)
  [[ "$out" == *"Dry run finished"* ]] || fail "dry run did not finish: $out"
  [[ "$before" == "$after" ]] || fail "dry run changed \$HOME"
}

# The terminal component's tools too: tests/run.sh starts an interactive zsh,
# and the zshrc needs zoxide, starship and the like to exit cleanly.
install_tools() {
  local terminal_pkgs
  mapfile -t terminal_pkgs < <(grep -vE '^[[:space:]]*(#|$|aur:)' "$REPO/packages/terminal.txt")
  sudo pacman -S --noconfirm --needed chezmoi jq gitleaks zsh niri shellcheck "${terminal_pkgs[@]}"
}

run_unit_tests() {
  bash "$REPO/tests/run.sh"
}

# ---- apply 2: root is refused ----------------------------------------------
case_refuses_root() {
  local out rc=0
  out=$(sudo bash "$INSTALL" --all --skip-aur </dev/null 2>&1) || rc=$?
  [[ $rc -ne 0 ]] || fail "install.sh as root exited 0"
  [[ "$out" == *"root"* ]] || fail "no root message: $out"
}

# ---- apply 3: a foreign chezmoi config aborts -------------------------------
case_foreign_chezmoi_aborts() {
  local h out rc=0
  h=$(fresh_home)
  mkdir -p "$h/.config/chezmoi"
  printf 'sourceDir = "/nonexistent/other-source"\n' >"$h/.config/chezmoi/chezmoi.toml"
  out=$(env HOME="$h" bash "$INSTALL" --all --skip-aur </dev/null 2>&1) || rc=$?
  [[ $rc -ne 0 ]] || fail "install.sh accepted a foreign chezmoi config"
  [[ "$out" == *"different source"* ]] || fail "no foreign-source message: $out"
  [[ -d "$h/.config_backup" ]] && fail "a backup folder was created"
  [[ "$(cat "$h/.config/chezmoi/chezmoi.toml")" == 'sourceDir = "/nonexistent/other-source"' ]] || fail "foreign config was modified"
  return 0
}

# ---- apply 4: dry run writes nothing ----------------------------------------
case_dry_run_writes_nothing() {
  local before after out
  before=$(tree_hash)
  out=$(bash "$INSTALL" --all --dry-run 2>&1) || fail "dry run failed: $out"
  after=$(tree_hash)
  [[ "$before" == "$after" ]] || fail "dry run changed \$HOME"
}

# ---- apply 5: sentinel non-destruction --------------------------------------
case_sentinels_survive_install() {
  mkdir -p "$HOME/.config/niri/dms" "$HOME/.config/dms"
  printf 'sentinel-zshrc\n' >"$HOME/.zshrc"
  printf '// sentinel-colors\n' >"$HOME/.config/niri/dms/colors.kdl"
  printf '{"screenPreferences":{"wallpaper":["MACHINE"]},"blurEnabled":false}\n' >"$HOME/.config/dms/settings.json"
  cp -a "$HOME/.zshrc" "$HOME/.zshrc.sentinel"

  bash "$INSTALL" --all --skip-aur </dev/null

  local backup
  backup=$(find "$HOME/.config_backup" -maxdepth 1 -name 'dotfiles-*' | head -n 1)
  [[ -n "$backup" ]] || fail "no backup folder"
  cmp "$HOME/.zshrc.sentinel" "$backup/.zshrc" || fail "backup .zshrc differs from the sentinel"
  [[ "$(cat "$HOME/.config/niri/dms/colors.kdl")" == '// sentinel-colors' ]] || fail "colors.kdl was touched"
  jq -e '.screenPreferences.wallpaper == ["MACHINE"]' "$HOME/.config/dms/settings.json" >/dev/null || fail "machine key lost"
  jq -e '.blurEnabled == true' "$HOME/.config/dms/settings.json" >/dev/null || fail "behaviour key did not take the repo value"
  printf '%s\n' "$backup" >"$HOME/.backup-dir"
}

# ---- apply 6: idempotence ---------------------------------------------------
case_second_run_is_idempotent() {
  local n status
  n=$(backup_count)
  bash "$INSTALL" --all --skip-aur </dev/null
  [[ "$(backup_count)" -eq "$n" ]] || fail "second run created a new backup folder"
  status=$(chezmoi status -i files)
  [[ -z "$status" ]] || fail "chezmoi status is not empty: $status"
}

# ---- apply 7: invalid settings.json is left alone ---------------------------
case_bad_settings_untouched() {
  local f="$HOME/.config/dms/settings.json"
  printf '{bad' >"$f"
  chezmoi apply --force --no-tty
  [[ "$(cat "$f")" == '{bad' ]] || fail "settings.json changed: $(cat "$f")"
  # put a valid file back so later checks see the normal state
  printf '{}\n' >"$f"
  chezmoi apply --force --no-tty
}

# ---- apply 9: managed set equals the snapshot -------------------------------
case_managed_matches_snapshot() {
  [[ "$(chezmoi managed -i files)" == "$(cat "$REPO/tests/managed-all.txt")" ]] || {
    diff <(chezmoi managed -i files) "$REPO/tests/managed-all.txt" || true
    fail "chezmoi managed differs from tests/managed-all.txt"
  }
}

# ---- apply 10: terminal-only selection --------------------------------------
case_terminal_only() {
  local h managed
  h=$(fresh_home)
  export HOME=$h
  chezmoi init --no-tty --source "$REPO" --working-tree "$REPO" --promptMultichoice "Components to install=terminal"
  chezmoi apply --force --no-tty
  managed=$(chezmoi managed)
  [[ "$managed" != *".config/niri"* ]] || fail "terminal-only manages niri files: $managed"
  [[ "$managed" == *".zshrc"* ]] || fail "terminal-only does not manage .zshrc"
}

# ---- niri-dms only ----------------------------------------------------------
case_niri_dms_only() {
  local h managed
  h=$(fresh_home)
  export HOME=$h
  chezmoi init --no-tty --source "$REPO" --working-tree "$REPO" --promptMultichoice "Components to install=niri-dms"
  chezmoi apply --force --no-tty
  managed=$(chezmoi managed)
  [[ "$managed" == *".config/niri/config.kdl"* ]] || fail "niri-dms does not manage config.kdl"
  [[ "$managed" == *".config/dms/settings.json"* ]] || fail "niri-dms does not manage the DMS settings"
  [[ "$managed" != *".zshrc"* ]] || fail "niri-dms manages .zshrc"
  [[ "$managed" != *".config/ghostty"* ]] || fail "niri-dms manages ghostty"
  [[ "$managed" != *".config/starship"* ]] || fail "niri-dms manages starship"
  [[ "$managed" != *".config/fcitx5"* ]] || fail "niri-dms manages fcitx5"
  niri validate -c "$HOME/.config/niri/config.kdl"
}

# ---- apply 11: zsh loads, zinit clones, second start is clean ---------------
case_zsh_starts() {
  local log rc tries=0
  log=$(mktemp)
  zsh -n "$HOME/.zshrc"
  until zsh -i -c exit </dev/null >"$log" 2>&1; do
    rc=$?
    tries=$((tries + 1))
    printf 'zsh -i -c exit returned %s; last output:\n' "$rc" >&2
    tail -n 10 "$log" | cut -c1-200 >&2
    [[ $tries -le 1 ]] || fail "first interactive zsh start failed twice"
    sleep 5
  done
  zsh -i -c exit </dev/null >"$log" 2>&1 || {
    tail -n 60 "$log" | cut -c1-200 >&2
    fail "second interactive zsh start failed"
  }
}

# ---- apply 12: niri accepts the deployed config -----------------------------
case_niri_validates() {
  niri validate -c "$HOME/.config/niri/config.kdl"
}

# ---- apply 13: the modify_ template renders to valid sh ---------------------
case_modify_script_shellcheck() {
  local tmpl
  tmpl="$(chezmoi source-path)/dot_config/dms/modify_settings.json.tmpl"
  [[ -f "$tmpl" ]] || fail "missing $tmpl"
  local rendered
  rendered=$(chezmoi execute-template <"$tmpl")
  [[ -n "$rendered" ]] || fail "the template rendered empty"
  printf '%s\n' "$rendered" | shellcheck -s sh -
}

# ---- apply 8: restore brings the sentinel back ------------------------------
case_restore() {
  local backup
  backup=$(cat "$HOME/.backup-dir")
  [[ "$(cat "$HOME/.zshrc")" != 'sentinel-zshrc' ]] || fail "precondition: .zshrc is still the sentinel"
  # answers: copy the files back = yes, stop chezmoi managing them = no
  printf 'y\nn\n' | bash "$INSTALL" --restore "$backup"
  cmp "$HOME/.zshrc.sentinel" "$HOME/.zshrc" || fail ".zshrc was not restored"
}

step "C1 dry run before chezmoi and jq are installed" case_dry_run_without_chezmoi
step "install chezmoi jq gitleaks zsh niri shellcheck" install_tools
step "tests/run.sh" run_unit_tests
step "install.sh as root is refused" case_refuses_root
step "foreign chezmoi config aborts" case_foreign_chezmoi_aborts
step "dry run writes nothing" case_dry_run_writes_nothing
step "install --all --skip-aur keeps sentinels and backs up" case_sentinels_survive_install
step "second install is idempotent" case_second_run_is_idempotent
step "invalid settings.json is left alone" case_bad_settings_untouched
step "chezmoi managed equals tests/managed-all.txt" case_managed_matches_snapshot
step "terminal-only selection" case_terminal_only
step "niri-dms-only selection" case_niri_dms_only
step "zsh -n and interactive start twice" case_zsh_starts
step "niri validate deployed config" case_niri_validates
step "modify_ template passes shellcheck" case_modify_script_shellcheck
step "install.sh --restore brings back .zshrc" case_restore

total=$((PASSED + ${#FAILED[@]}))
printf '\n=== SUMMARY (%ss)\n' "$((SECONDS - STARTED))"
if [[ ${#FAILED[@]} -eq 0 ]]; then
  printf 'PASS: %s/%s steps passed\n' "$PASSED" "$total"
  exit 0
fi
printf 'FAIL: %s/%s steps passed. Failed:\n' "$PASSED" "$total"
printf '  - %s\n' "${FAILED[@]}"
exit 1
