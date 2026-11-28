#!/usr/bin/env bash
# Tests for scripts/dms-settings-filter and the modify_ script that merges the
# repo's DMS behaviour keys into the live ~/.config/dms/settings.json.
# Every fixture is built at runtime in a temp dir; home paths come from leak_str.
# shellcheck disable=SC2016 # jq programs and sh -c scripts use $ on purpose
# shellcheck source=tests/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

FILTER="$REPO/scripts/dms-settings-filter"
MODIFY_TMPL=home/dot_config/dms/modify_settings.json.tmpl

# A fake monitor "make model serial" description, assembled from pieces.
fake_model() { printf '%s %s %s\n' "ACME" "Z""X27" "QQ""0000FAKE"; }

json() {
  local prog=$1
  shift
  jq -n -c "$@" "$prog"
}

# put <file> <content>: write content without a trailing newline, like DMS.
put() { printf '%s' "$2" >"$1"; }

# pretty <compact json>: DMS-like pretty JSON (2-space indent, no trailing newline).
pretty() { jq -j . <<<"$1"; }

canon() { jq -S -c . "$1"; }

# A settings object holding machine keys at several depths.
mixed_settings() {
  json '{
    showSeconds: true,
    barConfigs: [{id: "default", spacing: 4, screenPreferences: ["all"]}],
    dockConfigs: [{enabled: true, isolateDisplays: false}],
    greeterWidgetInstances: [{id: "clock", config: {format: "24h", displayPreferences: ["all"]}}],
    displayPreviousRefreshModes: {niri: {($m): {mode: "1920x1080@60"}}},
    lockScreenWallpaperPath: "",
    clockFormat: "24h"
  }' --arg m "$(fake_model)"
}

# --- filter ----------------------------------------------------------------------

test_filter_drops_nested_machine_keys() {
  local in out expected
  in="$HOME/in.json"
  put "$in" "$(mixed_settings)"
  assert_ok "$FILTER" "$in"
  out=$OUT
  expected=$(json '{
    barConfigs: [{id: "default", spacing: 4}],
    clockFormat: "24h",
    dockConfigs: [{enabled: true}],
    greeterWidgetInstances: [{config: {format: "24h"}, id: "clock"}],
    showSeconds: true
  }')
  assert_eq "$expected" "$(jq -S -c . <<<"$out")" "filtered object"
  # -S: the output is already sorted.
  assert_eq "$(jq -S . <<<"$out")" "$out" "sorted output"
  assert_not_contains "$out" "ACME"
  assert_not_contains "$out" "screenPreferences"
  assert_not_contains "$out" "isolateDisplays"
  assert_not_contains "$out" "displayPreferences"
  # stdin works the same as a file argument.
  assert_eq "$out" "$("$FILTER" <"$in")" "stdin output"
}

test_filter_drops_home_strings() {
  local in hp out
  in="$HOME/in.json"
  hp=$(leak_str home_path)
  put "$in" "$(json '{
    icon: $h, keep: "ok",
    list: ["a", $h, "b"],
    nested: {logo: $h, size: 3},
    objs: [{file: $h, id: 1}]
  }' --arg h "$hp")"
  assert_ok "$FILTER" "$in"
  out=$OUT
  assert_eq '{"keep":"ok","list":["a","b"],"nested":{"size":3},"objs":[{"id":1}]}' \
    "$(jq -S -c . <<<"$out")" "filtered object"
  assert_not_contains "$out" "/ho""me/"
}

test_filter_is_idempotent() {
  local in once twice
  in="$HOME/in.json"
  put "$in" "$(mixed_settings)"
  once=$("$FILTER" "$in")
  twice=$("$FILTER" <<<"$once")
  assert_eq "$once" "$twice" "filter applied twice"
}

test_filter_rejects_invalid_and_empty() {
  local f content
  f="$HOME/in.json"
  for content in '{bad' '' '[]' '{}' '"text"' '{"a":1} {"b":2}'; do
    put "$f" "$content"
    assert_fails "$FILTER" "$f"
    assert_eq 1 "$RC" "exit code for '$content'"
    run_cmd sh -c '"$1" <"$2" 2>/dev/null' _ "$FILTER" "$f"
    assert_eq 1 "$RC" "exit code on stdin for '$content'"
    assert_eq "" "$OUT" "no output for '$content'"
  done
}

test_filter_reads_regex_from_chezmoidata() {
  local re
  re=$(sed -n 's/^machineKeyRegex *= *"\(.*\)"$/\1/p' "$REPO/home/.chezmoidata.toml")
  assert_eq 'display|screen|monitor|output|wallpaper|weather|location|coord|path$' "$re" "machineKeyRegex"
  # Case-insensitive, and path$ only at the end of a key.
  put "$HOME/in.json" '{"DisplayX":1,"MONITORY":2,"iconPath":"a","pathology":3,"OutPut":4}'
  assert_ok "$FILTER" "$HOME/in.json"
  assert_eq '{"pathology":3}' "$(jq -c . <<<"$OUT")" "regex semantics"
}

test_filter_drops_weather_location_keys() {
  local in out city
  in="$HOME/in.json"
  city="Test""ville"
  put "$in" "$(json '{
    useFahrenheit: true,
    weatherLocation: $c, weatherCoordinates: "1.5,2.5", weatherEnabled: true,
    widgets: [{id: "w", config: {locationName: $c, coord: [1, 2], unit: "C"}}]
  }' --arg c "$city")"
  assert_ok "$FILTER" "$in"
  out=$OUT
  assert_eq '{"useFahrenheit":true,"widgets":[{"config":{"unit":"C"},"id":"w"}]}' \
    "$(jq -S -c . <<<"$out")" "filtered object"
  assert_not_contains "$out" "$city"
}

# --- modify_settings.json ------------------------------------------------------------

# render_modify <repo json>: render the modify_ template from a repo copy whose
# home/.dms-settings.json holds <repo json>. Prints the rendered script's path.
render_modify() {
  local copy out
  copy=$(mk_repo_copy)
  printf '%s\n' "$1" >"$copy/home/.dms-settings.json"
  cz_throwaway "$HOME" niri-dms "$copy"
  out=$(mktemp "$TEST_TMP/modify.XXXXXX")
  cz execute-template <"$copy/$MODIFY_TMPL" >"$out"
  printf '%s\n' "$out"
}

# modify <script> <live file> <out file>: run it like chezmoi does (live on stdin).
modify() {
  sh "$1" <"$2" >"$3"
}

test_modify_fresh_machine_emits_repo_json() {
  local repo m
  repo=$(jq -S . <<<'{"showSeconds":true,"barConfigs":[{"id":"default"}]}')
  m=$(render_modify "$repo")
  : >"$HOME/live.json"
  modify "$m" "$HOME/live.json" "$HOME/out.json"
  [[ -s "$HOME/out.json" ]] || fail "empty output on a fresh machine"
  assert_eq "$repo" "$(cat "$HOME/out.json")" "fresh machine output"
}

test_modify_repo_wins_on_behaviour_key() {
  local m
  m=$(render_modify '{"showSeconds":true}')
  put "$HOME/live.json" "$(pretty '{"showSeconds":false,"clockFormat":"12h"}')"
  modify "$m" "$HOME/live.json" "$HOME/out.json"
  assert_eq '{"showSeconds":true,"clockFormat":"12h"}' "$(jq -c . "$HOME/out.json")" "merged"
  # DMS style: live key order kept, no trailing newline.
  assert_eq "}" "$(tail -c 1 "$HOME/out.json")" "last byte"
}

test_modify_restores_nested_machine_keys() {
  local m live out
  live=$(mixed_settings)
  # A repo that (wrongly) carries machine keys with other values must not win.
  m=$(render_modify "$(json '{
    showSeconds: false,
    barConfigs: [{id: "default", spacing: 8, screenPreferences: ["other"]}],
    dockConfigs: [{enabled: false}],
    greeterWidgetInstances: [{id: "clock", config: {format: "12h", displayPreferences: []}}],
    displayPreviousRefreshModes: {}
  }')")
  put "$HOME/live.json" "$(pretty "$live")"
  modify "$m" "$HOME/live.json" "$HOME/out.json"
  out=$(cat "$HOME/out.json")
  assert_eq false "$(jq -c .showSeconds <<<"$out")" "behaviour key"
  assert_eq 8 "$(jq -c '.barConfigs[0].spacing' <<<"$out")" "nested behaviour key"
  assert_eq false "$(jq -c '.dockConfigs[0].enabled' <<<"$out")" "dock behaviour key"
  assert_eq '"12h"' "$(jq -c '.greeterWidgetInstances[0].config.format' <<<"$out")" "widget key"
  assert_eq '["all"]' "$(jq -c '.barConfigs[0].screenPreferences' <<<"$out")" "bar screens"
  assert_eq false "$(jq -c '.dockConfigs[0].isolateDisplays' <<<"$out")" "dock displays"
  assert_eq '["all"]' "$(jq -c '.greeterWidgetInstances[0].config.displayPreferences' <<<"$out")" \
    "widget displays"
  assert_eq "$(jq -c .displayPreviousRefreshModes <<<"$live")" \
    "$(jq -c .displayPreviousRefreshModes <<<"$out")" "refresh modes"
}

test_modify_restores_weather_location_keys() {
  local m live out city
  city="Test""ville"
  live=$(json '{
    weatherLocation: $c, weatherCoordinates: "1.5,2.5", showSeconds: true,
    widgets: [{id: "w", config: {locationName: $c, unit: "C"}}]
  }' --arg c "$city")
  m=$(render_modify "$(json '{
    showSeconds: false, weatherLocation: "elsewhere",
    widgets: [{id: "w", config: {locationName: "elsewhere", unit: "F"}}]
  }')")
  put "$HOME/live.json" "$(pretty "$live")"
  modify "$m" "$HOME/live.json" "$HOME/out.json"
  out=$(cat "$HOME/out.json")
  assert_eq false "$(jq -c .showSeconds <<<"$out")" "behaviour key"
  assert_eq '"F"' "$(jq -c '.widgets[0].config.unit' <<<"$out")" "nested behaviour key"
  assert_eq "\"$city\"" "$(jq -c .weatherLocation <<<"$out")" "top-level location"
  assert_eq '"1.5,2.5"' "$(jq -c .weatherCoordinates <<<"$out")" "coordinates"
  assert_eq "\"$city\"" "$(jq -c '.widgets[0].config.locationName' <<<"$out")" "nested location"
}

test_modify_keeps_live_array_on_length_mismatch() {
  local m live
  live='{"barConfigs":[{"id":"a","spacing":1},{"id":"b","spacing":2}],"actions":["x","y"]}'
  m=$(render_modify '{"barConfigs":[{"id":"a","spacing":9}],"actions":["z"]}')
  put "$HOME/live.json" "$(pretty "$live")"
  modify "$m" "$HOME/live.json" "$HOME/out.json"
  assert_eq '[{"id":"a","spacing":1},{"id":"b","spacing":2}]' \
    "$(jq -c .barConfigs "$HOME/out.json")" "array of objects kept"
  # Arrays of plain values are behaviour: the repo's array wins.
  assert_eq '["z"]' "$(jq -c .actions "$HOME/out.json")" "array of strings"
}

test_modify_restores_home_strings_inside_arrays() {
  local m hp live
  hp=$(leak_str home_path)
  live=$(json '{
    barConfigs: [{id: "a", icon: $h, spacing: 1}],
    recent: ["x", $h],
    pair: ["p", $h]
  }' --arg h "$hp")
  m=$(render_modify '{"barConfigs":[{"icon":"builtin","id":"a","spacing":5}],"recent":["z"],"pair":["q","r"]}')
  put "$HOME/live.json" "$(pretty "$live")"
  modify "$m" "$HOME/live.json" "$HOME/out.json"
  assert_eq "$(json '[{id: "a", icon: $h, spacing: 5}]' --arg h "$hp")" \
    "$(jq -c .barConfigs "$HOME/out.json")" "home string in array of objects"
  # A shorter repo array would drop the machine's own path: the live array stays.
  assert_eq "$(json '["x", $h]' --arg h "$hp")" "$(jq -c .recent "$HOME/out.json")" "recent"
  # Same length: merged element by element, the home path restored in place.
  assert_eq "$(json '["q", $h]' --arg h "$hp")" "$(jq -c .pair "$HOME/out.json")" "pair"
}

test_modify_keeps_unknown_live_keys() {
  local m
  m=$(render_modify '{"showSeconds":true,"barConfigs":[{"id":"a","spacing":2}]}')
  put "$HOME/live.json" "$(pretty '{"newDmsKey":{"x":1},"showSeconds":false,"barConfigs":[{"id":"a","spacing":1,"newBarKey":"v"}]}')"
  modify "$m" "$HOME/live.json" "$HOME/out.json"
  assert_eq '{"newDmsKey":{"x":1},"showSeconds":true,"barConfigs":[{"id":"a","spacing":2,"newBarKey":"v"}]}' \
    "$(jq -c . "$HOME/out.json")" "unknown keys kept"
}

test_modify_passthrough_byte_identical_when_equal() {
  local m live
  live=$(mixed_settings)
  m=$(render_modify "$(jq -c . <<<"$live" | "$FILTER")")
  # Unusual formatting proves the input is passed through, not re-serialised.
  jq -j --indent 4 . <<<"$live" >"$HOME/live.json"
  modify "$m" "$HOME/live.json" "$HOME/out.json"
  cmp -s "$HOME/live.json" "$HOME/out.json" || fail "output differs from the live file"
}

test_modify_passthrough_on_invalid_json() {
  local m content
  m=$(render_modify '{"showSeconds":true}')
  for content in '{bad' '[1,2]' '"text"'; do
    put "$HOME/live.json" "$content"
    run_cmd sh -c 'sh "$1" <"$2" >"$3"' _ "$m" "$HOME/live.json" "$HOME/out.json"
    assert_eq 0 "$RC" "exit code for '$content'"
    cmp -s "$HOME/live.json" "$HOME/out.json" || fail "'$content' was not passed through"
    assert_contains "$OUT" "left unchanged"
  done
}

test_modify_passthrough_when_machine_key_cannot_be_restored() {
  local m
  # The repo turned an object holding a machine key into a string: keeping
  # the machine key wins over applying the repo value.
  m=$(render_modify '{"dashOptions":"compact"}')
  put "$HOME/live.json" "$(pretty '{"dashOptions":{"screenSide":"left"},"showSeconds":true}')"
  run_cmd sh -c 'sh "$1" <"$2" >"$3"' _ "$m" "$HOME/live.json" "$HOME/out.json"
  assert_eq 0 "$RC" "exit code"
  cmp -s "$HOME/live.json" "$HOME/out.json" || fail "live file was not passed through"
}

test_modify_passthrough_without_jq() {
  local m bin t repo
  repo=$(jq -S . <<<'{"showSeconds":true}')
  m=$(render_modify "$repo")
  bin=$(mktemp -d "$TEST_TMP/nojq.XXXXXX")
  for t in sh cat mktemp rm; do ln -s "$(command -v "$t")" "$bin/$t"; done
  put "$HOME/live.json" "$(pretty '{"showSeconds":false}')"
  run_cmd env PATH="$bin" sh -c 'sh "$1" <"$2" >"$3"' _ "$m" "$HOME/live.json" "$HOME/out.json"
  assert_eq 0 "$RC" "exit code"
  assert_contains "$OUT" "jq not found"
  cmp -s "$HOME/live.json" "$HOME/out.json" || fail "live file was not passed through"
  # A fresh machine still gets the repo JSON without jq.
  : >"$HOME/live.json"
  env PATH="$bin" sh "$m" <"$HOME/live.json" >"$HOME/out.json"
  assert_eq "$repo" "$(cat "$HOME/out.json")" "fresh machine without jq"
}

test_modify_fails_when_mktemp_fails() {
  local m
  m=$(render_modify '{"showSeconds":true}')
  mkdir "$HOME/ro"
  chmod 500 "$HOME/ro"
  if [[ -w "$HOME/ro" ]]; then
    return 0 # root ignores permissions: nothing to test
  fi
  # Live file empty (fresh machine) and non-empty: both must fail, with no output.
  : >"$HOME/live.json"
  run_cmd sh -c 'TMPDIR="$1" sh "$2" <"$3" 2>/dev/null' _ "$HOME/ro" "$m" "$HOME/live.json"
  chmod 700 "$HOME/ro"
  [[ $RC -ne 0 ]] || fail "exit 0 although mktemp failed (fresh machine)"
  assert_eq "" "$OUT" "no output (fresh machine)"
  put "$HOME/live.json" '{"showSeconds":false}'
  chmod 500 "$HOME/ro"
  run_cmd sh -c 'TMPDIR="$1" sh "$2" <"$3" 2>/dev/null' _ "$HOME/ro" "$m" "$HOME/live.json"
  chmod 700 "$HOME/ro"
  [[ $RC -ne 0 ]] || fail "exit 0 although mktemp failed (existing settings)"
  assert_eq "" "$OUT" "no output (existing settings)"
}

test_modify_template_passes_shellcheck() {
  command -v shellcheck >/dev/null || fail "shellcheck is required"
  cz_throwaway "$HOME" niri-dms
  # The real repo JSON resolves through include under .chezmoiroot.
  cz execute-template <"$REPO/$MODIFY_TMPL" >"$HOME/modify.sh"
  assert_contains "$(cat "$HOME/modify.sh")" "$(head -c 40 "$REPO/home/.dms-settings.json")"
  assert_ok shellcheck -s sh - <"$HOME/modify.sh"
}

test_modify_via_chezmoi_apply() {
  local copy target before
  copy=$(mk_repo_copy)
  printf '%s\n' '{"showSeconds":true}' >"$copy/home/.dms-settings.json"
  cz_throwaway "$HOME" niri-dms "$copy"
  target="$HOME/.config/dms/settings.json"
  mkdir -p "$HOME/.config/dms"
  put "$target" "$(pretty '{"showSeconds":false,"screenPreferences":{"dankBar":["all"]}}')"
  cz apply --force "$target"
  assert_eq '{"showSeconds":true,"screenPreferences":{"dankBar":["all"]}}' \
    "$(jq -c . "$target")" "applied"
  assert_eq "" "$(cz status "$target")" "second run has nothing to do"
  # Invalid live JSON survives an apply byte for byte.
  put "$target" '{bad'
  before=$(cat "$target")
  cz apply --force "$target" 2>/dev/null
  assert_eq "$before" "$(cat "$target")" "invalid file untouched"
}

run_tests "$@"
