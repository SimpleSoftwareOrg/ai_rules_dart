# The emulator alone: a cold boot per test (today) against a snapshot of a booted device.
W="$BASE/rules_flutter/e2e/integration_android"; cd "$W"; sudo chmod 666 /dev/kvm; ls -l /dev/kvm
bz build --nobuild_tests_only @flutter_android_headless_runtime//:adb @flutter_android_headless_runtime//:emulator_files
R=$(dirname "$(dirname "$(dirname "$(realpath "$(bazel cquery --output=files @flutter_android_headless_runtime//:adb 2>/dev/null | tail -1 | sed "s|^external|$(bazel info output_base 2>/dev/null)/external|")")")")"); echo "$R"; ls "$R" "$R/sdk"; echo "$R" > /tmp/runtime-repo
du -smL "$R"/sdk/* "$R/sysroot" | sum
bazel shutdown; python3 "$L/boot.py" "$R" 6
