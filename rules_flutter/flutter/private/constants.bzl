"""Shared constants for rules_flutter."""

visibility(["//flutter/..."])

# The environment keys that differ from app to app and from flavor to flavor:
# `flutter build --flavor`, `--build-name` and `--build-number`.
APP_ENV_KEYS = ["FLUTTER_APP_FLAVOR", "FLUTTER_BUILD_NAME", "FLUTTER_BUILD_NUMBER"]

# Minimum OS deployment targets: both the default and the floor.
#
# These are not a style choice. The prebuilt engine these rules vend is itself
# built for a minimum, and a bundle cannot honour one below it: the link warns
# ("building for iOS-simulator-14.0, but linking with dylib ... built for newer
# version 15.0"), and the engine is what the app loads at launch. So a lower
# value here would not widen the audience, it would only move the failure.
#
# Read the floor off the framework rather than off a changelog — it moves with
# the pinned engine, and the binary is the thing that has to load:
#
#   otool -l Flutter.framework/Flutter | grep -A 4 LC_BUILD_VERSION
#
# Measured on the pinned engine: iOS 15.0, macOS 12.0.
IOS_MINIMUM_OS_VERSION = "15.0"
MACOS_MINIMUM_OS_VERSION = "12.0"

# First line of every Dart file the rules write into a user's package, never of a file of the user's.
# (The web plugin registrant is the stock tool's text, which has a line of its own or needs none.)
#
# Such a file is compiled with the language version of the user's package, the lower bound in its
# pubspec.yaml, which may be older than the syntax we write. With this line it names its own version.
# It has to be at least what those files use (3.3, extension types) and at most the Dart of the oldest
# Flutter line (3.44: Dart 3.12), where `e2e/oldest_line` compiles them. `goldens/comparator.dart` is a
# source file and repeats the line; `generated_dart_version_test` compares them all.
GENERATED_DART_VERSION = "// @dart = 3.11"

# Default Android SDK version targets.
ANDROID_MIN_SDK_VERSION = "21"
ANDROID_TARGET_SDK_VERSION = "35"

# Minimum JDK major version required to compile and run the Android build tools
# (`tool_lib`, `tool`, `tool_once`, `pin`, `install`, `sign`, `apk_check`).
#
# AGP 9.3.1's tool jars (`manifest-merger-32.3.1.jar`, `builder-9.3.1.jar`,
# `aaptcompiler-9.3.1.jar`, `gradle-9.3.1.jar`, `aapt2-proto-9.3.1-15703166.jar`,
# etc.) are compiled to class file major version 61 (Java 17), while
# `r8-9.3.16.jar` and `bundletool-1.18.3.jar` are class file major version 55
# (Java 11). `rules_flutter/flutter/private/android_model/tools/*.java` also use
# Java 17 APIs (`java.util.HexFormat`, `Files.mismatch`, `Stream.toList()`).
# Bazel defaults `--tool_java_runtime_version` to `remotejdk_11` and
# `--tool_java_language_version` to 11, so Android tool targets transition up
# to this version when the configured JDK is older or unset.
ANDROID_TOOL_MIN_JDK = 17

# Android ABI directory name for each engine architecture this ruleset builds.
ANDROID_ABI_FOR_ARCH = {
    "arm": "armeabi-v7a",
    "arm64": "arm64-v8a",
    "x64": "x86_64",
}

def ios_engine_xcframework():
    """The Flutter.xcframework of the build's mode: debug (JIT), profile or release (AOT).

    The labels resolve through this module's repo mapping, so a consumer needs none of these repos in
    `use_repo`.
    """
    return select({
        Label("@rules_flutter//flutter/private:dbg"): [Label("@flutter_ios_engine//:Flutter_xcframework_debug")],
        Label("@rules_flutter//flutter/private:profile"): [Label("@flutter_ios_engine_profile//:Flutter_xcframework")],
        "//conditions:default": [Label("@flutter_ios_engine//:Flutter_xcframework")],
    })
