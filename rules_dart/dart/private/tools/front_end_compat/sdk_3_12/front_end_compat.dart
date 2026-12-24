/// The module compiler's calls into the front end whose API differs by Dart
/// SDK line, for Dart 3.12: the same names as `../current`, with 3.12's
/// front end under them.
///
/// - `TargetFlags` names the widget creation flag `trackWidgetCreation`.
/// - `Target` has no modular compatibility to update. In 3.13 the method is
///   a no-op that neither the VM nor the Flutter target overrides, so doing
///   nothing here is the same.
/// - A function's parameters are `VariableDeclaration`s, not
///   `FunctionParameter`s.
/// - `Listener.endImport` takes the `augment` token between the keyword and
///   the semicolon.
library;

import 'package:_fe_analyzer_shared/src/parser/listener.dart' show Listener;
import 'package:_fe_analyzer_shared/src/scanner/token.dart' show Token;
import 'package:kernel/ast.dart';
import 'package:kernel/clone.dart' show CloneVisitorNotMembers;
import 'package:kernel/target/targets.dart';

/// The flags of a target that tracks widget creation locations when
/// [trackWidgetCreation] is set.
TargetFlags targetFlags({required bool trackWidgetCreation}) =>
    TargetFlags(trackWidgetCreation: trackWidgetCreation);

/// Makes [target] modularly compatible with [other]: Dart 3.12 keeps no such
/// state, so there is nothing to do.
void adoptModularCompatibility(Target target, Target other) {}

/// Whether a parameter of [function] declares a default value.
bool declaresDefaultValue(FunctionNode function) => [
  ...function.positionalParameters,
  ...function.namedParameters,
].any((VariableDeclaration parameter) => parameter.initializer != null);

/// Takes the named parameter [name] off [function]. Returns what puts it back,
/// or null when [function] has none.
void Function()? hideNamedParameter(FunctionNode function, String name) {
  final List<VariableDeclaration> all = function.namedParameters;
  if (!all.any((parameter) => parameter.name == name)) return null;
  function.namedParameters = [
    for (final parameter in all)
      if (parameter.name != name) parameter,
  ];
  return () => function.namedParameters = all;
}

/// Copies the default values of [function]'s parameters as they are now.
/// Returns null when all are literals; otherwise what puts the copies in the
/// place of the values the parameters have then, and returns what undoes it.
void Function() Function()? copyDefaultValues(FunctionNode function) {
  final copies = <VariableDeclaration, Expression>{};
  for (final VariableDeclaration parameter in [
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
    final values = <VariableDeclaration, Expression?>{};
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
  void endImport(Token importKeyword, Token? augmentToken, Token? semicolon) =>
      importEnded();
}

/// Verifies kernel dummy type-parameter lists start empty on Dart 3.12.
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

/// Clears scope references on [function]: Dart 3.12.2 `FunctionNode` has
/// `scope` but no `capturedContexts` or `thisVariable` fields.
void resetFunctionNodeScopes(FunctionNode function) {
  function.scope = null;
}
