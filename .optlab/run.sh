#!/usr/bin/env bash
# L7 devloop-linux: flutter_dev (Bazel builds, the stock tool runs) against stock `flutter run`, Linux desktop, e2e/stock_dev_loop,
# Flutter 3.50.1, under Xvfb: command to app.started (built, and after a Dart edit), save to reloaded, hot restart.
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
printf 'common --noshow_progress\ncommon --color=no\ncommon --repository_cache=%s\n' "$RUNNER_TEMP/repo-cache" >> ~/.bazelrc
W="$BASE/rules_flutter/e2e/stock_dev_loop"; S="$RUNNER_TEMP/stock/stock_dev_loop"; F="$RUNNER_TEMP/flutter"
export PATH="$F/bin:$PATH" DISPLAY=:99 LIBGL_ALWAYS_SOFTWARE=1

check() {
  python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/devloop.py"; python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/dircmp.py"; grep -q "  void _incrementCounter() {" "$W/lib/main.dart"
}
setup() {
  local t=$SECONDS
  sudo apt-get update -qq > /dev/null 2>&1 || true
  last 3 sudo apt-get install -y -qq xvfb clang cmake ninja-build pkg-config g++ libgtk-3-dev liblzma-dev libegl1 libgles2 libgl1-mesa-dri
  echo "apt: $((SECONDS - t)) s"; t=$SECONDS
  git clone -q --depth 1 -b 3.50.1 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 3 flutter --version; last 3 flutter precache --linux; echo "Flutter: $((SECONDS - t)) s"
  mkdir -p "$(dirname "$S")"; cp -r "$W" "$S"; cd "$S"; last 3 flutter pub get
}
fdev() {
  cd "$W"; local t=$SECONDS
  last 3 bazel run --script_path="$RUNNER_TEMP/fd.sh" @rules_flutter//tools/flutter_dev; echo "flutter_dev built in $((SECONDS - t)) s"
  t=$SECONDS; last 3 bazel build -c dbg //:app_linux; echo "first debug build of //:app_linux: $((SECONDS - t)) s"
}
loop() {
  (Xvfb :99 -screen 0 1280x1024x24 > /dev/null 2>&1 &) ; sleep 2
  python3 "$L/devloop.py" "$O/devloop.json" 4 3 6 3 \
    "stock=$S=[\"flutter\", \"run\", \"-d\", \"linux\", \"--machine\"]" \
    "flutter_dev=$W=[\"$RUNNER_TEMP/fd.sh\", \"run\", \"--bazel-target=//:app_linux\", \"--bazel-flutter=$F\", \"-d\", \"linux\", \"--machine\"]"
}
release() {
  cd "$S"; local t=$SECONDS; last 5 flutter build linux --release; echo "stock flutter build linux --release (first): $((SECONDS - t)) s"
  cd "$W"; t=$SECONDS; last 3 bazel build -c opt --profile="$O/linux-opt.json.gz" //:app_linux; echo "bazel build -c opt //:app_linux (after the debug builds): $((SECONDS - t)) s"
  python3 "$L/prof.py" "$O/linux-opt.json.gz" --top 25
  local B; B=$(bazel cquery -c opt --output=files //:app_linux 2> /dev/null | tail -1); echo "bundle: $B"
  python3 "$L/dircmp.py" "bazel=$W/$B" "stock=$S/build/linux/x64/release/bundle"
  bazel shutdown
}

smoke check
section setup setup
section fdev fdev setup
section loop loop setup fdev
section release release setup
finish
