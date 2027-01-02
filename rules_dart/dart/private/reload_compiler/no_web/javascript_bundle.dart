// Takes the place of `lib/src/javascript_bundle.dart` of the SDK's
// `package:frontend_server` in the reload compiler, which compiles for the VM
// only (see `dev_compiler.dart` beside it).
import 'package:dev_compiler/dev_compiler.dart';

/// Stands in for the writer of JavaScript bundles.
class IncrementalJavaScriptBundler {
  /// Refuses the build.
  IncrementalJavaScriptBundler(
    Object? fileSystem,
    Object? loadedLibraries,
    Object? fileSystemScheme, {
    Object? useDebuggerModuleNames,
    Object? emitDebugMetadata,
    Object? useStronglyConnectedComponents,
    Object? moduleFormat,
    Object? canaryFeatures,
    Object? extraDdcOptions,
  }) {
    refuseWeb();
  }

  /// Never reached: there is no instance.
  Future<void> initialize(Object? a, Object? b, Object? c) => refuseWeb();

  /// Never reached: there is no instance.
  Future<void> invalidate(
    Object? a,
    Object? b,
    Object? c,
    Object? d, {
    Object? recompileRestart,
  }) => refuseWeb();

  /// Never reached: there is no instance.
  Future<Map<String, Compiler>> compile(
    Object? a,
    Object? b,
    Object? c,
    Object? d,
    Object? e,
    Object? f,
    Object? g,
    Object? h,
  ) => refuseWeb();
}
