#!/usr/bin/env bash
# Tests for the per-component package lists in packages/*.txt, which install.sh
# reads. Format rules, exact base set, and (when reachable) that every name
# exists in the Arch repos or on the AUR.
# shellcheck source=tests/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

PKG_DIR="$REPO/packages"
PKG_FILES=(base niri-dms terminal input-vi fonts)

# Package names of one list: no comments, blank lines or surrounding spaces.
pkg_names() {
  grep -vE '^[[:space:]]*(#|$)' "$1" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' || true
}

test_package_files_format() {
  local name file line n=0 seen
  for name in "${PKG_FILES[@]}"; do
    file="$PKG_DIR/$name.txt"
    [[ -f "$file" ]] || fail "packages/$name.txt missing"
    # First line: a one-line comment naming the component.
    head -n 1 "$file" | grep -q '^# ' || fail "$name.txt: first line must be a '# ' comment"
    seen=$(mktemp "$TEST_TMP/seen.XXXXXX")
    while IFS= read -r line || [[ -n "$line" ]]; do
      # Blank lines and comments are allowed.
      [[ -z "$line" || "$line" == \#* ]] && continue
      # Only the pattern: optional aur: prefix, then a pacman/AUR name.
      [[ "$line" =~ ^(aur:)?[a-z0-9@._+-]+$ ]] || fail "$name.txt: bad line '$line'"
      grep -qxF -- "$line" "$seen" && fail "$name.txt: duplicate '$line'"
      printf '%s\n' "$line" >>"$seen"
      n=$((n + 1))
    done <"$file"
  done
  [[ $n -gt 0 ]] || fail "no package lines found"
}

test_repo_packages_exist() {
  local name file bad=0
  if ! command -v pacman >/dev/null 2>&1; then
    printf '    (pacman not installed: skipped)\n'
    return 0
  fi
  for file in "${PKG_FILES[@]}"; do
    while IFS= read -r name; do
      [[ "$name" == aur:* ]] && continue
      if ! pacman -Si "$name" >/dev/null 2>&1; then
        printf '    not in the repos: %s (%s.txt)\n' "$name" "$file" >&2
        bad=$((bad + 1))
      fi
    done < <(pkg_names "$PKG_DIR/$file.txt")
  done
  [[ $bad -eq 0 ]] || fail "$bad package(s) not found by pacman -Si"
}

test_aur_packages_exist() {
  local name file bad=0 json
  if ! command -v jq >/dev/null 2>&1; then
    printf '    (jq not installed: skipped)\n'
    return 0
  fi
  for file in "${PKG_FILES[@]}"; do
    while IFS= read -r name; do
      [[ "$name" == aur:* ]] || continue
      name=${name#aur:}
      if ! json=$(curl -gfs --max-time 20 "https://aur.archlinux.org/rpc/v5/info?arg[]=$name"); then
        # Offline or AUR down: skip the whole check, do not fail the suite.
        printf '    (AUR unreachable: skipped)\n'
        return 0
      fi
      if ! jq -e '.resultcount == 1' <<<"$json" >/dev/null; then
        printf '    not on the AUR: %s (%s.txt)\n' "$name" "$file" >&2
        bad=$((bad + 1))
      fi
    done < <(pkg_names "$PKG_DIR/$file.txt")
  done
  [[ $bad -eq 0 ]] || fail "$bad AUR package(s) not found"
}

test_niri_dms_includes_ghostty() {
  pkg_names "$PKG_DIR/niri-dms.txt" | grep -qxF ghostty \
    || fail "niri-dms.txt must include ghostty (C7)"
}

test_base_is_exact() {
  assert_eq "git chezmoi gitleaks jq" "$(pkg_names "$PKG_DIR/base.txt" | paste -sd' ' -)" \
    "base.txt package set"
}

run_tests "$@"
