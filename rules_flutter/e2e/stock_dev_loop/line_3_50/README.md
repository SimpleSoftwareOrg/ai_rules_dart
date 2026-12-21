# Flutter 3.50 pubspec lock

`pubspec.lock` is the lock `flutter pub get` of Flutter 3.50.1 writes for this app: the 3.47.9 lock
plus `listen` 1.0.1 (which the 3.50 SDK's `flutter` package needs) and `test_api` 0.7.14.

`agent_e2e` reads this file when invoked with `--flutter-version=3.50.x`, copying it over the
temporary workspace copy's root `pubspec.lock` so relative `path:` dependencies still resolve from
the workspace root. This folder intentionally has no `BUILD.bazel`.

To refresh it, run `flutter pub get` with the 3.50 SDK in `rules_flutter/e2e/stock_dev_loop` and
copy the resulting `pubspec.lock` here (restoring the root `pubspec.lock` afterwards).
