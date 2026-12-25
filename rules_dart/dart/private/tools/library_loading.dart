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

import 'package:analyzer/src/dart/analysis/driver.dart' show AnalysisDriver;
import 'package:analyzer/src/dart/analysis/file_state.dart'
    show FileKind, LibraryFileKind;
import 'package:analyzer/src/dart/analysis/library_context.dart'
    show LibraryContext;
import 'package:analyzer/src/dart/analysis/library_graph.dart'
    show LibraryCycle;
import 'package:analyzer/src/dart/constant/compute.dart' show computeConstants;
import 'package:analyzer/src/dart/constant/evaluation.dart'
    show ConstantEvaluationConfiguration;
import 'package:analyzer/src/dart/element/element.dart'
    show
        ConstructorElementImpl,
        FormalParameterElementImpl,
        InterfaceElementImpl,
        LibraryElementImpl;
import 'package:analyzer/src/fine/requirements.dart'
    show globalResultRequirements;
import 'package:analyzer/src/util/performance/operation_performance.dart'
    show OperationPerformanceImpl;
import 'package:rules_dart_worker/worker_protocol.dart' show compactHeap;

import 'analysis_cache.dart' show SaltedByteStore;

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
/// its documentation imports.
///
/// Throws a [LinkFailure]. The driver's library context may then be in any
/// state, and must not be used again.
void loadLibrary(AnalysisDriver driver, String path, {bool toResolve = false}) {
  final LibraryFileKind library = libraryOfFile(driver, path);
  final LibraryContext context = driver.libraryContext;
  final int before = context.loadedBundles.length;
  final performance = OperationPerformanceImpl('<root>');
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
  }
}

/// Gives the default values of the library of the file at [path], which
/// [driver] just checked, the values they had if it was not checked.
///
/// The check takes the value from a default value it found an error in. A
/// constant that uses it later gets null for it: elsewhere, where that may be
/// an error of its own, and in the default values checked after it, whose
/// values are then wrong too. In a library that was not checked it gets no
/// value and no error. What a file is told must not depend on what was checked
/// before it.
void restoreDefaultValues(AnalysisDriver driver, String path) {
  final LibraryElementImpl? library = driver.libraryContext.elementFactory
      .libraryOfUri(libraryOfFile(driver, path).file.uri);
  if (library == null) return;
  final constructors = <ConstructorElementImpl>[
    for (final InterfaceElementImpl element
        in library.children.whereType<InterfaceElementImpl>())
      for (final ConstructorElementImpl constructor in element.constructors)
        if (constructor.isConst) constructor,
  ];
  bool isTaken(FormalParameterElementImpl parameter) =>
      parameter.evaluationResult == null &&
      parameter.constantInitializer2 != null;
  if (!constructors.any((of) => of.formalParameters.any(isTaken))) return;
  for (final constructor in constructors) {
    constructor.isConstantEvaluated = false;
    for (final FormalParameterElementImpl parameter
        in constructor.formalParameters) {
      parameter.evaluationResult = null;
    }
  }
  computeConstants(
    declaredVariables: driver.declaredVariables,
    constants: constructors,
    featureSet: library.featureSet,
    configuration: ConstantEvaluationConfiguration(),
  );
}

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
