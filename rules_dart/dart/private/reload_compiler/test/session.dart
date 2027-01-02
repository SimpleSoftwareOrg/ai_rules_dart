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

/// What the messages of the two differ in when both have errors.
class MessageComparison {
  MessageComparison(Iterable<String> expected, Iterable<String> actual) {
    final Set<String> a = {for (final m in expected) _problem(m)};
    final Set<String> b = {for (final m in actual) _problem(m)};
    isFault = a.intersection(b).isEmpty;
    isFewer = a.difference(b).isNotEmpty;
    isMore = b.difference(a).isNotEmpty;
    final Set<String> whole = expected.toSet();
    isOtherContext =
        !isFewer &&
        !isMore &&
        (whole.length != actual.toSet().length || !whole.containsAll(actual));
  }

  /// Whether the reload compiler tells nothing that the stock compiler does.
  late final bool isFault;
  late final bool isFewer;
  late final bool isMore;

  /// Whether only the lines below the problems differ, or their places.
  late final bool isOtherContext;

  /// The file and the text of a problem, without its place and its context.
  ///
  /// Of a circle only that there is one: which of its names a compiler tells
  /// depends on where it starts, and all of them are right.
  static String _problem(String message) => message.contains(_circle)
      ? 'a circle'
      : message
            .split('\n')
            .first
            .replaceFirst(RegExp(r':\d+:\d+: '), ': ')
            .replaceAll(_widgetPlace, '');

  /// The hidden parameter of a widget's constructor: see
  /// [Comparison.trackedTypes].
  static final _widgetPlace = RegExp(
    r'\{_Location\? \$\w+\}|, _Location\? \$\w+|_Location\? \$\w+, ',
  );

  static final _circle = RegExp(
    'circularity found during type inference|'
    'Constant expression depends on itself',
  );
}

/// Whether the reload compiler throws on purpose.
bool get isThrowing => NarrowReload.broken?.startsWith('throw') ?? false;

/// Whether the reload compiler has a rule less, and only restarts have to be
/// right.
bool get isLess => NarrowReload.broken != null && !isThrowing;

/// What happens in a session between two compilations.
class Step {
  Step(
    this.files, {
    this.what = '',
    this.restart = false,
    this.reject = false,
    this.throwsAfter,
  });

  /// Every file of the program after the edit, by path.
  final Map<String, String> files;
  final String what;

  /// Whether the app starts again with the program of this step.
  final bool restart;

  /// Whether the app cannot take what the compilers give, if they give
  /// something.
  final bool reject;

  /// How many calls of the compiler to our part of it go well before one
  /// throws on purpose, or null if none does.
  final int? throwsAfter;

  Step withFiles(Map<String, String> files) => Step(
    files,
    what: what,
    restart: restart,
    reject: reject,
    throwsAfter: throwsAfter,
  );
}

/// What the steps of sessions came to.
class Counts {
  /// The steps after which both had the same program, or both had errors.
  int same = 0;
  int withErrors = 0;

  /// Of the steps with errors, those after which the reload compiler told fewer
  /// of them, told more, or told the same with other lines of context.
  int fewerMessages = 0;
  int moreMessages = 0;
  int otherContext = 0;

  /// The libraries whose methods came in another order.
  int otherOrder = 0;

  /// The forwarders with a default value in only one of the two programs.
  int forwarders = 0;

  /// The pieces with the parameter for a widget's place in only one of two
  /// function types.
  int trackedTypes = 0;

  /// The pieces with a cast made twice in only one of the two.
  int castsTwice = 0;

  /// The steps in which a fault, on purpose or told, was answered with a compilation of
  /// everything.
  int fell = 0;

  /// The steps with a difference that a [Session] only noted.
  int missed = 0;

  /// The steps that the reload compiler left to the stock way, by reason.
  final Map<String, int> wide = {};

  /// How many libraries each of them compiled for the steps without errors.
  int stockLibraries = 0;
  int reloadLibraries = 0;

  void add(Counts other) {
    same += other.same;
    withErrors += other.withErrors;
    fewerMessages += other.fewerMessages;
    moreMessages += other.moreMessages;
    otherContext += other.otherContext;
    otherOrder += other.otherOrder;
    forwarders += other.forwarders;
    trackedTypes += other.trackedTypes;
    castsTwice += other.castsTwice;
    fell += other.fell;
    missed += other.missed;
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
  Session._(
    this._platform,
    this._files,
    this._stock,
    this._reload, {
    required this.goesOn,
  });

  static const entry = 'package:app/main.dart';

  /// Whether a fault that the reload compiler tells is only counted: it has
  /// compiled everything again. To look for silent ones behind it.
  static bool takesTold = false;

  final Uint8List _platform;
  final TestFiles _files;
  final AppCompiler _stock;
  final AppCompiler _reload;
  final Counts counts = Counts();

  /// Whether a difference is only noted in [missed], for a compiler that has
  /// a rule less or a known fault. At a restart it is a fault all the same: an
  /// app that starts again is always right.
  final bool goesOn;

  /// The first difference that was not at a restart.
  String? missed;

  /// The files that changed since the app last took something.
  final Set<String> _sinceAccepted = {};
  Set<String> _rejected = {};

  /// The errors of the stock compiler after the last step.
  List<String> get errors => _stock.errors;

  /// Why the reload compiler left the last step to the stock way, or null.
  String? get wide => _reload.wide;

  /// Starts both with [files], which have no errors: from nothing, or from a
  /// kernel file of the program.
  static Future<Session> start(
    Uint8List platform,
    Map<String, String> files, {
    bool fromKernel = false,
    bool tracksWidgets = false,
    bool goesOn = false,
  }) async {
    final system = TestFiles(platform, tracksWidgets: tracksWidgets)
      ..replace(files);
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
      return Session._(platform, system, first, reload, goesOn: goesOn);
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
      goesOn: goesOn,
    );
  }

  /// Makes the step, and says how the two differ after it, or null.
  Future<String?> take(Step step) async {
    final String? fault = await _take(step);
    if (fault == null || !goesOn || step.restart) return fault;
    missed ??= fault;
    counts.missed++;
    await _answer(step);
    return null;
  }

  /// How the two differ in what a debugger gets for [expression], or null.
  Future<String?> evaluate(String inside, String expression) async {
    final String expected = await _stock.evaluate(inside, expression);
    final String actual = await _reload.evaluate(inside, expression);
    if (actual == expected) return null;
    return '$expression in $inside is\n$actual\nand with the stock compiler\n'
        '$expected';
  }

  /// What the app answers to what each compiler gave it.
  Future<void> _answer(Step step) async {
    for (final AppCompiler compiler in [_stock, _reload]) {
      if (compiler.errors.isNotEmpty) continue;
      step.reject ? await compiler.reject() : compiler.accept();
    }
    if (_stock.errors.isNotEmpty) return;
    if (step.reject) {
      _rejected = {..._sinceAccepted};
    } else {
      _sinceAccepted.clear();
    }
  }

  Future<String?> _take(Step step) async {
    final Set<String> changed = _files.replace(step.files);
    _sinceAccepted.addAll(changed);
    final Set<String> paths = {...changed, ..._rejected};
    _rejected = {};
    for (final AppCompiler compiler in [_stock, _reload]) {
      if (step.restart) compiler.restart();
      compiler.invalidate(paths);
    }
    await stockCompile(_stock);
    final String? broken = NarrowReload.broken;
    if (step.throwsAfter case final int calls) {
      NarrowReload.broken = 'throw $calls';
    }
    try {
      await _reload.compile();
      // A crash of any kind is what this looks for.
      // ignore: avoid_catches_without_on_clauses
    } catch (error, stack) {
      final List<String> lines = '$stack'.split('\n');
      return 'crash: $error\n${lines.sublist(0, min(12, lines.length)).join('\n')}';
    } finally {
      NarrowReload.broken = broken;
    }
    final String? wide = _reload.wide;
    if (_reload.told != null &&
        (isThrowing || step.throwsAfter != null || takesTold)) {
      counts.fell++;
    } else if (_reload.told != null ||
        !takesTold && (wide?.startsWith('no end after') ?? false)) {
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
      final messages = MessageComparison(_stock.errors, _reload.errors);
      if (messages.isFault) {
        counts
          ..same -= 1
          ..withErrors -= 1;
        return 'no error of the stock compiler is told: ${_stock.errors}\n'
            'errors of the reload compiler: ${_reload.errors}';
      }
      if (messages.isFewer) counts.fewerMessages++;
      if (messages.isMore) counts.moreMessages++;
      if (messages.isOtherContext) counts.otherContext++;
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
      ..trackedTypes += comparison.trackedTypes
      ..castsTwice += comparison.castsTwice
      ..stockLibraries += _stock.sent.length
      ..reloadLibraries += _reload.sent.length;
    await _answer(step);
    if (!step.reject) {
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

  /// Throws a [StockFault] if the stock compiler, which has no errors, tells
  /// those of the reload compiler when it compiles the same files once more: it
  /// lets a name from two imports pass until the library that uses it is
  /// compiled without the two.
  Future<void> _askAgain(String difference) async {
    final List<String> expected = [..._reload.errors];
    _stock
      ..accept()
      ..invalidate({
        for (final error in expected) ?_errorPath.firstMatch(error)?[1],
      });
    await stockCompile(_stock);
    if (_stock.errors.isEmpty) return;
    if (MessageComparison(_stock.errors, expected).isFault) return;
    throw StockFault(difference, isCrash: false);
  }

  static final _errorPath = RegExp(r'^org-dartlang-test://(/\S+?\.dart):');

  /// Throws a [StockFault] if the reload compiler is right about the files as
  /// they are now and the stock one is not: after many edits that one is wrong
  /// too at times. A stock compiler that starts from nothing decides it, and
  /// only if the reload compiler gives its very program.
  Future<void> _askFromNothing(String difference) async {
    if (_reload.errors.isNotEmpty) {
      await _askAgain(difference);
      return;
    }
    final fresh = AppCompiler(
      TestFiles(_platform, tracksWidgets: _files.tracksWidgets)
        ..replace(_files.sources),
      stock: true,
    );
    await stockCompile(fresh);
    if (fresh.errors.isNotEmpty) return;
    if (compare(fresh.next, _reload.next, entry).differences.isNotEmpty) return;
    throw StockFault(difference, isCrash: false);
  }
}
