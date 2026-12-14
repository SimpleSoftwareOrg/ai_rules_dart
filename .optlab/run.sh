#!/usr/bin/env bash
# One more --//flutter:extra_dart_defines value: which build tools are built again, and what that takes. main against this branch; every build gets a value it never had, so base makes a new exec configuration each time.
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" RC="$RUNNER_TEMP/rc"
ws() { [ "$1" = base ] && echo "$BASE/rules_flutter/e2e/hello_world" || echo "$HEAD/rules_flutter/e2e/hello_world"; }
B() { local s="$1"; shift; (cd "$(ws "$s")"; bazel --output_base="$RUNNER_TEMP/ob-$s" "$@"); }
build() { # SIDE LABEL VALUE FLAGS...: seconds, actions, tool actions
  local s="$1" l="$2" v="$3" a; shift 3; a=$(python3 -c 'import time; print(time.time())')
  B "$s" build --repository_cache="$RC" --color=no --curses=no --subcommands=pretty_print "--@rules_flutter//flutter:extra_dart_defines=OPTLAB=$v" "$@" > "$OUT/$l-$s.log" 2>&1 || { grep -v '^SUBCOMMAND' "$OUT/$l-$s.log" | tail -60; return 1; }
  python3 - "$a" "$l" "$s" "$OUT/$l-$s.log" "$OUT/times.tsv" <<'P'
import re, sys, time, collections
a, l, s, log, out = sys.argv[1:]; sec = time.time() - float(a); t = open(log, errors="replace").read()
m = re.findall(r"^(?:SUBCOMMAND|# Configuration|# )?.*Mnemonic:? ?(\S+)", t, re.M); tool = len(re.findall(r"^SUBCOMMAND.*\[for tool\]|^SUBCOMMAND.*", t, re.M)); ft = len(re.findall(r"^SUBCOMMAND.*for tool", t, re.M))
p = re.search(r"INFO: (\d+) process.*", t); cfg = len(set(re.findall(r"bazel-out/([\w.-]*exec[\w-]*)/", t)))
row = [l, s, "%.2f" % sec, str(tool), str(ft)]; print("\t".join(row), "|", p.group(0) if p else "", "| exec directories named:", cfg); open(out, "a").write("\t".join(row) + "\n")
P
}
first() { for s in base head; do build $s first-$1 first "${@:2}"; done; }
pairs() { # KIND N FLAGS
  local k="$1" n="$2" i o; shift 2
  for i in $(seq 1 "$n"); do o="base head"; [ $((i % 2)) = 0 ] && o="head base"; for s in $o; do build "$s" "$k$i" "v$i" "$@"; done; done
  python3 - "$OUT/times.tsv" "$k" <<'P'
import re, statistics as st, sys
r = [l.rstrip("\n").split("\t") for l in open(sys.argv[1])]; g = lambda s, i: [float(x[i]) for x in r if re.fullmatch(sys.argv[2] + r"\d+", x[0]) and x[1] == s]
a, b = g("base", 2), g("head", 2)
print("%s: base %.2f s (%.2f-%.2f), head %.2f s (%.2f-%.2f), head faster in %d of %d; actions %d -> %d, for tools %d -> %d" % (sys.argv[2], st.median(a), min(a), max(a), st.median(b), min(b), max(b), sum(y < x for x, y in zip(a, b)), len(a), st.median(g("base", 3)), st.median(g("head", 3)), st.median(g("base", 4)), st.median(g("head", 4))))
P
  grep '^SUBCOMMAND.*for tool' "$OUT/${k}1-base.log" | sed 's/.*\[action .//; s/\[for tool\].*//' | cut -c1-110 | sort | uniq -c | sort -rn | sed -n 1,25p
}
same() { for s in base head; do (cd "$(ws $s)/bazel-bin"; find -L . -path '*hello_world_linux*' -type f | grep -v -E 'runfiles|\.params' | LC_ALL=C sort | xargs sha256sum) > "$OUT/same-$1-$s.txt"; done; diff "$OUT/same-$1-base.txt" "$OUT/same-$1-head.txt" && echo "$1: $(wc -l < "$OUT/same-$1-base.txt") files of the app identical"; }
dbg_first() { first dbg -c dbg //:hello_world_linux; }
dbg_pairs() { pairs dbg 8 -c dbg //:hello_world_linux; same dbg; }
opt_first() { first opt -c opt //:hello_world_linux; }
opt_pairs() { pairs opt 8 -c opt //:hello_world_linux; same opt; }
ios() { # analysis only: the actions of the simulator app under two values, by whether the output path is the same
  for s in base head; do
    cp -R "$(ws $s)/../ios_pods/linux_analysis" "$(ws $s)/"; grep linux_analysis "$(ws $s)/../ios_pods/.bazelrc" >> "$(ws $s)/.bazelrc"
    for v in a b; do B $s aquery --repository_cache="$RC" -c dbg --config=linux_analysis "--@rules_flutter//flutter:extra_dart_defines=OPTLAB=$v" --output=jsonproto 'deps(//:hello_world_ios)' > "$OUT/ios-$s-$v.json" 2> "$OUT/ios-$s-$v.log" || { tail -40 "$OUT/ios-$s-$v.log"; return 1; }; done
    python3 - "$OUT/ios-$s-a.json" "$OUT/ios-$s-b.json" "$s" <<'P'
import collections, json, sys
def load(p):
    d = json.load(open(p)); frag = {f["id"]: f for f in d["pathFragments"]}; art = {a["id"]: a["pathFragmentId"] for a in d["artifacts"]}
    def path(i):
        x = []
        while i: x.append(frag[i]["label"]); i = frag[i].get("parentId")
        return "/".join(reversed(x))
    return {path(art[a["outputIds"][0]]): a["mnemonic"] for a in d["actions"] if a.get("outputIds")}
a, b = load(sys.argv[1]), load(sys.argv[2]); ex = lambda m: {k: v for k, v in m.items() if "-exec" in k.split("/")[1]}
new = {k: v for k, v in ex(b).items() if k not in a}
print(sys.argv[3], "iOS simulator app: %d actions, %d of them for tools; with another define %d tool actions are new:" % (len(b), len(ex(b)), len(new)), dict(collections.Counter(new.values()).most_common(14)))
P
    rm -f "$OUT"/ios-$s-?.json
  done
}
tests() { (cd "$HEAD/rules_flutter"; last 12 bazel --output_base="$RUNNER_TEMP/ob-t" test --repository_cache="$RC" --color=no --curses=no --build_tests_only //flutter/tests:all); }
tests_dart() { (cd "$HEAD/rules_dart"; last 12 bazel --output_base="$RUNNER_TEMP/ob-td" test --repository_cache="$RC" --color=no --curses=no --build_tests_only //dart/tests:all); }
section dbg_first dbg_first
section dbg_pairs dbg_pairs dbg_first
section opt_first opt_first
section opt_pairs opt_pairs opt_first
section ios ios
section tests_flutter tests
section tests_dart tests_dart
finish
