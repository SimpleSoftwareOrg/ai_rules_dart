#!/usr/bin/env bash
# The life of a dependency: event -> what is fetched, evaluated and analysed again. And the two SDK tables in the load closure of the package repositories.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
T="$HEAD/.optlab/life.py"; LK="$SCR/locks"; mkdir -p "$LK"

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
wipe() { (cd "$1" && bazel shutdown) || true; chmod -R u+w "$1.ob" 2>/dev/null || true; rm -rf "$1.ob"; }

padded() { # pub.package() of an archive with NUL padding, against the same package from a lock
  local l="$BASE/rules_dart/tools/perf/data/app61k.pubspec.lock" v p="$SCR/pad" rc
  for v in lock package; do mkdir -p "$p/$v"
    { echo 'module(name = "lab")'; echo 'bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")'; echo "local_path_override(module_name = \"ai_rules_dart\", path = \"$BASE/rules_dart\")"
      echo 'pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")'
      if [ $v = lock ]; then echo 'pub.from_lock(name = "deps", lock = "//:pubspec.lock")'; echo 'use_repo(pub, "deps")'
      else echo 'pub.package(name = "nested", version = "1.0.0", sha256 = "03bac4c528c64c95c722ec99280375a6f2fc708eec17c7b3f07253b626cd2a20")'; echo 'use_repo(pub, "nested")'; fi; } >"$p/$v/MODULE.bazel"
    { printf 'packages:\n'; python3 - "$l" <<'P'
import re,sys
t=open(sys.argv[1]).read(); print(re.search(r"^  nested:\n(?:    .*\n)+",t,re.M)[0],end="")
P
      printf 'sdks:\n  dart: ">=3.8.0 <4.0.0"\n'; } >"$p/$v/pubspec.lock"
    echo 'exports_files(["pubspec.lock"])' >"$p/$v/BUILD.bazel"; echo 9.3.0 >"$p/$v/.bazelversion"
    printf 'startup --output_base=%s.ob\ncommon --repository_cache=%s\ncommon --noshow_progress\n' "$p/$v" "$RC" >"$p/$v/.bazelrc"
  done
  cat "$p/package/MODULE.bazel" "$p/lock/pubspec.lock"
  (cd "$p/lock" && bazel query @deps//:nested --output=build && bazel query 'deps(@deps//:nested, 1)') 2>&1 | tail -20
  rc=0; (cd "$p/package" && bazel query 'deps(@nested//:nested, 1)') >"$OUT/padded.log" 2>&1 || rc=$?; tail -30 "$OUT/padded.log"; say "pub.package(nested 1.0.0): exit $rc"
  (cd "$p/lock" && bazel shutdown); (cd "$p/package" && bazel shutdown)
}
locks() {
  cp "$BASE/rules_dart/e2e/build_runner/pubspec.lock" "$LK/100.lock"
  local v; v=$(python3 - "$BASE/rules_dart/dart/private/versions.bzl" <<'P'
import sys; g={"visibility":lambda x:None}; exec(open(sys.argv[1]).read(),g); print("3.14.2",g["TOOL_VERSIONS"]["3.14.2"]["linux-x64"])
P
)
  curl -fsSL -o "$SCR/sdk.zip" "https://storage.googleapis.com/dart-archive/channels/stable/release/${v% *}/sdk/dartsdk-linux-x64-release.zip"; echo "${v#* }  $SCR/sdk.zip" | sha256sum -c
  (cd "$SCR" && unzip -q sdk.zip); export PUB_CACHE="$SCR/pubcache"
  python3 "$HEAD/.optlab/mklock.py" "$SCR/dart-sdk/bin/dart" "$SCR/mk" 400; cp "$SCR/mk/pubspec.lock" "$LK/400.lock"; cp -r "$LK" "$OUT/locks"
}
life() { # N
  local N="$1" d="$SCR/w$1" rc="$SCR/rc$1" i lock="$LK/$1.lock" bad_pkg
  cp -r "$BASE/rules_dart" "$SCR/rules$N"
  ws "$d" "$SCR/rules$N" "$lock" "$rc"
  printf '| event, %s packages | seconds | repositories fetched | packages | other repositories | extensions evaluated | downloads |\n|---|---|---|---|---|---|---|\n' "$(grep -c 'source: hosted' "$lock")" >"$OUT/w$N.md"
  # which of the packages do not analyse (a hook that needs something, say): they leave the app's deps. Caches are emptied again after it.
  for i in 1 2 3 4 5 6; do (cd "$d" && bazel $CMD) >"$OUT/try$N.log" 2>&1 && break
    { grep -E "^ERROR" "$OUT/try$N.log" | grep -oE "(dart_pub__|@h0//:)[a-z0-9_]+" | sed -E 's/.*(__|:)//' | sort -u | head -5 || true; } >>"$SCR/left-out"; tail -15 "$OUT/try$N.log"; echo "left out:"; cat "$SCR/left-out"; app "$d" "$SCR/left-out"; done
  (cd "$d" && bazel $CMD) 2>&1 | tail -5
  wipe "$d"; chmod -R u+w "$rc"; rm -rf "$rc" "$d/MODULE.bazel.lock"
  ev "$d" "fresh clone, empty caches, no MODULE.bazel.lock"
  cp "$d/MODULE.bazel.lock" "$OUT/w$N.MODULE.bazel.lock"; cp "$d/MODULE.bazel.lock" "$SCR/main.lock"; say "MODULE.bazel.lock: $(wc -c <"$d/MODULE.bazel.lock") bytes; repository cache $(du -sm "$rc" | cut -f1) MB, output base $(du -sm "$d.ob" | cut -f1) MB"
  (cd "$d" && bazel dump --skyframe=summary) >"$OUT/w$N.skyframe.txt" 2>&1 || true
  ev "$d" "nothing changed"
  wipe "$d"; ev "$d" "new output base, warm repository cache"
  wipe "$d"; ev "$d" "new output base, warm repository cache, --lockfile_mode=error" --lockfile_mode=error
  wipe "$d"; ev "$d" "new output base, warm downloads, no contents cache" --repo_contents_cache=
  wipe "$d"; ev "$d" "new output base again (contents cache)"
  for i in 1 2; do (cd "$d" && bazel shutdown); ev "$d" "server restarted $i"; done
  python3 "$T" bump "$lock" path >"$SCR/bumped.lock"
  cp "$SCR/bumped.lock" "$d/pubspec.lock"; ev "$d" "path bumped"; cp "$d/MODULE.bazel.lock" "$SCR/branch.lock"
  cp "$lock" "$d/pubspec.lock"; cp "$SCR/main.lock" "$d/MODULE.bazel.lock"; ev "$d" "back to the other branch (both locks)"
  cp "$SCR/bumped.lock" "$d/pubspec.lock"; cp "$SCR/branch.lock" "$d/MODULE.bazel.lock"; ev "$d" "and to the branch again"
  cp "$lock" "$d/pubspec.lock"; ev "$d" "back, MODULE.bazel.lock not switched"
  (cd "$d" && bazel query "@h0//:all" >/dev/null 2>&1)
  local leaf; leaf=$(python3 - "$d" <<'P'
import glob,json,sys
g=json.load(open(glob.glob(sys.argv[1]+".ob/external/*pub+h0/package_graph.json")[0])); used={x for p in g["packages"] for x in p["dependencies"]}
d=open(sys.argv[1]+"/BUILD.bazel").read(); c=[p["name"] for p in g["packages"] if p["name"] not in used and p["name"] != "test" and f"//:{p['name']}\"" in d]; print(c[0])
P
)
  say "package that comes and goes: $leaf"
  python3 "$T" drop "$lock" "$leaf" >"$d/pubspec.lock"; grep -v "//:$leaf\"" "$d/BUILD.bazel" >"$SCR/B"; cp "$d/BUILD.bazel" "$SCR/B.full"; cp "$SCR/B" "$d/BUILD.bazel"; ev "$d" "one package removed"
  cp "$lock" "$d/pubspec.lock"; ev "$d" "one package added to the lock, not used"
  cp "$SCR/B.full" "$d/BUILD.bazel"; ev "$d" "and used"
  echo "# comment" >>"$d/MODULE.bazel"; ev "$d" "comment in MODULE.bazel"
  echo 'bazel_dep(name = "rules_shell", version = "0.8.0")' >>"$d/MODULE.bazel"; ev "$d" "a bazel_dep added to MODULE.bazel"
  echo "# x" >>"$SCR/rules$N/dart/private/dart_test.bzl"; ev "$d" "rules_dart: dart_test.bzl changed"
  echo "# x" >>"$SCR/rules$N/dart/private/versions.bzl"; ev "$d" "rules_dart: versions.bzl changed"
  echo "# x" >>"$SCR/rules$N/dart/private/versions.bzl"; wipe "$d"; ev "$d" "rules_dart: versions.bzl changed, new output base"
  (cd "$d" && bazel shutdown)
}
closure() { # A/B: a line in the SDK tables, with the server running and in a new output base
  local v R d; export CMD="build --nobuild //:t"
  for v in a b; do [ $v = a ] && R="$BASE" || R="$HEAD"; cp -r "$R/rules_dart" "$SCR/rd-$v"; d="$SCR/c$v"; ws "$d" "$SCR/rd-$v" "$LK/100.lock" "$SCR/rc100"; (cd "$d" && full "warm-$v" bazel $CMD); done
  cat >"$SCR/salt.sh" <<'P'
echo "# $RANDOM$RANDOM" >>"$1/dart/private/versions.bzl"
P
  cat >"$SCR/wipe.sh" <<'P'
(cd "$1" && bazel shutdown) >/dev/null 2>&1 || true; chmod -R u+w "$1.ob" 2>/dev/null || true; rm -rf "$1.ob"
P
  for v in a b; do bash "$SCR/salt.sh" "$SCR/rd-$v"; ev "$SCR/c$v" "$v: versions.bzl changed"; say "$v: repositories fetched again: $(python3 - "$OUT/c$v-${v}_versions_bzl_changed.gz" <<'P'
import gzip,json,sys
ev=json.load(gzip.open(sys.argv[1]))["traceEvents"]; n=sorted({e["name"] for e in ev if e.get("cat")=="Starlark repository function call" and e.get("ph")=="X"}); print(len(n), [x.split("+")[-1] for x in n][:12])
P
)"; done
  ab --name "one line added to dart/private/versions.bzl, 104 packages, analyse one test" --pairs 10 --prep-a "bash $SCR/salt.sh $SCR/rd-a" --prep-b "bash $SCR/salt.sh $SCR/rd-b" \
    --a "cd $SCR/ca && bazel $CMD" --b "cd $SCR/cb && bazel $CMD"
  ab --name "the same, new output base, warm caches" --pairs 6 --prep-a "bash $SCR/wipe.sh $SCR/ca; bash $SCR/salt.sh $SCR/rd-a" --prep-b "bash $SCR/wipe.sh $SCR/cb; bash $SCR/salt.sh $SCR/rd-b" \
    --a "cd $SCR/ca && bazel $CMD" --b "cd $SCR/cb && bazel $CMD"
  say "repository cache after that: $(du -sm "$SCR/rc100" | cut -f1) MB"
}
compare() { # both sides from the same paths, one after the other
  local v R d="$SCR/cc"; for v in a b; do [ $v = a ] && R="$BASE" || R="$HEAD"
    rm -rf "$SCR/rd-c"; cp -r "$R/rules_dart" "$SCR/rd-c"; rm -rf "$d"; ws "$d" "$SCR/rd-c" "$LK/100.lock" "$SCR/rc100"; (cd "$d" && full "cmp-$v" bazel $CMD)
    (cd "$d" && bazel aquery --output=text //:t) 2>/dev/null >"$SCR/aq.$v"; (cd "$d" && full "run-$v" bazel build //:t); wc -c <"$d/MODULE.bazel.lock" >"$SCR/lk.$v"
    (cd "$d.ob/external" && for r in *dart_pub__* *+dart_linux* *dart_toolchains *dart_pub_scanner; do case $r in *.marker) continue ;; esac; echo "$r $(find -L "$r" -type f -print0 | sort -z | xargs -0 cat | sha256sum)"; done) >"$SCR/sum.$v"; bash "$SCR/wipe.sh" "$d"; done
  say "$(wc -l <"$SCR/sum.a") repositories, $(grep -c '^action ' "$SCR/aq.a") actions"; same "$SCR/sum.a" "$SCR/sum.b" "repository contents"; diff -U40 "$SCR/aq.a" "$SCR/aq.b" | head -120 || true; same "$SCR/aq.a" "$SCR/aq.b" "action graph of the test"; say "MODULE.bazel.lock: $(cat "$SCR/lk.a") and $(cat "$SCR/lk.b") bytes"
}
units() { tests_ab units rules_dart "//dart/tests:all + //dart/pub/tests:all + //dart/private/... + //docs:all" 'version|toolchain|pub|semver|repositor|prebuilt|cross|reexport|doc|yaml|pin|scan|hook'; }
unknown() { local d="$HEAD/rules_dart/e2e/sdk_unknown_version" rc=0; (cd "$d" && bazel build //:app && false) >"$OUT/unknown.log" 2>&1 || rc=$?; grep -E "^ERROR|Error|instead of" "$OUT/unknown.log" | cut -c1-400; grep -q "instead of '9.9.9'" "$OUT/unknown.log"; (cd "$d" && bazel shutdown); }
fl() { # how much of a Flutter app's repositories follow a change of rules_flutter's version table
  local R="$SCR/fl" d f; cp -r "$BASE" "$R"; d="$R/rules_flutter/e2e/linux_example"; printf '\nstartup --output_base=%s\ncommon --repository_cache=%s\ncommon --noshow_progress\n' "$SCR/fl.ob" "$SCR/rcf" >>"$d/.bazelrc"; CMD="build --nobuild //..."
  f() { local t0; t0=$(date +%s%N); (cd "$d" && full "fl-$1" bazel $CMD --noslim_profile --experimental_profile_include_target_label --profile="$OUT/fl-$1.gz"); say "$1: $(python3 -c "import time;print(round(time.time()-$t0/1e9,2))") s"
    python3 - "$OUT/fl-$1.gz" <<'P'
import gzip,json,sys
ev=json.load(gzip.open(sys.argv[1]))["traceEvents"]; n={}
for e in ev:
    if e.get("cat")=="Starlark repository function call" and e.get("ph")=="X": n[e["name"]]=max(n.get(e["name"],0),e["dur"]/1e6)
print(f"  {len(n)} repositories fetched, {sum(n.values()):.1f} s in all")
for k,v in sorted(n.items(),key=lambda x:-x[1])[:25]: print(f"  {v:7.2f} s {k}")
P
  }
  f cold; echo "# x" >>"$R/rules_flutter/flutter/private/versions.bzl"; f versions_changed; echo "# x" >>"$R/rules_flutter/flutter/private/flutter_web_sdk_repo.bzl"; f web_sdk_rule_changed; echo "# x" >>"$R/rules_flutter/flutter/private/podspec_read.bzl"; f podspec_changed
  echo "# x" >>"$R/rules_dart/dart/private/versions.bzl"; f dart_versions_changed; (cd "$d" && bazel shutdown); f restarted; (cd "$d" && bazel shutdown); du -sm "$SCR/rcf"
}
lock() { cp "$BASE/rules_dart/e2e/build_runner/pubspec.lock" "$LK/100.lock"; python3 "$T" direct "$LK/100.lock" | head -3; python3 -c "import ast;[ast.parse(open('$HEAD/rules_dart/dart/'+f).read()) for f in ('repositories.bzl','private/sdk_repo.bzl','private/platforms.bzl','private/semver.bzl')]"; }
echo drift >"$SCR/left-out" # drift needs sqlite3, whose build hook wants the network
smoke lock
section compare compare
finish
