#!/usr/bin/env bash
# Bundle 2, tools side, A = main, B = the four changes together; each is measured on an action the others do not touch.
# E1 test launcher and link check; E4 copy tool as AOT; E5 clean-up (tests only); E6 compile wrapper around gen_kernel.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
AB="python3 $AB"
many() { python3 - "$1" <<'PY'
import os,sys,glob
os.chdir(sys.argv[1]); os.makedirs("many/test",exist_ok=True); os.makedirs("many/data",exist_ok=True)
tops=sorted(os.path.basename(p) for p in glob.glob("l*/")); 
top=max(int(d.strip("/")[1:]) for d in glob.glob("l[0-9]*/")); ds=sorted(glob.glob(f"l{top}/*/"))
for i in range(4000): open(f"many/data/f{i}.txt","w").write(str(i))
deps=",".join('"//%s"'%d.strip("/") for d in ds)
open("many/BUILD.bazel","w").write('load("@rules_dart//dart:defs.bzl", "dart_test")\ndart_test(name="many_test", main="test/many_test.dart", data=glob(["data/**"]), deps=[%s,"@pub_deps//:test"])\n'%deps)
names=[d.strip("/").split("/")[1] for d in ds]
open("many/test/many_test.dart","w").write("import 'package:test/test.dart';\n"+"".join(f"import 'package:{n}/x.dart' as {n};\n" for n in names)+"void main(){test('f',(){expect("+"+".join(f"{n}.f(1)" for n in names)+", isNotNull);});}\n")
PY
}
sets() { python3 - "$1" <<'PY'
import os,sys
os.chdir(sys.argv[1]); b='load("@rules_dart//dart:defs.bzl", "dart_source_set")\n'
for i in range(40):
    os.makedirs(f"sets/s{i}/lib",exist_ok=True)
    for j in range(10): open(f"sets/s{i}/lib/f{j}.dart","w").write(f"int f{j}() => {i};\n"*100)
    b+=f'dart_source_set(name="s{i}_set", srcs=glob(["s{i}/lib/*.dart"]))\n'
open("sets/BUILD.bazel","w").write(b)
PY
}
for v in a b; do R=$([ $v = a ] && echo "$BASE" || echo "$HEAD"); gen "$T/g$v" "$R" --libraries=600 --lines=150000 --package-test --binary; many "$T/g$v"; sets "$T/g$v"; (cd "$T/g$v"; bazel test //tests:all //many:many_test 2>&1 | tail -4); done
cd "$GITHUB_WORKSPACE"
t() { echo "cd $T/g$1 && bazel test --nocache_test_results $2"; }
launcher() {
  $AB --name e1_tests20_jobs1 --pairs 10 --a "$(t a '--jobs=1 //tests:all')" --b "$(t b '--jobs=1 //tests:all')"
  $AB --name e1_tests20_jobs4 --pairs 10 --a "$(t a '//tests:all')" --b "$(t b '//tests:all')"
  $AB --name e1_test_with_4000_data_files --pairs 10 --a "$(t a //many:many_test)" --b "$(t b //many:many_test)"
}
linkcheck() {
  for v in a b; do (cd "$T/g$v"; bazel build --run_validations //bin:exe_link 2>&1 | tail -2; bazel aquery 'mnemonic("DartLinkCheck", //bin:exe_link)' --output=jsonproto --include_param_files > "$T/aq_$v.json" 2>/dev/null
  python3 - "$T/aq_$v.json" "$v" "$(bazel info execution_root 2>/dev/null)" "$T" <<'PY'
import json,sys
a=json.load(open(sys.argv[1]))["actions"][0]; v,root,T=sys.argv[2:]
pf=a["paramFiles"][0]["arguments"]; i=pf.index("--output"); pf[i+1]=f"{T}/stamp_{v}"
open(f"{T}/params_{v}","w").write("\n".join(pf)+"\n")
args=[x for x in a["arguments"] if not x.startswith("@")]
open(f"{T}/check_{v}.sh","w").write(f"cd {root} && {' '.join(args)} @{T}/params_{v}\n"); print(v,len(pf)//2,"sources",args)
PY
  ); done
  $AB --name e1_link_check_tool --pairs 15 --a "bash $T/check_a.sh" --b "bash $T/check_b.sh"
  x() { echo "cd $T/g$1 && bazel build --run_validations //bin:exe_link"; }
  $AB --name e1_exe_link_body_edit --pairs 8 --prep-a "$(edit "$T/ga")" --prep-b "$(edit "$T/gb")" --a "$(x a)" --b "$(x b)"
}
dartvm() {
  VM=$(find "$(cd "$T/ga"; bazel info output_base 2>/dev/null)/external/" -path '*bin/dartvm' | head -1); D=$(dirname "$VM")
  mkdir -p "$T/h"; echo 'import "dart:io"; void main(){ print([Platform.executable, Platform.resolvedExecutable, Platform.executableArguments]); }' > "$T/h/h.dart"
  "$D/dart" compile kernel "$T/h/h.dart" -o "$T/h/h.dill"
  for e in dart dartvm; do echo "$e: $("$D/$e" --enable-asserts "$T/h/h.dill")" | tee -a "$SUM"; done
  $AB --name e1_dart_vs_dartvm --pairs 40 --a "$D/dart $T/h/h.dill" --b "$D/dartvm $T/h/h.dill"
}
copytool() {
  C="--collect_code_coverage --instrumentation_filter=// //tests:all"
  for v in a b; do (cd "$T/g$v"; bazel build //sets:all 2>&1 | tail -1; bazel build $C 2>&1 | tail -1); done
  touchall() { echo "cd $T/g$1 && for f in sets/s*/lib/f0.dart; do echo \"// \$(date +%s%N)\" > \$f; done"; }
  $AB --name e4_forty_source_sets --pairs 10 --prep-a "$(touchall a)" --prep-b "$(touchall b)" --a "cd $T/ga && bazel build //sets:all" --b "cd $T/gb && bazel build //sets:all"
  $AB --name e4_coverage_build_body_edit --pairs 10 --prep-a "$(edit "$T/ga")" --prep-b "$(edit "$T/gb")" --a "cd $T/ga && bazel build $C" --b "cd $T/gb && bazel build $C"
  cp "$T/ga/l0/p0_0/lib/x.dart" "$T/gb/l0/p0_0/lib/x.dart"; cp -r "$T/ga/sets/." "$T/gb/sets/"
  for v in a b; do (cd "$T/g$v"; bazel build $C --profile="$OUT/cov_$v.gz" 2>&1 | tail -1); { echo "coverage build after a body edit, arm $v"; prof "$OUT/cov_$v.gz"; } | tee -a "$SUM"
    digests "$T/maps_$v" 20 "$T/g$v" //tests:t0_test "--collect_code_coverage --instrumentation_filter=//" tests
    (cd "$T/g$v"; bazel build //sets:all 2>&1 | tail -1); digests "$T/sets_$v" 400 "$T/g$v" //sets:s0_set "" sets; done
  grep coverage_map "$T/maps_a" > "$T/m_a"; grep coverage_map "$T/maps_b" > "$T/m_b"; [ "$(wc -l < "$T/m_a")" -ge 20 ]
  cmp "$T/m_a" "$T/m_b"; cmp "$T/sets_a" "$T/sets_b"; echo "E4 outputs identical: $(wc -l < "$T/sets_a") staged files, $(wc -l < "$T/m_a") coverage maps" | tee -a "$SUM"
}
capture() { # arm, workspace: runs the wrapper action once, then $T/wrap-ARM-N.sh repeats it with gen_kernel replaced by a copy of its output
  local v=$1 n=$2 w=$3
  (cd "$w"; bazel build //bin:exe_src 2>&1 | tail -1; bazel aquery 'mnemonic("DartCompile.*|DartKernel.*", //bin:exe_src)' --output=jsonproto --include_param_files > "$T/aqw$v" 2>/dev/null
python3 - "$T/aqw$v" "$v" "$n" "$(bazel info execution_root 2>/dev/null)" "$T" <<'PY'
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
  ); local s=$(date +%s%N); bash "$T/wrap-$v-$n.sh" 2>&1 | tail -5; echo "n=$n arm $v: the whole action $(( ($(date +%s%N)-s)/1000000 )) ms, kernel $(stat -c %s "$T/kept-$v-$n.dill") bytes" | tee -a "$SUM"
}
wrapper() {
  cp "$T/ga/l0/p0_0/lib/x.dart" "$T/gb/l0/p0_0/lib/x.dart"
  for n in 600 3000; do
    if [ $n = 3000 ]; then for v in a b; do gen "$T/h$v" "$([ $v = a ] && echo "$BASE" || echo "$HEAD")" --libraries=3000 --lines=150000 --binary; done; w=h; else w=g; fi
    capture a $n "$T/${w}a"; capture b $n "$T/${w}b"
    cmp "$T/kept-a-$n.dill" "$T/kept-b-$n.dill"; echo "E6 n=$n: kernels identical" | tee -a "$SUM"
    $AB --name e6_wrapper_without_gen_kernel_$n --pairs 12 --a "bash $T/wrap-a-$n.sh" --b "bash $T/wrap-b-$n.sh"
  done
}
checks() { cd "$HEAD/rules_dart"
  local more; more=$(bazel query 'filter("coverage|source_set|copy_tree|dart_format_direct|srcs_dir", tests(//dart/tests/...))' 2>/dev/null | tr '\n' ' ')
  local p=//dart/private/tools
  tests $p:test_runner_test $p:test_runner_cleanup_test $p:test_runner_coverage_test $p:link_check_test $p:import_check_test $p:kernel_link_test $p:kernel_launcher_test $p:module_compiler_test $p:app_jit_snapshot_test $p:app_jit_snapshot_guard_test //dart/tests/link_modules:all $more; }
section "E1: tests through the launcher" launcher
section "E1: link check" linkcheck
section "E6: compile wrapper" wrapper
section "E4: copy tool" copytool
section "E1: dart against dartvm" dartvm
(cd "$T/ga"; bazel shutdown); (cd "$T/gb"; bazel shutdown)
section "E1 E4 E5 E6: tests of the changes together" checks
sections
