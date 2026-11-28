#!/usr/bin/env bash
# Tests for scripts/check-leaks.sh and the git hooks that call it.
# shellcheck source=tests/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# --- helpers -----------------------------------------------------------------

write_file() {
  mkdir -p "$(dirname -- "$1/$2")"
  printf '%s\n' "$3" >"$1/$2"
}

stage() {
  write_file "$@"
  git -C "$1" add -f -- "$2"
}

commit_leak() {
  stage "$1" "$2" "$3"
  git -C "$1" commit -q --no-verify -m "${4:-test: add $2}"
}

with_chezmoiroot() {
  printf 'home\n' >"$1/.chezmoiroot"
  git -C "$1" add .chezmoiroot
}

# write_denylist <literal...>: local denylist in the test's XDG_CONFIG_HOME.
write_denylist() {
  mkdir -p "$XDG_CONFIG_HOME/dotfiles"
  {
    printf '# local leak denylist (test)\n\n'
    printf '%s\n' "$@"
    printf '   \n'
  } >"$XDG_CONFIG_HOME/dotfiles/leak-denylist"
  chmod 600 "$XDG_CONFIG_HOME/dotfiles/leak-denylist"
}

# expect_staged_leak <check-id>: run --staged in the cwd repo, expect exit 1.
expect_staged_leak() {
  assert_fails "$CHECK" --staged
  assert_eq 1 "$RC" "exit code"
  assert_contains "$OUT" "LEAK $1: "
}

# expect_name_blocked <source path>: staged name is reported, both with the
# attribute-stripping fallback (no .chezmoiroot) and through chezmoi.
expect_name_blocked() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" "$1" "x"
  cd "$sb"
  expect_staged_leak denylist-name
  assert_contains "$OUT" "$1"
  if command -v chezmoi >/dev/null; then
    with_chezmoiroot "$sb"
    expect_staged_leak denylist-name
    assert_contains "$OUT" "$1"
  fi
}

# --- gitleaks ----------------------------------------------------------------

test_blocks_fake_token() {
  local sb tok
  sb=$(mk_git_sandbox)
  tok=$(leak_str token)
  stage "$sb" notes.txt "token = $tok"
  cd "$sb"
  expect_staged_leak gitleaks
  assert_contains "$OUT" "notes.txt:1"
  assert_not_contains "$OUT" "$tok"
}

test_blocks_home_path_uppercase() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" notes.txt "cd $(leak_str home_path)"
  cd "$sb"
  expect_staged_leak gitleaks
  assert_contains "$OUT" "home-path"
  assert_not_contains "$OUT" "Alice"
}

test_blocks_home_path_lowercase() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" notes.txt "cd /ho""me/alice/x"
  cd "$sb"
  expect_staged_leak gitleaks
  assert_contains "$OUT" "home-path"
}

test_blocks_home_path_without_trailing_slash() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" notes.txt "HOME=/ho""me/alice"
  cd "$sb"
  expect_staged_leak gitleaks
  assert_contains "$OUT" "home-path"
  assert_not_contains "$OUT" "alice"
}

test_blocks_quoted_home_path_without_slash() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" notes.txt "dir = \"/ho""me/alice\""
  cd "$sb"
  expect_staged_leak gitleaks
  assert_contains "$OUT" "home-path"
}

test_allows_home_placeholder_and_chezmoi_paths() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" notes.txt "see /ho""me/<user>, /ho""me/dot_config/x and root/ho""me/.chezmoidata.toml"
  cd "$sb"
  assert_ok "$CHECK" --staged
}

test_allows_chezmoi_source_paths() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" notes.txt "see /ho""me/dot_config/niri/x and /ho""me/private_dot_ssh/"
  cd "$sb"
  assert_ok "$CHECK" --staged
}

test_allows_clean_staged_change() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" home/dot_config/app/config "theme = dark"
  cd "$sb"
  assert_ok "$CHECK" --staged
}

# --- denylist-name -------------------------------------------------------------

test_blocks_zsh_history() {
  expect_name_blocked home/dot_zsh_history
}

test_blocks_private_symlink_variant() {
  expect_name_blocked home/private_dot_ssh/id_ed25519
  expect_name_blocked home/symlink_dot_zsh_history
}

test_blocks_other_attribute_variants() {
  expect_name_blocked home/private_dot_config/private_dotfiles/private_readonly_leak-denylist
  expect_name_blocked home/dot_config/dms/modify_monitors.json.tmpl
  expect_name_blocked home/exact_dot_gnupg/private_pubring.kbx
  expect_name_blocked home/dot_local/share/encrypted_private_secret.env.age
}

test_blocks_ignored_source_still_reported() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" home/.chezmoiignore $'.ssh\n.ssh/**'
  stage "$sb" home/private_dot_ssh/private_config "Host *"
  cd "$sb"
  expect_staged_leak denylist-name
  assert_contains "$OUT" "home/private_dot_ssh/private_config"
  if command -v chezmoi >/dev/null; then
    with_chezmoiroot "$sb"
    expect_staged_leak denylist-name
    assert_contains "$OUT" "home/private_dot_ssh/private_config"
  fi
}

test_staged_names_use_chezmoi_target_path() {
  local sb shims
  sb=$(mk_git_sandbox)
  shims=$(mktemp -d "$TEST_TMP/shims.XXXXXX")
  # A chezmoi that maps every source path to a denylisted target.
  cat >"$shims/chezmoi" <<'EOF'
#!/bin/sh
while [ $# -gt 0 ]; do
  [ "$1" = --destination ] && dest=$2
  shift
done
printf '%s/.ssh/shim_target\n' "$dest"
EOF
  chmod +x "$shims/chezmoi"
  stage "$sb" home/dot_config/app/config "theme = dark"
  cd "$sb"
  assert_ok env PATH="$shims:$PATH" "$CHECK" --staged
  with_chezmoiroot "$sb"
  assert_fails env PATH="$shims:$PATH" "$CHECK" --staged
  assert_eq 1 "$RC" "exit code"
  assert_contains "$OUT" "LEAK denylist-name: home/dot_config/app/config"
}

test_allows_deleting_denylisted_file() {
  local sb
  sb=$(mk_git_sandbox)
  commit_leak "$sb" home/dot_zsh_history "x"
  git -C "$sb" rm -q home/dot_zsh_history
  cd "$sb"
  assert_ok "$CHECK" --staged
}

# --- kdl-output / outputs-placeholder ----------------------------------------

test_blocks_kdl_output_line() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" home/dot_config/niri/config.kdl \
    "$(printf '// monitors\n%s\n    scale 1\n}' "$(leak_str monitor)")"
  cd "$sb"
  expect_staged_leak kdl-output
  assert_contains "$OUT" "home/dot_config/niri/config.kdl:2"
  assert_not_contains "$OUT" "DP-9"
}

test_blocks_kdl_output_line_in_template() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" home/dot_config/niri/config.kdl.tmpl "  $(leak_str monitor)"$'\n}'
  cd "$sb"
  expect_staged_leak kdl-output
}

test_blocks_open_on_output_with_monitor_id() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" home/dot_config/niri/windowrules.kdl \
    "$(printf 'window-rule {\n    %s "%s" \n}' "open-on-""output" "Acme Panel SN0000")"
  cd "$sb"
  expect_staged_leak kdl-output
  assert_contains "$OUT" "home/dot_config/niri/windowrules.kdl:2"
  assert_not_contains "$OUT" "Acme"
}

test_blocks_open_on_output_connector_and_map_to_output() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" home/dot_config/niri/config.kdl "  $(printf '%s "DP-9"' "open-on-""output")"
  cd "$sb"
  expect_staged_leak kdl-output
  sb=$(mk_git_sandbox)
  stage "$sb" home/dot_config/niri/config.kdl "  $(printf '%s "DP-9"' "map-to-""output")"
  cd "$sb"
  expect_staged_leak kdl-output
}

test_allows_commented_open_on_output() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" home/dot_config/niri/config.kdl "$(printf '/-%s "DP-9"' "open-on-""output")"
  cd "$sb"
  assert_ok "$CHECK" --staged
}

test_allows_stock_commented_output() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" home/dot_config/niri/config.kdl \
    $'/-output "eDP-2" {\n    mode "1920x1080@120.030"\n    scale 2\n}'
  cd "$sb"
  assert_ok "$CHECK" --staged
}

test_blocks_nonempty_outputs_placeholder() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" home/dot_config/niri/dms/create_outputs.kdl \
    $'// Monitor layout lives here on each machine.\nlayout {\n}'
  cd "$sb"
  expect_staged_leak outputs-placeholder
  assert_contains "$OUT" "home/dot_config/niri/dms/create_outputs.kdl:2"
}

test_allows_comment_only_outputs_placeholder() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" home/dot_config/niri/dms/create_outputs.kdl \
    $'// Monitor layout lives here on each machine.\n\n/* Example:\n   see docs */\n// end'
  cd "$sb"
  assert_ok "$CHECK" --staged
}

# --- dms-template --------------------------------------------------------------

test_blocks_template_with_nested_machine_key() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" home/.dms-settings.json \
    "$(jq -S . <<<'{"barConfigs":[{"id":"default","screenPreferences":["all"]}]}')"
  cd "$sb"
  expect_staged_leak dms-template
  assert_contains "$OUT" "home/.dms-settings.json"
  assert_contains "$OUT" "dms-settings-filter"
}

test_blocks_empty_template() {
  local sb content
  for content in "" "{}" "{bad"; do
    sb=$(mk_git_sandbox)
    stage "$sb" home/.dms-settings.json "$content"
    cd "$sb"
    expect_staged_leak dms-template
    assert_contains "$OUT" "non-empty JSON object"
  done
}

test_blocks_template_with_braces() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" home/.dms-settings.json "$(jq -S . <<<'{"clockFormat":"{{ .x }}"}')"
  cd "$sb"
  expect_staged_leak dms-template
  assert_contains "$OUT" "'{{'"
}

test_allows_filtered_dms_template() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" home/.dms-settings.json \
    "$(jq -S . <<<'{"showSeconds":true,"barConfigs":[{"id":"default","spacing":4}]}')"
  cd "$sb"
  assert_ok "$CHECK" --staged
}

# --- local-literal -------------------------------------------------------------

test_blocks_local_literal() {
  local sb lit
  sb=$(mk_git_sandbox)
  lit=$(leak_str literal)
  write_denylist "$lit"
  stage "$sb" notes.txt $'first line\nserial: '"${lit,,}"
  cd "$sb"
  expect_staged_leak local-literal
  assert_contains "$OUT" "notes.txt:2"
  assert_not_contains "$OUT" "${lit,,}"
  assert_not_contains "$OUT" "$lit"
}

test_blocks_local_literal_in_staged_name() {
  local sb lit
  sb=$(mk_git_sandbox)
  lit=$(leak_str literal)
  write_denylist "$lit"
  stage "$sb" "docs/$lit.txt" "harmless"
  cd "$sb"
  expect_staged_leak local-literal
}

test_local_literal_ignores_blank_and_comment_lines() {
  local sb
  sb=$(mk_git_sandbox)
  write_denylist "$(leak_str literal)"
  stage "$sb" notes.txt $'# a comment line\n\nplain text'
  cd "$sb"
  assert_ok "$CHECK" --staged
}

test_local_literal_skipped_without_denylist() {
  local sb
  sb=$(mk_git_sandbox)
  stage "$sb" notes.txt "serial: $(leak_str literal)"
  cd "$sb"
  assert_ok "$CHECK" --staged
  assert_contains "$OUT" "local-literal skipped"
}

test_range_catches_literal_in_commit_message() {
  local sb lit
  sb=$(mk_git_sandbox)
  lit=$(leak_str literal)
  write_denylist "$lit"
  commit_leak "$sb" notes.txt "plain text" "fix: monitor $lit flicker"
  cd "$sb"
  assert_fails "$CHECK" --range HEAD~1..HEAD
  assert_eq 1 "$RC" "exit code"
  assert_contains "$OUT" "LEAK local-literal: $(git rev-parse --short HEAD)"
  assert_not_contains "$OUT" "$lit"
  assert_ok "$CHECK" --range HEAD~1..HEAD~1
}

# --- range modes -------------------------------------------------------------

test_range_reports_every_check() {
  local sb lit
  sb=$(mk_git_sandbox)
  lit=$(leak_str literal)
  write_denylist "$lit"
  stage "$sb" notes.txt "token = $(leak_str token)"
  stage "$sb" home/dot_zsh_history "x"
  stage "$sb" home/dot_config/niri/config.kdl "$(leak_str monitor)"$'\n}'
  stage "$sb" home/dot_config/niri/dms/create_outputs.kdl "layout {"$'\n}'
  stage "$sb" other.txt "$lit"
  stage "$sb" home/.dms-settings.json '{"displayNameMode":"model"}'
  git -C "$sb" commit -q --no-verify -m "test: many leaks"
  cd "$sb"
  assert_fails "$CHECK" --range HEAD~1..HEAD
  assert_eq 1 "$RC" "exit code"
  assert_contains "$OUT" "LEAK gitleaks: "
  assert_contains "$OUT" "LEAK denylist-name: "
  assert_contains "$OUT" "LEAK kdl-output: "
  assert_contains "$OUT" "LEAK outputs-placeholder: "
  assert_contains "$OUT" "LEAK local-literal: "
  assert_contains "$OUT" "LEAK dms-template: "
}

test_range_rejects_bad_revision() {
  local sb
  sb=$(mk_git_sandbox)
  cd "$sb"
  assert_fails "$CHECK" --range no-such-rev..HEAD
  assert_eq 2 "$RC" "exit code"
}

test_usage_error_exits_2() {
  assert_fails "$CHECK"
  assert_eq 2 "$RC" "exit code"
  assert_fails "$CHECK" --bogus
  assert_eq 2 "$RC" "exit code"
}

test_all_catches_leak_in_history() {
  local sb
  sb=$(mk_git_sandbox)
  mkdir -p "$sb/scripts"
  cp "$CHECK" "$sb/scripts/check-leaks.sh"
  commit_leak "$sb" notes.txt "cd $(leak_str home_path)"
  git -C "$sb" rm -q notes.txt
  git -C "$sb" commit -q --no-verify -m "test: remove leak"
  assert_fails "$sb/scripts/check-leaks.sh" --all
  assert_eq 1 "$RC" "exit code"
  assert_contains "$OUT" "LEAK gitleaks: "
}

test_repo_itself_is_clean() {
  cd "$REPO"
  assert_ok "$CHECK" --all
}

# --- fail closed -------------------------------------------------------------

test_fails_closed_without_gitleaks() {
  local sb shims
  sb=$(mk_git_sandbox)
  shims=$(mktemp -d "$TEST_TMP/shims.XXXXXX")
  stage "$sb" notes.txt "harmless"
  cd "$sb"
  printf '#!/bin/sh\necho "gitleaks: command not found" >&2\nexit 127\n' >"$shims/gitleaks"
  chmod +x "$shims/gitleaks"
  assert_fails env PATH="$shims:$PATH" "$CHECK" --staged
  assert_eq 2 "$RC" "exit code (missing gitleaks)"
  # An old gitleaks without `gitleaks git --pre-commit` is not good enough.
  printf '#!/bin/sh\necho "Usage: gitleaks detect [flags]"\n' >"$shims/gitleaks"
  assert_fails env PATH="$shims:$PATH" "$CHECK" --staged
  assert_eq 2 "$RC" "exit code (old gitleaks)"
  assert_fails env PATH="$shims:$PATH" git commit -q -m "test: no gitleaks"
}

# --- hooks -------------------------------------------------------------------

test_precommit_hook_blocks_commit() {
  local sb before
  sb=$(mk_git_sandbox)
  before=$(git -C "$sb" rev-parse HEAD)
  stage "$sb" notes.txt "token = $(leak_str token)"
  cd "$sb"
  assert_fails git commit -q -m "test: leak"
  assert_contains "$OUT" "LEAK gitleaks: "
  assert_eq "$before" "$(git rev-parse HEAD)" "HEAD unchanged"
}

test_precommit_hook_allows_clean_commit() {
  local sb before
  sb=$(mk_git_sandbox)
  before=$(git -C "$sb" rev-parse HEAD)
  stage "$sb" notes.txt "harmless"
  cd "$sb"
  assert_ok git commit -q -m "test: clean"
  [[ "$(git rev-parse HEAD)" != "$before" ]] || fail "commit was not created"
}

test_prepush_new_branch_scans_unpushed() {
  local sb
  sb=$(mk_git_sandbox)
  cd "$sb"
  assert_ok git push -q origin main
  git switch -q -c feat
  commit_leak "$sb" notes.txt "token = $(leak_str token)"
  commit_leak "$sb" more.txt "harmless"
  assert_fails git push -q origin feat
  assert_contains "$OUT" "LEAK gitleaks: "
  if git -C "$sb/../remote.git" rev-parse -q --verify refs/heads/feat >/dev/null; then
    fail "leaking branch reached the remote"
  fi
}

test_prepush_existing_branch_scans_new_commits() {
  local sb
  sb=$(mk_git_sandbox)
  cd "$sb"
  assert_ok git push -q origin main
  commit_leak "$sb" clean.txt "harmless"
  assert_ok git push -q origin main
  commit_leak "$sb" notes.txt "cd $(leak_str home_path)"
  assert_fails git push -q origin main
  assert_contains "$OUT" "LEAK gitleaks: "
  assert_eq "$(git rev-parse HEAD~1)" "$(git -C "$sb/../remote.git" rev-parse main)" "remote main"
}

test_prepush_skips_deletion() {
  local sb zero
  sb=$(mk_git_sandbox)
  cd "$sb"
  zero=0000000000000000000000000000000000000000
  run_cmd "$CHECK" --pre-push <<<"(delete) $zero refs/heads/gone $(git rev-parse HEAD)"
  assert_eq 0 "$RC" "exit code"
}

run_tests "$@"
