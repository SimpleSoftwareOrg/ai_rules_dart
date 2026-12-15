# Helpers shared by the experiments of this lane. Sourced by run.sh.
# setup-bazel names one output base for every workspace: A and B would share it.
[ ! -f ~/.bazelrc ] || perl -i -ne 'print unless /output_base/' ~/.bazelrc # BSD sed has no plain -i
OUT="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$OUT"
SCR="$RUNNER_TEMP/lab"; mkdir -p "$SCR"
export RC="$SCR/repocache"; mkdir -p "$RC"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }

# mk_dart DIR REPO LOCK...: a workspace with one shared hub per lock; REPO is the checkout whose rules are used.
mk_dart() {
  local d="$1" repo="$2" i=0; shift 2; mkdir -p "$d"
  { echo 'module(name = "lab")'
    echo 'bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")'
    echo "local_path_override(module_name = \"ai_rules_dart\", path = \"$repo/rules_dart\")"
    echo 'dart = use_extension("@rules_dart//dart:extensions.bzl", "dart")'
    echo 'use_repo(dart, "dart_toolchains")'
    echo 'register_toolchains("@dart_toolchains//:all")'
    echo 'pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")'
  } >"$d/MODULE.bazel"
  for l in "$@"; do
    mkdir -p "$d/h$i"; cp "$l" "$d/h$i/pubspec.lock"; echo 'exports_files(["pubspec.lock"])' >"$d/h$i/BUILD.bazel"
    printf 'pub.from_lock(name = "h%d", isolated = True, lock = "//h%d:pubspec.lock")\nuse_repo(pub, "h%d")\n' $i $i $i >>"$d/MODULE.bazel"
    i=$((i + 1))
  done
  common_files "$d"
}
mk_flutter() {
  local d="$1" repo="$2" lock="$3"; mkdir -p "$d"
  cat >"$d/MODULE.bazel" <<EOM
module(name = "lab")
bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_flutter", path = "$repo/rules_flutter")
local_path_override(module_name = "ai_rules_dart", path = "$repo/rules_dart")
flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.pub(name = "h0", lock = "//:pubspec.lock")
use_repo(flutter, "h0", "flutter_toolchains")
register_toolchains("@flutter_toolchains//:all")
EOM
  cp "$lock" "$d/pubspec.lock"; common_files "$d"
}
common_files() {
  local d="$1"
  echo 'exports_files(glob(["pubspec.*"]))' >"$d/BUILD.bazel"
  echo 9.3.0 >"$d/.bazelversion"
  cat >"$d/.bazelrc" <<EOM
startup --output_base=$d.ob
common --repository_cache=$RC
common --repo_contents_cache=
common --java_runtime_version=remotejdk_25
common --tool_java_language_version=25
common --tool_java_runtime_version=remotejdk_25
common --noshow_progress
EOM
}
ob() { (cd "$1" && bazel info output_base 2>/dev/null); }

# apart DIR DIR: stops the run when the two sides of an A/B would share a Bazel server
apart() {
  local x y; x=$(ob "$1"); y=$(ob "$2"); say "output bases: $x | $y"
  [ -n "$x" ] && [ -n "$y" ] && [ "$x" != "$y" ] || { say "the sides share an output base"; exit 1; }
}

# --- lab rules: nothing is cut off, every variant runs once untimed first, one broken variant does not stop the others ---
FAILED="$OUT/failed.txt"; rm -f "$FAILED"
bad() { echo "$*" >>"$FAILED"; say "FAILED: $*"; }
# At the end: red when anything failed, however the script got here.
trap 'rc=$?; [ $rc = 0 ] || echo "run.sh stopped with $rc at line ${BASH_LINENO[0]}"; if [ -s "$FAILED" ]; then echo "failed:"; cat "$FAILED"; [ $rc != 0 ] || rc=1; fi; exit $rc' EXIT
# full NAME CMD...: whole output in optlab-out/NAME.log; the last 100 lines here when it fails, 6 when it does not. Returns CMD's status.
full() {
  local n="$1" rc=0; shift
  "$@" >"$OUT/$n.log" 2>&1 || rc=$?
  if [ $rc = 0 ]; then tail -6 "$OUT/$n.log"; else echo "--- $n: exit $rc, the last 100 lines:"; tail -100 "$OUT/$n.log"; fi
  return $rc
}
# step NAME CMD...: like full, but a failure is written down and the script goes on.
step() { full "$@" || bad "$1"; }
# ab ARGS...: ab.py's arguments. Both variants run once untimed; if one fails, the comparison is skipped.
ab() {
  local a="" b="" pa=true pb=true name="" i=1 v k; local -a x=("$@")
  while [ $i -le $# ]; do v="${!i}"; k=$((i + 1))
    case "$v" in --a) a="${!k}" ;; --b) b="${!k}" ;; --prep-a) pa="${!k}" ;; --prep-b) pb="${!k}" ;; --name) name="${!k}" ;; esac; i=$((i + 1)); done
  local s; s=$(printf '%s' "$name" | tr -cs 'A-Za-z0-9' '_')
  full "dry_${s}_a" bash -c "set -e; $pa; $a" || { bad "$name: variant A does not run"; return 0; }
  full "dry_${s}_b" bash -c "set -e; $pb; $b" || { bad "$name: variant B does not run"; return 0; }
  python3 "$AB" "${x[@]}" || bad "$name: the comparison stopped"
}
# tests_ab NAME MODULE PATTERN REGEX: the matching tests in both checkouts. Red when B has an error that A has not, or runs no test.
tests_ab() {
  local n="$1" v R t rc
  for v in a b; do [ $v = a ] && R="$BASE" || R="$HEAD"
    t=$(cd "$R/$2" && bazel query --lockfile_mode=off "filter('$4', attr(tags, '^((?!manual).)*\$', tests($3)))" 2>"$OUT/$n-$v.query.log") || true
    [ -n "$t" ] || { bad "$n, $v: no test matches"; tail -100 "$OUT/$n-$v.query.log"; continue; }
    rc=0; (cd "$R/$2" && full "$n-$v" bazel test --lockfile_mode=off --keep_going $t) || rc=$?
    say "$n, $v: exit $rc, $(grep -E '^Executed' "$OUT/$n-$v.log" | tail -1)"
    { grep -E '^ERROR|FAILED|^FAIL|TIMEOUT' "$OUT/$n-$v.log" || true; } | sed "s#$R##g" | sort -u >"$OUT/$n-$v.errors"
    [ -s "$OUT/$n-$v.errors" ] || [ $rc = 0 ] || echo "exit $rc without an error line" >"$OUT/$n-$v.errors"
    (cd "$R/$2" && bazel shutdown) || true
  done
  [ -f "$OUT/$n-a.errors" ] && [ -f "$OUT/$n-b.errors" ] || return 0
  if [ -n "$(comm -13 "$OUT/$n-a.errors" "$OUT/$n-b.errors")" ]; then bad "$n: B has errors that A has not"; comm -13 "$OUT/$n-a.errors" "$OUT/$n-b.errors" | head -20
  elif [ -s "$OUT/$n-b.errors" ]; then say "$n: both sides have the same errors:"; head -5 "$OUT/$n-b.errors" | cut -c1-300 | tee -a "$GITHUB_STEP_SUMMARY"; fi
}
# same A B WHAT: says that two files or trees are identical; anything else makes the run red.
same() { if diff -r "$1" "$2" >"$OUT/same.diff" 2>&1; then say "$3: identical"; else bad "$3: A and B differ"; head -20 "$OUT/same.diff" | cut -c1-300; fi; }
# format_head SDK: formats the Dart files this branch changes, before anything is built from them. The patch is printed and kept, to be committed as it is.
# The same formatter and language version must leave main's copy of each file alone, or the settings are wrong.
format_head() {
  local lv f; lv=$(cut -d. -f1,2 "$1/version"); say "formatter: Dart $(cat "$1/version"), language version $lv"
  for f in $(git -C "$HEAD" diff --name-only --diff-filter=M "$(git -C "$BASE" rev-parse HEAD)" HEAD -- 'rules_*.dart'); do
    "$1/bin/dart" format --output=none --set-exit-if-changed --language-version="$lv" "$BASE/$f" || { bad "the formatter changes main's $f"; return 0; }
    "$1/bin/dart" format --language-version="$lv" "$HEAD/$f"
  done
  git -C "$HEAD" diff -- 'rules_*.dart' | tee "$OUT/format.patch"; say "format.patch: $(wc -l <"$OUT/format.patch") lines"
  [ -z "${FORMATTED:-}" ] || [ ! -s "$OUT/format.patch" ] || bad "the committed files are not formatted"
}
