#!/usr/bin/env bash
# L7 android-cache: remote/disk caching of Android's own actions (D8, R8, L8, aapt2, manifest merge, packaging, signing,
# bundletool, Maven). e2e/android_plugins, debug (-c dbg //:app //:app_apk) and release (-c opt //:app_release_apk
# //:app_release_bundle), built in two checkouts ($BASE and $HEAD: other paths, own output bases, and for the second another
# path of the Android SDK and NDK, as on another machine) against ONE disk cache: which spawns of the second have another
# key, why, and whether their outputs are the same anyway. Then both flows again in the first checkout after `bazel clean`,
# without the cache: outputs that differ for an equal key (non-determinism). Main's rules; nothing changed.
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"; T="$RUNNER_TEMP"
source "$L/setup.sh"; source "$L/sides.sh"
sudo fallocate -l 6G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=1150
W1="$BASE/rules_flutter/e2e/android_plugins"; W2="$HEAD/rules_flutter/e2e/android_plugins"; DC="$T/dc"; SDK2="$T/other/place/android-sdk"
FLOWS="dbg opt"
fargs() { case "$1" in dbg) echo "-c dbg //:app //:app_apk" ;; opt) echo "-c opt //:app_release_apk //:app_release_bundle" ;; esac; }

check() {
  python3 -m py_compile "$L/cachecmp.py" "$L/outdiff.py"
  test -d "$ANDROID_HOME/ndk/$NDK_VERSION"; df -h "$T" "$ANDROID_HOME" | tail -2
  # The second machine's SDK: the same files at another path (hard links).
  # The second machine's SDK: the same files at another path (a bind mount; hard links to root's files are refused).
  sudo mkdir -p "$SDK2"; sudo mount --bind "$ANDROID_HOME" "$SDK2"; ls "$SDK2/ndk"
  diff <(git -C "$BASE" ls-files rules_flutter rules_dart | md5sum) <(git -C "$HEAD" ls-files rules_flutter rules_dart | md5sum) && echo "same tracked files"
  git -C "$HEAD" diff --stat "$(git -C "$BASE" rev-parse HEAD)" -- rules_flutter rules_dart | tail -1; echo "(empty: the rules are the same)"
}
build_all() { # CHECKOUT N, EXTRA FLAGS...
  local w="$1" n="$2" name; shift 2; cd "$w"
  for name in $FLOWS; do
    last 3 bazel build $(fargs $name) --disk_cache="$DC" --remote_download_outputs=all "$@" --execution_log_json_file="$T/x${n}_$name.json"
  done
}
first() {
  local s=$SECONDS; build_all "$W1" 1; echo "checkout 1: $((SECONDS - s)) s"
  cd "$W1"; mkdir -p "$T/snap1"; cp -al "$(bazel info output_path 2>/dev/null)" "$T/snap1/bazel-out"; bazel info execution_root 2>/dev/null > "$T/root1"
  bazel shutdown
}
second() {
  local s=$SECONDS
  build_all "$W2" 2 --repo_env=ANDROID_HOME="$SDK2" --repo_env=ANDROID_NDK_HOME="$SDK2/ndk/$NDK_VERSION"
  echo "checkout 2: $((SECONDS - s)) s"; cd "$W2"; bazel info execution_root 2>/dev/null > "$T/root2"; bazel shutdown
}
keys() {
  local name
  for name in $FLOWS; do
    python3 "$L/cachecmp.py" keys "second checkout, $name ($(fargs $name))" "$T/x1_$name.json" "$T/x2_$name.json" | tee -a "$GITHUB_STEP_SUMMARY"
    echo "#### inside the differing outputs, $name"; python3 "$L/outdiff.py" "$T/snap1" "$(cat "$T/root2")" "$T/x1_$name.json" "$T/x2_$name.json"
  done
}
again() {
  cd "$W1"; local name
  for name in opt; do  # dbg: 726 of 726 spawns the same in run 49463563055
    last 1 bazel clean
    last 3 bazel build $(fargs $name) --disk_cache= --execution_log_json_file="$T/y_$name.json"
    python3 "$L/cachecmp.py" same "same checkout again after bazel clean, no cache, $name" "$T/x1_$name.json" "$T/y_$name.json" | tee -a "$GITHUB_STEP_SUMMARY"
    echo "#### inside the differing outputs, $name"; python3 "$L/outdiff.py" "$T/snap1" "$(bazel info execution_root 2>/dev/null)" "$T/x1_$name.json" "$T/y_$name.json"
  done
  bazel shutdown
}

smoke check
section first first
section second second first
section keys keys second
section again again first
cp "$T"/x*.json "$T"/y*.json "$O/" 2>/dev/null; gzip "$O"/*.json 2>/dev/null
finish
