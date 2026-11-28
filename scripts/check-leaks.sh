#!/usr/bin/env bash
# The one leak checker shared by the git hooks, dots-save and CI.
#
# Usage:
#   check-leaks.sh --staged                    staged changes of the repo in the cwd
#   check-leaks.sh --pre-push                  refs from a pre-push hook's stdin
#   check-leaks.sh --range <rev-list-args...>  commits of the repo in the cwd
#   check-leaks.sh --all                       full history of the repo this script lives in
#
# Checks: gitleaks, denylist-name, kdl-output, outputs-placeholder, dms-template,
# local-literal.
# Exit: 0 clean, 1 leak (one "LEAK <check-id>: <path-or-rev>: <detail>" line on
# stdout per finding), 2 environment or usage error. Findings never echo the
# matched text.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
CONFIG="$ROOT/.gitleaks.toml"
DENYLIST="${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles/leak-denylist"
GITLEAKS_LEAK_RC=99
KDL_OUTPUT_RE='^[[:space:]]*((open-on-|map-to-)?output)[[:space:]]+"'
KDL_OUTPUT_MSG="monitor output name (keep monitors in the machine's own outputs.kdl)"
# Repo side of the DMS settings, relative to the chezmoi source root.
DMS_JSON=.dms-settings.json
DMS_FILTER="$ROOT/scripts/dms-settings-filter"

# Target-name denylist: the always-deny block of home/.chezmoiignore ...
DENY_PREFIXES=(
  .zshrc.local .local/share/zoxide .local/share/atuin .config/atuin .ssh .gnupg
  .git-credentials .config/dms/monitors.json .config/dms/clsettings.json
  .config/dms/session.json .local/state/DankMaterialShell .config_backup
  .config/dotfiles
)
# ... plus name patterns matched (case-insensitively) on every path component.
DENY_COMPONENT_GLOBS=('*history*' 'id_*' '*.key' '*.pem' '*.env')

FOUND=0
TMP=""
SRC_PREFIX="home"
USE_CHEZMOI=0
CHEZMOI_NOTICE=0
HAVE_LITERALS=0

die() {
  printf 'check-leaks: error: %s\n' "$*" >&2
  exit 2
}
note() { printf 'check-leaks: %s\n' "$*" >&2; }
leak() {
  FOUND=$((FOUND + 1))
  printf 'LEAK %s: %s: %s\n' "$1" "$2" "$3"
}
usage() {
  printf 'usage: %s --staged | --pre-push | --range <rev-list-args...> | --all\n' "${0##*/}" >&2
  exit 2
}

# git with output that does not depend on the user's config.
g() {
  git -c core.quotePath=false -c diff.noprefix=false -c diff.mnemonicPrefix=false \
    -c color.ui=never -c log.showSignature=false "$@"
}

# The patch options every diff below uses: no context, text, a/ b/ prefixes.
PATCH_OPTS=(-U0 --text --no-color --no-ext-diff --no-textconv --no-renames
  --src-prefix=a/ --dst-prefix=b/)

require_tools() {
  command -v git >/dev/null || die "git is required"
  command -v jq >/dev/null || die "jq is required"
  local help
  help=$(gitleaks git --help 2>&1) || true
  grep -q -- --pre-commit <<<"$help" ||
    die "gitleaks with 'gitleaks git --pre-commit' (8.19+) is required; refusing to run without it"
  [[ -f "$CONFIG" ]] || die "missing gitleaks config: $CONFIG"
}

# --- setup -------------------------------------------------------------------

setup_repo() {
  TOP=$(git rev-parse --show-toplevel 2>/dev/null) || die "not inside a git work tree"
  cd -- "$TOP" || die "cannot enter $TOP"
  if [[ -f .chezmoiroot ]]; then
    SRC_PREFIX=$(tr -d '[:space:]' <.chezmoiroot)
    [[ -n "$SRC_PREFIX" ]] || SRC_PREFIX="home"
    command -v chezmoi >/dev/null && USE_CHEZMOI=1
  fi
}

# Literal denylist: the local file (never committed) plus the serials of the
# monitors niri reports right now. Blank and '#' lines are dropped, because an
# empty pattern would match every line.
load_literals() {
  local pats="$TMP/literals"
  : >"$pats"
  if [[ -e "$DENYLIST" ]]; then
    [[ -f "$DENYLIST" && -r "$DENYLIST" ]] || die "local denylist exists but is not a readable file"
    local mode
    mode=$(stat -c %a -- "$DENYLIST" 2>/dev/null || echo 600)
    [[ "$mode" == 600 ]] || note "warning: local denylist should be mode 600 (is $mode)"
    sed -e 's/\r$//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -- "$DENYLIST" |
      grep -v -e '^$' -e '^#' >>"$pats"
  fi
  if [[ -n "${NIRI_SOCKET:-}" ]] && command -v niri >/dev/null; then
    timeout 5 niri msg --json outputs 2>/dev/null |
      jq -r '.[] | .serial // empty' 2>/dev/null |
      awk 'length($0) >= 4' >>"$pats"
  fi
  if [[ -s "$pats" ]]; then
    HAVE_LITERALS=1
  else
    # shellcheck disable=SC2016 # print the variable names, not the owner's path
    note 'notice: local-literal skipped (no local denylist at ${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles/leak-denylist)'
  fi
}

# --- path names --------------------------------------------------------------

# Strip chezmoi source attributes from one path component.
# $1 = component, $2 = 1 for the last component (file suffixes apply).
strip_attrs() {
  local c="$1" last="$2" encrypted=0 changed p
  if [[ "$c" == literal_* ]]; then
    c=${c#literal_}
  else
    changed=1
    while [[ $changed -eq 1 ]]; do
      changed=0
      for p in remove_ external_ exact_ create_ modify_ run_ once_ onchange_ before_ \
        after_ symlink_ encrypted_ private_ readonly_ empty_ executable_; do
        if [[ "$c" == "$p"* && "$c" != "$p" ]]; then
          [[ "$p" == encrypted_ ]] && encrypted=1
          c=${c#"$p"}
          changed=1
        fi
      done
    done
    [[ "$c" == dot_?* ]] && c=".${c#dot_}"
  fi
  if [[ "$last" -eq 1 ]]; then
    if [[ "$c" == *?.literal ]]; then
      c=${c%.literal}
    else
      [[ "$c" == *?.tmpl ]] && c=${c%.tmpl}
      if [[ $encrypted -eq 1 ]]; then
        [[ "$c" == *?.age ]] && c=${c%.age}
        [[ "$c" == *?.asc ]] && c=${c%.asc}
      fi
    fi
  fi
  printf '%s' "$c"
}

# Target name of a repo path: chezmoi attributes stripped for paths under the
# source root, other repo paths unchanged.
fallback_target() {
  local path="$1" rest out="" comp
  local -a comps
  [[ "$path" == "$SRC_PREFIX"/* ]] || {
    printf '%s' "$path"
    return
  }
  rest=${path#"$SRC_PREFIX"/}
  IFS=/ read -r -a comps <<<"$rest"
  local i n=${#comps[@]}
  for ((i = 0; i < n; i++)); do
    comp=$(strip_attrs "${comps[i]}" $((i == n - 1 ? 1 : 0)))
    out+="${out:+/}$comp"
  done
  printf '%s' "$out"
}

# Target name according to chezmoi itself (staged, existing paths only).
chezmoi_target() {
  local t dest="$TMP/dest"
  t=$(chezmoi --no-tty --config "$TMP/chezmoi.toml" --persistent-state "$TMP/chezmoistate.boltdb" \
    --source "$TOP" --destination "$dest" target-path "$TOP/$1" 2>/dev/null) || {
    if [[ $CHEZMOI_NOTICE -eq 0 ]]; then
      note "notice: chezmoi target-path failed; using attribute stripping for such paths"
      CHEZMOI_NOTICE=1
    fi
    return 1
  }
  [[ "$t" == "$dest"/* ]] || return 1
  printf '%s' "${t#"$dest"/}"
}

# Prints the denylist pattern a target name hits, if any.
deny_match() {
  local name="$1" p comp rc=1
  local -a comps
  for p in "${DENY_PREFIXES[@]}"; do
    if [[ "$name" == "$p" || "$name" == "$p"/* ]]; then
      printf '%s' "$p"
      return 0
    fi
  done
  [[ "$name" == .zsh_history* ]] && {
    printf '.zsh_history*'
    return 0
  }
  IFS=/ read -r -a comps <<<"$name"
  shopt -s nocasematch
  for comp in "${comps[@]}"; do
    for p in "${DENY_COMPONENT_GLOBS[@]}"; do
      # shellcheck disable=SC2053 # $p is a glob on purpose
      if [[ "$comp" == $p ]]; then
        printf '%s' "$p"
        rc=0
        break 2
      fi
    done
  done
  shopt -u nocasematch
  return "$rc"
}

# check_name <where> <repo path> [extra target names...]
check_name() {
  local where="$1" path="$2" name hit
  shift 2
  for name in "$(fallback_target "$path")" "$@"; do
    [[ -n "$name" ]] || continue
    if hit=$(deny_match "$name"); then
      leak denylist-name "$where" "target '$name' matches denylist pattern '$hit'"
      return
    fi
  done
}

is_kdl() { [[ "${1##*/}" == *.kdl || "${1##*/}" == *.kdl.* ]]; }
is_outputs_placeholder() {
  local t
  t=$(fallback_target "$1")
  [[ "${t##*/}" == outputs.kdl ]]
}

# First line number that is neither blank nor a // or /* */ comment.
first_non_comment_line() {
  awk '
    function only_comment_left(s) { return s ~ /^[[:space:]]*(\/\/.*)?$/ }
    inblock {
      i = index($0, "*/")
      if (i == 0) next
      inblock = 0
      if (only_comment_left(substr($0, i + 2))) next
      print NR; exit
    }
    /^[[:space:]]*$/ { next }
    /^[[:space:]]*\/\// { next }
    /^[[:space:]]*\/\*/ {
      s = $0; sub(/^[[:space:]]*\/\*/, "", s)
      i = index(s, "*/")
      if (i == 0) { inblock = 1; next }
      if (only_comment_left(substr(s, i + 2))) next
      print NR; exit
    }
    { print NR; exit }'
}

# check_dms_template <where> <git object, e.g. :path or rev:path>: the repo's
# DMS settings must be a non-empty object, hold no template braces and equal
# scripts/dms-settings-filter applied to itself.
check_dms_template() {
  local where="$1" obj="$2" f="$TMP/dms.json" filtered="$TMP/dms.filtered" rc
  [[ -x "$DMS_FILTER" ]] || die "missing $DMS_FILTER"
  g cat-file blob "$obj" >"$f" 2>/dev/null || die "cannot read $obj"
  "$DMS_FILTER" "$f" >"$filtered" 2>/dev/null
  rc=$?
  case $rc in
    0) ;;
    1)
      leak dms-template "$where" "must be a non-empty JSON object"
      return
      ;;
    *) die "dms-settings-filter failed (exit $rc)" ;;
  esac
  grep -q -F '{{' -- "$f" &&
    leak dms-template "$where" "must not contain '{{' (it is included into a template)"
  cmp -s -- "$f" "$filtered" ||
    leak dms-template "$where" "differs from scripts/dms-settings-filter output (machine keys, /home/ strings or unsorted)"
}

# --- content of patches ------------------------------------------------------

# Read a patch on stdin; write "<path>\t<new line no>" to $1 and the added
# line's text to $2, one line each, in the same order.
split_added_lines() {
  awk -v loc="$1" -v txt="$2" '
    /^diff --git / { inhunk = 0; file = ""; next }
    !inhunk && /^\+\+\+ / {
      f = substr($0, 5); sub(/\t$/, "", f)
      if (f ~ /^".*"$/) f = substr(f, 2, length(f) - 2)
      if (f == "/dev/null") file = ""; else { sub(/^b\//, "", f); file = f }
      next
    }
    /^@@ / {
      inhunk = 1
      split($0, a, " "); n = a[3]; sub(/^\+/, "", n); split(n, b, ",")
      ln = b[1] + 0
      next
    }
    inhunk && /^\+/ { print file "\t" ln > loc; print substr($0, 2) > txt; ln++; next }
    inhunk && /^ / { ln++; next }
  '
}

# check_added <where-prefix> <patch file> <kdl 0|1>: local-literal and,
# when asked, kdl-output on the added lines of a patch.
check_added() {
  local pfx="$1" patch="$2" kdl="$3" loc="$TMP/loc" txt="$TMP/txt" file ln
  : >"$loc"
  : >"$txt"
  split_added_lines "$loc" "$txt" <"$patch"
  [[ -s "$loc" ]] || return 0
  if [[ "$kdl" -eq 1 ]]; then
    while IFS=$'\t' read -r file ln; do
      leak kdl-output "$pfx$file:$ln" "$KDL_OUTPUT_MSG"
    done < <(awk -F'\t' -v re="$KDL_OUTPUT_RE" '
        NR == FNR { f[FNR] = $1; l[FNR] = $2; next }
        f[FNR] ~ /\.kdl(\.[^\/]*)?$/ && $0 ~ re { print f[FNR] "\t" l[FNR] }' "$loc" "$txt")
  fi
  if [[ $HAVE_LITERALS -eq 1 ]]; then
    while IFS=$'\t' read -r file ln; do
      leak local-literal "$pfx$file:$ln" "added line matches a local denylist literal"
    done < <(awk 'NR == FNR { hit[$1]; next } FNR in hit' \
      <(grep -a -n -F -i -f "$TMP/literals" -- "$txt" | cut -d: -f1) "$loc")
  fi
}

literal_in_names() {
  local where="$1" names="$2" path
  [[ $HAVE_LITERALS -eq 1 && -s "$names" ]] || return 0
  while IFS= read -r path; do
    leak local-literal "$where$path" "path name matches a local denylist literal"
  done < <(tr '\0' '\n' <"$names" | grep -a -F -i -f "$TMP/literals")
}

# --- gitleaks ----------------------------------------------------------------

# run_gitleaks <where-kind: staged|range> [log-opts]
run_gitleaks() {
  local kind="$1" logopts="${2:-}" rc report="$TMP/gitleaks.json" err="$TMP/gitleaks.err"
  local -a args=(git --redact --no-banner --no-color --config "$CONFIG"
    --gitleaks-ignore-path "$ROOT" --exit-code "$GITLEAKS_LEAK_RC"
    --report-format json --report-path "$report")
  if [[ "$kind" == staged ]]; then
    args+=(--pre-commit --staged)
  else
    args+=(--log-opts="$logopts")
  fi
  rm -f -- "$report"
  gitleaks "${args[@]}" "$TOP" >/dev/null 2>"$err"
  rc=$?
  if [[ $rc -ne 0 && $rc -ne $GITLEAKS_LEAK_RC ]] || grep -q ' ERR ' "$err"; then
    sed 's/^/gitleaks: /' "$err" >&2
    die "gitleaks failed (exit $rc)"
  fi
  [[ $rc -eq $GITLEAKS_LEAK_RC ]] || return 0
  local where detail findings="$TMP/gitleaks.tsv"
  if ! jq -r '.[] | [
      ((if (.Commit // "") != "" then (.Commit[0:7] + ":") else "" end) + .File + ":" + (.StartLine | tostring)),
      .RuleID
    ] | @tsv' "$report" >"$findings" 2>/dev/null || [[ ! -s "$findings" ]]; then
    die "gitleaks reported leaks but its report is unreadable"
  fi
  while IFS=$'\t' read -r where detail; do
    leak gitleaks "$where" "$detail"
  done <"$findings"
}

# --- modes -------------------------------------------------------------------

scan_staged() {
  local names="$TMP/staged-names" path extra t first
  run_gitleaks staged
  g diff --cached --name-only -z --no-renames --diff-filter=d >"$names" ||
    die "git diff --cached failed"
  while IFS= read -r -d '' path; do
    extra=()
    if [[ $USE_CHEZMOI -eq 1 && "$path" == "$SRC_PREFIX"/* ]] && [[ -e "$path" || -L "$path" ]]; then
      t=$(chezmoi_target "$path") && extra=("$t")
    fi
    check_name "$path" "$path" "${extra[@]}"
    if is_kdl "$path"; then
      while IFS= read -r t; do
        leak kdl-output "$path:$t" "$KDL_OUTPUT_MSG"
      done < <(g cat-file blob ":$path" 2>/dev/null | grep -a -n -E -- "$KDL_OUTPUT_RE" | cut -d: -f1)
    fi
    if is_outputs_placeholder "$path"; then
      first=$(g cat-file blob ":$path" 2>/dev/null | first_non_comment_line)
      [[ -z "$first" ]] ||
        leak outputs-placeholder "$path:$first" "outputs placeholder must hold only comments"
    fi
    [[ "$path" == "$SRC_PREFIX/$DMS_JSON" ]] && check_dms_template "$path" ":$path"
  done <"$names"
  literal_in_names "" "$names"
  if [[ $HAVE_LITERALS -eq 1 ]]; then
    g diff --cached "${PATCH_OPTS[@]}" >"$TMP/staged.patch" || die "git diff --cached failed"
    # kdl-output already ran on the whole staged files above.
    check_added "" "$TMP/staged.patch" 0
  fi
}

# scan_range <rev-list-args...>
scan_range() {
  local -a commits
  local c short path first names="$TMP/names" patch="$TMP/commit.patch"
  g rev-list "$@" >"$TMP/commits" 2>/dev/null || die "invalid revision range: $*"
  mapfile -t commits <"$TMP/commits"
  [[ ${#commits[@]} -gt 0 ]] || return 0
  run_gitleaks range "$*"
  for c in "${commits[@]}"; do
    short=$(g rev-parse --short "$c")
    if [[ $HAVE_LITERALS -eq 1 ]]; then
      g log -1 --format=%B "$c" | grep -a -q -F -i -f "$TMP/literals" &&
        leak local-literal "$short" "commit message matches a local denylist literal"
      g log -1 --format='%an%n%ae%n%cn%n%ce' "$c" | grep -a -q -F -i -f "$TMP/literals" &&
        leak local-literal "$short" "author or committer identity matches a local denylist literal"
    fi
    g show --format= --name-only -z --no-renames --diff-filter=d \
      --diff-merges=first-parent "$c" >"$names" || die "git show $short failed"
    while IFS= read -r -d '' path; do
      check_name "$short:$path" "$path"
      if is_outputs_placeholder "$path"; then
        first=$(g cat-file blob "$c:$path" 2>/dev/null | first_non_comment_line)
        [[ -z "$first" ]] ||
          leak outputs-placeholder "$short:$path:$first" "outputs placeholder must hold only comments"
      fi
      [[ "$path" == "$SRC_PREFIX/$DMS_JSON" ]] && check_dms_template "$short:$path" "$c:$path"
    done <"$names"
    literal_in_names "$short:" "$names"
    g show --format= "${PATCH_OPTS[@]}" --diff-merges=first-parent "$c" >"$patch" ||
      die "git show $short failed"
    check_added "$short:" "$patch" 1
  done
}

# Pre-push stdin: "<local ref> <local sha> <remote ref> <remote sha>" per ref.
scan_pre_push() {
  local line lsha rsha zero='^0+$'
  local -a lines
  mapfile -t lines # read all of stdin before running any git command
  for line in "${lines[@]}"; do
    read -r _ lsha _ rsha <<<"$line"
    [[ -n "${lsha:-}" ]] || continue
    [[ "$lsha" =~ $zero ]] && continue # deletion
    if [[ "${rsha:-0}" =~ $zero ]] || ! g cat-file -e "$rsha^{commit}" 2>/dev/null; then
      scan_range "$lsha" --not --remotes
    else
      scan_range "$rsha..$lsha"
    fi
  done
}

main() {
  [[ $# -ge 1 ]] || usage
  local mode="$1"
  shift
  case "$mode" in
    --staged | --pre-push | --all) [[ $# -eq 0 ]] || usage ;;
    --range) [[ $# -ge 1 ]] || usage ;;
    *) usage ;;
  esac
  require_tools
  TMP=$(mktemp -d "${TMPDIR:-/tmp}/check-leaks.XXXXXX") || die "mktemp failed"
  trap 'rm -rf -- "$TMP"' EXIT
  if [[ "$mode" == --all ]]; then
    # The repo this script lives in, whatever the cwd or hook environment says.
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
    cd -- "$ROOT" || die "cannot enter $ROOT"
  fi
  setup_repo
  load_literals
  case "$mode" in
    --staged) scan_staged ;;
    --pre-push) scan_pre_push ;;
    --range) scan_range "$@" ;;
    --all) scan_range --all ;;
  esac
  if [[ $FOUND -gt 0 ]]; then
    note "$FOUND finding(s); fix them before committing or pushing"
    exit 1
  fi
  exit 0
}

main "$@"
