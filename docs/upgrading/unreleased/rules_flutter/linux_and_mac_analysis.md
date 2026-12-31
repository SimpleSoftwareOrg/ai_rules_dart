### iOS apps can be analysed with Linux and a Mac execution platform

**Who is affected:** Linux workspaces that analyse an iOS app with both `@platforms//host` and a macOS execution platform in `--extra_execution_platforms`.

**Before / after:** analysis used to stop with conflicting `DartQuietVm` and `DartPatchSnapshot` actions when the Flutter toolchain reached the Dart SDK repository on Linux while toolchain resolution chose the Mac. Now the Flutter-bundled Dart SDK and asset tool targets are pinned to their SDK's host platform, so their programs run on Linux and the remaining Apple steps stay on the Mac. Mixed builds are experimental and only their analysis is proven so far.

**What to do:** existing builds need no change. To try the analysis with both platforms on Linux, use a configuration that sets `--extra_execution_platforms=@platforms//host,@apple_support//platforms:macos_arm64` and run `bazel build --nobuild --ios_multi_cpus=arm64 -c opt //:app_device` (or `-c dbg //:app` for the simulator).
