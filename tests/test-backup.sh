#!/usr/bin/env bash
# Tests for scripts/backup-targets.sh.
# shellcheck source=tests/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

BACKUP="$REPO/scripts/backup-targets.sh"

# run_backup <dest> <relative-path>...: feed the paths NUL-separated.
run_backup() {
  local dest=$1 p
  shift
  OUT=$(for p in "$@"; do printf '%s\0' "$p"; done | "$BACKUP" "$dest" 2>&1) && RC=0 || RC=$?
}

test_backup_copies_verifies_and_writes_manifest() {
  local dest="$HOME/bk"
  mkdir -p "$HOME/.config/niri/dms" "$HOME/dir with space"
  printf 'one\n' >"$HOME/.config/niri/config.kdl"
  printf 'two\n' >"$HOME/dir with space/a b.txt"
  run_backup "$dest" .config/niri/config.kdl "dir with space/a b.txt" .config/niri/missing.kdl ""
  assert_eq 0 "$RC" "exit status: $OUT"
  assert_eq "$dest" "$OUT" "prints the destination"
  cmp "$HOME/.config/niri/config.kdl" "$dest/.config/niri/config.kdl"
  cmp "$HOME/dir with space/a b.txt" "$dest/dir with space/a b.txt"
  assert_eq $'.config/niri/config.kdl\ndir with space/a b.txt' "$(cat "$dest/MANIFEST")" "MANIFEST"
  assert_contains "$(cat "$dest/RESTORE.txt")" "--restore"
  assert_contains "$(cat "$dest/RESTORE.txt")" "$dest"
}

test_backup_keeps_symlinks() {
  local dest="$HOME/bk"
  printf 'x\n' >"$HOME/target.txt"
  ln -s target.txt "$HOME/link.txt"
  run_backup "$dest" link.txt
  assert_eq 0 "$RC" "exit status: $OUT"
  [[ -L "$dest/link.txt" ]] || fail "backup of a symlink is not a symlink"
  assert_eq target.txt "$(readlink "$dest/link.txt")" "link target"
}

test_backup_removes_empty_dir() {
  local dest="$HOME/bk"
  run_backup "$dest" .config/nothing "" 
  assert_eq 0 "$RC" "exit status: $OUT"
  assert_eq "" "$OUT" "prints nothing when no backup was made"
  [[ ! -e "$dest" ]] || fail "empty backup dir was left behind"
}

test_backup_fails_on_unreadable_file() {
  local dest="$HOME/bk"
  printf 'secret\n' >"$HOME/locked.txt"
  chmod 000 "$HOME/locked.txt"
  [[ ! -r "$HOME/locked.txt" ]] || { chmod 600 "$HOME/locked.txt"; fail "test needs a non-root user"; }
  run_backup "$dest" locked.txt
  chmod 600 "$HOME/locked.txt"
  assert_eq 1 "$RC" "exit status"
  assert_contains "$OUT" "locked.txt"
  assert_not_contains "$OUT" "$dest"$'\n'
}

run_tests "$@"
