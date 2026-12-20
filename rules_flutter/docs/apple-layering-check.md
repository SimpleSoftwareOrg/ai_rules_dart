# apple_support's layering check and `APPLE_SUPPORT_LAYERING_CHECK_BETA`

On macOS, the C, C++ and Objective-C toolchain comes from
[apple_support](https://github.com/bazelbuild/apple_support). That toolchain can enforce Bazel's `layering_check`: a
C-family file may include only headers of its own target and of its direct `deps`.
From apple_support 2.5.0 on, the check is available by default, and the variable below at `0` takes it away.

## When the check runs

The toolchain defines the `layering_check` feature but does not turn it on. A target is checked only when it, its
package (`package(features = ["layering_check"])`) or the command line (`--features=layering_check`) asks for it.

- **Our own targets:** no package in rules_flutter or rules_dart asks for it, so none of the code here is checked.
- **Third-party code:** some modules turn it on for their own packages. abseil-cpp, for example, is built in the exec
  configuration for the toolchain's own tools. A first iOS build of `e2e/ios_path_plugin` has 294 such compiles.

## The variable

`--repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0` makes apple_support write a toolchain without the check: the
`layering_check` feature still exists but does nothing, and the SDK's module map is not generated. What it saves, how
to set it, and what it costs (the check stops working on macOS, silently, also where a package asked for it) are in
[A faster first build without a cache](ios-build-cache.md#a-faster-first-build-without-a-cache).

## Our Objective-C plugin targets and `layering_check`

`flutter_apple_plugin_library`, `flutter_apple_plugin_objc_library` and the pods of `flutter_ios_plugin_pods` create
Objective-C targets in your own package. Those targets compile with Clang modules (`enable_modules = True`) and opt
out of `layering_check` with `features = ["-layering_check"]`.

That lets a package enable `package(features = ["layering_check"])` for your own C and C++ targets (`cc_library`)
while skipping those generated Objective-C plugin targets. Opting out is necessary because Clang modules together with
apple_support's layering module map fail inside the SDK's own headers:
- The feature adds apple_support's module map of the whole SDK (about 10 MB) and `-fmodules-strict-decluse`.
- With Clang modules on, each compile then builds the SDK's modules under that check, inside its own sandbox, so no
  compile reuses the work of another.
- That build fails on the SDK's own headers, for example "module Foundation does not directly depend on a module
  exporting 'CoreFoundation/CoreFoundation.h'".

Measured before the opt-out on this repository's Mac mini (Xcode 27.3, apple_support 2.10.1): the one `.m` file of
`e2e/plugin_example/mixed_plugin` ran for 1650 s and then failed that way. Without the feature it compiles in under a
second. A plain `objc_library` with `enable_modules = True` that imports Foundation was still compiling after 600 s
when we stopped it, so this is not specific to our rules. The same library without modules builds in 2 s with the
check on. (Live macOS timing verification of the opt-out under `package(features = ["layering_check"])` awaits a macOS
CI run, `#898`.)

## What this repository does

- **CI:** seven macOS jobs set the variable to `0` in their `~/.bazelrc`, for pushes, pull requests, nightlies and
  dispatches alike:
  - Dart CI `apple-hooks` and `mac-smoke`;
  - Flutter CI `apple-hooks`, `e2e-macos-apple` and `e2e-macos-toolchain`;
  - Dart Full `test-macos`;
  - Flutter Full `e2e-macos`.

  No package of ours turns the check on. At the default, these jobs would only check abseil-cpp, which is built for
  the toolchain's tools. At `0`, they skip that work and the SDK's module map, which is why CI uses it.
- **Jobs that keep the default:** the release jobs (none of them runs on macOS), `prebuilt-tools.yaml` and
  `flutter-perf-macos.yaml`.
- **No CI job builds Objective-C plugin targets with `package(features = ["layering_check"])` on macOS yet.**
  `//flutter/tests/apple_layering_fixture` checks the package feature state at analysis time, while the macOS CI jobs
  above set `APPLE_SUPPORT_LAYERING_CHECK_BETA=0`; live macOS Xcode timing verification is pending (`#898`).
