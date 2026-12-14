# E12: a build hook reruns only for the Dart sources it read.
. "$LAB/lib.sh"
A="$BASE/rules_dart/e2e/build_hooks"; B="$HEAD/rules_dart/e2e/build_hooks"
for t in A B; do d=$([ $t = A ] && echo "$A" || echo "$B"); (cd "$d"; timeout 900 $BZ test --test_output=errors //... > "$OUT/e12.$t.log" 2>&1 || { say "- E12 e2e build_hooks $t: exit $?"; tail -n 60 "$OUT/e12.$t.log"; }; grep -E "^Executed" "$OUT/e12.$t.log" | sed "s/^/- E12 $t: /" | tee -a "$GITHUB_STEP_SUMMARY" || true); done
out() { (cd "$1"; find -L bazel-bin/native_add bazel-bin/native_link -type f \( -path '*.hook/*' -o -name '*.dill' \) | sort | xargs sha256sum) || true; }
out "$A" > "$OUT/hookA.sha"; out "$B" > "$OUT/hookB.sha"; python3 "$LAB/same.py" "E12 hook outputs and kernels:" "$OUT/hookA.sha" "$OUT/hookB.sha"
edit() { echo "echo \"// \$RANDOM\$RANDOM\" >> $1/native_add/lib/native_add.dart"; }

for d in "$A" "$B"; do (cd "$d"; $BZ build //... 2>&1 | tail -3); done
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
ran() { (cd "$B"; $BZ build $T --subcommands 2>&1 | grep -oE "DartHookCompile|DartBuildHook" | sort | uniq -c | tr '\n' ' ' || true); }
echo '/* edit */' >> "$B/native_add/src/native_add.c"; say "- E12 B, C source edited, actions rerun: $(ran)"
# A hook that imports its package's lib/: an edit there must rerun the compile and the hook.
mkdir -p "$B/native_add/lib/src"; echo 'const flag = 1;' > "$B/native_add/lib/src/flag.dart"
sed -i 's#srcs = \["lib/native_add.dart"\]#srcs = glob(["lib/**/*.dart"])#' "$B/native_add/BUILD.bazel"
sed -i "s#^import 'package:logging#import 'package:native_add/src/flag.dart';\nimport 'package:logging#; s#sources: \['src/native_add.c'\],#sources: ['src/native_add.c'], defines: {'FLAG': '\$flag'},#" "$B/native_add/hook/build.dart"
say "- E12 B, hook now imports lib/src/flag.dart: $(ran)"; echo '// x' >> "$B/native_add/lib/native_add.dart"; say "- E12 B, other lib file edited: $(ran)"
echo 'const flag = 2; // edited' > "$B/native_add/lib/src/flag.dart"; say "- E12 B, imported lib file edited: $(ran)"; echo 'const flag = 3;' > "$B/native_add/lib/src/flag.dart"; say "- E12 B, imported lib file edited again: $(ran)"
(cd "$B"; $BZ test //... 2>&1 | grep Executed | sed 's/^/- B after the edits: /' | tee -a "$GITHUB_STEP_SUMMARY"; $BZ shutdown); (cd "$A"; $BZ shutdown)
