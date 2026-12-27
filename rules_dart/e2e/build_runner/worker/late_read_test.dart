/// What `//dart/tests/late_read:late_read_test` of the rules does with every
/// other worker, for the one of `dart_build_runner`: a file is saved between
/// Bazel's look at it and the worker's read, and is put back while another file
/// is edited (#1741).
library;

import 'package:late_read_driver/late_read.dart';
import 'package:test/test.dart';

const _model = 'pkgs/transitive_model/lib/model.dart';
const _edited = 'pkgs/transitive_model/lib/stamped.dart';

/// Every file of the action that a person can save, but for [_edited]: a text
/// in it, and what is saved in its place.
const Map<String, (String, String)> _saves = {
  _model: ('String id', 'int id'),
  'pkgs/transitive_core/lib/core.dart': ("String title = ''", 'int title = 0'),
  'pkgs/transitive_mid/lib/mid.dart': ('int size = 0', "String size = ''"),
  // The language version, which decides how the output is formatted.
  'pkgs/transitive_model/pubspec.yaml': ('sdk: ^3.13.0', 'sdk: ^3.0.0'),
};

void main(List<String> arguments) {
  final [String requests, ...List<String> workers] = arguments;
  final List<WorkerAction> actions = WorkerAction.read(requests);

  test('covers every worker that the rules cannot run themselves', () {
    expect([for (final action in actions) action.mnemonic], workers);
  });

  final WorkerAction action = actions.single;
  test('names every file that a person can save', () {
    expect(action.sources, unorderedEquals([_edited, ..._saves.keys]));
  });

  for (final MapEntry(key: path, value: (right, late)) in _saves.entries) {
    test('$path saved while a build runs', () async {
      final replay = Replay(action, requestFlags: ['--timings'], json: true);
      final text = replay.read(path);
      final edited = replay.read(_edited);
      Future<Answer> edit(int n) async {
        replay.write(_edited, edited.replaceAll('Stamped', 'Stamped$n'));
        final answer = await replay.ask();
        expect(answer.exitCode, 0, reason: answer.log);
        return answer;
      }

      replay.write(path, '$text# before\n'.replaceFirst('#', _comment(path)));
      await edit(0);
      // The outputs of the file not edited come from what the worker keeps.
      expect((await edit(1)).log, contains(' 1 skipped, 1 output'));

      replay.write(path, text);
      final seen = replay.look();
      expect(text, contains(right));
      replay.write(path, text.replaceFirst(right, late));
      await replay.ask(seen);
      replay.write(path, text);

      // The digests of the late request once more, then another edit.
      for (final ask in [replay.ask, () => edit(2)]) {
        final kept = await ask();
        final fresh = await replay.askFresh();
        expect(fresh.exitCode, 0, reason: fresh.log);
        // This worker still has the fault. With its cure all outputs are equal.
        expect(_generated(kept), isNot(_generated(fresh)));
      }
      await replay.close();
    });
  }
}

/// What was generated for [_model], which is not edited.
String _generated(Answer answer) => answer.outputs.entries
    .singleWhere((output) => output.key.endsWith('/model.g.dart'))
    .value;

String _comment(String path) => path.endsWith('.dart') ? '//' : '#';
