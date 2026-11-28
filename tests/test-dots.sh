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
#   R       the owner's clone (hooks active), chezmoi source of $HOME
#   SRCDIR  its chezmoi source directory ("$R/home")
#   BARE    its local bare remote (origin)
#   WORK    the cwd the scripts run from (not $HOME)
# Shims in tests/shims come first on PATH and log to $SHIM_LOG.
# Files planted with plant_source before the call are part of the first commit.
dots_setup() {
  local name=${1:-dotfiles} base s
  base=$(mktemp -d "$TEST_TMP/dots.XXXXXX")
  BARE=$base/remote.git
  R=$base/$name
  SRCDIR=$R/home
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

# run_on_tty <answer> [save|sync [args...]]: a script (default dots-save) on a
# pseudo-terminal, given one line of input.
run_on_tty() {
  local answer=$1 cmd=${2:-save}
  shift $(($# < 2 ? $# : 2))
  OUT=$(cd "$WORK" && printf '%s\n' "$answer" |
    TERM=dumb timeout 120 script -qec "$(printf '%q ' "$HOME/.local/bin/dots-$cmd" "$@")" /dev/null 2>&1) &&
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
  dms=$SRCDIR/dot_config/niri/dms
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
  json=$(cat "$SRCDIR/.dms-settings.json")
  printf 'font-size = 13\n' >>"$HOME/$GHOSTTY"
  # DMS rewriting the file mid-save, an empty object, and one that only holds
  # machine keys (it filters down to an empty object).
  for bad in '{"barConfigs": [' '{}' '{"wallpaperPath": "x", "screenPreferences": {}}'; do
    printf '%s' "$bad" >"$HOME/.config/dms/settings.json"
    run_dots save
    [[ $RC -ne 0 ]] || fail "expected failure for settings '$bad': $OUT"
    assert_contains "$OUT" "settings.json"
    assert_eq "$json" "$(cat "$SRCDIR/.dms-settings.json")" "repo JSON untouched ($bad)"
    assert_eq "" "$(git -C "$R" status --porcelain)" "repo untouched ($bad)"
    assert_eq "$before" "$(head_of "$R")" "no commit ($bad)"
    assert_eq "$before" "$(remote_head)" "nothing pushed ($bad)"
  done
}

test_save_new_file_needs_confirmation_and_aborts_without_tty() {
  local before new=home/dot_config/ghostty/extra.conf
  dots_setup
  before=$(remote_head)
  printf 'x = 1\n' >"$HOME/.config/ghostty/extra.conf"
  (cd "$WORK" && chezmoi add "$HOME/.config/ghostty/extra.conf")
  [[ -f "$R/$new" ]] || fail "chezmoi add did not create $new"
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

test_save_refuses_unapplied_source_changes() {
  local other before
  dots_setup
  other=$(other_clone)
  push_change "$other" "$GHOSTTY_SRC" "# from the other machine"
  # A pull that was never applied (a declined or failed dots-sync of old).
  git -C "$R" pull -q --ff-only
  before=$(remote_head)
  printf '# local edit\n' >>"$HOME/.config/starship/theme.toml"
  run_dots save
  [[ $RC -ne 0 ]] || fail "expected failure: $OUT"
  assert_contains "$OUT" "dots-sync"
  assert_contains "$OUT" "$GHOSTTY"
  assert_eq "$before" "$(remote_head)" "nothing pushed"
  assert_eq "$before" "$(head_of "$R")" "no commit"
  assert_eq "" "$(git -C "$R" status --porcelain)" "nothing re-added"
  assert_contains "$(cat "$SRCDIR/dot_config/ghostty/config")" "from the other machine"
}

# --- dots-sync -----------------------------------------------------------------

# Nothing in the shim log may come from a package manager or sudo.
assert_no_installs() {
  assert_eq "" "$(grep -E '^(sudo|pacman|yay) ' "$SHIM_LOG" || true)" "package or sudo calls"
}

test_sync_refuses_dirty_tree() {
  local other before
  dots_setup
  other=$(other_clone)
  push_change "$other" "$GHOSTTY_SRC" "# from the other machine"
  before=$(head_of "$R")

  printf '# uncommitted\n' >>"$SRCDIR/dot_config/starship/theme.toml"
  run_dots sync -y
  [[ $RC -ne 0 ]] || fail "expected failure with a modified file: $OUT"
  assert_contains "$OUT" "uncommitted"
  assert_eq "$before" "$(head_of "$R")" "nothing pulled"
  git -C "$R" checkout -q -- home/dot_config/starship/theme.toml

  # An untracked file in the source would be applied too.
  printf 'x = 1\n' >"$SRCDIR/dot_config/ghostty/extra.conf"
  run_dots sync -y
  [[ $RC -ne 0 ]] || fail "expected failure with an untracked file: $OUT"
  assert_eq "$before" "$(head_of "$R")" "nothing pulled"
  assert_not_contains "$(cat "$HOME/$GHOSTTY")" "from the other machine"
  [[ ! -e "$HOME/.config/ghostty/extra.conf" ]] || fail "untracked file was applied"
}

test_sync_refuses_unrelated_history() {
  local other before
  dots_setup
  # The remote's history was rewritten: no common ancestor with this clone.
  other=$(other_clone)
  git -C "$other" checkout -q --orphan rewritten
  git -C "$other" commit -q --no-verify -m "chore: rewritten history"
  git -C "$other" push -q --no-verify --force origin rewritten:main
  before=$(head_of "$R")
  run_dots sync -y
  [[ $RC -ne 0 ]] || fail "expected failure: $OUT"
  assert_contains "$OUT" "clone"
  assert_eq "$before" "$(head_of "$R")" "HEAD unchanged"
  assert_eq "" "$(git -C "$R" status --porcelain)" "repo untouched"
}

test_sync_rebases_when_diverged() {
  local other upstream
  dots_setup
  other=$(other_clone)
  push_change "$other" "$GHOSTTY_SRC" "# from the other machine"
  upstream=$(head_of "$other")
  printf '# local commit\n' >>"$SRCDIR/dot_config/starship/theme.toml"
  git -C "$R" commit -q --no-verify -am "chore: local change"
  run_dots sync -y
  assert_eq 0 "$RC" "exit status: $OUT"
  assert_eq "$upstream" "$(git -C "$R" rev-parse HEAD~1)" "rebased onto the remote"
  assert_eq "chore: local change" "$(git -C "$R" log -1 --format=%s)" "local commit kept"
  assert_eq "" "$(git -C "$R" rev-list --merges HEAD)" "no merge commits"
  assert_contains "$(cat "$HOME/$GHOSTTY")" "from the other machine"
  assert_contains "$(cat "$HOME/.config/starship/theme.toml")" "local commit"
}

test_sync_reinits_on_config_template_change() {
  local other
  dots_setup
  other=$(other_clone)
  # A new data value in the config template; the component answers stay.
  sed -i 's/^\[data\]$/[data]\nsyncProbe = "v2"/' "$other/home/.chezmoi.toml.tmpl"
  grep -q '^syncProbe' "$other/home/.chezmoi.toml.tmpl" || fail "template edit did not apply"
  git -C "$other" commit -q --no-verify -am "chore: change config template"
  git -C "$other" push -q --no-verify
  push_change "$other" "$GHOSTTY_SRC" "# from the other machine"
  : >"$SHIM_LOG"
  run_dots sync -y
  assert_eq 0 "$RC" "exit status: $OUT"
  assert_contains "$(grep '^chezmoi init' "$SHIM_LOG" || true)" "chezmoi init"
  assert_eq '"v2"' "$(cd "$WORK" && chezmoi data --format json | jq -c .syncProbe)" "new config value"
  assert_eq '["niri-dms","terminal","input-vi","fonts"]' \
    "$(cd "$WORK" && chezmoi data --format json | jq -c .components)" "components kept"
  assert_contains "$(cat "$HOME/$GHOSTTY")" "from the other machine"
}

test_sync_warns_on_package_change_and_installs_nothing() {
  local other
  dots_setup
  other=$(other_clone)
  push_change "$other" packages/terminal.txt "lsd"
  : >"$SHIM_LOG"
  run_dots sync -y
  assert_eq 0 "$RC" "exit status: $OUT"
  assert_contains "$OUT" "package lists changed"
  assert_contains "$OUT" "install.sh"
  assert_eq "$(head_of "$other")" "$(head_of "$R")" "pulled"
  assert_no_installs
}

test_sync_backs_up_before_apply() {
  local other old backups dir
  dots_setup
  old=$(cat "$HOME/$GHOSTTY")
  other=$(other_clone)
  push_change "$other" "$GHOSTTY_SRC" "# from the other machine"

  # Without -y and without a TTY nothing is applied and nothing is backed up.
  run_dots sync
  [[ $RC -ne 0 ]] || fail "expected failure without a TTY: $OUT"
  assert_eq "$old" "$(cat "$HOME/$GHOSTTY")" "not applied without confirmation"
  [[ ! -e "$HOME/.config_backup" ]] || fail "backup made without confirmation"

  : >"$SHIM_LOG"
  run_dots sync -y
  assert_eq 0 "$RC" "exit status: $OUT"
  backups=("$HOME"/.config_backup/dots-sync-*)
  [[ ${#backups[@]} -eq 1 && -d "${backups[0]}" ]] || fail "expected one dots-sync backup: ${backups[*]}"
  dir=${backups[0]}
  [[ "${dir##*/}" =~ ^dots-sync-[0-9]{8}-[0-9]{6}$ ]] || fail "backup dir name: ${dir##*/}"
  assert_eq "$old" "$(cat "$dir/$GHOSTTY")" "backup holds the old file"
  grep -qxF "$GHOSTTY" "$dir/MANIFEST" || fail "MANIFEST lacks $GHOSTTY"
  [[ -f "$dir/RESTORE.txt" ]] || fail "RESTORE.txt missing"
  assert_contains "$OUT" "$dir"
  assert_contains "$(cat "$HOME/$GHOSTTY")" "from the other machine"
  assert_no_installs

  # Up to date: nothing to apply, no new backup.
  run_dots sync -y
  assert_eq 0 "$RC" "exit status: $OUT"
  backups=("$HOME"/.config_backup/dots-sync-*)
  assert_eq 1 "${#backups[@]}" "no second backup"
}

test_sync_decline_rolls_back_repo() {
  local other before old
  dots_setup
  old=$(cat "$HOME/$GHOSTTY")
  other=$(other_clone)
  sed -i 's/^\[data\]$/[data]\nsyncProbe = "v2"/' "$other/home/.chezmoi.toml.tmpl"
  git -C "$other" commit -q --no-verify -am "chore: change config template"
  git -C "$other" push -q --no-verify
  push_change "$other" "$GHOSTTY_SRC" "# from the other machine"
  before=$(head_of "$R")

  # No TTY and no -y.
  run_dots sync
  [[ $RC -ne 0 ]] || fail "expected failure without a TTY: $OUT"
  assert_contains "$OUT" "moved back"
  assert_eq "$before" "$(head_of "$R")" "repo rolled back"
  assert_eq "" "$(git -C "$R" status --porcelain)" "repo clean"
  assert_eq "$old" "$(cat "$HOME/$GHOSTTY")" "home unchanged"
  assert_eq "null" "$(cd "$WORK" && chezmoi data --format json | jq -c .syncProbe)" "config back to the old template"

  # Answering "n" on a TTY.
  if command -v script >/dev/null; then
    run_on_tty n sync
    [[ $RC -ne 0 ]] || fail "expected 'n' to abort: $OUT"
    assert_eq "$before" "$(head_of "$R")" "repo rolled back after 'n'"
    assert_eq "$old" "$(cat "$HOME/$GHOSTTY")" "home unchanged after 'n'"
  fi

  # dots-save cannot revert the remote change: it is behind again.
  printf '# local edit\n' >>"$HOME/$GHOSTTY"
  run_dots save
  [[ $RC -ne 0 ]] || fail "expected dots-save to refuse: $OUT"
  assert_contains "$OUT" "behind"
  assert_eq "$(head_of "$other")" "$(remote_head)" "remote change kept"
}

test_sync_apply_failure_keeps_pull_and_warns() {
  local other
  dots_setup
  if [[ $(id -u) -eq 0 ]]; then
    printf '    (root ignores directory permissions: skipped)\n'
    return 0
  fi
  other=$(other_clone)
  push_change "$other" "$GHOSTTY_SRC" "# from the other machine"
  chmod 555 "$HOME/.config/ghostty"
  run_dots sync -y
  chmod 755 "$HOME/.config/ghostty"
  chmod -R u+w "$HOME/.config_backup" # the backup copied the 555 directory
  [[ $RC -ne 0 ]] || fail "expected failure: $OUT"
  assert_contains "$OUT" "behind the repo"
  assert_contains "$OUT" "run dots-sync again before dots-save"
  assert_contains "$OUT" "--restore"
  assert_eq "$(head_of "$other")" "$(head_of "$R")" "pull kept"
  # And dots-save refuses until the sync is finished.
  run_dots save
  [[ $RC -ne 0 ]] || fail "expected dots-save to refuse: $OUT"
  assert_contains "$OUT" "dots-sync"
}

run_tests "$@"
