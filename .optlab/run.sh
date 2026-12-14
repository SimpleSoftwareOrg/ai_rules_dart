#!/usr/bin/env bash
# Bundle 1, compile side, against main in one job: E7 carried outlines (digest from the index, copied by the kernel); E8 one pass over the carried modules, linker gathers small writes; E9 new generation of 64 MB.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
declare -A SHA=([e7]=e65ea55b4c9b0a999b0ecc458b5d4ec6f5253638 [e8]=1034770d6fa2153734e7c24981e14a2e69cb6a78 [e9]=945ab99558d9dc1a96029976e7d0934b503c0472)
ARMS="main e7 e8 e9"; AB="python3 $AB"; DEF=--@rules_dart//dart:extra_dart_defines
echo 'startup --host_jvm_args=-Xmx1200m' >> ~/.bazelrc
declare -A REPO=([main]="$BASE")
for v in e7 e8 e9; do git -C "$HEAD" worktree add --detach "$T/r-$v" "${SHA[$v]}" >/dev/null; REPO[$v]="$T/r-$v"; done
for v in $ARMS; do gen "$T/$v" "${REPO[$v]}" --libraries=600 --lines=150000 --package-test --binary; (cd "$T/$v"; bazel build //tests:all "${timing_flags[@]}" 2>&1 | tail -2); done
cd "$GITHUB_WORKSPACE"
all() { echo "cd $T/$1 && bazel build //tests:all $DEF=N=\$(date +%s%N) ${timing_flags[*]}"; }
modules() {
  python3 "$HEAD/.optlab/abn.py" modules_warm 6 1 "main=$(all main)" "e7=$(all e7)" "e8=$(all e8)" "e9=$(all e9)"; free -m
  for v in $ARMS; do { echo "### phases of $v, every request since the start"; echo '```'; phases "$(cd "$T/$v"; bazel info output_base 2>/dev/null)"
    r=$(cd "$T/$v"; bazel info execution_root 2>/dev/null); echo "module workers, peak RSS kB:"; for p in $(pgrep -f 'module_compiler.*aot' || true); do case "$(readlink "/proc/$p/cwd" || true)" in "$r"*) awk '/VmHWM/{printf "%s ",$2}' "/proc/$p/status";; esac; done; echo; echo '```'; } | tee -a "$SUM"; done
}
outputs() {
  for v in $ARMS; do (cd "$T/$v"; bazel build //tests:all $DEF=N=7 2>&1 | tail -1; cd "$(bazel info bazel-bin $DEF=N=7 2>/dev/null)"; find -L l* tests -type f \( -path '*.kmod/*' -o -path '*.outline/*' -o -path '*.koutline/*' -o -name '*.dill' -o -name 'index.json' -o -name '*unused*' \) | sort | xargs sha256sum > "$T/sums-$v"); done
  for v in e7 e8 e9; do if cmp -s "$T/sums-main" "$T/sums-$v"; then echo "$v: outputs identical to main's, $(wc -l < "$T/sums-main") files"; else echo "$v: OUTPUTS DIFFER in $(diff "$T/sums-main" "$T/sums-$v" | grep -c '^>') files"; diff "$T/sums-main" "$T/sums-$v" | head -6; touch "$T/differ"; fi; done | tee -a "$SUM"; [ ! -e "$T/differ" ]
}
links() {
  for v in main e8; do (cd "$T/$v"; bazel build //tests:all "${timing_flags[@]}" 2>&1 | tail -1); done
  l() { echo "cd $T/$1 && bazel build //tests:all ${timing_flags[*]}"; }
  $AB --name e8_body_edit_20_links --pairs 30 --warmup 3 --prep-a "$(edit "$T/main")" --prep-b "$(edit "$T/e8")" --a "$(l main)" --b "$(l e8)"
  for v in main e8; do { echo "### linker requests of $v (last 600)"; echo '```'; mkdir -p "$T/w-$v/bazel-workers"; cat "$(cd "$T/$v"; bazel info output_base 2>/dev/null)"/bazel-workers/*KernelLink*.log | grep "kernel_link: timing" | tail -600 > "$T/w-$v/bazel-workers/l.log"; phases "$T/w-$v" | grep -A3 kernel_link; echo '```'; } | tee -a "$SUM"; done
}
genkernel() {
  for v in e7 e8 e9; do (cd "$T/$v"; bazel shutdown); done
  cd "$T/main"; bazel build //bin:exe_src 2>&1 | tail -1; bazel aquery 'mnemonic("DartCompile.*|DartKernel.*", //bin:exe_src)' --output=jsonproto --include_param_files > "$T/aq" 2>/dev/null
  python3 - "$T" "$(bazel info execution_root 2>/dev/null)" <<'PY'
import json,shlex,sys
T,root=sys.argv[1:]; d=json.load(open(T+"/aq"))
a=[a for a in d["actions"] if "--gen-kernel" in a["arguments"]][0]; args=a["arguments"]; rt=args[args.index("--gen-kernel")+1]
al=[]
for x in args:
    pf=[p for p in a.get("paramFiles",[]) if x.lstrip("@")==p["execPath"]]
    al+=pf[0]["arguments"] if pf else [x]
i=next(i for i,x in enumerate(al) if "gen_kernel_aot" in x); g=al[i:]; o=g.index("-o")+1
for n,f in (("16",[]),("64",["--new_gen_semi_max_size=64"])):
    h=list(g); h[o]=f"{T}/k{n}.dill"
    open(f"{T}/k{n}.sh","w").write(f"cd {root}\nexport HOME={T}/h\nexec {shlex.join([rt]+f+h)}\n")
print(shlex.join(g)[:400])
PY
  mkdir -p "$T/h"; cd "$GITHUB_WORKSPACE"; for n in 16 64; do /usr/bin/time -v bash "$T/k$n.sh" 2>&1 | grep -E "Maximum resident|Elapsed" | sed "s/^/gen_kernel, $n MB: /" | tee -a "$SUM"; done
  cmp "$T/k16.dill" "$T/k64.dill" && echo "gen_kernel: outputs identical, $(stat -c %s "$T/k16.dill") bytes" | tee -a "$SUM"
  $AB --name e9_gen_kernel_16_64 --pairs 10 --a "bash $T/k16.sh" --b "bash $T/k64.sh"
}
checks() { cd "$HEAD/rules_dart"; tests //dart/private/tools:module_compiler_test //dart/private/tools:module_closure_test //dart/private/tools:kernel_link_test //dart/tests:kernel_test; }
section "E7 E8 E9: warm rebuild of 671 modules" modules
section "E7 E8 E9: outputs against main" outputs
section "E8: body edit, 20 links" links
section "E9: gen_kernel of the whole program" genkernel
section "tests of the three changes together" checks
sections
