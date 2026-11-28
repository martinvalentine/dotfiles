#!/usr/bin/env bash
# Copy files from $HOME into a backup folder and verify every copy.
#
#   backup-targets.sh <dest-dir>      targets (relative to $HOME) NUL-separated on stdin
#
# Targets that do not exist are skipped. Each copy keeps its relative path
# below <dest-dir>, symlinks stay symlinks, and each copy is compared with the
# original. <dest-dir>/MANIFEST lists the copied paths (one per line) and
# <dest-dir>/RESTORE.txt holds the command that puts them back.
#
# Exit 0 when everything was copied and verified (or nothing needed copying),
# 1 on any failure. The destination is printed only when a backup was made;
# an empty destination is removed again.
set -euo pipefail

die() {
  printf 'backup-targets: %s\n' "$*" >&2
  exit 1
}

# verify_copy <relative-path> <dest>
verify_copy() {
  local rel=$1 copy=$2/$1
  if [[ -L "$rel" ]]; then
    [[ -L "$copy" && "$(readlink -- "$rel")" == "$(readlink -- "$copy")" ]]
  elif [[ -d "$rel" ]]; then
    diff -rq --no-dereference -- "$rel" "$copy" >/dev/null
  else
    cmp -s -- "$rel" "$copy"
  fi
}

main() {
  [[ $# -eq 1 && -n "$1" ]] || die "usage: backup-targets.sh <dest-dir>"
  local dest=$1 script_dir rel count=0
  [[ "$dest" == /* ]] || dest=$PWD/$dest
  script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)

  mkdir -p -- "$dest"
  cd -- "$HOME"

  : >"$dest/MANIFEST"
  while IFS= read -r -d '' rel; do
    [[ -n "$rel" ]] || continue
    case "$rel" in
      /* | .. | ../* | */../* | */.. | *$'\n'*) die "refusing unsafe path: $rel" ;;
    esac
    [[ -e "$rel" || -L "$rel" ]] || continue
    cp -a --parents -- "$rel" "$dest" || die "could not copy $rel"
    verify_copy "$rel" "$dest" || die "copy of $rel does not match the original"
    printf '%s\n' "$rel" >>"$dest/MANIFEST"
    count=$((count + 1))
  done

  if [[ $count -eq 0 ]]; then
    rm -f -- "$dest/MANIFEST"
    rmdir -- "$dest" 2>/dev/null || true
    return 0
  fi

  {
    printf 'Backup made by dotfiles install.sh.\n\n'
    printf 'To put these files back and stop chezmoi from managing them, run:\n\n'
    printf '  %q --restore %q\n' "$script_dir/../install.sh" "$dest"
  } >"$dest/RESTORE.txt"
  printf '%s\n' "$dest"
}

main "$@"
