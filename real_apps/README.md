# Real apps

Open-source Flutter apps, each pinned to one commit, built with the release archives of `ai_rules_dart` and
`ai_rules_flutter`, as a user builds them: an `archive_override` of each archive, no checkout of this repository.
The workflow [`real-apps.yaml`](../.github/workflows/real-apps.yaml) builds them every Monday and by hand before a
release that changes the minor or major version ([RELEASING.md](../RELEASING.md)). Each app's directory here holds
only what is added to the app, never the app's own code.

| App | Commit | Version | Licence | What is built | What it tests |
|---|---|---|---|---|---|
| [Wonderous](https://github.com/gskinnerTeam/flutter-wonderous-app) | [`30ccc36a`](https://github.com/gskinnerTeam/flutter-wonderous-app/tree/30ccc36a276223ebbb85dbb290d6ff2facf001ed) | 2.2.7+236 | MIT | release APK and app bundle (Linux); unsigned release iOS app (macOS) | Android Gradle plugin 8.11.1, the Podfile, a widget extension, a git package, fonts, maps, a web view, localizations |
| [DevTools](https://github.com/flutter/devtools) | [`c9309e5a`](https://github.com/flutter/devtools/tree/c9309e5a12e5d40e3e913078a4ef731712013422) | 2.64.0-dev.0 | BSD-3-Clause | release web app (Linux) | a pub workspace, path packages, a large Dart program |

Both build on Flutter 3.47.7, the rules' default, which the limits in their locks accept. Which commit of the rules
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
  (`flutter_android_pin`, `flutter_android_app` with `variant = "release"`); iOS in CocoaPods mode from the pin of its
  Podfile (`flutter_apple_pin`, `flutter_ios_app` of `@apple_model`), with the widget extension of `ios/` as a
  rules_apple `ios_extension`. The localizations of `l10n.yaml` are generated in the build. The pins
  (`android_model.json`, `apple_model.json`) are written by the first command of each host in `e2e.yaml`, from the
  app's own Gradle and CocoaPods; a user runs the same command once and checks the file in. The iOS version is
  written down (`apple_bundle_version`), where Xcode takes it from the pubspec.
- **DevTools**: a pub workspace. The root `pubspec.lock` is the lock of every member; each member that the web app
  uses is a Bazel package with a library named after it, which depends on its sibling members by label and on the
  locked packages through the hub. The path package `perfetto_ui_compiled` comes from the lock.

The checks run after each build: the version and build number of the pubspec, the application id and the ABIs of the
APK (`flutter_android_apk_test`, `flutter_android_bundle_test`, `aapt2 dump badging`), the bundle id, version and
widget extension of the iOS app, and the files and `version.json` of the web bundle.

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
bazel run //tools/real_apps -- wonderous --release=rules_dart-v0.45.1,rules_flutter-v0.51.0
```

The tool fetches the commit with git into an empty directory (`--work`, else under `$RUNNER_TEMP` or `$TMPDIR`),
copies the overlay, appends the `archive_override` blocks of the two archives to `MODULE.bazel`, runs stock
`flutter pub get` where `app.yaml` says (it clones that Flutter release first, unless `--flutter-root` names one),
and runs `e2e.yaml` with the e2e runner. `--commit` makes the archives in a scratch clone as a release does
([RELEASING.md](../RELEASING.md), "Rehearse"), which needs the repository's history and tags and GNU `tar`.
`--command=<name>` runs one command; `--report=<file>` writes the result as JSON. `bazel run //tools/real_apps --
list` checks every `app.yaml`, overlay and `e2e.yaml`.

This is other people's code: run it on a machine you would run the app's own build on. The workflow uses only
GitHub-hosted runners, and builds only on the branch `real-apps-gate`, which the run on `main` points at its own commit
before it starts the workflow there: code that takes a job's runner token can save cache entries only for that branch,
which no other workflow restores, never for `main`. Every command of `e2e.yaml` runs, also after one failed, and a
failure is matched against the known failures with its own command's output only. The issue quotes the end of the
output in a code block it cannot leave, with mentions and links broken.

## Updating an app

Every three months or so, move `commit` (and `version`) to the app's newest commit that the default Flutter release
of the rules accepts, adjust the overlay to its pubspec and native projects, and run the workflow by hand once the
change is on `main`.
