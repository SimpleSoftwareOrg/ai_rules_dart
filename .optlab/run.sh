#!/usr/bin/env bash
# Bundle 5. A = main, B = this branch (E1 launcher and link check, E4 copy tool, E5 clean-up, E6 compile wrapper
# together): the sections whose scripts failed in bundle 2. Then E12: an entry's kernel written from its own
# libraries, main against E12's own commit.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
AB="python3 $AB"; DEF=--@rules_dart//dart:extra_dart_defines
E12=8d384ba22db1ae3e696fbe55cd2a86b4327d565e
git -C "$HEAD" worktree add --detach "$T/r-e12" "$E12" >/dev/null
# The replayed actions read the param files Bazel wrote, so it must write them.
echo 'build --materialize_param_files' >> "$HOME/.bazelrc"
G="--libraries=600 --lines=150000 --package-test"
for v in a b; do arm g$v "$([ $v = a ] && echo "$BASE" || echo "$HEAD")" $G --binary; done
cd "$GITHUB_WORKSPACE"

command_of() { # workspace, target, mnemonic: the action as JSON, its param files by name
  (cd "$1" && bazel aquery "mnemonic(\"^$3\$\", $2)" --output=jsonproto 2>"$OUT/logs/aquery.log") || { tail -100 "$OUT/logs/aquery.log"; return 1; }
}
execroot() { (cd "$1" && bazel info execution_root 2>/dev/null); }

cat > "$T/linkcheck.py" <<'PY'
import json, os, shlex, sys
f, v, root, T = sys.argv[1:]
args = json.load(open(f))["actions"][0]["arguments"]
q = [x for x in args if x.startswith("@")]
assert len(q) == 1, args
pf = open(os.path.join(root, q[0][1:])).read().split("\n")
pf[pf.index("--output") + 1] = f"{T}/stamp_{v}"
n = pf.count("--src")
assert n >= 600, n
open(f"{T}/params_{v}", "w").write("\n".join(pf))
cmd = " ".join(shlex.quote(f"@{T}/params_{v}" if x == q[0] else x) for x in args)
open(f"{T}/check_{v}.sh", "w").write(f"cd {root} && {cmd}\n")
print(v, n, "sources")
PY
linkcheck() {
  need ga gb
  for v in a b; do
    (cd "$T/g$v"; bz build --run_validations //bin:exe_link)
    command_of "$T/g$v" //bin:exe_link DartLinkCheck > "$T/aq_$v.json"
    python3 "$T/linkcheck.py" "$T/aq_$v.json" "$v" "$(execroot "$T/g$v")" "$T"
    bash "$T/check_$v.sh"
  done
  cmp "$T/stamp_a" "$T/stamp_b"; echo "link check: both accept, stamps identical" | tee -a "$SUM"
  $AB --name e1_link_check_tool --pairs 15 --a "bash $T/check_a.sh" --b "bash $T/check_b.sh"
  x() { echo "cd $T/g$1 && bazel build --run_validations //bin:exe_link"; }
  $AB --name e1_exe_link_body_edit --pairs 8 --prep-a "$(edit "$T/ga")" --prep-b "$(edit "$T/gb")" --a "$(x a)" --b "$(x b)"
}

dartvm() {
  need ga
  local vm D; vm=$(find -L "$(cd "$T/ga"; bazel info output_base 2>/dev/null)/external" -maxdepth 3 -path '*linux-x64/bin/dartvm' 2>/dev/null | sed -n 1p) || true
  [ -n "$vm" ] || { echo "no dartvm found"; return 1; }
  D=$(dirname "$vm"); mkdir -p "$T/h"
  echo 'import "dart:io"; void main(){ print([Platform.executable, Platform.resolvedExecutable, Platform.executableArguments]); }' > "$T/h/h.dart"
  "$D/dart" compile kernel "$T/h/h.dart" -o "$T/h/h.dill"
  for e in dart dartvm; do echo "$e: $("$D/$e" --enable-asserts "$T/h/h.dill")" | tee -a "$SUM"; done
  $AB --name e1_dart_vs_dartvm --pairs 40 --a "$D/dart $T/h/h.dill" --b "$D/dartvm $T/h/h.dill"
}

cat > "$T/capture.py" <<'PY'
import json, os, shlex, sys
f, v, n, root, T = sys.argv[1:]
args = [a for a in json.load(open(f))["actions"] if "--gen-kernel" in a["arguments"]][0]["arguments"]
src = [x for x in args if x.startswith("--input-sources-file=")]
assert len(src) == 1, args
assert len(open(os.path.join(root, src[0].split("=", 1)[1])).read().split()) >= int(n)
k = args.index("--gen-kernel")
real = os.path.join(root, args[k + 1])
w, keep, fake = f"{T}/out-{v}-{n}.dill", f"{T}/kept-{v}-{n}.dill", f"{T}/fake-{v}-{n}"
args[k + 1] = fake
args[args.index("-o") + 1] = w
open(fake, "w").write(f'#!/bin/bash\n[ -e "{keep}" ] && exec cp "{keep}" "{w}"\n{real} "$@" && cp "{w}" "{keep}"\n')
os.chmod(fake, 0o755)
open(f"{T}/wrap-{v}-{n}.sh", "w").write(f"cd {root} && {' '.join(map(shlex.quote, args))}\n")
print(" ".join(args)[:900])
PY
capture() { # arm, n, workspace: $T/wrap-ARM-N.sh repeats the wrapper, with gen_kernel replaced by a copy of what it wrote the first time
  local v=$1 n=$2 w=$3 s
  (cd "$w"; bz build //bin:exe_src)
  command_of "$w" //bin:exe_src DartKernel > "$T/aqw$v"
  python3 "$T/capture.py" "$T/aqw$v" "$v" "$n" "$(execroot "$w")" "$T"
  s=$(date +%s%N); bash "$T/wrap-$v-$n.sh"
  echo "n=$n arm $v: the whole action $(( ($(date +%s%N)-s)/1000000 )) ms, kernel $(stat -c %s "$T/kept-$v-$n.dill") bytes" | tee -a "$SUM"
}
wrapper() {
  need ga gb; local n w v
  cp "$T/ga/l0/p0_0/lib/x.dart" "$T/gb/l0/p0_0/lib/x.dart"
  for n in 600 3000; do
    w=g
    if [ $n = 3000 ]; then w=h; for v in a b; do gen "$T/h$v" "$([ $v = a ] && echo "$BASE" || echo "$HEAD")" --libraries=3000 --lines=150000 --binary > "$OUT/logs/gen-h$v.log" 2>&1; done; fi
    capture a $n "$T/${w}a"; capture b $n "$T/${w}b"
    cmp "$T/kept-a-$n.dill" "$T/kept-b-$n.dill"; echo "E6 n=$n: kernels identical" | tee -a "$SUM"
    $AB --name e6_wrapper_without_gen_kernel_$n --pairs 12 --a "bash $T/wrap-a-$n.sh" --b "bash $T/wrap-b-$n.sh"
  done
}

firstbuild() { # what the AOT form of the copy tool adds to a first build: the tool is compiled from source, it is not prebuilt
  need ga gb; local t=@rules_dart//dart/private/tools:copy_tree
  for v in a b; do (cd "$T/g$v"; bz build $t); done
  $AB --name e4_first_build_of_the_tool --pairs 7 --prep-a "cd $T/ga && bazel clean" --prep-b "cd $T/gb && bazel clean" --a "cd $T/ga && bazel build $t" --b "cd $T/gb && bazel build $t"
}

ph() { for v in "$@"; do { echo "### phases of $v, every request since the start"; echo '```'; phases "$(cd "$T/$v"; bazel info output_base 2>/dev/null)" | grep -A3 module_compiler; echo '```'; } | tee -a "$SUM"; done; }
cat > "$T/tag.py" <<'PY'
import glob, sys, time
files = sorted(glob.glob(sys.argv[1] + "/tests/test/t*_test.dart"))
assert len(files) >= 10, files
for f in files:
    s = [l for l in open(f).read().split("\n") if not l.startswith("// tag ")]
    if len(sys.argv) < 3: s.insert(0, "// tag %d" % time.time_ns())
    open(f, "w").write("\n".join(s))
PY
entry() { # a changed first line in each of the 20 tests: 20 entry compiles with every library loaded, and their links
  need main e12
  x() { echo "cd $T/$1 && python3 $T/tag.py $T/$1 && bazel build //tests:all ${timing_flags[*]}"; }
  python3 "$HEAD/.optlab/abn.py" e12_twenty_entries 12 1 "main=$(x main)" "e12=$(x e12)"
  ph main e12
  python3 "$T/tag.py" "$T/main" clean; python3 "$T/tag.py" "$T/e12" clean
}
compare() { # variants: every file of the generated packages against main's
  # `set -e` is off where this is called with `||`: every step says what its failure means.
  need main && (cd "$T/main" && bz build //tests:all $DEF=N=7) && digests "$T/sums-main" 2000 "$T/main" //tests:t0_test "$DEF=N=7" . || return 1
  grep -E '  \./(l[0-9]+|tests)/' "$T/sums-main" > "$T/x"; [ "$(wc -l < "$T/x")" -ge 2000 ] || { echo "only $(wc -l < "$T/x") files of main"; return 1; }
  local v bad=0
  for v in "$@"; do
    if ! (need "$v" && cd "$T/$v" && bz build //tests:all $DEF=N=7 && digests "$T/sums-$v" 2000 "$T/$v" //tests:t0_test "$DEF=N=7" .); then echo "$v: outputs not compared, see the log" | tee -a "$SUM"; bad=1; continue; fi
    grep -E '  \./(l[0-9]+|tests)/' "$T/sums-$v" > "$T/y"
    if cmp -s "$T/x" "$T/y"; then echo "$v: outputs identical to main's, $(wc -l < "$T/x") files" | tee -a "$SUM"; else echo "$v: OUTPUTS DIFFER, $(diff "$T/x" "$T/y" | grep -c '^>') files" | tee -a "$SUM"; diff "$T/x" "$T/y" | head -8 || true; bad=1; fi
  done
  return $bad
}
entryout() { compare e12; }

checks() {
  cd "$HEAD/rules_dart"
  local more p=//dart/private/tools
  # A manual test needs flags of its own (`coverage_map_subject` passes only when built with coverage).
  more=$(bazel query 'filter("coverage|source_set|copy_tree|dart_format_direct|srcs_dir", tests(//dart/tests/...)) except attr(tags, manual, //dart/tests/...)' 2>"$OUT/logs/query.log") || { tail -100 "$OUT/logs/query.log"; return 1; }
  tests $p:test_runner_test $p:test_runner_cleanup_test $p:test_runner_coverage_test $p:link_check_test $p:import_check_test $p:kernel_link_test $p:kernel_launcher_test $p:module_compiler_test $p:app_jit_snapshot_test $p:app_jit_snapshot_guard_test //dart/tests/link_modules:all $more
}
checks12() { cd "$T/r-e12/rules_dart"; local p=//dart/private/tools; tests $p:module_compiler_test $p:module_closure_test $p:kernel_link_test //dart/tests:kernel_test //dart/tests/link_modules:all; }
down() { local w; for w in "$@"; do [ ! -d "$w" ] || (cd "$w" && bazel shutdown) || true; done; }

section "E1: link check" linkcheck
section "E1: dart against dartvm" dartvm
section "E6: compile wrapper" wrapper
down "$T/ha" "$T/hb"
section "E4: first build of the copy tool" firstbuild
down "$T/ga" "$T/gb"
section "E1 E4 E5 E6: tests of the changes together" checks
down "$HEAD/rules_dart"
arm main "$BASE" $G; arm e12 "$T/r-e12" $G
cd "$GITHUB_WORKSPACE"
section "E12: twenty entry compiles" entry
section "E12: outputs against main" entryout
down "$T/main" "$T/e12"
section "E12: tests" checks12
sections
