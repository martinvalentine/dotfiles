#!/usr/bin/env bash
# Run every tests/test-*.sh; exit non-zero if any of them fails.
set -u
dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
rc=0
for f in "$dir"/test-*.sh; do
  [[ -e "$f" ]] || continue
  printf '== %s\n' "$(basename -- "$f")"
  bash "$f" || rc=1
done
if [[ $rc -eq 0 ]]; then echo "ALL TESTS PASSED"; else echo "SOME TESTS FAILED"; fi
exit "$rc"
