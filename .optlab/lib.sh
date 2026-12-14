# Helpers of the L1 experiments. Workspaces live in $RUNNER_TEMP/ws/<name>, one server each, one shared disk cache for set-up.
export OUT="$GITHUB_WORKSPACE/optlab-out" WS="$RUNNER_TEMP/ws"; mkdir -p "$WS" "$OUT"
# setup-bazel writes one `startup --output_base` into ~/.bazelrc: without a base of its own every workspace would stop the other's server.
cat > "$RUNNER_TEMP/bzl" <<'W'
#!/usr/bin/env bash
d=$PWD; while [ ! -e "$d/MODULE.bazel" ]; do d=$(dirname "$d"); done
exec bazel --output_user_root="$RUNNER_TEMP/bz" --output_base="$RUNNER_TEMP/ob/$(echo "$d" | md5sum | cut -c1-12)" "$@"
W
chmod +x "$RUNNER_TEMP/bzl"; BZ="$RUNNER_TEMP/bzl"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
tree() { git -C "$HEAD" worktree add -q --detach "$RUNNER_TEMP/v/$1" "$2"; }      # tree NAME COMMIT: a variant of the rules
ws() { local n=$1 v=$2; shift 2; python3 "$HEAD/.optlab/gen.py" "$WS/$n" "$v/rules_dart" "$@"; }
fresh_heap() { (cd "$WS/$1"; $BZ shutdown; $BZ build --nobuild ${2:-//...} >/dev/null 2>&1; say "- heap after gc, fresh server, $1: $($BZ info used-heap-size-after-gc 2>/dev/null)"; $BZ shutdown); }
heap() { (cd "$WS/$1" && $BZ info used-heap-size-after-gc 2>/dev/null); }
analyze() { echo "cd $WS/$1 && $BZ build --nobuild --define=n=\$RANDOM\$RANDOM ${2:-//...}"; }
prof() { (cd "$WS/$1" && $BZ build --nobuild --define=p=1 --starlark_cpu_profile="$OUT/$1.pprof.gz" --profile="$OUT/$1.trace.gz" "${2:-//...}" >/dev/null 2>&1
  { echo "#### Starlark CPU, $1"; echo '```'; go tool pprof -top -nodecount="${3:-25}" "$OUT/$1.pprof.gz" 2>/dev/null; echo '```'; } | tee -a "$GITHUB_STEP_SUMMARY"); }
# cpu NAME CMD: runs CMD, prints wall and whole-machine busy CPU seconds (server, workers and spawns included).
cpu() { python3 - "$1" "$2" <<'P' | tee -a "$GITHUB_STEP_SUMMARY"
import subprocess, sys, time
def busy():
    v = [int(x) for x in open("/proc/stat").readline().split()[1:]]; return (sum(v[:3]) + sum(v[5:8])) / 100
b = busy(); t = time.time(); r = subprocess.run(["bash", "-c", sys.argv[2]], capture_output=True, text=True)
w = time.time() - t; c = busy() - b; print(f"- {sys.argv[1]}: wall {w:.1f} s, machine CPU {c:.1f} s, exit {r.returncode}; " + " ".join(l for l in r.stderr.split("\n") if "processes" in l or "total action" in l)[:300])
if r.returncode: print(r.stderr[-3000:]); sys.exit(1)
P
}
