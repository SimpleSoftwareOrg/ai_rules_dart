#!/usr/bin/env bash
# iOS integration test on a simulator: the app handed over as an .app directory (app_test) against an .ipa that the runner unpacks (app_test_zip). One server, both targets after the same edit, alternating order.
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" L="$HEAD/.optlab" E="$HEAD/rules_flutter/e2e/integration_ios"
echo "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')" | tee -a "$GITHUB_STEP_SUMMARY"
B() { (cd "$E"; bazel --output_base="$RUNNER_TEMP/ob" "$@" --color=no --curses=no --incompatible_exclude_starlark_flags_from_exec_config --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 '--host_per_file_copt=.*/(abseil-cpp|rules_swift|protobuf|nlohmann_json|upb|zlib)[^/]*/.*[.](cc|cpp|c)$@-O0,-g0'); } # a short first build; as dart/consumer.bazelrc, or the transition's flag builds every tool again
quiet() { local f="$OUT/$1.log"; shift; "$@" > "$f" 2>&1 || { grep -nE 'ERROR|error:|FAIL' "$f" | sed -n 1,20p; tail -80 "$f"; return 1; }; }
now() { python3 -c 'import time; print(time.time())'; }
first() { # what the second configuration costs is the second build
  for t in app_test_zip app_test; do
    quiet "first-$t" B build "//:$t" --profile="$OUT/first-$t.json.gz" --verbose_failures; echo "### first build of $t after the one before"; grep -E 'Elapsed|processes' "$OUT/first-$t.log"; python3 "$L/prof.py" "$OUT/first-$t.json.gz" "first $t" 25
  done
  (cd "$E"; ls -d bazel-out/*/ ; du -sh bazel-out/*/bin/__app_test*ios* 2>/dev/null | head)
}
one() { # TARGET LABEL FLAGS...: seconds and the steps
  local t="$1" label="$2" a; shift 2; a=$(now)
  quiet "$label-$t" B test "//:$t" --test_output=all --profile="$OUT/$label-$t.json.gz" "$@"
  python3 - "$a" "$label" "$t" "$OUT/$label-$t.log" "$OUT/steps.tsv" <<'P'
import re, sys, time
a, label, t, log, out = sys.argv[1:]; s = time.time() - float(a)
steps = re.findall(r"^OPTLAB (\S+) (\d+)", open(log, errors="replace").read(), re.M); steps = [x for x in steps if x[0] != "connected-at"]
row = [label, t, "%.2f" % s] + ["%s=%s" % x for x in steps]; print("\t".join(row)); open(out, "a").write("\t".join(row) + "\n")
P
}
warm() { one app_test_zip warm; one app_test warm; }
pairs() { # KIND N
  local i t ts; for i in $(seq 1 "$2"); do
    if [ "$1" = edit ]; then printf '\nconst int optlabEdit%s = %s;\n' "$i" "$i" >> "$E/lib/main.dart"; fi
    ts="app_test_zip app_test"; [ $((i % 2)) = 0 ] && ts="app_test app_test_zip"
    for t in $ts; do one "$t" "$1$i" --nocache_test_results; done
  done
  python3 - "$OUT/steps.tsv" "$1" <<'P'
import collections, statistics as st, sys
d = collections.defaultdict(lambda: collections.defaultdict(list))
for l in open(sys.argv[1]):
    f = l.rstrip("\n").split("\t")
    if f[0].startswith(sys.argv[2]):
        d["bazel test, s"][f[1]].append(float(f[2]))
        seen = collections.Counter()
        for x in f[3:]: k, v = x.split("="); seen[k] += int(v)
        for k, v in seen.items(): d[k][f[1]].append(v)
for k, v in d.items():
    a, b = v["app_test_zip"], v["app_test"]
    if len(a) == len(b) and a: print("%-16s zip %9.2f (%.2f-%.2f)  directory %9.2f (%.2f-%.2f)  directory less in %d of %d" % (k, st.median(a), min(a), max(a), st.median(b), min(b), max(b), sum(y < x for x, y in zip(a, b)), len(a)))
P
}
edits() { pairs edit 6; for t in app_test_zip app_test; do python3 "$L/prof.py" "$OUT/edit6-$t.json.gz" "edit $t" 30; done; }
rerun() { pairs rerun 6; }
unit() { git -C "$HEAD" worktree add --detach "$RUNNER_TEMP/clean" 350a8feda; git -C "$RUNNER_TEMP/clean" apply "$HEAD/.optlab/stage.patch"; cd "$RUNNER_TEMP/clean/rules_flutter"; last 15 bazel --output_base="$RUNNER_TEMP/ob2" test --color=no --curses=no //flutter/tests:ios_integration_test_test //flutter/private/tools:flutter_integration_test_ios_test; }
section first first
section warm warm first
section edits edits warm
section rerun rerun warm
section unit unit
finish
