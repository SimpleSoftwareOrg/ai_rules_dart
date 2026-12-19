# Desktop packaging and installers

Packaging, runtime dependencies, code signing, and installer formats for desktop Flutter apps built with `rules_flutter`.

## Linux

> **Validation status.** The glibc/GTK baseline below was measured directly via `readelf -V` on `e2e/linux_example`'s `-c opt` bundle (`Flutter 3.47.9`, `llvm` `0.8.19`), and `dpkg-deb 1.23.7` / `xvfb-run` are present on the Linux test host. End-to-end `.deb` packaging, Debian container install + `Xvfb` launch, `desktop-file-validate`, and live `pkg_rpm` / `AppImage` / `snapcraft` / `flatpak-builder` builds have **not yet been executed** (`rpmbuild`, `desktop-file-validate`, `appimagetool`, `snapcraft`, and `flatpak-builder` are absent from this environment — tracked as `Part of #546` along with [`#544`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/544)).

### Tool ownership

- **`.deb`, `.rpm`, and `.tar`**: Owned by [`rules_pkg`](https://registry.bazel.build/modules/rules_pkg) (`pkg_files`, `pkg_tar`, `pkg_mklink`, `pkg_deb`, `pkg_rpm`). Add `bazel_dep(name = "rules_pkg", version = "1.2.0")` to your root `MODULE.bazel` (`rules_flutter` does not pull `rules_pkg` in for you).
- **`AppImage`**: Owned by [`rules_appimage`](https://registry.bazel.build/modules/rules_appimage) or a pinned `appimagetool`.
- **`snap` and `Flatpak`**: Owned by Canonical's `snapcraft` (`snapcraft.yaml`) and `flatpak-builder` manifests.

### Minimum glibc and GTK versions

- **Pinned GTK3 sysroot**: `flutter_linux_app` compiles C++ runner and plugin code against Chromium's pinned **Debian 11 (Bullseye)** GTK3 sysroot (`flutter/private/flutter_linux_sysroot_repo.bzl`), and optional built-in libraries come from pinned Bullseye `.deb` packages (`libsecret-1-0` `0.20.4-2`, `libayatana-appindicator3-1` `0.5.5-2+deb11u2` in `flutter/private/flutter_linux_deb_repo.bzl`).
- **Measured ELF `GLIBC_*` floor**: Inspecting `e2e/linux_example`'s `-c opt` bundle (`Flutter 3.47.9`, `llvm` `0.8.19` with glibc `2.28` headers) with `readelf -V` shows:
  - `libflutter_linux_gtk.so` requires at most **`GLIBC_2.18`** and **`libgtk-3.so.0`** (GTK 3).
  - The compiled `app` runner executable requires at most **`GLIBC_2.16`**. (If you build with your host system C++ toolchain instead of a pinned `llvm` toolchain, the runner binary inherits your host toolchain's `--sysroot` glibc symbol floor.)
- **Plugin runtime `Depends:`**: Built-in `pkg-config` system libraries are linked dynamically and not copied into `lib/`. Include runtime packages matching every plugin your app reaches (`libgtk-3-0`, `libglib2.0-0`, plus `libsecret-1-0` for `flutter_secure_storage_linux` per [`#486`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/486), `libpulse0`, `libepoxy0`, `libayatana-appindicator3-1` — see [Linux plugins and pkg-config libraries](../README.md#linux-plugins-and-pkg-config-libraries)).

### Executable bit warning (`pkg_files` mode `0644`)

> **Warning: `pkg_files` sets file mode `0644` by default.**
>
> Passing `flutter_linux_app` output directly into `pkg_files(...)` without `attributes = pkg_attributes(mode = "0755")` strips executable permissions from `my_app_linux`, so users see `Permission denied` when starting the installed app. Always set `attributes = pkg_attributes(mode = "0755")` (or preserve executable bits on the runner and shared libraries) in `pkg_files`.

### Full `.deb` recipe (`rules_pkg`)

Add `rules_pkg` in `MODULE.bazel`:

```starlark
# MODULE.bazel
bazel_dep(name = "rules_pkg", version = "1.2.0")
```

Create a desktop entry file whose filename matches your `gtk_app_id` (required for Wayland / desktop taskbar matching and deep links):

```ini
# packaging/com.example.myapp.desktop
[Desktop Entry]
Name=My App
Comment=Flutter desktop application
Exec=/usr/bin/my-app %u
Icon=com.example.myapp
Terminal=false
Type=Application
Categories=Utility;
StartupWMClass=com.example.myapp
MimeType=x-scheme-handler/myapp;
```

Assemble the `.tar` data archive and `.deb` package in `BUILD.bazel` (**unrun against a Debian container + `Xvfb` / `desktop-file-validate` on this host — pending CI verification**):

```starlark
# BUILD.bazel
load("@rules_flutter//flutter:linux.bzl", "flutter_linux_app")
load("@rules_pkg//pkg:deb.bzl", "pkg_deb")
load("@rules_pkg//pkg:mappings.bzl", "pkg_attributes", "pkg_files", "pkg_mklink", "strip_prefix")
load("@rules_pkg//pkg:tar.bzl", "pkg_tar")

flutter_linux_app(
    name = "my_app_linux",
    application = ":my_app",
    gtk_app_id = "com.example.myapp",
)

pkg_files(
    name = "app_bundle_files",
    srcs = [":my_app_linux"],
    # Required: pkg_files defaults to 0644, which makes the runner unexecutable.
    attributes = pkg_attributes(mode = "0755"),
    prefix = "/opt/my_app",
    strip_prefix = strip_prefix.from_pkg("my_app_linux/my_app_linux"),
)

pkg_mklink(
    name = "app_bin_symlink",
    link_name = "/usr/bin/my-app",
    target = "/opt/my_app/my_app_linux",
)

pkg_files(
    name = "desktop_entry",
    srcs = ["packaging/com.example.myapp.desktop"],
    attributes = pkg_attributes(mode = "0644"),
    prefix = "/usr/share/applications",
)

pkg_files(
    name = "hicolor_icon_256",
    srcs = ["packaging/icons/256x256/com.example.myapp.png"],
    attributes = pkg_attributes(mode = "0644"),
    prefix = "/usr/share/icons/hicolor/256x256/apps",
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
)

pkg_deb(
    name = "app_deb",
    architecture = "amd64",
    data = ":app_tar",
    depends = [
        "libgtk-3-0",
        "libglib2.0-0",
        # Add plugin runtime packages such as:
        # "libsecret-1-0",
    ],
    description = "My Flutter Linux application",
    homepage = "https://example.com",
    maintainer = "Release Team <release@example.com>",
    package = "my-app",
    version = "1.0.0",
)
```

Build and inspect the generated `.deb` with `dpkg-deb -c` (and validate desktop entries locally when `desktop-file-utils` is installed):

```sh
bazel build -c opt //:app_deb
dpkg-deb -c bazel-bin/app_deb.deb
desktop-file-validate packaging/com.example.myapp.desktop
```

### RPM (`pkg_rpm`)

`rules_pkg`'s `pkg_rpm` builds an `.rpm` from `pkg_files` / `pkg_tar` inputs, provided `rpmbuild` is installed on the host (**unrun — `rpmbuild` is not installed on this host**):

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

### AppImage (`rules_appimage` or `appimagetool`)

`flutter_linux_app` supports `bazel run` (launcher script added in [`#542`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/542)) and produces a bundle directory `bazel-bin/<pkg>/my_app_linux/my_app_linux/`. **Untested — `appimagetool` / `rules_appimage` has not yet been executed against `flutter_linux_app` on this host**:

- Option A (**`rules_appimage`**): [`rules_appimage`](https://registry.bazel.build/modules/rules_appimage) wraps an executable target with its runfiles (`binary = ":my_app_linux"`):

  ```starlark
  # MODULE.bazel: bazel_dep(name = "rules_appimage", version = "...")
  load("@rules_appimage//appimage:appimage.bzl", "appimage")

  appimage(
      name = "app_appimage",
      binary = ":my_app_linux",
  )
  ```

- Option B (**`appimagetool` over staged `AppDir`**): If you need custom `.desktop` / `AppRun` / icon layout inside the AppImage root (or if the `bazel run` launcher wrapper needs adjusting for standalone `AppDir` distribution), stage `bazel-bin/<pkg>/my_app_linux/my_app_linux/` alongside `AppRun`, `com.example.myapp.desktop`, and `com.example.myapp.png` into an `AppDir/`, then run `appimagetool AppDir/ MyApp-x86_64.AppImage`.

### Snap (`snapcraft.yaml`)

Build with `bazel build -c opt //:my_app_linux` and feed the bundle directory to Snapcraft's `dump` plugin (`#544` tracks an export target into `build/linux/...`; until `#544` lands, copy or point `source:` at the staged bundle directory — **unrun; `snapcraft` is not installed on this host**):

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
    source: bazel-bin/my_app_linux/my_app_linux
```

### Flatpak manifest

Copy the built bundle (`bazel build -c opt //:my_app_linux`), `.desktop` file, and icon using `flatpak-builder`'s `simple` buildsystem (**unrun; `flatpak-builder` is not installed on this host**):

```yaml
# com.example.myapp.yml
id: com.example.myapp
runtime: org.freedesktop.Platform
runtime-version: "24.08"
sdk: org.freedesktop.Sdk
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
      - mkdir -p /app/opt/my_app
      - cp -a my_app_linux/* /app/opt/my_app/
      - ln -s /app/opt/my_app/my_app_linux /app/bin/my_app_linux
      - install -Dm644 com.example.myapp.desktop /app/share/applications/com.example.myapp.desktop
      - install -Dm644 com.example.myapp.png /app/share/icons/hicolor/256x256/apps/com.example.myapp.png
    sources:
      - type: dir
        path: bazel-bin/my_app_linux/my_app_linux
        dest: my_app_linux
      - type: file
        path: packaging/com.example.myapp.desktop
      - type: file
        path: packaging/icons/256x256/com.example.myapp.png
```
