#!/usr/bin/env bash
# L7 two suspected bugs, as a user meets them.
# (b) e2e/android_template: the checked-in Maven pin passes `--check`, yet a fresh `bazel run //:android_pin` writes a pin
#     with more lines. Which pin is right, what is the difference, does `--check` miss a real difference, and do the two pins
#     build the same APK? Also the add-gson-then-remove round trip against a plain fresh pin.
# (a) e2e/android_plugins with an @Native code asset (integration_android's native_asset_plugin): `-c dbg //:app_apk` fails
#     analysis on the host C toolchain. Where the code asset gets the host platform (cquery + bazel config), whether the debug
#     modules' platform edge is the cause (B1: Android keeps its platform on `module_deps`), and what the host config would
#     build if the check were not there (B2: check off, execution log of C/C++ spawns).
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
source "$L/setup.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=1000
T="$BASE/rules_flutter/e2e/android_template"; F="$RUNNER_TEMP/flutter"
W="$BASE/rules_flutter/e2e/android_plugins"
DB="$BASE/rules_flutter/flutter/private/flutter_defines_files.bzl"; CA="$BASE/rules_dart/dart/private/dart_code_asset.bzl"
export PATH="$F/bin:$PATH"
DEP='
dependencies {
    implementation("com.google.code.gson:gson:2.11.0")
}'

check() {
  test -f "$T/android_model.json"; ! grep -q lock_packages "$T/android_model.json"
  grep -q 'return _platform_unchanged(settings) | {_PLATFORMS: \[settings\[_HOST_PLATFORM\]\]}' "$DB"
  grep -q '            if tc_err != None:' "$CA"
  test -d "$BASE/rules_flutter/e2e/integration_android/native_asset_plugin"
  java -version 2>&1 | head -1
}

pin_diff() { # OLD NEW: which top-level keys differ, and for a key both have, what
  python3 - "$1" "$2" <<'P'
import json, sys
a, b = (json.load(open(f)) for f in sys.argv[1:3])
print(f"keys only in {sys.argv[1]}: {sorted(set(a) - set(b))}; only in {sys.argv[2]}: {sorted(set(b) - set(a))}")
for k in sorted(set(a) & set(b)):
    if a[k] != b[k]:
        if isinstance(a[k], dict):
            ka, kb = set(a[k]), set(b[k]); ch = [x for x in ka & kb if a[k][x] != b[k][x]]
            print(f"  {k}: -{len(ka - kb)} +{len(kb - ka)} changed {len(ch)}: {sorted(ka - kb)[:5]} {sorted(kb - ka)[:5]} {sorted(ch)[:5]}")
        else: print(f"  {k}: differs")
same = {k: v for k, v in a.items() if k != "lock_packages"} == {k: v for k, v in b.items() if k != "lock_packages"}
print("EQUAL apart from lock_packages:", same, "| lock_packages:", len(a.get("lock_packages") or []), "->", len(b.get("lock_packages") or []))
P
}
pin_check() { # LABEL: --check against what android_model.json holds now; prints PASS or FAIL
  if bazel run //:android_pin -- --check > "/tmp/chk-$1.log" 2>&1; then echo "check $1: PASS"; else echo "check $1: FAIL: $(grep -E 'android_pin:|^ERROR' "/tmp/chk-$1.log" | tail -2 | cut -c1-300 | tr '\n' ' ')"; cp "/tmp/chk-$1.log" "$O/"; fi
}

pin() {
  git clone -q --depth 1 -b 3.50.1 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  cd "$T"; last 2 flutter pub get; ls android/local.properties
  cp android_model.json /tmp/pin.checked_in
  pin_check checked_in
  last 3 bazel run //:android_pin; cp android_model.json /tmp/pin.fresh
  echo "== git diff of a fresh pin against the checked-in one ($(git diff --numstat -- android_model.json))"; git diff -- android_model.json > /tmp/pin.diff || true; head -80 /tmp/pin.diff; cp /tmp/pin.diff "$O/"
  pin_diff /tmp/pin.checked_in /tmp/pin.fresh
  pin_check fresh
  # The round trip of the earlier run: add gson, pin, remove it, pin.
  echo "$DEP" >> android/app/build.gradle.kts; last 2 bazel run //:android_pin; cp android_model.json /tmp/pin.gson
  pin_diff /tmp/pin.fresh /tmp/pin.gson
  cp /tmp/pin.checked_in android_model.json; pin_check "checked_in_while_gson_is_in_the_gradle_file"
  git checkout -q -- android/app/build.gradle.kts; last 2 bazel run //:android_pin; cp android_model.json /tmp/pin.roundtrip
  cmp /tmp/pin.fresh /tmp/pin.roundtrip && echo "round trip pin == fresh pin (byte-identical)"
  # Does --check notice real differences? Each a copy of the fresh pin with one thing changed.
  python3 - <<'P'
import json, re
f = json.load(open("/tmp/pin.fresh")); raw = open("/tmp/pin.fresh").read()
def w(name, text): open("/tmp/pin.t_" + name, "w").write(text)
k = sorted(f["artifacts"])[0]
d = json.loads(raw); del d["artifacts"][k]; w("artifact_removed", json.dumps(d, indent=4, sort_keys=True) + "\n")
w("sha_changed", raw.replace(f["artifacts"][k]["sha256"], "0" * 64, 1))
lp = f["lock_packages"][3]; w("lock_version_changed", raw.replace('"' + lp + '"', '"' + lp.split(" ")[0] + ' 9.9.9"', 1))
w("lock_packages_removed", re.sub(r'(?m)^    "lock_packages": \[[^\]]*\],\n', "", raw, count=1))
print("artifact removed:", k, "| lock entry changed:", lp)
P
  for t in artifact_removed sha_changed lock_version_changed lock_packages_removed; do cp "/tmp/pin.t_$t" android_model.json; pin_check "$t"; done
  # Both pins build the same APK.
  for p in checked_in fresh; do
    cp "/tmp/pin.$p" android_model.json
    last 2 bazel build -c dbg //:android_apk; cp -L bazel-bin/android_apk.apk "/tmp/apk.$p"; ls -l "/tmp/apk.$p"
  done
  cmp /tmp/apk.checked_in /tmp/apk.fresh && echo "APK with the checked-in pin == APK with the fresh pin (byte-identical)"
  cp /tmp/pin.checked_in android_model.json; cp /tmp/pin.* "$O/" 2>/dev/null || true; bazel shutdown
}

prep_asset() {
  cd "$W"; I="$BASE/rules_flutter/e2e/integration_android"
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
m = "import 'package:native_asset_plugin/native_asset_plugin.dart';\n" + m.replace(s, s + "  print('rdf-native ' + tripleViaNativeAsset(14).toString());\n", 1)
open("lib/main.dart", "w").write(m)
M = open("MODULE.bazel").read()
if '"rules_cc"' not in M: open("MODULE.bazel", "a").write('\nbazel_dep(name = "rules_cc", version = "0.2.26")\n')
P
  git status --short
}
try_build() { # LABEL FLAGS...: build, say PASS or FAIL with the error
  local l="$1"; shift
  if bazel build "$@" > "/tmp/b-$l.log" 2>&1; then echo "$l: PASS ($*)"; else echo "$l: FAIL ($*)"; grep -E '^ERROR|Error in fail' "/tmp/b-$l.log" | head -4 | cut -c1-400; fi
  cp "/tmp/b-$l.log" "$O/build-$l.log"
}
code_asset() {
  prep_asset; cd "$W"
  try_build A_dbg_apk -c dbg //:app_apk
  try_build A_dbg_splits -c dbg //:app
  try_build A_fastbuild_apk //:app_apk
  echo "== where the code asset is configured (cquery -c dbg, keep going)"
  bazel cquery -c dbg --keep_going 'rdeps(//:app_apk, //native_asset_plugin:triple_code_asset, 2)' > /tmp/cq.txt 2> /tmp/cq.err || true
  head -20 /tmp/cq.txt; tail -5 /tmp/cq.err
  for c in $(grep -o '([0-9a-f]*)' /tmp/cq.txt | tr -d '()' | sort -u); do
    echo "-- config $c: $(bazel config "$c" 2>/dev/null | grep -E '^ *(platforms|compilation_mode|cpu|host_platform):' | tr -s ' ' | tr '\n' ' ')"
  done
  echo "== B1: Android keeps its platform on the module_deps edge (the state before 3fe5a112a)"
  cp "$DB" /tmp/db.orig
  python3 - "$DB" <<'P'
import sys
p = sys.argv[1]; s = open(p).read(); a = "        return _platform_unchanged(settings) | {_PLATFORMS: [settings[_HOST_PLATFORM]]}\n"
assert a in s; open(p, "w").write(s.replace(a, "        return _platform_unchanged(settings)\n", 1))
P
  try_build B1_dbg_apk -c dbg //:app_apk
  unzip -l bazel-bin/app_apk.apk | grep -E 'libcov13_asset' || echo "no libcov13_asset in the APK"
  cp /tmp/db.orig "$DB"
  echo "== B2: the host-toolchain check off: what does the host configuration of the code asset build?"
  cp "$CA" /tmp/ca.orig
  python3 - "$CA" <<'P'
import sys
p = sys.argv[1]; s = open(p).read(); a = "            if tc_err != None:\n                fail(tc_err)\n"
assert a in s; open(p, "w").write(s.replace(a, "            if tc_err != None:\n                print(\"LAB host toolchain: \" + tc_err[:160])\n", 1))
P
  try_build B2_dbg_apk -c dbg --execution_log_json_file=/tmp/b2.json //:app_apk
  grep -c 'LAB host toolchain' /tmp/b-B2_dbg_apk.log || true
  python3 - /tmp/b2.json <<'P'
import json, sys
dec = json.JSONDecoder(); s = open(sys.argv[1]).read(); i = 0
while i < len(s):
    while i < len(s) and s[i].isspace(): i += 1
    if i >= len(s): break
    o, i = dec.raw_decode(s, i)
    if o.get("mnemonic", "").startswith("Cpp") or "cov13" in o.get("targetLabel", ""):
        print(o.get("mnemonic"), o.get("targetLabel"), [x["path"] for x in o.get("actualOutputs", [])][:2])
P
  unzip -l bazel-bin/app_apk.apk | grep -E 'libcov13_asset' || echo "no libcov13_asset in the APK"
  cp /tmp/ca.orig "$CA"; bazel shutdown
}

smoke check
section pin pin
section code_asset code_asset
finish
