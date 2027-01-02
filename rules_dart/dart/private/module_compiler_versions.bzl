"""The pinned source closure of the module compiler, per Dart SDK version.

The module compiler (`//dart/private/tools:module_compiler.dart`) is built on
the Dart SDK's own front end, at the tag of the SDK that runs it: the kernel
format and the front end's API move with every release, and the tool reads
both from the tag instead of following them by hand. The SDK does not ship
those sources, so each supported SDK version pins them here:

- `sha256`: the checksum of the SDK tag's source archive,
  `https://github.com/dart-lang/sdk/archive/refs/tags/<version>.tar.gz`.
  GitHub publishes no checksum for a tag archive; this is the digest of the
  archive as first fetched, so a changed archive fails the fetch.
- `revision`: the SDK's commit, as its `revision` file states it. The SDK's
  own tools are built with `-Dsdk_hash=<first 10 characters>`, and a kernel
  carries that hash; the module compiler is built the same way, so its
  kernels are the ones the SDK's own compiler writes.
- `language_versions`: the language version each SDK package's pubspec
  states, for the package config the tool is built with.

An SDK version without a row cannot compile kernel modules, unless whoever
declares its toolchain gives the same fields: a `dart_module_compiler_sources`
repository (`//dart:repositories.bzl`) and
`declare_dart_sdk_toolchains(module_compiler_sources = ...)`, as rules_flutter
does for the Dart of a Flutter release its root module pins (`tools_pin`).
Adding a row is: fetch the tag archive, record its checksum and the three
fields above, and run `//dart/tests:module_compiler_*` against it.
"""

visibility(["//dart/..."])

# The SDK packages the tool imports. Only their `lib/` directories are kept.
MODULE_COMPILER_SDK_PACKAGES = [
    "_fe_analyzer_shared",
    "_js_interop_checks",
    "build_integration",
    "dev_compiler",
    "front_end",
    "js_shared",
    "kernel",
    "vm",
]

MODULE_COMPILER_SOURCES = {
    "3.14.5": struct(
        sha256 = "d4d37688cdee3e07f55dc9fe02a196517d4a31a1c37b3f3f34c9d414f88f482b",
        revision = "5c0d316d3a95d591473122071ac829c1b04b2d23",
        language_versions = {
            "_fe_analyzer_shared": "3.11",
            "_js_interop_checks": "3.12",
            "build_integration": "3.13",
            "dev_compiler": "3.14",
            "front_end": "3.13",
            "js_shared": "3.12",
            "kernel": "3.13",
            "vm": "3.12",
        },
    ),
    "3.14.4": struct(
        sha256 = "ee0ab598959a1596c08738170bbbbace3d6f3b68f4b0835d2f817a1248862366",
        revision = "d3a238dfe09ec01d7a421364e6bca21e8d677ad3",
        language_versions = {
            "_fe_analyzer_shared": "3.11",
            "_js_interop_checks": "3.12",
            "build_integration": "3.13",
            "dev_compiler": "3.14",
            "front_end": "3.13",
            "js_shared": "3.12",
            "kernel": "3.13",
            "vm": "3.12",
        },
    ),
    "3.14.3": struct(
        sha256 = "8605ac66073237f8cb1269822c99a87e8d7d5c1253c60bc58f7780703699ba78",
        revision = "a1c36d80a694895d4174b7229251261d7d524d2d",
        language_versions = {
            "_fe_analyzer_shared": "3.11",
            "_js_interop_checks": "3.12",
            "build_integration": "3.13",
            "dev_compiler": "3.14",
            "front_end": "3.13",
            "js_shared": "3.12",
            "kernel": "3.13",
            "vm": "3.12",
        },
    ),
    "3.14.2": struct(
        sha256 = "72357b13499d2fd63c5cf2304c461e25f33707854ce1f4effcb9e2fb513d25f5",
        revision = "00891b1a251ec6b56a9819c6e2fedad7a9de5372",
        language_versions = {
            "_fe_analyzer_shared": "3.11",
            "_js_interop_checks": "3.12",
            "build_integration": "3.13",
            "dev_compiler": "3.14",
            "front_end": "3.13",
            "js_shared": "3.12",
            "kernel": "3.13",
            "vm": "3.12",
        },
    ),
    "3.14.1": struct(
        sha256 = "eb16c29569bc8ebe9e88add7387cbc2d7dcfb0e0edec855b8b758575c0a7c4cc",
        revision = "c8a0db5978a68d4037f7e5294ffc79867935c8c2",
        language_versions = {
            "_fe_analyzer_shared": "3.11",
            "_js_interop_checks": "3.12",
            "build_integration": "3.13",
            "dev_compiler": "3.14",
            "front_end": "3.13",
            "js_shared": "3.12",
            "kernel": "3.13",
            "vm": "3.12",
        },
    ),
    "3.14.0": struct(
        sha256 = "f9cdd43f4c05d7f8cbd1caea31e3505d1f81c489d008c063c7bc028364844f65",
        revision = "fa8c1270c374c1346931583a17c3b7f278d3822d",
        language_versions = {
            "_fe_analyzer_shared": "3.11",
            "_js_interop_checks": "3.12",
            "build_integration": "3.13",
            "dev_compiler": "3.14",
            "front_end": "3.13",
            "js_shared": "3.12",
            "kernel": "3.13",
            "vm": "3.12",
        },
    ),
    "3.13.7": struct(
        sha256 = "cd2a1450f33cfeb35f180d33b836ab92a663d1335ee7f953ae3ebcb20308c99d",
        revision = "416e33b0ffaef062a60ec966bb8c82ed2b83f128",
        language_versions = {
            "_fe_analyzer_shared": "3.11",
            "_js_interop_checks": "3.12",
            "build_integration": "3.13",
            "dev_compiler": "3.12",
            "front_end": "3.13",
            "js_shared": "3.12",
            "kernel": "3.13",
            "vm": "3.12",
        },
    ),
    "3.13.5": struct(
        sha256 = "2da077bf89f3a14ae5a741728549371d87013265df49b8cace6475bd9ffc59e3",
        revision = "04bcd1036cdc799ac6564988f159ee454d42c822",
        language_versions = {
            "_fe_analyzer_shared": "3.11",
            "_js_interop_checks": "3.12",
            "build_integration": "3.13",
            "dev_compiler": "3.12",
            "front_end": "3.13",
            "js_shared": "3.12",
            "kernel": "3.13",
            "vm": "3.12",
        },
    ),
    "3.12.2": struct(
        sha256 = "e84861c0a725990b6efbec1ec3be7cbf38352983871f8e74c3d42bc259a0a0d8",
        revision = "d684a576a6aa954ae107a03b2b4e1d61c3bebe93",
        language_versions = {
            "_fe_analyzer_shared": "3.9",
            "_js_interop_checks": "3.12",
            "build_integration": "3.12",
            "dev_compiler": "3.12",
            "front_end": "3.12",
            "js_shared": "3.12",
            "kernel": "3.12",
            "vm": "3.12",
        },
    ),
}

# The directory of `//dart/private/tools:front_end_compat` whose
# `front_end_compat.dart` the module compiler of a Dart SDK line is built
# with: the calls into the front end whose API differs by line. A line this
# table does not list takes `current`, the API of Dart 3.14 and later.
FRONT_END_COMPAT = {
    "3.12": "sdk_3_12",
    "3.13": "sdk_3_13",
}

def front_end_compat_dir(version):
    """The `FRONT_END_COMPAT` directory of a Dart SDK version.

    Args:
      version: A Dart SDK version (`3.12.2`, `3.14.0-1.0.dev`, `3.13.5+corp`).

    Returns:
      The directory name under `//dart/private/tools:front_end_compat`.
    """
    parts = version.split("-")[0].split("+")[0].split(".")
    return FRONT_END_COMPAT.get(".".join(parts[:2]), "current")

# The hosted packages those SDK packages import. The SDK takes them from its
# own `DEPS`, so they are not in the tag archive; these are the versions pub
# resolves, with pub.dev's published archive checksums. One set serves every
# SDK version until one stops compiling against it.
MODULE_COMPILER_HOSTED_PACKAGES = {
    "args": struct(
        version = "2.7.0",
        sha256 = "d0481093c50b1da8910eb0bb301626d4d8eb7284aa739614d2b394ee09e3ea04",
        language_version = "3.3",
    ),
    "collection": struct(
        version = "1.19.1",
        sha256 = "2f5709ae4d3d59dd8f7cd309b4e023046b57d8a6c82130785d2b0e5868084e76",
        language_version = "3.4",
    ),
    "meta": struct(
        version = "1.19.0",
        sha256 = "307249ce4ff29d58a18e97f6345f539382eb9c9c29ecda628900f31de0443dd9",
        language_version = "3.5",
    ),
    "package_config": struct(
        version = "3.0.0",
        sha256 = "ffcf4cf3d6c0b74ac43708d9f56625506e8a68aa935abe9d267a7330f320eb5d",
        language_version = "3.11",
    ),
    "path": struct(
        version = "1.9.1",
        sha256 = "75cca69d1490965be98c73ceaea117e8a04dd21217b37b292c9ddbec0d955bc5",
        language_version = "3.4",
    ),
    "source_maps": struct(
        version = "0.10.14",
        sha256 = "14c2945847669b44089bb1222f66873d7ff7103c58911917f2a63c5a62327898",
        language_version = "3.3",
    ),
    "source_span": struct(
        version = "1.10.2",
        sha256 = "56a02f1f4cd1a2d96303c0144c93bd6d909eea6bee6bf5a0e0b685edbd4c47ab",
        language_version = "3.1",
    ),
    "string_scanner": struct(
        version = "1.4.1",
        sha256 = "921cd31725b72fe181906c6a94d987c78e3b98c2e205b397ea399d4054872b43",
        language_version = "3.1",
    ),
    "term_glyph": struct(
        version = "1.2.2",
        sha256 = "7f554798625ea768a7518313e58f83891c7f5024f88e46e7182a4558850a4b8e",
        language_version = "3.1",
    ),
    "yaml": struct(
        version = "3.1.4",
        sha256 = "f67cdd8e07d3c6329146aaef1ba043542b3134c12489f553ca9a7435d1068aea",
        language_version = "3.4",
    ),
}

def module_compiler_repo_name(version):
    """The name of the repository holding one SDK version's source closure.

    Args:
      version: A Dart SDK version string.

    Returns:
      The apparent repository name, e.g. `dart_module_compiler_3_13_5`.
    """
    return "dart_module_compiler_" + version.replace(".", "_").replace("-", "_")

def module_compiler_sources_label(version, given = None):
    """The sources target of an SDK version, or None when it is not pinned.

    The label goes through the `dart_module_compiler` hub, the one repository
    this module imports, so the closure of a version is fetched only when a
    toolchain of that version is used. A version without a row takes the
    caller's sources, if any: `declare_dart_sdk_toolchains(
    module_compiler_sources = ...)`, a `dart_module_compiler_sources`
    repository's. A row wins over them.

    Args:
      version: A Dart SDK version string.
      given: The caller's sources for a version without a row, or None.

    Returns:
      A `Label` (or `given`), or None.
    """
    if version not in MODULE_COMPILER_SOURCES:
        return given
    return Label("@dart_module_compiler//:" + version)
