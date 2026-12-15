#!/usr/bin/env bash
# L7 devloop-linux: flutter_dev (Bazel builds, the stock tool runs) against stock `flutter run`, Linux desktop, e2e/stock_dev_loop,
# Flutter 3.47.7 (the workspace's line), under Xvfb: command to app.started (built, and after a Dart edit), save to reloaded, hot restart.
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
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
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
  local SB="$S/build/linux/x64/release/bundle"
  echo "#### flutter_assets, file by file"; (cd "$W/$B/data/flutter_assets" && find . -type f -printf "%s %p\n" | sort -k2) > /tmp/fa-b; (cd "$SB/data/flutter_assets" && find . -type f -printf "%s %p\n" | sort -k2) > /tmp/fa-s
  join -1 2 -2 2 -a1 -a2 -e - -o 0,1.1,2.1 /tmp/fa-b /tmp/fa-s | sed "s/^/  bazel|stock: /"
  echo "#### the runner executable: bazel app_linux against stock counter"; for x in "$W/$B/app_linux" "$SB/counter"; do echo "$x: $(stat -c %s "$x") bytes"; file "$x" | cut -d: -f2; size -A "$x" | awk '$1 ~ /^\./ {print "   ", $1, $2}' | sort -k2 -n -r | head -12; done
  echo "#### lib/: what each bundle ships"; ls -la "$W/$B/lib" "$SB/lib"
  echo "#### engine library: same bytes?"; cmp "$W/$B/lib/libflutter_linux_gtk.so" "$SB/lib/libflutter_linux_gtk.so" && echo identical
  # Lab fix: the bundle copies the engine's library only, not its 31 headers; then the release app must still start.
  python3 - "$BASE/rules_flutter/flutter/private/flutter_linux_application.bzl" <<'Q'
import sys
p = sys.argv[1]; s = open(p).read(); a = "            engine_basenames = [(f.path, f.basename) for f in engine_files],"
assert s.count(a) == 1; open(p, "w").write(s.replace(a, a[:-2] + ' if not f.basename.endswith(".h")],'))
Q
  last 3 bazel build -c opt //:app_linux; echo "#### lib/ with the fix"; ls -la "$W/$B/lib"; du -sb "$W/$B"
  pgrep -x Xvfb > /dev/null || { (Xvfb :99 -screen 0 1280x1024x24 > /dev/null 2>&1 &); sleep 2; }
  (cd "$W/$B" && timeout 12 ./app_linux > /tmp/run-fixed.log 2>&1; echo "release app with the fix: exit $? after 12 s (124 = still running)"; tail -5 /tmp/run-fixed.log)
  git -C "$BASE" checkout -q -- rules_flutter/flutter/private/flutter_linux_application.bzl
  bazel shutdown
}

smoke check
section setup setup
section fdev fdev setup
section loop loop setup fdev
section release release setup
finish
