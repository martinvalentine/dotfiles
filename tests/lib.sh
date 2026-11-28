# shellcheck shell=bash
# Plain-bash test helpers. A test file sources this, defines test_* functions
# and ends with: run_tests "$@"
#
# Every test runs in its own subshell with `set -e`, a fresh temporary $HOME
# and XDG_CONFIG_HOME, no global or system git config, and a `niri` shim that
# always fails. Tests never read the owner's local leak denylist and never
# query the running compositor.

REPO=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
# shellcheck disable=SC2034 # used by the test files
CHECK="$REPO/scripts/check-leaks.sh"
TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-tests.XXXXXX")
trap 'rm -rf -- "$TEST_TMP"' EXIT
shopt -s inherit_errexit

# Hermetic from the first line on, even before run_tests.
export XDG_CONFIG_HOME="$TEST_TMP/xdg-config"
mkdir -p "$TEST_TMP/shims" "$XDG_CONFIG_HOME"
printf '#!/bin/sh\nexit 1\n' >"$TEST_TMP/shims/niri"
chmod +x "$TEST_TMP/shims/niri"
export PATH="$TEST_TMP/shims:$PATH"
unset NIRI_SOCKET

# Output and exit status of the last assert_ok / assert_fails / run_cmd.
OUT=""
RC=0

fail() {
  printf '    FAIL: %s\n' "$*" >&2
  exit 1
}

run_cmd() {
  OUT=$("$@" 2>&1) && RC=0 || RC=$?
}

assert_eq() {
  [[ "$1" == "$2" ]] || fail "${3:-assert_eq}: expected '$1', got '$2'"
}

assert_ok() {
  run_cmd "$@"
  [[ $RC -eq 0 ]] || fail "expected success (got $RC): $*"$'\n'"$OUT"
}

assert_fails() {
  run_cmd "$@"
  [[ $RC -ne 0 ]] || fail "expected failure: $*"$'\n'"$OUT"
}

assert_contains() {
  [[ "$1" == *"$2"* ]] || fail "expected to find '$2' in:"$'\n'"$1"
}

assert_not_contains() {
  [[ "$1" != *"$2"* ]] || fail "did not expect '$2' in:"$'\n'"$1"
}

# Temporary $HOME with an empty ~/.config. Prints its path.
mk_home() {
  local h
  h=$(mktemp -d "$TEST_TMP/home.XXXXXX")
  mkdir -p "$h/.config"
  printf '%s\n' "$h"
}

# Temporary git repo with copies of the repo's .gitleaks.toml and .gitignore,
# hooks taken from this repo (absolute core.hooksPath), one initial commit and
# a local bare remote named origin. Prints the repo path.
mk_git_sandbox() {
  local d
  d=$(mktemp -d "$TEST_TMP/sandbox.XXXXXX")
  git init -q -b main "$d/repo"
  git init -q --bare -b main "$d/remote.git"
  cp "$REPO/.gitleaks.toml" "$REPO/.gitignore" "$d/repo/"
  git -C "$d/repo" config user.name "Test User"
  git -C "$d/repo" config user.email "test@example.invalid"
  git -C "$d/repo" config commit.gpgsign false
  git -C "$d/repo" config core.hooksPath "$REPO/.githooks"
  git -C "$d/repo" remote add origin "$d/remote.git"
  git -C "$d/repo" add .gitleaks.toml .gitignore
  git -C "$d/repo" commit -q --no-verify -m "chore: init sandbox"
  printf '%s\n' "$d/repo"
}

# Sensitive-looking strings, assembled at runtime so no tracked file holds them.
leak_str() {
  case "$1" in
    token) printf 'gh%s_%s%s%s\n' p "Zx9Qw8Er7Ty6" "Ui5Op4As3Df2" "Gh1Jk0LmNbVc" ;;
    home_path) printf '/%s/%s/x\n' "ho""me" "Alice.B" ;;
    monitor) printf '%s "%s" {\n' "out""put" "DP-9" ;;
    literal) printf 'QX%s-%s\n' "7731" "FAKESERIAL" ;;
    *) fail "leak_str: unknown kind '$1'" ;;
  esac
}

# Throwaway chezmoi: config, state and cache live in a temp dir, destination is
# the given $HOME. Never touches the real ~/.config/chezmoi.
#   cz_throwaway <home> <components> [source-repo]
# <components> is comma separated (e.g. niri-dms,terminal). chezmoi itself
# splits --promptMultichoice values on "/" (a comma would stay one value), so
# the commas are converted here. Defines cz(), bound to that config.
cz_throwaway() {
  local home=$1 comps=${2//,//} src=${3:-$REPO}
  CZ_HOME=$home
  CZ_SRC=$src
  CZ_CFG=$(mktemp -d "$TEST_TMP/cz.XXXXXX")
  cz_init "$comps"
}

# (Re)run chezmoi init against the throwaway config; extra args go to init.
cz_init() {
  local comps=${1//,//}
  shift || true
  cz init --source "$CZ_SRC" --working-tree "$CZ_SRC" \
    --promptMultichoice "Components to install=$comps" "$@" >/dev/null
}

cz() {
  HOME=$CZ_HOME chezmoi --no-tty --config "$CZ_CFG/chezmoi.toml" \
    --persistent-state "$CZ_CFG/state.boltdb" --cache "$CZ_CFG/cache" "$@"
}

# Copy of the repo without .git and agent scratch dirs, for planting source files.
mk_repo_copy() {
  local d
  d=$(mktemp -d "$TEST_TMP/repocopy.XXXXXX")
  tar -C "$REPO" --exclude=./.git --exclude=./.superpowers -cf - . | tar -C "$d" -xf -
  printf '%s\n' "$d"
}

_test_env() {
  HOME=$(mk_home)
  export HOME
  export XDG_CONFIG_HOME="$HOME/.config"
  export GIT_CONFIG_NOSYSTEM=1
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX GIT_CONFIG_GLOBAL \
    GIT_CONFIG_SYSTEM GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
    GITLEAKS_CONFIG GITLEAKS_CONFIG_TOML NIRI_SOCKET
}

# Run every test_* function (or only the names given) in its own subshell.
run_tests() {
  local t rc n=0 failed=0 names
  if [[ $# -gt 0 ]]; then
    names=("$@")
  else
    mapfile -t names < <(declare -F | awk '{print $3}' | grep '^test_')
  fi
  for t in "${names[@]}"; do
    n=$((n + 1))
    (
      set -e
      _test_env
      cd "$HOME"
      "$t"
    ) >"$TEST_TMP/test.out" 2>&1
    rc=$?
    if [[ $rc -eq 0 ]]; then
      printf 'PASS %s\n' "$t"
    else
      printf 'FAIL %s\n' "$t"
      sed 's/^/    /' "$TEST_TMP/test.out"
      failed=$((failed + 1))
    fi
  done
  printf '%s: %d run, %d failed\n' "$(basename -- "$0")" "$n" "$failed"
  [[ $failed -eq 0 ]]
}
