# ios_spm_model

An iOS app with `firebase_core` 5.1.0 and `firebase_messaging` 17.0.1, built through
`flutter_ios_app` with the plugins' SwiftPM packages taken from `swiftpm_model.json`
(slice 6 of `../../docs/swiftpm-model.md`).

- `swiftpm_model.json` is what `bazel run //:swiftpm_pin` writes (needs `flutter pub get` and a
  Swift toolchain). `bazel run //:swiftpm_pin -- --check` needs `flutter pub get` (it reads the
  gitignored `.flutter-plugins-dependencies`) but no Swift toolchain.
- `MODULE.bazel` gives the hub the model (`flutter.pub(swiftpm_model = "//:swiftpm_model.json")`): it declares
  the packages' repositories and derives what was `swift_package_product_deps`, one label per product the
  plugins name. The app builds the same 2,384 actions as with the map written by hand. It also gives
  `firebase_messaging` the two `cSettings` defines of its own target (`ios_plugin_defines`): the reader of a
  plugin's manifest reads them for the plugin's other targets, not for the primary one.

## What `e2e.yaml` shows

`bazel build //:app -c dbg --ios_multi_cpus=sim_arm64`, then, on a Mac:

| Command | Shows |
|---|---|
| `bazel run //:check_app -- symbols` | `FirebaseCore`'s symbols are in the binary, both plugins' `register` are, the runner's registrant names both |
| `bazel run //:check_app -- bundles` | the app holds the bundles of stock's app (`../ios_spm/expected_description.txt`) for the packages both have, `<package name>_<target>.bundle`, and the same privacy manifest in each (15) |
| `bazel run //:check_app -- start` | the app boots on the simulator, FirebaseCore logs what its plugin's registration asks of it (waits up to 10 minutes for the line, and ends when it is there), and the app is still running 10 seconds later |
| `bazel run //:check_app -- closure` | every compile, archive and link action of the packages belongs to a target the plugins reach (16 targets of 5 packages) |
| `bazel run //:check_app -- actions` | the action count of each mnemonic is within `actions_budget.txt` |
| the `same build again` command | the same build again: 1 action (the first build of the spec ran in an empty output base) |
| the `fresh` command | a build from an empty output base, then the same build again: 0 actions |
| `bazel build -c opt --ios_multi_cpus=arm64 //:app_device` (`e2e_nightly.yaml`) | the app builds for a device in release, unsigned (an empty stand-in profile, as `e2e/ios_pods`) |
| the `Flutter 3.50.1` command (`e2e_nightly.yaml`) | the app builds on Flutter 3.50.1 with the same model and the lock 3.50.1 writes (`line_3_50/pubspec.lock`: the same plugins, plus `listen`); it edits `MODULE.bazel`, so it comes last |

The spec builds the app from nothing once (its second command, `check_app -- build`). Every build that
starts from a new output base after it takes its actions from a disk cache that build filled
(`<tmp>/swiftpm_disk_cache`, in the run's temporary folder), so a cold build is not paid four times;
`edit` and `package` count only the actions that ran, not the cache hits.

The commands after `bazel run //:check_app -- actions` in `e2e.yaml` run `//tests/swiftpm_actions:actions_check`
(slice 8): an edit of a plugin's Swift file and new sources of one package
rerun only what depends on them, the action count of each mnemonic is at most 5 % above its first measurement (an upper bound),
the app from two directories has equal action keys and no host text, no package compile is kept from the
remote cache, and an app without a model has the action count it had on `main`.
