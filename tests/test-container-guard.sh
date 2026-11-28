#!/usr/bin/env bash
# The container test must refuse to run outside a throwaway container.
# shellcheck source=tests/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

CT="$REPO/tests/container-test.sh"

test_refuses_without_container_marker() {
  local before after h
  h=$(mk_home)
  before=$(find "$h" -printf '%p %T@\n' | sort | sha256sum)
  HOME=$h CONTAINER_TEST_MARKERS="$TEST_TMP/no-such-marker" assert_fails bash "$CT"
  assert_contains "$OUT" "refusing to run outside a container"
  after=$(find "$h" -printf '%p %T@\n' | sort | sha256sum)
  assert_eq "$before" "$after" "temp home untouched"
}

test_refuses_wrong_user_even_with_marker() {
  [[ "$(id -u)" -ne 0 ]] || return 0 # as root the script would proceed; skip
  [[ "$(id -un)" != tester ]] || return 0
  : >"$TEST_TMP/marker"
  HOME=$(mk_home) CONTAINER_TEST_MARKERS="$TEST_TMP/marker" assert_fails bash "$CT"
  assert_contains "$OUT" "refusing to run as"
}

run_tests "$@"
