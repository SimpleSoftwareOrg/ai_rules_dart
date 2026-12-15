#!/usr/bin/env bash
# L7 parity-linux-debug: as parity-linux, for the DEBUG bundle (`-c dbg` / `flutter build linux --debug`, what `flutter run -d linux`
# starts). parity-linux: the Linux desktop release bundle of the same app from the rules (main, `flutter_linux_app`) and from stock
# `flutter build linux --release` (Flutter 3.47.7), file by file (lib/linuxcmp.py: tree, bytes, ELF type, RUNPATH, NEEDED,
# .symtab/.debug, build-id, native-assets manifest), and whether each bundle starts under Xvfb. Apps: e2e/build_hooks (code
# assets from three build hooks: sqlite3, native_add, native_link) and e2e/linux_example (the plain app, stock runner files).
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
printf 'common --noshow_progress\ncommon --color=no\ncommon --repository_cache=%s\n' "$RUNNER_TEMP/repo-cache" >> ~/.bazelrc
source "$L/sides.sh"
SECTION_LIMIT=900
E2="$HEAD/rules_flutter/e2e"; F="$RUNNER_TEMP/flutter-3.47.7"; S="$RUNNER_TEMP/stock"
export DISPLAY=:99 LIBGL_ALWAYS_SOFTWARE=1

check() { python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/linuxcmp.py"; python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/vmsrc.py"; test -d "$E2/build_hooks/linux/runner"; }
setup() {
  local t=$SECONDS
  sudo apt-get update -qq > /dev/null 2>&1 || true
  last 3 sudo apt-get install -y -qq xvfb clang cmake ninja-build pkg-config g++ libgtk-3-dev liblzma-dev libegl1 libgles2 libgl1-mesa-dri
  echo "apt: $((SECONDS - t)) s"; t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  "$F/bin/flutter" config --no-analytics > /dev/null 2>&1 || true; "$F/bin/flutter" --disable-analytics > /dev/null 2>&1 || true
  last 3 "$F/bin/flutter" --version; last 3 "$F/bin/flutter" precache --linux; echo "Flutter: $((SECONDS - t)) s"
  (Xvfb :99 -screen 0 1280x1024x24 > /dev/null 2>&1 &); sleep 1
}

bazel_side() { # WS TARGET
  cd "$E2/$1"; local t=$SECONDS
  last 5 bazel build -c dbg "$2"; echo "$1: bazel build -c dbg $2: $((SECONDS - t)) s"
  bazel cquery -c dbg --output=files "$2" 2> /dev/null | head -20 || true
  mkdir -p "$O/$1-bazel"; local d; d=$(bazel cquery -c dbg --output=files "$2" 2> /dev/null | while read -r x; do [ -d "$x" ] && echo "$x"; done | head -1)
  echo "bundle dir: $d"; cp -rL "$d/." "$O/$1-bazel/"; ls -la "$O/$1-bazel" "$O/$1-bazel/lib"
  bazel shutdown
}
stock_side() { # WS NAME
  mkdir -p "$S"; cp -r "$E2/$1" "$S/$1"; cd "$S/$1"; rm -rf bazel-* .bazelrc*
  # The rules' sqlite3 user define names Bazel's copy of the amalgamation; the stock tool downloads its prebuilt library instead.
  python3 - pubspec.yaml <<'Q'
import re, sys
p = sys.argv[1]; s = open(p).read(); s2 = re.sub(r"\nhooks:\n(?:[ #].*\n|\n)*", "\n", s + "\n"); open(p, "w").write(s2)
print("pubspec without hooks:", s2 != s + "\n")
Q
  # The e2e's runner files are the rules' (they use GTK_APP_ID, which only the rules define): the stock build gets the
  # stock template's runner, as `flutter create` writes it.
  rm -rf linux
  last 5 "$F/bin/flutter" create --platforms=linux --project-name "$2" .
  ls linux; git -C "$E2/$1" status --short . | head || true
  local t=$SECONDS; last 8 "$F/bin/flutter" build linux --debug; echo "$1: stock flutter build linux --debug: $((SECONDS - t)) s"
  cp -r build/linux/x64/debug/bundle "$O/$1-stock"; ls -la "$O/$1-stock" "$O/$1-stock/lib"
}
compare() { # WS
  python3 "$L/linuxcmp.py" "bazel=$O/$1-bazel" "stock=$O/$1-stock" | grep -v "^| lib/fl\|^| lib/flutter_linux.h" | tee "$O/$1-linux.md"
  local side exe
  du -sk "$O/$1-bazel" "$O/$1-stock"; find "$O/$1-bazel/data" "$O/$1-stock/data" -type f -size +100k -exec ls -la {} + || true
  for side in bazel stock; do
    exe=$(find "$O/$1-$side" -maxdepth 1 -type f -perm -u+x | head -1)
    local rc=0; (cd "$O/$1-$side" && timeout 10 "$exe" > "$O/$1-$side-run.log" 2>&1) || rc=$?
    echo "$1 $side: $(basename "$exe") exit $rc after 10 s (124 = still running)"; grep -v "dbind\|Atk-CRITICAL\|^$" "$O/$1-$side-run.log" | tail -6 || true
  done
}

vmsvc() { # each debug bundle of linux_example: its VM service's scripts and their source text (lib/vmsrc.py)
  local side exe url
  for side in bazel stock; do
    exe=$(find "$O/linux_example-$side" -maxdepth 1 -type f -perm -u+x | head -1)
    (cd "$O/linux_example-$side" && exec timeout 60 "$exe" > "$O/vm-$side.log" 2>&1) &
    url=""; for _ in $(seq 40); do url=$(grep -o 'http://127.0.0.1:[0-9]*/[^ ]*/' "$O/vm-$side.log" | head -1 || true); [ -n "$url" ] && break; sleep 1; done
    echo "== $side: $url"; sleep 5
    python3 "$L/vmsrc.py" "$url" "$O/vm-$side.json"
    pkill -f "$exe" || true; wait || true
  done
}
hooks_bazel() { bazel_side build_hooks //:app_linux; }
hooks_stock() { stock_side build_hooks build_hooks; }
hooks_compare() { compare build_hooks; }
plain_bazel() { bazel_side linux_example //:app; }
plain_stock() { stock_side linux_example linux_example; }
plain_compare() { compare linux_example; }

smoke check
section setup setup
section plain_bazel plain_bazel
section plain_stock plain_stock setup
section plain_compare plain_compare plain_bazel plain_stock
section vmsvc vmsvc plain_bazel plain_stock setup
finish
