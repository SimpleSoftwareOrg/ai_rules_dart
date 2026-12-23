/// The module compiler's calls into the front end whose API differs by Dart
/// SDK line, for Dart 3.13.
///
/// The module compiler imports this file as
/// `package:front_end_compat/front_end_compat.dart`. Its build maps that
/// package to the directory of the SDK line it compiles for
/// (`FRONT_END_COMPAT` in `//dart/private:module_compiler_versions.bzl`). All
/// variants declare the same names with the same meaning.
library;

import 'package:_fe_analyzer_shared/src/parser/listener.dart' show Listener;
import 'package:_fe_analyzer_shared/src/scanner/token.dart' show Token;
import 'package:kernel/ast.dart';
import 'package:kernel/target/targets.dart';

/// The flags of a target that tracks widget creation locations when
/// [trackWidgetCreation] is set.
TargetFlags targetFlags({required bool trackWidgetCreation}) =>
    TargetFlags(trackCreationLocations: trackWidgetCreation);

/// Makes [target] modularly compatible with [other].
void adoptModularCompatibility(Target target, Target other) =>
    target.updateModularCompatibilityAs(other);

/// Whether a parameter of [function] declares a default value.
bool declaresDefaultValue(FunctionNode function) => [
  ...function.positionalParameters,
  ...function.namedParameters,
].any((FunctionParameter parameter) => parameter.initializer != null);

/// Takes the named parameter [name] off [function]. Returns what puts it back,
/// or null when [function] has none.
void Function()? hideNamedParameter(FunctionNode function, String name) {
  final List<NamedParameter> all = function.namedParameters;
  if (!all.any((parameter) => parameter.parameterName == name)) return null;
  function.namedParameters = [
    for (final parameter in all)
      if (parameter.parameterName != name) parameter,
  ];
  return () => function.namedParameters = all;
}

/// A listener told when an `import` directive ends.
mixin ImportEndListener on Listener {
  /// Called at the end of each `import` directive.
  void importEnded();

  @override
  void endImport(Token importKeyword, Token? semicolon) => importEnded();
}

/// Verifies kernel dummy type-parameter lists start empty on Dart 3.13.
void initKernelDummyTypeParameters() {
  if (dummyClass.typeParameters.isNotEmpty ||
      dummyExtensionTypeDeclaration.typeParameters.isNotEmpty) {
    throw StateError('Expected empty kernel dummy parameter lists at startup');
  }
}

/// Clears [cls]'s type-parameter list when non-empty.
void resetClassTypeParameters(Class cls) {
  if (cls.typeParameters.isNotEmpty) cls.typeParameters.clear();
}

/// Clears [ext]'s type-parameter list when non-empty.
void resetExtensionTypeParameters(ExtensionTypeDeclaration ext) {
  if (ext.typeParameters.isNotEmpty) ext.typeParameters.clear();
}

/// Populates [target] and [extTarget]'s type-parameter lists from [source]
/// in tests.
void setDummyClassTypeParametersForTest(
  Class target,
  ExtensionTypeDeclaration extTarget,
  Class source,
) {
  target.typeParameters.addAll(source.typeParameters);
  extTarget.typeParameters.addAll(source.typeParameters);
}

/// Clears Dart 3.13 scope and capture references on [function].
void resetFunctionNodeScopes(FunctionNode function) {
  function.scope = null;
  function.capturedContexts = null;
  function.thisVariable = null;
}
