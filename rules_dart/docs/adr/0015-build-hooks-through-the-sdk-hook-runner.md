---
status: accepted
unenforceable: "No registered gate metric checks build hook execution; the build_hooks e2e workspaces of rules_dart and rules_flutter and the hook analysis tests cover it"
---

# 0015. A package's own build hook runs through the SDK's hook runner

Source: `docs/ARCHITECTURE.md`, Design Decision 13.

## Context

Packages with native code ship `hook/build.dart` (and `hook/link.dart`). A
stock build runs them with `package:hooks_runner` and puts the code assets
they report into the program's native-assets mapping. The rules used to run
none: a hand-written replacement per package (`//dart/ext/sqlite3`,
`//dart/ext/webcrypto`, the registry) stood in for a few, and any other
package with a hook failed the build or was declared away with
`ignore_hooks`.

## Decision

- Each package's build hook runs in one action (`DartBuildHook`) per package
  and target configuration, through `package:hooks_runner` at the version the
  SDK uses, pinned in the runner's own lock. Nothing of the hook protocol is
  re-implemented. The hook's own compile is a separate cached action
  (`DartHookCompile`).
- The action runs sandboxed and offline (`block-network`), with no `HOME` and
  an empty `PATH`, and its inputs are the package's own files, the files named
  in `hook_data`, and the C toolchain Bazel resolved for the target, passed in
  the hook input (small wrappers make a non-NDK toolchain's tools look like
  the `clang`, `ar` and `ld` that `package:native_toolchain_c` recognises).
- A hook gets its own `hooks.user_defines.<package>` slice of the workspace
  pubspec, as JSON, so an edit elsewhere in the pubspec reruns no hook.
- A hook that downloads fails with a message naming the package and the
  remedies. `hook_network` on the lock tag lets that one action use the
  network (`requires-network`). Bazel cannot enforce `block-network` on
  Windows; there the hook gets a proxy that refuses every connection, which
  fails an ordinary download and stops nothing that ignores it.
- An app's or test's manifest (`native_assets.yaml`) and the bundle of its
  libraries come from one `DartNativeAssets` action over the closure's hook
  outputs and `dart_code_asset`s, written with `package:hooks_runner`'s own
  `KernelAssets`.
- Link hooks run through the same runner, where an app links
  (`dart_link_hook`).

## Alternatives ruled out

- Hand-written replacements per package: they cover only the packages someone
  wrote one for, and drift from the package's own hook.
- One action running every hook of the closure: any change would rerun all.
- Giving hooks the network by default.

## Consequences

- Build hooks run with linking disabled, so a code asset is never routed to a
  link hook.
- A package that is a member of a merged pub dependency cycle has no library
  of its own to run its hook in, and a binary reaching it fails.
- Cross-hook assets (`assetsForBuild`) are not passed between hooks.
- A hook that needs a tool the C toolchain does not provide (CMake, cargo)
  fails in its own action, naming what it lacks.
- On a macOS host, hooks run for macOS targets (since 1.0.0, #424): the
  generated compiler, archiver and linker export the Apple toolchain's
  environment, and the hook action carries its Xcode version in its own
  environment, so Bazel gives it that Xcode's `DEVELOPER_DIR` and `SDKROOT`
  (as for its own Apple actions) and the version is part of the action key.
  A library a hook links names itself `@rpath/<file name>` unless the hook
  chose a relative name (`@loader_path/...`), so two runs give the same
  file, and is built for the lowest OS of the app above it
  (`--macos_minimum_os`, `--ios_minimum_os`, read through a transition). A
  hook library that needs a newer OS than the app's explicit minimum fails
  the build, naming the package, unless `dart_hook_minimum_os_check` is off
  (#426). A Flutter macOS app carries the libraries in
  `Contents/Frameworks` (since 1.0.0, #427): its manifest action copies every
  bundled library into one directory, as for Linux, and fails, naming both
  packages, when two different libraries have one file name; rules_flutter
  copies that directory into the app, and rules_apple signs it. objective_c's
  own hook builds its library there (since 1.0.0, #427).
- For the iOS simulator hooks run too (since 1.0.0, #429): the hook gets the
  SDK the C toolchain links for (`target_gnu_system_name` ending in
  `-simulator`), not one guessed from the CPU. A Flutter iOS app embeds every
  library as `Frameworks/<name>.framework`. A `dart_code_asset`'s library is a
  File known at analysis and goes through rules_apple's framework import, as
  before. A hook's libraries are named only in its `assets.json`, after the
  action, and rules_apple groups imported framework files by a
  `<name>.framework` path known at analysis, so they cannot go through the
  import. Two ways were weighed: (A) declare the library names before the
  build (in the pub hub or an attribute) and check them against `assets.json`,
  or (B) build one tree, the app's `Frameworks` directory with a framework per
  library, and copy it to the app root through `structured_resources` (an
  `ios_application` has no `additional_contents`), as the split debug assets
  go. B was taken: no name has to be declared, nobody can know them before
  the hook runs, and the tree merges with the imported frameworks into one
  `Frameworks`, which rules_apple signs as a whole (it signs every entry of
  `Frameworks`, imported or not, for a device and for a signed simulator
  build); each library keeps the hook's own platform and lowest OS, gets the
  install name `@rpath/<name>.framework/<name>` and an Info.plist, and its
  linker signature is recomputed, which is what a debug simulator app (not
  signed by rules_apple) loads. The manifest action copies only the hook
  libraries into its directory there (`--bundle-hook-libraries-only`) and
  checks the framework names of both kinds together, naming both packages on
  a clash; the tree action checks them against `native_deps` libraries. The
  cost of B: nothing in the framework import carries the tree, so a
  hand-written `ios_application` that does not copy it would build and fail
  only when a library loads. A validation (`check-hook-frameworks`) fails
  that build instead, naming the libraries, unless the target says
  `hook_frameworks_embedded = True` (`flutter_ios_app` does). A
  static library a hook returns fails the manifest action, naming the package.
  Signed device builds with hook frameworks wait for device hooks (#430);
  until then the device SDK refuses the hook, so B is unproven there.
- For an iOS device (`iphoneos`) build hooks do not run yet, and link hooks do
  not run for iOS at all: those actions fail, naming the package
  (`_REFUSED_HOOK_SDKS`, `_REFUSED_LINK_HOOK_OSES` in `build_hooks.bzl`).
  `sqlite3` and `webcrypto` keep their Bazel replacements on macOS and iOS
  (`//dart/private:apple_hook_replacements.bzl`), and `objective_c` keeps
  rules_flutter's `ext/objective_c` on iOS.
