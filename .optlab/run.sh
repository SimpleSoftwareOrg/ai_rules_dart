#!/usr/bin/env bash
# L7 d8-stubs: the 776 synthetic `android.*` classes in stock AGP 9.3 debug/profile APKs that the rules' APKs lack.
# e2e/android_template (Flutter 3.50.1, AGP 9.3.1 model), profile APK: A = main (Dexing against android.jar only for the
# app's classes, below API 24 or with core library desugaring), C = this branch (every library dexed against android.jar,
# the hypothesis for what AGP 9.3's dexing transform does), S = stock `flutter build apk --profile`. lib/dexcls.py: classes
# per dex, the android.* ones, their API level and use as super type / interface, set differences against S.
# Then an x86_64 emulator of Android 7.0 (API 24): for A and C (and S) the ART class status of the installed odex (oatdump:
# how many classes are left to verify at run time), and the cold start (`am start -W -S`, TotalTime) in alternating blocks.
# Round 2 (round 1: C made no stubs, so the hypothesis is false): B = A + stock's classes5.dex (its 777 global synthetics:
# 769 android.* stubs, RecordTag, DesugarVarHandle ...) as classes3.dex; A2 = A re-aligned and re-signed the same way. API 24:
# class status of A2 and B, then 3 alternating blocks of 5 cold starts each. B started 38 ms faster (1053 vs 1091 ms, p 0.017).
# Round 4: C = this branch: D8 (dex and merge) with setEnableExperimentalMissingLibraryApiModeling(true), as Release.java
# sets for R8, and every library dexed against android.jar: does D8 then write stock's stubs? A vs C on API 24, the block
# order alternating (A C, C A, A C, C A).
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
source "$L/setup.sh"
source "$L/sides.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
echo "build --disk_cache=$RUNNER_TEMP/dc" >> ~/.bazelrc
SECTION_LIMIT=900
SDK="$ANDROID_HOME"; ADB="$SDK/platform-tools/adb"; BT="$SDK/build-tools/36.0.0"; F="$RUNNER_TEMP/flutter-3.50.1"
TS="$RUNNER_TEMP/w/android_template"; API=24

check() { python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/dexcls.py"; ls -la /dev/kvm; ls "$BT/aapt2"; ls "$SDK/platforms" | tail -3; }

bazel_side() { # TAG ROOT
  cd "$2/rules_flutter/e2e/android_template"; local t=$SECONDS
  last 4 bazel build -c opt //:android_profile_apk; echo "$1: bazel build -c opt //:android_profile_apk: $((SECONDS - t)) s"
  local apk; apk=$(bazel cquery -c opt --output=files //:android_profile_apk 2> /dev/null | grep '\.apk$' | head -1)
  cp "$apk" "$O/$1.apk"; ls -la "$O/$1.apk"; bazel shutdown
}
a_build() { bazel_side A "$BASE"; }
c_build() { bazel_side C "$HEAD"; }
s_build() {
  local t=$SECONDS
  git clone -q --depth 1 -b 3.50.1 https://github.com/flutter/flutter.git "$F"; git -C "$F" checkout -q -b stable
  "$F/bin/flutter" config --no-analytics > /dev/null 2>&1 || true; "$F/bin/flutter" --disable-analytics > /dev/null 2>&1 || true
  last 2 "$F/bin/flutter" --version
  mkdir -p "$(dirname "$TS")"; cp -r "$BASE/rules_flutter/e2e/android_template" "$TS"; cd "$TS"; rm -rf bazel-* .bazelrc.user
  last 6 "$F/bin/flutter" build apk --profile; echo "S: flutter build apk --profile: $((SECONDS - t)) s"
  cp build/app/outputs/flutter-apk/app-profile.apk "$O/S.apk"
  (cd android && ./gradlew --stop > /dev/null 2>&1) || true; pkill -f GradleDaemon || true; pkill -f KotlinCompileDaemon || true
}
classes() {
  local x; x=$( (ls "$SDK"/platforms/android-36/data/api-versions.xml "$SDK"/platform-tools/api/api-versions.xml 2> /dev/null || true) | head -1)
  local args=("A=$O/A.apk" "C=$O/C.apk")
  python3 "$L/dexcls.py" "$x" "${args[@]}" | tee "$O/classes.md"
  unzip -l "$O/C.apk" | grep '\.dex' || true
}

mkb() { # A2 and B: same zip writer, alignment and key
  local KS="$RUNNER_TEMP/lab.keystore" d="$RUNNER_TEMP/mk"; mkdir -p "$d"
  keytool -genkeypair -keystore "$KS" -storepass android -keypass android -alias lab -dname "CN=Lab" -keyalg RSA -keysize 2048 -validity 1000 > /dev/null 2>&1
  unzip -p "$O/S.apk" classes5.dex > "$d/stubs.dex"
  python3 - "$O/A.apk" "$d/stubs.dex" "$d/A2u.apk" "$d/Bu.apk" <<'Q'
import sys, zipfile
src, stubs, a2, b = sys.argv[1:]
z = zipfile.ZipFile(src)
dexes = [n for n in z.namelist() if n.endswith(".dex")]
for out, extra in ((a2, None), (b, stubs)):
    with zipfile.ZipFile(out, "w") as w:
        for i in z.infolist():
            if i.filename.startswith("META-INF/") and i.filename.rsplit(".", 1)[-1] in ("SF", "RSA", "DSA", "EC", "MF"): continue
            data = z.read(i.filename)
            j = zipfile.ZipInfo(i.filename, date_time=i.date_time); j.external_attr = i.external_attr
            w.writestr(j, data, compress_type=i.compress_type)  # a fresh ZipInfo: writestr moves header_offset
        if extra:
            w.writestr(zipfile.ZipInfo(f"classes{len(dexes) + 1}.dex"), open(extra, "rb").read(), compress_type=zipfile.ZIP_DEFLATED)
print("dex files of A:", dexes)
Q
  local v; for v in A2 B; do
    "$BT/zipalign" -f -P 16 4 "$d/${v}u.apk" "$O/$v.apk"
    "$BT/apksigner" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android "$O/$v.apk"
    "$BT/apksigner" verify "$O/$v.apk"; unzip -l "$O/$v.apk" | grep '\.dex'
  done
}
boot() {
  local img="system-images;android-$API;default;x86_64" t=$SECONDS
  sudo chmod 666 /dev/kvm
  "$SDK/cmdline-tools/latest/bin/sdkmanager" --install emulator platform-tools "$img" > "$O/sdk-$API.log" 2>&1 < <(yes) || { tail -c 3000 "$O/sdk-$API.log"; return 1; }
  echo "image $API: $((SECONDS - t)) s"
  local avd="$HOME/.android/avd"; mkdir -p "$avd/t$API.avd"
  printf 'path=%s\ntarget=android-%s\n' "$avd/t$API.avd" "$API" > "$avd/t$API.ini"
  printf '%s\n' "image.sysdir.1=system-images/android-$API/default/x86_64/" abi.type=x86_64 hw.cpu.arch=x86_64 hw.cpu.ncore=2 \
    hw.ramSize=2048 disk.dataPartition.size=2G hw.gpu.enabled=yes hw.gpu.mode=swiftshader_indirect hw.lcd.width=1080 hw.lcd.height=1920 \
    hw.lcd.density=420 hw.keyboard=yes "tag.id=default" > "$avd/t$API.avd/config.ini"
  export ANDROID_SDK_ROOT="$SDK" ANDROID_AVD_HOME="$avd"
  "$SDK/emulator/emulator" -avd "t$API" -no-window -no-audio -no-boot-anim -gpu swiftshader_indirect -accel on -no-snapshot -wipe-data \
    -port 5554 > "$O/emu-$API.log" 2>&1 &
  timeout 240 "$ADB" wait-for-device || { tail -40 "$O/emu-$API.log"; return 1; }
  local i=0
  until [ "$("$ADB" shell getprop sys.boot_completed 2> /dev/null | tr -d '\r')" = 1 ]; do
    i=$((i + 1)); [ "$i" -lt 300 ] || { tail -40 "$O/emu-$API.log"; return 1; }; sleep 1
  done
  echo "booted API $API in $((SECONDS - t)) s: $("$ADB" shell getprop ro.build.version.release | tr -d '\r') / $("$ADB" shell getprop ro.build.type | tr -d '\r')"
  "$ADB" root > /dev/null 2>&1 || true; sleep 3; "$ADB" wait-for-device
  "$ADB" shell settings put global window_animation_scale 0; "$ADB" shell settings put global transition_animation_scale 0
  "$ADB" shell settings put global animator_duration_scale 0; sleep 20 # let boot-time work settle
}
pkg_of() { "$BT/aapt2" dump badging "$1" | sed -n "s/^package: name='\([^']*\)'.*/\1/p"; }
act_of() { "$BT/aapt2" dump badging "$1" | sed -n "s/^launchable-activity: name='\([^']*\)'.*/\1/p"; }
install() { # TAG
  local pkg; pkg=$(pkg_of "$O/$1.apk")
  "$ADB" uninstall "$pkg" > /dev/null 2>&1 || true
  local t=$SECONDS; "$ADB" install -r "$O/$1.apk" > /dev/null || return 1; echo "$1 installed in $((SECONDS - t)) s"
}
oat() { # TAG: class statuses of the installed odex
  local pkg dir; pkg=$(pkg_of "$O/$1.apk"); dir=$("$ADB" shell pm path "$pkg" | tr -d '\r' | sed 's/^package://; s|/base.apk$||')
  "$ADB" shell ls -la "$dir/oat/x86_64/" || true
  "$ADB" shell "oatdump --oat-file=$dir/oat/x86_64/base.odex --no-disassemble --no-dump:vmap --method-filter=zz_none_zz --output=/data/local/tmp/od.txt" > /dev/null 2>&1 || true
  "$ADB" shell "grep -E '^[0-9]+: L' /data/local/tmp/od.txt" | tr -d '\r' > "$O/oat-$1.txt" || true
  echo "$1: $(wc -l < "$O/oat-$1.txt") classes in the odex; statuses:"
  grep -o '(Status[A-Za-z]*)\|(Verified)\|(RetryVerificationAtRuntime)\|(Resolved)\|(Initialized)\|(Error)' "$O/oat-$1.txt" | sort | uniq -c || true
  "$ADB" shell "grep -m3 -i 'compiler-filter\|filter' /data/local/tmp/od.txt" | tr -d '\r' || true
}
launches() { # TAG N: cold starts
  local pkg act i; pkg=$(pkg_of "$O/$1.apk"); act=$(act_of "$O/$1.apk")
  for i in $(seq "$2"); do
    "$ADB" logcat -c || true; sleep 1
    local tt; tt=$("$ADB" shell am start -W -S -n "$pkg/$act" | tr -d '\r' | sed -n 's/^TotalTime: //p')
    echo "$1 $tt" | tee -a "$O/starts.txt"; sleep 4
  done
  "$ADB" logcat -d > "$O/logcat-$1-last.txt"
  grep -iE "verif|rejecting|failed lock|NoClassDefFound|ClassNotFound|Displayed" "$O/logcat-$1-last.txt" | cut -c1-240 | head -20 || true
}
emu() {
  boot
  local v; for v in A C; do install "$v" && oat "$v"; done
  # warm-up of the device, then alternating blocks of 5 cold starts (a block per install; the odex is rebuilt each time)
  local r; for r in 1 2 3 4; do
    if [ $((r % 2)) = 1 ]; then v="A C"; else v="C A"; fi
    local x; for x in $v; do install "$x" && launches "$x" 5; done
  done
  python3 - "$O/starts.txt" <<'Q'
import collections, statistics, sys
d = collections.defaultdict(list)
for l in open(sys.argv[1]):
    t, v = l.split()[:2] if len(l.split()) > 1 else (l.strip(), "")
    if v.isdigit(): d[t].append(int(v))
for t, v in d.items():
    print(f"{t}: n={len(v)} median={statistics.median(v)} ms min={min(v)} max={max(v)} all={v}")
Q
  "$ADB" emu kill > /dev/null 2>&1 || true
}

smoke check
section a_build a_build
section c_build c_build
section classes classes a_build c_build
section emu emu a_build c_build
finish
