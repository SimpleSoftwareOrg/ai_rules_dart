---
status: accepted
unenforceable: "No registered metric measures which kernel path a target takes."
---

# 0003. Modular test closures with fallback; apps gate modular compiles

## Decision

A `flutter_test` closure compiles each `DartInfo` dependency once, into a
`<name>.flutter.kmod` module, and links the modules. The aspect is
`flutter_kernel_module_aspect`
(`flutter/private/flutter_kernel_module.bzl:1-14`). When the closure is not
eligible, the test falls back to one whole-program compile
(`flutter/private/flutter_test.bzl:209-240`). Eligibility needs an enabled mode,
modular dependencies, consistent packages, no code assets, no
duplicate source and the same SDK (the test's own defines are the configuration
of its `deps`, so they do not count)
(`flutter/private/flutter_kernel_module.bzl:1135-1147`).

An application compiles its kernel through `flutter_compile_kernel`
(`flutter/private/common.bzl:979`). The standalone `flutter_kernel_target` and
`flutter_aot_target` call the same function. The modular path is taken only for
a non-AOT, non-profile compile with no native-assets manifest, recorded uses or
extra frontend flags (`_use_modular_kernel` in `flutter/private/common.bzl`);
defines, the flavor and `dart_defines` are the configuration of the `deps`, so
they keep the modular path. A registrant or staged agent is allowed only
for a debug `flutter_kernel_target` (no asset bundle) whose closure holds the SDK
`flutter` module (whose module always compiles with the constant registrant URI
define): the entry module then compiles the agent, the native agent and the
registrant under their constant URIs.
The entry module also compiles a generated `registrant_lookup.dart` that imports
`package:flutter/src/dart_plugin_registrant.dart`, the library the engine reads
the registrant's URI from before `main()`. Nothing else imports it, and the link
keeps only the kernels the entry's imports reach, so without that import the
engine finds no registrant and the app runs with no plugins and no debug agent.
Every other compile is whole-program, among them any define (attribute or
global), AOT, profile, web, a closure with no `flutter`, and `flutter_application`
that is not a plain debug build (see below).

A debug application compiles modular by default. The private flag
`//flutter/private:debug_modular_app` (default on, outside the documented
surface) controls it; the opt-out is
`--@rules_flutter//flutter/private:debug_modular_app=false`, which keeps the
whole-program compile exactly. #421 had turned the default off because the
linked kernel of a modular debug app failed to load in the VM
(`Invalid kernel binary: Contains at least two source entries that do not
agree`, `org-dartlang-sdk:///flutter/third_party/dart/sdk/lib/core/map.dart`):
the module strip emptied the text of the SDK source entries while the link kept
the platform dill's copies. rules_dart fixed the strip in #422, and the default
is back. `e2e/linux_example` runs a linked modular debug kernel through the SDK
`dart` VM so a regression fails on Linux CI. With the flag on, the warm
frontend_server worker route (`//flutter:incremental_kernel`) is not used. The
owner had chosen edit-time speed over clean-build cost on 2026-11-14: in the
iOS A/B an app-file edit ran at 0.39x and a body edit at 0.94x of the
whole-program wall time, a clean build at 1.81x. With the flag on, a
debug non-AOT `flutter_application` with no define of any kind
(attribute, global, define file, flavor), no native asset, no recorded use and
no widget-creation tracking links per-package modules like the debug
`flutter_kernel_target`: the module aspect on its `deps` registers nothing
unless the flag is on in a debug build, so every other application keeps its
single `FlutterKernelCompile`. The application's aspect names its outputs with
an `.app_debug` stem, so a library an application and a `flutter_test` (or
`flutter_kernel_target`) both reach in one debug configuration gets two module
sets with distinct paths instead of conflicting actions. The native-asset
condition reads the resolved asset list, not the always-present manifest file.
The aspect lives in `flutter/private/flutter_kernel_module.bzl` and the
selection in `flutter/private/common.bzl`.

A custom kernel built from `flutter_modular_test_kernel` or
`flutter_modular_app_kernel` has no fallback and fails instead
(`flutter/private/flutter_kernel_module.bzl:1302-1333`).

## Alternatives ruled out

- **Whole-program compiles for every test.** Each test binary recompiles every
  dependency. The `.flutter.kmod` split exists to avoid that.
- **Modular compiles for applications in every mode.** AOT, profile, registrant,
  native assets, defines and recorded uses need the whole-program inputs. The
  gate in `flutter/private/common.bzl:892-900` keeps them out of the modular
  path.
- **A silent fallback in custom kernels.** A user who wrote a custom kernel
  would get a different compile without being told. Failing is the chosen
  behaviour.

## Consequence

A new kernel input such as a define, a registrant or a native asset must be
added to the eligibility conditions in both
`flutter/private/flutter_kernel_module.bzl` and `flutter/private/common.bzl`. An
input that is missing from them takes the modular path without the input.

## Amendment (T27): one debug path

A debug kernel is always modules and a link, for `flutter_test`, debug
`flutter_application`, `flutter_kernel_target` and debug
`flutter_aot_target` alike. The private flag
`//flutter/private:debug_modular_app`, `//flutter:incremental_kernel`, its
`incr_fkc_worker` and `//flutter:dev_incremental_serialization` are deleted.
The native-assets manifest rides the entry module, `--track-widget-creation`
is a module configuration, and a shape that cannot be modular (another
front-end flag, a registrant whose closure has no `flutter`, a dependency without
a module, a Flutter toolchain whose Dart SDK has no module compiler) fails at
analysis, naming the target and the reason. A program whose closure holds no
`flutter` package stages no debug agent, which imports `flutter`. AOT,
profile and release keep the whole-program compile.

## Amendment: app and test modules stay apart (superseded by #780 below)

A debug `flutter_application` and a `flutter_test` previously compiled separate
kernel modules for the same library (decided in #198). That decision looked only
at sharing when `track_widget_creation = False` and left the two apart because of
three differences:

- With `track_widget_creation = True`, the default, the application passed
  `--track-widget-creation` and the test aspect did not, so the compiler flags
  differed.
- Under default flags the tests built in `fastbuild` and the application in
  `dbg`, so every output path differed.
- The application compiled with `record_env = True` (adding `--output-env-record`
  and the `.env` and `.unused_inputs` outputs), while the test aspect recorded
  nothing.

## Amendment (#780): one set of compiled modules for `flutter_test` and debug applications

A `flutter_test` with `track_widget_creation = True` and a debug
`flutter_application` share one set of compiled kernel modules
(`<name>.app_debug.tracked.flutter.kmod`). Stock `flutter test` enables
`--track-widget-creation` by default (`usesTrackWidgetCreation` in
`flutter_tools/lib/src/commands/test.dart`), so tracked test modules match stock
Flutter behaviour and remove the compiler-flag split. Tracking changes what a
test sees (widget error texts name creation locations, and `const` widgets
created at different places are no longer identical), so before 1.16.0 it was
opt-in. Since then it is the default (#1306), and
`//flutter:test_track_widget_creation` turns it off. A release has the
`package:flutter` of both ready-made, in two archives. An untracked test
compiles its modules as before, `<name>.flutter.kmod` on `deps`, and
configures its closure once.

- **One module configuration: that of a plain `bazel test`.**
  `app_modules_transition` (in a debug build) and `test_modules_transition` both
  normalize the module platform (`_module_platform`: host platform for
  Apple/Android, `dynamic_mode = "default"` for Android), set `compilation_mode`
  to `fastbuild`, and set back what no module reads and an edge above may have set
  (`vm_product`, `plugins_from_model`). So in a plain build a tracked test's `deps` and
  `module_deps` are one configuration, and the debug application takes the
  modules from there. The mark is on the other side: a profile or release
  application, and such a Linux `flutter_integration_test`, turns the private
  `debug_modules` setting off, and `flutter_app_kernel_module_aspect` then
  registers no module.
- **The mode is fixed, whatever `-c` the command line has.** Then the app of
  `flutter_ios_simulator_debug_app`, one with `variant = "debug"` and one built
  with `-c dbg` all take the modules of a plain `bazel test`. Rejected: modules
  in the command line's mode. A rule that makes a debug build by itself sets
  `-c dbg`, so the command line's mode would have to come down to `module_deps`
  through every target of the application, as a setting. The Runner and the pods
  would have it too, and be built again at every change of `-c`. The price of the
  fixed mode: with `-c dbg` on the command line a tracked test configures its
  dependencies twice, and a library with a `select()` on the mode compiles for
  another branch than its assets and native code, which the application warns of.
- **`ios_multi_cpus` is the command line's.** `flutter_ios_simulator_debug_app`
  sets it to `sim_arm64`, `flutter_ios_device_debug_app` to `arm64`, and each
  says in the private `ios_multi_cpus_replaced` setting whether that was another
  value; then `app_modules_transition` empties it. Rejected: to empty it on both edges in every build. Bazel names a folder
  by the options that differ from the command line's, so an app for a device,
  with `--ios_multi_cpus=arm64`, would have a folder for its modules that no
  plain `bazel test` has. Rejected as well: a setting that holds the replaced
  value. The whole app has it, so the Runner and the pods would be built again
  at a change between no option and `arm64`. The price: with
  `--ios_multi_cpus=arm64` the simulator app shares no module with the tests of
  that command, as before, and its own Dart code compiles again whenever that
  option comes or goes. The same holds for the phone's app with
  `--ios_multi_cpus=sim_arm64`. `module_select_test` lists every option that a
  `select()` can name and that is set back.
- **Native code of plugins.** In that configuration the module edge analyses the
  native libraries of plugins for the host, which it did not before, and builds
  none of them. On a Mac that includes every plugin's macOS side, so analysis of
  a side that cannot be built passes (`flutter_apple_plugin_refused`), and
  without Xcode there is none (`macos_without_xcode`).
- **An edge of its own for the modules of a `flutter_test`.**
  `_flutter_test_initializer` sets one of two attributes to `deps`:
  `module_deps` when `track_widget_creation = True`, with
  `test_modules_transition` and `flutter_app_kernel_module_aspect` (the entry
  module then compiles with `--track-widget-creation`), else
  `untracked_module_deps`, with `defines_transition` and
  `flutter_kernel_module_aspect`. The other one stays empty: both aspects over
  one closure would analyse every module twice, on each build that configures
  the workspace again. `deps` has `defines_transition` and
  `LAYERING_CHECK_ASPECT`.
- **One setting for the tests that do not say.** For a test without
  `track_widget_creation` each edge is a `select()` on
  `//flutter:test_track_widget_creation`, so one edge is still empty. The
  aspect's parameter takes no `select()`, and needs none: it is an attribute of
  its own, `tracks_modules`, always True on `module_deps`. A `select()` takes no
  other one inside, so where the test's `deps` hold one, the `flutter_test`
  macro declares a private `flutter_test_deps` target with them, which the
  edges name and the aspects see through. Rejected: both edges full for such a
  test (its closure analysed twice, also with the flag off), and an edge
  computed from `deps`, which Bazel refuses above 64 combinations of the
  branches, so that a package that loaded before would not.
- **Sharing and isolation.** A tracked `flutter_test` without `defines` shares every
  dependency `.kmod` and `.koutline` action with a debug `flutter_application`
  (including flavored or define-bearing applications when
  `//flutter:share_flavour_modules` is enabled). A `flutter_test` with
  `defines` of its own still isolates its `module_deps` configuration via
  `test_modules_transition` and compiles its closure with those defines.
- **A `select()` on the platform.** The shared modules of an Android, iOS or
  macOS application compile for the machine that builds, so a library whose
  `srcs` or `deps` are a `select()` on the platform would be the wrong one
  (#1875). `module_branches_aspect` marks each library on `deps` and on
  `module_deps`, and where the marks differ the application looks for the
  reason: a library whose sources or packages differ, or a rule that generates
  Dart code and is given other attributes. Both edges have `debug_modules`, so a
  library that a user's transition builds in another mode is marked on both.
  What it finds is a warning, never an error: analysis sees names and not
  imports, so a file that one branch has and nobody imports differs too, and a
  build that is right must not stop.
  `//flutter:share_platform_modules` set to false keeps the application's own
  platform and mode on `module_deps`.
- **Custom and non-app modular rules.** `flutter_kernel_target`,
  `flutter_aot_target`, `flutter_web_bundle`, and the public
  `FLUTTER_MODULAR_KERNEL_ATTRS` (`flutter_kernel_module_aspect`) keep their
  `<name>.flutter.kmod` stem so their modules never collide with `.app_debug`
  modules in the same configuration. The Linux `flutter_integration_test` uses
  `flutter_app_kernel_module_aspect` on its `deps` in the command line's
  configuration (`-c dbg`), so its modules are not shared with the
  application's `fastbuild` modules.

Rejected: Bazel's experimental output-path mapping, because it is experimental
and would leave `flutter_test` untracked.

Tradeoffs: a tracked test sees widget creation locations in widget error texts
(matching stock `flutter test`), which is why it is opt-in in 1.x; and a
tracked test configures its closure twice, once on `deps` and once on
`module_deps`.
