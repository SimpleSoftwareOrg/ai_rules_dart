// The elements hold their constants and annotations only as the new tree.
// ignore_for_file: experimental_member_use

/// Loads the libraries an analysis driver knows, so that what the analyzer
/// throws as it links them can be caught.
///
/// The driver loads them when it is asked for anything of theirs, but an
/// exception thrown there ends its work loop, and with it the process.
///
/// [LettingGo] drops what it loaded, while a request goes on.
library;

import 'dart:io' show ProcessInfo;
import 'dart:math' show max;

import 'package:analyzer/dart/ast/ast.dart'
    show
        AstNode,
        ConstructorInitializer,
        ConstructorInvocation,
        DotShorthandConstructorInvocation2,
        ExtensionOverride2,
        GenericFunctionType,
        NamedType,
        TypeParameterList,
        TypedLiteral;
import 'package:analyzer/dart/ast/token.dart' show TokenType;
import 'package:analyzer/dart/ast/visitor.dart' show UnifyingAstVisitor2;
import 'package:analyzer/dart/element/element.dart'
    show Element, MultiplyDefinedElement, TypeParameterElement;
import 'package:analyzer/dart/element/type.dart' show InvalidType;
import 'package:analyzer/src/dart/analysis/byte_store.dart' show ByteStore;
import 'package:analyzer/src/dart/analysis/driver.dart' show AnalysisDriver;
import 'package:analyzer/src/dart/analysis/file_state.dart'
    show FileKind, LibraryFileKind;
import 'package:analyzer/src/dart/analysis/library_context.dart'
    show LibraryContext;
import 'package:analyzer/src/dart/analysis/library_graph.dart'
    show LibraryCycle;
import 'package:analyzer/src/dart/ast/ast.dart'
    show
        AstNodeImpl,
        AwaitExpressionImpl,
        BooleanLiteralImpl,
        ConstantContextForExpressionImpl,
        DoubleLiteralImpl,
        ExpressionImpl,
        FormalParameterListImpl,
        FunctionInvocationImpl,
        GenericFunctionTypeImpl,
        ImportPrefixedNameExpressionImpl,
        IntegerLiteralImpl,
        InvalidInvocationResolutionImpl,
        NamedTypeImpl,
        NullLiteralImpl,
        SimpleStringLiteralImpl,
        ThrowExpressionImpl,
        TypeArgumentListImpl,
        UnqualifiedNameExpressionImpl;
import 'package:analyzer/src/dart/ast/token.dart' show StringToken;
import 'package:analyzer/src/dart/constant/compute.dart' show computeConstants;
import 'package:analyzer/src/dart/constant/evaluation.dart'
    show ConstantEvaluationConfiguration, ConstantEvaluationTarget;
import 'package:analyzer/src/dart/element/element.dart'
    show
        ConstructorElementImpl,
        ConstructorFragmentImpl,
        ElementAnnotationImpl,
        ExecutableElementImpl,
        ExecutableFragmentImpl,
        FormalParameterElementImpl,
        FormalParameterFragmentImpl,
        FragmentImpl,
        InstanceElementImpl,
        InstanceFragmentImpl,
        InterfaceElementImpl,
        InterfaceFragmentImpl,
        LibraryElementImpl,
        LibraryExportImpl,
        LibraryFragmentImpl,
        LibraryImportImpl,
        MetadataImpl,
        PartIncludeImpl,
        TypeAliasFragmentImpl,
        TypeParameterFragmentImpl,
        VariableElementImpl,
        VariableFragmentImpl;
import 'package:analyzer/src/dart/element/type.dart' show VoidTypeImpl;
import 'package:analyzer/src/fine/requirements.dart'
    show globalResultRequirements;
import 'package:analyzer/src/summary2/linked_element_factory.dart'
    show LinkedElementFactory;
import 'package:analyzer/src/summary2/reference.dart' show RootReference;
import 'package:analyzer/src/util/performance/operation_performance.dart'
    show OperationPerformanceImpl;
import 'package:rules_dart_worker/worker_protocol.dart' show compactHeap;

import 'analysis_cache.dart' show CycleLoading, SaltedByteStore;

/// What the analyzer threw as it linked the libraries of [cycle].
final class LinkFailure implements Exception {
  LinkFailure(this.cycle, this.exception);

  final LibraryCycle cycle;
  final Object exception;

  @override
  String toString() => '$exception';
}

/// The library of the file at [path], or for a part without one the file as
/// a library of its own, as the driver takes it.
LibraryFileKind libraryOfFile(AnalysisDriver driver, String path) {
  final FileKind kind = driver.fsState.getFileForPath(path).kind;
  return kind.library ?? kind.asLibrary;
}

/// Loads the elements of the library of the file at [path] and of those it
/// depends on, linking those that are not linked; [toResolve] it, also those
/// its documentation imports; [toWrite] them to a summary, with what cannot be
/// read back replaced (see [makeReadable]).
///
/// Throws a [LinkFailure]. The driver's library context may then be in any
/// state, and must not be used again.
void loadLibrary(
  AnalysisDriver driver,
  String path, {
  bool toResolve = false,
  bool toWrite = false,
}) {
  final LibraryFileKind library = libraryOfFile(driver, path);
  final LibraryContext context = driver.libraryContext;
  final int before = context.loadedBundles.length;
  final performance = OperationPerformanceImpl('<root>');
  final ByteStore store = context.byteStore;
  if (store is SaltedByteStore) {
    store.loading = _Loading(context, toWrite: toWrite);
  }
  try {
    if (toResolve) {
      context.loadForResolution(
        targetLibrary: library,
        performance: performance,
      );
    } else {
      context.load(targetLibrary: library, performance: performance);
    }
  } on Object catch (exception, stackTrace) {
    // What it was recording, with fine-grained dependencies, as it threw.
    globalResultRequirements = null;
    Error.throwWithStackTrace(
      LinkFailure(
        // The context counts a cycle as loaded before it links it.
        context.loadedBundles.length > before
            ? context.loadedBundles.last
            : library.libraryCycle,
        exception,
      ),
      stackTrace,
    );
  } finally {
    if (store is SaltedByteStore) store.loading = null;
  }
}

/// The cycle [_context] loads: the last it counts as loaded.
final class _Loading implements CycleLoading {
  _Loading(this._context, {required this.toWrite});

  final LibraryContext _context;

  /// Whether the libraries go to a summary.
  final bool toWrite;

  List<LibraryFileKind> get _libraries => _context.loadedBundles.last.libraries;

  @override
  bool losesWhenStored() {
    var loses = false;
    for (final LibraryFileKind library in _libraries) {
      final unreadable = _Unreadable()
        ..visitLibrary(_context.elementFactory.libraryOfUri2(library.file.uri));
      if (unreadable.isEmpty) continue;
      loses = true;
      if (toWrite) unreadable.replace();
    }
    return loses;
  }

  /// They are for a part without a library, which the analyzer loads as a
  /// library of its own, twice over.
  @override
  bool hasElements() {
    final RootReference root = _context.elementFactory.rootReference;
    return _libraries.any(
      (library) => root.getOrCreateLibrary(library.file.uri).element != null,
    );
  }
}

/// Makes [library] fit to be written to a summary although the analyzer cannot
/// read back all that it writes of a constant or an annotation (see
/// [_Unreadable]).
///
/// A type stays the same type, without its parts. All else that is changed is
/// no constant before and after, and that is all a user of it is told: why it
/// is none is for the findings of the library itself.
void makeReadable(LibraryElementImpl library) =>
    (_Unreadable()..visitLibrary(library)).replace();

/// What the analyzer (14.5.0) is known to read back wrongly, or not at all. All
/// of it but [genericTypes] is an error in the library.
///
/// It goes over each declaration of each library that is linked, and so makes
/// no lists of them, as [FragmentImpl.children] does.
final class _Unreadable extends UnifyingAstVisitor2<void> {
  /// The calls of a name that two imports declare. Such a name is written as a
  /// mark of its own among the candidates of the call, and read back as null.
  final Set<FunctionInvocationImpl> ambiguousCalls = Set.identity();

  /// The `await`s, inner ones first, each with the variable whose whole value
  /// it is. The type written with it is not read, and all after it is taken
  /// for something else.
  ///
  /// Variables declared together share their annotations, so each may be
  /// visited more than once.
  final Map<AwaitExpressionImpl, VariableFragmentImpl?> awaits = Map.identity();

  /// The function types with type parameters, `int Function<T>(T)`, or with a
  /// parameter that has some. What names such a type parameter in them is not
  /// found when they are read back.
  final Set<GenericFunctionTypeImpl> genericTypes = Set.identity();

  /// Whether a type alias refers to itself. That is only in the linked element:
  /// read back, the alias has no error, and a use of it another type.
  bool refersToItself = false;

  /// Whether a constant applies an extension by its name. The place of that
  /// name is not read back, and those after it are taken for the ones before:
  /// what is wrong with the constant would be reported elsewhere.
  bool misplacesNames = false;

  /// Whether a default value leaves out a `const` that it needs. It is taken
  /// for constant when it is linked, and not when it is read back.
  bool losesConst = false;

  /// The variable whose value is visited.
  VariableFragmentImpl? _variable;

  bool get isEmpty =>
      ambiguousCalls.isEmpty &&
      awaits.isEmpty &&
      genericTypes.isEmpty &&
      !refersToItself &&
      !misplacesNames &&
      !losesConst;

  /// Puts in place of the calls, the types and the `await`s what can be read
  /// back.
  void replace() {
    for (final FunctionInvocationImpl call in ambiguousCalls) {
      final invalid = call.resolution! as InvalidInvocationResolutionImpl;
      call.resolution = InvalidInvocationResolutionImpl(
        candidates: [
          for (final Element candidate in invalid.candidates)
            if (candidate is! MultiplyDefinedElement) candidate,
        ],
        recovery: invalid.recovery,
        type: invalid.type,
      );
    }
    // Only the type counts in a constant, and that is written well. What tells
    // one constant from another for fine-grained dependencies are its words and
    // the elements it names, so the return type, which nothing evaluates, holds
    // those of the whole type.
    for (final GenericFunctionTypeImpl node in genericTypes) {
      final parts = _TypeParts();
      node.accept2(parts);
      final instead = GenericFunctionTypeImpl(
        returnType: NamedTypeImpl(
          importPrefix: null,
          name: StringToken(TokenType.STRING, '${node.type}', -1),
          typeArguments: TypeArgumentListImpl(
            leftBracket: node.functionKeyword,
            arguments: [
              for (final Element element in parts.named)
                NamedTypeImpl(
                    importPrefix: null,
                    name: StringToken(TokenType.STRING, '${element.name}', -1),
                    typeArguments: null,
                    question: null,
                  )
                  ..element = element
                  ..type = VoidTypeImpl.instance,
            ],
            rightBracket: node.functionKeyword,
          ),
          question: null,
        )..type = VoidTypeImpl.instance,
        functionKeyword: node.functionKeyword,
        typeParameters: null,
        parameters: FormalParameterListImpl(
          leftParenthesis: node.parameters.leftParenthesis,
          requiredPositionalFormalParameters: [],
          delimitedFormalParameters: null,
          rightParenthesis: node.parameters.rightParenthesis,
        ),
        question: node.question,
      )..type = node.type;
      node.parent2!.replaceChild(node, instead);
    }
    for (final MapEntry(key: node, value: variable) in awaits.entries) {
      final AstNodeImpl? parent = node.parent2;
      final instead = ThrowExpressionImpl(
        throwKeyword: node.awaitKeyword,
        expression2: node.expression2,
      )..setPseudoExpressionStaticType(node.staticType);
      if (variable != null) {
        variable.constantInitializer2 = instead;
      } else {
        parent!.replaceChild(node, instead);
      }
    }
  }

  void visitLibrary(LibraryElementImpl library) {
    _visitAnnotations(library.metadata);
    for (final LibraryFragmentImpl unit in library.fragments) {
      for (final LibraryImportImpl import in unit.libraryImports) {
        _visitAnnotations(import.metadata);
      }
      for (final LibraryExportImpl export in unit.libraryExports) {
        _visitAnnotations(export.metadata);
      }
      for (final PartIncludeImpl part in unit.parts) {
        _visitAnnotations(part.metadata);
      }
      unit.classes.forEach(_visitInstance);
      unit.enums.forEach(_visitInstance);
      unit.extensions.forEach(_visitInstance);
      unit.extensionTypes.forEach(_visitInstance);
      unit.mixins.forEach(_visitInstance);
      unit.functions.forEach(_visitExecutable);
      unit.getters.forEach(_visitExecutable);
      unit.setters.forEach(_visitExecutable);
      unit.topLevelVariables.forEach(_visitVariable);
      for (final TypeAliasFragmentImpl alias in unit.typeAliases) {
        _visitAnnotations(alias.metadata);
        if (alias.hasSelfReference) refersToItself = true;
        alias.typeParameters.forEach(_visitTypeParameter);
      }
    }
  }

  void _visitInstance(InstanceFragmentImpl instance) {
    _visitAnnotations(instance.metadata);
    instance.typeParameters.forEach(_visitTypeParameter);
    instance.fields.forEach(_visitVariable);
    instance.getters.forEach(_visitExecutable);
    instance.setters.forEach(_visitExecutable);
    instance.methods.forEach(_visitExecutable);
    if (instance is! InterfaceFragmentImpl) return;
    for (final ConstructorFragmentImpl constructor in instance.constructors) {
      _visitExecutable(constructor);
      for (final ConstructorInitializer initializer
          in constructor.constantInitializers) {
        initializer.accept2(this);
      }
    }
  }

  void _visitExecutable(ExecutableFragmentImpl executable) {
    _visitAnnotations(executable.metadata);
    executable.typeParameters.forEach(_visitTypeParameter);
    executable.formalParameters.forEach(_visitVariable);
  }

  void _visitTypeParameter(TypeParameterFragmentImpl parameter) =>
      _visitAnnotations(parameter.metadata);

  void _visitVariable(VariableFragmentImpl variable) {
    _visitAnnotations(variable.metadata);
    _variable = variable;
    _visitValue(variable.constantInitializer2);
  }

  void _visitAnnotations(MetadataImpl metadata) {
    for (final ElementAnnotationImpl annotation in metadata.annotations) {
      _visitValue(annotation.annotationAst.expression);
    }
  }

  /// Most only name something, such as `@override`, or are `0` or `true`. An
  /// `a().b` is also a `NameExpressionImpl`, but has more in it.
  void _visitValue(ExpressionImpl? value) => switch (value) {
    null ||
    ImportPrefixedNameExpressionImpl() ||
    UnqualifiedNameExpressionImpl() ||
    BooleanLiteralImpl() ||
    DoubleLiteralImpl() ||
    IntegerLiteralImpl() ||
    NullLiteralImpl() ||
    SimpleStringLiteralImpl() => null,
    _ => value.accept2(this),
  };

  @override
  void visitGenericFunctionType(GenericFunctionType node) {
    final parts = _TypeParts();
    node.accept2(parts);
    if (parts.declareTypeParameters) {
      genericTypes.add(node as GenericFunctionTypeImpl);
    } else {
      super.visitGenericFunctionType(node);
    }
  }

  @override
  void visitNode(AstNode node) {
    super.visitNode(node);
    if (node is ExtensionOverride2) misplacesNames = true;
    if (node is ExpressionImpl &&
        (node is ConstructorInvocation ||
            node is DotShorthandConstructorInvocation2 ||
            node is TypedLiteral)) {
      if (node.constantContext2(includeSelf: true)?.$1
          case ConstantContextForExpressionImpl(
            variable: FormalParameterFragmentImpl(),
          )) {
        losesConst = true;
      }
    }
    if (node is AwaitExpressionImpl) {
      final VariableFragmentImpl? of = _variable;
      awaits[node] = identical(of?.constantInitializer2, node) ? of : null;
    }
    if (node is! FunctionInvocationImpl) return;
    if (node.resolution case final InvalidInvocationResolutionImpl invalid
        when invalid.candidates.any((of) => of is MultiplyDefinedElement)) {
      ambiguousCalls.add(node);
    }
  }
}

/// What a type is written with.
final class _TypeParts extends UnifyingAstVisitor2<void> {
  /// Whether it declares type parameters, itself or in a parameter.
  bool declareTypeParameters = false;

  /// What it names and can be read back, in order.
  final List<Element> named = [];

  @override
  void visitTypeParameterList(TypeParameterList node) {
    declareTypeParameters = true;
    super.visitTypeParameterList(node);
  }

  @override
  void visitNamedType(NamedType node) {
    final Element? element = node.element;
    if (element != null &&
        element is! TypeParameterElement &&
        element is! MultiplyDefinedElement) {
      named.add(element);
    }
    super.visitNamedType(node);
  }
}

/// The most libraries of a cycle [restoreDefaultValues] goes over.
///
/// It goes over all of the cycle for each library in it that has a default
/// value that is an error. In the worst case, where each has, that took 0.3 to
/// 1 s for the first lint of 100 libraries, 0.8 to 4.6 s of 200 and 4 to 9 s of
/// 300. Only the number counts, so that a file is told the same on every
/// machine.
const mostInRestoredCycle = 100;

/// Gives the default values of the library of the file at [path], which
/// [driver] just checked, the values they had if it was not checked.
///
/// The check takes the value from a default value whose expression has no valid
/// type. A constant that uses it later gets null for it: elsewhere, where that
/// may be an error of its own, and in the default values checked after it and
/// the constants of its library cycle that a lint rule evaluates, whose values
/// are then wrong too. In a library that was not checked it gets no value and
/// no error. What a file is told must not depend on what was checked before it.
///
/// It still does in a cycle of more than [mostInRestoredCycle] libraries.
void restoreDefaultValues(AnalysisDriver driver, String path) {
  final LinkedElementFactory factory = driver.libraryContext.elementFactory;
  final LibraryFileKind checked = libraryOfFile(driver, path);
  final List<LibraryFileKind> cycle = checked.libraryCycle.libraries;
  if (cycle.length > mostInRestoredCycle) return;
  final LibraryElementImpl? library = factory.libraryOfUri(checked.file.uri);
  if (library == null) return;
  // The check takes its value; a lint rule may have had it evaluated again.
  bool isWrong(FormalParameterElementImpl parameter) =>
      parameter.constantInitializer2?.staticType is InvalidType;
  if (!_executablesOf(library).any((of) => of.formalParameters.any(isWrong))) {
    return;
  }
  // Only a library of the same cycle can use the value and be evaluated by the
  // check. What was evaluated is so again: a constant that uses it does not
  // have what it depends on evaluated a second time.
  final evaluated = <ConstantEvaluationTarget>[];
  for (final kind in cycle) {
    final LibraryElementImpl? other = factory.libraryOfUri(kind.file.uri);
    if (other == null) continue;
    for (final ExecutableElementImpl executable in _executablesOf(other)) {
      if (executable is ConstructorElementImpl &&
          executable.isConstantEvaluated) {
        executable.isConstantEvaluated = false;
        evaluated.add(executable);
      }
      for (final FormalParameterElementImpl parameter
          in executable.formalParameters) {
        if (parameter.constantInitializer2 == null) continue;
        if (parameter.evaluationResult == null && other != library) continue;
        parameter.evaluationResult = null;
        evaluated.add(parameter);
      }
    }
    for (final VariableElementImpl variable in [
      ...other.topLevelVariables,
      for (final InstanceElementImpl element
          in other.children.whereType<InstanceElementImpl>())
        ...element.fields,
    ]) {
      if (variable.evaluationResult == null) continue;
      variable.evaluationResult = null;
      evaluated.add(variable);
    }
  }
  computeConstants(
    declaredVariables: driver.declaredVariables,
    constants: evaluated,
    featureSet: library.featureSet,
    configuration: ConstantEvaluationConfiguration(),
  );
}

/// The functions, methods and constructors of [library], which may have default
/// values.
List<ExecutableElementImpl> _executablesOf(LibraryElementImpl library) => [
  ...library.topLevelFunctions,
  for (final InstanceElementImpl element
      in library.children.whereType<InstanceElementImpl>()) ...[
    ...element.methods,
    if (element is InterfaceElementImpl) ...element.constructors,
  ],
];

/// Has every [LettingGo] let go when it says so, whatever the process holds;
/// tests set it.
bool Function()? letGoForTesting;

/// Drops the elements a request loaded each time the process grew by [mb]
/// megabytes, between two files.
///
/// The elements of a library, once read, stay with the driver's library
/// context, with all that was resolved from them: up to 70 MB for each
/// megabyte of source. What is needed after that is read back from the linked
/// bytes in [store].
final class LettingGo {
  LettingGo({
    required this.mb,
    required this.store,
    required this._replaceContexts,
    int Function() held = _currentRss,
  }) : _measure = held,
       _held = held() {
    store.linkedKeys = {};
  }

  static int _currentRss() => ProcessInfo.currentRss;

  /// How much the process grows before it lets go.
  final int mb;
  final SaltedByteStore store;

  /// Gives the request's drivers new library contexts, unless one must keep
  /// the one it has.
  final bool Function() _replaceContexts;

  /// The bytes the process holds.
  final int Function() _measure;

  /// What it held when the request began, or last let go.
  int _held;

  /// How much source was loaded or checked since, and at how much the process
  /// is measured next: that takes longer than to load a small file.
  int _source = 0;
  int _measureAt = _leastSource;

  /// A single cycle of libraries may take more than [mb] by itself, and comes
  /// back with the next file: so much source is read before it goes again.
  static const int _leastSource = 8 << 20;
  static const int _sourceBetweenMeasures = 1 << 20;

  /// The analyzer links a small cycle again now and then. More than this is
  /// one the store did not keep.
  static const int _mostLinkedAgain = 16 << 20;

  /// How often it let go.
  int count = 0;

  /// Whether to let go now that [source] more characters were loaded or
  /// checked, or, [atEnd], that all were.
  ///
  /// Not once a large cycle was linked a second time: then the store does not
  /// hold what the driver needs back.
  bool due(int source, {bool atEnd = false}) {
    if (store.linkedAgain > _mostLinkedAgain) return false;
    if (letGoForTesting case final bool Function() asked?) return asked();
    _source += source;
    if (!atEnd && _source < _measureAt) return false;
    _measureAt = max(_leastSource, _source + _sourceBetweenMeasures);
    return _measure() - _held > mb << 20;
  }

  /// Lets go of everything loaded. The analyzer must not be at work.
  Future<void> letGo() async {
    // What it does not find there it would link again.
    await store.flush();
    if (!_replaceContexts()) return;
    compactHeap();
    count++;
    _held = _measure();
    _source = 0;
    _measureAt = _leastSource;
  }
}
