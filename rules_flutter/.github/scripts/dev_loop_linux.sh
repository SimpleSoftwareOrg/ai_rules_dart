#!/usr/bin/env bash
# dev_loop_linux.sh VERSION SHA256: the hot-reload and debugger driver (agent_e2e, docs/TESTING.md section 2) on a
# Linux desktop under Xvfb, with the stock Flutter SDK VERSION. Runs in rules_flutter/. Leaves the SDK in
# $RUNNER_TEMP/flutter-sdk/VERSION and Bazel's server of the tools shut down.
set -euo pipefail
ver="$1" sha="$2"
# The driver edits app_en.arb; without an English locale (LANG=C.UTF-8) GLib picks the first supported locale, de, so
# the app shows German text.
export LIBGL_ALWAYS_SOFTWARE=1 LANGUAGE=en_US
bash .github/scripts/e2e_with_fetch_retry.sh bazel build //tools/flutter_dev:flutter_dev //tools/flutter_dev:agent_e2e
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
xvfb-run -a -s "-screen 0 1280x800x24" "$bin/agent_e2e" \
  --cwd=e2e/stock_dev_loop \
  --device=linux \
  --target=//:app_linux \
  --flutter-dev="$bin/flutter_dev" \
  --flutter="$flutter" \
  --flutter-version="$ver" \
  --start-timeout=600 \
  --rpc-timeout=120
