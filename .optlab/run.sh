#!/usr/bin/env bash
# L7 plugins20, part B: the 20-plugin app of part A (generated files in .optlab/p20gen) built by the stock tool
# (`flutter build apk`, debug and release: first, clean again, Dart edit, Kotlin edit; Gradle's executed tasks per
# project) and by Bazel in release (-c opt //:app_release_apk), for the comparison with part A's Bazel debug numbers.
# Part A: Android plugins at scale. e2e/android_plugins (10 plugins) copied to e2e/android_plugins20 and given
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

check() { java -version 2>&1 | head -1; test -f "$HEAD/.optlab/p20gen/android_model.json"; }

flutter_sdk() {
  local t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 2 flutter --version; echo "Flutter: $((SECONDS - t)) s"
  cp -r "$P10" "$P"; cd "$P"; rm -rf bazel-*
  cp -r "$HEAD/.optlab/p20gen/." "$P/"
  test -f "$KT"; grep -c "lab_plugin\|firebase_analytics" pubspec.yaml BUILD.bazel
  t=$SECONDS; last 2 flutter pub get; echo "pub get: $((SECONDS - t)) s"
}

gtasks() { # gtasks LOG: Gradle's tasks in a verbose flutter build log, by outcome and by project
  python3 - "$1" <<'Q'
import collections, re, sys
ts = [l for l in open(sys.argv[1], errors="replace") if "> Task :" in l]
out = collections.Counter(); proj = collections.defaultdict(collections.Counter); kinds = collections.Counter()
for l in ts:
    m = re.search(r"> Task :([^ ]*?):?([A-Za-z0-9]+)(?: (UP-TO-DATE|NO-SOURCE|FROM-CACHE|SKIPPED))?\s*$", l.strip())
    if not m: continue
    p, t, o = m.group(1) or "(root)", m.group(2), m.group(3) or "EXECUTED"
    out[o] += 1; proj[p][o] += 1
    if o == "EXECUTED": kinds[re.sub(r"(Debug|Release|Profile)", "*", t)] += 1
print(f"Gradle tasks: {sum(out.values())} {dict(out)}; projects: {len(proj)}")
print("executed task kinds (top 25):", kinds.most_common(25))
print("executed per project:", sorted(((p, c["EXECUTED"]) for p, c in proj.items()), key=lambda x: -x[1])[:30])
Q
}
fb() { # fb TAG ARGS...: flutter build apk, verbose log kept; prints wall
  local tag=$1 t; shift; t=$(now)
  (cd "$P" && flutter build apk -v "$@") > "/tmp/f-$tag.log" 2>&1 || { grep -v "^\[" "/tmp/f-$tag.log" | tail -60; tail -40 "/tmp/f-$tag.log"; return 1; }
  echo "$tag: $(dt "$t") s wall"; grep -E "Built build|Running Gradle task .* [0-9.]+s|BUILD SUCCESSFUL in" "/tmp/f-$tag.log" | sed 's/^\[[^]]*\] *//' | tail -3
  gtasks "/tmp/f-$tag.log"; cp "/tmp/f-$tag.log" "$O/f-$tag.log"
}
dedit() { sed -i "s|title: 'Flutter Demo[^']*'|title: 'Flutter Demo $1'|" "$P/lib/main.dart"; }
kedit() {
  python3 - "$KT" "$1" <<'Q'
import re, sys; p, i = sys.argv[1:]; s = open(p).read(); s2 = re.sub(r'"Android [^"$]*\$', f'"Android lab{i} $', s, count=1)
assert s2 != s, "no Android string in LabPlugin.kt"; open(p, "w").write(s2)
Q
}

stock_debug() {
  fb sd-first --debug
  ls -l "$P/build/app/outputs/flutter-apk/app-debug.apk"; unzip -l "$P/build/app/outputs/flutter-apk/app-debug.apk" | grep -c "\.dex$"
  (cd "$P" && flutter clean > /dev/null 2>&1)
  fb sd-clean --debug
  local i
  for i in 1 2; do dedit "s$i"; fb sd-dart-$i --debug; done
  for i in 1 2; do kedit "s$i"; fb sd-kt-$i --debug; done
  fb sd-nothing --debug
}
stock_release() {
  fb sr-first --release
  ls -l "$P/build/app/outputs/flutter-apk/app-release.apk"
  dedit "r1"; fb sr-dart-1 --release
  kedit "r1"; fb sr-kt-1 --release
  (cd "$P/android" && ./gradlew --stop > /dev/null 2>&1) || true; pkill -f GradleDaemon || true; pkill -f KotlinCompileDaemon || true
}
bazel_release() {
  pkill -f GradleDaemon || true; pkill -f KotlinCompileDaemon || true
  bb "$P" bzr-clean -c opt //:app_release_apk
  python3 "$L/prof.py" "$O/p-bzr-clean.json.gz" --top 25
  python3 "$L/perplugin.py" /tmp/x-bzr-clean.json | head -30
  local i
  for i in 1 2; do dedit "b$i"; bb "$P" bzr-dart-$i -c opt //:app_release_apk; done
  python3 "$L/prof.py" "$O/p-bzr-dart-2.json.gz" --top 12
  for i in 1 2; do kedit "b$i"; bb "$P" bzr-kt-$i -c opt //:app_release_apk; done
  python3 "$L/prof.py" "$O/p-bzr-kt-2.json.gz" --top 12
  python3 "$L/editlog.py" dart1=/tmp/x-bzr-dart-1.json kt1=/tmp/x-bzr-kt-1.json kt2=/tmp/x-bzr-kt-2.json | head -60
  ls -l "$(readlink -f "$P/bazel-bin/app_release_apk.apk")" 2> /dev/null || ls -l "$P"/bazel-bin/*.apk
  cd "$P"; bazel shutdown
}

smoke check
section flutter_sdk flutter_sdk
section stock_debug stock_debug flutter_sdk
section bazel_release bazel_release flutter_sdk
section stock_release stock_release flutter_sdk
finish
