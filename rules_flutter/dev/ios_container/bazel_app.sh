#!/usr/bin/env bash
# Builds one app of e2e/ios_pods/container with rules_flutter and rules_apple in the container, and unpacks its bundle.
# usage (from s9.sh and s11.sh): bazel_app.sh plain|pods
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=common.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/common.sh"
app=$1
case "$app" in plain) step_init s9 ;; pods) step_init s11 ;; *) exit 2 ;; esac
require_container

XCODE=$(DEVELOPER_DIR="$XCODE_APP/Contents/Developer" xcrun xcodebuild -version) || die "cannot read the version of Xcode in $XCODE_APP"
DECLARED=$(sed -n 's/^    version = "\(.*\)",$/\1/p' "$KIT/bazel/BUILD.bazel")
case "$XCODE" in
  "Xcode $DECLARED"*) ;;
  *) die "Xcode is $(printf '%s' "$XCODE" | head -n 1), but bazel/BUILD.bazel declares $DECLARED: change it there" ;;
esac
SDK=$(DEVELOPER_DIR="$XCODE_APP/Contents/Developer" xcrun --sdk iphonesimulator --show-sdk-version) || die "cannot read the version of the simulator SDK in $XCODE_APP"
DECLARED_SDK=$(sed -n 's/^    default_ios_sdk_version = "\(.*\)",$/\1/p' "$KIT/bazel/BUILD.bazel")
[ "$SDK" = "$DECLARED_SDK" ] || die "the simulator SDK is $SDK, but bazel/BUILD.bazel declares $DECLARED_SDK: change it there"

case "$(uname -m)" in aarch64) config=ios_container_arm64 ;; *) config=ios_container_x64 ;; esac
cd "$KIT/../../e2e/ios_pods"
BAZEL=(bazel --bazelrc=/opt/ios_container.bazelrc --host_jvm_args=-Xmx1500m)
FLAGS=(
  "--config=$config" -c dbg --ios_multi_cpus=sim_arm64
  # Another build of Xcode has the same paths: its name makes the steps run again.
  "--action_env=XCODE_BUILD=${XCODE##* }"
  "--repository_cache=${BAZEL_REPO_CACHE:-/root/.cache/bazel-repo}"
  "--jobs=${BAZEL_JOBS:-3}" "--local_resources=memory=${BAZEL_MEMORY_MB:-3500}"
  --experimental_convenience_symlinks=ignore --lockfile_mode=off --verbose_failures
)
run timeout "${BAZEL_BUILD_TIMEOUT:-7200}" "${BAZEL[@]}" build "${FLAGS[@]}" "//container:$app"
IPA=$("${BAZEL[@]}" cquery "${FLAGS[@]}" --output=files "//container:$app" 2>>"$LOG" | grep '\.ipa$' | head -n 1) || die "Bazel names no .ipa for //container:$app"
# cquery names it from the execution root, and no bazel-out link leads there from the workspace.
EXECROOT=$("${BAZEL[@]}" info execution_root 2>>"$LOG") || die "Bazel names no execution root"
IPA=$EXECROOT/$IPA
rm -rf "$STEP_DIR/Payload" "$STEP_DIR/$app.app"
run unzip -q "$IPA" -d "$STEP_DIR"
"${BAZEL[@]}" shutdown
[ -d "$STEP_DIR/Payload/$app.app" ] || die "the .ipa has no Payload/$app.app"
mv "$STEP_DIR/Payload/$app.app" "$STEP_DIR/$app.app"

bundle=$STEP_DIR/$app.app
run plutil -convert xml1 -o "$STEP_DIR/Info.xml" "$bundle/Info.plist"
grep -q '<key>UILaunchScreen</key>' "$STEP_DIR/Info.xml" || die "Info.plist has no UILaunchScreen"
count=0
for binary in "$bundle/$app" "$bundle"/Frameworks/*.framework; do
  if [ -d "$binary" ]; then binary=$binary/$(basename "$binary" .framework); fi
  is_macho_arm64 "$binary" || die "$binary is not an arm64 Mach-O binary"
  has_code_signature "$binary" || die "$binary has no signature"
  count=$((count + 1))
done
[ "$count" -ge 3 ] || die "only $count binaries in $bundle: the app, Flutter and App are expected"
ok "$app.app built by Bazel with ${XCODE%%$'\n'*}: $count signed arm64 binaries"
