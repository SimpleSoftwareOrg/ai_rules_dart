#!/usr/bin/env bash
# Hosted Linux desktop hot-reload verification for a debug app with equal twin builds.
set -euo pipefail

ver="3.47.9"
sha="25ed8c3c29d51a7353f2a944310b478af8214920639524b19c50a19e6c044c5a"

export LIBGL_ALWAYS_SOFTWARE=1 LANGUAGE=en_US

sudo apt-get update -qq
sudo apt-get install -y -qq --no-install-recommends \
  xvfb libgtk-3-0 libgl1-mesa-dri libegl1 libgles2 ninja-build clang cmake pkg-config

cd "${GITHUB_WORKSPACE:?}/rules_flutter"
bash .github/scripts/e2e_with_fetch_retry.sh bazel build //tools/flutter_dev:flutter_dev //tools/flutter_dev:agent_e2e
bin="$(bazel info bazel-bin)/tools/flutter_dev"
bazel shutdown

sdk_dir="${RUNNER_TEMP:-/tmp}/flutter-sdk/$ver"
archive="${RUNNER_TEMP:-/tmp}/flutter_linux_${ver}-stable.tar.xz"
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

bak="$(mktemp)"
cp e2e/stock_dev_loop/BUILD.bazel "$bak"
trap 'cp "$bak" e2e/stock_dev_loop/BUILD.bazel; rm -f e2e/stock_dev_loop/twin_flavor.bzl "$bak"' EXIT

cat >e2e/stock_dev_loop/twin_flavor.bzl <<'EOF'
load("@rules_dart//dart:providers.bzl", "DartInfo")

def _twin_impl(_settings, attr):
    return {"//:twin_flavor": attr.flavor}

_twin = transition(
    implementation = _twin_impl,
    inputs = [],
    outputs = ["//:twin_flavor"],
)

def _twin_library_impl(ctx):
    return [ctx.attr.library[DartInfo], ctx.attr.library[DefaultInfo]]

twin_library = rule(
    implementation = _twin_library_impl,
    attrs = {
        "flavor": attr.string(mandatory = True),
        "library": attr.label(mandatory = True, providers = [DartInfo]),
    },
    cfg = _twin,
)
EOF

python3 -c '
p = "e2e/stock_dev_loop/BUILD.bazel"
loads = "load(\"@bazel_skylib//rules:common_settings.bzl\", \"string_flag\")\nload(\":twin_flavor.bzl\", \"twin_library\")\n"
s = open(p).read()
open(p, "w").write(loads + s)
'

cat >>e2e/stock_dev_loop/BUILD.bazel <<'EOF'

string_flag(
    name = "twin_flavor",
    build_setting_default = "main",
)

twin_library(
    name = "counter_lib_twin",
    flavor = "alt",
    library = "//packages/counter_lib",
)

flutter_application(
    name = "twin_app_flutter",
    package_name = "counter",
    srcs = glob(["lib/**/*.dart"]),
    defines = ["TWIN=1"],
    main = "lib/main.dart",
    pub_packages = "@deps//packages",
    pubspec_srcs = ASSETS,
    tags = ["manual"],
    deps = [
        "@rules_flutter//flutter/debug_agent",
        "//packages/counter_lib",
        ":counter_lib_twin",
        "//packages/counter_plugin",
        "@deps//:flutter",
        "@deps//:flutter_localizations",
        "@deps//:intl",
        "@deps//:path_provider",
    ],
)

flutter_linux_app(
    name = "app_linux_twin",
    app_name = "counter",
    application = ":twin_app_flutter",
    gtk_app_id = "dev.rdf.counter",
    tags = ["manual"],
    target_compatible_with = ["@platforms//os:linux"],
)
EOF

(
  cd e2e/stock_dev_loop
  build_log="$(mktemp)"
  bazel build //:app_linux_twin 2>&1 | tee "$build_log"
  bazel aquery 'mnemonic("FlutterTwinBuildCheck", deps(//:twin_app_flutter))' | grep -F "packages/counter_lib"
  rm -f "$build_log"
  bazel shutdown
)

xvfb-run -a -s "-screen 0 1280x800x24" "$bin/agent_e2e" \
  --cwd=e2e/stock_dev_loop \
  --device=linux \
  --flutter-dev="$bin/flutter_dev" \
  --flutter="$flutter" \
  --flutter-version="$ver" \
  --start-timeout=600 \
  --rpc-timeout=120 \
  --target=//:app_linux_twin
echo "HOT RELOAD TWIN BUILD OK"
