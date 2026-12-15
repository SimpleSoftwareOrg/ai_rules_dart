#!/usr/bin/env bash
# L7 fd-handover: flutter_dev's start costs 0.5-0.8 s before the stock tool runs (the "handover"; stock 3.76 s to
# app.started, flutter_dev 4.86 s, of which the injected restart is #836). Where does it go? e2e/stock_dev_loop, Linux,
# Flutter 3.47.7, warm, nothing changed: launches with and without strace (execve, exit_group) to see each process
# flutter_dev starts before the stock tool and how long it runs; then the same Bazel no-op build alone.
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
printf 'common --noshow_progress\ncommon --color=no\ncommon --repository_cache=%s\n' "$RUNNER_TEMP/repo-cache" >> ~/.bazelrc
W="$HEAD/rules_flutter/e2e/stock_dev_loop"; F="$RUNNER_TEMP/flutter"
export PATH="$F/bin:$PATH" DISPLAY=:99 LIBGL_ALWAYS_SOFTWARE=1
sudo fallocate -l 6G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap

check() {
  python3 -m py_compile "$L/hand.py"
}
setup() {
  local t=$SECONDS
  sudo apt-get update -qq > /dev/null 2>&1 || true
  last 3 sudo apt-get install -y -qq xvfb strace clang cmake ninja-build pkg-config g++ libgtk-3-dev liblzma-dev libegl1 libgles2 libgl1-mesa-dri
  echo "apt: $((SECONDS - t)) s"; t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 3 flutter --version; last 3 flutter precache --linux; echo "Flutter: $((SECONDS - t)) s"
}
fdev() {
  cd "$W"; local t=$SECONDS
  last 3 bazel run --script_path="$RUNNER_TEMP/fd.sh" @rules_flutter//tools/flutter_dev; echo "flutter_dev built in $((SECONDS - t)) s"
  head -c 600 "$RUNNER_TEMP/fd.sh"; echo
  t=$SECONDS; last 3 bazel build -c dbg //:app_linux; echo "first debug build of //:app_linux: $((SECONDS - t)) s"
}
hand() {
  (Xvfb :99 -screen 0 1280x1024x24 > /dev/null 2>&1 &) ; sleep 2
  cd "$W"
  python3 "$L/hand.py" "$O" 1 "$W" "[\"$RUNNER_TEMP/fd.sh\", \"run\", \"--bazel-target=//:app_linux\", \"--bazel-flutter=$F\", \"-d\", \"linux\", \"--machine\"]" > /dev/null 2>&1 || true
  python3 "$L/hand.py" "$O" 6 "$W" "[\"$RUNNER_TEMP/fd.sh\", \"run\", \"--bazel-target=//:app_linux\", \"--bazel-flutter=$F\", \"-d\", \"linux\", \"--machine\"]"
}
alone() {
  cd "$W"; local i t0 t1
  echo "Bazel no-op builds alone (warm server), as a shell would run them:"
  for i in 1 2 3 4 5 6; do
    t0=$(date +%s.%N); bazel build -c dbg //:app_linux > /dev/null 2>&1; t1=$(date +%s.%N)
    python3 -c "print(f'  bazel build -c dbg //:app_linux: {$t1-$t0:.3f} s')"
  done
  for i in 1 2 3; do
    t0=$(date +%s.%N); bazel info output_base > /dev/null 2>&1; t1=$(date +%s.%N)
    python3 -c "print(f'  bazel info output_base: {$t1-$t0:.3f} s')"
  done
  for i in 1 2 3; do
    t0=$(date +%s.%N); "$RUNNER_TEMP/fd.sh" --help > /dev/null 2>&1; t1=$(date +%s.%N)
    python3 -c "print(f'  fd.sh --help (flutter_dev start alone): {$t1-$t0:.3f} s')"
  done
}

smoke check
section setup setup
section fdev fdev setup
section hand hand fdev
section alone alone fdev
finish
