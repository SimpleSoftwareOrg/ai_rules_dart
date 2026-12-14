#!/usr/bin/env bash
# E9: the new generation of the Dart heap (default 16 MB per semi-space). 0 = main, 1 = 32 MB, 2 = 64 MB, for the module compiler's worker; and 64 MB for gen_kernel itself.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
AB="python3 $AB"; DEF=--@rules_dart//dart:extra_dart_defines
V1="$T/v1"; git -C "$HEAD" worktree add --detach "$V1" HEAD >/dev/null; sed -i 's/new_gen_semi_max_size=64/new_gen_semi_max_size=32/' "$V1/rules_dart/dart/private/dart_kernel.bzl"; grep -c "semi_max_size=32" "$V1/rules_dart/dart/private/dart_kernel.bzl"
gen "$T/g0" "$BASE" --libraries=600 --lines=150000 --package-test --binary; gen "$T/g1" "$V1" --libraries=600 --lines=150000 --package-test --binary; gen "$T/g2" "$HEAD" --libraries=600 --lines=150000 --package-test --binary
for v in 0 1 2; do (cd "$T/g$v"; bazel build //tests:all "${timing_flags[@]}" 2>&1 | tail -2); done
cd "$GITHUB_WORKSPACE"
all() { echo "cd $T/g$1 && bazel build //tests:all $DEF=N=\$(date +%s%N) ${timing_flags[*]}"; }
$AB --name modules_warm_16_64 --pairs 6 --a "$(all 0)" --b "$(all 2)"
$AB --name modules_warm_16_32 --pairs 5 --a "$(all 0)" --b "$(all 1)"
for v in 0 1 2; do { echo "### phases of arm $v"; echo '```'; phases "$(cd "$T/g$v"; bazel info output_base 2>/dev/null)"; echo "worker RSS kB:"; for p in $(pgrep -f module_compiler); do case "$(readlink /proc/$p/cwd)" in "$(cd "$T/g$v"; bazel info execution_root 2>/dev/null)"*) awk '/VmRSS|VmHWM/{printf "%s%s ",$1,$2}' /proc/$p/status;; esac; done; echo; echo '```'; } | tee -a "$SUM"; done
cold() { echo "cd $T/g$1 && bazel shutdown"; }
$AB --name modules_cold_worker_16_64 --pairs 5 --warmup 0 --prep-a "$(cold 0)" --prep-b "$(cold 2)" --a "$(all 0)" --b "$(all 2)"
# the same outputs
for v in 0 2; do (cd "$T/g$v"; bazel build //tests:all $DEF=N=7 2>&1 | tail -1; cd "$(bazel info bazel-bin $DEF=N=7 2>/dev/null)"; find -L l* tests -type f \( -path '*.kmod/*' -o -path '*.outline/*' -o -name '*.dill' \) | sort | xargs sha256sum > "$T/sums$v"); done
diff "$T/sums0" "$T/sums2" > "$T/sumdiff" && echo "outputs: identical, $(wc -l < "$T/sums0") files" | tee -a "$SUM" || { echo "outputs differ: $(wc -l < "$T/sumdiff")" | tee -a "$SUM"; head -20 "$T/sumdiff"; }
for v in 1 2; do (cd "$T/g$v"; bazel shutdown); done
# gen_kernel of the whole program, as the compile wrapper runs it
cd "$T/g0"; bazel build //bin:exe_src 2>&1 | tail -1; bazel aquery 'mnemonic("DartCompile.*|DartKernel.*", //bin:exe_src)' --output=jsonproto --include_param_files > "$T/aq" 2>/dev/null
python3 - "$T" "$(bazel info execution_root 2>/dev/null)" <<'PY'
import json,shlex,sys
T,root=sys.argv[1:]; d=json.load(open(T+"/aq"))
a=[a for a in d["actions"] if "--gen-kernel" in a["arguments"]][0]; args=a["arguments"]; rt=args[args.index("--gen-kernel")+1]
al=[]
for x in args:
    pf=[p for p in a.get("paramFiles",[]) if x.lstrip("@")==p["execPath"]]
    al+=pf[0]["arguments"] if pf and not x.startswith("--input") else [x]
i=next(i for i,x in enumerate(al) if "gen_kernel_aot" in x); g=al[i:]; o=g.index("-o")+1
for n,f in (("16",[]),("64",["--new_gen_semi_max_size=64"])):
    h=list(g); h[o]=f"{T}/k{n}.dill"
    open(f"{T}/k{n}.sh","w").write(f"cd {root}\nexport HOME={T}/h\nexec {shlex.join([rt]+f+h)}\n")
print(shlex.join(g)[:500])
PY
mkdir -p "$T/h"; cd "$GITHUB_WORKSPACE"; for n in 16 64; do /usr/bin/time -v bash "$T/k$n.sh" 2>&1 | grep -E "Maximum resident|Elapsed" | sed "s/^/gen_kernel $n MB: /" | tee -a "$SUM"; done
cmp "$T/k16.dill" "$T/k64.dill" && echo "gen_kernel outputs identical, $(stat -c %s "$T/k16.dill") bytes" | tee -a "$SUM"
$AB --name gen_kernel_16_64 --pairs 10 --a "bash $T/k16.sh" --b "bash $T/k64.sh"
cd "$HEAD/rules_dart"; bazel test //dart/tests:kernel_test 2>&1 | tail -5 | tee -a "$SUM"
