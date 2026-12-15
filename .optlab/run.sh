#!/usr/bin/env bash
# L7 parity-ndk: libdartjni.so (package:jni, built by the rules' overlay with the NDK C toolchain of rules_android_ndk) in the
# release APK of e2e/android_plugins targets API 31 (the extension's default api_level) where stock's CMake build targets 21,
# and the app's minSdk is 24. A: main as it is. B: the workspace with android_ndk_repository_extension.configure(api_level = 24).
# C: stock's library (flutter build apk --release, Flutter 3.47.7, from run 49509325701). Each one dlopen()ed by a test program
# (NDK clang, API 24) on an x86_64 emulator of Android 9 (API 28) and Android 10 (API 29); then the release app of A and of B
# itself, whose main() calls path_provider (package:jni) and prints the result.
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O/so"
source "$L/setup.sh"
source "$L/sides.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=900
W="$HEAD/rules_flutter/e2e/android_plugins"; SDK="$ANDROID_HOME"; ADB="$SDK/platform-tools/adb"
CLANG="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin/x86_64-linux-android24-clang"

check() { python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/ndknote.py"; ls "$CLANG"; test -f "$HEAD/.optlab/fix/stock-x86_64-libdartjni.so"; ls -la /dev/kvm; }

lib_of() { # lib_of TAG: the x86_64 and arm64 libdartjni.so of the release split APKs
  local t
  for t in x86_64 arm64_v8a; do
    local apk; apk=$(bazel cquery -c opt --output=files "//:app_release_apk_$t" 2> /dev/null | grep '\.apk$' | head -1)
    unzip -p "$apk" "lib/${t/_v8a/-v8a}/libdartjni.so" > "$O/so/$1-$t-libdartjni.so"
    [ "$t" != x86_64 ] || cp "$apk" "$RUNNER_TEMP/$1-x86_64.apk"
  done
  python3 "$L/ndknote.py" "$O/so/$1"-*.so
}
build_a() {
  cd "$W"; local t=$SECONDS
  last 3 bazel build -c opt //:app_release_apk_x86_64 //:app_release_apk_arm64_v8a; echo "A built in $((SECONDS - t)) s"
  lib_of A
}
build_b() {
  cd "$W"
  python3 - MODULE.bazel <<'Q'
import sys
p = sys.argv[1]; s = open(p).read(); a = 'use_repo(android_ndk_repository_extension, "androidndk")'
assert s.count(a) == 1
open(p, "w").write(s.replace(a, "android_ndk_repository_extension.configure(api_level = 24)\n" + a))
Q
  grep -n "configure(api_level" MODULE.bazel
  local t=$SECONDS
  last 3 bazel build -c opt --lockfile_mode=update //:app_release_apk_x86_64 //:app_release_apk_arm64_v8a; echo "B built in $((SECONDS - t)) s"
  lib_of B
  cp "$HEAD/.optlab/fix/stock-x86_64-libdartjni.so" "$O/so/C-x86_64-libdartjni.so"; python3 "$L/ndknote.py" "$O/so/C-x86_64-libdartjni.so"
  git -C "$HEAD" checkout -q -- rules_flutter/e2e/android_plugins/MODULE.bazel rules_flutter/e2e/android_plugins/MODULE.bazel.lock
  bazel shutdown
}

emu() { # emu API: boot an x86_64 emulator of that API level, dlopen A, B and C on it
  local api=$1 img="system-images;android-$1;default;x86_64" t=$SECONDS
  sudo chmod 666 /dev/kvm
  "$ADB" emu kill > /dev/null 2>&1 || true; pkill -f qemu-system || true; sleep 3
  # Not `yes | sdkmanager`: yes ends with SIGPIPE, and pipefail fails the pipeline.
  "$SDK/cmdline-tools/latest/bin/sdkmanager" --install emulator platform-tools "$img" > "$O/sdk-$api.log" 2>&1 < <(yes) || { tail -c 3000 "$O/sdk-$api.log"; return 1; }
  echo "image $api: $((SECONDS - t)) s"
  # The AVD written by hand (avdmanager left none in round 2, silently).
  local avd="$HOME/.android/avd"; mkdir -p "$avd/t$api.avd"
  printf 'path=%s\ntarget=android-%s\n' "$avd/t$api.avd" "$api" > "$avd/t$api.ini"
  printf '%s\n' "image.sysdir.1=system-images/android-$api/default/x86_64/" abi.type=x86_64 hw.cpu.arch=x86_64 hw.cpu.ncore=2 \
    hw.ramSize=2048 disk.dataPartition.size=2G hw.gpu.enabled=yes hw.gpu.mode=swiftshader_indirect hw.lcd.width=1080 hw.lcd.height=1920 \
    hw.lcd.density=420 hw.keyboard=yes "tag.id=default" > "$avd/t$api.avd/config.ini"
  export ANDROID_SDK_ROOT="$SDK" ANDROID_AVD_HOME="$avd"
  "$SDK/emulator/emulator" -list-avds
  "$SDK/emulator/emulator" -avd "t$api" -no-window -no-audio -no-boot-anim -gpu swiftshader_indirect -accel on -no-snapshot -wipe-data \
    -port 5554 > "$O/emu-$api.log" 2>&1 &
  timeout 240 "$ADB" wait-for-device || { tail -40 "$O/emu-$api.log"; return 1; }
  local i=0
  until [ "$("$ADB" shell getprop sys.boot_completed 2> /dev/null | tr -d '\r')" = 1 ]; do
    i=$((i + 1)); [ "$i" -lt 240 ] || { tail -40 "$O/emu-$api.log"; return 1; }; sleep 1
  done
  echo "booted API $api in $((SECONDS - t)) s: $("$ADB" shell getprop ro.build.version.release | tr -d '\r') / sdk $("$ADB" shell getprop ro.build.version.sdk | tr -d '\r') / $("$ADB" shell getprop ro.product.cpu.abi | tr -d '\r')"
  "$CLANG" -o "$RUNNER_TEMP/dl" "$HEAD/.optlab/fix/dl.c"
  "$ADB" push "$RUNNER_TEMP/dl" /data/local/tmp/dl > /dev/null
  local f
  for f in A B C; do "$ADB" push "$O/so/$f-x86_64-libdartjni.so" "/data/local/tmp/$f-libdartjni.so" > /dev/null; done
  "$ADB" shell chmod 755 /data/local/tmp/dl
  "$ADB" shell /data/local/tmp/dl /data/local/tmp/A-libdartjni.so /data/local/tmp/B-libdartjni.so /data/local/tmp/C-libdartjni.so | tee "$O/dlopen-$api.txt"
  # The app itself (A: main, B: api_level = 24): its main() calls path_provider (package:jni) and prints the result.
  local v pkg="dev.rdf.counter"
  for v in A B; do
    "$ADB" uninstall "$pkg" > /dev/null 2>&1 || true
    "$ADB" install -r "$RUNNER_TEMP/$v-x86_64.apk" > /dev/null || { echo "$v: install failed"; continue; }
    "$ADB" logcat -c
    "$ADB" shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 > /dev/null 2>&1
    sleep 20
    "$ADB" logcat -d > "$O/logcat-$api-$v.txt"
    echo "--- app $v on API $api: $(grep -c . "$O/logcat-$api-$v.txt") log lines; process: $("$ADB" shell pidof "$pkg" | tr -d '\r')"
    grep -E "rdf-plugin|FATAL EXCEPTION|UnsatisfiedLinkError|dlopen failed|libdartjni|AndroidRuntime" "$O/logcat-$api-$v.txt" | cut -c1-300 | head -25 || true
  done
  "$ADB" emu kill > /dev/null 2>&1 || true; sleep 5; pkill -f qemu-system || true
}
# The other road to Android native code: a package's build hook (e2e/build_hooks: sqlite3, native_add), which gets
# --@rules_dart//dart:hook_android_api (default 24) as targetNdkApi.
hooks_api() {
  cd "$HEAD/rules_flutter/e2e/build_hooks"; local t=$SECONDS
  last 3 bazel build //:app_x64_apk; echo "build_hooks debug x86_64 APK: $((SECONDS - t)) s"
  local apk; apk=$(bazel cquery --output=files //:app_x64_apk 2> /dev/null | grep '\.apk$' | head -1)
  mkdir -p "$O/hooks"; (cd "$O/hooks" && unzip -qo "$OLDPWD/$apk" 'lib/*'); find "$O/hooks" -name '*.so' | sort
  python3 "$L/ndknote.py" $(find "$O/hooks" -name '*.so' ! -name libflutter.so | sort)
  bazel shutdown
}
emu28() { emu 28; }
emu29() { emu 29; }

smoke check
section build_a build_a
section build_b build_b build_a
section emu28 emu28 build_b
section emu29 emu29 build_b
section hooks_api hooks_api
finish
