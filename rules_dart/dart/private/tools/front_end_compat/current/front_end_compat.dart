/// The module compiler's calls into the front end whose API differs by Dart
/// SDK line, for Dart 3.14 and later.
///
/// The module compiler imports this file as
/// `package:front_end_compat/front_end_compat.dart`. Its build maps that
/// package to the directory of the SDK line it compiles for
/// (`FRONT_END_COMPAT` in `//dart/private:module_compiler_versions.bzl`):
/// this one, `../sdk_3_13` for Dart 3.13, or `../sdk_3_12` for Dart 3.12. All
/// directories declare the same names with the same meaning.
library;

import 'package:_fe_analyzer_shared/src/parser/listener.dart' show Listener;
import 'package:_fe_analyzer_shared/src/scanner/token.dart' show Token;
import 'package:kernel/ast.dart';
import 'package:kernel/clone.dart' show CloneVisitorNotMembers;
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
  final NamedParameterList all = function.namedParameters;
  if (!all.any((parameter) => parameter.parameterName == name)) return null;
  function.namedParameters = NamedParameterList.from([
    for (final parameter in all)
      if (parameter.parameterName != name) parameter,
  ]);
  return () => function.namedParameters = all;
}

/// Copies the default values of [function]'s parameters as they are now.
/// Returns null when all are literals; otherwise what puts the copies in the
/// place of the values the parameters have then, and returns what undoes it.
void Function() Function()? copyDefaultValues(FunctionNode function) {
  final copies = <FunctionParameter, Expression>{};
  for (final FunctionParameter parameter in [
    ...function.positionalParameters,
    ...function.namedParameters,
  ]) {
    final Expression? value = parameter.initializer;
    if (value == null || value is BasicLiteral || value is ConstantExpression) {
      continue;
    }
    copies[parameter] = CloneVisitorNotMembers().cloneInContext(value)
      ..parent = parameter;
  }
  if (copies.isEmpty) return null;
  return () {
    final values = <FunctionParameter, Expression?>{};
    copies.forEach((parameter, copy) {
      values[parameter] = parameter.initializer;
      parameter.initializer = copy;
    });
    return () => values.forEach((parameter, value) {
      parameter.initializer = value;
    });
  };
}

/// A listener told when an `import` directive ends.
mixin ImportEndListener on Listener {
  /// Called at the end of each `import` directive.
  void importEnded();

  @override
  void endImport(Token importKeyword, Token? semicolon) => importEnded();
}

final TypeParameterList _emptyClassTypeParameters = dummyClass.typeParameters;
final TypeParameterList _emptyExtensionTypeParameters =
    dummyExtensionTypeDeclaration.typeParameters;

/// Verifies kernel dummy type-parameter lists start empty on Dart 3.14+.
void initKernelDummyTypeParameters() {
  if (_emptyClassTypeParameters.isNotEmpty ||
      _emptyExtensionTypeParameters.isNotEmpty) {
    throw StateError('Expected empty kernel dummy parameter lists at startup');
  }
}

/// Resets [cls]'s type-parameter list back to the empty dummy instance.
void resetClassTypeParameters(Class cls) {
  if (!identical(cls.typeParameters, _emptyClassTypeParameters)) {
    cls.typeParameters = _emptyClassTypeParameters;
  }
}

/// Resets [ext]'s type-parameter list back to the empty dummy instance.
void resetExtensionTypeParameters(ExtensionTypeDeclaration ext) {
  if (!identical(ext.typeParameters, _emptyExtensionTypeParameters)) {
    ext.typeParameters = _emptyExtensionTypeParameters;
  }
}

/// Populates [target] and [extTarget]'s type-parameter lists from [source]
/// in tests.
void setDummyClassTypeParametersForTest(
  Class target,
  ExtensionTypeDeclaration extTarget,
  Class source,
) {
  target.typeParameters = source.typeParameters;
  extTarget.typeParameters = source.typeParameters;
}

/// Clears Dart 3.13+ scope and capture references on [function].
void resetFunctionNodeScopes(FunctionNode function) {
  function.scope = null;
  function.capturedContexts = null;
  function.thisVariable = null;
}
