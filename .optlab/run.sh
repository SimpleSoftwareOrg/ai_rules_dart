#!/usr/bin/env bash
# L7 pin-loop: the edit "add a Maven dependency in the app's Gradle file" on e2e/android_template (debug): `bazel run //:android_pin`
# (Gradle evaluates the build), the build after it (the model's repositories again, then the actions), and the same edit with
# stock `flutter build apk --debug` (Flutter 3.50.1). Also `--check`, as CI would run it.
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
source "$L/setup.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=900
T="$BASE/rules_flutter/e2e/android_template"; S="$RUNNER_TEMP/stock/t"; F="$RUNNER_TEMP/flutter"; G=android/app/build.gradle.kts
export PATH="$F/bin:$PATH"
DEP='
dependencies {
    implementation("com.google.code.gson:gson:2.11.0")
}'
ts() { python3 -c "import time; print(f'{time.time():.3f}')"; }
el() { python3 -c "print(f'{$(ts)-$1:.1f}')"; }
run() { # LABEL CMD...: time a command, keep its output, print its tail on failure
  local t; t=$(ts); "${@:2}" > "/tmp/$1.log" 2>&1; local rc=$?; echo "$1: $(el $t) s (exit $rc)"
  cp "/tmp/$1.log" "$O/$1.log"; [ $rc = 0 ] || tail -100 "/tmp/$1.log"; return $rc
}

check() {
  python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/editlog.py"; test -f "$T/$G"; ! grep -q gson "$T/$G"
  java -version 2>&1 | head -1
}
flutter_sdk() {
  git clone -q --depth 1 -b 3.50.1 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 2 flutter --version; cd "$T"; run pub_get flutter pub get; ls android/local.properties
  mkdir -p "$(dirname "$S")"; cp -r "$T" "$S"; rm -rf "$S"/bazel-*
}
bazel_side() {
  cd "$T"
  run clean bazel build -c dbg --execution_log_json_file=/tmp/x-clean.json //:android_apk
  run pin_check_cold bazel run //:android_pin -- --check
  run pin_check_warm bazel run //:android_pin -- --check
  echo "$DEP" >> "$G"
  run pin_after_edit bazel run //:android_pin; git diff --stat -- android_model.json
  git diff -- android_model.json > "$O/pin-edit.diff"; echo "pin diff: $(grep -c '^+[^+]' "$O/pin-edit.diff") lines added, $(grep -c '^-[^-]' "$O/pin-edit.diff") removed"
  python3 - "$O/pin-edit.diff" <<'Q'
import sys, collections
add = collections.Counter(l[1:].strip() for l in open(sys.argv[1]) if l.startswith("+") and not l.startswith("+++"))
rem = collections.Counter(l[1:].strip() for l in open(sys.argv[1]) if l.startswith("-") and not l.startswith("---"))
moved = sum((add & rem).values()); print(f"lines only moved (removed and added again): {moved}; really new: {sum((add - rem).values())}; really gone: {sum((rem - add).values())}")
for l in list((add - rem).elements())[:25]: print("  +", l[:150])
for l in list((rem - add).elements())[:15]: print("  -", l[:150])
Q
  run build_after_edit bazel build -c dbg --profile="$O/after-edit.json.gz" --execution_log_json_file=/tmp/x-dep_added.json //:android_apk
  python3 "$L/prof.py" "$O/after-edit.json.gz" --top 15
  unzip -l bazel-bin/android_apk.apk | grep -c "\.dex$"
  git checkout -q -- "$G"
  run pin_after_revert bazel run //:android_pin; git diff --stat -- android_model.json
  run build_after_revert bazel build -c dbg --execution_log_json_file=/tmp/x-dep_removed.json //:android_apk
  run noop bazel build -c dbg //:android_apk
  python3 "$L/editlog.py" clean=/tmp/x-clean.json dep_added=/tmp/x-dep_added.json dep_removed=/tmp/x-dep_removed.json
  # Where the time of the build after the edit went before any action: the repositories of the model again.
  python3 - "$O/after-edit.json.gz" <<'P'
import gzip, json, sys, collections
ev = json.load(gzip.open(sys.argv[1]))["traceEvents"]; c = collections.Counter()
for e in ev:
    if e.get("ph") == "X" and e.get("cat") in ("Fetching repository", "repository fetch", "Starlark repository function", "bazel module processing"):
        c[(e.get("cat"), e["name"][:90])] += e.get("dur", 0) / 1e6
for (cat, n), s in c.most_common(15): print(f"{s:8.2f} s  {cat}: {n}")
t0 = min(e["ts"] for e in ev if "ts" in e)
print("phases:", [(round((e["ts"] - t0) / 1e6, 2), e["name"]) for e in sorted((e for e in ev if e.get("cat") == "build phase marker"), key=lambda e: e["ts"])])
cats = collections.Counter(e.get("cat") for e in ev if e.get("ph") == "X"); print("categories:", cats.most_common(25))
P
  bazel shutdown
}
stock_side() {
  cd "$S"
  run stock_first flutter build apk --debug
  run stock_again flutter build apk --debug
  echo "$DEP" >> "$G"; run stock_after_edit flutter build apk --debug
  git checkout -q -- "$G" 2>/dev/null || sed -i '/^dependencies {$/,$d' "$G"; ! grep -q gson "$G"
  run stock_after_revert flutter build apk --debug
}

smoke check
section flutter_sdk flutter_sdk
section bazel bazel_side flutter_sdk
section stock stock_side flutter_sdk
finish
