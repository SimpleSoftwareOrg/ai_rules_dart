# iOS real-plugin matrix (POD-2)

This workspace pins fourteen real Flutter plugins (and `google_sign_in_app/` a fifteenth, see "Two apps")
and records what the pinned
rules_flutter checkout does with each one today in SwiftPM mode (POD-2). The
CocoaPods mode it also measured (POD-11) was removed in 1.0.0 (#756):
apps that need pods pin them with `flutter_apple_pin` (`e2e/ios_pods`). It turns the design's "today" column into a
measurement, so a change that fixes or breaks a real plugin fails a gate
instead of going unnoticed: on Linux the workspace's spec asserts what each
spoke does, on macOS a runner builds the spokes that resolve.

`pubspec.yaml` pins the versions; `pubspec.lock` is resolved with the pinned
Flutter toolchain, and every hosted entry carries its sha256. The SwiftPM-mode
`flutter.pub` hub is named `deps`, so its spoke is `@deps__<plugin>`.

## Linux: the workspace's spec

Flutter CI runs it on a pull request that changes this folder, Flutter Full after every merge. A command that
needs a Mac says so with `os: [macos]`.

`e2e.yaml` is the Linux half. Run it through the e2e runner, like every other
workspace (`bazel run //tools/e2e_runner -- --workspace=e2e/ios_plugin_matrix
--bazel=bazel` from the `rules_flutter` root; `e2e-linux-nightly` in
`flutter-full.yaml` does this). It runs `bazel test //...` (the lock build test
and the runner's self-test), then one command per pinned plugin and hub:

- A spoke whose Apple side resolves is queried (`bazel query
  @deps__<plugin>//:all`) and the query must succeed.
- A spoke the rules refuse is refused where an Apple build reaches it, not at fetch. In SwiftPM mode the hub
  reads `swiftpm_model.json` (see "Two apps"), so none is refused: `bazel build --nobuild
  --platforms=...ios_arm64 @deps__stripe_ios//:stripe_ios_apple_ios` succeeds, its `Resources/StripeiOS.xcassets`
  compiled by rules_apple's `apple_resource_bundle`. `flutter_inappwebview_ios` builds through the
  built-in `ext/flutter_inappwebview_ios/1/` overlay (no plugin in the matrix is refused).
- A spoke has no Android targets (a plugin's Android side is built from the
  app's pinned Gradle model, see `docs/android-model.md`), so none of this
  evaluates an Android side.

When a later item fixes a refusal, edit its command in `e2e.yaml`: that file
holds the expected messages, and nothing else repeats them.

## Build mode (macOS)

### SwiftPM mode (`run_matrix.py`)

```sh
python3 run_matrix.py
python3 run_matrix.py --self-test    # offline; runs as :run_matrix_test
```

`expected.json` maps each pinned plugin to `ok` (its spoke resolves; the
macOS leg builds it) or `refused` (the spec above asserts why; nothing builds
it). The runner reads the plugins recorded as `ok` and builds each
spoke's iOS device library, one at a time, for an explicit iOS platform:

```sh
bazel --max_idle_secs=60 build --platforms=@rules_flutter//flutter/platforms:ios_arm64 --ios_multi_cpus=arm64 @deps__<plugin>//:<plugin>_apple_ios
```

The platform and CPU flags live in `run_matrix.py`, so the offline self-test
sees the exact build command; `.bazelrc` and the workflow pass none.

The device library's default outputs hold the archives of all of the plugin's own native code: its
Swift, its Objective-C (`_<plugin>_apple_ios__objc`) and its local C-family targets, what an app links
of it. Until #928 they held only the Swift, so a plugin whose Objective-C did not compile still built.

`build_expected.json` names the builds that gate the step today. An entry maps
a plugin to `ok` to require exit 0; any other string is a case-sensitive
substring of a compiler diagnostic such as `<file>:<line>:<col>: error:`,
which requires a non-zero exit and rejects a Bazel `ERROR:` analysis refusal.
An expected failure is `{"error": "<substring>", "issue": <number>}`: the build must fail with that
diagnostic until the issue is fixed, and its line in the report names the issue; once it builds, the
step fails until the entry is `ok` again.
All thirteen SwiftPM/overlay entries map to `ok` and require exit 0: `image_picker_ios` (POD-1 builds its
`image_picker_ios_objc` target alongside its Swift target), `firebase_core`,
`firebase_auth`, `firebase_messaging`, `webview_flutter_wkwebview`, `url_launcher_ios`,
`permission_handler_apple`, `google_sign_in_ios` (second app), `cloud_firestore`, `sentry_flutter`,
`stripe_ios`, `sqflite_darwin`, and `flutter_inappwebview_ios` (built-in `ext/` overlay). The Objective-C of `firebase_messaging` and `cloud_firestore` uses `LIBRARY_NAME`
and `LIBRARY_VERSION`, which their `Package.swift` defines in `cSettings`; the spoke gives a plugin's
own target its `cSettings` (#929).
`sqflite_darwin` maps to `ok` too (#892): its private `SqfliteCursor.h` names `NSObject` without importing
Foundation, and it compiles, as in stock, because the plugin's sources are compiled with `-include` of its
target's resource accessor header, which imports Foundation.
A failing build prints its command and the last 30 lines of its output.
The other expected-ok plugins, `google_maps_flutter_ios` and `google_mlkit_commons`, have no
`Package.swift` and are printed as `RECORD` without gating.

### Linking an app (`link_app/`)

A spoke's library builds without its link: a framework that a plugin's source imports and no setting
names is missing only when an app links it (`permission_handler_apple` and CoreTelephony, #942).
`//link_app:link_test` builds `//link_app:app`, an iOS application over the SwiftPM-mode libraries of
`flutter_inappwebview_ios`, `image_picker_ios`, `permission_handler_apple`, `url_launcher_ios` and
`webview_flutter_wkwebview`.
It is a `build_test` for macOS: the Flutter Full macOS leg's `bazel test //...` runs it, a Linux host
skips it. Add a plugin to its list once its app links.

## Regenerating the lock

```sh
bazel --max_idle_secs=60 run @rules_flutter//flutter:pub -- get
```

Never hand-edit `pubspec.lock`; the command above writes it with the pinned
toolchain and the sha256 of every archive.

## Release archive

This workspace is export-ignored in `.gitattributes`
(`/e2e/ios_plugin_matrix/ export-ignore`), so it does not ship in the release
archive.

## Two apps, one report (slice 7)

SwiftPM could not resolve the matrix's thirteen SwiftPM plugins as one app: `google_sign_in_ios` 6.3.8 needed
`googlesignin-ios` 9.x, which needs `gtm-session-fetcher` 3.x, and `firebase_messaging` 17.0.1 needs
`firebase-ios-sdk` 13.1.1, which needs `gtm-session-fetcher` 4.x to 5.x. Stock Flutter fails the same way.
The second app is now at `google_sign_in_ios` 6.4.1, what `google_sign_in` 7 resolves to: `googlesignin-ios`
10.1.0 (with `gtm-session-fetcher` 5.x) and `app-check` 12.1.0, whose `AppCheckCore` is a Swift target with
`cSettings` (#891). The split stays until a pin of one app shows the two resolve together.
So the matrix is two apps, each with its own `pubspec.yaml`, `pubspec.lock`, `ios/` project,
`swiftpm_model.json` and hub (`deps`):

- this directory: every plugin but `google_sign_in_ios` (12 SwiftPM plugins; the model reaches 12 packages);
- `google_sign_in_app/`: `google_sign_in_ios` alone (6 packages).

**Where the second app lives.** In a directory of this workspace, `google_sign_in_app/`, a Bazel module of its
own (it has a `MODULE.bazel`; `.bazelignore` keeps this workspace's `//...` out of it). A sibling workspace
under `e2e/` would have needed its own `e2e.yaml`, workflow leg and release export rule, and `run_matrix.py`
would have had to reach across directories; one directory keeps one `run_matrix.py`, one `build_expected.json`,
one report and one export-ignore entry. The cost: the e2e runner does not run the second app's Linux spec
(there is none); its only gate is `run_matrix.py` on macOS.

Each app's model is `bazel run //:swiftpm_pin` (a Mac, `flutter pub get` first, and `flutter build ios
--config-only` plus `xcodebuild -resolvePackageDependencies -workspace ios/Runner.xcworkspace -scheme Runner`
for `Package.resolved`); the hub reads it through `flutter.pub(swiftpm_model = "//:swiftpm_model.json")`.

`run_matrix.py` builds each app's `ok` plugins (`expected.json` of each directory, `build_expected.json` shared)
and prints, for each build, `REPORT <plugin>: repositories=<n> actions=<n> swiftpm_repositories=<n>`:
the repositories fetched and the actions run by that build alone, in an output base of its own that is removed
afterwards (`--shared-output-base` builds them all in one, much faster, and the counts then only include what
an earlier build had not fetched or run). `unmeasured` where the build failed. The self-test
(`bazel test //:run_matrix_test`) covers the report, `unmeasured` and the two apps.

Measured on a Mac (arm64, Xcode 27.2, Swift 6.4.2), 4 min 20 s for the 12 builds:

| plugin | repositories | actions | SwiftPM repositories |
|---|---|---|---|
| firebase_core | 111 | 291 | 3 |
| firebase_auth | 112 | 296 | 5 |
| firebase_messaging | 112 | 295 | 5 |
| image_picker_ios, webview_flutter_wkwebview, url_launcher_ios, permission_handler_apple | 105 | 287 to 289 | 0 |
| google_sign_in_ios 6.3.8 (second app) | 115 | 290 | 7 |
| stripe_ios (its asset catalogs compiled by rules_apple) | 107 | 318 | 1 |

`stripe_ios` is `ok` and gated by `build_expected.json`: `REPORT stripe_ios: repositories=107 actions=318
swiftpm_repositories=1` and `PASS stripe_ios` (Xcode 27.2, Swift 6.4.2, `run_matrix.py` with only that plugin, 1 min).

`cloud_firestore` and `sentry_flutter` are `ok` in `expected.json` and in `build_expected.json` (#279): both
build, and so does `stripe_ios` (above): no plugin is refused for a SwiftPM reason. `google_maps_flutter_ios` and
`google_mlkit_commons` have no `Package.swift`, so no SwiftPM build.
