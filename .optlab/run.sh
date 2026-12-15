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
first_build() {
  cd "$W"; local t=$SECONDS; last 3 bazel build -c dbg //:app_linux; echo "first debug build of //:app_linux: $((SECONDS - t)) s"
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

noop() {
  cd "$W"; local i v t0 t1 ev="$RUNNER_TEMP/ev.json"
  local G="--output_groups=+flutter_stock_dev,+flutter_stock_dev_generated,+flutter_stock_dev_seed" A="--aspects=@@ai_rules_flutter+//flutter:dev_files.bzl%flutter_dev_files"
  last 3 bazel build -c dbg "$A" "$G" "--build_event_json_file=$ev" -- //:app_linux
  ls -l "$ev"; python3 - "$ev" <<'Q'
import json, sys, collections
n = collections.Counter(); files = 0; sizes = collections.Counter()
for l in open(sys.argv[1]):
    e = json.loads(l); k = next(iter(e["id"])); n[k] += 1; sizes[k] += len(l)
    if k == "namedSet": files += len(e.get("namedSetOfFiles", {}).get("files", []))
print("BEP events by kind (count, bytes):", {k: (n[k], sizes[k]) for k in n}, "files in named sets:", files)
Q
  : > "$O/noop.txt"
  for i in $(seq 1 12); do
    for v in $(python3 -c "import random; random.seed($i); l=['P','B','F','FN','FC']; random.shuffle(l); print(' '.join(l))"); do
      case $v in
        P) args=(-c dbg) ;;
        B) args=(-c dbg "--build_event_json_file=$ev") ;;
        F) args=(-c dbg "$A" "$G" "--build_event_json_file=$ev") ;;
        FN) args=(-c dbg "$A" "$G") ;;
        FC) args=(-c dbg "$A" "$G" "--build_event_json_file=$ev" --nobuild_event_json_file_path_conversion) ;;
      esac
      t0=$(date +%s.%N); bazel build "${args[@]}" -- //:app_linux > /tmp/n.log 2>&1 || { tail /tmp/n.log; return 1; }; t1=$(date +%s.%N)
      echo "$v $(python3 -c "print(f'{$t1-$t0:.3f}')") $(grep -o 'Elapsed time: [0-9.]*' /tmp/n.log | grep -o '[0-9.]*$')" >> "$O/noop.txt"
    done
  done
  python3 - "$O/noop.txt" <<'Q'
import sys, statistics as st, collections
w = collections.defaultdict(list); e = collections.defaultdict(list)
for l in open(sys.argv[1]): v, a, b = l.split(); w[v].append(float(a)); e[v].append(float(b))
what = {"P": "plain no-op build", "B": "+ BEP JSON file", "F": "flutter_dev's (aspect, 3 groups, BEP)", "FN": "flutter_dev's without BEP", "FC": "flutter_dev's, BEP without path conversion"}
for v in ("P", "B", "F", "FN", "FC"):
    print(f"| {what[v]} | wall median {st.median(w[v]):.3f} s ({min(w[v]):.3f}..{max(w[v]):.3f}) | Bazel's elapsed {st.median(e[v]):.3f} | n={len(w[v])} |")
Q
}

after() {
  (Xvfb :99 -screen 0 1280x1024x24 > /dev/null 2>&1 &) ; sleep 2
  cd "$W"; local i t0 t1 OB; OB=$(bazel info output_base 2> /dev/null)
  local FD="[\"$RUNNER_TEMP/fd.sh\", \"run\", \"--bazel-target=//:app_linux\", \"--bazel-flutter=$F\", \"-d\", \"linux\", \"--machine\"]"
  python3 "$L/hand.py" "$O" 1 "$W" "$FD" > /dev/null 2>&1 || true
  : > "$O/after.txt"
  for i in 1 2 3 4 5 6; do
    touch /tmp/mark; sleep 1
    python3 "$L/hand.py" "$O" 1 "$W" "$FD" > /tmp/h.txt 2>&1 || true; grep '^plain' /tmp/h.txt
    if [ $i = 1 ]; then
      echo "files the launch changed in the workspace (outside bazel-*):"; find "$W" -newer /tmp/mark -type f -not -path '*/bazel-*' 2> /dev/null | sed "s|$W/||" | head -30
      echo "files the launch changed under the output base's execroot:"; find "$OB/execroot" -newer /tmp/mark -type f 2> /dev/null | sed "s|$OB/||" | head -20
    fi
    for v in after again; do
      t0=$(date +%s.%N); bazel build -c dbg -- //:app_linux > /tmp/n.log 2>&1; t1=$(date +%s.%N)
      echo "$v $(python3 -c "print(f'{$t1-$t0:.3f}')") $(grep -o 'Elapsed time: [0-9.]*' /tmp/n.log | grep -o '[0-9.]*$')" | tee -a "$O/after.txt"
    done
  done
  bazel build -c dbg --explain="$O/explain.txt" --verbose_explanations -- //:app_linux > /dev/null 2>&1; head -20 "$O/explain.txt"
  python3 "$L/hand.py" "$O" 1 "$W" "$FD" > /dev/null 2>&1 || true
  bazel build -c dbg --explain="$O/explain2.txt" --verbose_explanations --profile="$O/after.json.gz" -- //:app_linux 2>&1 | tail -3; head -20 "$O/explain2.txt"
  python3 "$L/prof.py" "$O/after.json.gz" --top 15 2>&1 | head -30 || true
}

smoke check
# round 3 (round 2, run 49469340080: flutter_dev's flags cost nothing, every no-op variant 0.24-0.25 s of Bazel's elapsed):
# a no-op build right after a flutter_dev launch against one after a no-op, and what the launch changed
section setup setup
section fdev fdev setup
section after after fdev
finish
