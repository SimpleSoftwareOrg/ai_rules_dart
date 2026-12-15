#!/usr/bin/env bash
# E30 path mapping for a Flutter workspace (bench app61k-tiny: 610 files, flutter_test tests, one app), on #853's prototype + E27 +
# rules_flutter's module compile passing its output, outline, tool and generated roots as Files. Which Flutter/Dart mnemonics break
# under --experimental_output_paths=strip, and what test -> debug app -> profile app takes from one disk cache, with and without.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=1000
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ
gen() { [ -e "$HEAD/rules_dart/tools/.bazelversion" ] || cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/"
  (cd "$HEAD/rules_dart/tools"; last 1 bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- generate --profile=app61k-tiny --repo="$HEAD" --out="$WS/gen"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown)
  local a; for a in fr fm fn; do cp -a "$WS/gen" "$WS/$a"; done
  (cd "$WS/fr"; $BZ query 'kind(flutter_test, //...)' 2>/dev/null | sort | head -8 > "$OUT/tests.txt"; cat "$OUT/tests.txt"; [ -s "$OUT/tests.txt" ]
    last 3 $BZ build //app:app $(cat "$OUT/tests.txt")); }
rounds() { cd "$WS/fr"; FPM=rounds python3 "$LAB/fpm.py" "$WS/fr" "$BZ" $(cat "$OUT/tests.txt"); $BZ shutdown; }
flow() { cd "$WS/f$1"; FPM=$2 python3 "$LAB/fpm.py" "$WS/f$1" "$BZ" $(cat "$OUT/tests.txt"); $BZ shutdown; }
mapped() { flow m mapped; }
none() { flow n none; }
smoke gen
section rounds rounds
section mapped mapped rounds
section none none
finish
