#!/usr/bin/env bash
# One Dart edit of e2e/hello_world's macOS app: release (-c opt) and debug. A = main, B = the SHA-256 branch.
set -euo pipefail
W="$RUNNER_TEMP/w"; mkdir -p "$W"; OUT="$GITHUB_WORKSPACE/optlab-out"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(sysctl -n machdep.cpu.brand_string), $(xcodebuild -version | tr '\n' ' ')"
T=//:hello_world_macos
cat > "$W/edit.py" <<'P'
import pathlib, random, sys
p = pathlib.Path(sys.argv[1]) / "rules_flutter/e2e/hello_world/lib/common_widgets.dart"
s = pathlib.Path(sys.argv[1] + ".orig"); s.exists() or s.write_text(p.read_text())
t = s.read_text(); assert t.count("      text,\n") == 1
p.write_text(t.replace("      text,\n", "      '$text %d',\n" % random.randrange(10**9)))
P
cat > "$W/b.sh" <<S
set -euo pipefail
ob="$RUNNER_TEMP/ob-\$(basename "\$1")"; cd "\$1/rules_flutter/e2e/hello_world"; shift
bazel --output_base="\$ob" build --disk_cache="$RUNNER_TEMP/dc" --repository_cache="$RUNNER_TEMP/rc" "\$@" $T
S
for d in "$BASE" "$HEAD"; do for c in opt dbg; do
  t0=$(date +%s); bash "$W/b.sh" "$d" -c $c > "$OUT/first-$(basename "$d")-$c.log" 2>&1 || { tail -60 "$OUT/first-$(basename "$d")-$c.log"; exit 1; }
  say "first build $(basename "$d") $c: $(( $(date +%s) - t0 )) s"
done; done
cat > "$W/prof.py" <<'P'
import gzip, json, sys, collections
e = json.load(gzip.open(sys.argv[1]))["traceEvents"]; c = collections.defaultdict(lambda: [0, 0.0])
cp = [x for x in e if x.get("cat") == "critical path component"]
for x in e:
    if x.get("ph") == "X" and x.get("cat") == "action processing": m = x.get("args", {}).get("mnemonic", "?") ; c[m][0] += 1; c[m][1] += x["dur"] / 1e6
print(sys.argv[2]); print("actions:", ", ".join("%s x%d %.2f s" % (k, n, s) for k, (n, s) in sorted(c.items(), key=lambda i: -i[1][1])[:14]))
print("critical path:", "; ".join("%s %.2f s" % (x["name"][:90], x["dur"] / 1e6) for x in cp if x["dur"] > 10000))
P
for c in opt dbg; do
  A="bash $W/b.sh $BASE -c $c"; B="bash $W/b.sh $HEAD -c $c"
  for i in 1 2; do for d in "$BASE" "$HEAD"; do python3 "$W/edit.py" "$d"; bash "$W/b.sh" "$d" -c $c --profile="$OUT/$(basename "$d")-$c-$i.json.gz" >/dev/null 2>&1
    python3 "$W/prof.py" "$OUT/$(basename "$d")-$c-$i.json.gz" "$(basename "$d") $c run $i" | tee -a "$GITHUB_STEP_SUMMARY"; done; done
  python3 "$AB" --name "macos-$c-dart-edit" --pairs $([[ $c == opt ]] && echo 8 || echo 6) --prep-a "python3 $W/edit.py $BASE" --a "$A" --prep-b "python3 $W/edit.py $HEAD" --b "$B"
done
cd "$HEAD/rules_flutter/e2e/hello_world"
for d in "$BASE" "$HEAD"; do (cd "$d/rules_flutter/e2e/hello_world"; bazel --output_base="$RUNNER_TEMP/ob-$(basename "$d")" build --disk_cache="$RUNNER_TEMP/dc" --repository_cache="$RUNNER_TEMP/rc" -c opt $T 2>/dev/null; ls -laL bazel-bin/*.zip bazel-bin/*macho/App $(find -L bazel-bin -maxdepth 3 -name App -size +1M | head -4) 2>/dev/null | tee -a "$GITHUB_STEP_SUMMARY"); done
