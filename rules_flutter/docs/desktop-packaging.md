# Desktop packaging and installers

Packaging, runtime dependencies, code signing, and installer formats for desktop Flutter apps built with `rules_flutter`.

## Exporting and packaging desktop apps (`flutter_desktop_export`)

Standard desktop packaging tools (MSIX, Inno Setup, snapcraft, Flatpak, Notarize/DMG scripts) expect the built Flutter app at Flutter's stock `build/` directory with normal writable permissions. Bazel writes read-only bundles under `bazel-bin/<package>/<name>/<app_name>/` (or a `.zip` archive on macOS).

Use `flutter_desktop_export` to copy the built bundle into the stock workspace path cleanly:

- Written as an executable Dart tool (`bazel run`, no bash required on Windows),
- Makes copied files writable and preserves executable bits and symlinks,
- Unpacks a macOS `.app` archive in the same way on every system, with its symlinks and executable bits, so its code signature stays valid. Extended attributes and files beside the app, such as the `Symbols` folder of `macos_application`, are left out, and a line says so. Finder data, tags, resource forks and the quarantine flag are not kept. An archive that keeps the signature of a file in extended attributes is refused, since the signature would be lost,
- Refuses an archive with a link that leads out of the app, a name that appears twice, unsafe characters in a name, or not exactly one app,
- Reads every file of a macOS archive back after unpacking and fails unless its size and checksum are the ones the archive lists; the app that was exported before stays until then,
- Records written paths under `.dart_tool/rules_flutter_desktop_export/` so a subsequent export removes only stale files it previously exported and never deletes user-added files in the destination folder,
- Refuses any destination outside the workspace unless `-- --dest <dir>` is passed explicitly on the command line.

> **Validation status**
>
> - Export behavior (stock path resolution, writable permissions, executable bit and symlink preservation, stale file pruning, user-file preservation, `--dry-run`, workspace escape refusal, and macOS `.zip` extraction) is unit-tested in `//flutter/private/tools:desktop_export_test` and Starlark analysis-tested across Linux, Windows, and `flutter_macos_app` in `//flutter/tests:desktop_export_test`.
> - `bazel run` of an export target runs in CI on Linux and Windows (`e2e/linux_example`, `e2e/windows_example`). On macOS it was run by hand; no CI job repeats that. Up to 1.13.0 the command failed on every system with "Could not find runfiles directory or manifest".
> - The packagers that read the export (`dart run msix:create --build-windows false`, Inno Setup) await a run on Windows (`#544`).

### Usage

```starlark
# BUILD.bazel, beside pubspec.yaml
load("@rules_flutter//flutter:defs.bzl", "flutter_application", "flutter_desktop_export")
load("@rules_flutter//flutter:linux.bzl", "flutter_linux_app")
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_app")
load("@rules_flutter//flutter:windows.bzl", "flutter_windows_app")

flutter_application(name = "my_app", main = "lib/main.dart", tags = ["manual"])

flutter_linux_app(name = "my_app_linux", application = ":my_app", tags = ["manual"])
flutter_windows_app(name = "my_app_windows", application = ":my_app", tags = ["manual"])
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

On Windows, `--dest` (and `--out` of `flutter_dist`) can be a folder of a drive (`D:\releases`), of a network share (`\\server\share\releases`), or a path from the root (`\releases`), which is on the drive where you type the command. The top of a drive or share, and `D:releases` without a separator after the colon, are refused.

#### Default stock destinations

Paths are relative to the package containing the `flutter_desktop_export` target (`BUILD_WORKSPACE_DIRECTORY` when the target sits in the root package):

| Platform | Default path | Example (`release`, `x64` / `arm64`) |
| --- | --- | --- |
| **Linux** | `build/linux/<cpu>/<mode>[-<flavor>]/bundle` | `build/linux/x64/release/bundle` |
| **Windows** | `build/windows/<cpu>/runner/<Mode>[-<Flavor>]` | `build/windows/x64/runner/Release` |
| **macOS** | `build/macos/Build/Products/<Mode>[-<Flavor>]/<App>.app` | `build/macos/Build/Products/Release/my_app_macos.app` |

### Packaging recipes after export

All recipes in this section read directly from the exported `build/` tree. The Linux `.deb` recipe below packages the Bazel `flutter_linux_app` target directly and is built and tested in `e2e/linux_example`; the other packager commands here were **not run** on this page (see `#545` and `#546` for detailed Windows and Linux packaging guides).

#### Windows: MSIX (`package:msix`) — not run on Windows

```sh
bazel run -c opt //:export_windows
dart run msix:create --build-windows false
```

#### Windows: Inno Setup — not run on Windows

After `bazel run -c opt //:export_windows`, point your `.iss` `[Files]` section at `build\windows\x64\runner\Release\*` (`Flags: ignoreversion recursesubdirs createallsubdirs`).

#### Linux: Snapcraft (`snapcraft.yaml`) — not run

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

#### Linux: Flatpak (`flatpak-builder`) — not run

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

---

## Windows

> **Validation status.** The commands and examples in this section were authored from `flutter/windows.bzl`, `flutter/private/flutter_windows_application.bzl`, and `rules_cc`'s MSVC toolchain definitions, and are **unrun on Windows — pending Windows verification** on a clean Windows VM (`Part of #545`). Several convenience features referenced below remain open upstream in this repo:
>
> - [`#452`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/452): compiling `windows/runner/Runner.rc` (app icon, version resource, manifest)
> - [`#544`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/544): live Windows and macOS verification of `flutter_desktop_export` (added above)

### Output layout

`bazel build -c opt //:my_app_windows` writes the Windows release bundle to `bazel-bin/<package>/<name>/<app_name>/`:

```text
my_app_windows/
  my_app_windows.exe     # Win32 runner executable
  flutter_windows.dll    # Flutter engine
  *.dll                  # Native plugin / FFI DLLs (if bundled)
  data/
    app.so               # AOT-compiled Dart code (release / profile)
    flutter_assets/      # Fonts, images, shaders, AssetManifest.bin
    icudtl.dat           # ICU data
```

### Visual C++ runtime (`msvcp140.dll`, `vcruntime140.dll`, `vcruntime140_1.dll`)

`rules_cc` dynamically links the MSVC C++ runtime by default, and `flutter_windows_app` (or `flutter_windows_bundle`) does not bundle the Visual C++ Redistributable DLLs automatically. On a clean Windows installation without the Visual C++ Redistributable installed, launching the `.exe` can fail with missing-DLL errors (`VCRUNTIME140.dll` / `MSVCP140.dll` / `VCRUNTIME140_1.dll`).

There are two ways to handle this (both **unrun on Windows — pending Windows verification** with `flutter_windows_app`):

1. **Copy the three runtime DLLs alongside the `.exe` (recommended for plugin compatibility)**:
   Ship `msvcp140.dll`, `vcruntime140.dll`, and `vcruntime140_1.dll` in the same directory as `my_app_windows.exe` (or run Microsoft's `vc_redist.x64.exe` during installation).
   - Either copy the three DLLs into your writable staging directory before signing and running Inno Setup / MSIX (for example from Visual Studio's redistributable folder `C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Redist\MSVC\<version>\x64\Microsoft.VC143.CRT\`), or pass them through `additional_contents` on `flutter_windows_app` (also available on `flutter_linux_app`). Each entry maps a target label of extra files, executables, or directory outputs to a bundle-relative destination directory (`""` for the bundle root; runfiles of an executable are not copied, and Linux also preserves executable bits). For example, with `@msvc_runtime//:vc_redist` from the [`windows_support`](https://registry.bazel.build/modules/windows_support) BCR module (note `windows_support` requires accepting its Visual C++ license configuration variable):

     ```starlark
     flutter_windows_app(
         name = "my_app_windows",
         additional_contents = {"@msvc_runtime//:vc_redist": ""},
         application = ":my_app",
     )
     ```

2. **Static CRT linking (`--features=static_link_msvcrt`)**:
   ```sh
   bazel build -c opt --features=static_link_msvcrt //:my_app_windows
   ```
   This instructs `rules_cc`'s MSVC toolchain to link the C++ runtime statically (`/MT`) into compiled runner and plugin C++ targets.
   - **Caveats (untested on Windows)**: Prebuilt third-party DLLs (`flutter_windows.dll`, prebuilt FFI or plugin `.dll`s) still link their own CRT; mixing static `/MT` in your runner with dynamic `/MD` DLLs is unsupported if C++ objects, `FILE*`, or heap allocations cross DLL boundaries. Test thoroughly with every native plugin on a clean Windows VM, or prefer copying the three CRT DLLs above.

### Icon, version, and manifest (`Runner.rc`)

In a stock Flutter Windows project, the application icon (`.ico`) and `VERSIONINFO` (`CompanyName`, `ProductName`, `FileVersion`, `ProductVersion`) live in `windows/runner/Runner.rc`, while the Win32 application manifest (`PerMonitorV2` DPI awareness and Windows 10/11 compatibility) lives in the separate `windows/runner/runner.exe.manifest`. Currently, `flutter_windows_app` only globs `windows/runner/*.cc`, `*.cpp`, and `*.h` and does **not** compile `Runner.rc` or embed `runner.exe.manifest` (tracked in [`#452`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/452)), so:

- The `.exe` has no embedded Windows icon, version resource, or application manifest yet.
- Plugins such as `path_provider_windows` fall back to `%APPDATA%\<app_name>` instead of `%APPDATA%\<CompanyName>\<ProductName>`.

### Code signing (`signtool`)

Run Authenticode signing (`signtool.exe`) **outside** Bazel build actions (for example via a `bazel run` release script or a CI shell step). Keep signing certificates (`.pfx`, hardware token, or Azure Trusted Signing credentials) and passwords in CI secrets or your signing environment—never hardcode credentials or pass passwords in `BUILD.bazel`, `.bazelrc`, or Bazel build flags.

Follow this signing order:

1. **Build in release mode (`-c opt`)**, copy `bazel-bin/<pkg>/<name>/<app_name>/` into a writable staging directory (for example `dist\windows\`), clear read-only attributes preserved from `bazel-bin/` with `attrib -R /S dist\windows\*` (so `signtool.exe` does not fail with `Access is denied`), and add `msvcp140.dll`, `vcruntime140.dll`, and `vcruntime140_1.dll` there if bundling dynamically.
2. **Sign the `.exe` and all first-/third-party plugin `.dll` files first**:
   ```powershell
   # Run from a signing shell / `bazel run` helper with Windows SDK `signtool` on PATH
   # Unrun on Windows — pending Windows verification
   $ErrorActionPreference = "Stop"
   $stage = "dist\windows"
   $ts = "http://timestamp.digicert.com"

   $targets = @("$stage\my_app_windows.exe") + (Get-ChildItem "$stage\*.dll" | ForEach-Object { $_.FullName })
   & signtool.exe sign /fd SHA256 /tr $ts /td SHA256 `
     /f $env:WINDOWS_SIGN_PFX /p $env:WINDOWS_SIGN_PFX_PASSWORD `
     $targets
   if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
   ```
3. **Package the installer** (Inno Setup `.exe` or MSIX `.msix`) from the signed staging directory.
4. **Sign the installer itself** with `signtool.exe sign /fd SHA256 /tr $ts /td SHA256 ... dist\MyAppSetup.exe`.

### Inno Setup installer

Example `setup.iss` packaging the signed `dist\windows\` staging directory (**unrun on Windows — pending Windows verification**):

```iss
; setup.iss — compile with: iscc setup.iss
[Setup]
AppName=My App
AppVersion=1.0.0
DefaultDirName={autopf}\My App
DefaultGroupName=My App
UninstallDisplayIcon={app}\my_app_windows.exe
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
Compression=lzma2
SolidCompression=yes
OutputDir=dist
OutputBaseFilename=MyAppSetup

[Files]
Source: "dist\windows\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\My App"; Filename: "{app}\my_app_windows.exe"
Name: "{autodesktop}\My App"; Filename: "{app}\my_app_windows.exe"

[Run]
Filename: "{app}\my_app_windows.exe"; Description: "{cm:LaunchProgram,My App}"; Flags: nowait postinstall skipifsilent
```

Compile and sign the generated `dist\MyAppSetup.exe`:

```powershell
iscc.exe setup.iss
signtool.exe sign /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 `
  /f $env:WINDOWS_SIGN_PFX /p $env:WINDOWS_SIGN_PFX_PASSWORD `
  dist\MyAppSetup.exe
```

### MSIX packaging

Two paths exist for building an `.msix` package (**both unrun on Windows — pending Windows verification**):

1. **`package:msix` against a staged release directory**:
   Add `msix` as a dev dependency in `pubspec.yaml`, configure `msix_config:` to skip rebuilding and read a prebuilt Windows release bundle (such as `build_windows: false` reading from stock `build/windows/x64/runner/Release`), and stage your `dist\windows\` bundle at the path your `package:msix` version expects (run `bazel run -c opt //:export_windows` using `flutter_desktop_export` above to populate that directory). Remember to match the configured publisher (`CN=...`) with the signing certificate's subject if you sign with `signtool.exe`. `package:msix` is not in this repository, so verify the exact `msix_config:` keys (such as architecture, output path, and build flags) and expected bundle path against your pinned `package:msix` version.
2. **Bazel `msix_packaging` (`makemsix`)**:
   The [`msix_packaging`](https://registry.bazel.build/modules/msix_packaging) BCR module wraps Microsoft's `makemsix` tool in Bazel rules (not present in this repository), after which `signtool.exe` would sign the `.msix` outside Bazel. Whether it can build an unsigned `.msix` directly from `flutter_windows_app`'s `TreeArtifact` output directory inside a build action without wrapper adjustments is **unrun on Windows — pending Windows verification** (`Part of #545`).

## Linux

> **Validation status.** The `.deb` recipe below is built by `//:app_deb` and parsed by `//:verify_linux_deb_test` in `e2e/linux_example` with `rules_pkg` 1.4.0 (the test reads the `ar`/tar archives in Dart, without host `ar` or `dpkg-deb`). Installing that `.deb` in a Debian container and starting the app under `Xvfb`, `desktop-file-validate`, and live `appimagetool` / `snapcraft` / `flatpak-builder` builds have **not yet been executed** (`desktop-file-validate`, `appimagetool`, `snapcraft`, and `flatpak-builder` are absent from this environment — tracked as `Part of #546` along with [`#544`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/544)). An RPM and an AppImage were built once by the recipes below, but not installed or started.

### Tool ownership

- **`.deb`, `.rpm`, and `.tar`**: Owned by [`rules_pkg`](https://registry.bazel.build/modules/rules_pkg) (`pkg_files`, `pkg_tar`, `pkg_mklink`, `pkg_deb`, `pkg_rpm`). Add `bazel_dep(name = "rules_pkg", version = "1.4.0")` to your root `MODULE.bazel` (`rules_flutter` does not pull `rules_pkg` in for you).
- **`AppImage`**: Owned by [`rules_appimage`](https://registry.bazel.build/modules/rules_appimage) (or a pinned `appimagetool` in a `genrule` when it cannot pack the bundle).
- **`snap` and `Flatpak`**: Owned by Canonical's `snapcraft` (`snapcraft.yaml`) and `flatpak-builder` manifests.

### Minimum glibc and GTK versions

- **Pinned GTK3 sysroot**: `flutter_linux_app` compiles C++ runner and plugin code against Chromium's pinned **Debian 11 (Bullseye)** GTK3 headers and libraries (`flutter/private/flutter_linux_sysroot_repo.bzl`; checksums in `flutter/private/versions.bzl` under `LINUX_SYSROOT_CHECKSUMS`; your C++ toolchain owns libc/libm), and optional built-in libraries come from pinned Bullseye `.deb` packages (`libsecret-1-0` `0.20.4-2`, `libayatana-appindicator3-1` `0.5.5-2+deb11u2` in `flutter/private/flutter_linux_deb_repo.bzl`).
- **Oldest runtime baseline: glibc 2.31 and GTK 3.24.** The pinned sysroot's package metadata inside the extracted Debian 11 (Bullseye) sysroot reports `debian/libc6/DEBIAN/control` `libc6` `2.31-13+deb11u5` and `debian/libgtk-3-0/DEBIAN/control` `libgtk-3-0` `3.24.24-4+deb11u4` (downloaded by `flutter/private/flutter_linux_sysroot_repo.bzl`, checksummed in `flutter/private/versions.bzl`). Target Debian 11 (Bullseye) or newer with GTK 3.24 or newer. The binaries' measured ELF symbol floors are lower (`readelf -V` on `e2e/linux_example`'s `-c opt` bundle: `libflutter_linux_gtk.so` requires at most `GLIBC_2.18`, the runner `GLIBC_2.16`; building the runner with the host C++ toolchain instead of pinned `llvm` inherits the host `--sysroot` glibc floor).
- **Plugin runtime `Depends:`**: Built-in `pkg-config` system libraries are linked dynamically and not copied into `lib/`. Include runtime packages matching every plugin your app reaches (`libgtk-3-0`, `libglib2.0-0`, plus `libsecret-1-0` for `flutter_secure_storage_linux` per [`#486`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/486), `libpulse0`, `libepoxy0`, `libayatana-appindicator3-1` — see [Linux plugins and pkg-config libraries](../README.md#linux-plugins-and-pkg-config-libraries)).

### Executable bit warning (`pkg_files` mode `0644`)

> **Warning: `pkg_files` sets file mode `0644` by default.**
>
> Passing `flutter_linux_app` output directly into `pkg_files(...)` without `attributes = pkg_attributes(mode = "0755")` strips executable permissions from the runner binary, so users see `Permission denied` when starting the installed app. Always set `attributes = pkg_attributes(mode = "0755")` in `pkg_files` (or preserve executable bits on the runner and shared libraries before packaging); `pkg_tar`'s `preserve_mode` does not override the mode `pkg_files` sets on a bundle directory.

### Full `.deb` recipe (`rules_pkg`)

Add `rules_pkg` in `MODULE.bazel`:

<!-- file: snippets/desktop-packaging/rules_pkg_module.bzl -->
```starlark
"""Declares the rules_pkg module dependency used by the `.deb` packaging recipe."""

bazel_dep(name = "rules_pkg", version = "1.4.0")
```

Create a desktop entry file whose filename matches your `gtk_app_id` (required for Wayland / desktop taskbar matching and deep links; `e2e/linux_example` uses `com.example.linuxexample`):

<!-- file: snippets/desktop-packaging/com.example.linuxexample.desktop -->
```ini
[Desktop Entry]
Name=Linux Example
Comment=Flutter desktop application
Exec=/usr/bin/linux-example %u
Icon=com.example.linuxexample
Terminal=false
Type=Application
Categories=Utility;
StartupWMClass=com.example.linuxexample
MimeType=x-scheme-handler/linuxexample;
```

Load the `rules_pkg` rules in `BUILD.bazel`:

<!-- file: snippets/desktop-packaging/linux_deb_loads.bzl -->
```starlark
"""Loads the rules_pkg rules used by the `.deb` packaging recipe."""

load("@rules_pkg//pkg:deb.bzl", "pkg_deb")  # @unused
load("@rules_pkg//pkg:mappings.bzl", "pkg_attributes", "pkg_files", "pkg_mklink", "strip_prefix")  # @unused
load("@rules_pkg//pkg:tar.bzl", "pkg_tar")  # @unused
```

Assemble the `.tar` data archive and `.deb` package. The target block below is the exact recipe in `e2e/linux_example/BUILD.bazel` (replace `linux-example`, `app`, and `com.example.linuxexample` with your app's names and id; `strip_prefix.from_pkg("app/app")` matches the `<target>/<app_name>` bundle directory):

<!-- file: snippets/desktop-packaging/linux_deb.BUILD.bazel -->
```starlark
pkg_files(
    name = "app_bundle_files",
    srcs = [":app"],
    attributes = pkg_attributes(mode = "0755"),
    prefix = "/opt/linux-example",
    strip_prefix = strip_prefix.from_pkg("app/app"),
    # Not of a debug app, which a build without `-c` makes. What packages these
    # files (`:app_tar`, `:app_deb`) follows.
    target_compatible_with = ["@platforms//os:linux"] + select({
        "@rules_flutter//flutter:debug": ["@platforms//:incompatible"],
        "//conditions:default": [],
    }),
)

pkg_mklink(
    name = "app_bin_symlink",
    link_name = "/usr/bin/linux-example",
    target = "/opt/linux-example/app",
    target_compatible_with = ["@platforms//os:linux"],
)

pkg_files(
    name = "desktop_entry",
    srcs = ["packaging/com.example.linuxexample.desktop"],
    attributes = pkg_attributes(mode = "0644"),
    prefix = "/usr/share/applications",
    target_compatible_with = ["@platforms//os:linux"],
)

pkg_files(
    name = "hicolor_icon_256",
    srcs = ["packaging/icons/256x256/com.example.linuxexample.png"],
    attributes = pkg_attributes(mode = "0644"),
    prefix = "/usr/share/icons/hicolor/256x256/apps",
    target_compatible_with = ["@platforms//os:linux"],
)

pkg_tar(
    name = "app_tar",
    srcs = [
        ":app_bin_symlink",
        ":app_bundle_files",
        ":desktop_entry",
        ":hicolor_icon_256",
    ],
    extension = "tar.gz",
    target_compatible_with = ["@platforms//os:linux"],
)

pkg_deb(
    name = "app_deb",
    architecture = "amd64",
    data = ":app_tar",
    depends = [
        "libgtk-3-0",
        "libglib2.0-0",
    ],
    description = "Linux Example Flutter application",
    homepage = "https://example.com",
    maintainer = "Release Team <release@example.com>",
    package = "linux-example",
    target_compatible_with = ["@platforms//os:linux"],
    version = "1.0.0",
)
```

Build and inspect the generated `.deb` with `dpkg-deb -c` (and validate desktop entries locally when `desktop-file-utils` is installed):

```sh
bazel build -c opt //:app_deb
dpkg-deb -c bazel-bin/linux-example_1.0.0_amd64.deb
desktop-file-validate packaging/com.example.linuxexample.desktop
```

### RPM (`pkg_rpm`)

`rules_pkg`'s `pkg_rpm` builds an `.rpm` from `pkg_files` / `pkg_mklink` mapping inputs. It needs `rpmbuild` on the host (on Debian and Ubuntu, `apt-get install rpm`) and these lines in `MODULE.bazel`; without them the build stops with "No matching toolchains found". The recipe was built this way with the files of `e2e/linux_example`; the package was not installed.

```starlark
rpmbuild = use_extension("@rules_pkg//toolchains/rpm:rpmbuild_configure.bzl", "find_system_rpmbuild_bzlmod")
use_repo(rpmbuild, "rules_pkg_rpmbuild")

register_toolchains("@rules_pkg_rpmbuild//:all")
```

In `BUILD.bazel`:

```starlark
load("@rules_pkg//pkg:rpm.bzl", "pkg_rpm")

pkg_rpm(
    name = "app_rpm",
    srcs = [
        ":app_bin_symlink",
        ":app_bundle_files",
        ":desktop_entry",
        ":hicolor_icon_256",
    ],
    architecture = "x86_64",
    description = "My Flutter Linux application",
    license = "MIT",
    package_name = "my-app",
    release = "1",
    requires = [
        "gtk3",
        "glib2",
        # Add plugin runtime packages as needed, e.g. "libsecret".
    ],
    summary = "My Flutter Linux application",
    version = "1.0.0",
)
```

Build it with `-c opt`. Like the `.deb`, it refuses a debug app, because `:app_bundle_files` does:

```sh
bazel build -c opt //:app_rpm
```

### AppImage (`rules_appimage` or `appimagetool`)

`flutter_linux_app` supports `bazel run` (launcher script added in [`#542`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/542)) and produces a bundle directory `bazel-bin/<pkg>/my_app_linux/my_app_linux/`. Option A was built with `rules_appimage` 1.23.0 from the app of `e2e/linux_example`, and the AppImage holds the whole bundle; **it was not started**. Option B is **unrun**:

- Option A (**`rules_appimage`**): [`rules_appimage`](https://registry.bazel.build/modules/rules_appimage) wraps an executable target with its runfiles (`binary = ":my_app_linux"`):

  ```starlark
  # MODULE.bazel: bazel_dep(name = "rules_appimage", version = "<pinned version>")
  load("@rules_appimage//appimage:appimage.bzl", "appimage")

  appimage(
      name = "app_appimage",
      binary = ":my_app_linux",
      # Not of a debug app, which a build without `-c` makes.
      target_compatible_with = ["@platforms//os:linux"] + select({
          "@rules_flutter//flutter:debug": ["@platforms//:incompatible"],
          "//conditions:default": [],
      }),
  )
  ```

  ```sh
  bazel build -c opt //:app_appimage
  ```

- Option B (**pinned `appimagetool` over a staged `AppDir`**): If `rules_appimage` does not pack the bundle directory, pin an `appimagetool` release (version and SHA-256) in a repository rule / `http_file` and call it from a `genrule` over an `AppDir/` staged from the bundle (`bazel run -c opt //:export_linux` writes the writable copy to `build/linux/<cpu>/<mode>/bundle/`). The `AppDir/` needs `AppRun`, the `.desktop` file, and the icon beside the bundle files, then run `appimagetool AppDir/ MyApp-x86_64.AppImage`.

### Snap (`snapcraft.yaml`)

Run `bazel run -c opt //:export_linux` (above) and point Snapcraft's `dump` plugin at the exported bundle directory (`build/linux/x64/release/bundle` on x64/release — **unrun; `snapcraft` is not installed on this host**):

```yaml
# snap/snapcraft.yaml
name: my-app
base: core22
version: "1.0.0"
summary: My Flutter Linux application
description: Flutter desktop app built with rules_flutter.
grade: stable
confinement: strict

apps:
  my-app:
    command: my_app_linux
    extensions: [gnome]
    plugs:
      - network

parts:
  my-app:
    plugin: dump
    source: build/linux/x64/release/bundle
```

### Flatpak manifest

Run `bazel run -c opt //:export_linux` (above), then copy the exported bundle (`build/linux/x64/release/bundle`), the `.desktop` file (rewriting `Exec=` from `/usr/bin/my-app` to `my_app_linux` for the Flatpak sandbox), and the icon using `flatpak-builder`'s `simple` buildsystem on `org.gnome.Platform` (which supplies GTK 3 / `libgtk-3.so.0`; `org.freedesktop.Platform` does not) (**unrun; `flatpak-builder` is not installed on this host**):

```yaml
# com.example.myapp.yml
id: com.example.myapp
runtime: org.gnome.Platform
runtime-version: "<version>"
sdk: org.gnome.Sdk
command: my_app_linux
finish-args:
  - --share=ipc
  - --socket=fallback-x11
  - --socket=wayland
  - --device=dri
  - --share=network
modules:
  - name: my-app
    buildsystem: simple
    build-commands:
      - mkdir -p /app/opt/my_app /app/bin
      - cp -a my_app_linux/* /app/opt/my_app/
      - ln -s /app/opt/my_app/my_app_linux /app/bin/my_app_linux
      - install -Dm644 com.example.myapp.desktop /app/share/applications/com.example.myapp.desktop
      - sed -i 's|^Exec=.*|Exec=my_app_linux %u|' /app/share/applications/com.example.myapp.desktop
      - install -Dm644 com.example.myapp.png /app/share/icons/hicolor/256x256/apps/com.example.myapp.png
    sources:
      - type: dir
        path: build/linux/x64/release/bundle
        dest: my_app_linux
      - type: file
        path: packaging/com.example.myapp.desktop
      - type: file
        path: packaging/icons/256x256/com.example.myapp.png
```
