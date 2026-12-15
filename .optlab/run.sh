#!/usr/bin/env bash
# L7 linux-pie: the Linux runner as stock links it: position-independent (-fPIE/-pie), with a build-id, and RUNPATH
# $ORIGIN/lib only (the toolchain feature runtime_library_search_directories off for the runner's link, so Bazel's
# _solib_ and runfiles search paths are not written). BASE = main, HEAD = the patch. Both release bundles of
# e2e/build_hooks (three code assets) and e2e/linux_example, compared file by file (lib/linuxcmp.py), each started
# under Xvfb; then HEAD's Linux tests (linux_example, build_hooks, integration_linux under Xvfb).
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
printf 'common --noshow_progress\ncommon --color=no\ncommon --repository_cache=%s\n' "$RUNNER_TEMP/repo-cache" >> ~/.bazelrc
source "$L/sides.sh"
SECTION_LIMIT=900
export DISPLAY=:99 LIBGL_ALWAYS_SOFTWARE=1

check() { python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/linuxcmp.py"; grep -q runtime_library_search_directories "$HEAD/rules_flutter/flutter/private/flutter_linux_application.bzl"; }
setup() {
  sudo apt-get update -qq > /dev/null 2>&1 || true
  last 3 sudo apt-get install -y -qq xvfb libgtk-3-0 libegl1 libgles2 libgl1-mesa-dri
  (Xvfb :99 -screen 0 1280x1024x24 > /dev/null 2>&1 &); sleep 1
}
side() { # ROOT NAME WS TARGET
  cd "$1/rules_flutter/e2e/$3"; local t=$SECONDS
  last 5 bazel build -c opt "$4"; echo "$2 $3: bazel build -c opt $4: $((SECONDS - t)) s"
  local d; d=$(bazel cquery -c opt --output=files "$4" 2> /dev/null | while read -r x; do [ -d "$x" ] && echo "$x"; done | head -1)
  mkdir -p "$O/$3-$2"; cp -rL "$d/." "$O/$3-$2/"
  bazel shutdown
}
compare() { # WS
  python3 "$L/linuxcmp.py" "main=$O/$1-main" "patch=$O/$1-patch" | grep -v '^| lib/fl\|^| lib/flutter_linux.h' | tee "$O/$1-linux.md"
  local side exe rc
  for side in main patch; do
    exe=$(find "$O/$1-$side" -maxdepth 1 -type f -perm -u+x | head -1)
    rc=0; (cd "$O/$1-$side" && timeout 10 "$exe" > "$O/$1-$side-run.log" 2>&1) || rc=$?
    echo "$1 $side: $(basename "$exe") exit $rc after 10 s (124 = still running)"; grep -v "dbind\|Atk-CRITICAL\|^$" "$O/$1-$side-run.log" | tail -5 || true
    [ "$rc" = 124 ] || return 1
  done
}
tests() {
  local t
  cd "$HEAD/rules_flutter/e2e/linux_example"; t=$SECONDS
  last 25 bazel test -c opt //:linux_app_build_test //:linux_bazel_runner_build_test //:verify_linux_bundle_test //:verify_window_title_test; echo "linux_example tests: $((SECONDS - t)) s"; bazel shutdown
  cd "$HEAD/rules_flutter/e2e/build_hooks"; t=$SECONDS
  last 10 bazel test //:app_linux_build_test; echo "build_hooks: $((SECONDS - t)) s"; bazel shutdown
  cd "$HEAD/rules_flutter/e2e/integration_linux"; t=$SECONDS
  last 25 bazel test //:app_test --test_output=errors; echo "integration_linux: $((SECONDS - t)) s"; bazel shutdown
}

hooks_main() { side "$BASE" main build_hooks //:app_linux; }
hooks_patch() { side "$HEAD" patch build_hooks //:app_linux; }
plain_main() { side "$BASE" main linux_example //:app; }
plain_patch() { side "$HEAD" patch linux_example //:app; }
hooks_compare() { compare build_hooks; }
plain_compare() { compare linux_example; }

smoke check
section setup setup
section hooks_main hooks_main
section hooks_patch hooks_patch
section hooks_compare hooks_compare hooks_main hooks_patch setup
section plain_main plain_main
section plain_patch plain_patch
section plain_compare plain_compare plain_main plain_patch setup
section tests tests setup
finish
