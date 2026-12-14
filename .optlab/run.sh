#!/usr/bin/env bash
# Bundle 7. A = main, B = this branch (E1 launcher and link check, E4 copy tool, E5 clean-up, E6 compile wrapper
# together): the link check and the compile wrapper, whose replay scripts failed in bundles 2 and 5.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
AB="python3 $AB"
G="--libraries=600 --lines=150000 --package-test"
for v in a b; do arm g$v "$([ $v = a ] && echo "$BASE" || echo "$HEAD")" $G --binary; done
cd "$GITHUB_WORKSPACE"

command_of() { # workspace, target, mnemonic: the action as JSON
  (cd "$1" && bazel aquery "mnemonic(\"^$3\$\", $2)" --output=jsonproto 2>"$OUT/logs/aquery.log") || { tail -100 "$OUT/logs/aquery.log"; return 1; }
}
execroot() { (cd "$1" && bazel info execution_root 2>/dev/null); }

cat > "$T/linkcheck.py" <<'PY'
# aquery lists what is in a param file in place of its name: the tool's arguments go back into a file.
import json, shlex, sys
f, v, root, T = sys.argv[1:]
args = json.load(open(f))["actions"][0]["arguments"]
assert args[1].endswith("link_check.aot") and args[2] == "--label", args[:4]
pf = args[2:]
pf[pf.index("--output") + 1] = f"{T}/stamp_{v}"
n = pf.count("--src")
assert n >= 600, n
open(f"{T}/params_{v}", "w").write("\n".join(pf) + "\n")
cmd = " ".join(map(shlex.quote, args[:2] + [f"@{T}/params_{v}"]))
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

cat > "$T/capture.py" <<'PY'
# The sources stand right after the runtime, where --input-sources-file=FILE was.
import json, os, shlex, sys
f, v, n, root, T = sys.argv[1:]
args = [a for a in json.load(open(f))["actions"] if "--gen-kernel" in a["arguments"]][0]["arguments"]
k = args.index("--gen-kernel") + 1
end = k + 1
while args[end].endswith(".dart"):
    end += 1
src = args[k + 1:end]
assert len(src) >= int(n), len(src)
assert args[end].endswith(".snapshot"), args[end]
real = os.path.join(root, args[k])
w, keep, fake, files = f"{T}/out-{v}-{n}.dill", f"{T}/kept-{v}-{n}.dill", f"{T}/fake-{v}-{n}", f"{T}/sources-{v}-{n}"
open(files, "w").write("\n".join(src) + "\n")
args = args[:k] + [fake, f"--input-sources-file={files}"] + args[end:]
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

section "E1: link check" linkcheck
section "E6: compile wrapper" wrapper
sections
