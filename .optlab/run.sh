#!/usr/bin/env bash
# E35 the analysis phase on main, measured alone: 1,000 libraries (3 files each, 400 tests, 2 binaries; also with the lint
# aspect) and the 61k-file app (debug and release). Fresh server (plain, then profiled), then BUILD edits on the warm server.
# Starlark CPU profile (pprof, read by pp.py and go pprof), JSON trace phases, heap after gc, allocation tracker (dump --rules,
# --skylark_memory) for the 1,000 libraries; aquery counts.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=1100
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ
export X="--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze" JAR="$RUNNER_TEMP/instr.jar"
tops() { # FILE TITLE
  { echo "#### $2"; echo '```'; python3 "$LAB/pp.py" "$1" 30; echo "-- go pprof -top -lines"; go tool pprof -top -lines -nodecount=30 "$1" 2>&1 | tail -31; echo '```'; } | tee -a "$GITHUB_STEP_SUMMARY"; }
# one NAME WS TARGET FLAGS...: analysis with profile + trace on the current server; wall, configured targets, phases, tops
one() { local n=$1 w=$2 t=$3 s e; shift 3; cd "$WS/$w"; s=$(date +%s.%N)
  $BZ build --nobuild "$@" --starlark_cpu_profile="$OUT/$n.pprof.gz" --profile="$OUT/$n.trace.json.gz" "$t" > "$OUT/$n.log" 2>&1 || { tail -100 "$OUT/$n.log"; return 1; }
  e=$(date +%s.%N); say "- $n: wall $(python3 -c "print(round($e - $s, 2))") s; $(grep -E 'Analyzed|INFO: Build' "$OUT/$n.log" | head -2 | paste -sd' ' -); heap after gc $($BZ info "$@" used-heap-size-after-gc 2>/dev/null)"
  python3 "$LAB/phases.py" "$OUT/$n.trace.json.gz" | tee -a "$GITHUB_STEP_SUMMARY"; tops "$OUT/$n.pprof.gz" "Starlark CPU, $n"; }
# plain NAME WS TARGET FLAGS...: fresh server, unprofiled, three times: the analysis wall a user sees
plain() { local n=$1 w=$2 t=$3 i s e v=""; shift 3; cd "$WS/$w"
  for i in 1 2 3; do $BZ shutdown; s=$(date +%s.%N); $BZ build --nobuild "$@" "$t" > "$OUT/$n.plain.log" 2>&1 || { tail -100 "$OUT/$n.plain.log"; return 1; }
    e=$(date +%s.%N); v="$v $(python3 -c "print(round($e - $s, 2))")"; done
  say "- $n fresh server, unprofiled: $v s; $(grep -E 'Analyzed' "$OUT/$n.plain.log" | head -1)"; }
edit() { echo "# edit $RANDOM" >> "$WS/$1/$2"; }
counts() { (cd "$WS/$1"; say "- $1 actions: $($BZ aquery "${@:3}" --noinclude_commandline --output=summary "$2" 2>/dev/null | grep -E '^[0-9]+ total|^  [A-Za-z]' | sort -t: -k2 -rn | head -14 | paste -sd';' - | tr -s ' ')"); }
check() {
  curl -fsSL -o "$JAR" https://repo1.maven.org/maven2/com/google/code/java-allocation-instrumenter/java-allocation-instrumenter/3.3.4/java-allocation-instrumenter-3.3.4.jar
  go version; ws tiny "$HEAD" --layers 2 --files 2 --tests 2 --bin; one tiny tiny //...; $BZ shutdown
  ws g "$HEAD" --layers 50 --files 3 --tests 400 --bin; (cd "$WS/g"; last 2 $BZ build --nobuild //...; last 2 $BZ build --nobuild $X //...)
  [ -e "$HEAD/rules_dart/tools/.bazelversion" ] || cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/"
  (cd "$HEAD/rules_dart/tools"; last 1 bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- generate --profile=app61k --repo="$HEAD" --out="$WS/app"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown)
  # the BUILD file of the app's most depended-on package: the edit with the largest cone
  python3 - "$WS/app" > "$OUT/app-leaf.txt" <<'P'
import collections, os, re, sys
root = sys.argv[1]; c = collections.Counter(); pk = []
for d, _, fs in os.walk(root):
    if "BUILD.bazel" in fs and "/bazel-" not in d: pk.append(os.path.relpath(d, root))
for p in pk:
    for m in set(re.findall(r'"//([^:"]+)', open(os.path.join(root, p, "BUILD.bazel")).read())): c[m] += 1
print(c.most_common(1)[0][0] + "/BUILD.bazel")
P
  cat "$OUT/app-leaf.txt"; (cd "$WS/app"; last 2 $BZ build --nobuild -c dbg //app:app; last 2 $BZ build --nobuild //app:app); }
libs() {
  plain g-fresh g //...
  $BZ shutdown 2>/dev/null || true; one g-fresh g //...
  edit g l0/p0_0/BUILD.bazel; one g-leaf-build-edit g //...
  edit g l49/p49_0/BUILD.bazel; one g-top-build-edit g //...
  one g-define g //... --define=x=1
  counts g //...; (cd "$WS/g"; $BZ shutdown); }
lint() {
  plain g-lint-fresh g //... $X
  (cd "$WS/g"; $BZ shutdown); one g-lint-fresh g //... $X
  edit g l0/p0_0/BUILD.bazel; one g-lint-leaf-build-edit g //... $X
  counts g //... $X; (cd "$WS/g"; $BZ shutdown); }
app() { local leaf; leaf=$(cat "$OUT/app-leaf.txt")
  plain app-dbg-fresh app //app:app -c dbg; plain app-rel-fresh app //app:app
  (cd "$WS/app"; $BZ shutdown); one app-dbg-fresh app //app:app -c dbg
  edit app "$leaf"; one app-dbg-leaf-build-edit app //app:app -c dbg
  (cd "$WS/app"; $BZ shutdown); one app-rel-fresh app //app:app
  edit app "$leaf"; one app-rel-leaf-build-edit app //app:app
  counts app //app:app -c dbg; counts app //app:app; (cd "$WS/app"; $BZ shutdown); }
tracked() { cd "$WS/g"; local T=(bazel --output_user_root="$RUNNER_TEMP/bz" --output_base="$RUNNER_TEMP/ob-track" --host_jvm_args=-javaagent:"$JAR" --host_jvm_args=-DRULE_MEMORY_TRACKER=1)
  last 1 "${T[@]}" build --nobuild //...; say "- g with the tracker: heap after gc $("${T[@]}" info used-heap-size-after-gc 2>/dev/null)"
  "${T[@]}" dump --rules > "$OUT/rules_g.txt" 2>&1 || true; { echo "#### dump --rules, g"; echo '```'; head -45 "$OUT/rules_g.txt"; echo '```'; } | say
  "${T[@]}" dump --skylark_memory="$OUT/mem_g.pprof.gz" 2>&1 | tail -1; tops "$OUT/mem_g.pprof.gz" "Starlark retained memory, g (1,000 libraries)"
  "${T[@]}" shutdown || true; }
smoke check
section libs libs
section app app
section lint lint
section tracked tracked
finish
