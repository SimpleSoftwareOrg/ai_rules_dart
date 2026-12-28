# Flutter SDK versions

How `rules_flutter` picks, pins, extends, and mirrors the Flutter SDK.

## Stock releases

`flutter/private/versions.bzl` lists every supported release: `FLUTTER_VERSIONS`
maps the tag to its framework commit (which `FlutterVersion.frameworkRevision`
reports), engine revision, material-fonts GCS path, and framework
source-tarball sha256; `ARTIFACT_CHECKSUMS` maps each engine artifact to its
sha256. Every repository rule reads its checksums through
`flutter_source_sha256()` / `flutter_artifact_sha256()`, and a missing entry
fails the fetch naming the artifact and the version instead of accepting
whatever bytes the server returns. Nothing is ever fetched without a recorded
sha256.

## Release lines

The tables list three stable lines: 3.47.9, the default, and the older patch
3.47.7 (`flutter.toolchain(flutter_version = "3.47.7")`), 3.50.4, 3.50.3 and
3.50.1, the current stable line (`flutter.toolchain(flutter_version = "3.50.4")`), and
3.44.8, for apps not yet on 3.47 (`flutter.toolchain(flutter_version =
"3.44.8")`; the 3.44 line is held at the release its users run, not its newest
patch). The
default is the line the rules' users are on, not the newest listed release: a
workspace that names no version gets 3.47.9. Where stock builds differently from one line to the next, the
rules follow the line of the SDK they build with, and
`flutter/private/sdk_lines.bzl` is the one place that says how:
`FLUTTER_SDK_LINES` has an entry per line, each field naming the stock change
it follows. The toolchain puts the entry in `FlutterSdkInfo.line`; repository
rules call `flutter_sdk_line(version)`.

| Entry | 3.50 | 3.47 | 3.44 | Stock change |
|---|---|---|---|---|
| `icon_tree_shaker` | `recorded_uses`: the compilers record the icons used | `const_finder`: `const_finder.dart.snapshot` reads the app's kernel (web: a `dart compile js --cfe-only` kernel) | `const_finder` | #190225, #191702 |
| `ddc_dart_sdk_js` | `kernel/ddc/canary/dart_sdk.js` | `kernel/ddcLibraryBundle-canvaskit/dart_sdk.js` | as 3.47 | #193193 |
| `framework_shader_dirs` | `material/shaders`, `widgets/shaders` | as 3.50 | `material/shaders` | `widgets/shaders` is new in 3.47 |
| `assets_tool_api` | `api_3_50` | `api_3_47` | `api_3_47` | `TargetPlatform.fromName`, `writeBundle(platform:)` |
| `test_bundle_native_assets_manifest` | yes | no | no | #192800 |
| `android_gradle_plugin` (oldest and newest the e2e apps pin) | 9.1.1, 9.3.1 | 8.11.1, 9.1.1 | 9.0.1, 9.0.1 | the AGP of the pins CI builds; the floors stay stock's; plugin 8 is tested at 8.11.1 alone |

A line is a release's `<major>.<minor>`: every patch, a custom release and a
local SDK take their line's entry by the version they carry, and a version
between two lines takes the older one's. Every e2e workspace builds on the
default unless it exists for the other line and says so; `e2e/other_line` is
the proof of the line that is not the default: a project stock 3.47.7 made,
locked with stock 3.50.1 and pinned again with stock 3.50.4, built and shipped on 3.50.4.
`e2e/oldest_line` is the proof of the oldest line: a project stock 3.44 made,
pinned with stock 3.44.8, built and shipped on 3.44.8; `e2e/ios_path_plugin`
builds its iOS app on 3.44.8 too (`line_3_44/`, with the 3.44 project's own
`pubspec.yaml`, whose Dart floor is 3.12). `rules_dart`'s `e2e/other_sdk` does
the same for Dart 3.13.5, and its `e2e/oldest_sdk` for Dart 3.12.2.

## Root-pin-wins selection

Each module in the build graph may request `flutter.toolchain(flutter_version
= ...)` for the default toolchain name, but the root module's pin wins:
`select_toolchain_version()` (in `flutter/private/toolchain_selection.bzl`,
mirroring `rules_dart`) picks the root request when there is one, and the
highest requested version otherwise. A dependency can suggest a version;
only the root module decides. Pins accept a numeric dotted core with an
optional semver-style `-<prerelease>` and/or `+<build>` suffix
(`3.44.1-acme`, `3.45.0-0.1.pre`, `3.44.1+corp.7`): ordering is numeric on
the core, a prerelease sorts below its release, and build metadata never
decides. Anything else fails naming the offending version. Two
equal-rank requests spelled differently (`3.44.1` vs `3.44.1+corp.7`)
are a hard error naming both requesting modules — neither spelling is
deterministically "the same" SDK, so pin one with `flutter.toolchain(`
`flutter_version = ...)` in the root module instead of letting tag
order pick.

The same root-wins rule applies to `local_path`: a root
`flutter.toolchain(local_path = ...)` overrides same-name version requests
from dependencies (the override is printed as a NOTE), so a root that goes
offline never conflicts with a dependency that suggests a download. "Mixed"
is an error only when the root module itself sets both — `local_path` and
`flutter_version` in one tag, or a local tag and a download tag for the same
name. A `local_path` in a non-root module is always an error.

## Custom releases (`flutter.version`)

Only the root module may register versions `versions.bzl` does not list — an
older stable, a rebuild, an enterprise engine. Budget for it up front: every
release needs its `engine_revision`, `source_sha256`, `material_fonts_url`,
and one `artifact_sha256` entry per artifact the repositories fetch — 62 for
each listed release, the same set `ARTIFACT_CHECKSUMS` lists per stock version
(`e2e/smoke`'s `3.47.70` tag copies the default 3.47.9's set verbatim):

```starlark
flutter.version(
    version = "3.47.70",
    engine_revision = "<engine commit the artifacts are published under>",
    source_sha256 = "<sha256 of the framework source tarball>",
    material_fonts_url = "flutter_infra_release/flutter/fonts/<...>/fonts.zip",
    artifact_sha256 = {
        "dart-sdk-linux-x64.zip": "<sha256>",
        # ... one entry per artifact the repositories fetch
    },
)
flutter.toolchain(
    name = "custom",
    flutter_version = "3.47.70",
)
```

`android-arm64-profile/artifacts.zip` and `android-x64-profile/artifacts.zip`
came later than the others. A release registered without them keeps working:
only `--output_groups=engine_maven` of a profile `flutter_android_aar` needs
them, and its error names the entry to add.

`merge_custom_versions()` folds root registrations into copies of the stock
tables, so every repository rule keeps reading through the same lookup
functions — now against the merged tables. The guards are:

- A `flutter.version` tag in a non-root module fails the build.
- Registering a version `versions.bzl` already lists fails (a custom release
  is never a silent override of a stock one).
- `version`, `engine_revision`, `source_sha256`, and `material_fonts_url`
  are all mandatory.
- A fetched artifact without a checksum in the merged table fails exactly
  like a stock one does, naming the artifact and the version — and the
  message points at the tag's own `artifact_sha256` for custom versions
  rather than at `versions.bzl`.

`engine_base_url` and `source_url` point a custom release at a replacement
origin serving the same layout (an enterprise mirror of the engine revision
directory, a vendored source tarball). They are per-release origins, not
general mirrors: plain host mirroring stays Bazel's job — see below.

`e2e/smoke` registers release `3.47.70`, an enterprise-style rebuild label
over the default 3.47.9's bytes, and resolves a toolchain from it. `material_fonts_url`
takes a GCS path as above; a full `https://` URL is used as-is.

That is enough to fetch the release, not to build an app with it: its asset
tool and, when it brings a Dart version rules_dart does not list, its module
compiler are built from sources that a table inside the rules pins per
version. A custom release gives both in its tools pin (next section).

## Tools pin

Two tools of a build are compiled per release from pinned sources: the asset
tool, from the release's own `flutter_tools` and the hosted packages it
imports (`FLUTTER_ASSETS_TOOL_SOURCES`,
`flutter/private/flutter_assets_tool_versions.bzl`), and the module compiler,
from the Dart SDK's own front end at the tag of the Dart version the release
bundles (`MODULE_COMPILER_SOURCES`, rules_dart's
`dart/private/module_compiler_versions.bzl`). A release those tables do not
list builds no asset bundle (`Flutter 3.47.5 has no pinned asset tool
sources`), and with a Dart version rules_dart does not list, no Dart library
compiles to a kernel module either. The root module gives both rows in one
JSON file, `tools_pin`:

```starlark
flutter.version(
    version = "3.47.5",
    # ... engine_revision, source_sha256, material_fonts_url, artifact_sha256
    # as above ...
    tools_pin = "//:flutter_3_47_5.json",
)
flutter.toolchain(flutter_version = "3.47.5")

# A local SDK of such a release takes it on its toolchain:
flutter.toolchain(
    name = "local",
    local_path = "third_party/flutter",
    tools_pin = "//:flutter_3_47_5.json",
)
```

```json
{
  "asset_tool": {
    "api": "api_3_47",
    "flutter_tools_language_version": "3.11",
    "source_packages": {},
    "packages": {
      "archive": {
        "version": "3.6.1",
        "sha256": "cb6a278ef2dbb298455e1a713bda08524a175630ec643a242c399c932a0a1f7d",
        "language_version": "3.0"
      }
    }
  },
  "module_compiler": {
    "dart_version": "3.13.4",
    "revision": "b530c21f7de367b94fb04787bfed9d8e989d75e8",
    "sha256": "8a6040a7998e157e4ff6ec29141a78478aac000b372a2b065a9c53ba40cf8fa9",
    "language_versions": {
      "_fe_analyzer_shared": "3.11",
      "build_integration": "3.13",
      "front_end": "3.13",
      "kernel": "3.13",
      "vm": "3.12"
    }
  }
}
```

(`packages` is cut to one entry here; `e2e/custom_release/flutter_3_47_5.json`
is a whole file, for Flutter 3.47.5 and Dart 3.13.4.) To write one by hand,
with the release's stock SDK extracted:

- `asset_tool.api`: the `assets_tool_api` of the release's line in the table
  above (`api_3_47` for 3.44 and 3.47, `api_3_50` for 3.50).
- `asset_tool.flutter_tools_language_version`: the language version of
  `packages/flutter_tools/pubspec.yaml` (its `sdk:` lower bound, `^3.11.0-0`
  is `3.11`).
- `asset_tool.source_packages`: each directory of
  `packages/flutter_tools/packages/` with its pubspec's language version
  (`{}` before 3.50).
- `asset_tool.packages`: each hosted package the tool's import closure
  reaches, at the version and with the `sha256` of
  `packages/flutter_tools/pubspec.lock`, and its own pubspec's language
  version. The row of the nearest listed release of the same line is the
  place to start: compare each version and `sha256` with the lock. Every
  package of the closure must be there; one that is missing fails the
  tool's compile, naming it.
- `module_compiler`: for the Dart version of `bin/cache/dart-sdk/version`.
  `revision` is `bin/cache/dart-sdk/revision`; `sha256` is the checksum of the
  tag's source archive,
  `https://github.com/dart-lang/sdk/archive/refs/tags/<dart_version>.tar.gz`;
  `language_versions` are the `sdk:` lower bounds of `pkg/<name>/pubspec.yaml`
  in that archive for the five packages above. `url` and `strip_prefix` name
  another source archive of that SDK and its top directory (default: the tag's
  archive and `sdk-<dart_version>`). Leave the part out when rules_dart lists
  the release's Dart version; when it does, its own row is used anyway.

The checks:

- Only the root module sets `tools_pin` (it sets `flutter.version` and
  `local_path` alone), and on `flutter.toolchain` only with `local_path`. The
  file must be one of the root module's own repository: a label into another
  repository fails.
- A listed release is never replaced by a pin: a pin for one fails, naming
  the version. A local SDK's version is read when its repositories are
  fetched, so that is where its pin is checked.
- The release's line must be one this version of rules_flutter knows (the
  table above), and `api` must be that line's. A newer line fails with
  `Flutter line 3.53 is new: this version of rules_flutter does not support
  it`: its `flutter_tools` may take calls the asset tool does not know.
- `module_compiler.dart_version` must be the release's own Dart version, and
  `module_compiler.revision` its Dart SDK's `revision` file. Both are checked
  when the SDK's repositories are fetched, before anything is built.
- A file with a missing field, an unknown key or a malformed checksum fails
  when the module extension reads it, naming the field.

`e2e/custom_release` builds and tests an app with an image and a font on
Flutter 3.47.5 with Dart 3.13.4, which no table lists, from its root module
alone, and checks that the same release without a pin fails naming
`tools_pin`.

## Offline SDKs (`local_path`)

`flutter.toolchain(local_path = ...)` sources every repository out of a
pre-extracted Flutter SDK instead of the network. The SDK must be a complete
install that has run `flutter precache` for every platform the build touches:

```starlark
flutter.toolchain(
    name = "local",
    local_path = "third_party/flutter",
)
```

```sh
# One host's desktop tools plus every target platform (Android, iOS, macOS,
# Linux, Windows, web). Repeat on each host OS you build on: the host-tools
# directories (`bin/cache/artifacts/engine/<host>/`) are per host.
flutter precache --android --ios --web --linux --windows --macos
# ... or everything for every host at once:
flutter precache --all-platforms
```

A relative path resolves against the main workspace root; an absolute path is
used as-is. `~` is not expanded: `local_path = "~/flutter"` resolves to a
literal `~` directory under the workspace root, not the home directory —
spell the home directory out. Each repository symlinks the SDK subtree it needs out of the
`bin/cache` layout and fails — never falling back to the network — when a
piece is absent:

- `bin/cache/dart-sdk` (the Flutter-bundled Dart SDK) and
  `bin/cache/flutter.version.json` (the version stamp every check reads);
- `bin/cache/artifacts/engine/<host>/` host tools, where `<host>` is per host
  OS family: `darwin-x64` on every Mac (even Apple Silicon), `linux-x64`,
  `linux-arm64`, or `windows-x64`;
- `bin/cache/artifacts/engine/common/` (debug and product patched SDKs),
  `bin/cache/artifacts/material_fonts/`, and `bin/cache/flutter_web_sdk/`;
- per-target engines: `ios*` / `android-*` (device and simulator, every mode),
  `darwin-x64*` / `linux-<arch>` / `windows-<arch>*` desktop engines (the
  macOS one as `FlutterMacOS.xcframework`), and the `android-*-release/` and
  `android-*-profile/` cross-compile `gen_snapshot` binaries;
- `packages/` (the framework sources, and `packages/flutter_tools/`, which
  the asset tool is built from), and `bin/cache/pkg/sky_engine/` (the
  analyzer package).

Linked trees are watched, so SDK edits invalidate the repositories. Files a
fetch must modify (the dartdev AOT snapshot) are staged
as repo-owned copies. The SDK tree itself is never written: every `BUILD`
file lands in a repo-owned directory, and links are never written through,
so a read-only system-wide install works. A `pubspec.lock` with a `flutter:`
floor is checked against the local SDK's own version at fetch time, exactly
like the download-mode pin.

Only the root module may use `local_path`, and it is mutually exclusive with
downloading. `e2e/smoke` resolves a toolchain from a checked-in `fake_sdk`
tree this way; the tree mirrors the real cache layout above with placeholder
files (see `flutter precache --all-platforms` on a real install for the
reference), so the offline fetch paths run in CI without a 7 GB SDK.

## The dartdev snapshot patch

`flutter_engine_artifacts` rewrites one call site in
`dart-sdk/bin/snapshots/dartdev_aot.dart.snapshot` at fetch time, neutralizing
`DartNativeAssetsBuilder.findPubspec` so `dart compile exe` cannot walk parent
directories into `execroot/_main/pubspec.yaml` on Windows (where Bazel uses a
SymlinkForest without sandboxing) and run `pub get` without `FLUTTER_ROOT`.
The patch program is `flutter/private/dartdev_patch/patch.dart`, read by label
and run on a sha256-pinned `dartvm` — never the host PATH, never host Python.

Which snapshots get patched: every x86-64 ELF snapshot is patched on every
fetching host with byte-identical results, so all five SDK repos carry
identical bytes whichever host fetched them. Non-ELF snapshots (macOS Mach-O)
and non-x86-64 ELF snapshots (arm64 Linux) are left untouched: `dartvm`
cannot execute a foreign-OS Mach-O binary, and the arm64 snapshot's
machine code differs from the x86-64 pattern the patch matches, so patching
it would corrupt the file.

Failure is always closed, never silent: a missing snapshot fails in download
mode (the archive layout changed — update the patch for the new layout) but
is skipped in local mode (a trimmed tree stages nothing, so there is nothing
to rewrite); a snapshot whose bytes no longer match fails naming the
platform, the file, and `patch.dart` as what to update; an unknown fetching
host OS or CPU fails naming the machine's values. No patch result is ignored.

Local mode stages the SDK as symlinks plus two repo-owned copies —
`bin/dart` and `bin/snapshots/dartdev_aot.dart.snapshot` — and nothing else is
copied, so the whole SDK is never duplicated and the user's tree is never
written. The `dart` copy matters: `dart` finds its snapshots next to its own
real path, so a symlinked launcher would resolve through to the user's SDK
and run its unpatched snapshot instead of the declared, patched one.

## Mirrors

To serve stock bytes from a local mirror, keep the stock version and point
Bazel at the mirror with `--downloader_config` (see `tools/preset.bazelrc`
for the commented example): the recorded sha256 still verifies every byte,
so a mirror cannot smuggle in different artifacts. `engine_base_url` /
`source_url` exist for releases whose bytes genuinely live elsewhere, not
for mirroring stock releases.

## Adding a stock release

```sh
bazel run //tools/update_flutter_version -- 3.50.2
```

The tool reads the engine revision from the Flutter tag, downloads each
artifact, and prints the `FLUTTER_VERSIONS` entry plus the
`ARTIFACT_CHECKSUMS` table to paste into `flutter/private/versions.bzl`.
Existing entries are never touched: adding a release is append-only.
