# iOS simulator container proof

This folder proves, on an Apple-silicon Mac, that a debug Flutter app can be
built inside a Linux arm64 container with xtool 2 beta's tools and then started
in the Mac's iOS simulator. It is a proof kit, not a release backend: there is
no device build, no release mode and no certificate signing.

No Apple software is in the image. The Mac's Xcode is mounted read-only at
`/opt/Xcode.app` when a step runs.

## Before starting

Run everything from `rules_flutter/dev/ios_container` on the Mac:

1. Check the Mac and the prerequisites. It installs nothing and prints one
   command for each missing item:

   ```sh
   ./doctor.sh
   ```

   If Colima is installed but stopped, this starts it with 4 CPUs, 6 GiB of
   memory, a 40 GiB disk, and explicit mounts for the Xcode.app folder
   (read-only) and the repository (writable), leaving a 16 GiB Mac usable:

   ```sh
   ./doctor.sh --start-colima
   ```

   `doctor.sh` also starts a tiny container to prove the running engine sees
   Xcode's simulator platform below the mounted Xcode and the repository
   folder. See "Mounts" below.

2. Build the image for Apple silicon (the container is Linux arm64). All
   downloads in the Dockerfile are pinned by version and sha256:

   ```sh
   docker buildx build --platform linux/arm64 --load \
     -t rules-flutter-ios-container:local .
   ```

   If your engine does not have `buildx`, use
   `DOCKER_BUILDKIT=1 docker build --platform linux/arm64 -t rules-flutter-ios-container:local .`.

3. Run the steps in order. Each step prints one result line (`ok sN: ...` or
   `FAIL sN: <first error>`), exits non-zero on failure, and keeps all its
   output in `out/sN/` (`out/sN/sN.log` is the full log).

   ```sh
   ./box.sh bash s1.sh   # container: Xcode's iPhoneSimulator SDK is visible
   ./box.sh bash s2.sh   # container: C compiles and links for arm64 simulator
   ./box.sh bash s3.sh   # container: Swift + Foundation
   ./box.sh bash s4.sh   # container: Swift + UIKit
   ./box.sh bash s5.sh   # container: storyboard-less UIKit app + ad hoc signature
   ./s6.sh               # Mac: simctl installs, launches, screenshot shows red
   ./box.sh bash s7.sh   # container: Flutter framework + Bazel kernel/assets
   ./s8.sh               # Mac: simctl launches, Flutter first frame is reported
   ./box.sh bash s9.sh   # container: rules_flutter and rules_apple build an app without plugins
   ./s10.sh              # Mac: that app draws its first frame
   ./box.sh bash s11.sh  # container: the same with eight plugins and their CocoaPods
   ./s12.sh              # Mac: that app draws its first frame
   ```

   `s1`-`s5`, `s7`, `s9` and `s11` refuse to run outside `box.sh`; `s6`, `s8`, `s10` and `s12` refuse to
   run on anything but macOS. `box.sh` refuses a non-Mac host and the container
   guard refuses anything whose `/proc/cpuinfo` has no `CPU implementer : 0x61`
   line (Apple's implementer code).

4. Fill in `RESULTS.md` and send it with the `out/` folder. Use instructions or
   CPU counts, not seconds, if you compare two runs.

## Mounts

The Mac's container engine must expose both the installed `Xcode.app` folder
(read-only) and the repository folder (writable) to the Linux container.
Docker Desktop shares `/Users`, `/Volumes`, `/private` and `/tmp`, but not
`/Applications`, so an Xcode installed in `/Applications` looks empty in the
container unless its folder is added; Colima mounts only the home folder unless
explicit mounts are given. `doctor.sh` runs a tiny container to check both
mounts and prints the cure for the running engine.

Mounts: the Mac engine must share/mount the Xcode.app folder read-only and the repository writable (Docker Desktop shares /Users, /Volumes, /private, /tmp, not /Applications). Colima: colima stop && colima start --cpu 4 --memory 6 --disk 40 --mount "<Xcode.app path>" --mount "<repository path>:w". Docker Desktop: Settings > Resources > File Sharing, add both folders. OrbStack: Settings > File Sharing, add both folders. Podman: podman machine stop && podman machine set --volume "<Xcode.app path>" --volume "<repository path>" && podman machine start.

`./doctor.sh --start-colima` passes the explicit `--mount` flags to Colima.
For an engine that is already running without the mounts, stop/restart Colima
with the command above, or add the two folders in Docker Desktop/OrbStack file
sharing (or set the Podman machine volumes) and rerun `./doctor.sh`.

## What each step tests

| Step | Proves | Main things it uses |
| --- | --- | --- |
| s1 | Xcode's simulator SDK is mounted and readable in the container | `XTL_XCODE_APP`, `xtool xcode status` |
| s2 | clang and LLVM's `ld64.lld` make an arm64 simulator Mach-O | open Swift toolchain clang, xtool LLVM toolset |
| s3 | open Swift 6.4 reads Xcode's Foundation modules and links; logs whether `.swiftinterface` or `.swiftmodule` was used | Swift resource dir, `ld64.lld`, `-Rmodule-loading` |
| s4 | open Swift 6.4 reads Xcode's newest UIKit modules; logs whether `.swiftinterface` or `.swiftmodule` was used | `.swiftinterface`, `-Rmodule-loading`, OpenAppleMacros server |
| s5 | a small UIKit app without a storyboard becomes an ad hoc signed `.app` | `UILaunchScreen`, scene delegate in code, xtool `codesign` stand-in |
| s6 | `simctl` reinstalls cleanly, launches it, and the screenshot's centre is red | simulator runtime, `sips`, fresh app marker |
| s7 | Flutter's debug `Flutter.xcframework`, Bazel-built Dart kernel/assets and a Swift runner form an `.app` | `@flutter_ios_engine`, Bazel, framework embedding, codesign stand-in |
| s8 | the Flutter runner launches cleanly, reports its first rendered frame, and its screenshot is not one flat colour | `FlutterViewController.setFlutterViewDidRenderCallback`, `simctl`, `sips` |
| s9 | `rules_flutter` and `rules_apple`, unchanged, build `//container:plain` of `e2e/ios_pods` | `mac_tools/`, `bazel/` (next section) |
| s10 | that app reports its first frame, as in s8 | `simctl` |
| s11 | the same for `//container:pods`: Objective-C, Swift, resources and frameworks of eight plugins | as s9 |
| s12 | that app reports its first frame | `simctl` |

## How Bazel builds in the container (s9 to s12)

`rules_apple`, `rules_swift` and `apple_support` plan their steps for a Mac and call macOS's and Xcode's commands. The
container therefore looks like a Mac to them, and stays Linux to everything else:

- `mac_tools/mac_tool.py` is installed as `/usr/bin/xcrun`, `codesign`, `plutil` and so on. It answers the calls of a
  debug build for the simulator with open tools (clang, `ld64.lld`, LLVM, xtool) and stops with a message at any other:
  a device build, a certificate, a storyboard. `MAC_TOOL_LOG=/out/calls` writes every call to a file.
- `bazel/container.bazelrc` (in the image: `/opt/ios_container.bazelrc`) adds a Mac execution platform whose steps run
  in the container, and keeps every step's result out of remote caches.
- `bazel/defs.bzl` gives those steps the Linux programs of the Dart and Flutter SDKs and of Python.
- `bazel/BUILD.bazel` declares the Xcode version. s9 stops when another one is installed; change the numbers there.

The programs that the Apple rules compile for themselves (`wrapped_clang`, the Swift worker) become Linux programs.
`mac_tools/mac_tool_test.py` tests all this in the image without anything of Apple; `test-bazel.sh` builds
both apps without Xcode and fails when anything but a compile that misses Apple's files stops. `test-image.sh` runs
both tests.

An app needs no storyboard: `UILaunchScreen` in `Info.plist`, and a window made in `SceneDelegate.swift`
(`e2e/ios_pods/container/ios/Runner`).

## What a failure means and what to try next

All logs are in `out/<step>/<step>.log` unless stated otherwise.

- **doctor.sh: not macOS / not an Apple chip** — the kit needs an Apple-silicon
  Mac; run it there.
- **doctor.sh: Xcode missing or old** — install or select Xcode 27.x:
  `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`. xtool 2
  beta is built for Xcode 27.1 and newer.
- **doctor.sh: no iOS simulator runtime** — run
  `xcodebuild -downloadPlatform iOS`.
- **doctor.sh: no container engine** — start Docker Desktop, OrbStack or
  Colima, or install Colima (its command is printed). `--start-colima` starts
  Colima with the 16 GiB-safe size and the explicit Xcode/repository mounts.
- **doctor.sh: container cannot see Xcode's simulator platform** — the engine
  is not sharing the Xcode.app folder or the repository. Use the cure printed
  for that engine (also in "Mounts" above and in s1's failure): add the folders
  to Docker Desktop/OrbStack file sharing, restart Colima with
  `--mount "<Xcode.app path>" --mount "<repository path>:w"`, or set the Podman
  machine volumes.
- **doctor.sh: low memory or disk** — stop other heavy apps/containers. For
  disk space remove only this kit's image and its named volumes:
  `docker image rm -f rules-flutter-ios-container:local && docker volume rm -f
  ios-container-bazel-output ios-container-bazel-repo` (use `podman` instead of
  `docker` with Podman). Do not prune other projects' images or volumes.
- **box.sh: refused** — it only runs on macOS arm64 and needs a running engine.
  The container guard's `0x61` refusal means the Linux process is not on Apple
  silicon (for example an x86 emulated container); rebuild/run on arm64.
- **s1: no SDK / Xcode not mounted** — check `xcode-select -p` and that
  `/Applications/Xcode.app` exists; `box.sh` mounts that app read-only at
  `/opt/Xcode.app`. Then fix the engine's mounts with the cure printed in
  "Mounts" above (Colima restart with explicit `--mount`, Docker Desktop or
  OrbStack file sharing, or Podman machine volumes).
- **s2: clang or ld64.lld not found** — the image build failed or the wrong
  image is tagged. Rebuild the image and check `docker run --rm ... bash -c
  'clang --version; ld64.lld --version'`. A linker error about `-lSystem` or
  platform version means the mounted SDK is missing or is not an iOS simulator
  SDK; check the Xcode version.
- **s3/s4: `no such module Foundation`/`UIKit`** — usually the mounted Xcode
  SDK or its Swift resource directory is missing; check the SDK path printed
  in the log and the Xcode version. s3 and s4 pass `-Rmodule-loading` and print
  the module source in their result line: when the log says
  `loading module ... from ...swiftinterface`, open Swift is compiling Apple's
  modules from the SDK's `.swiftinterface` files (slower on the first
  compile); `.swiftmodule` means a precompiled module was found instead. A
  `.swiftinterface` parse error or a compiler crash is the main risk of this
  whole approach: keep the full log. Missing macros usually point at
  `/opt/xtool-darwin/bin/OpenAppleMacrosServer` or the xtool release; rebuild
  the image from the pinned Dockerfile.
- **s5: compile/link or codesign failure** — check the first error in
  `out/s5/s5.log`. A `codesign: ...` line is the xtool stand-in; a `bundle
  check:` line names the missing layout file or signature. The app deliberately
  has no storyboard: `UILaunchScreen` and `SceneDelegate` are in code/plist.
- **s6: install/launch or screenshot failure** — s6 uninstalls any old copy
  before installing and fails if a `first-frame.txt` marker already exists
  before launch. Boot the simulator first (`xcrun simctl boot <udid>`) and
  check `xcrun simctl list devices`. If the marker file is missing, the app
  did not reach `viewDidAppear`; read the app log with `xcrun simctl spawn
  <udid> log show --last 2m --style compact --predicate 'process ==
  "ColorSim"'`. If the centre pixel is not red, the app launched but did not
  draw its red root view; the failure names the screenshot path.
- **s7: Bazel failure** — the first run downloads Flutter engine artifacts and
  Bazel dependencies; network failures are retried by rerunning after the
  named target. Check that the `@flutter_ios_engine` debug target and the
  versions in `flutter/private/versions.bzl` match the repository. A missing
  payload path means the `bazel cquery` output shape changed; keep the log.
  `flutter_payload.sh` uses `--lockfile_mode=error`, takes the VM snapshots
  from the toolchain repo resolved by Bazel (`bazel cquery`), and removes only
  the `bazel-*` symlinks it created; pre-existing links stay. Swift/linker
  failures in `out/s7/s7.log` usually name `Flutter.framework`, `UIKit`,
  `ld64.lld`, or the arm64 slice. Bazel shuts down at the end of
  `flutter_payload.sh`; the named volumes keep its caches between runs.
- **s8: install/launch or first-frame failure** — s8 uninstalls any old copy
  before installing, fails if a `first-frame.txt` marker already exists before
  launch, and checks several screenshot points are not one flat colour,
  naming the screenshot path on failure. Check `out/s8/simulator.log` (written
  on timeout) with `xcrun simctl spawn <udid> log show --last 2m --style
  compact --predicate 'process == "Runner"'`. If the app starts to a blank
  screen, check that
  `Runner.app/Frameworks/App.framework/flutter_assets/kernel_blob.bin` and the
  asset files exist and that the framework was signed. If `simctl install`
  rejects the app, read the codesign line in `out/s7/s7.log`.
- **s9/s11: `mac_tool: ... is not answered`** — a call that the Linux trials did not see. Add it to
  `mac_tools/mac_tool.py` with a test, and build the image again.
- **s9/s11: a compile error in Apple's headers or modules** — compare the flags with those of s3 to s5, which work by
  hand: `--subcommands` in `bazel_app.sh` prints them.
- **s9/s11: undefined symbols at a link** — compare the libraries with `clang -###`; `clang()` in `mac_tool.py` adds the
  linker and Xcode's `libclang_rt.iossim.a`.
- **s10/s12: no first frame although s8 is ok** — compare the bundle with the one `rules_apple` builds on the same Mac:
  `bazel build -c dbg --ios_multi_cpus=sim_arm64 //container:plain` in `e2e/ios_pods`.

## What to send back

Send:

- the filled-in `RESULTS.md`;
- the whole `out/` folder (logs `out/sN/sN.log`, screenshots `out/s6/screenshot.png`
  and `out/s8/screenshot.png`, `out/s8/simulator.log` if present, and
  `out/container-peak-memory.txt`);
- for a failure, the exact command, the one-line `FAIL` message, and the first
  error plus last ~30 lines of the relevant `out/sN/sN.log`;
- versions of macOS, Xcode, container engine, and whether the arm64 image
  built natively or only amd64 built.

Do not send Apple binaries, signing secrets, account details, or local private
paths. The folder and logs are public.

## Settings and testing here

Environment overrides: `OUT` (default `out/`), `IMAGE`, `CONTAINER_ENGINE`,
`XCODE_APP`, `SIM_DEVICE`. `flutter_payload.sh` also reads `BAZEL_JOBS`
(default 2), `BAZEL_MEMORY_MB` (default 3500), `BAZEL_BUILD_TIMEOUT` (default
3600 seconds) and `BAZEL_CQUERY_TIMEOUT` (default 300). Everything stays under
`OUT`/`out/`.

`test-image.sh` is a local check that needs no Apple software and no Mac: it
builds `PLATFORM` (default `linux/amd64`), checks `swiftc`, `ld64.lld`, `xtool`
and `bazel version`, and runs s7's Bazel payload build in the container.
`PLATFORM=linux/arm64` is the arm64 check; `SKIP_PAYLOAD=1` skips the Bazel
part. On a non-arm64 Linux host, the arm64 image build needs binfmt/emulation
in Docker; without it the build stops with `exec format error`. Scripts are
shellcheck-clean; the plist templates and bundle checks can also be exercised
with stand-in files and fake Mach-O headers without Apple tools.
