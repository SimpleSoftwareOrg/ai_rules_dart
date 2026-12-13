# ios_mixed

An iOS app with `firebase_core` 5.1.0 (SwiftPM, `swiftpm_model.json`) and `google_maps_flutter` 2.14.0, whose
`google_maps_flutter_ios` has no `Package.swift` and so comes from CocoaPods (`apple_model.json`): both
models on one hub, as stock Flutter builds this app (`../../docs/swiftpm-model.md`, "Mixed mode").

- `MODULE.bazel` gives `flutter.pub(swiftpm_model = ...)` the first model and `apple_model.pin(swiftpm_model = ...)`
  both. The second reads the two files, without fetching a package or a pod, and refuses the app when one
  SDK is linked through both or a plugin is in the wrong model.
- `pubspec.yaml` sets no `enable-swift-package-manager: false`: this is stock's SwiftPM mode. Run
  `flutter pub get`, then `bazel run //:swiftpm_pin` and `bazel run //:apple_pin` (the latter needs
  `flutter precache --ios`).
- `e2e.yaml`: build, `bazel run //:check_app -- symbols|start|closure|actions`, and the refusal of a plugin in the wrong model.
  The action counts in `actions_budget.txt` were measured with `aquery` on a macOS runner.
