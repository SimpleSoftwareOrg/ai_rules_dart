/// Compares the reload compiler with the stock compiler (see README.md).
library;

// The front end's own libraries: it has no others for this.
// ignore_for_file: implementation_imports
import 'dart:io';
import 'dart:typed_data';

import 'package:front_end/src/base/narrow_reload.dart' show NarrowReload;

import 'case_runs.dart';
import 'generator.dart';
import 'names.dart';
import 'program.dart';
import 'real_check.dart';
import 'real_replay.dart';
import 'real_series.dart';
import 'series.dart';
import 'session.dart';

const _usage =
    '''
reload_series COMMAND --platform=FILE [OPTIONS]

  series      random programs and edits:
                --seed=1 --seeds=1   the first seed, and how many
                --programs=4         how many programs for each seed
                --edits=40           how many edits of each program
                --program=N          only the program of that number
                --kind=TEXT          only programs of names.dart, and of their
                                     edits those with TEXT in their name
                --throws             our part of the compiler throws on purpose
                                     in every edit, somewhere
                --show               the programs, and every edit as it is made
                --shrink             takes out of a fault what it does not need
                --told               only counts the faults that the compiler
                                     tells, and goes on
  cases       the small programs of cases.dart
                --only=TEXT          those with TEXT in their name
                --show               the errors after each edit
                --all                with --broken: also those that do not
                                     say that they need the rule
  comparison  checks that the comparison sees a wrong library
$realUsage
$replayUsage
  rules       the names of the rules that can be left out

  --broken=RULE leaves out a rule of the reload compiler, and `cases` runs those
  that need it, which all have to differ. --broken=throw throws on purpose
  wherever the compiler takes the narrow way: nothing may differ.

The exit code is 1 when something differs or is missed.''';

Future<void> main(List<String> arguments) async {
  final options = <String, String>{
    for (final a in arguments)
      if (a.startsWith('--'))
        a.substring(2).split('=').first: a.contains('=')
            ? a.substring(a.indexOf('=') + 1)
            : '',
  };
  final String command = arguments.firstWhere(
    (a) => !a.startsWith('--'),
    orElse: () => 'help',
  );
  int number(String name, int byDefault) =>
      int.parse(options[name] ?? '$byDefault');
  if (command == 'rules') return NarrowReload.rules.forEach(stdout.writeln);
  final String? file = options['platform'];
  final String? broken = options['broken'];
  if (file == null ||
      broken != null && ![...NarrowReload.rules, 'throw'].contains(broken)) {
    stdout.writeln(_usage);
    exitCode = 2;
    return;
  }
  final Uint8List platform = File(file).readAsBytesSync();
  NarrowReload.broken = broken;
  Session.takesTold = options.containsKey('told');
  int report(List<String> wrong) {
    wrong.forEach(stdout.writeln);
    return wrong.isEmpty ? 0 : 1;
  }

  exitCode = switch (command) {
    'series' => await _series(
      platform,
      seed: number('seed', 1),
      seeds: number('seeds', 1),
      programs: number('programs', 4),
      edits: number('edits', 40),
      only: options.containsKey('program') ? number('program', 0) : null,
      show: options.containsKey('show'),
      small: options.containsKey('shrink'),
      kind: options['kind'],
      throws: options.containsKey('throws'),
    ),
    'cases' => report(
      await runCases(
        platform,
        log: stdout.writeln,
        only: options['only'],
        broken: broken,
        all: options.containsKey('all'),
        show: options.containsKey('show'),
      ),
    ),
    'real' => await runReal(platform, options),
    'replay' => await runReplay(platform, options),
    'comparison' => report([
      ...await checkComparison(platform),
      ...checkRealEdits(),
    ]),
    _ => 2,
  };
  if (exitCode == 2) stdout.writeln(_usage);
}

Future<int> _series(
  Uint8List platform, {
  required int seed,
  required int seeds,
  required int programs,
  required int edits,
  required int? only,
  required bool show,
  required bool small,
  required String? kind,
  required bool throws,
}) async {
  final counts = Counts();
  final kinds = <String, int>{};
  var started = 0;
  var faults = 0;
  var stockCrashes = 0;
  var stockWrong = 0;
  for (var s = seed; s < seed + seeds; s++) {
    for (int p = only ?? 0; p < (only == null ? programs : only + 1); p++) {
      final ProgramResult result = await runProgram(
        platform,
        seed: s,
        number: p,
        edits: edits,
        kind: kind,
        throws: throws,
        log: show ? stdout.writeln : null,
      );
      if (result.stockFault case final StockFault fault) {
        fault.isCrash ? stockCrashes++ : stockWrong++;
        if (show || !fault.isCrash) {
          stdout.writeln(
            'the stock compiler was wrong in seed $s, program $p: '
            '${fault.what}',
          );
        }
      }
      if (!result.started) continue;
      started++;
      counts.add(result.counts);
      result.kinds.forEach((k, v) => kinds[k] = (kinds[k] ?? 0) + v);
      Fault? fault = result.fault;
      if (fault == null) continue;
      faults++;
      stdout.writeln(
        'FAULT seed $s, program $p, edit ${fault.steps.length - 1} '
        '(${fault.steps.last.what})\n${fault.description}\n'
        'again: --seed=$s --program=$p --edits=$edits --show --shrink',
      );
      if (small) {
        fault = await shrink(
          platform,
          fault,
          log: show ? stdout.writeln : null,
        );
        stdout.writeln('SMALLEST\n${_written(fault)}\n${fault.description}');
      }
    }
  }
  final List<String> never = [
    for (final kind in Generator.editKinds.followedBy(NamesGenerator.editKinds))
      if (!kinds.containsKey('edit $kind')) 'edit $kind',
    for (final shape in Shape.values)
      if (!kinds.containsKey('declaration ${shape.name}'))
        'declaration ${shape.name}',
    for (final kind in MemberKind.values)
      if (!kinds.containsKey('member ${kind.name}')) 'member ${kind.name}',
  ];
  stdout.writeln(
    'seeds $seed to ${seed + seeds - 1}: $started programs, '
    '${counts.same} edits the same (${counts.withErrors} with errors), '
    '$faults faults; the stock compiler crashed '
    '$stockCrashes times and was wrong $stockWrong times\n'
    'libraries compiled: stock ${counts.stockLibraries}, '
    'reload ${counts.reloadLibraries}; '
    '${counts.otherOrder} with methods in another order; '
    '${counts.forwarders} forwarders with another default value; '
    '${counts.trackedTypes} types with the place of a widget; '
    '${counts.castsTwice} casts made twice; '
    'errors: ${counts.fewerMessages} edits with fewer, '
    '${counts.moreMessages} with more, '
    '${counts.otherContext} with other context; '
    '${counts.fell} faults told and not counted; '
    '${counts.missed} changes missed before a restart\n'
    'left to the stock way: ${counts.wide}\n'
    'kinds: $kinds\n'
    'never: $never',
  );
  return faults == 0 ? 0 : 1;
}

/// The steps of a fault as files: all of the first program, and then those
/// that an edit changes.
String _written(Fault fault) {
  final text = StringBuffer();
  if (fault.fromKernel) text.writeln('(started from a kernel file)');
  if (fault.programs.first.tracksWidgets) text.writeln('(tracks widgets)');
  Map<String, String> before = const {};
  for (final (int i, Program program) in fault.programs.indexed) {
    if (i > 0) {
      final Step step = fault.steps[i - 1];
      text.writeln(
        '======== edit $i: ${step.what}'
        '${step.restart ? ', restart' : ''}${step.reject ? ', rejected' : ''}'
        '${step.throwsAfter == null ? '' : ', throws after ${step.throwsAfter}'}',
      );
    }
    final Map<String, String> files = program.files;
    for (final String path in {...before.keys, ...files.keys}) {
      if (before[path] == files[path]) continue;
      text.writeln('---- $path\n${files[path] ?? '(deleted)'}');
    }
    before = files;
  }
  return '$text';
}
