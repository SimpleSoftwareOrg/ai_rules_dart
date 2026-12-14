#!/usr/bin/env bash
# E12: a build hook reruns only for the Dart sources it read.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
A="$BASE/rules_dart/e2e/build_hooks"; B="$HEAD/rules_dart/e2e/build_hooks"
for d in "$A" "$B"; do (cd "$d"; timeout 900 $BZ test --test_output=errors //... > "$OUT/first.log" 2>&1 || say "- e2e build_hooks exit $?"; grep -E "Executed|FAILED|ERROR" "$OUT/first.log" | head -5 | tee -a "$GITHUB_STEP_SUMMARY"); done
out() { (cd "$1"; find -L bazel-bin/native_add bazel-bin/native_link -type f \( -path '*.hook/*' -o -name '*.dill' \) | sort | xargs sha256sum); }
out "$A" > "$OUT/a.sha"; out "$B" > "$OUT/b.sha"; diff "$OUT/a.sha" "$OUT/b.sha" && say "- all $(wc -l < "$OUT/a.sha") hook outputs and kernels identical" || say "- HOOK OUTPUTS DIFFER"
edit() { echo "echo \"// \$RANDOM\$RANDOM\" >> $1/native_add/lib/native_add.dart"; }

(cd "$B"; $BZ query 'kind(dart_library, //native_add:all)'; $BZ query //... | head -20; $BZ build //... 2>&1 | tail -3)
T=//...
python3 "$AB" --name "E12 body edit of a package with a build hook, build of all targets" --pairs 10 --warmup 2 --prep-a "$(edit "$A")" --prep-b "$(edit "$B")" --a "cd $A && $BZ build $T" --b "cd $B && $BZ build $T"
for d in "$A" "$B"; do bash -c "$(edit "$d")"; (cd "$d"; $BZ build --execution_log_json_file="$OUT/x.json" $T > /dev/null 2>&1; say "- $( [ "$d" = "$A" ] && echo A || echo B) after a lib/ edit ran: $(python3 - "$OUT/x.json" <<'P'
import json,sys,collections
t=open(sys.argv[1]).read(); d=json.JSONDecoder(); i=0; c=collections.Counter()
while i<len(t):
    while i<len(t) and t[i].isspace(): i+=1
    if i>=len(t): break
    o,i=d.raw_decode(t,i)
    if not o.get("cacheHit"): c[o.get("mnemonic")]+=1
print(dict(c))
P
)"; rm -f "$OUT/x.json"); done
ran() { (cd "$B"; $BZ build $T --subcommands 2>&1 | grep -oE "DartHookCompile|DartBuildHook" | sort | uniq -c | tr '\n' ' '); }
echo '/* edit */' >> "$B/native_add/src/native_add.c"; say "- B, C source edited, actions rerun: $(ran)"
# A hook that imports its package's lib/: an edit there must rerun the compile and the hook.
mkdir -p "$B/native_add/lib/src"; echo 'const flag = 1;' > "$B/native_add/lib/src/flag.dart"
sed -i 's#srcs = \["lib/native_add.dart"\]#srcs = glob(["lib/**/*.dart"])#' "$B/native_add/BUILD.bazel"
sed -i "s#^import 'package:logging#import 'package:native_add/src/flag.dart';\nimport 'package:logging#; s#sources: \['src/native_add.c'\],#sources: ['src/native_add.c'], defines: {'FLAG': '\$flag'},#" "$B/native_add/hook/build.dart"
say "- B, hook now imports lib/src/flag.dart: $(ran)"; echo '// x' >> "$B/native_add/lib/native_add.dart"; say "- B, other lib file edited: $(ran)"
echo 'const flag = 2; // edited' > "$B/native_add/lib/src/flag.dart"; say "- B, imported lib file edited: $(ran)"; echo 'const flag = 3;' > "$B/native_add/lib/src/flag.dart"; say "- B, imported lib file edited again: $(ran)"
(cd "$B"; $BZ test //... 2>&1 | grep Executed | sed 's/^/- B after the edits: /' | tee -a "$GITHUB_STEP_SUMMARY"; $BZ shutdown); (cd "$A"; $BZ shutdown)
cd "$HEAD/rules_dart"; timeout 900 $BZ test --keep_going //dart/private/tools/hook_runner:all //dart/pub/tests:all $($BZ query 'filter("hook", tests(//dart/tests:all))' 2>/dev/null) > "$OUT/tests.log" 2>&1 || say "- rules_dart tests exit $?"
grep -E "FAILED|TIMEOUT|Executed|ERROR" "$OUT/tests.log" | head -30 | tee -a "$GITHUB_STEP_SUMMARY"; $BZ shutdown
