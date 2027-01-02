// Stands in for the SDK's `package:dev_compiler` in the reload compiler, which
// compiles for the VM only: the web compiler is large, and web devices stay on
// the SDK's own frontend server. It declares what `package:frontend_server`
// names, and refuses a build for the web.

import 'package:kernel/target/targets.dart' show Target;

/// Refuses a build for the web.
Never refuseWeb() => throw UnsupportedError(
  'The reload compiler of rules_dart does not compile for the web. '
  "Use the Dart SDK's own frontend server.",
);

/// Stands in for the compiler of one program.
abstract class Compiler {}

/// Stands in for the target of a build for the web.
class DevCompilerTarget implements Target {
  /// Refuses the build.
  DevCompilerTarget(Object flags) {
    refuseWeb();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => refuseWeb();
}

/// The module formats that the frontend server names.
enum ModuleFormat {
  /// The format of the development compiler.
  ddc,

  /// The same, with the libraries in bundles.
  ddcLibraryBundle,
}

/// Refuses the build.
ModuleFormat parseModuleFormat(String format) => refuseWeb();

/// Stands in for the compiler of a debugger's expressions.
class ExpressionCompiler {
  /// Refuses the expression.
  ExpressionCompiler(
    Object? options,
    Object? format,
    Object? errors,
    Object? incrementalCompiler,
    Object? compiler,
    Object? component,
  ) {
    refuseWeb();
  }

  /// Never reached: there is no instance.
  Future<String?> compileExpressionToJs(
    Object? libraryUri,
    Object? scriptUri,
    Object? line,
    Object? column,
    Object? scope,
    Object? expression,
  ) => refuseWeb();
}
