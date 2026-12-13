/// Loads the libraries an analysis driver knows, so that what the analyzer
/// throws as it links them can be caught.
///
/// The driver loads them when it is asked for anything of theirs, but an
/// exception thrown there ends its work loop, and with it the process.
library;

import 'package:analyzer/src/dart/analysis/driver.dart' show AnalysisDriver;
import 'package:analyzer/src/dart/analysis/file_state.dart'
    show FileKind, LibraryFileKind;
import 'package:analyzer/src/dart/analysis/library_context.dart'
    show LibraryContext;
import 'package:analyzer/src/dart/analysis/library_graph.dart'
    show LibraryCycle;
import 'package:analyzer/src/fine/requirements.dart'
    show globalResultRequirements;
import 'package:analyzer/src/util/performance/operation_performance.dart'
    show OperationPerformanceImpl;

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
