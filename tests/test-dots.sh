#!/usr/bin/env bash
# Tests for dots-save and dots-sync. Each test uses a git copy of this repo
# with a local bare remote, a temporary $HOME that chezmoi was initialised
# into, and runs the deployed scripts from a directory that is not $HOME.
# shellcheck source=tests/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

ALL_COMPONENTS="niri-dms/terminal/input-vi/fonts"

git_identity() {
  git -C "$1" config user.name "Test User"
  git -C "$1" config user.email "test@example.invalid"
  git -C "$1" config commit.gpgsign false
}

# dots_setup [repo-dir-name]: sets
#   R     the owner's clone (hooks active), chezmoi source of $HOME
#   BARE  its local bare remote (origin)
#   WORK  the cwd the scripts run from (not $HOME)
# Shims in tests/shims come first on PATH and log to $SHIM_LOG.
# Files planted with plant_source before the call are part of the first commit.
dots_setup() {
  local name=${1:-dotfiles} base s
  base=$(mktemp -d "$TEST_TMP/dots.XXXXXX")
  BARE=$base/remote.git
  R=$base/$name
  WORK=$base/work
  mkdir -p "$R" "$WORK"
  tar -C "$REPO" --exclude=./.git --exclude=./.superpowers -cf - . | tar -C "$R" -xf -
  [[ -z "${PLANT_DIR:-}" ]] || cp -a "$PLANT_DIR/." "$R/"
  git init -q -b main "$R"
  git_identity "$R"
  git -C "$R" add -A
  git -C "$R" commit -q --no-verify -m "chore: seed"
  git init -q --bare -b main "$BARE"
  git -C "$R" remote add origin "$BARE"
  git -C "$R" push -q --no-verify -u origin main
  git -C "$R" config core.hooksPath .githooks

  SHIMS="$base/shims"
  mkdir -p "$SHIMS"
  for s in "$REPO"/tests/shims/*; do ln -s "$s" "$SHIMS/$(basename -- "$s")"; done
  export SHIM_LOG="$base/shim.log"
  : >"$SHIM_LOG"
  export PATH="$SHIMS:$PATH"

  (
    cd "$WORK" || exit 1
    chezmoi init --source "$R" --working-tree "$R" \
      --promptMultichoice "Components to install=$ALL_COMPONENTS" >/dev/null
    chezmoi apply
  )
  [[ -x "$HOME/.local/bin/dots-save" ]] || fail "dots-save was not deployed"
}

# plant_source <path under the repo> <content>: add a file to the first commit.
plant_source() {
  PLANT_DIR=${PLANT_DIR:-$(mktemp -d "$TEST_TMP/plant.XXXXXX")}
  mkdir -p "$(dirname -- "$PLANT_DIR/$1")"
  printf '%s\n' "$2" >"$PLANT_DIR/$1"
}

# other_clone: a second machine's clone of $BARE; prints its path.
other_clone() {
  local d
  d=$(mktemp -d "$TEST_TMP/other.XXXXXX")/dotfiles
  git clone -q "$BARE" "$d"
  git_identity "$d"
  printf '%s\n' "$d"
}

# push_change <clone> <repo path> <line>: append a line, commit and push.
push_change() {
  printf '%s\n' "$3" >>"$1/$2"
  git -C "$1" add -- "$2"
  git -C "$1" commit -q --no-verify -m "chore: change $2"
  git -C "$1" push -q --no-verify
}

# run_dots <save|sync> <args...>: stdin is /dev/null, so there is no TTY.
run_dots() {
  local cmd=$1
  shift
  OUT=$(cd "$WORK" && "$HOME/.local/bin/dots-$cmd" "$@" 2>&1 </dev/null) && RC=0 || RC=$?
}

# run_on_tty <answer>: dots-save on a pseudo-terminal, given one line of input.
run_on_tty() {
  OUT=$(cd "$WORK" && printf '%s\n' "$1" |
    TERM=dumb timeout 120 script -qec "$(printf '%q' "$HOME/.local/bin/dots-save")" /dev/null 2>&1) &&
    RC=0 || RC=$?
}

remote_head() { git -C "$BARE" rev-parse main; }
head_of() { git -C "$1" rev-parse HEAD; }

GHOSTTY_SRC=home/dot_config/ghostty/config
GHOSTTY=.config/ghostty/config

# --- dots-save -----------------------------------------------------------------

test_save_refuses_without_hooks() {
  local before
  dots_setup
  git -C "$R" config --unset core.hooksPath
  printf 'font-size = 13\n' >>"$HOME/$GHOSTTY"
  before=$(remote_head)
  run_dots save
  [[ $RC -ne 0 ]] || fail "expected failure: $OUT"
  assert_contains "$OUT" "core.hooksPath"
  assert_eq "$before" "$(head_of "$R")" "no commit"
  assert_eq "$before" "$(remote_head)" "nothing pushed"
  assert_eq "" "$(git -C "$R" status --porcelain)" "repo untouched"
}

test_save_refuses_without_gitleaks() {
  local before bin t
  dots_setup
  printf 'font-size = 13\n' >>"$HOME/$GHOSTTY"
  before=$(remote_head)

  # A gitleaks without 'gitleaks git --pre-commit' (too old).
  printf '#!/bin/sh\necho "Usage: gitleaks git [flags]"\n' >"$SHIMS/gitleaks"
  chmod +x "$SHIMS/gitleaks"
  run_dots save
  [[ $RC -ne 0 ]] || fail "expected failure with an old gitleaks: $OUT"
  assert_contains "$OUT" "gitleaks"
  rm -f "$SHIMS/gitleaks"

  # No gitleaks at all.
  bin="$TEST_TMP/bin-no-gitleaks"
  mkdir -p "$bin"
  for t in bash env sh git chezmoi jq grep sed cat date mktemp mv rm chmod dirname tr cut; do
    ln -sf "$(PATH=${PATH#"$SHIMS:"} command -v "$t")" "$bin/$t"
  done
  OUT=$(cd "$WORK" && PATH="$bin" "$HOME/.local/bin/dots-save" 2>&1 </dev/null) && RC=0 || RC=$?
  [[ $RC -ne 0 ]] || fail "expected failure without gitleaks: $OUT"
  assert_contains "$OUT" "gitleaks"

  assert_eq "$before" "$(head_of "$R")" "no commit"
  assert_eq "$before" "$(remote_head)" "nothing pushed"
  assert_eq "" "$(git -C "$R" status --porcelain)" "repo untouched"
}

test_save_never_stages_create_or_modify_targets() {
  local colors outputs dms
  dots_setup
  # Quoted apart so the /home/<name>/ leak rule does not match this line.
  dms="$R/home"/dot_config/niri/dms
  colors=$(cat "$dms/create_colors.kdl")
  outputs=$(cat "$dms/create_outputs.kdl")
  printf '// live edit\n' >>"$HOME/.config/niri/dms/colors.kdl"
  leak_str monitor >>"$HOME/.config/niri/dms/outputs.kdl"
  printf 'font-size = 13\n' >>"$HOME/$GHOSTTY"
  run_dots save
  assert_eq 0 "$RC" "exit status: $OUT"
  assert_eq "$GHOSTTY_SRC" "$(git -C "$R" show --format= --name-only HEAD)" "committed files"
  assert_eq "$colors" "$(cat "$dms/create_colors.kdl")" "create_colors.kdl"
  assert_eq "$outputs" "$(cat "$dms/create_outputs.kdl")" "create_outputs.kdl"
  assert_eq "" "$(git -C "$R" status --porcelain)" "nothing left over"
  assert_eq "$(head_of "$R")" "$(remote_head)" "pushed"
}

test_save_aborts_on_invalid_settings() {
  local before json bad
  dots_setup
  before=$(remote_head)
  json=$(cat "$R/home/.dms-settings.json")
  printf 'font-size = 13\n' >>"$HOME/$GHOSTTY"
  # DMS rewriting the file mid-save, an empty object, and one that only holds
  # machine keys (it filters down to an empty object).
  for bad in '{"barConfigs": [' '{}' '{"wallpaperPath": "x", "screenPreferences": {}}'; do
    printf '%s' "$bad" >"$HOME/.config/dms/settings.json"
    run_dots save
    [[ $RC -ne 0 ]] || fail "expected failure for settings '$bad': $OUT"
    assert_contains "$OUT" "settings.json"
    assert_eq "$json" "$(cat "$R/home/.dms-settings.json")" "repo JSON untouched ($bad)"
    assert_eq "" "$(git -C "$R" status --porcelain)" "repo untouched ($bad)"
    assert_eq "$before" "$(head_of "$R")" "no commit ($bad)"
    assert_eq "$before" "$(remote_head)" "nothing pushed ($bad)"
  done
}

test_save_new_file_needs_confirmation_and_aborts_without_tty() {
  local before new=home/dot_config/ghostty/extra.conf
  dots_setup
  before=$(remote_head)
  # As if 'chezmoi add' had put a new file into the source directory.
  printf 'x = 1\n' >"$R/$new"
  run_dots save
  [[ $RC -ne 0 ]] || fail "expected failure: $OUT"
  assert_contains "$OUT" "$new"
  assert_contains "$OUT" "TTY"
  assert_eq "$before" "$(head_of "$R")" "no commit"
  assert_eq "$before" "$(remote_head)" "nothing pushed"

  if ! command -v script >/dev/null; then
    printf '    (script(1) not installed: TTY answers skipped)\n'
    return 0
  fi
  # On a TTY, "n" aborts and "y" commits. TERM=dumb: no terminal emulator is
  # there to answer chezmoi's colour queries.
  run_on_tty n
  [[ $RC -ne 0 ]] || fail "expected 'n' to abort: $OUT"
  assert_eq "$before" "$(head_of "$R")" "no commit after 'n'"
  run_on_tty y
  assert_eq 0 "$RC" "exit status after 'y': $OUT"
  assert_eq "$new" "$(git -C "$R" show --format= --name-only HEAD)" "committed new file"
  assert_eq "$(head_of "$R")" "$(remote_head)" "pushed"
}

test_save_commit_message_has_no_hostname() {
  local subject host
  dots_setup
  printf 'font-size = 13\n' >>"$HOME/$GHOSTTY"
  run_dots save
  assert_eq 0 "$RC" "exit status: $OUT"
  subject=$(git -C "$R" log -1 --format=%s)
  [[ "$subject" =~ ^chore\(dots\):\ save\ [0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}$ ]] ||
    fail "unexpected subject: $subject"
  assert_eq "" "$(git -C "$R" log -1 --format=%b)" "no body"
  for host in "$(uname -n)" "${HOSTNAME:-}" "$(cat /etc/hostname 2>/dev/null || true)"; do
    [[ -z "$host" ]] || assert_not_contains "$(git -C "$R" log -1 --format=%B)" "$host"
  done
  assert_eq "$(head_of "$R")" "$(remote_head)" "pushed"

  printf 'font-size = 14\n' >>"$HOME/$GHOSTTY"
  run_dots save "feat(ghostty): bigger font"
  assert_eq 0 "$RC" "exit status: $OUT"
  assert_eq "feat(ghostty): bigger font" "$(git -C "$R" log -1 --format=%B)" "custom message"
}

test_save_refuses_when_behind_remote() {
  local other before
  dots_setup
  other=$(other_clone)
  push_change "$other" home/dot_config/starship/theme.toml "# from the other machine"
  before=$(head_of "$R")
  printf 'font-size = 13\n' >>"$HOME/$GHOSTTY"
  run_dots save
  [[ $RC -ne 0 ]] || fail "expected failure: $OUT"
  assert_contains "$OUT" "behind"
  assert_contains "$OUT" "dots-sync"
  assert_eq "$before" "$(head_of "$R")" "no commit"
  assert_eq "" "$(git -C "$R" status --porcelain)" "repo untouched"
}

test_save_nothing_to_commit_exits_0() {
  local before
  dots_setup
  before=$(head_of "$R")
  run_dots save
  assert_eq 0 "$RC" "exit status: $OUT"
  assert_contains "$OUT" "Nothing to save"
  assert_eq "$before" "$(head_of "$R")" "no commit"
  assert_eq "" "$(git -C "$R" status --porcelain)" "repo clean"
}

test_save_handles_paths_with_spaces() {
  local src="home/dot_config/ghostty/my theme.conf"
  plant_source "$src" "palette = 0=#000000"
  dots_setup "my dots/dot files"
  [[ -f "$HOME/.config/ghostty/my theme.conf" ]] || fail "file with a space not deployed"
  printf 'palette = 1=#ff0000\n' >>"$HOME/.config/ghostty/my theme.conf"
  run_dots save
  assert_eq 0 "$RC" "exit status: $OUT"
  assert_eq "$src" "$(git -C "$R" -c core.quotePath=false show --format= --name-only HEAD)" "committed file"
  assert_contains "$(cat "$R/$src")" "palette = 1=#ff0000"
  assert_eq "$(head_of "$R")" "$(remote_head)" "pushed"
}

run_tests "$@"
