#!/usr/bin/env bash
# H25: what a release that carried the compiled modules of package:flutter and its closure would save, weigh and need.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY"; export DC="$T/dc" W="$T/ws"
. "$L/sections.sh"
NC="--modify_execution_info=^Dart(Kernel|Outline).*=+no-cache"
TEST=//packages/pkg0:a_test; APP=//app:app; DEF=--@rules_flutter//flutter:extra_dart_defines=LAB=1

workspace() { # OUT [FLUTTER LINE]
  python3 "$L/gen.py" "$1" "$BASE" --packages 2 --files 5 ${2:+--flutter "$2"}
  python3 - "$1" <<'P'
import re, sys
for path, rule, name, add in (("packages/pkg0/BUILD.bazel", "flutter_test", "a_test", "env_test"), ("app/BUILD.bazel", "flutter_application", "app", "env_app")):
    p = f"{sys.argv[1]}/{path}"; s = open(p).read()
    m = re.search(rf'^{rule}\(\n    name = "{name}",\n.*?^\)\n', s, re.M | re.S)
    open(p, "w").write(s + "\n" + m[0].replace(f'\n    name = "{name}",', f'\n    name = "{add}",\n    defines = ["LAB=1"],'))
    compile(open(p).read(), p, "exec")
P
}
# TITLE test|app BASELINE|- SAVE|- FLAGS/TARGET...: a build after `bazel clean` against the disk cache: which kernel actions ran, which bytes came out.
modules() {
  local title="$1" kind="$2" base="$3" save="$4"; shift 4
  cd "$W"; bazel clean > /dev/null 2>&1
  last 1 bazel build --disk_cache="$DC" --remote_download_outputs=all --execution_log_json_file="$T/x.json" "$@"
  python3 "$L/reuse.py" "$title" "$T/x.json" | tee -a "$S"
  local args=("$title" "$(bazel info output_path 2> /dev/null)" "$kind")
  [ "$base" = - ] || args+=("$base"); [ "$save" = - ] || args+=(--save "$save")
  python3 "$L/modules.py" "${args[@]}" | tee -a "$S"
}

check() {
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  workspace "$W"; workspace "$T/ws_3.50.1" 3.50.1; workspace "$T/ws_3.44.8" 3.44.8
  bash "$L/new.sh" "$W" keep
  d="$T/stub/k8/bin/external/r+flutter+deps__flutter/flutter.flutter.kmod"; mkdir -p "$d"; echo x > "$d/1.dill"
  python3 "$L/modules.py" stub "$T/stub" test --save "$T/stub.json"; python3 "$L/modules.py" stub "$T/stub" test "$T/stub.json"
  echo '{"mnemonic":"DartKernel","listedOutputs":["bazel-out/k8/bin/external/d/flutter.flutter.kmod"],"cacheHit":true}' > "$T/stub.log"
  python3 "$L/reuse.py" stub "$T/stub.log"
  cd "$W"
  last 1 bazel build --nobuild "$TEST" //packages/pkg0:env_test
  last 1 bazel build --nobuild "$NC" "$DEF" --disk_cache="$DC" --remote_download_outputs=all "$TEST"
  last 1 bazel build --nobuild -c dbg "$APP" //app:env_app
}
first_builds() {
  modules "3.47.7 test" test - "$T/test.json" "$TEST"
  modules "3.47.7 debug app" app - "$T/app.json" -c dbg "$APP"
  cd "$W"; last 2 bazel test --disk_cache="$DC" "$TEST"
}
# Both sides take the tools from the disk cache; only B may take Dart kernels, and only the framework's are there.
timing() { # NAME COMMAND FLAGS/TARGET...
  local name="$1" f="$2 --disk_cache=$DC ${*:3}" v
  for v in a b; do
    bash "$L/new.sh" "$W" > /dev/null 2>&1; cd "$W"
    if [ $v = a ]; then last 2 bazel $f "$NC" --execution_log_json_file="$T/x.json"; else last 2 bazel $f --execution_log_json_file="$T/x.json"; fi
    python3 "$L/reuse.py" "$name, side $v" "$T/x.json" | tee -a "$S"
  done
  cd "$GITHUB_WORKSPACE"
  python3 "$AB" --name "$name" --pairs 5 --warmup 0 --prep-a "bash $L/new.sh $W" --prep-b "bash $L/new.sh $W" \
    --a "cd $W && bazel $f '$NC'" --b "cd $W && bazel $f"
}
time_test() { timing first_test_with_compiled_framework test "$TEST"; }
time_app() { timing first_debug_app_with_compiled_framework build -c dbg "$APP"; }
reuse_code() { bash "$L/new.sh" "$W" > /dev/null 2>&1; modules "test, all own code new" test "$T/test.json" - "$TEST"; }
reuse_mode() {
  modules "test -c dbg" test "$T/test.json" - -c dbg "$TEST"
  modules "test -c opt" test "$T/test.json" - -c opt "$TEST"
}
reuse_defines() {
  modules "test with the define on the command line" test "$T/test.json" - "$DEF" "$TEST"
  modules "test with the define in its defines" test "$T/test.json" - //packages/pkg0:env_test
  modules "app with the define in its defines" app "$T/app.json" - -c dbg //app:env_app
}
reuse_platform() { # an application for another target platform, where one can be analysed on this host
  local p; cd "$W"
  for p in linux_arm64 android_arm64 macos_arm64 windows_x64; do
    if bazel build --nobuild -c dbg --platforms=@rules_flutter//flutter/platforms:$p "$APP" > "$T/p.log" 2>&1; then
      modules "app for $p" app "$T/app.json" - -c dbg --platforms=@rules_flutter//flutter/platforms:$p "$APP"
    else echo "app for $p: not analysed on this host: $(grep -m1 ERROR "$T/p.log" | cut -c1-300)" | tee -a "$S"; fi
  done
}
reuse_hub() { # the name that the user gives the pub hub is part of every path
  cd "$W"; sed -i 's/name = "deps", lock/name = "pubs", lock/; s/"deps", "flutter_toolchains"/"pubs", "flutter_toolchains"/' MODULE.bazel
  sed -i 's/@deps\/\//@pubs\/\//' packages/*/BUILD.bazel app/BUILD.bazel
  modules "test, pub hub of another name" test "$T/test.json" - "$TEST"
}
line() { # FLUTTER LINE
  (cd "$W" && bazel shutdown); W="$T/ws_$1"
  modules "$1 test" test "$T/test.json" - "$TEST"
  modules "$1 debug app" app "$T/app.json" - -c dbg "$APP"
  cd "$W"; bazel shutdown
}
line_350() { line 3.50.1; }
line_344() { line 3.44.8; }

smoke check
section first_builds first_builds
section time_test time_test first_builds
section time_app time_app first_builds
section reuse_code reuse_code first_builds
section reuse_mode reuse_mode first_builds
section reuse_defines reuse_defines first_builds
section line_350 line_350 first_builds
section line_344 line_344 first_builds
section reuse_platform reuse_platform first_builds
section reuse_hub reuse_hub first_builds
finish
