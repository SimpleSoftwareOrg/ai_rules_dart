/// Makes a fault in real packages small enough to read.
library;

// The front end's own libraries: it has no others for this.
// ignore_for_file: implementation_imports
import 'dart:typed_data';

import 'package:_fe_analyzer_shared/src/scanner/token.dart';

import 'compiler.dart';
import 'real_source.dart';
import 'session.dart';

/// A program, and what the app does when it gets it.
typedef RealStep = ({
  RealProgram program,
  bool restart,
  bool reject,
  bool hasErrors,
});

/// A program and its edits, of which the two compilers do not agree on one.
class RealFault {
  RealFault(this.steps);

  final List<RealStep> steps;

  RealProgram get first => steps.first.program;

  /// Every program changed by [change].
  RealFault map(RealProgram Function(RealProgram) change) => RealFault([
    for (final step in steps)
      (
        program: change(step.program),
        restart: step.restart,
        reject: step.reject,
        hasErrors: step.hasErrors,
      ),
  ]);
}

/// The name of a declaration in a program: the file, what it is a member of,
/// what it is, and the number among those that are the same.
typedef _Piece = (String path, String inside, Kind kind, String name, int);

/// Takes out of a fault what it does not need.
class Shrinker {
  Shrinker(this._platform, {required this.tracksWidgets, this.log});

  static const _entry = '/app/lib/main.dart';
  static final _place = RegExp(
    r'org-dartlang-test://(/\S+?\.dart):(\d+):(\d+):',
  );

  final Uint8List _platform;
  final bool tracksWidgets;
  final void Function(String)? log;

  /// What the two differ in after an edit, or null.
  Future<String?> faultOf(RealFault fault) async {
    try {
      final Session session = await Session.start(
        _platform,
        fault.first.files,
        tracksWidgets: tracksWidgets,
      );
      for (final RealStep step in fault.steps.skip(1)) {
        final String? found = await session.take(
          Step(
            step.program.files,
            restart: step.restart,
            reject: step.reject && !step.hasErrors,
          ),
        );
        if (found != null) return found;
      }
      return null;
    } on StockFault {
      return null;
      // The first program has errors.
      // ignore: avoid_catching_errors
    } on StateError {
      return null;
    }
  }

  /// A crash does not turn into a difference.
  static String _kind(String fault) => fault.split(':').first.split(' ').first;

  /// The smallest fault of the same kind that is found.
  Future<RealFault> shrink(RealFault fault) async {
    final String? first = await faultOf(fault);
    if (first == null) return fault;
    final bool isDifference = first.startsWith('package:');
    final String kind = isDifference ? 'package' : _kind(first);
    bool same(String? found) =>
        found != null &&
        (isDifference ? found.startsWith('package:') : _kind(found) == kind);
    RealFault best = _reached(fault);

    Future<bool> attempt(RealFault next) async {
      final RealFault? right = await _repaired(next);
      if (right == null || !same(await faultOf(right))) return false;
      best = _reached(right);
      return true;
    }

    Future<void> pass<T>(
      String name,
      List<T> Function() pieces,
      RealFault Function(RealFault, Set<T>) cut,
    ) async {
      List<T> left = pieces();
      for (int size = left.length; size > 0; size = size ~/ 2) {
        for (var at = 0; at < left.length;) {
          final Set<T> chunk = left.skip(at).take(size).toSet();
          if (await attempt(cut(best, chunk))) {
            final Set<T> there = pieces().toSet();
            left = [
              ...left.take(at),
              ...left.skip(at + size).where(there.contains),
            ];
          } else {
            at += size;
          }
        }
      }
      log?.call(
        '$name: ${best.steps.length - 1} edits, ${best.first.files.length} '
        'files, ${pieces().length} pieces',
      );
    }

    List<_Piece> all(bool Function(_Piece) test) => [
      for (final String path in best.first.files.keys)
        if (path.endsWith('.dart'))
          for (final _Piece piece in _pieces(
            path,
            best.first.files[path]!,
          ).keys)
            if (test(piece)) piece,
    ];
    Future<void> fewerEdits() async {
      // The last one shows the fault.
      for (int size = best.steps.length - 2; size > 0; size = size ~/ 2) {
        for (int at = best.steps.length - 1 - size; at >= 1; at -= size) {
          await attempt(RealFault([...best.steps]..removeRange(at, at + size)));
        }
      }
      log?.call('${best.steps.length - 1} edits');
    }

    await fewerEdits();
    await attempt(best.map(_uncommented));
    for (int size = 1 << 30; ;) {
      await pass('directives', () => all((p) => p.$3.isDirective), _without);
      await pass(
        'declarations',
        () => all((p) => p.$2.isEmpty && !p.$3.isDirective),
        _without,
      );
      await pass('members', () => all((p) => p.$2.isNotEmpty), _without);
      await pass('bodies', () => all((p) => !p.$3.isDirective), _emptied);
      await fewerEdits();
      final int now = best.first.files.values.fold(
        0,
        (sum, t) => sum + t.length,
      );
      if (now < 20000) {
        await pass(
          'lines',
          () => [
            for (final MapEntry(:key, :value) in best.first.files.entries)
              if (key.endsWith('.dart')) ..._lines(key, value),
          ],
          (fault, lines) => fault.map(
            (program) => program.withFiles({
              for (final path in <String>{for (final line in lines) line.$1})
                path: [
                  for (final line in _lines(path, program.files[path]!))
                    if (!lines.contains(line)) line.$2,
                ].join('\n'),
            }),
          ),
        );
      }
      if (now >= size * 0.9) return best;
      size = now;
    }
  }

  /// [fault] with only the files that its programs lead to.
  static RealFault _reached(RealFault fault) {
    final paths = <String>{'/packages.json'};
    for (final RealStep step in fault.steps) {
      paths.addAll(ProgramIndex().reach(step.program, _entry));
    }
    return fault.map(
      (program) => RealProgram({
        for (final MapEntry(:key, :value) in program.files.entries)
          if (paths.contains(key)) key: value,
      }),
    );
  }

  /// [fault] without the declarations that do not compile, or null. The steps
  /// that had errors may have them.
  Future<RealFault?> _repaired(RealFault fault) async {
    final files = TestFiles(_platform, tracksWidgets: tracksWidgets)
      ..replace(fault.first.files);
    final compiler = AppCompiler(files, stock: true);
    var now = fault;
    var started = false;
    try {
      for (var round = 0; round < 25; round++) {
        RealProgram? program;
        for (final RealStep step in now.steps) {
          if (step.hasErrors) continue;
          final Set<String> changed = files.replace(step.program.files);
          if (started) compiler.invalidate(changed);
          started = true;
          await stockCompile(compiler);
          if (compiler.errors.isNotEmpty) {
            program = step.program;
            break;
          }
          compiler.accept();
        }
        if (program == null) return now;
        final wrong = <_Piece>{};
        for (final String error in compiler.errors) {
          final RegExpMatch? match = _place.firstMatch(error);
          final String? text = program.files[match?[1]];
          if (match == null || text == null) continue;
          final int offset = _offset(
            text,
            int.parse(match[2]!),
            int.parse(match[3]!),
          );
          _Piece? inner;
          int length = text.length + 1;
          for (final MapEntry(key: piece, value: p) in _pieces(
            match[1]!,
            text,
          ).entries) {
            final (int start, int end) = (_start(p), _end(p));
            if (start <= offset && offset <= end && end - start < length) {
              inner = piece;
              length = end - start;
            }
          }
          if (inner != null) wrong.add(inner);
        }
        if (wrong.isEmpty) return null;
        now = _without(now, wrong);
      }
    } on StockFault {
      return null;
    }
    return null;
  }

  static int _offset(String text, int line, int column) {
    var at = 0;
    for (var i = 1; i < line; i++) {
      at = text.indexOf('\n', at) + 1;
    }
    return at + column - 1;
  }

  static int _start(Place p) => p.first.charOffset;
  static int _end(Place p) => p.last.charOffset + p.last.charCount;

  /// The lines of a file, each with its number among those that are the same.
  static List<(String, String, int)> _lines(String path, String text) {
    final counts = <String, int>{};
    return [
      for (final line in text.split('\n'))
        if (line.trim().isNotEmpty)
          (path, line, counts[line] = (counts[line] ?? 0) + 1),
    ];
  }

  static final Map<String, Map<_Piece, Place>> _cache = {};

  static Map<_Piece, Place> _pieces(String path, String text) {
    if (_cache.length > 2000) _cache.clear();
    return _cache['$path\n$text'] ??= () {
      final result = <_Piece, Place>{};
      for (final Place place in ParsedFile(text).places) {
        for (var i = 0; ; i++) {
          final (String, String, Kind, String, int) piece = (
            path,
            place.inside,
            place.kind,
            place.name,
            i,
          );
          if (result.containsKey(piece)) continue;
          result[piece] = place;
          break;
        }
      }
      return result;
    }();
  }

  static RealFault _changed(
    RealFault fault,
    Set<_Piece> pieces,
    (int, int, String)? Function(Place, String) change,
  ) {
    final paths = <String>{for (final piece in pieces) piece.$1};
    RealProgram of(RealProgram program) => program.withFiles({
      for (final path in paths)
        if (program.files[path] case final String text)
          path: () {
            final changes = <(int, int, String)>[
              for (final MapEntry(:key, :value) in _pieces(path, text).entries)
                if (pieces.contains(key))
                  if (change(value, text) case final (int, int, String) c) c,
            ]..sort((a, b) => a.$1 - b.$1);
            final result = StringBuffer();
            var at = 0;
            for (final (int start, int end, String by) in changes) {
              if (start < at) continue;
              result
                ..write(text.substring(at, start))
                ..write(by);
              at = end;
            }
            result.write(text.substring(at));
            return '$result'.replaceAll(RegExp(r'\n\s*\n+'), '\n');
          }(),
    });
    return fault.map(of);
  }

  static RealFault _without(RealFault fault, Set<_Piece> pieces) =>
      _changed(fault, pieces, (place, text) {
        int end = _end(place);
        if (place.kind == Kind.enumValue && place.last.next!.lexeme == ',') {
          end = place.last.next!.charOffset + 1;
        }
        return (_start(place), end, '');
      });

  /// Functions that throw, and constructors without a body.
  static RealFault _emptied(RealFault fault, Set<_Piece> pieces) => _changed(
    fault,
    pieces,
    (place, text) {
      Token t = place.rest;
      final int start = t.charOffset;
      final bool isConstructor =
          place.kind == Kind.constructor || place.kind == Kind.constConstructor;
      if (isConstructor) {
        return t.lexeme == ';' ? null : (start, _end(place), ';');
      }
      if (place.parameters == null && place.kind != Kind.getter) return null;
      var word = '';
      if (t.lexeme == 'async') {
        word = 'async ';
        t = t.next!;
      }
      if (t.lexeme == '*' || t.lexeme.startsWith('sync')) return null;
      if (t.lexeme != '{' && t.lexeme != '=>') return null;
      return (start, _end(place), '$word=> throw 0;');
    },
  );

  static RealProgram _uncommented(RealProgram program) => RealProgram({
    for (final MapEntry(:key, :value) in program.files.entries)
      key: key.endsWith('.dart')
          ? value.replaceAll(RegExp(r'^\s*//.*\n', multiLine: true), '')
          : value,
  });
}
