# Real apps

Open-source Flutter apps, each pinned to one commit, built with the release archives of `ai_rules_dart` and
`ai_rules_flutter`, as a user builds them: an `archive_override` of each archive, no checkout of this repository.
The workflow [`real-apps.yaml`](../.github/workflows/real-apps.yaml) builds them every Monday and by hand before a
release that changes the minor or major version ([RELEASING.md](../RELEASING.md)). Each app's directory here holds
only what is added to the app, never the app's own code.

| App | Commit | Version | Licence | What is built | What it tests |
|---|---|---|---|---|---|
| [Wonderous](https://github.com/gskinnerTeam/flutter-wonderous-app) | [`30ccc36a`](https://github.com/gskinnerTeam/flutter-wonderous-app/tree/30ccc36a276223ebbb85dbb290d6ff2facf001ed) | 2.2.7+236 | MIT | release APK and app bundle (Linux); unsigned release iOS app (macOS) | Android Gradle plugin 8.11.1, the Podfile, a widget extension, a git package, fonts, maps, a web view, localizations |
| [Zulip](https://github.com/zulip/zulip-flutter) | [`e7c10605`](https://github.com/zulip/zulip-flutter/tree/e7c106057a9cd0316581fae9fbd4be4c378277bf) | 30.0.274+274 | Apache-2.0 | release APK and app bundle (Linux); iOS simulator app and unsigned release iOS app (macOS) | Flutter 3.50.1, Firebase (core, messaging) on Android and through the Podfile, the build hooks of sqlite3 and sodium, Android Gradle plugin 8.12.0 with Gradle 9.0.0 and Kotlin 2.2.20, the version from `local.properties`, a path plugin, a notification service extension, generated code in git |
| [DevTools](https://github.com/flutter/devtools) | [`c9309e5a`](https://github.com/flutter/devtools/tree/c9309e5a12e5d40e3e913078a4ef731712013422) | 2.64.0-dev.0 | BSD-3-Clause | release web app and widget/package tests (Linux) | a pub workspace, path packages, a large Dart program, `flutter_test` |

Wonderous and DevTools build on Flutter 3.47.7, which they name and the limits in their locks accept; Zulip
asks for Flutter 3.49 or later and builds on 3.50.1, whose stock `flutter pub get` accepts its lock as it is. Which commit of the rules
was built, when, and how it went is in the runs of the workflow; a failure that no known failure covers opens one
issue per app, labelled `real-app-gate`.

## What each directory holds

- `app.yaml`: the repository, the full commit, the licence, the version, the stock Flutter release for
  `flutter pub get`, the hosts it is built on, the directories where `flutter pub get` runs first (the pin steps read
  what it writes), and the known failures.
- `e2e.yaml`: the commands per host, in the format of `rules_flutter/e2e/*/e2e.yaml` (`mivr-e2e-spec/1`).
- `overlay/`: the files added to the app: `MODULE.bazel`, the `BUILD.bazel` files, `.bazelrc`, `.bazelversion`, and
  a file the build needs that Xcode would write itself (the widget's bundle keys). An overlay that would replace a
  file of the app fails the run.

The overlay is a worked migration of a real app: compare it with the app's own files.

- **Wonderous**: one `flutter_application` over `lib/`; Android from the pin of the app's own Gradle project
  (`flutter_android_pin`, `flutter_android_app` with `variant = "release"`); iOS in mixed mode from SwiftPM
  (`flutter_swiftpm_pin`, `swiftpm_model.json`) and its Podfile (`flutter_apple_pin`, `apple_model.json`,
  `flutter_ios_app` of `@apple_model`), with the widget extension of `ios/` as a
  rules_apple `ios_extension`. The localizations of `l10n.yaml` are generated in the build. The pins
  (`android_model.json`, `swiftpm_model.json`, `apple_model.json`) are written by the first commands of each host
  in `e2e.yaml`, from the app's own Gradle, SwiftPM and CocoaPods; a user runs the same commands once and checks
  the files in. The iOS version is written down (`apple_bundle_version`), where Xcode takes it from the pubspec.
- **Zulip**: as Wonderous, on Flutter 3.50.1. Android: the pin takes the two Gradle properties Flutter 3.50's plugin
  needs for plugin 8.12.0 (`e2e.yaml`); `package:jni`'s `libdartjni.so` is built on the Dart side
  (`native_built_elsewhere = [":jni"]`) with the NDK's C toolchains, registered by `--config=android` only; sqlite3's
  hook downloads its library (`hook_network`). iOS: the notification service extension, which runs the app's Dart
  code in a headless engine, is an `ios_extension` over its own sources, two of `ios/Runner/` and the app's plugin
  registrant; the app group of `ios/Flutter/Zulip.xcconfig` is written into both entitlements files, as Xcode
  does. The simulator app is a debug build (the simulator runs no other), the device app an unsigned release.
- **DevTools**: a pub workspace. The root `pubspec.lock` is the lock of every member (`pub.project` is also enabled
  for its pure-Dart members with tests); each member that the web app uses is a Bazel package with a library named
  after it, which depends on its sibling members by label and on the locked packages through the hub. The path package
  `perfetto_ui_compiled` comes from the lock, and `flutter_web_app` sets `tree_shake_icons = False` (matching
  DevTools's `tool/build_release.sh --no-tree-shake-icons`). On Linux, `flutter_test` also runs the 13 tests of
  `devtools_app_shared` and 5 self-contained widget tests of `devtools_app`.

The checks run after each build: the version and build number of the pubspec, the application id and the ABIs of the
APK (`flutter_android_apk_test`, `flutter_android_bundle_test`, `aapt2 dump badging`), the bundle id, version and
widget extension of the iOS app, the files and `version.json` of the web bundle, and DevTools's widget and package
tests (`flutter_test`).

## Next apps

At most five apps are built. These are the next candidates, each waiting for what the rules do not build yet:

| App | Licence | What it would test | Waits for |
|---|---|---|---|
| [ubuntu/app-center](https://github.com/ubuntu/app-center) | GPL-3.0 | a Linux desktop app | #484, #461 |
| [openfoodfacts/smooth-app](https://github.com/openfoodfacts/smooth-app) | Apache-2.0 | a CMake plugin, 130 localized string files | #512 |
| [lichess-org/mobile](https://github.com/lichess-org/mobile) | GPL-3.0 | Firebase Crashlytics, CMake plugins | #415, #512 |

## Known failures

A build may fail in a way that is already known: each entry of `known_failures` in `app.yaml` names the command of
`e2e.yaml`, texts its output holds, and the open issue of this repository that tracks it. A failure that matches an
entry leaves the job green with a notice; any other failure makes it red. An entry whose issue is closed, or whose
failure no longer happens, is reported in the app's issue: take it out.

```yaml
known_failures:
  - command: android release apk and app bundle, checked
    output_contains: "the text of the error"
    issue: https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/123
```

## Running it

A maintainer runs an app from `rules_flutter/` (Linux for Android and web, macOS for iOS; the commands of the other
host are skipped):

```sh
cd rules_flutter
bazel run //tools/real_apps -- wonderous --commit=$(git rev-parse HEAD)     # archives made at a commit
bazel run //tools/real_apps -- devtools --archives=<dir>                    # the files release_prep.sh wrote
bazel run //tools/real_apps -- wonderous --release=rules_dart-v1.3.1,rules_flutter-v1.3.0
```

The tool fetches the commit with git into an empty directory (`--work`, else under `$RUNNER_TEMP` or `$TMPDIR`),
copies the overlay, appends the `archive_override` blocks of the two archives to `MODULE.bazel`, runs stock
`flutter pub get` where `app.yaml` says (it clones that Flutter release first, unless `--flutter-root` names one),
and runs `e2e.yaml` with the e2e runner. `--commit` makes the archives in a scratch clone as a release does
([RELEASING.md](../RELEASING.md), "Rehearse"), which needs the repository's history and tags and GNU `tar`.
`--command=<name>` runs one command; `--report=<file>` writes the result as JSON. `bazel run //tools/real_apps --
list` checks every `app.yaml`, overlay and `e2e.yaml`.

This is other people's code: run it on a machine you would run the app's own build on. The workflow uses only
GitHub-hosted runners, restores no Actions caches (`setup-bazel` with every cache off, no `actions/cache`), and builds
only on the branch `real-apps-gate`, which the run on `main` (or a branch dispatch) points at its own commit before it
starts the workflow there: code that takes a job's runner token can save cache entries only for that branch, which no
other workflow restores, never for `main`. On macOS, Wonderous splits its `arm64` release build and its `sim_arm64`
simulator build + launch across two parallel `macos-latest` runners, whose part reports are merged into
`real-apps-report-wonderous-macos`. A manual dispatch (or `release_candidate.sh --apps=...`) can pass `-f apps=...`
with comma-separated app names (`wonderous`) or `app:host` pairs (`wonderous:macos`); issue opening, commenting and
closing run only when `apps` is empty and the run was started from `main`. Every command of `e2e.yaml` runs, also after
one failed, and a failure is matched against the known failures with its own command's output only. The issue quotes the
end of the output in a code block it cannot leave, with mentions and links broken.

## Starting the apps

After its build the gate starts each app that has a `launch` list in its `app.yaml` and looks at its first screen: step 4
of a release candidate ([RELEASING.md](../RELEASING.md), "Release candidate"). Wonderous and Zulip have one.

```yaml
launch:
  - device: android_emulator            # on Linux: the pinned headless emulator, with KVM
    target: //:android_release_apk
    flags: [--config=android]           # the build's flags, so the launch builds from its cache
    id: com.zulipmobile
    built_by: android release apk and app bundle, checked
  - device: ios_simulator               # on macOS: a simulator of the job's own
    target: //:ios
    flags: [-c, dbg, --ios_multi_cpus=sim_arm64]
    id: org.zulip.Zulip
```

- **Android.** The release APK starts in the emulator that `flutter_integration_test` boots: x86_64, API 35 `aosp_atd`,
  with the same AVD (`launch_test` compares them). It comes from the `@flutter_android_headless_runtime` of the gate's
  own checkout.
- **iOS.** The simulator runs debug builds only, so the launch builds the app with `-c dbg` for the simulator, in a
  simulator it creates on the newest iOS runtime and deletes after. **This does not prove the release app on iOS:** the
  app's Dart runs in the JIT VM, not as the AOT code of a release build, and the app is not signed. Nothing here runs a
  release build's AOT snapshot or a signed app on iOS; that needs a device (#430).

A hosted Mac's simulator sometimes does not answer a command (#1616): its first boot alone fills the 3 cores and the 7
GB. The launch failed with limits of 30 and 60 seconds; it now waits two minutes for each answer. For the same reason
the Bazel server of the app ends, and the app is unpacked, before the simulator boots.

A simulator that stays silent says nothing about the app: the device is removed and the app is started once more, on
another new device, and the report says so. Before that, the app itself is asked, again and again for two minutes, as a
whole machine that stalls makes a good app slow too. It failed, and is not started again, when the last screen seen was
blank, when it ended, and when it still has not drawn its first frame or is not in front.

An app whose Dart VM service never showed cannot be asked. It failed when it was still without the service, or not in
front, a minute after its start. Silence before that is retried, so an app that crashes in this first minute, while the
simulator is silent, looks like one that was never started. An app that runs although `simctl launch` did not answer is
watched as started. Whatever goes wrong with the logs or the removal of a device is only logged.

The first screen counts only when all of these hold at once, checked every 3 seconds for at most 150 seconds:

- **The same process runs.** A new process (a crash and a restart) fails the launch.
- **The app is in front.** Android: the top resumed activity and the window with the focus are the app's (a system
  dialog over the app takes the focus). iOS: RunningBoard gives the app the role `UserInteractiveFocal`, and no app got
  it after.
- **Flutter drew its first frame.** Android: the system logged `Displayed <id>/...`, which `FlutterActivity` holds back
  until Flutter's first frame, and the app has a `SurfaceView`. iOS: the Flutter binding's service extension
  `didSendFirstFrameRasterizedEvent`, asked through the app's Dart VM service, says so. A native launch screen never
  counts.
- **The screen is not blank and stable.** One color covers less than 97% of the screen without its top and bottom 8%
  (the system's bars), it has 8 colors or more, and at most 2% of it changed since the picture 3 seconds before: a splash
  animation or a page that still loads is waited out.
- 10 seconds have passed since the start.

The same process must still run, in front, 5 seconds later.

`built_by` names the `e2e.yaml` command that builds the target already. When that command failed, the launch is skipped
with a notice, and the job summary names the issue of the known failure: it is reported by the build, not twice. Without
`built_by` the launch builds the target itself, and its failure is the launch's.

The launch builds where the build left the app: the job runs the build with `E2E_KEEP_ROOT`, which keeps the staged
workspace and its output base, and then
`bazel run //tools/real_apps -- launch <app> --work=<dir> --keep=<dir> --shots=<dir> --build-report=<file>`
(`--android-runtime=<dir>` on Linux). The artifact `real-apps-launch-<app>-<host>` holds the picture of each first
screen (`<app>-<device>.png`), the device's log (logcat, or the app's log lines on iOS), on iOS the load and memory of
the machine at the end (`<app>-<device>.machine.txt`), and `launch.json` with each result. A second device's files end
in `-2` before the extension. Look at the pictures: the check tells a drawn screen from a blank one, not the right
screen from a wrong one. Nothing of the app is uploaded. A launch that fails makes the job red, and so does a launch
step for an app with no `launch` on that host.

## Updating an app

Every three months or so, move `commit` (and `version`) to the app's newest commit that the default Flutter release
of the rules accepts, adjust the overlay to its pubspec and native projects, and run the workflow by hand once the
change is on `main`.
