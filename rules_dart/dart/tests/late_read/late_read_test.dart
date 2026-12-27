/// Runs every worker of the rules over Bazel's worker protocol with a file
/// that is saved between Bazel's look at it and the worker's read, and is then
/// put back while another file is edited (#1741). What the worker answers from
/// then on must be what a new process answers.
///
/// Bazel gives a worker the digests it took before the request. A worker that
/// keeps what it read under those digests, without a look at whether it read
/// the same bytes, serves the late text for as long as it lives.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:late_read_driver/late_read.dart';
import 'package:test/test.dart';

const _a = 'dart/tests/late_read/fixture/lib/a.dart';
const _b = 'dart/tests/late_read/fixture/lib/b.dart';
const _options = 'analysis_options.yaml';

/// The `int` of `a.dart` is a `String` in the late text, which changes its
/// outline, its kernel and what `b.dart` may do with it. Only the late text is
/// formatted, so a check that remembers it as clean lets the right one pass.
const Save _type = (
  path: _a,
  first: 'final a = 0;\n',
  right: 'final a  = 1;\n',
  late: "final a = 'late';\n",
);

/// Another `int`, so that no error gives the late text away.
const Save _value = (
  path: _a,
  first: 'final a = 0;\n',
  right: 'final a  = 1;\n',
  late: 'final a = 2;\n',
);

/// Only the late options forbid the quotes of `b.dart`.
const Save _lints = (
  path: _options,
  first: 'linter:\n  rules: []\n',
  right: '# right\nlinter:\n  rules: []\n',
  late: 'linter:\n  rules:\n    - prefer_single_quotes\n',
);

/// How a worker is made to keep something of the small fixture.
typedef _Case = ({
  /// The mnemonic of the action to replay. A package of 2,048 files has workers
  /// of its own, with the same program: [flags] has it keep the small fixture.
  String action,

  /// Startup flags beside those of the rule.
  List<String> flags,

  /// What the worker's log says of a request it answered from what it keeps,
  /// or null for one that keeps nothing.
  Pattern? kept,

  /// What is saved: every file of the action that a person can save.
  List<Save> saves,
});

const _lintFlags = [
  '--analysis-session-min-files=1',
  '--analysis-store-min-inputs=0',
  '--analysis-cache-dir={root}/store',
];

const _Case _analyze = (
  action: 'DartAnalyze',
  flags: _lintFlags,
  kept: 'session=hit',
  saves: [_type, _value, _lints],
);
const _Case _summarize = (
  action: 'DartAnalyzerSummary',
  flags: _lintFlags,
  kept: 'session=hit',
  saves: [_type, _value],
);
const Map<String, _Case> _cases = {
  'DartAnalyze': _analyze,
  'DartAnalyzeBig': _analyze,
  'DartAnalyzerSummary': _summarize,
  'DartAnalyzerSummaryBig': _summarize,
  'DartBuildRunnerOutline': (
    action: 'DartBuildRunnerOutline',
    flags: [],
    kept: null,
    saves: [_type, _value],
  ),
  'DartFormat': (
    action: 'DartFormat',
    flags: [],
    kept: 'remembered=1',
    saves: [_type, _value],
  ),
  'DartKernel': (
    action: 'DartKernel',
    flags: ['--keep-edited-min-sources=1'],
    kept: 'state=module-kept',
    saves: [_type, _value],
  ),
  'DartKernelBig': (
    action: 'DartKernel',
    flags: ['--keep-module-min-sources=1'],
    kept: 'state=module-kept',
    saves: [_type, _value],
  ),
  // Every input is the output of another action, and none can be saved.
  'DartKernelLink': (
    action: 'DartKernelLink',
    flags: [],
    kept: 'hits=2 reads=0',
    saves: [],
  ),
};

/// `b.dart` before the late save, right for either type of `a`.
String _either(int n) =>
    "import 'a.dart';\n\nfinal Object b = [a];\nfinal c$n = \"$n\";\n";

/// `b.dart` once the file is put back, right only for the `int`.
String _number(int n) =>
    "import 'a.dart';\n\nfinal int b = a;\nfinal c$n = \"$n\";\n";

/// The formatter ends with `Formatted 2 files (1 changed) in 0.01 seconds.`
String _withoutTime(String log) =>
    log.replaceAll(RegExp(r'in [\d.]+ seconds'), '');

void main(List<String> arguments) {
  final [String requests, String outlines, ...List<String> workers] = arguments;
  final Map<String, WorkerAction> actions = {
    for (final list in [requests, outlines])
      for (final WorkerAction action in WorkerAction.read(list))
        action.mnemonic: action,
  };

  test('covers every worker of the rules', () {
    expect(_cases.keys, unorderedEquals(workers));
  });

  for (final MapEntry(key: mnemonic, value: _Case worker) in _cases.entries) {
    // Windows makes the links of the execution root only for administrators.
    // The format check needs few inputs, which are copied there.
    if (Platform.isWindows && mnemonic != 'DartFormat') continue;
    final WorkerAction action = actions[worker.action]!;
    group(mnemonic, () {
      late Replay replay;
      setUp(() => replay = Replay(action, flags: worker.flags));

      Future<void> compare(String why) async {
        final Answer kept = await replay.ask();
        final Answer fresh = await replay.askFresh();
        expect(kept.exitCode, fresh.exitCode, reason: '$why: ${kept.log}');
        expect(_withoutTime(kept.log), _withoutTime(fresh.log), reason: why);
        expect(kept.outputs.keys, fresh.outputs.keys, reason: why);
        expect(
          [
            for (final path in fresh.outputs.keys)
              if (kept.outputs[path] != fresh.outputs[path]) path,
          ],
          isEmpty,
          reason: '$why: these outputs differ',
        );
      }

      test('names every file that a person can save', () {
        expect([
          for (final path in action.sources)
            if (path != _b && !path.contains('_fixture/')) path,
        ], unorderedEquals({for (final Save save in worker.saves) save.path}));
      });

      if (worker.saves.isEmpty) {
        test('answers what a new process answers', () async {
          await compare('first');
          await compare('second');
          expect((await replay.close()).split('\n')[1], contains(worker.kept));
        });
      }

      for (final Save save in worker.saves) {
        test('${save.path} saved as ${json.encode(save.late)}', () async {
          for (final (:String path, :String first, right: _, late: _)
              in worker.saves) {
            replay.write(path, first);
          }
          for (var n = 0; n < 3; n++) {
            replay.write(_b, _either(n));
            await compare('edit $n');
          }
          replay.write(save.path, save.right);
          final Map<String, Uint8List> seen = replay.look();
          replay.write(save.path, save.late);
          await replay.ask(seen);
          replay.write(save.path, save.right);
          // The digests of the late request once more.
          await compare('put back');
          for (var n = 3; n < 5; n++) {
            replay.write(_b, _number(n));
            await compare('put back, edit $n');
          }
          final String log = await replay.close();
          printOnFailure(log);
          final List<String> requests = [
            for (final String line in log.split('\n'))
              if (line.contains(': timing ')) line,
          ];
          // Else this test would compare one new process with another.
          if (worker.kept case final Pattern kept) {
            expect(requests[2], contains(kept));
          } else {
            expect(requests, isEmpty);
          }
        });
      }
    });
  }
}
