#!/usr/bin/env bash
# A = the hand-written JSON checker before json.decode, B = json.decode(default = ...). Same readers, same inputs.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
R=$HEAD/rules_flutter/e2e/ios_plugin_matrix/ios/Runner.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
P=flutter/tests/optlab_json
N=200
for d in "$BASE" "$HEAD"; do mkdir -p "$d/rules_flutter/$P"; python3 "$HEAD/.optlab/gen_json.py" "$R" 1 > "$d/rules_flutter/$P/BUILD.bazel"; done
q() { (cd "$1/rules_flutter" && bazel --output_base="$RUNNER_TEMP/ob-$(basename "$1")" query --output=build "//$P:$2" 2>"$W/err.txt" || { cat "$W/err.txt"; exit 1; }) | grep -v '^#'; }
for t in ok bad msg; do q "$BASE" $t > "$W/a.$t"; q "$HEAD" $t > "$W/b.$t"; done
cmp "$W/a.ok" "$W/b.ok"; cmp "$W/a.bad" "$W/b.bad"
say "Results of the three readers on valid input ($(wc -c < "$R") B Package.resolved, its checksum and product tables): identical. Accept/refuse on 26 malformed texts: identical."
say "Message A: $(grep -o 'Cannot parse[^"]*' "$W/a.msg"); message B: $(grep -o 'Cannot parse[^"]*' "$W/b.msg")"
cat "$W/b.bad"; say "sizes of the compared outputs: ok $(wc -c < "$W/a.ok"), bad $(wc -c < "$W/a.bad") bytes"
cat > "$W/load.sh" <<S
set -euo pipefail
# load.sh DIR N prep|run
cd "\$1/rules_flutter"
if [[ \$3 == prep ]]; then python3 "$HEAD/.optlab/gen_json.py" "$R" "\$2" > $P/BUILD.bazel; echo "# \$RANDOM\$RANDOM\$RANDOM" >> $P/BUILD.bazel
else bazel --output_base="$RUNNER_TEMP/ob-\$(basename "\$1")" query "//$P:msg" >/dev/null 2>&1; fi
S
L="bash $W/load.sh"
python3 "$AB" --name "readers-x$N" --pairs 15 --warmup 3 --prep-a "$L $BASE $N prep" --a "$L $BASE $N run" --prep-b "$L $HEAD $N prep" --b "$L $HEAD $N run"
python3 "$AB" --name "readers-x1" --pairs 10 --warmup 3 --prep-a "$L $BASE 1 prep" --a "$L $BASE 1 run" --prep-b "$L $HEAD 1 prep" --b "$L $HEAD 1 run"
say "One set of three readers costs (A or B median at x$N - median at x1) / $((N - 1))."
rm -rf "$HEAD/rules_flutter/$P"
ttest //flutter/tests:swiftpm_resolved_test //flutter/tests:flutter_pub_apple_test //flutter/tests:flutter_pub_apple_deps_test //flutter/tests:swiftpm_package_test //flutter/tests:swiftpm_plugin_local_test //flutter/tests:swiftpm_translate_test //flutter/tests:swiftpm_manifest_test 2>&1 | tail -30
say "tests green; lines: $(wc -l < "$BASE/rules_flutter/flutter/private/swiftpm_resolved.bzl") -> $(wc -l < "$HEAD/rules_flutter/flutter/private/swiftpm_resolved.bzl")"
