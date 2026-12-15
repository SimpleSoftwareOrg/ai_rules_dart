# Helpers of lane L3: source it. Two workspaces ($T/ga on $BASE, $T/gb on $HEAD) of the same generated graph.
T="$RUNNER_TEMP"; OUT="$GITHUB_WORKSPACE/optlab-out"; SUM="$GITHUB_STEP_SUMMARY"
# setup-bazel puts every workspace of the job in one output base: an A/B needs one per workspace.
sed -i.bak "/output_base/d" ~/.bazelrc
bench() { (cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/.bazelversion"; cd "$HEAD/rules_dart/tools" && bazel --max_idle_secs=30 --output_base="$T/tool-ob" run --ui_event_filters=-info,-debug //perf:bench -- "$@"); }
gen() { local out=$1 repo=$2; shift 2; bench generate "$@" --out="$out" --repo="$repo"; }
timing_flags=(--worker_extra_flag=DartKernel=--worker-timing --worker_extra_flag=DartKernelBig=--worker-timing --worker_extra_flag=DartKernelLink=--worker-timing)
# Per-mnemonic totals of a Bazel profile.
prof() { python3 - "$1" <<'PY'
import gzip, json, sys, collections
p = sys.argv[1]
d = json.load(gzip.open(p) if p.endswith("gz") else open(p))
n = collections.Counter(); t = collections.Counter(); cat = collections.Counter()
for e in d["traceEvents"]:
    if e.get("ph") != "X": continue
    cat[e.get("cat")] += e.get("dur", 0)
    if e.get("cat") == "action processing":
        m = e.get("args", {}).get("mnemonic", "?"); n[m] += 1; t[m] += e["dur"]
print("| mnemonic | count | total s | mean ms |\n|---|---|---|---|")
for m, u in t.most_common(25): print(f"| {m} | {n[m]} | {u/1e6:.2f} | {u/1e3/n[m]:.1f} |")
print("\ncategories:", ", ".join(f"{c}={u/1e6:.1f}s" for c, u in cat.most_common(18)))
PY
}
# Sums of the phases of the worker timing lines of an output base.
phases() { python3 - "$@" <<'PY'
import glob, re, sys, collections
for tool in ("module_compiler", "kernel_link"):
    S = collections.Counter(); N = 0; F = collections.Counter(); tot = []
    for f in glob.glob(sys.argv[1] + "/bazel-workers/*.log"):
        for line in open(f, errors="replace"):
            if not line.startswith(tool + ": timing"): continue
            N += 1
            body = line.split(" reason=")[0]
            for k, v in re.findall(r" (\w+)=(\d+)ms", body): S[k] += int(v)
            for k, v in re.findall(r" (\w+)=(\d+)(?= |$)", body): F[k] += int(v)
            tot.append(int(re.search(r"total=(\d+)ms", body).group(1)))
    tot.sort()
    print(f"\n{tool}: {N} requests, median {tot[len(tot)//2] if tot else 0} ms, max {tot[-1] if tot else 0} ms")
    print("  phases ms:", dict(S.most_common())); print("  facts:", dict(F.most_common()))
PY
}

# The named tests decide; the repository's lint baseline is reported beside them.
tests() {
  bz test --build_tests_only --output_groups=-dart_analyze,-dart_format "$@" || return 1
  grep '^Executed\|FAILED' "$LAST" | tee -a "$SUM"
  bazel build --keep_going --aspects=//dart:analyze.bzl%dart_analyze --output_groups=dart_analyze,dart_format "$@" > "$OUT/logs/lint.log" 2>&1 || true
  { grep '^baseline:\|not formatted\|reformat' "$OUT/logs/lint.log" || echo "lint and format: nothing over the baseline"; } | sort -u | tee -a "$SUM"
}
# One experiment of a bundled job: its failure is reported and does not stop the next one. `sections` ends the job.
SECTIONS=()
section() {
  local n=$1 f=$2 s=$SECONDS rc; echo "## $n" | tee -a "$SUM"; set +e
  (set -euo pipefail; "$f") 2>&1 | tee "$OUT/logs/section-$f.log"; rc=${PIPESTATUS[0]}; set -e
  SECTIONS+=("| $n | $([ $rc = 0 ] && echo ok || echo "FAILED ($rc)") | $((SECONDS-s)) s |"); echo "section $n ended with $rc" | tee -a "$SUM"
}
sections() { { echo "## verdict of each experiment"; echo "| section | result | time |"; echo "|---|---|---|"; printf '%s\n' "${SECTIONS[@]}"; } | tee -a "$SUM"; [ ${#DEAD[@]} = 0 ] || echo "variants that do not build: ${DEAD[*]}" | tee -a "$SUM"; [ ${#DEAD[@]} = 0 ] && ! printf '%s\n' "${SECTIONS[@]}" | grep -q FAILED; }
edit() { echo "cd $1 && python3 -c \"import re,time;p='l0/p0_0/lib/x.dart';s=open(p).read();s=re.sub(r'(int f\\(int x\\) \\{)( /\\*e\\d+\\*/ print\\(\\d+\\);)?',lambda m:m.group(1)+' /*e%d*/ print(%d);'%(time.time_ns(),time.time_ns()),s,count=1);open(p,'w').write(s)\""; }
# Digests of every file Bazel built below DIR... of a workspace, into FILE. The targets are built in a transitioned
# configuration, so the directory comes from cquery, not from `bazel info bazel-bin`. Too few files is a failure: an
# empty comparison proves nothing.
digests() { # file, least number of files, workspace, target, "flags", dir...
  local out=$1 least=$2 ws=$3 target=$4 flags=$5 f root; shift 5; rm -f "$out"
  f=$(cd "$ws" && bazel cquery "$target" $flags --output=files 2>"$OUT/logs/cquery.log" | grep '^bazel-out/' | sed -n 1p) && [ -n "$f" ] || { tail -100 "$OUT/logs/cquery.log"; return 1; }
  root=$(cd "$ws" && bazel info execution_root 2>/dev/null) || return 1
  (cd "$root/${f%%/bin/*}/bin" && find "$@" -type f ! -path '*.runfiles/*' ! -name '*.params' ! -name '*runfiles_manifest' ! -name MANIFEST | sort | xargs -d '\n' sha256sum > "$out") || return 1
  local n; n=$(wc -l < "$out"); echo "  $ws: ${f%%/bin/*}, $n files"; [ "$n" -ge "$least" ] || { echo "only $n files to compare, expected $least"; return 1; }
}
mkdir -p "$OUT/logs"; LAST=
# Bazel with its whole output in optlab-out/logs: the last line on success, the last 100 on failure.
bz() { LAST="$OUT/logs/$(date +%H%M%S)-$RANDOM-$1.log"; if bazel "$@" > "$LAST" 2>&1; then tail -1 "$LAST"; else local rc=$?; echo "bazel $* failed with $rc in $PWD, last 100 lines:"; tail -100 "$LAST"; return $rc; fi; }
# Variants. `arm NAME REPO FLAGS...` generates and builds one once, untimed; one that fails is reported and left out.
ALIVE=(); DEAD=()
arm() { local v=$1 r=$2; shift 2; local rc; set +e; (set -euo pipefail; gen "$T/$v" "$r" "$@" > "$OUT/logs/gen-$v.log" 2>&1 || { tail -100 "$OUT/logs/gen-$v.log"; exit 1; }; cd "$T/$v"; bz build //tests:all "${timing_flags[@]}"); rc=$?; set -e
  if [ $rc = 0 ]; then ALIVE+=("$v"); else DEAD+=("$v"); echo "variant $v does not build: left out" | tee -a "$SUM"; fi; }
alive() { local v; for v in "$@"; do case " ${ALIVE[*]} " in *" $v "*) echo "$v";; esac; done; }
need() { local v; for v in "$@"; do [ -n "$(alive "$v")" ] || { echo "variant $v is missing"; return 1; }; done; }
