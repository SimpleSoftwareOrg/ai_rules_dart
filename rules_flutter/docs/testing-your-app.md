# Testing your Flutter app

`rules_flutter` runs Flutter widget and unit tests with `flutter_test`, and integration tests in a real platform app with `flutter_integration_test`. This page maps `flutter test` options to Bazel, shows the recipes this repository tests for popular test packages, and lists what is not wired yet.

The runnable examples live in [`e2e/test_libs`](../e2e/test_libs/). Its `e2e.yaml` runs every command on this page that is not marked **not tested**.

```sh
bazel test //... --test_output=errors
```

## `flutter test` options in Bazel

| `flutter test` | Bazel |
|---|---|
| `--plain-name`, `--name` | `--test_filter=REGEX` on `bazel test`; the regular expression matches each test's full name, group names included. |
| `--tags`, `--exclude-tags` | `include_tags` / `exclude_tags` on `flutter_test` (or `flutter_integration_test`), or `--test_env=FLUTTER_TEST_TAGS=...` / `--test_env=FLUTTER_TEST_EXCLUDE_TAGS=...` at run time. |
| `--update-goldens` | `bazel run //:alchemist_golden_test -- --update-goldens`. `bazel test` refuses the flag with exit code 64 because a test action cannot write to the source tree. |
| `--test-randomize-ordering-seed=1` | `--test_arg=--test-randomize-ordering-seed=1` (an integer or `random`; the runner prints the seed it used so a failing order can be repeated). |
| `--coverage` | `bazel coverage --combined_report=lcov`; line coverage is collected. Function and branch coverage are not yet supported ([#582](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/582)). |
| `--concurrency` | `--local_test_jobs=N` caps how many test targets run at once. One Bazel test target is one suite, so split tests across targets to run them concurrently; there is no within-suite concurrency flag. |
| `--start-paused` | Not yet ([#587](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/587)); **not tested**. |
| `--platform chrome` | `flutter_web_test`, experimental: [Widget tests in Chrome](#widget-tests-in-chrome). `flutter_integration_test(platform = "web")` runs a whole app, and pure-Dart `package:test` browser suites use `dart_web_test` from `rules_dart`. |

## Filtering and tags

`--test_filter` is Bazel's standard test flag. A filter that matches no case in a target still passes that target, so a filter applied to `//...` runs only the targets it names.

```sh
bazel test //:tags_test --test_filter='slow' --test_output=errors
```

`include_tags` and `exclude_tags` take `package:test` boolean tag selectors (`a && b`, `a || b`, `!a`, parentheses). Several entries, or comma-separated values in one entry, are intersected for `include_tags` and unioned for `exclude_tags`; exclusion wins. A tag selector on the test entrypoint (`@Tags`) is extracted at build time and honoured for every test in the suite. A tag selector on an imported helper file stays invisible, as under `flutter test`.

```starlark
flutter_test(
    name = "tags_test",
    main = "test/tags_test.dart",
    include_tags = ["slow"],
    exclude_tags = ["flaky"],
    deps = [
        ":test_libs_lib",
        "@deps//:flutter",
        "@deps//:flutter_test",
        "@deps//:leak_tracker_flutter_testing",
    ],
)
```

An `include_tags` attribute that matches no test fails the target, so a misspelled tag is a failure rather than an empty pass. A `--test_env` tag selection that matches nothing passes with a note. `--test_env` overrides the attributes at run time:

```sh
bazel test //:tags_test --test_env=FLUTTER_TEST_TAGS=slow --test_output=errors
bazel test //:tags_test --test_env=FLUTTER_TEST_EXCLUDE_TAGS=slow --test_output=errors
```

## Order, concurrency and intermittent failures

The runner reserves `--test-randomize-ordering-seed` for Bazel's `--test_arg`. It accepts `random` or a non-negative integer, refuses a bare flag, a negative or non-integer value, or the flag given twice, and prints a line containing the resolved seed so a failure in a random order can be reproduced:

```sh
bazel test //:tags_test --test_arg=--test-randomize-ordering-seed=1 --test_output=errors
```

Without the flag, cases run in declaration order. The same seed on the same tree gives the same order.

Bazel's `--runs_per_test` reruns a test target and `flaky = True` on a target lets Bazel retry a failing test. Both are standard Bazel test attributes; `package:test`'s per-test `retry:` and `dart_test.yaml` are not yet read by `flutter_test` ([#584](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/584), **not tested**).

```sh
bazel test //:text_contrast_test --local_test_jobs=1 --runs_per_test=2 --test_output=errors
```

`--local_test_jobs=1` caps concurrent test targets; `--runs_per_test=2` runs the target twice. `flaky = True` is not exercised by this workspace's e2e spec.

## Coverage

`bazel coverage` collects line coverage for `flutter_test` targets as LCOV with workspace-relative `SF:` paths, matching `dart_test`. Collection obeys Bazel's `--instrumentation_filter` and `--instrument_test_targets` (`false` by default, so library dependencies are measured instead of the test entrypoint). The test's own `srcs` stay uncounted unless `--instrument_test_targets=true` is passed. `// coverage:ignore-line`, `// coverage:ignore-start` / `// coverage:ignore-end`, and `// coverage:ignore-file` are honoured; an unbalanced ignore block fails coverage collection.

```sh
bazel coverage //:text_contrast_test --combined_report=lcov --instrumentation_filter='^//:test_libs_lib$' --test_output=errors
```

This is line coverage only. Function and branch coverage are not yet reported ([#582](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/582)). `flutter_prebuilt_test` has no `deps` or `srcs`, so its coverage keeps raw VM script URIs rather than workspace paths.

## Goldens

`matchesGoldenFile('goldens/x.png')` reads the golden relative to the test file in runfiles, as under `flutter test`. In a project's own package, files under `test/` that are not Dart source are `data` of a test by default; a golden elsewhere, or in a package the `flutter` extension does not know, must be listed in `data`, or the comparison fails as a non-existent file. Diff images from a failed comparison land under `bazel-testlogs/<pkg>/<target>/test.outputs/failures/`.

```sh
bazel test //:alchemist_golden_test --test_output=errors
bazel run //:alchemist_golden_test -- --update-goldens
bazel test //:alchemist_golden_test --test_output=errors
```

In the checked-in `e2e/test_libs` workspace, the committed PNGs are 1×1 stand-ins, so the first comparison fails with a pixel mismatch, the `bazel run` update writes real goldens into the staged source tree, and the second comparison passes. The target is tagged `manual` so a plain `bazel test //...` on a fresh checkout skips the stand-ins instead of failing.

Under `bazel run`, `--update-goldens` writes through the active comparator. A custom comparator derived from `LocalFileComparator` writes relative to the test file in the source tree; one that is not a `LocalFileComparator`, or is rooted outside the source tree, is reported once before the first case instead of passing silently while writing into runfiles ([#524](https://github.com/SimpleSoftwareOrg/ai_rules_dart/pull/524)).

### Fonts

Fonts must be in the test's asset bundle. Pass the project's `pubspec` to `flutter_test` (and list the files the pubspec names in `pubspec_srcs`); without it the bundle holds only what the packages of `deps` contribute. Load the bundled fonts in `test/flutter_test_config.dart` before `testMain()` runs:

```dart
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  final manifest =
      jsonDecode(await rootBundle.loadString('FontManifest.json'))
          as List<dynamic>;
  for (final dynamic entry in manifest) {
    final family = entry as Map<String, dynamic>;
    final loader = FontLoader(family['family']! as String);
    for (final dynamic font in family['fonts']! as List<dynamic>) {
      loader.addFont(
        rootBundle.load((font as Map<String, dynamic>)['asset']! as String),
      );
    }
    await loader.load();
  }
  await testMain();
}
```

`test/flutter_test_config.dart` is picked up automatically for a `flutter_test` whose `srcs` names none, or include it in `srcs` explicitly. A local file the config imports must be listed in `srcs` too; packages it imports come from `deps`. In a `testWidgets` test, wrap real asynchronous I/O such as `rootBundle.loadString` in `tester.runAsync`, because the test body runs in a fake-async zone where real I/O never completes.

### Alchemist

Add `alchemist: ^0.15.0` to `dev_dependencies` and `@deps//:alchemist` to the test's `deps` (and to the `deps` of every `flutter_test` in a package whose `test/flutter_test_config.dart` imports Alchemist). A golden is a `goldenTest` with a `GoldenTestGroup` and one or more `GoldenTestScenario`s:

```dart
import 'dart:async';

import 'package:alchemist/alchemist.dart';
import 'package:flutter/material.dart';

void main() {
  unawaited(
    goldenTest(
      'renders the blue box',
      fileName: 'alchemist_golden',
      builder: () => GoldenTestGroup(
        children: <Widget>[
          GoldenTestScenario(
            name: 'box',
            child: const SizedBox(
              width: 48,
              height: 48,
              child: ColoredBox(color: Color(0xFF2196F3)),
            ),
          ),
        ],
      ),
    ),
  );
}
```

`goldenTest` has no per-test configuration parameter. Configure Alchemist for the whole package with `AlchemistConfig.runWithConfig` in `test/flutter_test_config.dart`, which zones the config around `testMain`:

```dart
import 'dart:async';

import 'package:alchemist/alchemist.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  await AlchemistConfig.runWithConfig(
    config: const AlchemistConfig(),
    run: testMain,
  );
}
```

By default Alchemist runs two variants of each golden: a CI variant, where text is drawn as solid blocks (obscured text in the Ahem font), written under `test/goldens/ci/`, and a readable platform variant written under `test/goldens/<platform>/`. Use the same configuration for generating and comparing goldens. Even the blocked-text CI variant's rasterisation and antialiasing differ between operating systems, so generate and compare goldens on one fixed host (for example the Linux CI runner), not on a mix of Linux, macOS, and Windows. The e2e workspace commits stale stand-ins at those golden paths; the first `bazel test` fails with `Pixel test failed`, the `bazel run //:alchemist_golden_test -- --update-goldens` rewrites the host's goldens in the staged source tree, and the next `bazel test` passes.

## Mocking with mocktail

Add `mocktail: ^1.0.5` to `dev_dependencies` and `@deps//:mocktail` to the test's `deps`. `Mock` classes need no code generation:

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

abstract class _Greeter {
  String greet(String name);
}

class _MockGreeter extends Mock implements _Greeter;

void main() {
  test('mocktail stubs and verifies a call', () {
    final greeter = _MockGreeter();
    when(() => greeter.greet(any())).thenReturn('Hello');

    expect(greeter.greet('Bazel'), 'Hello');
    verify(() => greeter.greet('Bazel')).called(1);
    verifyNever(() => greeter.greet('World'));
  });
}
```

## Leak tracking

Add `leak_tracker_flutter_testing: ^3.0.10` to `dev_dependencies` and `@deps//:leak_tracker_flutter_testing` to the test's `deps`. Turn leak tracking on in `test/flutter_test_config.dart` **before** calling `testMain()`, so it is active before the first test runs. Calling `LeakTesting.enable()` inside a test is too late for widget-test tracking:

```dart
import 'dart:async';

import 'package:leak_tracker_flutter_testing/leak_tracker_flutter_testing.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  LeakTesting.enable();
  await testMain();
}
```

`LeakTesting.settings` controls which leaks are ignored or collected; the default reporter fails the suite at tear down if a leak is found. The e2e workspace's `test/fonts_test.dart` asserts that the config loaded the bundled fonts and enabled tracking, and `test/leak_tracking_test.dart` runs a widget test with tracking on.

## Accessibility guidelines

`meetsGuideline` is `package:flutter_test`'s matcher for accessibility guidelines. Pump the widget, then match the tester:

```dart
testWidgets('text meets the contrast guideline', (tester) async {
  await tester.pumpWidget(
    const MaterialApp(home: HighContrastText(text: 'High contrast')),
  );
  await expectLater(tester, meetsGuideline(textContrastGuideline));
});
```

`e2e/test_libs` runs this with black text on a white background in `test/text_contrast_test.dart`.

## Headless Chrome widget tests

For a widget test in a real web app, use `flutter_integration_test(platform = "web")`. Add `flutter_web_sdk` and `flutter_chrome_headless_shell` to the `use_repo` list of the `flutter` extension, and add `integration_test: {sdk: flutter}` under `dev_dependencies` in `pubspec.yaml`:

```starlark
flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
)
use_repo(
    flutter,
    "deps",
    "flutter_chrome_headless_shell",
    "flutter_toolchains",
    "flutter_web_sdk",
)

flutter_integration_test(
    name = "web_widget_test",
    package_name = "test_libs",
    platform = "web",
    pubspec = "pubspec.yaml",
    srcs = ["integration_test/web_widget_test.dart"],
    deps = [
        ":test_libs_lib",
        "@deps//:flutter",
        "@deps//:flutter_test",
        "@deps//:integration_test",
    ],
)
```

```sh
bazel test //:web_widget_test --test_output=errors
```

The rule compiles the app and the in-app `WidgetTester` suite for the web, serves the bundle from `127.0.0.1` on an ephemeral port, launches the hermetic pinned `chrome-headless-shell` binary (`linux64` or `linux-arm64` on Linux, `mac-arm64` or `mac-x64` on macOS), and drives the suite over a WebSocket. It fails on an assertion failure, uncaught error, browser crash, or timeout. No display or Chrome installation is needed. It runs on Linux and macOS; other platforms skip it in `bazel test //...`.

### Widget tests in Chrome

`flutter_web_test` runs one widget test file in the same headless Chrome, as `flutter test --platform chrome` does. It is for code that exists only on the web: `dart:js_interop`, `package:web`, `HtmlElementView`.

```starlark
load("@rules_flutter//flutter:web.bzl", "flutter_web_test")

flutter_web_test(
    name = "web_widget_test",
    main = "test/web_widget_test.dart",
    deps = [
        ":lib",
        "@deps//:flutter",
        "@deps//:flutter_test",
    ],
)
```

Keep every other widget test in a `flutter_test`, on the Dart VM:

- The rule is **experimental**. Flutter hides `--platform chrome` from its help and marks it deprecated, so the rule may go away in a minor release.
- One test file costs Chrome about 15 billion instructions before its first widget is built, because the page loads the whole framework.
- The first build compiles the framework to web modules; later builds compile only what changed.

Results, skip reasons and failure texts are those of stock Flutter, and a failure names the Dart file and line. What the browser logs as an error is in the test's log too: the framework writes there what it catches, such as an overflow. `@TestOn`, `@Skip` and `@Tags` of the file and `flutter_test_config.dart` are read. A file that `@TestOn` keeps out of Chrome fails its target, so that no target passes without running anything.

What it does not do:

- `matchesGoldenFile` fails the test with that reason. Compare golden files in a `flutter_test`.
- The page has no assets, and `rootBundle.load` never answers, both as in stock.
- A test that never answers ends with the time limit of the Bazel target, not after stock's 30 seconds. The message names the file.
- No coverage: `bazel coverage` runs the test and counts nothing. No WebAssembly and no release mode: `-c opt` is refused.
- `@Timeout`, `@Retry` and `@OnPlatform` of the file and `dart_test.yaml` are not read.

It runs on Linux and macOS; other platforms skip it.

## Native tests (JUnit, XCTest)

Native Android JUnit tests and Apple XCTest/XCTest UI tests are **not yet** supported ([#580](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/580), [#574](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/574)); **not tested**.

What exists today is Dart/Flutter testing on the device or host:

- `flutter_test` runs widget and Dart unit tests on `flutter_tester`.
- `flutter_integration_test` runs in-app `WidgetTester` code in a real web, Linux, Android, or iOS app.
- `flutter_drive_test` runs a host-side Dart driver against an Android or iOS app.
- `flutter_android_apk_test` and `flutter_android_bundle_test` inspect built APK/AAB contents; they do not run JUnit tests. The Android model also ignores test-only Gradle plugins such as `android-junit5`.

`rules_apple`'s `ios_unit_test`/`ios_ui_test` and Android JUnit rules are not wired to Flutter's generated runner, plugins, or app bundle here, so native suites are left to stock Gradle/Xcode until those issues land.

## Widget previews (`flutter widget-preview start`)

`flutter widget-preview start` works outside Bazel with the stock host Flutter tool once `.dart_tool/package_config.json` is populated (for example by stock `flutter pub get`, or by `flutter_dev ide` for an app target). It is not integrated into a Bazel rule; **not tested** in this repository's CI.

```sh
# not tested in this repository's CI
flutter widget-preview start
```

## Known problems

- `--start-paused` is not supported yet ([#587](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/587)).
- Function and branch coverage are not collected yet ([#582](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/582)).
- `package:test` `retry:` and `dart_test.yaml` are not read by `flutter_test` yet ([#584](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/584)).
- Native JUnit and XCTest tests have no rule yet ([#580](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/580), [#574](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/574)).
- `flutter widget-preview` is stock-tool-only and not tested in Bazel.

No package-specific failure in `alchemist`, `mocktail`, or `leak_tracker_flutter_testing` is known in this workspace; if one fails in your app, open an issue and list it here.
