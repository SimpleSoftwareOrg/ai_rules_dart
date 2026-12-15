#!/usr/bin/env bash
# L7 debug-abis: a debug Android app for ONE device packs the engine of three ABIs (the model's abiFilters), where stock
# `flutter run` builds the device's ABI only. e2e/android_plugins on main: //:app_apk (3 ABIs, A) against the same app with
# abis = ["x86_64"] (B): APK size, the whole APK after a Dart edit (12 pairs), adb install and start on the emulator (12 rounds).
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
printf 'common --noshow_progress\ncommon --color=no\ncommon --repository_cache=%s\n' "$RUNNER_TEMP/repo-cache" >> ~/.bazelrc
source "$L/setup.sh"; source "$L/sides.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
sudo chmod 666 /dev/kvm
SECTION_LIMIT=900
W="$BASE/rules_flutter/e2e/android_plugins"

check() {
  python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/inst.py"
  cd "$W"; cat >> BUILD.bazel <<'B'

# Lab: the same debug app for one ABI (the emulator's), as stock `flutter run` builds it for that device.
flutter_android_app(
    name = "app_x64",
    abis = ["x86_64"],
    application = ":counter",
    native_built_elsewhere = [":jni"],
)
B
}
runtime() {
  cd "$BASE/rules_flutter/e2e/integration_android"
  last 3 bazel build @flutter_android_headless_runtime//:adb @flutter_android_headless_runtime//:emulator_files
  R=$(dirname "$(dirname "$(dirname "$(realpath "$(bazel cquery --output=files @flutter_android_headless_runtime//:adb 2>/dev/null | tail -1 | sed "s|^external|$(bazel info output_base 2>/dev/null)/external|")")")")")
  echo "$R" > /tmp/runtime-repo; bazel shutdown
}
builds() {
  cd "$W"; local t
  # Both apps once (untimed: the first run of each variant), sizes, then one untimed edit build of each.
  last 3 bazel build -c dbg //:app_apk //:app_x64_apk
  cp -L bazel-bin/app_apk.apk /tmp/A.apk; cp -L bazel-bin/app_x64_apk.apk /tmp/B.apk; ls -la /tmp/A.apk /tmp/B.apk
  for s in app_apk app_x64_apk; do sed -i "s|rdf-dart-[0-9a-zA-Z]*|rdf-dart-w$s|" lib/main.dart; last 2 bazel build -c dbg --disk_cache= "//:$s"; done
  # The whole debug APK after a Dart edit: 12 pairs, the order alternating (A B, B A, ...); every build follows an edit.
  for i in $(seq 1 12); do for s in $([ $((i % 2)) = 1 ] && echo "A:app_apk B:app_x64_apk" || echo "B:app_x64_apk A:app_apk"); do
    sed -i "s|rdf-dart-[0-9a-zA-Z]*|rdf-dart-$i${s%%:*}|" lib/main.dart; t=$(date +%s.%N)
    bazel build -c dbg --disk_cache= "//:${s#*:}" > /tmp/e.log 2>&1 || { tail -100 /tmp/e.log; exit 1; }
    echo "edit ${s%%:*} $(python3 -c "print(f'{$(date +%s.%N)-$t:.3f}')")"; done; done | tee /tmp/edits.txt
  python3 - <<'Q'
import statistics as st, math
v = {"A": [], "B": []}
for l in open("/tmp/edits.txt"): _, s, t = l.split(); v[s].append(float(t))
d = [b - a for a, b in zip(v["A"], v["B"])]; w = sum(x < 0 for x in d); n = len(d); e = max(w, n - w)
p = min(1.0, 2 * sum(math.comb(n, j) for j in range(e, n + 1)) / 2 ** n)
print(f"| Dart edit, whole debug APK | A 3 ABIs | B x86_64 | B-A median of pairs | B faster | p |\n|---|---|---|---|---|---|\n| s | {st.median(v['A']):.3f} ({min(v['A']):.3f}..{max(v['A']):.3f}) | {st.median(v['B']):.3f} ({min(v['B']):.3f}..{max(v['B']):.3f}) | {st.median(d):+.3f} | {w}/{n} | {p:.4f} |")
Q
  bazel shutdown
}
inst_ab() { python3 "$L/inst.py" "$(cat /tmp/runtime-repo)" 12 "A-3abis=/tmp/A.apk:dev.rdf.counter" "B-x86_64=/tmp/B.apk:dev.rdf.counter"; }

smoke check
section runtime runtime
section builds builds
section install inst_ab runtime builds
finish
