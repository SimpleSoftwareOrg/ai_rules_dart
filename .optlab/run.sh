#!/usr/bin/env bash
# dart_build_runner: the generic runner as an AOT snapshot compiled from sources, as stock build_runner compiles its build script.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
LOCK="$BASE/rules_dart/e2e/build_runner/pubspec.lock"; V="a b" # a: main, b: AOT runner
mkdir -p "$SCR/g"
rules() {
  cp -r "$BASE/rules_dart" "$SCR/rd-a"; cp -r "$HEAD/rules_dart" "$SCR/rd-b"; diff -r "$SCR/rd-a" "$SCR/rd-b" || true
  for v in $V; do python3 "$HEAD/.optlab/mkgen.py" "$SCR/g/$v" "$LOCK" "$SCR/rd-$v" x 200 8; (cd "$SCR/g/$v" && last 1 bazel build --nobuild //small:gen); done
}
prof() { # PROFILE: the actions of a build by mnemonic, and the longest
  python3 - "$1" <<'P'
import collections,gzip,json,sys
ev=json.load(gzip.open(sys.argv[1]))["traceEvents"]; c=collections.defaultdict(list)
for e in ev:
    if e.get("cat")=="action processing": c[e.get("args",{}).get("mnemonic","?")].append((e["dur"]/1e6,e["name"]))
for m,l in sorted(c.items(),key=lambda x:-sum(d for d,_ in x[1]))[:14]: print(f"  {len(l):5d} {sum(d for d,_ in l):8.2f} s  longest {max(l)[0]:6.2f} s  {m}")
cp=[(e["dur"]/1e6,e["name"][:120]) for e in ev if e.get("cat")=="critical path component"]
print("  critical path:"); [print(f"    {d:7.2f} s  {n}") for d,n in cp[:12]]
P
}
t() { local n="$1" v="$2" s; shift 2; s=$(date +%s%N); (cd "$SCR/g/$v" && bazel build "$@" --experimental_profile_include_target_label --noslim_profile --profile="$OUT/$n-$v.gz") >"$OUT/$n-$v.log" 2>&1 || { tail -100 "$OUT/$n-$v.log"; return 1; }
  say "$n, $v: $(python3 -c "import time;print(round(time.time()-$s/1e9,2))") s; $(grep -E 'processes?:|process' "$OUT/$n-$v.log" | tail -1)"; prof "$OUT/$n-$v.gz"; }
clean() { # the first build: runner, summary, then one target; then eight more packages at once
  local v; for v in $V; do t first $v //small:gen; t second $v //big:gen; t others $v $(for i in 0 1 2 3 4 5 6 7; do echo //p$i:gen; done)
    (cd "$SCR/g/$v" && bazel aquery --output=text 'mnemonic("DartBuildRunner$", //small:gen + //big:gen)' 2>/dev/null | grep -c . ; bazel aquery --output=jsonproto 'mnemonic("DartBuildRunner$", //big:gen)' 2>/dev/null | python3 -c "
import json,sys; d=json.load(sys.stdin); print('artifacts of the big action:', len(d.get('artifacts',[])))") || true
    say "$v, resident memory of its processes in MB: $(ps -eo rss,args --sort=-rss | grep -E 'build_runner/runner' | grep -v grep | awk '{printf "%d ", $1/1024}' | head -c 300)"; (cd "$SCR/g/$v" && bazel shutdown); done
  (cd "$SCR/g" && for v in $V; do (cd $v && find -L bazel-bin -name '*.g.dart' | sort | xargs sha256sum) >"$SCR/sums.$v"; done); wc -l "$SCR/sums.a"; same "$SCR/sums.a" "$SCR/sums.b" "generated files"
}
cat >"$SCR/edit.sh" <<'P'
# edit.sh DIR PACKAGE KIND
f="$1/$2/lib/src/m7.dart"; o="$1/$2/lib/other.dart"; n=$RANDOM$RANDOM
case $3 in comment) sed -i '/^\/\/ bench/d' "$f"; echo "// bench $n" >>"$f" ;; field) sed -i '/ bench[0-9]* = 0;/d' "$f"; sed -i "s|^  bool get isNew|  int bench$n = 0;\n  bool get isNew|" "$f" ;; other) echo "int other() => $n;" >"$o" ;; esac
P
ALL="//small:gen //big:gen //p0:gen //p1:gen //p2:gen //p3:gen //p4:gen //p5:gen //p6:gen //p7:gen"
cold() { # the first build after a lock or SDK change, then one where only the workers start
  local p; cat >"$SCR/clean.sh" <<'P'
cd "$1" && bazel clean --expunge >/dev/null 2>&1; bazel build --nobuild //small:gen >/dev/null 2>&1; sync
P
  ab --name "first build of one package after a lock change: runner compiled, 200 models" --pairs 5 --warmup 0 --prep-a "bash $SCR/clean.sh $SCR/g/a" --prep-b "bash $SCR/clean.sh $SCR/g/b" --a "cd $SCR/g/a && bazel build //small:gen" --b "cd $SCR/g/b && bazel build //small:gen"
  for v in $V; do (cd "$SCR/g/$v" && last 1 bazel build $ALL); done
  cat >"$SCR/all.sh" <<'P'
cd "$1" && bazel shutdown >/dev/null 2>&1; n=$RANDOM$RANDOM
for f in "$1"/*/lib/src/m7.dart; do sed -i '/ bench[0-9]* = 0;/d' "$f"; sed -i "s|^  bool get isNew|  int bench$n = 0;\n  bool get isNew|" "$f"; done
bazel build --nobuild $2 >/dev/null 2>&1
P
  ab --name "server started, ten packages with a changed model" --pairs 8 --warmup 1 --prep-a "bash $SCR/all.sh $SCR/g/a '$ALL'" --prep-b "bash $SCR/all.sh $SCR/g/b '$ALL'" --a "cd $SCR/g/a && bazel build $ALL" --b "cd $SCR/g/b && bazel build $ALL"
  for v in $V; do say "$v: resident memory of the workers in MB after that: $(ps -eo rss,args --sort=-rss | grep -E "g/$v.ob/.*build_runner/runner" | grep -vE 'grep|ps -eo' | awk '{printf "%d ", $1/1024}' | head -c 200)"; done
}
restart() {
  ab --name "server started, one model with a new field, 200 models" --pairs 10 --warmup 1 --prep-a "cd $SCR/g/a && bazel shutdown && bash $SCR/edit.sh $SCR/g/a big field && bazel build --nobuild //big:gen" \
    --prep-b "cd $SCR/g/b && bazel shutdown && bash $SCR/edit.sh $SCR/g/b big field && bazel build --nobuild //big:gen" --a "cd $SCR/g/a && bazel build //big:gen" --b "cd $SCR/g/b && bazel build //big:gen"
}
edits() { local k; for k in field other; do ab --name "warm worker, edit: $k, 200 models" --pairs 10 --warmup 3 --prep-a "bash $SCR/edit.sh $SCR/g/a big $k" --prep-b "bash $SCR/edit.sh $SCR/g/b big $k" --a "cd $SCR/g/a && bazel build //big:gen" --b "cd $SCR/g/b && bazel build //big:gen"; done; }
e2e() { cd "$HEAD/rules_dart/e2e/build_runner" && last 60 bazel test --lockfile_mode=off --keep_going --noshow_progress --test_output=errors //...; }
smoke_() { python3 -c "import ast,sys;ast.parse(open('$HEAD/rules_dart/dart/build_runner/private/build_runner.bzl').read())"; rules; }
SMOKE_LIMIT=400 smoke smoke_
section clean clean
section e2e e2e
section restart restart clean
section edits edits clean
section cold cold clean
for v in $V; do (cd "$SCR/g/$v" && bazel shutdown) || true; done
finish
