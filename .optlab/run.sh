#!/usr/bin/env bash
# What every user of rules_dart pays at the start of a build for the Gazelle plugin's modules (gazelle, rules_go) and for sqlite3.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
T="$HEAD/.optlab/life.py"; LOCK="$BASE/rules_dart/e2e/build_runner/pubspec.lock"; V="a b c" # a: main, b: without gazelle and rules_go, c: without sqlite3 too
AN="build --nobuild //:t"
mk() { # VARIANT: an app with one hub and one test, no MODULE.bazel.lock; its own caches
  local v="$1" d="$SCR/w-$1" r="$SCR/rd-$1"; cp -r "$BASE/rules_dart" "$r"; mkdir -p "$d/lib"
  python3 - "$r/MODULE.bazel" "$v" <<'P'
import re,sys
p,v=sys.argv[1:]; s=open(p).read()
drop={"a":[],"b":["gazelle","rules_go"],"c":["gazelle","rules_go","sqlite3"]}[v]
for n in drop:
    s,k=re.subn(r'^bazel_dep\(name = "%s", [^\n]*\)\n'%n,"",s,flags=re.M); assert k==1,n
open(p,"w").write(s)
P
  cat >"$d/MODULE.bazel" <<EOM
module(name = "lab")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_dart", path = "$r")
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.from_lock(name = "h0", lock = "//:pubspec.lock")
use_repo(pub, "h0")
EOM
  cp "$LOCK" "$d/pubspec.lock"; echo 9.3.0 >"$d/.bazelversion"
  printf 'startup --output_base=%s.ob\ncommon --repository_cache=%s\ncommon --noshow_progress --disk_cache=\n' "$d" "$SCR/rc-$v" >"$d/.bazelrc"
  echo "int f() => 1;" >"$d/lib/a.dart"; echo "import 'package:lab/a.dart'; import 'package:test/test.dart'; void main() { test('a', () => expect(f(), 1)); }" >"$d/t.dart"
  cat >"$d/BUILD.bazel" <<'EOM'
load("@rules_dart//dart:defs.bzl", "dart_library", "dart_test")
exports_files(["pubspec.lock"])
dart_library(name = "lab", package_name = "lab", srcs = ["lib/a.dart"], language_version = "3.8")
dart_test(name = "t", size = "small", main = "t.dart", deps = [":lab", "@h0//:test"])
EOM
}
cat >"$SCR/wipe.sh" <<'P'
# wipe.sh DIR [CACHE]: server, output base and, if given, repository cache and MODULE.bazel.lock away
(cd "$1" && bazel shutdown) >/dev/null 2>&1 || true; chmod -R u+w "$1.ob" 2>/dev/null || true; rm -rf "$1.ob"
[ -z "${2:-}" ] || { chmod -R u+w "$2" 2>/dev/null || true; rm -rf "$2" "$1/MODULE.bazel.lock"; }
P
one() { # VARIANT NAME: one profiled build, as a row
  local d="$SCR/w-$1" s="$1-$(printf '%s' "$2" | tr -cs 'A-Za-z0-9' '_')" t0
  python3 "$T" marks "$d.ob" "$SCR/m0"; t0=$(date +%s%N)
  (cd "$d" && bazel $AN --noslim_profile --experimental_profile_include_target_label --profile="$OUT/$s.gz") >"$OUT/$s.log" 2>&1 || { tail -60 "$OUT/$s.log"; return 1; }
  t0=$(python3 -c "import time;print(f'{time.time()-$t0/1e9:.2f}')"); python3 "$T" marks "$d.ob" "$SCR/m1"
  python3 "$T" row "$1: $2" "$t0" "$SCR/m0" "$SCR/m1" "$OUT/$s.gz" | tee -a "$OUT/rows.md"; python3 "$T" prof "$OUT/$s.gz"
}
rows() {
  local v d; echo '| event | seconds | repositories fetched | packages | other repositories | extensions evaluated | downloads |' >"$OUT/rows.md"; echo '|---|---|---|---|---|---|---|' >>"$OUT/rows.md"
  for v in $V; do d="$SCR/w-$v"; mk $v; one $v "empty caches"
    say "$v: MODULE.bazel.lock $(wc -c <"$d/MODULE.bazel.lock") bytes, $(python3 -c "import json;d=json.load(open('$d/MODULE.bazel.lock'));print(len(d['registryFileHashes']),'registry files,',{k:len(json.dumps(v)) for k,v in d.get('moduleExtensions',{}).items()},{k:len(json.dumps(v)) for k,v in d.get('facts',{}).items()})"); repository cache $(du -sm "$SCR/rc-$v" | cut -f1) MB, output base $(du -sm "$d.ob" | cut -f1) MB"
    (cd "$d" && bazel mod graph 2>/dev/null) >"$OUT/graph-$v.txt" || true; say "$v: modules $(grep -oE '[a-z_A-Z0-9.-]+@[^ ]+' "$OUT/graph-$v.txt" | sort -u | wc -l)"
    (cd "$d" && bazel dump --skyframe=summary) >"$OUT/sky-$v.txt" 2>&1 || true; (cd "$d" && bazel info used-heap-size-after-gc)
    one $v "nothing changed"; bash "$SCR/wipe.sh" "$d"; one $v "new output base, warm caches"; (cd "$d" && bazel shutdown); one $v "server restarted"; done
  cat "$OUT/rows.md" >>"$GITHUB_STEP_SUMMARY"
}
pairs() {
  local w; for w in b c; do
    ab --name "server restarted, a against $w" --pairs 12 --warmup 1 --prep-a "cd $SCR/w-a && bazel shutdown" --prep-b "cd $SCR/w-$w && bazel shutdown" --a "cd $SCR/w-a && bazel $AN" --b "cd $SCR/w-$w && bazel $AN"
    ab --name "new output base, warm caches, a against $w" --pairs 10 --warmup 1 --prep-a "bash $SCR/wipe.sh $SCR/w-a" --prep-b "bash $SCR/wipe.sh $SCR/w-$w" --a "cd $SCR/w-a && bazel $AN" --b "cd $SCR/w-$w && bazel $AN"; done
  ab --name "empty caches, a against c" --pairs 5 --warmup 0 --prep-a "bash $SCR/wipe.sh $SCR/w-a $SCR/rc-a" --prep-b "bash $SCR/wipe.sh $SCR/w-c $SCR/rc-c" --a "cd $SCR/w-a && bazel $AN" --b "cd $SCR/w-c && bazel $AN"
}
graph() { local v; for v in $V; do (cd "$SCR/w-$v" && bazel aquery --output=text //:t) 2>"$OUT/aq-$v.log" | sed "s#$SCR/rd-$v#RD#g;s#w-$v\.ob#OB#g" >"$SCR/aq.$v"; done; say "$(grep -c '^action ' "$SCR/aq.a") actions"; same "$SCR/aq.a" "$SCR/aq.b" "action graph a, b"; same "$SCR/aq.a" "$SCR/aq.c" "action graph a, c"
  for v in $V; do (cd "$SCR/w-$v" && last 2 bazel test //:t); done; }
smoke_() { python3 -m py_compile "$T"; mk a; for v in b c; do mk $v; diff "$SCR/rd-a/MODULE.bazel" "$SCR/rd-$v/MODULE.bazel" || true; done; rm -rf "$SCR"/rd-* "$SCR"/w-*; }
smoke smoke_
section rows rows
section pairs pairs rows
section graph graph rows
finish
