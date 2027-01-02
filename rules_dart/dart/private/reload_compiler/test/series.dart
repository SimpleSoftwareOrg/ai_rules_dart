/// Random edits on random programs, from a seed.
library;

import 'dart:math';
import 'dart:typed_data';

import 'compiler.dart';
import 'generator.dart';
import 'names.dart';
import 'program.dart';
import 'session.dart';

/// A difference between the two compilers, with what led to it.
class Fault {
  Fault(
    this.description,
    this.programs,
    this.steps, {
    required this.fromKernel,
  });

  final String description;

  /// The first program, and the one after each of [steps].
  final List<Program> programs;
  final List<Step> steps;
  final bool fromKernel;
}

/// What one random program came to.
class ProgramResult {
  Counts counts = Counts();

  /// How often each kind of edit, of declaration and of member was in a step
  /// that both compiled.
  final Map<String, int> kinds = {};
  Fault? fault;

  /// How the stock compiler failed, which ended the program.
  StockFault? stockFault;

  /// Whether the program could be made to compile at all.
  bool started = false;

  void _count(String kind) => kinds[kind] = (kinds[kind] ?? 0) + 1;
}

/// The program without all that does not compile, or null when that does not
/// end.
Future<Program?> _compiling(Uint8List platform, Program program) async {
  final files = TestFiles(platform, tracksWidgets: program.tracksWidgets)
    ..replace(program.files);
  final compiler = AppCompiler(files, stock: true);
  for (var round = 0; round < 60; round++) {
    await stockCompile(compiler);
    if (compiler.errors.isEmpty) return program;
    final Program next = withoutErrors(program, compiler.errors);
    if (identical(next, program)) return null;
    program = next;
    compiler.invalidate(files.replace(program.files));
  }
  return null;
}

final _place = RegExp(r'org-dartlang-test://(/\S+?\.dart):(\d+):');

/// [program] without the pieces that [errors] are in.
Program withoutErrors(Program program, List<String> errors) {
  final paths = <String>{};
  final Map<String, List<(String, String)>> lines = program.lines;
  for (final error in errors) {
    final RegExpMatch? match = _place.firstMatch(error);
    if (match == null) continue;
    final int line = int.parse(match[2]!) - 1;
    final List<(String, String)>? file = lines[match[1]!];
    if (file == null || line >= file.length) continue;
    paths.add(file[line].$2);
  }
  return paths.fold(program, (left, path) => left.without(path));
}

/// Runs the random program number [number] of [seed] through [edits] edits,
/// and stops at the first fault. With [kind] the edits are those of
/// [NamesGenerator] whose name has that text. With [throws] the reload compiler
/// throws in every edit, after some of its calls.
Future<ProgramResult> runProgram(
  Uint8List platform, {
  required int seed,
  required int number,
  required int edits,
  String? kind,
  bool throws = false,
  void Function(String line)? log,
}) async {
  final result = ProgramResult();
  try {
    await _run(
      platform,
      result,
      seed: seed,
      number: number,
      edits: edits,
      kind: kind,
      throws: throws,
      log: log,
    );
  } on StockFault catch (fault) {
    result.stockFault = fault;
  }
  return result;
}

Future<void> _run(
  Uint8List platform,
  ProgramResult result, {
  required int seed,
  required int number,
  required int edits,
  String? kind,
  bool throws = false,
  void Function(String line)? log,
}) async {
  final int start = seed * 1000 + number;
  final ProgramSource generator = number.isOdd || kind != null
      ? NamesGenerator(start, kind: kind)
      : Generator(start);
  final Program? first = await _compiling(
    platform,
    generator.program(4 + number % 5),
  );
  if (first == null) return;
  result.started = true;
  first.files.forEach((path, text) => log?.call('---- $path\n$text'));
  final bool fromKernel = generator.once(4);
  final Session session = await Session.start(
    platform,
    first.files,
    fromKernel: fromKernel,
    tracksWidgets: first.tracksWidgets,
    goesOn: isLess,
  );
  final programs = <Program>[first];
  final steps = <Step>[];
  final throwing = Random(start);
  Program good = first;
  var brokenFor = 0;
  for (var i = 0; i < edits; i++) {
    final Program now = programs.last;
    final kinds = <String>[];
    var after = now;
    if (session.errors.isNotEmpty && (brokenFor > 2 || !generator.once(4))) {
      if (generator.once(4)) {
        after = withoutErrors(now, session.errors);
        kinds.add('repair');
      }
      if (identical(after, now)) {
        after = good;
        kinds
          ..clear()
          ..add('undo');
      }
    } else {
      // Mostly one edit, sometimes of two or three files at once.
      for (var more = true; more; more = generator.once(4)) {
        final ({String kind, String place, Program after})? edit = generator
            .edit(after);
        if (edit == null) continue;
        after = edit.after;
        kinds.add('${edit.kind}: ${edit.place}');
      }
      if (kinds.isEmpty) continue;
    }
    final step = Step(
      after.files,
      what: kinds.join(', '),
      restart: generator.once(15),
      reject: generator.once(12),
      // Few calls more often than many: a simple edit makes only some.
      throwsAfter: throws ? throwing.nextInt(1 << throwing.nextInt(6)) : null,
    );
    programs.add(after);
    steps.add(step);
    final String? fault;
    try {
      fault = await session.take(step);
    } finally {
      result.counts = session.counts;
    }
    final String state = [
      if (step.restart) 'restart',
      if (session.errors.isNotEmpty) '${session.errors.length} errors',
      if (session.errors.isEmpty && step.reject) 'rejected',
    ].join(', ');
    log?.call('$number.$i ${step.what} ($state)');
    if (fault != null) {
      result.fault = Fault(fault, programs, steps, fromKernel: fromKernel);
      break;
    }
    for (final kind in kinds) {
      result._count('edit ${kind.split(':').first}');
    }
    if (session.errors.isNotEmpty) {
      brokenFor++;
      continue;
    }
    if (brokenFor > 0) result._count('after errors');
    brokenFor = 0;
    good = after;
    if (step.restart) result._count('restart');
    if (step.reject) result._count('reject');
    if (fromKernel) result._count('from kernel');
  }
  if (result.fault == null) {
    // The whole program at the end, as the server writes it.
    final last = Step(good.files, what: 'the end', restart: true);
    programs.add(good);
    steps.add(last);
    final String? fault = await session.take(last);
    if (fault != null) {
      result.fault = Fault(fault, programs, steps, fromKernel: fromKernel);
    }
  }
  for (final Library library in good.libraries.values) {
    if (library.hasPart) result._count('part');
    for (final Directive i in library.imports.values) {
      if (i.isDeferred) result._count('deferred import');
      if (i.prefix.isNotEmpty && !i.isDeferred) result._count('prefix');
      if (i.hidden.isNotEmpty) result._count('hide');
      if (i.shown != null) result._count('show');
    }
    for (final Declaration d in library.declarations.values) {
      result._count('declaration ${d.shape.name}');
      for (final Member m in d.members.values) {
        result._count('member ${m.kind.name}');
      }
    }
  }
}

/// Runs the steps of a fault again, and gives the fault it ends in or null.
Future<String?> _replay(
  Uint8List platform,
  Fault fault,
  List<Program> programs,
  List<Step> steps,
) async {
  final check = AppCompiler(
    TestFiles(platform, tracksWidgets: programs.first.tracksWidgets)
      ..replace(programs.first.files),
    stock: true,
  );
  await stockCompile(check);
  if (check.errors.isNotEmpty) return null;
  final Session session = await Session.start(
    platform,
    programs.first.files,
    fromKernel: fault.fromKernel,
    tracksWidgets: programs.first.tracksWidgets,
    goesOn: isLess,
  );
  for (final (int i, Step step) in steps.indexed) {
    final String? found = await session.take(
      step.withFiles(programs[i + 1].files),
    );
    if (found != null) return i == steps.length - 1 ? found : null;
  }
  return null;
}

/// Takes out of [fault] what it does not need: steps first, and then pieces of
/// the program in all steps at once.
Future<Fault> shrink(
  Uint8List platform,
  Fault fault, {
  void Function(String line)? log,
}) async {
  // The kind of the fault stays: a crash does not turn into a difference.
  String kindOf(String text) => text.split(':').first.split(' ').first;
  final String kind = kindOf(fault.description);
  var best = fault;
  Future<bool> attempt(
    List<Program> programs,
    List<Step> steps, {
    bool? fromKernel,
  }) async {
    final next = Fault(
      '',
      programs,
      steps,
      fromKernel: fromKernel ?? best.fromKernel,
    );
    String? found;
    try {
      found = await _replay(platform, next, programs, steps);
    } on StockFault {
      return false;
    }
    if (found == null || kindOf(found) != kind) return false;
    best = Fault(found, programs, steps, fromKernel: next.fromKernel);
    return true;
  }

  if (best.fromKernel) {
    await attempt(best.programs, best.steps, fromKernel: false);
  }
  // Start later: from the last program that leads to the fault by itself.
  for (var i = 1; i < best.steps.length; i++) {
    final int from = fault.steps.length - i;
    if (await attempt(
      fault.programs.sublist(from),
      fault.steps.sublist(from),
    )) {
      break;
    }
  }
  for (int i = best.steps.length - 2; i >= 0; i--) {
    final List<Program> programs = [...best.programs]..removeAt(i + 1);
    final List<Step> steps = [...best.steps]..removeAt(i);
    await attempt(programs, steps);
  }
  for (final (int i, Step step) in [...best.steps].indexed) {
    if (!step.restart && !step.reject) continue;
    final List<Step> steps = [...best.steps];
    steps[i] = Step(step.files, what: step.what, throwsAfter: step.throwsAfter);
    await attempt(best.programs, steps);
  }
  for (var smaller = true; smaller;) {
    smaller = false;
    final pieces = <String>{for (final p in best.programs) ...p.pieces};
    for (final piece in pieces) {
      final List<Program> programs = [
        for (final p in best.programs) p.without(piece),
      ];
      if (await attempt(programs, best.steps)) smaller = true;
    }
    log?.call('${pieces.length} pieces left');
  }
  return best;
}
