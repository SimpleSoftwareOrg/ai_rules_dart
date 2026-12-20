# Desktop packaging and installers

Packaging, runtime dependencies, code signing, and installer formats for desktop Flutter apps built with `rules_flutter`.

## Windows

> **Validation status.** The commands and examples in this section were authored from `flutter/windows.bzl`, `flutter/private/flutter_windows_application.bzl`, and `rules_cc`'s MSVC toolchain definitions, and are **unrun on Windows — pending Windows verification** on a clean Windows VM (`Part of #545`). Several convenience features referenced below remain open upstream in this repo:
>
> - [`#452`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/452): compiling `windows/runner/Runner.rc` (app icon, version resource, manifest)
> - [`#543`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/543): adding `additional_contents` to `flutter_windows_app` and `flutter_linux_app`
> - [`#544`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/544): adding a target that exports the desktop bundle to the stock `build/` directory layout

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
   - **Today (until [`#543`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/543) lands)**: `flutter_windows_app` does not yet accept `additional_contents`. Copy the three DLLs into your writable staging directory before signing and running Inno Setup / MSIX—either from Visual Studio's redistributable folder (`C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Redist\MSVC\<version>\x64\Microsoft.VC143.CRT\`) or from `@msvc_runtime//:vc_redist` via the [`windows_support`](https://registry.bazel.build/modules/windows_support) BCR module (note `windows_support` requires accepting its Visual C++ license configuration variable).
   - **Planned (once [`#543`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/543) lands)**: `flutter_windows_app` will support `additional_contents` directly so Bazel places the DLLs into the output bundle:

     ```starlark
     # Requires #543 (not yet on main)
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
   Add `msix` as a dev dependency in `pubspec.yaml`, configure `msix_config:` to skip rebuilding and read a prebuilt Windows release bundle (such as `build_windows: false` reading from stock `build/windows/x64/runner/Release`), and stage your `dist\windows\` bundle at the path your `package:msix` version expects (once [`#544`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/544) adds the stock `build/` export target, `msix:create` can read directly from that exported directory). Remember to match the configured publisher (`CN=...`) with the signing certificate's subject if you sign with `signtool.exe`. `package:msix` is not in this repository, so verify the exact `msix_config:` keys (such as architecture, output path, and build flags) and expected bundle path against your pinned `package:msix` version.
2. **Bazel `msix_packaging` (`makemsix`)**:
   The [`msix_packaging`](https://registry.bazel.build/modules/msix_packaging) BCR module wraps Microsoft's `makemsix` tool in Bazel rules (not present in this repository), after which `signtool.exe` would sign the `.msix` outside Bazel. Whether it can build an unsigned `.msix` directly from `flutter_windows_app`'s `TreeArtifact` output directory inside a build action without wrapper adjustments is **unrun on Windows — pending Windows verification** (`Part of #545`).

<!-- Linux desktop packaging (#546) will add a `## Linux` section below. -->
