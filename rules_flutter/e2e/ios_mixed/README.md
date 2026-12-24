# ios_mixed

An iOS app with `firebase_core` 5.1.0 (SwiftPM, `swiftpm_model.json`) and `google_maps_flutter` 2.14.0, whose
`google_maps_flutter_ios` has no `Package.swift` and so comes from CocoaPods (`apple_model.json`): both
models on one hub, as stock Flutter builds this app (`../../docs/swiftpm-model.md`, "Mixed mode").

- `MODULE.bazel` gives `flutter.pub(swiftpm_model = ...)` the first model and `apple_model.pin(swiftpm_model = ...)`
  both. The second reads the two files, without fetching a package or a pod, and refuses the app when one
  SDK is linked through both or a plugin is in the wrong model.
- `ios/Podfile` has two pods of the app's own: `SwiftyJSON` from the spec repository, and `LocalKit` from
  `ios/LocalKit`, whose `BUILD.bazel` declares it. The Xcode project has a Swift package of its own,
  `swift-collections`, which `extra_products` names. `ios/Runner/AppDelegate.swift` uses all three.
- `ios/NotificationService` is a notification service extension: `SwiftyJSON` from its own Podfile target, `DequeModule`
  from the project's package. `//:app_dev` (flavor `dev`, a scheme of the Xcode project) and `//:app_device` have it.
- `plugins/sum_ffi` is an FFI plugin of the workspace as Flutter's template makes it: its C code is in `src/`, beside
  the pod, and Dart opens `sum_ffi.framework`, so the pod stays a framework in release.
  `flutter_pty` 0.4.2 is one from pub.dev with the same layout.
- `line_3_50/pubspec.lock` is the lock of Flutter 3.50.4: a leg on that line points `flutter.pub` there.
- `pubspec.yaml` sets no `enable-swift-package-manager: false`: this is stock's SwiftPM mode. Run
  `flutter pub get`, then `bazel run //:swiftpm_pin` and `bazel run //:apple_pin` (the latter needs
  `flutter precache --ios`).
- `e2e.yaml`: analysis on Linux, build, a device build in release, `bazel run //:check_app -- symbols|closure|actions|extension|device|start`, and the refusal of a plugin in the wrong model.
  The action counts in `actions_budget.txt` were measured with `aquery` on a macOS runner.
