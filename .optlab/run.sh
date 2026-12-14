#!/usr/bin/env bash
# dart_build_runner, first measurement; the runner as an AOT snapshot; package of an input looked up by directory.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
LOCK="$BASE/rules_dart/e2e/build_runner/pubspec.lock"; V="a i b" # a: main, i: main with the lookup, b: lookup and AOT runner
mkdir -p "$SCR/g"
rules() {
  cp -r "$BASE/rules_dart" "$SCR/rd-a"; cp -r "$HEAD/rules_dart" "$SCR/rd-b"; cp -r "$HEAD/rules_dart" "$SCR/rd-i"
  cp "$BASE/rules_dart/dart/build_runner/private/build_runner.bzl" "$SCR/rd-i/dart/build_runner/private/build_runner.bzl"
  diff -rq "$SCR/rd-a" "$SCR/rd-i" || true; diff -rq "$SCR/rd-i" "$SCR/rd-b" || true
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
  (cd "$SCR/g" && for v in $V; do (cd $v && find -L bazel-bin -name '*.g.dart' | sort | xargs sha256sum) >"$SCR/sums.$v"; done); wc -l "$SCR/sums.a"; same "$SCR/sums.a" "$SCR/sums.i" "generated files, lookup"; same "$SCR/sums.a" "$SCR/sums.b" "generated files, lookup and AOT"
}
cat >"$SCR/edit.sh" <<'P'
# edit.sh DIR PACKAGE KIND
f="$1/$2/lib/src/m7.dart"; o="$1/$2/lib/other.dart"; n=$RANDOM$RANDOM
case $3 in comment) sed -i '/^\/\/ bench/d' "$f"; echo "// bench $n" >>"$f" ;; field) sed -i '/ bench[0-9]* = 0;/d' "$f"; sed -i "s|^  bool get isNew|  int bench$n = 0;\n  bool get isNew|" "$f" ;; other) echo "int other() => $n;" >"$o" ;; esac
P
edits() {
  local p k w
  for p in big small; do for k in comment field other; do for w in i b; do
    [ "$p$w$k" != smalliother ] || continue
    ab --name "$p package, 200 models, edit: $k, warm worker, a against $w" --pairs 8 --warmup 2 --prep-a "bash $SCR/edit.sh $SCR/g/a $p $k" --prep-b "bash $SCR/edit.sh $SCR/g/$w $p $k" \
      --a "cd $SCR/g/a && bazel build //$p:gen" --b "cd $SCR/g/$w && bazel build //$p:gen"; done; done; done
}
restart() {
  local w
  for w in b i; do ab --name "server restarted, one field added, big package, a against $w" --pairs 6 --warmup 0 --prep-a "cd $SCR/g/a && bazel shutdown && bash $SCR/edit.sh $SCR/g/a big field && bazel build --nobuild //big:gen" \
    --prep-b "cd $SCR/g/$w && bazel shutdown && bash $SCR/edit.sh $SCR/g/$w big field && bazel build --nobuild //big:gen" --a "cd $SCR/g/a && bazel build //big:gen" --b "cd $SCR/g/$w && bazel build //big:gen"; done
}
e2e() { cd "$HEAD/rules_dart/e2e/build_runner" && last 60 bazel test --lockfile_mode=off --keep_going //...; }
smoke_() { python3 -c "import ast,sys;ast.parse(open('$HEAD/rules_dart/dart/build_runner/private/build_runner.bzl').read())"; rules; }
SMOKE_LIMIT=400 smoke smoke_
section clean clean
section edits edits clean
section restart restart clean
for v in $V; do (cd "$SCR/g/$v" && bazel shutdown) || true; done
section e2e e2e
finish
