"""The host and cross-compilation target platforms of the Dart SDK, a leaf with no loads.

It sits apart from `toolchains_repo.bzl`, which loads `versions.bzl`, so that
the pub scanner and prebuilt tool repository rules do not load the SDK
version table (#790).
"""

visibility(["//dart/..."])

# HOST platforms: those we download an SDK for and can run a build on. Each key
# is both the download-URL slug and the `versions.bzl` checksum key:
# https://storage.googleapis.com/dart-archive/channels/stable/release/{version}/sdk/dartsdk-{platform}-release.zip
# Every entry costs one SHA-256 per pinned version, so add one only for a
# platform Bazel itself ships a release for. Cross-compilation destinations go
# in `TARGET_ONLY_PLATFORMS` instead.
PLATFORMS = {
    "macos-arm64": struct(
        compatible_with = [
            "@platforms//os:macos",
            "@platforms//cpu:aarch64",
        ],
        dart_os = "macos",
        dart_arch = "arm64",
    ),
    "macos-x64": struct(
        compatible_with = [
            "@platforms//os:macos",
            "@platforms//cpu:x86_64",
        ],
        dart_os = "macos",
        dart_arch = "x64",
    ),
    "linux-x64": struct(
        compatible_with = [
            "@platforms//os:linux",
            "@platforms//cpu:x86_64",
        ],
        dart_os = "linux",
        dart_arch = "x64",
    ),
    "linux-arm64": struct(
        compatible_with = [
            "@platforms//os:linux",
            "@platforms//cpu:aarch64",
        ],
        dart_os = "linux",
        dart_arch = "arm64",
    ),
    "windows-x64": struct(
        compatible_with = [
            "@platforms//os:windows",
            "@platforms//cpu:x86_64",
        ],
        dart_os = "windows",
        dart_arch = "x64",
    ),
}

# Cross-compilation destinations with no SDK download and no host support.
# Cross-compilation reuses the HOST SDK's frontend with pinned per-pair
# `gen_snapshot_<host>_<target>` and `dartaotruntime_<target>` artifacts from
# `versions.bzl`, so no `dartsdk-<key>-release.zip` is fetched. Keys are still
# real SDK slugs, so promoting one to a full `PLATFORMS` entry later is a move
# plus its host SDK checksums.
#
# Neither is a host: Bazel publishes no riscv64 or armv7 release, so neither CPU
# can ever be an exec platform.
TARGET_ONLY_PLATFORMS = {
    "linux-riscv64": struct(
        compatible_with = [
            "@platforms//os:linux",
            "@platforms//cpu:riscv64",
        ],
        dart_os = "linux",
        dart_arch = "riscv64",
    ),
    # Dart's `linux-arm` is armv7 hardfloat. NOTE: `@platforms//cpu:arm` is an
    # ALIAS for `aarch32` — a different constraint value — and constraint
    # matching has no subtyping, so a user platform declaring `:arm` will NOT
    # resolve this toolchain. It must declare `:armv7`.
    "linux-arm": struct(
        compatible_with = [
            "@platforms//os:linux",
            "@platforms//cpu:armv7",
        ],
        dart_os = "linux",
        dart_arch = "arm",
    ),
}

# Every platform usable as a cross-compilation TARGET: hosts plus target-only.
TARGET_PLATFORMS = dict(PLATFORMS)

TARGET_PLATFORMS.update(TARGET_ONLY_PLATFORMS)

# Known-working cross-compilation pairs: exec platform -> list of target platforms.
# Dart's AOT compiler can cross-compile exe and aot-snapshot to these targets.
# Keys must be `PLATFORMS` (an exec platform needs an SDK); values must be
# `TARGET_PLATFORMS`.
CROSS_TARGETS = {
    "macos-arm64": ["linux-x64", "linux-arm64", "linux-riscv64", "linux-arm"],
    "macos-x64": ["linux-x64", "linux-arm64", "linux-riscv64", "linux-arm"],
    "linux-x64": ["linux-arm64", "linux-riscv64", "linux-arm"],
    "linux-arm64": ["linux-x64", "linux-riscv64", "linux-arm"],
    "windows-x64": ["linux-x64", "linux-arm64", "linux-riscv64", "linux-arm"],
}
