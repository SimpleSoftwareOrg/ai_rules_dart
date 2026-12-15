#!/usr/bin/env bash
# L7 plugins20, part A: Android plugins at scale. e2e/android_plugins (10 plugins) copied to e2e/android_plugins20 and given
# 10 more: image_picker, video_player, connectivity_plus, device_info_plus, package_info_plus, sqflite, geolocator,
# share_plus, firebase_analytics (Maven deps) and lab_plugin, a local Kotlin plugin from `flutter create --template=plugin`
# (path dependency, the one whose Kotlin is edited). Flutter 3.47.7 (the rules' default line): pub get, pin (Gradle).
# Bazel, main's rules: clean debug //:app_apk by phase and per plugin (exec log), a Kotlin edit in lab_plugin, a Dart edit;
# the same for the 10-plugin original for the scaling. Generated files go to the artifact (gen/) for part B (release, stock).
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O/gen"
source "$L/setup.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=1100
E="$HEAD/rules_flutter/e2e"; P10="$E/android_plugins"; P="$E/android_plugins20"; F="$RUNNER_TEMP/flutter"
export PATH="$F/bin:$PATH"
KT="$P/packages/lab_plugin/android/src/main/kotlin/dev/rdf/lab_plugin/LabPlugin.kt"
now() { date +%s.%N; }
dt() { python3 -c "print(f'{$(now) - $1:.2f}')"; }
bb() { # bb DIR TAG ARGS...: bazel build with profile + exec log
  local d=$1 tag=$2 t; shift 2; t=$(now)
  (cd "$d" && bazel build --profile="$O/p-$tag.json.gz" --execution_log_json_file="/tmp/x-$tag.json" "$@") > "/tmp/b-$tag.log" 2>&1 || { tail -100 "/tmp/b-$tag.log"; return 1; }
  echo "$tag: $(dt "$t") s wall; $(grep -E 'processes' "/tmp/b-$tag.log" | tail -1)"
}

check() { java -version 2>&1 | head -1; test -f "$P10/android_model.json"; python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/perplugin.py"; }

gen() {
  local t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 2 flutter --version; echo "Flutter: $((SECONDS - t)) s"; t=$SECONDS
  cp -r "$P10" "$P"; cd "$P"; rm -rf bazel-*
  sed -i 's/module(name = "android_plugins")/module(name = "android_plugins20")/' MODULE.bazel
  mkdir -p packages; (cd packages && last 3 flutter create --template=plugin --platforms=android -a kotlin --org dev.rdf --project-name lab_plugin lab_plugin)
  rm -rf packages/lab_plugin/example packages/lab_plugin/test
  ls -R packages/lab_plugin/lib packages/lab_plugin/android/src | head -20; test -f "$KT"
  last 5 flutter pub add image_picker video_player connectivity_plus device_info_plus package_info_plus sqflite geolocator share_plus firebase_analytics
  last 3 flutter pub add 'lab_plugin:{"path":"packages/lab_plugin"}'
  grep -A3 "^  lab_plugin:" pubspec.lock
  cat > packages/lab_plugin/BUILD.bazel <<'B'
load("@rules_flutter//flutter:defs.bzl", "flutter_plugin")

flutter_plugin(
    name = "lab_plugin",
    package_name = "lab_plugin",
    srcs = glob(["lib/**/*.dart"]),
    android_package = "dev.rdf.lab_plugin",
    data = ["pubspec.yaml"],
    platforms = ["android"],
    plugin_class = "LabPlugin",
    visibility = ["//visibility:public"],
    deps = [
        "@deps//:flutter",
        "@deps//:plugin_platform_interface",
    ],
)
B
  python3 - BUILD.bazel <<'Q'
import sys; p = sys.argv[1]; s = open(p).read()
new = ["image_picker", "video_player", "connectivity_plus", "device_info_plus", "package_info_plus", "sqflite", "geolocator", "share_plus", "firebase_analytics"]
anchor = '        "@deps//:webview_flutter",\n'
assert anchor in s
s = s.replace(anchor, anchor + "".join(f'        "@deps//:{n}",\n' for n in new) + '        "//packages/lab_plugin",\n', 1)
# keep the app, the pin and the two Android apps; the class/entry tests of the 10-plugin app do not hold for 20
i = s.index("flutter_android_apk_test(")
s = s[:i]
open(p, "w").write(s)
Q
  tail -30 BUILD.bazel
  echo "pub: $((SECONDS - t)) s"; t=$SECONDS
  last 10 bazel run //:android_pin; echo "pin (Gradle, cold): $((SECONDS - t)) s"
  python3 -c "import json; m = json.load(open('android_model.json')); print(len(m['android_plugins']), 'plugins:', m['android_plugins']); print(len(m['artifacts']), 'Maven artifacts;', len(m['projects']), 'Gradle projects')"
  python3 -c "import json; m = json.load(open('$P10/android_model.json')); print('original:', len(m['android_plugins']), 'plugins,', len(m['artifacts']), 'Maven artifacts,', len(m['projects']), 'projects')"
  mkdir -p "$O/gen/packages"; cp pubspec.yaml pubspec.lock android_model.json BUILD.bazel MODULE.bazel "$O/gen/"; cp -r packages/lab_plugin "$O/gen/packages/"
  cp MODULE.bazel.lock "$O/gen/" 2> /dev/null || true
  bazel shutdown
}

debug20() {
  bb "$P" clean20 -c dbg //:app_apk
  python3 "$L/prof.py" "$O/p-clean20.json.gz" --top 30; python3 "$L/execlog.py" /tmp/x-clean20.json
  python3 "$L/perplugin.py" /tmp/x-clean20.json
  local i
  for i in 1 2 3; do
    sed -i "s|title: 'Flutter Demo[^']*'|title: 'Flutter Demo $i'|" "$P/lib/main.dart"
    bb "$P" dart20-$i -c dbg //:app_apk
  done
  for i in 1 2 3; do
    python3 - "$KT" "$i" <<'Q'
import re, sys; p, i = sys.argv[1:]; s = open(p).read(); s2 = re.sub(r'"Android [^"$]*\$', f'"Android lab{i} $', s, count=1)
assert s2 != s, "no Android string in LabPlugin.kt"; open(p, "w").write(s2)
Q
    bb "$P" kt20-$i -c dbg //:app_apk
  done
  python3 "$L/prof.py" "$O/p-kt20-3.json.gz" --top 15
  python3 "$L/editlog.py" clean=/tmp/x-clean20.json dart1=/tmp/x-dart20-1.json dart2=/tmp/x-dart20-2.json kt1=/tmp/x-kt20-1.json kt2=/tmp/x-kt20-2.json | head -120
  ls -l "$(readlink -f "$P/bazel-bin/app_apk.apk")"; unzip -l "$P/bazel-bin/app_apk.apk" | grep -c "\.dex$"
  cd "$P"; bazel shutdown
}

debug10() {
  bb "$P10" clean10 -c dbg //:app_apk
  python3 "$L/prof.py" "$O/p-clean10.json.gz" --top 20; python3 "$L/execlog.py" /tmp/x-clean10.json
  python3 "$L/perplugin.py" /tmp/x-clean10.json
  local i
  for i in 1 2 3; do
    sed -i "s|title: 'Flutter Demo[^']*'|title: 'Flutter Demo $i'|" "$P10/lib/main.dart"
    bb "$P10" dart10-$i -c dbg //:app_apk
  done
  cd "$P10"; bazel shutdown
}

smoke check
section gen gen
section debug20 debug20 gen
section debug10 debug10
finish
