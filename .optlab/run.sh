#!/usr/bin/env bash
# All that grows with a module's closure in one file the compile marks as unread (B), against main (A): libraries, test entries, Flutter modules.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=600 SECTION_LIMIT=900
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; D='--@rules_dart//dart:extra_dart_defines=N=$RANDOM$RANDOM'
n() { python3 - "$1" "$2" <<'P' | tee -a "$GITHUB_STEP_SUMMARY"
import collections, json, sys
t = open(sys.argv[1]).read(); d = json.JSONDecoder(); i = 0; c = collections.Counter()
while t[i:].strip():
    while t[i].isspace(): i += 1
    e, i = d.raw_decode(t, i); c[e.get("mnemonic")] += 1
print(f"- {sys.argv[2]}: " + (", ".join(f"{m} {n}" for m, n in c.most_common()) or "no spawn"))
P
}
count() { # WS NAME FLAGS...: the spawns of a leaf's new package, and of its removal
  local w=$1 m=$2; shift 2; for i in gains loses; do python3 "$LAB/toggle.py" "$WS/$w"; (cd "$WS/$w"; last 3 $BZ build --execution_log_json_file="$RUNNER_TEMP/x.json" "$@"); n "$RUNNER_TEMP/x.json" "$m, the leaf $i a package"; done; }
tiny() { for s in A B; do v=$BASE; [ $s = A ] || v=$HEAD; ws s$s "$v" --layers 3 --files 3 --tests 8 --bin; ws i$s "$v" --layers 3 --files 3 --tests 8 --bin --identity
    for w in s i; do (cd "$WS/$w$s"; last 3 $BZ build --disk_cache="$RUNNER_TEMP/dc" //...); count $w$s "tiny $w$s" //...; (cd "$WS/$w$s"; last 5 $BZ test //...; $BZ shutdown); done; done; }
dart() { for s in A B; do v=$BASE; [ $s = A ] || v=$HEAD; ws $s "$v" --layers 25 --files 3 --tests 100 --bin; (cd "$WS/$s"; last 3 $BZ build --disk_cache="$RUNNER_TEMP/dc" //...); count $s "500 libraries, 100 tests, 2 binaries, $s" //...
    (cd "$WS/$s"; find -L bazel-out/*/bin/l*/ bazel-out/*/bin/bin -type f \( -path '*.kmod/*' -o -path '*.koutline/*' -o -path '*.klib/*' -o -name '*.dill' \) | sort | xargs sha256sum > "$OUT/$s.sha"); done
  python3 "$LAB/same.py" "libraries, tests and binaries after the edits" "$OUT/A.sha" "$OUT/B.sha"
  t() { echo "python3 $LAB/toggle.py $WS/$1"; }; b() { echo "cd $WS/$1 && $BZ build ${*:2}"; }
  python3 "$AB" --name "a leaf gains or loses a package, 500 libraries, 100 tests, 2 binaries" --pairs 10 --warmup 2 --prep-a "$(t A)" --prep-b "$(t B)" --a "$(b A //...)" --b "$(b B //...)"
  python3 "$AB" --name "the same, one test" --pairs 10 --warmup 2 --prep-a "$(t A)" --prep-b "$(t B)" --a "$(b A //l24/p24_0/...)" --b "$(b B //l24/p24_0/...)"
  python3 "$AB" --name "everything recompiled" --pairs 5 --warmup 1 --a "$(b A $D //...)" --b "$(b B $D //...)"
  python3 "$AB" --name "analysis" --pairs 10 --warmup 2 --a "$(analyze A)" --b "$(analyze B)"; for s in A B; do say "- heap after gc, $s: $(heap $s)"; (cd "$WS/$s" && $BZ shutdown); done; }
flutter() { [ -e "$HEAD/rules_dart/tools/.bazelversion" ] || cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/"
  for s in A B; do v=$BASE; [ $s = A ] || v=$HEAD; (cd "$HEAD/rules_dart/tools"; last 1 bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- generate --libraries=300 --lines=30000 --flutter --repo="$v" --out="$WS/f$s"); done; (cd "$HEAD/rules_dart/tools"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown)
  for s in A B; do (cd "$WS/f$s"; last 3 $BZ build -c dbg --disk_cache="$RUNNER_TEMP/dc" //app:app); count f$s "Flutter app of 300 libraries, $s" -c dbg //app:app
    (cd "$WS/f$s"; find -L bazel-out/*-dbg*/bin/l*/ bazel-out/*-dbg*/bin/app -type f \( -path '*.kmod/*' -o -path '*.koutline/*' -o -name '*.dill' -o -name 'kernel_blob.bin' \) | sort | xargs sha256sum > "$OUT/f$s.sha"); done
  python3 "$LAB/same.py" "Flutter app after the edits" "$OUT/fA.sha" "$OUT/fB.sha"
  python3 "$AB" --name "a leaf gains or loses a package, Flutter app of 300 libraries" --pairs 8 --warmup 2 --prep-a "$(t fA)" --prep-b "$(t fB)" --a "$(b fA -c dbg //app:app)" --b "$(b fB -c dbg //app:app)"; for s in A B; do (cd "$WS/f$s" && $BZ shutdown); done; }
t() { echo "python3 $LAB/toggle.py $WS/$1"; }; b() { echo "cd $WS/$1 && $BZ build ${*:2}"; }
smoke tiny
section dart dart
section flutter flutter
finish
