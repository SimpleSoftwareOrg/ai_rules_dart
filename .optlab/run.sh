#!/usr/bin/env bash
# L7 d8-stubs round 7 (#935's fix): R8 9.3.16's GlobalSyntheticsGenerator for min API 24 -> D8 through its API
# (lib/GlobalsDex.java; the D8 command line splits a .zip given to --globals into entries without a content kind) ->
# compared byte for byte with stock AGP 9.3.1's extra dex (ref/stock-classes5.dex: classes5.dex of `flutter build apk
# --profile`, e2e/android_template, Flutter 3.50.1, from run 49552309325). Then A2 = the rules' profile APK (main),
# B = A2 + the generated dex as an extra classesN.dex (same zip writer, zipalign and key for both); emulators: API 24
# (class status, NoClassDefFoundError of FlutterActivity$1 per start, cold starts), then API 30 and API 27 (cold starts in
# alternating blocks: how far #935's effect reaches between 24 and 33). Round 8: API 28 and 29 (24 and 27 slower without
# the dex, 30 not), and the D8 settings that give stock's bytes. Round 9 (round 8: 28 +7 ms p 0.35, 29 -90 ms p 0.12 noisy):
# API 29 again with 6 blocks, then API 28 one block for the text of its NoClassDefFoundError lines. Rounds 1-8: branch history.
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
source "$L/setup.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=900
SDK="$ANDROID_HOME"; ADB="$SDK/platform-tools/adb"; BT="$SDK/build-tools/36.0.0"; R8="$RUNNER_TEMP/r8.jar"
JAR="$SDK/platforms/android-36/android.jar"; REF="$HEAD/.optlab/ref/stock-classes5.dex"; export L

check() {
  python3 -m py_compile "$L/dexcls.py" "$L/dexdiff.py" "$L/starts.py"; java -version 2>&1 | head -1; ls -la /dev/kvm "$JAR"
  sha256sum "$REF"
}
a_build() {
  cd "$BASE/rules_flutter/e2e/android_template"; local t=$SECONDS
  last 4 bazel build -c opt //:android_profile_apk; echo "A: bazel build -c opt //:android_profile_apk: $((SECONDS - t)) s"
  local apk; apk=$(bazel cquery -c opt --output=files //:android_profile_apk 2> /dev/null | grep '\.apk$' | head -1)
  cp "$apk" "$O/A.apk"; ls -la "$O/A.apk"; unzip -l "$O/A.apk" | grep '\.dex' || true; bazel shutdown
}
gen() {
  local d="$O/gen"; mkdir -p "$d"
  curl -fsSL -o "$R8" https://dl.google.com/dl/android/maven2/com/android/tools/r8/9.3.16/r8-9.3.16.jar
  local t=$SECONDS
  last 5 java -cp "$R8" com.android.tools.r8.GlobalSyntheticsGenerator --min-api 24 --lib "$JAR" --output "$d/gen.zip"
  echo "GlobalSyntheticsGenerator: $((SECONDS - t)) s, $(stat -c %s "$d/gen.zip") B; kind=$(unzip -p "$d/gen.zip" kind)"
  cp "$d/gen.zip" "$d/gen.globals" # not .zip: D8 then reads the file as ONE globals resource
  # round 7 (run 49561790167): API release = stock byte for byte; debug with class checksums (Dexing.merge's debug setting)
  # FAILS ("has no checksum information while checksum encoding is requested"); the app's merged dex + these globals FAILS
  # (LambdaMethod defined twice). Round 8: the command line (renamed file, no checksums there) and debug without checksums.
  local m; for m in debug release; do
    mkdir -p "$d/cli-$m"
    last 3 java -cp "$R8" com.android.tools.r8.D8 "--$m" --min-api 24 --lib "$JAR" --globals "$d/gen.globals" --output "$d/cli-$m" || true
  done
  last 3 java -cp "$R8" "$L/GlobalsDex.java" "$d/api-file-debug-nock" file debug-nock 24 "$JAR" "$d/gen.globals" || true
  last 3 java -cp "$R8" "$L/GlobalsDex.java" "$d/api-provider-release" provider release 24 "$JAR" "$d/gen.globals" || true
  last 3 java -cp "$R8" "$L/GlobalsDex.java" "$d/api-file-release" file release 24 "$JAR" "$d/gen.globals" || true
  python3 "$L/dexdiff.py" "$REF" "cli-debug=$d/cli-debug" "cli-release=$d/cli-release" "api-file-debug-nock=$d/api-file-debug-nock" \
    "api-provider-release=$d/api-provider-release" "api-file-release=$d/api-file-release" | tee "$O/dexdiff.txt"
  if [ -f "$d/api-file-release/classes.dex" ]; then
    cp "$d/api-file-release/classes.dex" "$O/extra.dex"; echo "B gets the GENERATED dex (api-file-release)"
  else
    cp "$REF" "$O/extra.dex"; echo "FALLBACK: B gets stock's dex"
  fi
  if cmp "$O/extra.dex" "$REF"; then echo "extra.dex == stock classes5.dex (cmp)"; fi
}
mkb() { # A2 and B: same zip writer, alignment and key
  local KS="$RUNNER_TEMP/lab.keystore" d="$RUNNER_TEMP/mk"; mkdir -p "$d"
  keytool -genkeypair -keystore "$KS" -storepass android -keypass android -alias lab -dname "CN=Lab" -keyalg RSA -keysize 2048 -validity 1000 > /dev/null 2>&1
  python3 - "$O/A.apk" "$O/extra.dex" "$d/A2u.apk" "$d/Bu.apk" <<'Q'
import sys, zipfile
src, extra_dex, a2, b = sys.argv[1:]
z = zipfile.ZipFile(src)
dexes = [n for n in z.namelist() if n.endswith(".dex")]
for out, extra in ((a2, None), (b, extra_dex)):
    with zipfile.ZipFile(out, "w") as w:
        for i in z.infolist():
            if i.filename.startswith("META-INF/") and i.filename.rsplit(".", 1)[-1] in ("SF", "RSA", "DSA", "EC", "MF"): continue
            j = zipfile.ZipInfo(i.filename, date_time=i.date_time); j.external_attr = i.external_attr
            w.writestr(j, z.read(i.filename), compress_type=i.compress_type)  # a fresh ZipInfo per copy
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
boot() { # API
  local api=$1 img="system-images;android-$1;default;x86_64" t=$SECONDS
  sudo chmod 666 /dev/kvm
  "$SDK/cmdline-tools/latest/bin/sdkmanager" --install emulator platform-tools "$img" > "$O/sdk-$api.log" 2>&1 < <(yes) || { tail -c 3000 "$O/sdk-$api.log"; return 1; }
  echo "image $api: $((SECONDS - t)) s"
  local avd="$HOME/.android/avd"; mkdir -p "$avd/t$api.avd"
  printf 'path=%s\ntarget=android-%s\n' "$avd/t$api.avd" "$api" > "$avd/t$api.ini"
  printf '%s\n' "image.sysdir.1=system-images/android-$api/default/x86_64/" abi.type=x86_64 hw.cpu.arch=x86_64 hw.cpu.ncore=2 \
    hw.ramSize=2048 disk.dataPartition.size=2G hw.gpu.enabled=yes hw.gpu.mode=swiftshader_indirect hw.lcd.width=1080 hw.lcd.height=1920 \
    hw.lcd.density=420 hw.keyboard=yes "tag.id=default" > "$avd/t$api.avd/config.ini"
  export ANDROID_SDK_ROOT="$SDK" ANDROID_AVD_HOME="$avd"
  "$SDK/emulator/emulator" -avd "t$api" -no-window -no-audio -no-boot-anim -gpu swiftshader_indirect -accel on -no-snapshot -wipe-data \
    -port 5554 > "$O/emu-$api.log" 2>&1 &
  timeout 240 "$ADB" wait-for-device || { tail -40 "$O/emu-$api.log"; return 1; }
  local i=0
  until [ "$("$ADB" shell getprop sys.boot_completed 2> /dev/null | tr -d '\r')" = 1 ]; do
    i=$((i + 1)); [ "$i" -lt 300 ] || { tail -40 "$O/emu-$api.log"; return 1; }; sleep 1
  done
  echo "booted API $api in $((SECONDS - t)) s: $("$ADB" shell getprop ro.build.version.release | tr -d '\r') / $("$ADB" shell getprop ro.build.type | tr -d '\r')"
  "$ADB" root > /dev/null 2>&1 || true; sleep 3; "$ADB" wait-for-device
  "$ADB" shell settings put global window_animation_scale 0; "$ADB" shell settings put global transition_animation_scale 0
  "$ADB" shell settings put global animator_duration_scale 0; sleep 20 # let boot-time work settle
}
kill_emu() {
  "$ADB" emu kill > /dev/null 2>&1 || true
  local i=0; while pgrep -f qemu-system > /dev/null && [ "$i" -lt 60 ]; do sleep 1; i=$((i + 1)); done
  pkill -9 -f qemu-system || true; "$ADB" kill-server > /dev/null 2>&1 || true
}
pkg_of() { "$BT/aapt2" dump badging "$1" | sed -n "s/^package: name='\([^']*\)'.*/\1/p"; }
act_of() { "$BT/aapt2" dump badging "$1" | sed -n "s/^launchable-activity: name='\([^']*\)'.*/\1/p"; }
install() { # TAG
  local pkg; pkg=$(pkg_of "$O/$1.apk")
  "$ADB" uninstall "$pkg" > /dev/null 2>&1 || true
  local t=$SECONDS; "$ADB" install -r "$O/$1.apk" > /dev/null || return 1; echo "$1 installed in $((SECONDS - t)) s"
}
oat() { # TAG: class statuses of the installed odex (API 24)
  local pkg dir; pkg=$(pkg_of "$O/$1.apk"); dir=$("$ADB" shell pm path "$pkg" | tr -d '\r' | sed 's/^package://; s|/base.apk$||')
  "$ADB" shell "oatdump --oat-file=$dir/oat/x86_64/base.odex --no-disassemble --no-dump:vmap --method-filter=zz_none_zz --output=/data/local/tmp/od.txt" > /dev/null 2>&1 || true
  "$ADB" shell "grep -E '^[0-9]+: L' /data/local/tmp/od.txt" | tr -d '\r' > "$O/oat-$1.txt" || true
  echo "$1: $(wc -l < "$O/oat-$1.txt") classes in the odex; statuses:"
  grep -o '(Verified)\|(RetryVerificationAtRuntime)\|(Resolved)\|(Initialized)\|(Error)\|(NotReady)' "$O/oat-$1.txt" | sort | uniq -c || true
  grep 'FlutterActivity\$1' "$O/oat-$1.txt" | cut -c1-160 || true
}
launches() { # TAG N API BLOCK
  local pkg act i; pkg=$(pkg_of "$O/$1.apk"); act=$(act_of "$O/$1.apk")
  for i in $(seq "$2"); do
    "$ADB" logcat -c || true; sleep 1
    local tt; tt=$("$ADB" shell am start -W -S -n "$pkg/$act" | tr -d '\r' | sed -n 's/^TotalTime: //p'); sleep 4
    "$ADB" logcat -d > "$O/lc.txt" 2> /dev/null || true
    local nc fa; nc=$(grep -c 'NoClassDefFoundError' "$O/lc.txt" || true); fa=$(grep -c 'FlutterActivity\$1' "$O/lc.txt" || true)
    [ -f "$O/logcat-$3-$1.txt" ] || cp "$O/lc.txt" "$O/logcat-$3-$1.txt"
    grep -E 'NoClassDefFound|Rejecting re-init' "$O/lc.txt" >> "$O/ncdfe-$3-$1.txt" || true
    echo "$1 $4 ${tt:-x} $nc $fa" | tee -a "$O/starts-$3.txt"
  done
}
blocks() { # API N_BLOCKS
  local r v x; for r in $(seq "$2"); do
    if [ $((r % 2)) = 1 ]; then v="A2 B"; else v="B A2"; fi
    for x in $v; do install "$x" && launches "$x" 5 "$1" "$r"; done
  done
  local t; for t in A2 B; do
    echo "--- API $1 $t, NoClassDefFoundError / re-init lines over all starts, by text:"
    [ -f "$O/ncdfe-$1-$t.txt" ] && sed -E 's/^[0-9-]+ [0-9:.]+ +[0-9]+ +[0-9]+ //' "$O/ncdfe-$1-$t.txt" | cut -c1-300 | sort | uniq -c | sort -rn | head -12 || true
  done
  python3 "$L/starts.py" "$O/starts-$1.txt" A2 B | tee -a "$O/summary.txt"
}
emu28() { boot 28; blocks 28 1; kill_emu; }
emu29() { boot 29; blocks 29 6; kill_emu; }

smoke check
section a_build a_build
section gen gen a_build
section mkb mkb gen
section emu29 emu29 mkb
section emu28 emu28 mkb
finish
