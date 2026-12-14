#!/usr/bin/env bash
# E6: what the compile wrapper adds to a `gen_kernel` from sources: the directive scan before it, the read-set check after it.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
cd "$HEAD/rules_dart"
bazel test --build_tests_only //dart/private/tools:app_jit_snapshot_test //dart/private/tools:app_jit_snapshot_guard_test 2>&1 | grep -v '^\[' | tail -8 | tee -a "$SUM"
bazel shutdown
V1="$T/v1"; git -C "$HEAD" worktree add --detach "$V1" f9c5934ff8a439e5b4d4072b77a4eeaf9b40506d >/dev/null
AB="python3 $AB"; export AB
for n in 600 3000; do
for v in 0 1 2; do R=$([ $v = 0 ] && echo "$BASE" || { [ $v = 1 ] && echo "$V1" || echo "$HEAD"; }); gen "$T/g$v-$n" "$R" --libraries=$n --lines=$((n*50)) --binary
(cd "$T/g$v-$n"; bazel build //bin:exe_src --profile="$OUT/exe_src-$n-$v.gz" 2>&1 | tail -2; bazel aquery 'mnemonic("DartCompile.*|DartKernel.*", //bin:exe_src)' --output=jsonproto --include_param_files > "$T/aq$v" 2>/dev/null; prof "$OUT/exe_src-$n-$v.gz" | head -12
python3 - "$T/aq$v" "$v" "$n" "$(bazel info execution_root 2>/dev/null)" "$T" <<'PY'
import json,sys,os
f,v,n,root,T=sys.argv[1:]; d=json.load(open(f)); hit=None
for a in d["actions"]:
    if any("--gen-kernel" == x for x in a["arguments"]): hit=a
a=hit; args=list(a["arguments"]); k=args.index("--gen-kernel"); real=args[k+1]; args[k+1]=f"{T}/fake-{v}-{n}"
for pf in a.get("paramFiles",[]):
    q=os.path.join(T,"pf-%s-%s-%s"%(v,n,os.path.basename(pf["execPath"]))); open(q,"w").write("\n".join(pf["arguments"])+"\n")
    args=[x.replace(pf["execPath"],q) for x in args]
allargs=args+[x for pf in a.get("paramFiles",[]) for x in pf["arguments"]]
out=allargs[allargs.index("-o")+1]; keep=f"{T}/kept-{v}-{n}.dill"
import shutil,subprocess
w=f"{T}/out-{v}-{n}.dill"; args=[w if x==out else x for x in args]
for pf in a.get("paramFiles",[]):
    q=os.path.join(T,"pf-%s-%s-%s"%(v,n,os.path.basename(pf["execPath"]))); s=open(q).read().split("\n"); open(q,"w").write("\n".join(w if x==out else x for x in s))
import shlex
open(f"{T}/fake-{v}-{n}","w").write(f'#!/bin/bash\n[ -e "{keep}" ] && exec cp "{keep}" "{w}"\n{os.path.join(root,real)} "$@" && cp "{w}" "{keep}"\n'); os.chmod(f"{T}/fake-{v}-{n}",0o755)
open(f"{T}/wrap-{v}-{n}.sh","w").write(f"cd {root} && {' '.join(map(shlex.quote,args))}\n"); print(" ".join(args)[:600])
PY
bash "$T/wrap-$v-$n.sh" 2>&1 | tail -5; ls -l "$T/kept-$v-$n.dill"); done
cd "$GITHUB_WORKSPACE"
cmp "$T/kept-0-$n.dill" "$T/kept-2-$n.dill" && echo "n=$n: kernels identical" | tee -a "$SUM"
$AB --name copy_alone_$n --pairs 12 --a "cp $T/kept-0-$n.dill $T/x" --b "cp $T/kept-2-$n.dill $T/x"
$AB --name wrapper_${n}_0_1 --pairs 12 --a "bash $T/wrap-0-$n.sh" --b "bash $T/wrap-1-$n.sh"
$AB --name wrapper_${n}_0_2 --pairs 12 --a "bash $T/wrap-0-$n.sh" --b "bash $T/wrap-2-$n.sh"
strace -f -c -o "$T/st" bash "$T/wrap-0-$n.sh" >/dev/null 2>&1 || true; head -8 "$T/st" || true
done
edit() { echo "cd $T/g$1-3000 && python3 -c \"import re,time;p='l0/p0_0/lib/x.dart';s=open(p).read();s=re.sub(r'(int f\\(int x\\) \\{)( /\\*e\\d+\\*/ print\\(\\d+\\);)?',lambda m:m.group(1)+' /*e%d*/ print(%d);'%(time.time_ns(),time.time_ns()),s,count=1);open(p,'w').write(s)\""; }
$AB --name exe_src_body_edit_3000 --pairs 8 --prep-a "$(edit 0)" --prep-b "$(edit 2)" --a "cd $T/g0-3000 && bazel build //bin:exe_src" --b "cd $T/g2-3000 && bazel build //bin:exe_src"
