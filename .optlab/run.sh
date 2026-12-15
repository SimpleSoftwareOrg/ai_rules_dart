#!/usr/bin/env bash
# L7 mapping-android (#794's open question): does an Android app find its code assets when the kernel's native-assets
# mapping is EMPTY? e2e/android_plugins (Flutter 3.50.1) with an @Native code asset of its own (and package:jni's through
# path_provider), built as it is (A) and with an empty mapping given to the kernel compile (B); profile, release and debug
# APKs run on the emulator (x86_64), each must print its native result.
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
printf 'common --noshow_progress\ncommon --color=no\ncommon --repository_cache=%s\n' "$RUNNER_TEMP/repo-cache" >> ~/.bazelrc
source "$L/setup.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
sudo chmod 666 /dev/kvm
SECTION_LIMIT=900
W="$BASE/rules_flutter/e2e/android_plugins"; F="$BASE/rules_flutter/flutter/private/flutter_application.bzl"

check() {
  python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/emu.py"
  grep -q "            native_assets_manifest = assets.manifest_file," "$F"
  cd "$W"; I="$BASE/rules_flutter/e2e/integration_android"
  # The app gets a code asset bound with @Native: integration_android's plugin and library.
  cp -r "$I/native_asset_plugin" .; mkdir -p native; cp "$I"/native/asset_triple.* native/
  cat >> BUILD.bazel <<'B'

load("@rules_cc//cc:cc_library.bzl", "cc_library")
load("@rules_cc//cc:cc_shared_library.bzl", "cc_shared_library")

cc_library(name = "cov13_asset_cc", srcs = ["native/asset_triple.c"], hdrs = ["native/asset_triple.h"])

cc_shared_library(name = "cov13_asset", visibility = ["//native_asset_plugin:__pkg__"], deps = [":cov13_asset_cc"])
B
  python3 - <<'P'
b = open("BUILD.bazel").read(); s = '        "@deps//:camera",\n'; assert s in b; open("BUILD.bazel", "w").write(b.replace(s, '        "//native_asset_plugin",\n' + s, 1))
m = open("lib/main.dart").read(); s = "  WidgetsFlutterBinding.ensureInitialized();\n"; assert s in m
m = "import 'package:native_asset_plugin/native_asset_plugin.dart';\n" + m.replace(s, s + "  try { print('rdf-native triple(14)=' + tripleViaNativeAsset(14).toString()); } catch (e) { print('rdf-native ERR ' + e.toString()); }\n", 1)
open("lib/main.dart", "w").write(m)
M = open("MODULE.bazel").read()
if '"rules_cc"' not in M: open("MODULE.bazel", "a").write('\nbazel_dep(name = "rules_cc", version = "0.2.26")\n')
P
  git diff --stat
}
runtime() {
  cd "$BASE/rules_flutter/e2e/integration_android"
  last 3 bazel build @flutter_android_headless_runtime//:adb @flutter_android_headless_runtime//:emulator_files
  R=$(dirname "$(dirname "$(dirname "$(realpath "$(bazel cquery --output=files @flutter_android_headless_runtime//:adb 2>/dev/null | tail -1 | sed "s|^external|$(bazel info output_base 2>/dev/null)/external|")")")")")
  echo "$R" > /tmp/runtime-repo; ls "$R/sdk"; bazel shutdown
}
side() { # A|B
  cd "$W"; cp "$F.orig" "$F"
  if [ "$1" = B ]; then python3 - "$F" <<'P'
import sys
p = sys.argv[1]; s = open(p).read(); a = "            native_assets_manifest = assets.manifest_file,"
assert a in s
s = s.replace(a, a.replace("assets.manifest_file", "_lab_mapping(ctx, assets.manifest_file)"), 1)
cmd = """printf '{"format-version":[1,0,0],"native-assets":{}}' > "$2" """
s = s.replace("def _compile_application_kernel(", f'def _lab_mapping(ctx, f):\n    o = ctx.actions.declare_file(ctx.label.name + ".lab_mapping.json")\n    ctx.actions.run_shell(command = {cmd!r}, arguments = [f.path, o.path], inputs = [f], outputs = [o])\n    return o\n\ndef _compile_application_kernel(', 1)
open(p, "w").write(s)
P
  fi
  last 3 bazel build -c opt //:app_profile_apk //:app_release_apk
  mkdir -p "/tmp/$1"; cp -L bazel-bin/app_profile_apk.apk bazel-bin/app_release_apk.apk "/tmp/$1/"
  last 3 bazel build -c dbg //:app_apk; cp -L bazel-bin/app_apk.apk "/tmp/$1/"
  for a in /tmp/$1/*.apk; do echo "$a: $(unzip -l "$a" | grep -cE "lib/x86_64/lib(cov13_asset|dartjni|app)\.so") of libcov13_asset/libdartjni/libapp in x86_64; manifest: $(unzip -p "$a" assets/flutter_assets/NativeAssetsManifest.json | head -c 400)"; done
  echo "kernel mappings given to the compile:"; find -L bazel-out/ -name "*.lab_mapping.json" 2>/dev/null | head -4 | while read -r f; do echo "$f: $(head -c 300 "$f")"; done
  find -L bazel-out/ -path "*counter*" -name "*native_assets*.json" 2>/dev/null | head -6 | while read -r f; do echo "$f: $(head -c 400 "$f")"; done
  bazel shutdown; cp "$F.orig" "$F"
}
run_apps() { # A|B
  python3 "$L/emu.py" "$(cat /tmp/runtime-repo)" "$1-profile=/tmp/$1/app_profile_apk.apk:dev.rdf.counter" "$1-release=/tmp/$1/app_release_apk.apk:dev.rdf.counter" "$1-debug=/tmp/$1/app_apk.apk:dev.rdf.counter"
}
side_a() { side A; }; side_b() { side B; }; apps_a() { run_apps A; }; apps_b() { run_apps B; }
cp "$F" "$F.orig"
smoke check
section runtime runtime
section build-A side_a
section build-B side_b
section emulator-A apps_a runtime build-A
section emulator-B apps_b runtime build-B
finish
