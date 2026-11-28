#!/usr/bin/env bash
# The container test must refuse to run outside a throwaway container.
# shellcheck source=tests/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

CT="$REPO/tests/container-test.sh"

test_refuses_without_container_marker() {
  local before after
  before=$(find "$HOME" -printf '%p %T@\n' | sort | sha256sum)
  CONTAINER_TEST_MARKERS="$TEST_TMP/no-such-marker" assert_fails bash "$CT"
  assert_contains "$OUT" "refusing to run outside a container"
  after=$(find "$HOME" -printf '%p %T@\n' | sort | sha256sum)
  assert_eq "$before" "$after" "HOME untouched"
}

test_refuses_wrong_user_even_with_marker() {
  [[ "$(id -u)" -ne 0 ]] || return 0 # as root the script would proceed; skip
  [[ "$(id -un)" != tester ]] || return 0
  : >"$TEST_TMP/marker"
  CONTAINER_TEST_MARKERS="$TEST_TMP/marker" assert_fails bash "$CT"
  assert_contains "$OUT" "refusing to run as"
}

run_tests "$@"
