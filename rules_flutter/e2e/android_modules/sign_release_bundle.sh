#!/usr/bin/env bash
# The Android signing steps of docs/release-pipelines.md, as a CI job runs them, against
# `//:app_release_bundle` of e2e/android_modules (a release whose signing configuration is its own,
# so Bazel builds it unsigned and `//:app_release_bundle_sign` signs it outside the build).
# Makes a throwaway key in a temporary directory (never checked in), passes it through base64 and
# back as the page's snippet does, sets the four ANDROID_KEYSTORE_* / ANDROID_KEY_* variables, runs
# the sign target with a build number, and checks the signed file at the documented path.
set -o errexit -o nounset -o pipefail
export LC_ALL=C

here="${BUILD_WORKSPACE_DIRECTORY:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
cd "$here"

fail() { echo "FAIL: $*" >&2; exit 1; }

# The output base the e2e runner gave the outer `bazel run`: the nested Bazel commands must use
# it too (see ios_spm_model/check_app.sh).
startup=()
if [ -L bazel-bin ]; then
  target="$(readlink bazel-bin)"
  case "$target" in
    */execroot/*) startup=("--output_base=${target%%/execroot/*}") ;;
  esac
fi
bzl() { bazel ${startup[@]+"${startup[@]}"} "$@"; }

# Test-only values for the throwaway key this script makes and deletes. Not secrets.
TEST_KEYSTORE_PASSWORD="rules-flutter-test-store-password"
TEST_KEY_ALIAS="rules-flutter-test-key"
TEST_BUILD_NUMBER=68

for tool in keytool jarsigner base64 python3 cmp; do
  command -v "$tool" >/dev/null 2>&1 || fail "$tool is not on PATH"
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# 1. A throwaway key in a temporary directory, as a CI job's secret store holds a real one.
keytool -genkeypair \
  -keystore "$work/made.jks" \
  -storetype PKCS12 \
  -storepass "$TEST_KEYSTORE_PASSWORD" \
  -alias "$TEST_KEY_ALIAS" \
  -keyalg RSA \
  -keysize 2048 \
  -validity 3650 \
  -dname "CN=rules_flutter release pipeline test" >/dev/null

# 2. Pass it through base64 and back, as the release-pipelines snippet does.
TEST_KEYSTORE_B64="$(base64 < "$work/made.jks")"
KEYSTORE_PATH="$work/upload.jks"
printf '%s' "$TEST_KEYSTORE_B64" | base64 --decode > "$KEYSTORE_PATH"
cmp -s "$work/made.jks" "$KEYSTORE_PATH" || fail "the base64 round trip changed the keystore"

# The SHA-256 of the throwaway key's certificate, as keytool prints it.
keystore_sha256="$(keytool -list -v \
  -storetype PKCS12 \
  -keystore "$KEYSTORE_PATH" \
  -storepass "$TEST_KEYSTORE_PASSWORD" \
  -alias "$TEST_KEY_ALIAS" |
  sed -n 's/^[[:space:]]*SHA256:[[:space:]]*//p' | head -n 1 | tr -d '[:space:]')"
[ -n "$keystore_sha256" ] || fail "keytool -list -v printed no SHA256 for $TEST_KEY_ALIAS"

# 3. Build the mapping and the unsigned bundle with the build number, as the snippet does.
bzl build "--@rules_flutter//flutter:build_number=$TEST_BUILD_NUMBER" \
  //:app_release_mapping //:app_release_bundle
unsigned="$here/bazel-bin/app_release_bundle-unsigned.aab"
[ -f "$unsigned" ] || fail "the build wrote no $unsigned"
cp "$unsigned" "$work/unsigned.aab"

# 4. Sign it outside Bazel with the four environment variables the release page names.
export ANDROID_KEYSTORE_FILE="$KEYSTORE_PATH"
export ANDROID_KEYSTORE_PASSWORD="$TEST_KEYSTORE_PASSWORD"
export ANDROID_KEY_ALIAS="$TEST_KEY_ALIAS"
export ANDROID_KEY_PASSWORD="$TEST_KEYSTORE_PASSWORD"
bzl run "--@rules_flutter//flutter:build_number=$TEST_BUILD_NUMBER" //:app_release_bundle_sign

# 5. The signed file is where the page says it is, and it is signed with the throwaway key.
signed="$here/build/app/outputs/bundle/release/app-release.aab"
[ -f "$signed" ] || fail "the sign target wrote no $signed"
echo "signed: build/app/outputs/bundle/release/app-release.aab"

jarsigner -verify "$signed" > "$work/jarsigner.txt" 2>&1 ||
  { cat "$work/jarsigner.txt" >&2; fail "jarsigner -verify rejected $signed"; }
grep -q '^jar verified\.' "$work/jarsigner.txt" ||
  fail "jarsigner -verify did not report a verified jar: $(cat "$work/jarsigner.txt")"
signed_sha256="$(keytool -printcert -jarfile "$signed" |
  sed -n 's/^[[:space:]]*SHA256:[[:space:]]*//p' | head -n 1 | tr -d '[:space:]')"
[ "$signed_sha256" = "$keystore_sha256" ] ||
  fail "the signed bundle's certificate SHA-256 is '$signed_sha256', not the keystore's '$keystore_sha256'"
echo "certificate SHA-256: $signed_sha256"

# The unsigned bundle Bazel built is not signed with the throwaway key: this check can fail.
if keytool -printcert -jarfile "$work/unsigned.aab" 2>/dev/null |
  sed -n 's/^[[:space:]]*SHA256:[[:space:]]*//p' | grep -qF "$keystore_sha256"; then
  fail "the unsigned bundle built by Bazel is signed with the throwaway key"
fi

# The build number reached the bundle as its versionCode (the same read as ApkCheck.java).
android_home="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
[ -n "$android_home" ] || fail "neither ANDROID_HOME nor ANDROID_SDK_ROOT is set"
aapt2="$(find "$android_home/build-tools" -mindepth 2 -maxdepth 2 -type f -name aapt2 2>/dev/null | sort -V | tail -n 1 || true)"
[ -n "$aapt2" ] || fail "no aapt2 under $android_home/build-tools"
python3 -I - "$signed" "$work/base.apk" <<'PY'
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1]) as source, zipfile.ZipFile(
    sys.argv[2], "w", compression=zipfile.ZIP_DEFLATED
) as base:
    for entry in ("base/manifest/AndroidManifest.xml", "base/resources.pb"):
        base.writestr(entry.rsplit("/", 1)[1], source.read(entry))
PY
badging="$("$aapt2" dump badging "$work/base.apk")"
case "$badging" in
  *"versionCode='$TEST_BUILD_NUMBER'"*) ;;
  *) fail "the signed bundle does not have versionCode $TEST_BUILD_NUMBER: $(printf '%s\n' "$badging" | head -n 1)" ;;
esac
echo "versionCode: $TEST_BUILD_NUMBER"
echo "OK: Android release bundle signed with the throwaway test key at build/app/outputs/bundle/release/app-release.aab"
