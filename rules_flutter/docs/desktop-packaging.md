# Exporting and packaging desktop apps (`flutter_desktop_export`)

Standard desktop packaging tools (MSIX, Inno Setup, snapcraft, Flatpak, Notarize/DMG scripts) expect the built Flutter app at Flutter's stock `build/` directory with normal writable permissions. Bazel writes read-only bundles under `bazel-bin/<package>/<name>/<app_name>/` (or a `.zip` archive on macOS).

Use `flutter_desktop_export` to copy the built bundle into the stock workspace path cleanly:

- Written as an executable Dart tool (`bazel run`, no bash required on Windows),
- Makes copied files writable and preserves executable bits and symlinks,
- Unpacks macOS `.app` archives with `ditto` on macOS so symlinks and code signatures stay intact,
- Records written paths under `.dart_tool/rules_flutter_desktop_export/` so a subsequent export removes only stale files it previously exported and never deletes user-added files in the destination folder,
- Refuses any destination outside the workspace unless `-- --dest <dir>` is passed explicitly on the command line.

> **Validation status**
>
> - Export behavior (stock path resolution, writable permissions, executable bit and symlink preservation, stale file pruning, user-file preservation, `--dry-run`, workspace escape refusal, and macOS `.zip` extraction fallback) is unit-tested in `//flutter/private/tools:desktop_export_test` and Starlark analysis-tested across Linux, Windows, and `flutter_macos_app` in `//flutter/tests:desktop_export_test`.
> - Live `bazel run` exports on native Windows (`dart run msix:create --build-windows false` / Inno Setup) and native macOS (`ditto` + `codesign --verify --deep --strict`) await Windows and macOS CI runs (`#544`).

## Usage

```starlark
# BUILD.bazel, beside pubspec.yaml
load("@rules_flutter//flutter:defs.bzl", "flutter_application", "flutter_desktop_export")
load("@rules_flutter//flutter:linux.bzl", "flutter_linux_app")
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_app")
load("@rules_flutter//flutter:windows.bzl", "flutter_windows_app")

flutter_application(name = "my_app", main = "lib/main.dart")

flutter_linux_app(name = "my_app_linux", application = ":my_app")
flutter_windows_app(name = "my_app_windows", application = ":my_app")
flutter_macos_app(name = "my_app_macos", application = ":my_app", bundle_id = "com.example.myapp")

flutter_desktop_export(name = "export_linux", app = ":my_app_linux")
flutter_desktop_export(name = "export_windows", app = ":my_app_windows")
flutter_desktop_export(name = "export_macos", app = ":my_app_macos")
```

Run on the target OS with `-c opt` for a release export (or `-c dbg` for debug, `-c opt --@rules_flutter//flutter:profile` for profile) and check the printed destination path:

```sh
bazel run -c opt //:export_linux
bazel run -c opt //:export_windows
bazel run -c opt //:export_macos
```

Useful CLI flags:

- `--dry-run` — print source and destination without writing or deleting files.
- `--dest <dir>` — override destination (allows exporting outside the workspace; relative paths still cannot target `/` or the workspace root itself).

### Default stock destinations

Paths are relative to the package containing the `flutter_desktop_export` target (`BUILD_WORKSPACE_DIRECTORY` when the target sits in the root package):

| Platform | Default path | Example (`release`, `x64` / `arm64`) |
| --- | --- | --- |
| **Linux** | `build/linux/<cpu>/<mode>[-<flavor>]/bundle` | `build/linux/x64/release/bundle` |
| **Windows** | `build/windows/<cpu>/runner/<Mode>[-<Flavor>]` | `build/windows/x64/runner/Release` |
| **macOS** | `build/macos/Build/Products/<Mode>[-<Flavor>]/<App>.app` | `build/macos/Build/Products/Release/my_app_macos.app` |

---

## Packaging recipes after export

All recipes below read directly from the exported `build/` tree. The packager commands themselves were **not run** in this documentation page (see `#545` and `#546` for detailed Windows and Linux packaging guides).

### Windows: MSIX (`package:msix`) — not run on Windows

```sh
bazel run -c opt //:export_windows
dart run msix:create --build-windows false
```

### Windows: Inno Setup — not run on Windows

After `bazel run -c opt //:export_windows`, point your `.iss` `[Files]` section at `build\windows\x64\runner\Release\*` (`Flags: ignoreversion recursesubdirs createallsubdirs`).

### Linux: Snapcraft (`snapcraft.yaml`) — not run

```yaml
# snap/snapcraft.yaml excerpt (run `bazel run -c opt //:export_linux` first)
parts:
  my-app:
    plugin: dump
    source: build/linux/x64/release/bundle
    stage-packages:
      - libgtk-3-0
      - libepoxy0
```

### Linux: Flatpak (`flatpak-builder`) — not run

After `bazel run -c opt //:export_linux`, copy `build/linux/x64/release/bundle/` into `/app/bin/` inside your Flatpak `build-commands`:

```yaml
modules:
  - name: my-app
    buildsystem: simple
    build-commands:
      - cp -r build/linux/x64/release/bundle/. /app/bin/
    sources:
      - type: dir
        path: .
```
