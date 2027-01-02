#!/usr/bin/env bash
# dev_loop_linux.sh VERSION SHA256 [OPTION...]: the hot-reload and debugger driver (agent_e2e, docs/TESTING.md section 2) on a
# Linux desktop under Xvfb, with the stock Flutter SDK VERSION. Runs in rules_flutter/. Leaves the SDK in
# $RUNNER_TEMP/flutter-sdk/VERSION and Bazel's server of the tools shut down. Each OPTION goes to reload_session.
set -euo pipefail
ver="$1" sha="$2"
shift 2
# The driver edits app_en.arb; without an English locale (LANG=C.UTF-8) GLib picks the first supported locale, de, so
# the app shows German text.
export LIBGL_ALWAYS_SOFTWARE=1 LANGUAGE=en_US
bash .github/scripts/e2e_with_fetch_retry.sh bazel build //tools/flutter_dev:flutter_dev //tools/flutter_dev:agent_e2e \
  //tools/flutter_dev:reload_session
# The sessions below build it themselves and take the stock one when a download fails: fetch its sources here.
bash .github/scripts/e2e_with_fetch_retry.sh bazel build //flutter/private:reload_compiler
bin="$(bazel info bazel-bin)/tools/flutter_dev"
bazel shutdown
sdk_dir="$RUNNER_TEMP/flutter-sdk/$ver"
archive="$RUNNER_TEMP/flutter_linux_${ver}-stable.tar.xz"
mkdir -p "$sdk_dir"
curl --fail --retry 5 --retry-all-errors -sSL -o "$archive" \
  "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${ver}-stable.tar.xz"
echo "$sha  $archive" | sha256sum -c -
tar -xJf "$archive" -C "$sdk_dir"
rm -f "$archive"
flutter="$sdk_dir/flutter/bin/flutter"
"$flutter" --suppress-analytics --version
for attempt in 1 2 3; do
  if "$flutter" --suppress-analytics precache --linux; then break; fi
  if [ "$attempt" -eq 3 ]; then exit 1; fi
  sleep 5
done
# The app as it is; then one with a flavor and a version that is not the pubspec's, which it must read at every step.
# The second gets a define of its own, so the stock tool compiles the whole app, the framework's constants too, and
# restarts it after the launch: from Bazel's kernel the constants keep the values that Bazel gave them. Both apps are
# debug builds.
for app in "//:app_linux" "//:app_linux_flavored --expect-env=dev/7.8.9/42 -- --dart-define=DEV_LOOP=1"; do
  # shellcheck disable=SC2086 # a target and its options
  xvfb-run -a -s "-screen 0 1280x800x24" "$bin/agent_e2e" \
    --cwd=e2e/stock_dev_loop \
    --device=linux \
    --flutter-dev="$bin/flutter_dev" \
    --flutter="$flutter" \
    --flutter-version="$ver" \
    --start-timeout=600 \
    --rpc-timeout=120 \
    --target=$app
done
# One long session with the stock compile server and the same one with the rules' reload compiler: the app shows the
# same after each edit. It fails for a Flutter version that has no reload compiler, unless --may-have-no-compiler allows it.
xvfb-run -a -s "-screen 0 1280x800x24" "$bin/reload_session" \
  --cwd=e2e/stock_dev_loop \
  --device=linux \
  --flutter-dev="$bin/flutter_dev" \
  --flutter="$flutter" \
  --flutter-version="$ver" \
  --start-timeout=600 \
  --rpc-timeout=120 \
  --target=//:app_linux \
  "$@"
