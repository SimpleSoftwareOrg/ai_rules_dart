#!/usr/bin/env bash
# Builds e2e/hello_world's debug Dart kernel, assets and Flutter debug engine
# with Bazel. Writes $OUT/s7/payload.env with absolute paths for s7.sh.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
KIT=$SCRIPT_DIR
REPO=$(cd "$KIT/../../.." && pwd)
OUT=${OUT:-$KIT/out}
STEP_DIR=$OUT/s7
mkdir -p "$STEP_DIR"

fail() {
  printf 'payload: %s\n' "$*" >&2
  exit 1
}

command -v bazel >/dev/null 2>&1 || fail "bazel is not on PATH"
command -v timeout >/dev/null 2>&1 || fail "timeout is not on PATH"
export BAZELISK_HOME=${BAZELISK_HOME:-/opt/bazelisk}
BAZEL_JOBS=${BAZEL_JOBS:-2}
BAZEL_MEMORY_MB=${BAZEL_MEMORY_MB:-3500}
BAZEL_BUILD_TIMEOUT=${BAZEL_BUILD_TIMEOUT:-3600}
BAZEL_CQUERY_TIMEOUT=${BAZEL_CQUERY_TIMEOUT:-300}

# hello_world's MODULE.bazel registers rules_android_ndk, so Bazel evaluates
# the NDK repository even for a Linux host target. Use a real NDK when the Mac
# has one; otherwise give that unused repository a minimal directory tree.
if [ -z "${ANDROID_NDK_HOME:-}" ] || [ ! -d "${ANDROID_NDK_HOME:-}" ]; then
  ANDROID_NDK_HOME="$STEP_DIR/stub-android-ndk"
  mkdir -p "$ANDROID_NDK_HOME"
  ndk_pre="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64"
  mkdir -p "$ndk_pre/bin" "$ndk_pre/sysroot/usr/lib" "$ndk_pre/sysroot/usr/include" \
    "$ndk_pre/lib/clang/18" \
    "$ANDROID_NDK_HOME/sources/android/cpufeatures" \
    "$ANDROID_NDK_HOME/sources/android/native_app_glue"
  cat > "$ndk_pre/bin/clang" <<EOF
#!/bin/sh
if [ "\${1:-}" = "--print-resource-dir" ]; then
  printf '%s\\n' "$ndk_pre/lib/clang/18"
  exit 0
fi
exec /usr/bin/clang "\$@"
EOF
  chmod 0755 "$ndk_pre/bin/clang"
  for ndk_target in arm-linux-androideabi aarch64-linux-android i686-linux-android x86_64-linux-android; do
    mkdir -p "$ndk_pre/sysroot/usr/lib/$ndk_target"
    : > "$ndk_pre/sysroot/usr/lib/$ndk_target/libc++_static.a"
    : > "$ndk_pre/sysroot/usr/lib/$ndk_target/libc++abi.a"
  done
  : > "$ndk_pre/sysroot/usr/include/stdint.h"
  : > "$ANDROID_NDK_HOME/sources/android/cpufeatures/cpu-features.c"
  : > "$ANDROID_NDK_HOME/sources/android/cpufeatures/cpu-features.h"
  : > "$ANDROID_NDK_HOME/sources/android/native_app_glue/android_native_app_glue.c"
  : > "$ANDROID_NDK_HOME/sources/android/native_app_glue/android_native_app_glue.h"
fi
export ANDROID_NDK_HOME

WORKSPACE_DIR="$REPO/rules_flutter/e2e/hello_world"
cd "$WORKSPACE_DIR"

PREEXISTING_BAZEL_PATHS="|"
for path in bazel-*; do
  if [ -e "$path" ] || [ -L "$path" ]; then
    PREEXISTING_BAZEL_PATHS="${PREEXISTING_BAZEL_PATHS}${path}|"
  fi
done

repo_cache_args=()
if [ -n "${BAZEL_REPO_CACHE:-}" ]; then
  repo_cache_args=(--repository_cache="$BAZEL_REPO_CACHE")
fi
ndk_args=(--repo_env=ANDROID_NDK_HOME="$ANDROID_NDK_HOME")

cleanup() {
  bazel shutdown >/dev/null 2>&1 || true
  (
    cd "$WORKSPACE_DIR" || exit 0
    for path in bazel-*; do
      [ -L "$path" ] || continue
      case "$PREEXISTING_BAZEL_PATHS" in
        *"|$path|"*) continue ;;
      esac
      rm -f -- "$path"
    done
  )
}
trap cleanup EXIT

printf '== bazel build //:hello_world_app\n'
timeout "$BAZEL_BUILD_TIMEOUT" bazel --host_jvm_args=-Xmx1000m build \
  -c dbg --jobs="$BAZEL_JOBS" --local_resources=memory="$BAZEL_MEMORY_MB" \
  --lockfile_mode=error \
  "${repo_cache_args[@]}" "${ndk_args[@]}" \
  //:hello_world_app

printf '== bazel build @flutter_ios_engine//:Flutter_xcframework_debug\n'
timeout "$BAZEL_BUILD_TIMEOUT" bazel --host_jvm_args=-Xmx1000m build \
  -c dbg --jobs="$BAZEL_JOBS" --local_resources=memory="$BAZEL_MEMORY_MB" \
  --lockfile_mode=error \
  "${repo_cache_args[@]}" "${ndk_args[@]}" \
  @flutter_ios_engine//:Flutter_xcframework_debug

app_files=$(timeout "$BAZEL_CQUERY_TIMEOUT" bazel --host_jvm_args=-Xmx1000m cquery \
  -c dbg --output=files --lockfile_mode=error //:hello_world_app \
  "${repo_cache_args[@]}" "${ndk_args[@]}")
kernel=""
assets=""
while IFS= read -r line; do
  case "$line" in
    *.dill) kernel=$line ;;
    *_flutter_assets) assets=$line ;;
  esac
done <<< "$app_files"
[ -n "$kernel" ] && [ -f "$kernel" ] || fail "hello_world_app did not produce a .dill kernel"
[ -n "$assets" ] && [ -d "$assets" ] || fail "hello_world_app did not produce hello_world_app_flutter_assets"
KERNEL_ABS=$(cd "$(dirname "$kernel")" && printf '%s/%s\n' "$(pwd -P)" "$(basename "$kernel")")
ASSETS_DIR_ABS=$(cd "$(dirname "$assets")" && printf '%s/%s\n' "$(pwd -P)" "$(basename "$assets")")
[ -d "$KERNEL_ABS" ] && fail "kernel path is a directory: $KERNEL_ABS"
[ -d "$ASSETS_DIR_ABS" ] || fail "assets directory missing: $ASSETS_DIR_ABS"

engine_files=$(timeout "$BAZEL_CQUERY_TIMEOUT" bazel --host_jvm_args=-Xmx1000m cquery \
  -c dbg --output=files --lockfile_mode=error @flutter_ios_engine//:Flutter_xcframework_debug \
  "${repo_cache_args[@]}" "${ndk_args[@]}")
engine_member=$(printf '%s\n' "$engine_files" | grep -m1 '/Flutter.xcframework/' || true)
[ -n "$engine_member" ] || fail "Flutter.xcframework_debug produced no files"
OUTPUT_BASE=$(timeout 180 bazel --host_jvm_args=-Xmx1000m info output_base)
case "$engine_member" in
  external/*) engine_member="$OUTPUT_BASE/$engine_member" ;;
  /*) ;;
  *) engine_member="$PWD/$engine_member" ;;
esac
xc_dir=${engine_member%%/Flutter.xcframework/*}/Flutter.xcframework
XC_ABS=$(cd "$xc_dir" && pwd -P)
[ -d "$XC_ABS" ] || fail "Flutter.xcframework missing at $XC_ABS"
FLUTTER_SIM_FRAMEWORK=$(find "$XC_ABS" -type d -path '*simulator/Flutter.framework' -print -quit)
[ -n "$FLUTTER_SIM_FRAMEWORK" ] || fail "no simulator Flutter.framework in $XC_ABS"

resolve_bazel_file() {
  local p=$1 candidate
  case "$p" in
    /*) candidate=$p ;;
    external/*) candidate="$OUTPUT_BASE/$p" ;;
    *) candidate="$PWD/$p" ;;
  esac
  if [ -e "$candidate" ]; then
    (cd "$(dirname "$candidate")" && printf '%s/%s\n' "$(pwd -P)" "$(basename "$candidate")")
  else
    printf '%s\n' "$candidate"
  fi
}

# Ask Bazel for the snapshot files of the toolchain repo this app's host
# platform resolves to. If that query is unavailable, accept only a single
# distinct file under the output base; differing versions are an error.
case "$(uname -m)" in
  x86_64|amd64) host_platform=linux-x64 ;;
  arm64|aarch64) host_platform=linux-arm64 ;;
  *) fail "unsupported host architecture: $(uname -m)" ;;
esac
toolchain_build=$(timeout 120 bazel --host_jvm_args=-Xmx1000m query --output=build \
  "@flutter_toolchains//:${host_platform}_toolchain" \
  "${repo_cache_args[@]}" "${ndk_args[@]}" 2>/dev/null || true)
toolchain_label=$(printf '%s\n' "$toolchain_build" | sed -n 's/^[[:space:]]*toolchain = "\([^"]*\)".*/\1/p' | head -n 1)
VM_SNAPSHOT=""
ISOLATE_SNAPSHOT=""
if [ -n "$toolchain_label" ]; then
  tc_repo=${toolchain_label%%//*}
  vm_file=$(timeout "$BAZEL_CQUERY_TIMEOUT" bazel --host_jvm_args=-Xmx1000m cquery \
    --output=files --lockfile_mode=error \
    "${repo_cache_args[@]}" "${ndk_args[@]}" \
    "$tc_repo//:host-tools/vm_isolate_snapshot.bin" 2>/dev/null | tail -n 1 || true)
  iso_file=$(timeout "$BAZEL_CQUERY_TIMEOUT" bazel --host_jvm_args=-Xmx1000m cquery \
    --output=files --lockfile_mode=error \
    "${repo_cache_args[@]}" "${ndk_args[@]}" \
    "$tc_repo//:host-tools/isolate_snapshot.bin" 2>/dev/null | tail -n 1 || true)
  if [ -n "$vm_file" ] && [ -n "$iso_file" ]; then
    VM_SNAPSHOT=$(resolve_bazel_file "$vm_file")
    ISOLATE_SNAPSHOT=$(resolve_bazel_file "$iso_file")
  fi
fi
if [ -n "$VM_SNAPSHOT" ] && [ -n "$ISOLATE_SNAPSHOT" ] && [ -f "$VM_SNAPSHOT" ] && [ -f "$ISOLATE_SNAPSHOT" ]; then
  printf 'snapshot files from toolchain %s\n' "$toolchain_label"
else
  mapfile -t vm_matches < <(find -L "$OUTPUT_BASE" -name 'vm_isolate_snapshot.bin' -print 2>/dev/null | sort)
  mapfile -t iso_matches < <(find -L "$OUTPUT_BASE" -name 'isolate_snapshot.bin' -print 2>/dev/null | sort)
  if [ "${#vm_matches[@]}" -eq 1 ] && [ "${#iso_matches[@]}" -eq 1 ]; then
    VM_SNAPSHOT=${vm_matches[0]}
    ISOLATE_SNAPSHOT=${iso_matches[0]}
    printf 'snapshot files from unique files under %s (toolchain cquery gave: %s)\n' "$OUTPUT_BASE" "${toolchain_label:-nothing}"
  else
    printf 'snapshot cquery toolchain label: %s\n' "${toolchain_label:-none}" >&2
    printf 'vm_isolate_snapshot.bin matches:\n%s\n' "${vm_matches[*]:-none}" >&2
    printf 'isolate_snapshot.bin matches:\n%s\n' "${iso_matches[*]:-none}" >&2
    fail "could not select one toolchain's VM snapshots (differing copies found)"
  fi
fi

{
  printf "KERNEL_DILL='%s'\n" "$KERNEL_ABS"
  printf "ASSETS_DIR='%s'\n" "$ASSETS_DIR_ABS"
  printf "FLUTTER_SIM_FRAMEWORK='%s'\n" "$FLUTTER_SIM_FRAMEWORK"
  printf "VM_SNAPSHOT='%s'\n" "$VM_SNAPSHOT"
  printf "ISOLATE_SNAPSHOT='%s'\n" "$ISOLATE_SNAPSHOT"
} > "$STEP_DIR/payload.env"

printf 'payload kernel: %s\n' "$KERNEL_ABS"
printf 'payload assets: %s\n' "$ASSETS_DIR_ABS"
printf 'payload framework: %s\n' "$FLUTTER_SIM_FRAMEWORK"
