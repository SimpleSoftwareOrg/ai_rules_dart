#!/usr/bin/env bash
# swiftpm_pin of e2e/ios_plugin_matrix. A = `swift package resolve`, then `show-dependencies`. B = only the latter, which resolves itself.
set -euo pipefail
W="$RUNNER_TEMP/w"; mkdir -p "$W"; OUT="$GITHUB_WORKSPACE/optlab-out"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(swift --version 2>/dev/null | sed -n 1p)"
git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$W/flutter"; export PATH="$W/flutter/bin:$PATH"
flutter config --no-analytics --enable-swift-package-manager > "$W/f.log" 2>&1 || { tail -100 "$W/f.log"; exit 1; }
for s in "$BASE a" "$HEAD b"; do set -- $s
  (cd "$1/rules_flutter/e2e/ios_plugin_matrix" && { flutter pub get > "$W/get.log" 2>&1 || { tail -100 "$W/get.log"; exit 1; }; }
   bazel --output_base="$RUNNER_TEMP/ob-$2" run --repository_cache="$RUNNER_TEMP/rc" --script_path="$W/pin-$2" //:swiftpm_pin > "$W/build.log" 2>&1 || { tail -100 "$W/build.log"; exit 1; })
done
SC="$HOME/Library/Caches/org.swift.swiftpm"
pin() { echo "$W/pin-$1 --cache-dir $W/c$1 --out optlab_model.json"; }
M=rules_flutter/e2e/ios_plugin_matrix/optlab_model.json
# untimed, from nothing: neither our cache nor SwiftPM's
for s in a b; do rm -rf "$SC" "$W/c$s"; t0=$(date +%s); $(pin $s) > "$OUT/cold-$s.log" 2>&1 || { say "cold $s failed"; tail -100 "$OUT/cold-$s.log"; exit 1; }; say "from nothing, $s: $(( $(date +%s) - t0 )) s"; tail -4 "$OUT/cold-$s.log"; done
cmp "$BASE/$M" "$HEAD/$M"; say "models byte-identical after a run from nothing: $(stat -f %z "$HEAD/$M") bytes"
diff <(cd "$BASE/rules_flutter/e2e/ios_plugin_matrix/ios" && find . -name Package.resolved -exec shasum {} +) <(cd "$HEAD/rules_flutter/e2e/ios_plugin_matrix/ios" && find . -name Package.resolved -exec shasum {} +) && say "every Package.resolved equal"
# the steps by hand
G="$BASE/rules_flutter/e2e/ios_plugin_matrix/ios/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage"
for i in 1 2 3; do python3 - "$G" "$W/ca/scratch" <<'P' | tee -a "$GITHUB_STEP_SUMMARY"
import subprocess, sys, time
g, s = sys.argv[1:]; r = []
for n, c in (("version", ["swift", "--version"]), ("resolve", ["swift", "package", "--package-path", g, "--scratch-path", s, "resolve"]), ("show-dependencies", ["swift", "package", "--package-path", g, "--scratch-path", s, "show-dependencies", "--format", "json"])):
    t = time.time(); subprocess.run(c, check=True, capture_output=True); r.append(f"{n} {time.time() - t:.2f} s")
print("steps: " + ", ".join(r))
P
done
python3 "$AB" --name "nothing stale" --pairs 10 --a "$(pin a)" --b "$(pin b)"
python3 "$AB" --name "checkouts gone, evaluations and SwiftPM cache filled" --pairs 6 --warmup 0 --prep-a "rm -rf $W/ca/scratch" --a "$(pin a)" --prep-b "rm -rf $W/cb/scratch" --b "$(pin b)"
cmp "$BASE/$M" "$HEAD/$M"; say "models still byte-identical"
# refusals: a revision that does not exist, and a Package.resolved without one package
for s in "$BASE a" "$HEAD b"; do set -- $s; P=$(find "$1/rules_flutter/e2e/ios_plugin_matrix/ios" -path '*swiftpm/Package.resolved' | sed -n 1p); cp "$P" "$W/keep"
  for k in revision missing; do python3 - "$W/keep" "$P" $k <<'P'
import json, sys
d = json.load(open(sys.argv[1]))
if sys.argv[3] == "revision": d["pins"][0]["state"]["revision"] = "0" * 40
else: d["pins"].pop()
json.dump(d, open(sys.argv[2], "w"), indent=2)
P
  rm -rf "$W/c$2/scratch"; rc=0; $(pin $2) > "$OUT/$k-$2.log" 2>&1 || rc=$?; say "$k, $2: exit code $rc: $(grep -v resolving "$OUT/$k-$2.log" | tr '\n' ' ' | sed "s#$W##g" | cut -c1-500)"; done
  cp "$W/keep" "$P"; done
cd "$HEAD/rules_flutter"; bazel test --output_groups=-dart_analyze,-dart_format --test_output=errors //tools/swiftpm_pin/... > "$OUT/test.log" 2>&1 || { tail -100 "$OUT/test.log"; exit 1; }
say "$(grep -E '^Executed|FAILED|PASSED' "$OUT/test.log" | tr '\n' ';')"
