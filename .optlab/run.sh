#!/usr/bin/env bash
# L7 seed-launch: flutter_dev hot-restarts every debug launch (0.34 s on Linux) because the app starts with Bazel's kernel,
# whose org-dartlang-app URIs no breakpoint binds to. Prototype (env FLUTTER_DEV_LAB_SEED_LAUNCH=1, Linux only): launch a
# copy of the bundle whose kernel_blob.bin is the seed (the same kernel with the stock tool's file URIs) and skip the restart.
# Sides through the --machine protocol, e2e/stock_dev_loop, Flutter 3.47.7, Xvfb: stock `flutter run`, flutter_dev as on
# main, the prototype, and flutter_dev with --bazel-no-restart (what the restart is for). Start times of the first three,
# then per side: does a breakpoint in lib/main.dart resolve (VM service, as the debug adapter asks), does a hot reload and a
# hot restart run the edit.
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
printf 'common --noshow_progress\ncommon --color=no\ncommon --repository_cache=%s\n' "$RUNNER_TEMP/repo-cache" >> ~/.bazelrc
W="$HEAD/rules_flutter/e2e/stock_dev_loop"; S="$RUNNER_TEMP/stock/stock_dev_loop"; F="$RUNNER_TEMP/flutter"
export PATH="$F/bin:$PATH" DISPLAY=:99 LIBGL_ALWAYS_SOFTWARE=1 LAB_DART="$F/bin/dart" LAB_BP="$L/bp.dart" LAB_TIMED="stock fd_main fd_seed"
sudo fallocate -l 6G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap

check() {
  python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/devloop2.py"
  grep -q "  Widget build(BuildContext context) {" "$W/lib/main.dart"; grep -q "_counter++" "$W/lib/main.dart"
  grep -q FLUTTER_DEV_LAB_SEED_LAUNCH "$HEAD/rules_flutter/tools/flutter_dev/lib/flutter_dev.dart"
}
setup() {
  local t=$SECONDS
  sudo apt-get update -qq > /dev/null 2>&1 || true
  last 3 sudo apt-get install -y -qq xvfb clang cmake ninja-build pkg-config g++ libgtk-3-dev liblzma-dev libegl1 libgles2 libgl1-mesa-dri
  echo "apt: $((SECONDS - t)) s"; t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 3 flutter --version; last 3 flutter precache --linux; echo "Flutter: $((SECONDS - t)) s"
  last 3 dart analyze "$L/bp.dart" || true
  mkdir -p "$(dirname "$S")"; cp -r "$W" "$S"; cd "$S"; last 3 flutter pub get
}
fdev() {
  cd "$W"; local t=$SECONDS
  last 3 bazel run --script_path="$RUNNER_TEMP/fd.sh" @rules_flutter//tools/flutter_dev; echo "flutter_dev built in $((SECONDS - t)) s"
  t=$SECONDS; last 3 bazel build -c dbg //:app_linux; echo "first debug build of //:app_linux: $((SECONDS - t)) s"
}
loop() {
  (Xvfb :99 -screen 0 1280x1024x24 > /dev/null 2>&1 &) ; sleep 2
  local fd="\"$RUNNER_TEMP/fd.sh\", \"run\", \"--bazel-target=//:app_linux\", \"--bazel-flutter=$F\", \"-d\", \"linux\", \"--machine\""
  python3 "$L/devloop2.py" "$O/devloop.json" 0 0 0 0 \
    "stock=$S=[\"flutter\", \"run\", \"-d\", \"linux\", \"--machine\"]" \
    "fd_main=$W=[$fd]" \
    "fd_seed=$W=[\"env\", \"FLUTTER_DEV_LAB_SEED_LAUNCH=1\", $fd]" \
    "fd_norestart=$W=[$fd, \"--bazel-no-restart\"]"
  echo "#### the prototype's launch directory"; ls -la "$W/.dart_tool/flutter_dev/launch" "$W/.dart_tool/flutter_dev/launch/data/flutter_assets" > /tmp/ls.txt 2>&1 || true; head -40 /tmp/ls.txt
  grep -h "LAB the app starts\|hot restart after launch" "$O"/devloop-fd_*.log | sort | uniq -c || true
}
unit() {
  cd "$HEAD/rules_flutter"; last 15 bazel test //tools/flutter_dev:flutter_dev_test //tools/flutter_dev:seed_test //tools/flutter_dev:machine_proxy_test
}

tests() {
  cd "$HEAD/rules_flutter"; local t=$SECONDS
  [ -x "$F/bin/dart" ] || git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  "$F/bin/dart" format tools/flutter_dev/lib/flutter_dev.dart; git -C "$HEAD" diff --stat -- rules_flutter/tools/flutter_dev
  last 12 bazel test //tools/flutter_dev:all --test_output=errors; echo "flutter_dev tests: $((SECONDS - t)) s"
}
smoke check
# round 4: the checks passed in round 3 (run 49466653905); only the tests, with the prototype formatted
section tests tests
finish
