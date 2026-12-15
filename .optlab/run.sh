#!/usr/bin/env bash
# Audit of early optimisation issues, run 1: #383 and #378 measured again on main (5c7ee7d04).
# A = $BASE (main), B = a worktree of main with the issue's own patch (.optlab/p/N.patch). Every workspace has its own
# output base (no output_base in ~/.bazelrc), no disk cache, one shared repository cache for downloads.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" OUT="$GITHUB_WORKSPACE/optlab-out" RC="$RUNNER_TEMP/rc"
mkdir -p "$OUT" "$RC"
printf 'common --repository_cache=%s\ncommon --noshow_progress\ncommon --color=no\nbuild --disk_cache=\n' "$RC" >> ~/.bazelrc
. "$L/sections.sh"
say() { echo "$*" | tee -a "$S"; }
MAIN=$(git -C "$BASE" rev-parse HEAD)
TF=(--worker_extra_flag=DartKernel=--worker-timing --worker_extra_flag=DartKernelBig=--worker-timing --worker_extra_flag=DartKernelLink=--worker-timing)

tree() { # N: $T/bN = main + .optlab/p/N.patch
  [ -d "$T/b$1" ] || { git -C "$HEAD" worktree add -q --detach "$T/b$1" "$MAIN"; git -C "$T/b$1" apply "$L/p/$1.patch"; }
  echo "B$1: main $(git -C "$T/b$1" rev-parse --short=9 HEAD) + $(git -C "$T/b$1" diff --shortstat)"
}

# ---------- #383: pod_source repositories reproducible, analysis of e2e/ios_pods in a new output base
cat > "$T/an.sh" <<'A'
#!/usr/bin/env bash
# ROOT prep|run OUTPUT_BASE
set -euo pipefail
cd "$1/rules_flutter/e2e/ios_pods"
if [ "$2" = prep ]; then bazel --output_base="$3" clean --expunge > /dev/null 2>&1 || true; rm -rf "$3"
else bazel --output_base="$3" build --nobuild --config=linux_analysis -c dbg //:app > "$3.log" 2>&1 || { tail -100 "$3.log"; cp "$3.log" "$OUT/"; exit 1; }; fi
A
cat > "$T/podlist.py" <<'P'
import hashlib, os, sys
root = sys.argv[1]
for r in sorted(os.listdir(root)):
    if "apple_model+apple_model__" not in r or r.startswith("@"): continue
    top = os.path.realpath(os.path.join(root, r))
    for d, ds, fs in os.walk(top):
        ds.sort()
        for f in sorted(fs) + [x for x in ds if os.path.islink(os.path.join(d, x))]:
            p = os.path.join(d, f); q = os.path.realpath(p)
            if os.path.isdir(q): print(r, os.path.relpath(p, top), "->", os.path.relpath(q, top))
            elif not os.path.exists(q): print(r, os.path.relpath(p, top), "DANGLING")
            else: print(r, os.path.relpath(p, top), os.access(q, os.X_OK), hashlib.sha256(open(q, "rb").read()).hexdigest())
P

# ---------- #378: kernel_link gathers small kernels; body edit under 20 tests, 600 libraries
cat > "$T/edit.py" <<'E'
import re, sys, time
p = sys.argv[1] + "/l0/p0_0/lib/x.dart"; s = open(p).read(); n = time.time_ns()
s2 = re.sub(r"(int f\(int x\) \{)( /\*e\d+\*/ print\(\d+\);)?", lambda m: m.group(1) + " /*e%d*/ print(%d);" % (n, n), s, count=1)
assert s2 != s, "edit did not apply to " + p
open(p, "w").write(s2)
E
cat > "$T/links.py" <<'K'
import glob, re, statistics as st, sys
t = []
for f in glob.glob(sys.argv[1] + "/bazel-workers/*KernelLink*.log"):
    t += [int(m.group(1)) for m in (re.search(r"total=(\d+)ms", l) for l in open(f, errors="replace") if l.startswith("kernel_link: timing")) if m]
t = t[-600:]
print(f"{sys.argv[2]}: {len(t)} link requests (last 600), median {st.median(t) if t else 0} ms, sum {sum(t) / 1000:.2f} s")
K
bench() { (cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/.bazelversion"; cd "$HEAD/rules_dart/tools" && bazel --max_idle_secs=30 --output_base="$T/tool-ob" run --ui_event_filters=-info,-debug //perf:bench -- "$@"); }

check() {
  bash -n "$T/an.sh"; python3 -m py_compile "$T/podlist.py" "$T/edit.py" "$T/links.py"
  tree 383; tree 378
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  mkdir -p "$T/e/l0/p0_0/lib"; echo 'int f(int x) { return x; }' > "$T/e/l0/p0_0/lib/x.dart"; python3 "$T/edit.py" "$T/e"; python3 "$T/edit.py" "$T/e"; grep -c '/\*e' "$T/e/l0/p0_0/lib/x.dart"
}

pods() {
  local OA="$T/oa" OB="$T/ob" a="bash $T/an.sh"
  $a "$BASE" run "$OA"; $a "$T/b383" run "$OB" # downloads into the repository cache; B fills the contents cache
  python3 "$T/podlist.py" "$OA/external" > "$T/a.list"
  $a "$T/b383" prep "$OB"; $a "$T/b383" run "$OB"; python3 "$T/podlist.py" "$OB/external" > "$T/b.list" # a new output base, served from the contents cache
  cmp -s "$T/a.list" "$T/b.list" && say "#383 pod lists of A and B identical" || say "#383 POD LISTS DIFFER: $(diff "$T/a.list" "$T/b.list" | grep -c '^[<>]' || true) lines"
  say "#383 pod repositories: $(cut -d' ' -f1 "$T/a.list" | sort -u | wc -l), $(wc -l < "$T/a.list") files and links, the same names, contents and modes in A and B; dangling: $(grep -c DANGLING "$T/b.list" || true)"
  for o in "$OA" "$OB"; do say "#383 $(basename "$o"): $(find "$o/external" -maxdepth 1 -name '*apple_model+apple_model__*' -type l | wc -l) pod repositories are links into the contents cache"; done
  python3 "$AB" --name "383 ios_pods analysis in a new output base, downloads present" --pairs 12 --warmup 1 \
    --prep-a "$a $BASE prep $OA" --a "$a $BASE run $OA" --prep-b "$a $T/b383 prep $OB" --b "$a $T/b383 run $OB"
  $a "$BASE" prep "$OA"; $a "$T/b383" prep "$OB"
}
pods_tests() { cd "$T/b383/rules_flutter"; last 15 bazel test --test_output=errors //flutter/private/apple_model/tests:all; bazel shutdown; }

graph() {
  bench generate --libraries=600 --lines=150000 --package-test --binary --out="$T/ga" --repo="$BASE"
  bench generate --libraries=600 --lines=150000 --package-test --binary --out="$T/gb" --repo="$T/b378"
  diff -rq -x MODULE.bazel -x 'MODULE.bazel.lock' -x 'bazel-*' "$T/ga" "$T/gb" && say "#378 graph: the two generated workspaces are equal but for MODULE.bazel"
  grep -n 'path' "$T/gb/MODULE.bazel" | head -5 || true
  last 3 bash -c "cd $T/ga && bazel build //tests:all ${TF[*]}"; last 3 bash -c "cd $T/gb && bazel build //tests:all ${TF[*]}"
}
links() {
  python3 "$AB" --name "378 body edit, bazel build of 20 tests, 600 libraries" --pairs 30 --warmup 3 \
    --prep-a "python3 $T/edit.py $T/ga" --prep-b "python3 $T/edit.py $T/gb" \
    --a "cd $T/ga && bazel build //tests:all ${TF[*]}" --b "cd $T/gb && bazel build //tests:all ${TF[*]}"
  for v in a b; do python3 "$T/links.py" "$(cd "$T/g$v" && bazel info output_base 2> /dev/null)" "#378 linker, side $v" | tee -a "$S"; done
}
same378() { # the same source in both, then every kernel outside the exec configuration
  cp "$T/ga/l0/p0_0/lib/x.dart" "$T/gb/l0/p0_0/lib/x.dart"
  local v d
  for v in a b; do
    last 1 bash -c "cd $T/g$v && bazel build //tests:all ${TF[*]}"
    d=$(cd "$T/g$v" && bazel info output_path 2> /dev/null)
    (cd "$d" && find -L . -path '*-exec*' -prune -o -path './*/bin/external' -prune -o -type f \( -name '*.dill' -o -path '*.kmod/*' -o -path '*.koutline/*' \) -print | sort | xargs sha256sum) > "$T/sums-$v"
  done
  cmp "$T/sums-a" "$T/sums-b" && say "#378 outputs: $(wc -l < "$T/sums-a") kernel files (linked test kernels among them: $(grep -c '_test.*\.dill$' "$T/sums-a" || true)), identical in A and B"
  for v in a b; do (cd "$T/g$v" && bazel shutdown); done
}
links_tests() { cd "$T/b378/rules_dart"; last 15 bazel test --test_output=errors //dart/private/tools:kernel_link_test //dart/tests:kernel_test; bazel shutdown; }

say "base $MAIN"
smoke check
section pods pods
section pods_tests pods_tests smoke
section graph graph
section links links graph
section same378 same378 graph
section links_tests links_tests smoke
finish
