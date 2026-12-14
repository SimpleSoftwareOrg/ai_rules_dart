#!/usr/bin/env bash
# E1: dart_test launcher (fsync + copy of the suite dill, manifest scans), dart against dartvm, link_check prefilter.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
cd "$HEAD/rules_dart"
bazel test //dart/private/tools:test_runner_test //dart/private/tools:test_runner_cleanup_test //dart/private/tools:test_runner_coverage_test //dart/private/tools:link_check_test //dart/tests/link_modules/... --build_tests_only 2>&1 | grep -v 'PASSED in\|^\[' | tail -25 | tee -a "$SUM"
bazel shutdown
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
for v in a b; do R=$([ $v = a ] && echo "$BASE" || echo "$HEAD"); gen "$T/g$v" "$R" --libraries=600 --lines=150000 --package-test --binary; many "$T/g$v"; (cd "$T/g$v"; bazel test //tests:all //many:many_test 2>&1 | tail -4; bazel build //bin:exe_link --profile="$OUT/exe_$v.gz" --output_groups=+_validation 2>&1 | tail -3; { echo "### exe build $v"; prof "$OUT/exe_$v.gz"; } >> "$SUM"); done
AB="python3 $AB"; cd "$GITHUB_WORKSPACE"
t() { echo "cd $T/g$1 && bazel test --nocache_test_results $2"; }
$AB --name tests20_jobs1 --pairs 10 --a "$(t a '--jobs=1 //tests:all')" --b "$(t b '--jobs=1 //tests:all')"
$AB --name tests20_jobs4 --pairs 10 --a "$(t a '//tests:all')" --b "$(t b '//tests:all')"
$AB --name many_test --pairs 10 --a "$(t a //many:many_test)" --b "$(t b //many:many_test)"
# body edit of a leaf, then the linked exe with its validation
edit() { echo "cd $T/g$1 && python3 -c \"import re,time;p='l0/p0_0/lib/x.dart';s=open(p).read();s=re.sub(r'(int f\\(int x\\) \\{)( /\\*e\\d+\\*/ print\\(\\d+\\);)?',lambda m:m.group(1)+' /*e%d*/ print(%d);'%(time.time_ns(),time.time_ns()),s,count=1);open(p,'w').write(s)\""; }
x() { echo "cd $T/g$1 && bazel build --run_validations //bin:exe_link"; }
$AB --name exe_link_body_edit --pairs 10 --prep-a "$(edit a)" --prep-b "$(edit b)" --a "$(x a)" --b "$(x b)"
# the check tool by itself over the closure's sources
for v in a b; do (cd "$T/g$v"; bazel aquery 'mnemonic("DartLinkCheck", //bin:exe_link)' --output=jsonproto --include_param_files > "$T/aq_$v.json" 2>/dev/null
python3 - "$T/aq_$v.json" "$v" "$(bazel info execution_root 2>/dev/null)" "$T" <<'PY'
import json,sys
a=json.load(open(sys.argv[1]))["actions"][0]; v,root,T=sys.argv[2:]
pf=a["paramFiles"][0]["arguments"]; i=pf.index("--output"); pf[i+1]=f"{T}/stamp_{v}"
open(f"{T}/params_{v}","w").write("\n".join(pf)+"\n")
args=[x for x in a["arguments"] if not x.startswith("@")]
open(f"{T}/check_{v}.sh","w").write(f"cd {root} && {' '.join(args)} @{T}/params_{v}\n"); print(v,len(pf)//2,"sources",args)
PY
); done
$AB --name link_check_tool --pairs 15 --a "bash $T/check_a.sh" --b "bash $T/check_b.sh"
# dart against dartvm
VM=$(find "$(cd "$T/ga"; bazel info output_base 2>/dev/null)/external/" -path '*bin/dartvm' | head -1); D=$(dirname "$VM"); ls -la "$D"
mkdir -p "$T/h"; echo 'import "dart:io"; void main(){ print([Platform.executable, Platform.resolvedExecutable, Platform.executableArguments, Platform.script]); }' > "$T/h/h.dart"
"$D/dart" compile kernel "$T/h/h.dart" -o "$T/h/h.dill"
for e in dart dartvm; do echo "$e: $("$D/$e" --enable-asserts "$T/h/h.dill")" | tee -a "$SUM"; done
$AB --name dart_vs_dartvm --pairs 40 --a "$D/dart $T/h/h.dill" --b "$D/dartvm $T/h/h.dill"
strace -f -c -o "$T/st" "$D/dart" "$T/h/h.dill" 2>/dev/null && head -8 "$T/st" || true
strace -f -e trace=execve "$D/dart" "$T/h/h.dill" 2>&1 | head -8 || true
