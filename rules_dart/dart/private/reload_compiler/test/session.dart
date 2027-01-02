/// A session of edits, compiled by the stock compiler and by the reload
/// compiler, which must agree after each of them.
library;

// The front end's own libraries: it has no others for this.
// ignore_for_file: implementation_imports
import 'dart:math' show min;
import 'dart:typed_data';

import 'package:front_end/src/base/narrow_reload.dart' show NarrowReload;

import 'compiler.dart';
import 'image.dart';

/// The stock compiler crashed or gave a wrong program, so there is nothing to
/// compare with from here on.
class StockFault implements Exception {
  StockFault(this.what, {required this.isCrash});

  final Object what;
  final bool isCrash;

  @override
  String toString() => 'the stock compiler failed: $what';
}

/// What happens in a session between two compilations.
class Step {
  Step(this.files, {this.what = '', this.restart = false, this.reject = false});

  /// Every file of the program after the edit, by path.
  final Map<String, String> files;
  final String what;

  /// Whether the app starts again with the program of this step.
  final bool restart;

  /// Whether the app cannot take what the compilers give, if they give
  /// something.
  final bool reject;

  Step withFiles(Map<String, String> files) =>
      Step(files, what: what, restart: restart, reject: reject);
}

/// What the steps of sessions came to.
class Counts {
  /// The steps after which both had the same program, or both had errors.
  int same = 0;
  int withErrors = 0;

  /// The steps with errors where the two did not report the same ones.
  int otherMessages = 0;

  /// The libraries whose methods came in another order.
  int otherOrder = 0;

  /// The forwarders with a default value in only one of the two programs.
  int forwarders = 0;

  /// The steps in which a fault on purpose was answered with a compilation of
  /// everything.
  int fell = 0;

  /// The steps that the reload compiler left to the stock way, by reason.
  final Map<String, int> wide = {};

  /// How many libraries each of them compiled for the steps without errors.
  int stockLibraries = 0;
  int reloadLibraries = 0;

  void add(Counts other) {
    same += other.same;
    withErrors += other.withErrors;
    otherMessages += other.otherMessages;
    otherOrder += other.otherOrder;
    forwarders += other.forwarders;
    fell += other.fell;
    other.wide.forEach((k, v) => wide[k] = (wide[k] ?? 0) + v);
    stockLibraries += other.stockLibraries;
    reloadLibraries += other.reloadLibraries;
  }
}

/// Compiles with the stock compiler, and throws a [StockFault] if it crashes.
Future<void> stockCompile(AppCompiler compiler) async {
  try {
    await compiler.compile();
    // Whatever it throws, the program is of no use here.
  } catch (error) {
    throw StockFault(error, isCrash: true);
  }
}

/// Both compilers over the same files.
class Session {
  Session._(this._platform, this._files, this._stock, this._reload);

  static const entry = 'package:app/main.dart';

  final Uint8List _platform;
  final TestFiles _files;
  final AppCompiler _stock;
  final AppCompiler _reload;
  final Counts counts = Counts();

  /// The files that changed since the app last took something.
  final Set<String> _sinceAccepted = {};
  Set<String> _rejected = {};

  /// The errors of the stock compiler after the last step.
  List<String> get errors => _stock.errors;

  /// Starts both with [files], which have no errors: from nothing, or from a
  /// kernel file of the program.
  static Future<Session> start(
    Uint8List platform,
    Map<String, String> files, {
    bool fromKernel = false,
  }) async {
    final system = TestFiles(platform)..replace(files);
    final first = AppCompiler(system, stock: true);
    await stockCompile(first);
    if (first.errors.isNotEmpty) {
      throw StateError('The first program has errors:\n${first.errors.first}');
    }
    if (!fromKernel) {
      first.accept();
      final reload = AppCompiler(system, stock: false);
      await reload.compile();
      reload.accept();
      return Session._(platform, system, first, reload);
    }
    system.write('/start.dill', first.kernel);
    // The first compilation from a kernel file leaves out the sources of parts,
    // in both, so the app has the program that the file was made from.
    final Map<String, LibraryImage> app = first.next;
    Future<AppCompiler> started({required bool stock}) async {
      final result = AppCompiler(system, stock: stock, dill: '/start.dill');
      await result.compile();
      return result
        ..accept()
        ..app = app;
    }

    return Session._(
      platform,
      system,
      await started(stock: true),
      await started(stock: false),
    );
  }

  /// Makes the step, and says how the two differ after it, or null.
  Future<String?> take(Step step) async {
    final Set<String> changed = _files.replace(step.files);
    _sinceAccepted.addAll(changed);
    final Set<String> paths = {...changed, ..._rejected};
    _rejected = {};
    for (final AppCompiler compiler in [_stock, _reload]) {
      if (step.restart) compiler.restart();
      compiler.invalidate(paths);
    }
    await stockCompile(_stock);
    try {
      await _reload.compile();
      // A crash of any kind is what this looks for.
      // ignore: avoid_catches_without_on_clauses
    } catch (error, stack) {
      final List<String> lines = '$stack'.split('\n');
      return 'crash: $error\n${lines.sublist(0, min(12, lines.length)).join('\n')}';
    }
    final String? wide = _reload.wide;
    if (NarrowReload.broken == 'throw' && _reload.told != null) {
      counts.fell++;
    } else if (_reload.told != null ||
        (wide?.startsWith('no end after') ?? false)) {
      return 'the narrow way failed: ${_reload.told ?? ''}\n$wide';
    }
    if (wide case final String reason) {
      final String kind = reason.split(' in package:').first.split(' ').first;
      counts.wide[kind] = (counts.wide[kind] ?? 0) + 1;
    }
    if (_stock.errors.isEmpty != _reload.errors.isEmpty) {
      final difference =
          'errors of the stock compiler: ${_stock.errors}\n'
          'errors of the reload compiler: ${_reload.errors}';
      await _askFromNothing(difference);
      return difference;
    }
    if (_stock.errors.isNotEmpty) {
      counts
        ..same += 1
        ..withErrors += 1;
      final Set<String> expected = _stock.errors.toSet();
      if (expected.length != _reload.errors.toSet().length ||
          !expected.containsAll(_reload.errors)) {
        counts.otherMessages++;
      }
      return null;
    }
    final Comparison comparison = compare(_stock.next, _reload.next, entry);
    if (comparison.differences.isNotEmpty) {
      await _askFromNothing(comparison.differences.join('\n'));
    } else if (step.restart) {
      final Map<String, LibraryImage> expected;
      try {
        expected = _stock.read(_platform);
        // Whatever it throws, the file is of no use here.
      } catch (error) {
        throw StockFault('its kernel file: $error', isCrash: true);
      }
      try {
        comparison.differences.addAll(
          compare(
            expected,
            _reload.read(_platform),
            entry,
          ).differences.map((d) => 'in the kernel file: $d'),
        );
        // A file that cannot be read is what this looks for.
        // ignore: avoid_catches_without_on_clauses
      } catch (error) {
        comparison.differences.add('the kernel file cannot be read: $error');
      }
    }
    if (comparison.differences.isNotEmpty) {
      return '${comparison.differences.take(4).join('\n')}\n'
          '(${comparison.differences.length} differences; '
          'the reload compiler compiled ${_reload.sent.join(' ')})';
    }
    counts
      ..same += 1
      ..otherOrder += comparison.otherOrder
      ..forwarders += comparison.forwarders
      ..stockLibraries += _stock.sent.length
      ..reloadLibraries += _reload.sent.length;
    if (step.reject) {
      await _stock.reject();
      await _reload.reject();
      _rejected = {..._sinceAccepted};
    } else {
      _stock.accept();
      _reload.accept();
      _sinceAccepted.clear();
      final Set<String> dangling = _reload
          .dangling(comparison.libraries)
          .difference(_stock.dangling(comparison.libraries));
      if (dangling.isNotEmpty) {
        counts.same--;
        return dangling.join('\n');
      }
    }
    return null;
  }

  /// Throws a [StockFault] if the reload compiler is right about the files as
  /// they are now and the stock one is not: after many edits that one is wrong
  /// too at times. A stock compiler that starts from nothing decides it, and
  /// only if the reload compiler gives its very program.
  Future<void> _askFromNothing(String difference) async {
    if (_reload.errors.isNotEmpty) return;
    final fresh = AppCompiler(
      TestFiles(_platform)..replace(_files.sources),
      stock: true,
    );
    await stockCompile(fresh);
    if (fresh.errors.isNotEmpty) return;
    if (compare(fresh.next, _reload.next, entry).differences.isNotEmpty) return;
    throw StockFault(difference, isCrash: false);
  }
}
