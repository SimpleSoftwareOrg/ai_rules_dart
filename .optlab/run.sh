#!/usr/bin/env bash
# The two Apple dependency modes on the same eight plugins (data for the owner's decision, #756): e2e/ios_pods
# (apple_model: CocoaPods pinned once, `apple_model.json` as committed) against a twin of it in swiftpm_model mode
# (the ios_spm_model project, the same pubspec.lock and lib/main.dart; pub get, Xcode's package resolution, the pin).
# Per mode, each in its own output base and its own empty repository cache: fetch + analysis, clean build, no-op,
# Dart edits; the bundles compared. MODE_CFG=dbg: simulator debug; MODE_CFG=opt: device release (app_device).
set -uo pipefail
export SMOKE_LIMIT=400 SECTION_LIMIT=1100
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" W="$RUNNER_TEMP/w" L="$HEAD/.optlab" FL="$RUNNER_TEMP/flutter"
export PATH="$RUNNER_TEMP/flutter/bin:$PATH" CI=true FLUTTER_SUPPRESS_ANALYTICS=true
export MODE_CFG="${MODE_CFG:-dbg}" SIDE="$(cat "$HEAD/.optlab/side" 2> /dev/null || echo pods)"
mkdir -p "$W"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
now() { python3 -c 'import time; print(time.time())'; }
since() { python3 -c "import time; print('%.2f' % (time.time() - $1))"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' '); config $MODE_CFG, side $SIDE"
FLAGS=(--repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --verbose_failures --color=no --curses=no)
if [ "$MODE_CFG" = dbg ]; then CFG=(-c dbg --ios_multi_cpus=sim_arm64 //:app); APP=app; else CFG=(-c opt --ios_multi_cpus=arm64 //:app_device); APP=app_device; fi
WS_pods="$W/pods"; WS_spm="$W/spm"
B() { local m=$1; shift; local ws="WS_$m"; (cd "${!ws}"; bazel --output_base="$RUNNER_TEMP/ob-$m" "$@"); }
build() { # MODE LABEL ARGS...
  local m=$1 label="$2" t0; shift 2; t0=$(now)
  B "$m" build "${FLAGS[@]}" --repository_cache="$RUNNER_TEMP/rc-$m" "$@" --profile="$OUT/$label.json.gz" --execution_log_json_file="$W/x-$label.json" > "$OUT/$label.log" 2>&1 || { grep -nE 'ERROR|error:' "$OUT/$label.log" | sed -n 1,30p; tail -100 "$OUT/$label.log"; return 1; }
  say "$label: $(since $t0) s; $(grep -E 'processes?:|Critical Path' "$OUT/$label.log" | tr '\n' ' ')"
  python3 "$L/prof.py" "$OUT/$label.json.gz" "$label" 15
}
edit() { python3 - "$1/lib/main.dart" "$2" <<'P'
import re, sys
p, n = sys.argv[1:]; t = open(p).read()
a = "debugPrint('rdf-pods $plugin OK $result');"
if "OPTLAB" not in t:
    assert a in t; t = t.replace(a, "debugPrint('rdf-pods $plugin OK $result OPTLAB0');", 1)
t2 = re.sub(r"OPTLAB[0-9]+", "OPTLAB" + n, t); assert t2 != t; open(p, "w").write(t2)
P
}

drop_gsi() { # WS: google_sign_in out of the app (its SwiftPM side, googlesignin-ios 10 -> app-check 12, is refused by the swiftpm_model build)
  python3 "$L/drop_gsi.py" "$1"
}

smoke_fn() {
  python3 -m py_compile "$L"/*.py
  git clone --quiet --depth 1 --branch 3.47.7 https://github.com/flutter/flutter.git "$FL"
  flutter config --no-analytics > /dev/null 2>&1 || true
  last 3 flutter --version
}

setup() {
  local P="$HEAD/rules_flutter/e2e/ios_pods"
  cp -R "$P" "$WS_pods"; rm -rf "$WS_pods"/bazel-*
  python3 - "$WS_pods/MODULE.bazel" "$HEAD" <<'P'
import sys
p, root = sys.argv[1:]; t = open(p).read()
a, b = 'path = "../.."', 'path = "../../../rules_dart"'
assert t.count(a) == 1 and t.count(b) == 1
open(p, "w").write(t.replace(b, 'path = "%s/rules_dart"' % root).replace(a, 'path = "%s/rules_flutter"' % root))
P
  drop_gsi "$WS_pods"
}
setup3() { # apple_model: does it build the three plugins swiftpm_model cannot (#867 firebase_analytics, #891 google_sign_in, #892 sqflite)?
  local P="$HEAD/rules_flutter/e2e/ios_pods"
  cp -R "$P" "$WS_pods"; rm -rf "$WS_pods"/bazel-*
  python3 - "$WS_pods" "$HEAD" <<'P'
import sys
ws, root = sys.argv[1:]
p = ws + "/MODULE.bazel"; t = open(p).read()
a, b = 'path = "../.."', 'path = "../../../rules_dart"'
assert t.count(a) == 1 and t.count(b) == 1
open(p, "w").write(t.replace(b, 'path = "%s/rules_dart"' % root).replace(a, 'path = "%s/rules_flutter"' % root))
p = ws + "/pubspec.yaml"; t = open(p).read(); a = "  permission_handler: ^13.0.2\n"; assert a in t
open(p, "w").write(t.replace(a, a + "  firebase_analytics: ^13.2.0\n  sqflite: ^2.4.7\n"))
p = ws + "/BUILD.bazel"; t = open(p).read(); a = '        "@deps//:firebase_core",\n'; assert t.count(a) == 1
open(p, "w").write(t.replace(a, '        "@deps//:firebase_analytics",\n' + a).replace('        "@deps//:permission_handler",\n', '        "@deps//:permission_handler",\n        "@deps//:sqflite",\n', 1))
P
  grep -nE "firebase_analytics|sqflite|google_sign_in" "$WS_pods/pubspec.yaml" "$WS_pods/BUILD.bazel"
}
build3() { # the app with all ten plugins, apple_model, sim debug, keep going: which plugins fail?
  local t0 rc=0; t0=$(now)
  B pods build "${FLAGS[@]}" --repository_cache="$RUNNER_TEMP/rc-pods" --keep_going "${CFG[@]}" > "$OUT/pods3.log" 2>&1 || rc=$?
  say "pods3: apple_model build of ios_pods + firebase_analytics + sqflite (google_sign_in kept), pod_source flatten ignoring ._ entries (#907 fix), keep going: exit $rc, $(since $t0) s; $(grep -E 'processes?:' "$OUT/pods3.log" | tail -1)"
  grep -E '^ERROR' "$OUT/pods3.log" | cut -c1-400 | head -20 || true
  grep -E ' error: ' "$OUT/pods3.log" | sort | uniq -c | sort -rn | cut -c1-300 | head -12 || true
  grep -oE 'deps__[a-z0-9_]+' <(grep -E '^ERROR' "$OUT/pods3.log") | sort | uniq -c || true
  grep -oE 'pods_[A-Za-z0-9_+-]+|@apple_model[^ :]*' <(grep -E '^ERROR' "$OUT/pods3.log") | sort | uniq -c | head || true
  python3 - "$WS_pods/apple_model.json" <<'P'
import json, sys
d = json.load(open(sys.argv[1])); pods = d.get("pods", {})
names = sorted(pods) if isinstance(pods, dict) else []
print("pods in the model:", len(names)); print(" ".join(n for n in names if any(k in n.lower() for k in ("analytics", "sqflite", "signin", "appcheck", "measurement", "appauth"))))
P
  [ "$rc" = 0 ] && { cd "$WS_pods"; ls -la bazel-bin/app.ipa 2> /dev/null; unzip -l bazel-bin/app.ipa | tail -1; unzip -l bazel-bin/app.ipa | grep -oE 'Frameworks/[^/]+[.]framework/' | sort -u | tr '\n' ' '; echo; } || true
}
setup_spm() {
  local P="$HEAD/rules_flutter/e2e/ios_pods" t0
  # the swiftpm_model twin: the SwiftPM project of ios_spm_model, ios_pods' plugins, lock and main.dart
  cp -R "$HEAD/rules_flutter/e2e/ios_spm_model" "$WS_spm"; rm -rf "$WS_spm"/bazel-*
  cp "$P/.bazelversion" "$WS_spm/.bazelversion"  # the version the e2e workspaces pin (ios_spm_model has none)
  P20_NOLOCAL=1 P20_ONLY=image_picker,url_launcher,webview_flutter,permission_handler,firebase_core,firebase_messaging,google_maps_flutter python3 "$L/p20.py" setup "$WS_spm" "$HEAD"
  python3 "$L/p20.py" device "$WS_spm"
  cp "$P/pubspec.lock" "$WS_spm/pubspec.lock"; cp "$WS_pods/lib/main.dart" "$WS_spm/lib/main.dart"
  rm -f "$WS_spm"/ios/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved "$WS_spm"/ios/Runner.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
  cd "$WS_spm"; last 3 flutter pub get
  diff <(grep -E '^  [a-z_0-9]+:$|^    version:' "$P/pubspec.lock") <(grep -E '^  [a-z_0-9]+:$|^    version:' pubspec.lock) && echo "pubspec.lock: same packages and versions as ios_pods" || echo "pubspec.lock differs (above)"
  last 3 flutter build ios --config-only --debug --simulator
  t0=$(now); last 10 xcodebuild -resolvePackageDependencies -workspace ios/Runner.xcworkspace -scheme Runner; say "spm: xcodebuild -resolvePackageDependencies $(since $t0) s"
  python3 -c "import json; d = json.load(open('ios/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved')); print('resolved packages:', len(d['pins']), ' '.join(p['identity'] + '@' + str(p['state'].get('version')) for p in d['pins']))"
  t0=$(now); (cd "$WS_spm"; bazel --output_base="$RUNNER_TEMP/ob-pin" run "${FLAGS[@]}" --repository_cache="$RUNNER_TEMP/rc-pin" //:swiftpm_pin) > "$OUT/pin.log" 2>&1 || { tail -100 "$OUT/pin.log"; return 1; }
  say "spm: pin (tool built) $(since $t0) s; $(grep -E 'swiftpm_pin:' "$OUT/pin.log" | tail -2 | tr '\n' ' ')"
  (cd "$WS_spm"; bazel --output_base="$RUNNER_TEMP/ob-pin" shutdown)
  python3 "$L/p20.py" model "$WS_spm"
  ls -la "$WS_spm/swiftpm_model.json"
  python3 - "$WS_pods/apple_model.json" "$WS_spm/swiftpm_model.json" <<'P'
import json, sys
a = json.load(open(sys.argv[1])); s = json.load(open(sys.argv[2]))
pods = a.get("pods", {})
print("apple_model pods:", len(pods), " ".join(sorted(f"{k}@{v.get('version')}" if isinstance(v, dict) else str(k) for k, v in (pods.items() if isinstance(pods, dict) else enumerate(pods)))))
print("swiftpm_model top level:", {k: (len(v) if isinstance(v, (list, dict)) else v) for k, v in s.items()})
P
  cp "$WS_spm/swiftpm_model.json" "$WS_spm/MODULE.bazel" "$WS_spm/BUILD.bazel" "$OUT/"; cp "$WS_spm/ios/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved" "$OUT/"
}

pin_pods() { # apple_model pin of the seven-plugin ios_pods (local Ruby, CocoaPods): writes apple_model.json, then again warm
  local t0 rc=0; cd "$WS_pods"; last 3 flutter pub get
  t0=$(now); last 2 flutter precache --ios; say "pods: flutter precache --ios (CocoaPods' podhelper needs the engine): $(since $t0) s"
  diff "$HEAD/rules_flutter/e2e/ios_pods/pubspec.lock" pubspec.lock | grep -E '^[<>]   [a-z_]+:$' | head || true
  t0=$(now); (cd "$WS_pods"; bazel --output_base="$RUNNER_TEMP/ob-pinpods" run "${FLAGS[@]}" --repository_cache="$RUNNER_TEMP/rc-pin" //:apple_pin -- --local) > "$OUT/pin-pods.log" 2>&1 || rc=$?
  say "pods: apple_pin --local (tool built, gems installed): $(since $t0) s, exit $rc; $(grep -E '^apple_pin: [0-9]+ pod targets' "$OUT/pin-pods.log" | head -1)"
  grep -E '^apple_pin' "$OUT/pin-pods.log" | cut -c1-300 | head -12; [ "$rc" = 0 ] || { tail -60 "$OUT/pin-pods.log"; return 1; }
  t0=$(now); (cd "$WS_pods"; bazel --output_base="$RUNNER_TEMP/ob-pinpods" run "${FLAGS[@]}" --repository_cache="$RUNNER_TEMP/rc-pin" //:apple_pin -- --reproduce --local) > "$OUT/pin-pods2.log" 2>&1 || true
  say "pods: apple_pin --reproduce again (warm): $(since $t0) s; $(grep -E '^apple_pin: [0-9]+ pod targets|byte for byte' "$OUT/pin-pods2.log" | head -2 | tr '\n' ' ')"
  (cd "$WS_pods"; bazel --output_base="$RUNNER_TEMP/ob-pinpods" shutdown)
  ls -la apple_model.json; cp apple_model.json ios/Podfile.lock "$OUT/"
}
pin_spm_again() { # the swiftpm pin again with nothing changed (its cache warm), for the same comparison
  local t0; t0=$(now); (cd "$WS_spm"; bazel --output_base="$RUNNER_TEMP/ob-pin" run "${FLAGS[@]}" --repository_cache="$RUNNER_TEMP/rc-pin" //:swiftpm_pin) > "$OUT/pin2.log" 2>&1 || { tail -40 "$OUT/pin2.log"; return 1; }
  say "spm: pin again (warm): $(since $t0) s; $(grep -E 'swiftpm_pin:' "$OUT/pin2.log" | tail -1)"
  (cd "$WS_spm"; bazel --output_base="$RUNNER_TEMP/ob-pin" shutdown)
}

fetch_m() { # MODE: fetch + analysis in a new output base with an empty repository cache
  local m=$1 t0; t0=$(now)
  B "$m" build "${FLAGS[@]}" --repository_cache="$RUNNER_TEMP/rc-$m" --nobuild "${CFG[@]}" --profile="$OUT/$m-fetch.json.gz" > "$OUT/$m-fetch.log" 2>&1 || { grep -nE 'ERROR|error:' "$OUT/$m-fetch.log" | sed -n 1,30p; tail -80 "$OUT/$m-fetch.log"; return 1; }
  say "$m: fetch + analysis, empty repository cache: $(since $t0) s; $(grep -E 'targets? configured|packages loaded' "$OUT/$m-fetch.log" | tail -1)"
  python3 "$L/fetched.py" "$OUT/$m-fetch.json.gz" "$m-fetch" | head -14
  du -sk "$RUNNER_TEMP/rc-$m" | awk '{printf "repository cache %.1f MB\n", $1 / 1024}'
  local ob="$RUNNER_TEMP/ob-$m/external"; echo "external repositories: $(ls "$ob" | grep -vc '\.marker$')"
  du -sk "$ob"/* 2> /dev/null | sort -rn | head -12 | awk '{printf "  %8.1f MB %s\n", $1 / 1024, $2}' | sed "s|$ob/||"
  t0=$(now); B "$m" build "${FLAGS[@]}" --repository_cache="$RUNNER_TEMP/rc-$m" --nobuild "${CFG[@]}" > /dev/null 2>&1; echo "$m: analysis again (no change): $(since $t0) s"
}
fetch_pods() { fetch_m pods; }
fetch_spm() { fetch_m spm; }

flow_m() { # MODE: clean build (downloads present), no-op, three Dart edits; the bundle kept
  local m=$1 ws="WS_$m" i
  build "$m" "$m-clean" "${CFG[@]}"
  python3 "$L/perplugin_ios.py" "$W/x-$m-clean.json" | head -45
  python3 "$L/execlog.py" "$W/x-$m-clean.json" | head -30
  build "$m" "$m-none" "${CFG[@]}"
  for i in 1 2 3; do edit "${!ws}" "$i"; build "$m" "$m-dart-$i" "${CFG[@]}"; done
  local ipa; ipa="$(cd "${!ws}"; readlink -f bazel-bin/$APP.ipa)"; ls -la "$ipa"
  rm -rf "$W/app-$m"; mkdir -p "$W/app-$m"; unzip -q "$ipa" -d "$W/app-$m"
  du -sk "$W/app-$m"/Payload/*.app | awk '{printf "app %.2f MB\n", $1 / 1024}'
  find "$W/app-$m"/Payload/*.app -type f | wc -l
  (cd "$W/app-$m"/Payload/*.app && find . -type f -exec stat -f '%z %N' {} + | sort -k2) > "$OUT/files-$m-$MODE_CFG.txt"
  python3 "$L/parts.py" "$m=$(ls -d "$W/app-$m"/Payload/*.app)" | tee "$OUT/parts-$m-$MODE_CFG.md" | head -80
  local b; b=$(ls -d "$W/app-$m"/Payload/*.app); b="$b/$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$b/Info.plist")"; ls -la "$b"; otool -L "$b" | tee "$OUT/otool-$m-$MODE_CFG.txt" | head -40
}
flow_pods() { flow_m pods; }
flow_spm() { flow_m spm; }

diag3() { # why the FirebaseAnalytics xcframework glob is empty: the fetched repositories and the archive's own layout
  local d
  for d in "$RUNNER_TEMP"/ob-pods/external/*firebaseanalytics_12_19_0 "$RUNNER_TEMP"/ob-pods/external/*googleadsondeviceconversion_3_7_0; do
    echo "== $d"; ls -la "$d" | head -12; echo "-- src:"; ls -la "$d/src" | head -12
    echo "-- find -L r (depth 4):"; (cd "$d" && find -L r -maxdepth 4 | head -30)
    echo "-- BUILD:"; grep -n "xcframework" "$d/BUILD.bazel" | head -6
  done
  echo "== the archive as published (tar tzf)"
  curl -sfL https://dl.google.com/firebase/ios/analytics/f02e7923f9b32c38/FirebaseAnalytics-12.19.0.tar.gz -o "$RUNNER_TEMP/fa.tgz" && tar tzvf "$RUNNER_TEMP/fa.tgz" | head -40
  python3 - "$WS_pods/apple_model.json" <<'P'
import json, sys
d = json.load(open(sys.argv[1]))
for k in ("FirebaseAnalytics", "GoogleAdsOnDeviceConversion"):
    print(k, json.dumps(d["pods"][k]["source"]), json.dumps(d["pods"][k]["vendored"]["xcframeworks"])[:700])
P
  echo "== CocoaPods' own copy"; find "$WS_pods/ios/Pods/FirebaseAnalytics" -maxdepth 3 2> /dev/null | head -20 || true
}
build3b() { # the same app without firebase_analytics (apple_model refuses it above): do google_sign_in and sqflite build?
  local t0 rc=0; t0=$(now)
  python3 - "$WS_pods/BUILD.bazel" <<'P'
import sys
p = sys.argv[1]; t = open(p).read(); a = '        "@deps//:firebase_analytics",\n'; assert t.count(a) == 1; open(p, "w").write(t.replace(a, ""))
P
  B pods build "${FLAGS[@]}" --repository_cache="$RUNNER_TEMP/rc-pods" --keep_going "${CFG[@]}" > "$OUT/pods3b.log" 2>&1 || rc=$?
  say "pods3b: apple_model build without firebase_analytics (google_sign_in, sqflite in), keep going: exit $rc, $(since $t0) s; $(grep -E 'processes?:' "$OUT/pods3b.log" | tail -1)"
  grep -E '^ERROR' "$OUT/pods3b.log" | cut -c1-500 | head -20 || true
  grep -E 'error:' "$OUT/pods3b.log" | sort | uniq -c | sort -rn | cut -c1-300 | head -15 || true
  [ "$rc" = 0 ] && { cd "$WS_pods"; ls -la bazel-bin/app.ipa 2> /dev/null; unzip -l bazel-bin/app.ipa | tail -1; unzip -l bazel-bin/app.ipa | grep -oE 'Frameworks/[^/]+\.framework/' | sort -u | tr '\n' ' '; echo; } || true
}
compare() {
  python3 "$L/parts.py" "pods=$(ls -d "$W"/app-pods/Payload/*.app)" "spm=$(ls -d "$W"/app-spm/Payload/*.app)" | tee "$OUT/parts-$MODE_CFG.md" | head -120
  (cd "$W/app-pods/Payload"/*.app && find . -type f | sort) > "$W/f-pods"; (cd "$W/app-spm/Payload"/*.app && find . -type f | sort) > "$W/f-spm"
  echo "files only in pods: $(comm -23 "$W/f-pods" "$W/f-spm" | wc -l), only in spm: $(comm -13 "$W/f-pods" "$W/f-spm" | wc -l)"
  comm -23 "$W/f-pods" "$W/f-spm" | sed 's|^|  pods only: |' | head -60
  comm -13 "$W/f-pods" "$W/f-spm" | sed 's|^|  spm only: |' | head -60
  local m b
  for m in pods spm; do echo "== $m: main binary"; b=$(ls -d "$W/app-$m"/Payload/*.app); b="$b/$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$b/Info.plist")"; ls -la "$b"; otool -L "$b" | head -40; done
}

smoke smoke_fn
section setup3 setup3
section pin_pods pin_pods setup3
section build3 build3 pin_pods
finish
