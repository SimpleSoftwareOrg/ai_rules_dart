### `flutter_ios_simulator_debug_app` compiles Dart without `ios_multi_cpus`

**Who is affected:** apps of `flutter_ios_simulator_debug_app` over a Dart library whose `srcs`, `deps` or other
attributes are a `select()` on `ios_multi_cpus`.

**Before / after:** the rule sets `ios_multi_cpus` to `sim_arm64`, and the library took that branch. It now takes the
branch of a plain `bazel test`, so that the app and the tests share their modules, and the first build of the app prints
a warning that names the library. With `--ios_multi_cpus=sim_arm64` on the command line nothing changes. Native code,
plugins and assets are built for the simulator as before.

**What to do:** if the app needs the `sim_arm64` branch, put
`common --@rules_flutter//flutter:share_platform_modules=false` into `.bazelrc`.
