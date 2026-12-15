#!/usr/bin/env bash
# L7 android-seed: #836 launches the seed (Bazel's kernel with the stock tool's file URIs) on Linux and drops flutter_dev's
# injected hot restart. On Android the kernel is inside the APK, so the seed needs an APK of its own. This run bounds the
# gain on an emulator: the Bazel debug APK of e2e/stock_dev_loop (x86_64) with kernel_blob.bin replaced by seed.dill
# (python repack + zipalign + apksigner with the rules' debug key; each step timed), handed to flutter_dev through the lab
# override FLUTTER_DEV_LAB_APK (no restart). Sides through --machine as an IDE drives it: fd_main (as on main: Bazel's
# APK, restart), fd_seed (seed APK, no restart), fd_norestart (--bazel-no-restart: what the restart is for).
# Timed: starts alternating fd_main / fd_seed (each start installs: the other APK was installed last, as after an edit),
# then relaunches without an install; hot reload and hot restart times. Checks per side: breakpoints at start (lib/ and
# another package), reload, restart, as in #836.
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
source "$L/setup.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
sudo chmod 666 /dev/kvm
SECTION_LIMIT=1000
W="$HEAD/rules_flutter/e2e/stock_dev_loop"; F="$RUNNER_TEMP/flutter"
BT="$ANDROID_HOME/build-tools/36.0.0"; ADB="$ANDROID_HOME/platform-tools/adb"
export PATH="$F/bin:$PATH" LAB_DART="$F/bin/dart" LAB_BP="$L/bp.dart" LAB_TIMED="fd_main fd_seed" RELAUNCHES=3

check() {
  python3 -c "import ast,sys; [ast.parse(open(f).read()) for f in sys.argv[1:]]" "$L/devloop_android.py" "$L/emu.py" "$L/repack.py"
  grep -q "  Widget build(BuildContext context) {" "$W/lib/main.dart"; grep -q "_counter++" "$W/lib/main.dart"
  grep -q FLUTTER_DEV_LAB_APK "$HEAD/rules_flutter/tools/flutter_dev/lib/flutter_dev.dart"
  ls "$BT/apksigner" "$BT/zipalign" "$ADB"
}
setup() {
  local t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 3 flutter --version; last 3 flutter precache --android; echo "Flutter: $((SECONDS - t)) s"
}
runtime() {
  cd "$HEAD/rules_flutter/e2e/integration_android"; local t=$SECONDS
  last 3 bazel build @flutter_android_headless_runtime//:adb @flutter_android_headless_runtime//:emulator_files
  R=$(dirname "$(dirname "$(dirname "$(realpath "$(bazel cquery --output=files @flutter_android_headless_runtime//:adb 2>/dev/null | tail -1 | sed "s|^external|$(bazel info output_base 2>/dev/null)/external|")")")")")
  echo "$R" > /tmp/runtime-repo; bazel shutdown; echo "runtime: $((SECONDS - t)) s"
  python3 "$L/emu.py" "$R" "$ADB"
  "$ADB" devices -l
}
fdev() {
  cd "$W"; local t=$SECONDS
  last 3 bazel run --script_path="$RUNNER_TEMP/fd.sh" @rules_flutter//tools/flutter_dev; echo "flutter_dev built in $((SECONDS - t)) s"
  t=$SECONDS; last 3 bazel build -c dbg //:app_x64; echo "first debug build of //:app_x64: $((SECONDS - t)) s"
  ls -l "$(readlink -f bazel-bin/android_apk.apk)"
}
loop() {
  local fd="\"$RUNNER_TEMP/fd.sh\", \"run\", \"--bazel-target=//:app_x64\", \"--bazel-flutter=$F\", \"-d\", \"emulator-5554\", \"--machine\""
  LAB_SEED_HOOK="O=$O W=$W HEAD=$HEAD L=$L BT=$BT bash -euo pipefail $L/mkseed.sh" \
  python3 "$L/devloop_android.py" "$O/devloop.json" 8 0 3 3 \
    "fd_main=$W=[$fd]" \
    "fd_seed=$W=[\"env\", \"FLUTTER_DEV_LAB_APK=/tmp/seed.apk\", $fd]" \
    "fd_norestart=$W=[$fd, \"--bazel-no-restart\"]"
  grep -h "hot restart after launch" "$O"/devloop-fd_*.log | head -12 || true
}

smoke check
section setup setup
section runtime runtime
section fdev fdev
section loop loop setup runtime fdev
finish
