#!/usr/bin/env bash
# The defines of a module compile in its closure file, unread by a module that reads no define (B), against main (A).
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
X='--@rules_dart//dart:extra_dart_defines'; b() { echo "cd $WS/$1 && $BZ build ${*:2}"; }
reads() { # a library that reads MODE, one whose const depends on it, and a test that fails unless it sees the value
  python3 - "$WS/$1" <<'P'
import sys
w = sys.argv[1]
for f, t in (("l0/p0_1/lib/x.dart", "\nconst mode = String.fromEnvironment('MODE', defaultValue: 'none');\n"), ("l1/p1_1/lib/x.dart", "")):
    s = open(f"{w}/{f}").read()
    if not t: i = s.index(" as p0_1;"); t = "\nconst seen = 'mode is ${p0_1.mode}';\n"
    open(f"{w}/{f}", "w").write(s + t)
P
}
sums() { (cd "$WS/$1"; find -L bazel-out/*/bin/l*/ bazel-out/*/bin/bin -type f \( -path '*.kmod/*' -o -path '*.koutline/*' -o -path '*.klib/*' -o -name '*.dill' \) | sort | xargs sha256sum > "$OUT/$1$2.sha"); }
define() { (cd "$WS/$1"; last 3 $BZ build --execution_log_json_file="$RUNNER_TEMP/x.json" $3 //...); n "$RUNNER_TEMP/x.json" "$1, $2"; }
steps() { for s in A B; do define $1$s "a key nobody reads" "$X=K=1"; sums $1$s .k1; define $1$s "another value of it" "$X=K=2"; define $1$s "MODE, which two libraries see" "$X=MODE=x"; sums $1$s .x
    define $1$s "another value of MODE" "$X=MODE=y"; sums $1$s .y; define $1$s "dart.vm.product" "$X=dart.vm.product=true"; sums $1$s .p; define $1$s "no define" ""; sums $1$s .0; done
  for k in k1 x y p 0; do python3 "$LAB/same.py" "after the step $k" "$OUT/$1A.$k.sha" "$OUT/$1B.$k.sha"; done; cmp -s "$OUT/$1B.x.sha" "$OUT/$1B.y.sha" && { echo "MODE changed nothing"; return 1; }; return 0; }
tiny() { for s in A B; do v=$BASE; [ $s = A ] || v=$HEAD; ws s$s "$v" --layers 3 --files 3 --tests 8 --bin; reads s$s; (cd "$WS/s$s"; last 3 $BZ build //...); done; steps s; for s in A B; do (cd "$WS/s$s"; last 5 $BZ test //...; $BZ shutdown); done; }
dart() { for s in A B; do v=$BASE; [ $s = A ] || v=$HEAD; ws $s "$v" --layers 25 --files 3 --tests 100 --bin; reads $s; (cd "$WS/$s"; last 3 $BZ build //...); done; steps ""
  python3 "$AB" --name "another value of a define nobody reads, 500 libraries, 100 tests, 2 binaries" --pairs 8 --warmup 2 --a "$(b A "$X=N=\$RANDOM\$RANDOM" //...)" --b "$(b B "$X=N=\$RANDOM\$RANDOM" //...)"
  python3 "$AB" --name "another value of a define two libraries see" --pairs 8 --warmup 2 --a "$(b A "$X=MODE=\$RANDOM\$RANDOM" //...)" --b "$(b B "$X=MODE=\$RANDOM\$RANDOM" //...)"
  python3 "$AB" --name "body edit at the bottom" --pairs 10 --warmup 2 --prep-a "echo '// x' >> $WS/A/l0/p0_0/lib/x.dart" --prep-b "echo '// x' >> $WS/B/l0/p0_0/lib/x.dart" --a "$(b A //...)" --b "$(b B //...)"; for s in A B; do (cd "$WS/$s" && $BZ shutdown); done; }
tests() { local bad=0; cd "$HEAD/rules_dart"; last 12 $BZ test --keep_going --test_output=errors -- //dart/tests:all //dart/tests/link_modules:all //dart/private/tools:all || bad=1; $BZ shutdown
  cd "$HEAD/rules_flutter"; last 12 $BZ test --keep_going --test_output=errors -- //flutter/tests:scc_module_test //flutter/tests:kernel_target_modular_test //flutter/tests:native_assets_test //flutter/tests:validation_test //flutter/tests:unused_inputs_test //flutter/tests:registrant_twin_test //flutter/tests:language_version_test //flutter/tests:action_inputs_test || bad=1; $BZ shutdown; return $bad; }
smoke tiny
section dart dart
section tests tests
finish
