#!/usr/bin/env bash
# Tests for the chezmoi source root: component selection and the ignore rules.
# shellcheck source=tests/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=scripts/components.sh
source "$REPO/scripts/components.sh"

# plant <repo-copy> <source path under home/>...: create empty source files.
plant() {
  local root=$1 f
  shift
  for f in "$@"; do
    mkdir -p "$(dirname -- "$root/home/$f")"
    : >"$root/home/$f"
  done
}

# Always-denied targets, written as source paths, and their target names.
DENY_SOURCES=(
  dot_zsh_history dot_zsh_history.bak dot_zshrc.local
  dot_local/share/zoxide/db.zo dot_local/share/atuin/history.db
  dot_config/atuin/config.toml private_dot_ssh/config private_dot_gnupg/pubring.kbx
  dot_git-credentials dot_config/foo/token.env
  dot_config/dms/monitors.json dot_config/dms/clsettings.json dot_config/dms/session.json
  dot_config/dms/plugins/x/plugin.json dot_config/dms/zen.css
  dot_local/state/DankMaterialShell/state.json
  dot_config_backup/x dot_config/dotfiles/leak-denylist
  dot_config/private_fcitx5/private_conf/private_cached_layouts
)

test_all_components_match_snapshot() {
  [[ -f "$REPO/tests/managed-all.txt" ]] || fail "tests/managed-all.txt missing"
  cz_throwaway "$HOME" niri-dms,terminal,input-vi,fonts
  assert_eq "$(cat "$REPO/tests/managed-all.txt")" "$(cz managed -i files)" "managed files"
}

test_terminal_only_has_no_niri() {
  local c
  c=$(mk_repo_copy)
  plant "$c" dot_zshrc dot_config/ghostty/config dot_config/starship/starship.toml \
    dot_config/niri/config.kdl dot_config/niri/dms/binds.kdl \
    dot_config/dms/settings.json dot_config/environment.d/90-dms.conf \
    dot_config/environment.d/ime.conf dot_config/private_fcitx5/private_profile
  cz_throwaway "$HOME" terminal "$c"
  local managed ignored
  managed=$(cz managed -i files)
  assert_contains "$managed" ".zshrc"
  assert_contains "$managed" ".config/ghostty/config"
  assert_contains "$managed" ".config/starship/starship.toml"
  assert_not_contains "$managed" ".config/niri"
  assert_not_contains "$managed" ".config/dms"
  assert_not_contains "$managed" ".config/fcitx5"
  assert_not_contains "$managed" ".config/environment.d"
  ignored=$(cz ignored)
  assert_contains "$ignored" ".config/niri"
  assert_contains "$ignored" ".config/fcitx5"
}

test_rerun_with_data_false_changes_selection() {
  cz_throwaway "$HOME" terminal
  assert_eq '["terminal"]' "$(cz data --format json | jq -c .components)" "first selection"
  # Without --data=false the stored answer is kept (promptMultichoiceOnce).
  cz_init niri-dms
  assert_eq '["terminal"]' "$(cz data --format json | jq -c .components)" "kept selection"
  cz_init niri-dms,fonts --data=false
  assert_eq '["niri-dms","fonts"]' "$(cz data --format json | jq -c .components)" "new selection"
}

test_always_denied_never_managed() {
  local c f managed
  c=$(mk_repo_copy)
  plant "$c" "${DENY_SOURCES[@]}" dot_config/ok/file
  cz_throwaway "$HOME" niri-dms,terminal,input-vi,fonts "$c"
  managed=$(cz managed -i files)
  assert_contains "$managed" ".config/ok/file"
  for f in zsh_history zshrc.local zoxide atuin .ssh .gnupg .git-credentials token.env \
    monitors.json clsettings.json session.json dms/plugins/ zen.css DankMaterialShell \
    .config_backup leak-denylist cached_layouts; do
    assert_not_contains "$managed" "$f"
  done
}

test_workingtree_is_repo_root() {
  cz_throwaway "$HOME" terminal
  assert_eq "$REPO" "$(cz data --format json | jq -r .chezmoi.workingTree)" "workingTree"
  assert_eq "$REPO/home" "$(cz source-path)" "source-path"
  assert_contains "$(cat "$CZ_CFG/chezmoi.toml")" "sourceDir = \"$REPO\""
  assert_eq '"display|screen|monitor|output|wallpaper|path$"' \
    "$(cz data --format json | jq -c .machineKeyRegex)" "machineKeyRegex"
}

# Ignore patterns rendered with the given components selected.
render_ignore() {
  cz_init "$1" --data=false
  cz execute-template <"$REPO/home/.chezmoiignore"
}

test_components_sh_matches_ignore() {
  local comp t all others expected actual
  cz_throwaway "$HOME" "$(IFS=,; echo "${COMPONENTS[*]}")"
  all=$(render_ignore "$(IFS=,; echo "${COMPONENTS[*]}")")
  # Deselecting one component ignores exactly its prefixes.
  for comp in "${COMPONENTS[@]}"; do
    others=$(printf '%s\n' "${COMPONENTS[@]}" | grep -vx "$comp" | paste -sd,)
    actual=$(render_ignore "$others")
    while IFS= read -r t; do
      [[ -n "$t" ]] || continue
      grep -qxF "$t" <<<"$actual" || fail "$comp: '$t' not ignored when deselected"
      ! grep -qxF "$t" <<<"$all" || fail "$comp: '$t' ignored when selected"
    done < <(component_targets "$comp")
  done
  # Nothing selected: the toggled lines are exactly the union of all prefixes.
  # (Pattern lines ending in /** are the recursive twins of a prefix.)
  expected=$(for comp in "${COMPONENTS[@]}"; do component_targets "$comp"; done | sort -u)
  actual=$(comm -13 <(sort -u <<<"$all") <(render_ignore fonts | sort -u) | grep -v '/\*\*$' | grep -v '^$' || true)
  actual=$(grep -vx 'fonts' <<<"$actual" || true)
  assert_eq "$(grep -v '^$' <<<"$expected")" "$actual" "toggled prefixes"
}

# Targets of the create_ files: written by the user's own tools, never by apply
# once they exist.
CREATE_TARGETS=(
  .config/niri/dms/alttab.kdl .config/niri/dms/binds-next.kdl .config/niri/dms/colors.kdl
  .config/niri/dms/cursor.kdl .config/niri/dms/input.kdl .config/niri/dms/layout.kdl
  .config/niri/dms/wpblur.kdl .config/niri/dms/outputs.kdl .config/ghostty/themes/dankcolors
)

# Apply every component into the given home (throwaway config, forced).
apply_all() {
  cz_throwaway "$1" niri-dms,terminal,input-vi,fonts
  cz apply --force
}

test_niri_config_validates() {
  local real_niri
  # The test shim always fails; look for the real binary past it.
  real_niri=$(PATH="${PATH#"$TEST_TMP/shims:"}" command -v niri || true)
  if [[ -z "$real_niri" ]]; then
    printf '    (niri not installed: skipped)\n'
    return 0
  fi
  apply_all "$HOME"
  assert_ok "$real_niri" validate -c "$HOME/.config/niri/config.kdl"
}

test_create_files_not_overwritten() {
  local f
  # Fresh home: every create_ target is produced by apply.
  apply_all "$HOME"
  for f in "${CREATE_TARGETS[@]}"; do
    [[ -f "$HOME/$f" ]] || fail "create_ target not produced on fresh apply: $f"
  done
  # Existing home: apply keeps the file as it is.
  local h
  h=$(mk_home)
  for f in "${CREATE_TARGETS[@]}"; do
    mkdir -p "$(dirname -- "$h/$f")"
    printf 'sentinel\n' >"$h/$f"
  done
  apply_all "$h"
  for f in "${CREATE_TARGETS[@]}"; do
    assert_eq "sentinel" "$(cat "$h/$f")" "kept $f"
  done
}

test_outputs_placeholder_comment_only() {
  local out
  apply_all "$HOME"
  out="$HOME/.config/niri/dms/outputs.kdl"
  [[ -f "$out" ]] || fail "outputs.kdl not produced"
  assert_eq "// Your monitors. Never tracked; see docs/manual-steps.md." \
    "$(cat "$out")" "outputs placeholder"
}

test_fcitx5_modes() {
  local d f
  apply_all "$HOME"
  for d in .config/fcitx5 .config/fcitx5/conf; do
    assert_eq "700" "$(stat -c %a "$HOME/$d")" "dir mode $d"
  done
  for f in .config/fcitx5/config .config/fcitx5/profile .config/fcitx5/conf/bamboo.conf; do
    assert_eq "600" "$(stat -c %a "$HOME/$f")" "file mode $f"
  done
}

ZSHRC="$REPO/home/dot_zshrc"

test_zshrc_parses() {
  [[ -f "$ZSHRC" ]] || fail "home/dot_zshrc missing"
  assert_ok zsh -n "$ZSHRC"
}

test_zshrc_has_no_home_path() {
  [[ -f "$ZSHRC" ]] || fail "home/dot_zshrc missing"
  ! grep -nE '/home/([A-Za-z0-9._-]+)/' "$ZSHRC" || fail "absolute home path in zshrc"
  ! grep -nF -- "$(id -un)" "$ZSHRC" || fail "username in zshrc"
}

test_zshrc_sources_local_last() {
  local last
  [[ -f "$ZSHRC" ]] || fail "home/dot_zshrc missing"
  last=$(grep -vE '^[[:space:]]*(#|$)' "$ZSHRC" | tail -n 1)
  assert_eq '[ -f ~/.zshrc.local ] && source ~/.zshrc.local' "$last" "last statement"
}

test_zshrc_interactive_starts() {
  local ok
  [[ -f "$ZSHRC" ]] || fail "home/dot_zshrc missing"
  if ! timeout 20 git ls-remote https://github.com/zdharma-continuum/zinit.git HEAD >/dev/null 2>&1; then
    printf '    (offline: skipped)\n'
    return 0
  fi
  cp "$ZSHRC" "$HOME/.zshrc"
  # The first run clones zinit and its plugins; retry once on a network hiccup.
  # 'exit 0': a bare exit would return the status of the zshrc's last command
  # (false while ~/.zshrc.local does not exist).
  for _ in 1 2; do
    ok=0
    timeout 300 zsh -i -c 'exit 0' >/dev/null 2>&1 </dev/null || ok=1
    [[ $ok -eq 0 ]] || continue
    timeout 120 zsh -i -c 'exit 0' >/dev/null 2>&1 </dev/null || ok=1
    [[ $ok -eq 0 ]] && break
  done
  [[ $ok -eq 0 ]] || fail "zsh -i -c exit failed twice"
}

test_terminal_component_manages_zshrc() {
  local managed
  cz_throwaway "$HOME" terminal
  managed=$(cz managed -i files)
  assert_contains "$managed" ".zshrc"
  assert_not_contains "$managed" ".zshrc.local"
}

run_tests "$@"
