#!/usr/bin/env bash
# Every dart_test, dart_binary and flutter_test names the hook runner, a Dart program built from some twenty pub packages. Here it comes with the code assets instead.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
T="$HEAD/.optlab/life.py"; LK="$SCR/locks"; mkdir -p "$LK"; echo drift >"$SCR/left-out" # drift needs sqlite3, which has a build hook

ws() { # DIR RULES LOCK REPOCACHE: an app with one shared hub over the lock, as a user writes it. Bazel's own defaults for the caches.
  local d="$1" rules="$2" lock="$3" rc="$4"; mkdir -p "$d/lib" "$rc"
  cat >"$d/MODULE.bazel" <<EOM
module(name = "lab")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_dart", path = "$rules")
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.from_lock(name = "h0", lock = "//:pubspec.lock")
use_repo(pub, "h0")
EOM
  cp "$lock" "$d/pubspec.lock"; echo 9.3.0 >"$d/.bazelversion"
  printf 'startup --output_base=%s.ob\ncommon --repository_cache=%s\ncommon --noshow_progress\n' "$d" "$rc" >"$d/.bazelrc"
  echo "int f() => 1;" >"$d/lib/a.dart"; echo "import 'package:lab/a.dart'; void main() { if (f() != 1) throw 'x'; }" >"$d/t.dart"
  app "$d" "$SCR/left-out"
}
app() { # DIR LEFT-OUT-FILE
  touch "$2"
  { echo 'load("@rules_dart//dart:defs.bzl", "dart_library", "dart_test")'; echo 'exports_files(["pubspec.lock"])'
    echo 'dart_library(name = "lab", package_name = "lab", srcs = ["lib/a.dart"], language_version = "3.8", deps = ['
    python3 "$T" direct "$1/pubspec.lock" | grep -vxFf "$2" | sed 's/.*/    "@h0\/\/:&",/'; echo '])'
    echo 'dart_test(name = "t", size = "small", main = "t.dart", deps = [":lab", "@h0//:test"])'; } >"$1/BUILD.bazel"
}
CMD="build --nobuild //:t"
ev() { # DIR NAME [BAZEL ARGS...]: one event, as a row of the table
  local d="$1" n="$2" s t0 rc=0; shift 2; s="$(basename "$d")-$(printf '%s' "$n" | tr -cs 'A-Za-z0-9' '_')"
  python3 "$T" marks "$d.ob" "$SCR/m0"; t0=$(date +%s%N)
  (cd "$d" && bazel $CMD "$@" --noslim_profile --experimental_profile_include_target_label --profile="$OUT/$s.gz") >"$OUT/$s.log" 2>&1 || rc=$?
  t0=$(python3 -c "import time;print(f'{time.time()-$t0/1e9:.2f}')")
  [ $rc = 0 ] || { echo "$n: exit $rc"; tail -60 "$OUT/$s.log"; return $rc; }
  python3 "$T" marks "$d.ob" "$SCR/m1"; python3 "$T" row "$n" "$t0" "$SCR/m0" "$SCR/m1" "$OUT/$s.gz" | tee -a "$OUT/$(basename "$d").md"
  grep -E "^INFO: Analyzed|^INFO: Elapsed" "$OUT/$s.log" | head -2; python3 "$T" prof "$OUT/$s.gz"
}
cat >"$SCR/wipe.sh" <<'P'
# wipe.sh DIR [CACHE]: server, output base and, if given, repository cache and MODULE.bazel.lock away
(cd "$1" && bazel shutdown) >/dev/null 2>&1 || true; chmod -R u+w "$1.ob" 2>/dev/null || true; rm -rf "$1.ob"
[ -z "${2:-}" ] || { chmod -R u+w "$2" 2>/dev/null || true; rm -rf "$2" "$1/MODULE.bazel.lock"; }
P
root() { [ "$1" = a ] && echo "$BASE" || echo "$HEAD"; }
small() { cp "$BASE/rules_dart/e2e/smoke/pubspec.lock" "$LK/small.lock"; cp "$BASE/rules_dart/e2e/build_runner/pubspec.lock" "$LK/100.lock"; python3 "$T" direct "$LK/small.lock" | head -3
  local v d; for v in a b; do d="$SCR/s$v"; ws "$d" "$(root $v)/rules_dart" "$LK/small.lock" "$SCR/rcs-$v"; (cd "$d" && full "smoke-$v" bazel $CMD && bazel query 'filter("hook_runner", deps(//:t))' | wc -l); done; }
pairs() { # NAME A-DIR B-DIR
  ab --name "$1: server restarted" --pairs 12 --warmup 1 --prep-a "cd $2 && bazel shutdown" --prep-b "cd $3 && bazel shutdown" --a "cd $2 && bazel $CMD" --b "cd $3 && bazel $CMD"
  ab --name "$1: new output base, warm caches" --pairs 10 --warmup 1 --prep-a "bash $SCR/wipe.sh $2" --prep-b "bash $SCR/wipe.sh $3" --a "cd $2 && bazel $CMD" --b "cd $3 && bazel $CMD"
}
empty() { # a small project on a machine that has nothing
  local v d; for v in a b; do d="$SCR/s$v"; bash "$SCR/wipe.sh" "$d" "$SCR/rcs-$v"; ev "$d" "$v: small project, empty caches"; say "$v: repository cache $(du -sm "$SCR/rcs-$v" | cut -f1) MB, packages $(ls -d "$d.ob"/external/*dart_pub__* "$d.ob"/external/*hook_runner_deps* 2>/dev/null | wc -l), $(grep '^INFO: Analyzed' "$OUT/s$v-$(printf '%s' "$v: small project, empty caches" | tr -cs 'A-Za-z0-9' '_').log")"; done
  ab --name "small project, empty caches" --pairs 6 --warmup 0 --prep-a "bash $SCR/wipe.sh $SCR/sa $SCR/rcs-a" --prep-b "bash $SCR/wipe.sh $SCR/sb $SCR/rcs-b" --a "cd $SCR/sa && bazel $CMD" --b "cd $SCR/sb && bazel $CMD"
  pairs "small project" "$SCR/sa" "$SCR/sb"
}
hundred() { local v d; for v in a b; do d="$SCR/h$v"; ws "$d" "$(root $v)/rules_dart" "$LK/100.lock" "$SCR/rch"; (cd "$d" && full "fill-$v" bazel $CMD); done; pairs "104 packages" "$SCR/ha" "$SCR/hb"; for v in a b; do wipe "$SCR/h$v"; done; }
wipe() { bash "$SCR/wipe.sh" "$1"; }
flutter() {
  local v d; for v in a b; do d="$SCR/f$v"; mk_flutter "$d" "$(root $v)" "$BASE/rules_flutter/e2e/hello_world/pubspec.lock"
    sed -i 's/^common --repo_contents_cache=$//' "$d/.bazelrc"; mkdir -p "$d/lib"; echo "int f() => 1;" >"$d/lib/a.dart"
    echo "import 'package:lab/a.dart'; import 'package:flutter_test/flutter_test.dart'; void main() { test('a', () => expect(f(), 1)); }" >"$d/t_test.dart"
    cat >>"$d/BUILD.bazel" <<'EOM'
load("@rules_flutter//flutter:defs.bzl", "flutter_library", "flutter_test")
flutter_library(name = "lab", package_name = "lab", srcs = ["lib/a.dart"], deps = ["@h0//:flutter"])
flutter_test(name = "t", size = "small", main = "t_test.dart", deps = [":lab", "@h0//:flutter_test"])
EOM
    (cd "$d" && full "ffill-$v" bazel $CMD && bazel query 'filter("hook_runner", deps(//:t))' | wc -l); done
  pairs "flutter_test" "$SCR/fa" "$SCR/fb"; for v in a b; do wipe "$SCR/f$v"; done
}
graph() { # from the same paths, one after the other
  local v d="$SCR/cc"; for v in a b; do rm -rf "$SCR/rd-c" "$d"; cp -r "$(root $v)/rules_dart" "$SCR/rd-c"; ws "$d" "$SCR/rd-c" "$LK/small.lock" "$SCR/rch"
    (cd "$d" && full "g-$v" bazel test //:t && bazel aquery --output=text //:t 2>/dev/null) >"$SCR/aq.$v"; sed -i '1,/^action /{/^action /!d}' "$SCR/aq.$v"; wipe "$d"; done
  say "$(grep -c '^action ' "$SCR/aq.a") actions"; diff -U30 "$SCR/aq.a" "$SCR/aq.b" | head -90 || true; same "$SCR/aq.a" "$SCR/aq.b" "action graph of the test"
}
assets() { # the packages that do have hooks and code assets: the manifests and the tests
  local v w d; for w in build_hooks link_hook ext_exemplar; do for v in a b; do d="$(root $v)/rules_dart/e2e/$w"
      (cd "$d" && full "$w-$v" bazel test --disk_cache= --test_output=errors //...) || bad "$w, $v: tests"; say "$w, $v: $(grep -E '^Executed' "$OUT/$w-$v.log" | tail -1)"
      (cd "$d" && find -L bazel-bin -name '*.native_assets.yaml' -type f | sort | while read -r f; do echo "== $f"; cat "$f"; done) >"$SCR/na-$w-$v"; (cd "$d" && bazel shutdown); done
    say "$w: $(grep -c '^== ' "$SCR/na-$w-a") manifests"; same "$SCR/na-$w-a" "$SCR/na-$w-b" "$w: native-assets manifests"; done
}
fassets() { local v; for v in a b; do (cd "$(root $v)/rules_flutter/e2e/ffi_example" && full "ffi-$v" bazel test --test_output=errors --build_tests_only --keep_going -- //... ) || bad "ffi_example, $v"; say "ffi_example, $v: $(grep -E '^Executed' "$OUT/ffi-$v.log" | tail -1)"; (cd "$(root $v)/rules_flutter/e2e/ffi_example" && bazel shutdown); done; }
units() { tests_ab units rules_dart "//dart/tests/... + //dart/pub/tests/..." 'hook|asset|info|propagation|provider|reexport|member|closure|source_set|binary'; }
smoke small
section graph graph
section empty empty
section hundred hundred
section assets assets
section flutter flutter
section units units
section fassets fassets
finish
