### iOS apps can be analysed with Linux and a Mac execution platform

**Who is affected:** Linux workspaces that analyse an iOS app with both `@platforms//host` and a macOS execution platform in `--extra_execution_platforms`.

**Before / after:** analysis used to stop with conflicting `DartQuietVm` and `DartPatchSnapshot` actions when the Flutter toolchain reached the Dart SDK repository on Linux while toolchain resolution chose the Mac. Now the targets that run the programs of the Dart SDK bundled with Flutter (`dart_toolchain`, `module_compiler`, `assets_tool`) carry the constraints of the machine those programs are made for. Mixed builds are experimental and only their analysis is proven so far.

**What to do:** builds that choose their toolchains through Bazel need no change. Naming such a target of another machine by its label (`@..._darwin-arm64//:dart_toolchain` on Linux) now stops with "Unable to find an execution platform"; its steps could not run there before either. To try the analysis with both platforms on Linux, use a configuration that sets `--extra_execution_platforms=@platforms//host,@apple_support//platforms:macos_arm64` and run `bazel build --nobuild --ios_multi_cpus=arm64 -c opt //:app_device` (or `-c dbg //:app` for the simulator).
