#!/usr/bin/env bash
# L7 aab-deflate: RdfBundle spends ~4 of its ~5.5 s in bundletool's writer, which deflates ~100 MB (native libraries and
# their debug symbols) on one thread. Prototype: bundletool writes the bundle stored (--uncompressed, no deflate), then
# Bundle.deflate() deflates every entry in parallel at the same level and writes the same zip framing
# (ZipOutputStream's data descriptors): the same bytes, expected. RDF_BUNDLE_SERIAL=1 switches the prototype back to
# today's path, so one tool binary on the same inputs gives A (serial, as on main) and B (parallel).
# Sections: build (HEAD, android_template -c opt AAB), micro (the RdfBundle command itself, A/B 12 pairs + phases),
# same (bytes A vs B), valid (bundletool validate + build-apks on both, APK sets compared), tests, e2e (main vs HEAD
# builds after a Dart edit, one server at a time).
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"; T="$RUNNER_TEMP"
source "$L/setup.sh"
source "$L/sides.sh"
sudo fallocate -l 6G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=900
W="$HEAD/rules_flutter/e2e/android_template"
WA="$BASE/rules_flutter/e2e/android_template"
LAB=/tmp/lab; mkdir -p "$LAB"

check() {
  grep -q 'RDF_BUNDLE_SERIAL' "$HEAD/rules_flutter/flutter/private/android_model/tools/Bundle.java"
  grep -q 'You have pushed the button this many times:' "$W/lib/main.dart"
  ! grep -q 'RDF_BUNDLE_SERIAL' "$BASE/rules_flutter/flutter/private/android_model/tools/Bundle.java"
  echo "JAVA_HOME_21_X64=${JAVA_HOME_21_X64:-unset}"; nproc
}

build() {
  cd "$W"; local t=$SECONDS
  last 3 bazel build -c opt //:android_release_bundle
  echo "first -c opt //:android_release_bundle (fetches): $((SECONDS - t)) s"
  last 3 bazel build -c opt @android_model//:tool_once @android_model//:tool_once_deploy.jar @android_model//:aapt2
  bazel cquery -c opt @android_model//:tool_once --output=files 2> /dev/null | head -1 > "$LAB/tool.txt"
  bazel cquery -c opt @android_model//:tool_once_deploy.jar --output=files 2> /dev/null | head -1 > "$LAB/deploy.txt"
  bazel cquery -c opt @android_model//:aapt2 --output=files 2> /dev/null | head -1 > "$LAB/aapt2.txt"
  bazel info -c opt execution_root > "$LAB/execroot.txt" 2> /dev/null
  bazel aquery -c opt 'mnemonic("RdfBundle", deps(//:android_release_bundle))' --output=jsonproto --include_param_files > "$LAB/aq.json" 2> "$O/aq.err"
  python3 - "$LAB/aq.json" "$LAB/args.params" "$LAB/out.aab" "$LAB/orig_out.txt" <<'P'
import json, sys
aq = json.load(open(sys.argv[1])); acts = aq["actions"]
assert len(acts) == 1, f"{len(acts)} RdfBundle actions"
a = acts[0]; pf = a.get("paramFiles") or []
args = pf[0]["arguments"] if pf else a["arguments"][1:]
print("RdfBundle executable:", a["arguments"][0]); print("args:", len(args))
i = args.index("--out"); open(sys.argv[4], "w").write(args[i + 1]); args[i + 1] = sys.argv[3]
open(sys.argv[2], "w").write("\n".join(args) + "\n")
P
  cat "$LAB"/tool.txt "$LAB"/deploy.txt "$LAB"/aapt2.txt "$LAB"/execroot.txt "$LAB"/orig_out.txt
  grep -E '^--(native|symbols|zip|dex)$' "$LAB/args.params" | sort | uniq -c
  ls -l "$(cat "$LAB/execroot.txt")/$(cat "$LAB/orig_out.txt")"
}

tool() { # tool <out.aab> [ENV=...]: the RdfBundle command of the build, run by hand from the execroot
  local out=$1; shift
  sed "s|^$LAB/out.aab\$|$out|" "$LAB/args.params" > "$out.params"
  (cd "$(cat "$LAB/execroot.txt")" && env "$@" "$(cat "$LAB/execroot.txt")/$(cat "$LAB/tool.txt")" "@$out.params")
}

micro() {
  local X; X="$(cat "$LAB/execroot.txt")/$(cat "$LAB/tool.txt")"
  tool "$LAB/a0.aab" RDF_BUNDLE_SERIAL=1 RDF_BUNDLE_TIMES=1 2>&1 | tail -5
  tool "$LAB/b0.aab" RDF_BUNDLE_TIMES=1 2>&1 | tail -5
  ls -l "$LAB/a0.aab" "$LAB/b0.aab"
  local EX; EX="$(cat "$LAB/execroot.txt")"
  sed "s|^$LAB/out.aab\$|$LAB/ta.aab|" "$LAB/args.params" > "$LAB/ta.params"
  sed "s|^$LAB/out.aab\$|$LAB/tb.aab|" "$LAB/args.params" > "$LAB/tb.params"
  python3 "$HEAD/.optlab/ab.py" --name "RdfBundle command, round 2: A = deflate in parallel then sign (#843), B = sign the stored bundle then deflate in parallel" --pairs 12 --warmup 1 \
    --a "cd $EX && RDF_BUNDLE_MODE=parallel $X @$LAB/ta.params" --b "cd $EX && $X @$LAB/tb.params"
  echo "phases (ms since start, cumulative), 5 runs each:"
  local i
  for i in 1 2 3 4 5; do
    tool "$LAB/pa.aab" RDF_BUNDLE_MODE=parallel RDF_BUNDLE_TIMES=1 2>&1 | grep lab-phases | sed 's/^/A /'
    tool "$LAB/pb.aab" RDF_BUNDLE_TIMES=1 2>&1 | grep lab-phases | sed 's/^/B /'
  done | tee "$O/phases.txt"
  # with fewer threads: what one more core buys (taskset limits the CPUs the JVM sees)
  for c in 2; do
    for i in 1 2 3; do
      local t0; t0=$(date +%s.%N)
      (cd "$(cat "$LAB/execroot.txt")" && taskset -c "0-$((c - 1))" env RDF_BUNDLE_TIMES=1 "$X" "@$LAB/tb.params" 2>&1 | grep lab-phases | sed "s/^/B cpus=$c /")
      echo "B cpus=$c wall $(python3 -c "import time; print(f'{time.time() - $t0:.2f}')") s"
    done
  done | tee -a "$O/phases.txt"
}

same() {
  cd "$LAB"
  cmp a0.aab b0.aab && echo "SAME BYTES: serial (bundletool's deflate) and parallel" || python3 "$L/zipcmp.py" "serial=a0.aab" "parallel=b0.aab" | head -60
  cmp b0.aab "$(cat execroot.txt)/$(cat orig_out.txt)" && echo "parallel run by hand = the build's own output" || echo "hand run differs from the build's output"
  cmp ta.aab tb.aab && echo "SAME BYTES in the timed runs too"
  cmp pa.aab pb.aab && echo "SAME BYTES: phase runs A and B"
  python3 - a0.aab b0.aab <<'P'
import sys, zipfile
for f in sys.argv[1:]:
    z = zipfile.ZipFile(f); il = z.infolist()
    print(f, len(il), "entries;", sum(i.file_size for i in il), "bytes raw;", sum(i.compress_size for i in il), "stored;",
          "methods", sorted({i.compress_type for i in il}), "flags", sorted({hex(i.flag_bits) for i in il}))
    print("  largest:", [(i.filename, i.file_size, i.compress_size) for i in sorted(il, key=lambda i: -i.file_size)[:6]])
P
}

valid() {
  cd "$LAB"; local J="${JAVA_HOME_21_X64:-/usr/lib/jvm/temurin-21-jdk-amd64}/bin/java" D A2 s
  D="$(cat execroot.txt)/$(cat deploy.txt)"; A2="$(cat execroot.txt)/$(cat aapt2.txt)"
  for s in a0 b0; do
    last 5 "$J" -cp "$D" com.android.tools.build.bundletool.BundleToolMain validate --bundle="$s.aab"
    last 3 "$J" -cp "$D" com.android.tools.build.bundletool.BundleToolMain build-apks --bundle="$s.aab" --output="$s.apks" --aapt2="$A2" --overwrite
    last 3 "$J" -cp "$D" com.android.tools.build.bundletool.BundleToolMain build-apks --bundle="$s.aab" --output="$s-universal.apks" --mode=universal --aapt2="$A2" --overwrite
  done
  python3 - a0.apks b0.apks a0-universal.apks b0-universal.apks <<'P'
import sys, zipfile, hashlib
def inner(f):
    z = zipfile.ZipFile(f); r = {}
    for i in z.infolist():
        b = z.read(i)
        if i.filename.endswith(".apk"):
            import io
            zz = zipfile.ZipFile(io.BytesIO(b)); r[i.filename] = (hashlib.sha256(b).hexdigest()[:16], len(zz.infolist()))
        else: r[i.filename] = (hashlib.sha256(b).hexdigest()[:16], 0)
    return r
for x, y in ((sys.argv[1], sys.argv[2]), (sys.argv[3], sys.argv[4])):
    a, b = inner(x), inner(y)
    same = [k for k in a if b.get(k) == a[k]]
    print(f"{x} vs {y}: {len(a)} / {len(b)} members, {len(same)} identical (sha256 of each APK)")
    for k in sorted(set(a) | set(b)):
        if a.get(k) != b.get(k): print("  differs:", k, a.get(k), b.get(k))
P
}

tests() {
  cd "$W"; local t=$SECONDS
  last 6 bazel test -c opt //:android_release_bundle_test --test_output=errors; echo "bundle test: $((SECONDS - t)) s"
  bazel shutdown
  cd "$HEAD/rules_flutter"; t=$SECONDS
  last 8 bazel test //flutter/private/android_model/... --test_output=errors; echo "android_model tests: $((SECONDS - t)) s"
  bazel shutdown
}

e2e() {
  # main ($WA) vs prototype ($W): a Dart edit, then -c opt //:android_release_bundle; one server at a time (blocks.py)
  cd "$WA"; local t=$SECONDS
  last 3 bazel build -c opt //:android_release_bundle; echo "main first build: $((SECONDS - t)) s"; bazel shutdown
  export VARIANTS="main=$WA proto=$W"
  python3 "$L/blocks.py" "Dart edit to signed release AAB (android_template, -c opt)" 4 1 \
    'sed -i "s|You have pushed the button[^'"'"']*:|You have pushed the button ($RANDOM$RANDOM) times:|" lib/main.dart' \
    'p=${PWD#$GITHUB_WORKSPACE/}; bazel build -c opt //:android_release_bundle --profile=/tmp/lab/p-${p%%/*}-$RANDOM.json.gz'
  python3 - /tmp/lab <<'P'
import gzip, json, sys, glob, statistics as st
for side in ("base", "head"):
    v = []
    for p in sorted(glob.glob(f"{sys.argv[1]}/p-{side}-*.json.gz")):
        ev = json.load(gzip.open(p)); ev = ev["traceEvents"] if isinstance(ev, dict) else ev
        b = [e["dur"] / 1e6 for e in ev if e.get("ph") == "X" and str(e.get("name", "")).startswith("Bundling ")]
        if b: v.append(max(b))
    if v: print(f"RdfBundle action in the builds, {side}: median {st.median(v):.2f} s ({min(v):.2f}..{max(v):.2f}), n={len(v)}")
P
  # the same edit on both sides: same bytes?
  for d in "$WA" "$W"; do (cd "$d" && sed -i "s|You have pushed the button[^']*:|You have pushed the button (same) times:|" lib/main.dart && bazel build -c opt //:android_release_bundle > /dev/null 2>&1 && p=${d#$GITHUB_WORKSPACE/} && cp -L bazel-bin/android_release_bundle.aab "$LAB/${p%%/*}.aab"; bazel shutdown); done
  ls -l "$LAB"/*.aab | tail -3
  cmp "$LAB/base.aab" "$LAB/head.aab" && echo "SAME BYTES: main's AAB and the prototype's after the same edit" || python3 "$L/zipcmp.py" main="$LAB/base.aab" proto="$LAB/head.aab" | head -40
}

smoke check
section build build
section micro micro build
section same same micro
section valid valid micro
section tests tests build
# section e2e e2e build  (round 1 measured it)
finish
