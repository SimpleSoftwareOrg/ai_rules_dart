# apple_support's layering check and `APPLE_SUPPORT_LAYERING_CHECK_BETA`

On macOS, the C, C++ and Objective-C toolchain comes from
[apple_support](https://github.com/bazelbuild/apple_support). That toolchain can enforce Bazel's `layering_check`: a
C-family file may include only headers of its own target and of its direct `deps`.
- apple_support 1.17 to 2.4 offer the check only when the variable below is `1`.
- From 2.5.0 on, the check is available by default, and `0` takes it away.

The workspaces in this repository resolve 2.9.1 or later; `e2e/repro_canary` resolves 2.5.2.

## When the check runs

The toolchain defines the `layering_check` feature but does not turn it on. A target is checked only when it, its
package (`package(features = ["layering_check"])`) or the command line (`--features=layering_check`) asks for it.

- **Our own targets:** no package in rules_flutter or rules_dart asks for it, so none of the code here is checked.
- **Third-party code:** some modules turn it on for their own packages. abseil-cpp, for example, is built in the exec
  configuration for the toolchain's own tools. A first iOS build of `e2e/ios_path_plugin` has 294 such compiles.

## The variable

`--repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0` makes apple_support write a toolchain without the check:

- The `layering_check` feature still exists but does nothing.
- The module map of the SDK's headers, which the check needs, is not generated.

The build gets faster: fewer actions on a first build, and C-family compiles that do not load that module map.

**It silently turns `layering_check` off everywhere, including in packages that asked for it.** A missing dependency
that the check would report then builds without a word. We tried this with a `cc_library` that includes a header of a
dependency's dependency:

- by default, without the feature: it builds;
- by default, with `--features=layering_check`: it fails with "does not depend on a module exporting";
- with the variable at `0`, with the feature: it builds.

We do not recommend the variable. If your packages, or packages you depend on, turn `layering_check` on, setting it
removes that check.

## Our Objective-C plugin targets and `layering_check`

`flutter_apple_plugin_library`, `flutter_apple_plugin_objc_library` and the pods of `flutter_ios_plugin_pods` create
Objective-C targets in your own package. Those targets compile with Clang modules (`enable_modules = True`).

Do not turn `layering_check` on in a package that holds these targets. Today such a package does not build:
- The feature adds apple_support's module map of the whole SDK (about 10 MB) and `-fmodules-strict-decluse`.
- With Clang modules on, each compile then builds the SDK's modules under that check, inside its own sandbox, so no
  compile reuses the work of another.
- That build fails on the SDK's own headers, for example "module Foundation does not directly depend on a module
  exporting 'CoreFoundation/CoreFoundation.h'".

On this repository's Mac mini (Xcode 27.3, apple_support 2.10.1), the one `.m` file of
`e2e/plugin_example/mixed_plugin` ran for 1650 s and then failed that way. Without the feature it compiles in under a
second. A plain `objc_library` with `enable_modules = True` that imports Foundation was still compiling after 600 s
when we stopped it, so this is not specific to our rules. The same library without modules builds in 2 s with the
check on.

Packages without these targets can turn the check on as usual. #898 tracks letting our targets opt out of it.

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
- **No CI job builds our plugin targets with `layering_check` on.** As the section above explains, they do not build
  that way today.
