# Helpers of the L1 experiments. Workspaces live in $RUNNER_TEMP/ws/<name>, one server each, one shared disk cache for set-up.
export OUT="$GITHUB_WORKSPACE/optlab-out" WS="$RUNNER_TEMP/ws"; mkdir -p "$WS" "$OUT"
BZ="bazel --output_user_root=$RUNNER_TEMP/bz"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
tree() { git -C "$HEAD" worktree add -q --detach "$RUNNER_TEMP/v/$1" "$2"; }      # tree NAME COMMIT: a variant of the rules
ws() { local n=$1 v=$2; shift 2; python3 "$HEAD/.optlab/gen.py" "$WS/$n" "$v/rules_dart" "$@"; }
heap() { (cd "$WS/$1" && $BZ info used-heap-size-after-gc 2>/dev/null); }
analyze() { echo "cd $WS/$1 && $BZ build --nobuild --define=n=\$RANDOM\$RANDOM ${2:-//...}"; }
prof() { (cd "$WS/$1" && $BZ build --nobuild --define=p=1 --starlark_cpu_profile="$OUT/$1.pprof.gz" --profile="$OUT/$1.trace.gz" "${2:-//...}" >/dev/null 2>&1
  { echo "#### Starlark CPU, $1"; echo '```'; go tool pprof -top -nodecount="${3:-25}" "$OUT/$1.pprof.gz" 2>/dev/null; echo '```'; } | tee -a "$GITHUB_STEP_SUMMARY"); }
