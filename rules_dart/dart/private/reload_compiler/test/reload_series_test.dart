// The reload compiler gives the program that the stock compiler gives, after
// every edit of the fixed cases and of random series with fixed seeds; and this
// test would notice if it did not. README.md says what is compared.
import 'package:test/test.dart';

import 'launcher.dart';

/// Random programs with other seeds are for `run.dart`. These are as many as a
/// small machine compiles in well under a minute.
const _series = [
  'series',
  '--seed=53',
  '--seeds=4',
  '--programs=4',
  '--edits=40',
];

void main(List<String> arguments) {
  final program = SeriesProgram(arguments.single);

  Future<String> passes(List<String> arguments) async {
    final (int code, String output) = await program.run(arguments);
    expect(code, 0, reason: '${arguments.join(' ')}\n$output');
    return output;
  }

  test('random edits', () async {
    final String output = await passes(_series);
    // All that the generator can make is in them.
    expect(output, contains('\nnever: []\n'));
  });

  test('the fixed cases', () async {
    printOnFailure(await passes(['cases']));
  });

  test('a fault of the compiler is answered with the right program', () async {
    await passes(['cases', '--broken=throw']);
  });

  test('a fault anywhere in the compiler is answered the same way', () async {
    final String output = await passes(const [
      'series',
      '--seed=61',
      '--seeds=2',
      '--programs=2',
      '--edits=40',
      '--throws',
    ]);
    expect(output, isNot(contains(' 0 faults told')));
  });

  test('the comparison sees what is wrong in a program', () async {
    await passes(['comparison']);
  });

  test('every rule of the compiler is needed, and missed', () async {
    final List<String> rules = (await passes(['rules'])).trim().split('\n');
    expect(rules, isNotEmpty);
    for (final rule in rules) {
      await passes(['cases', '--broken=$rule']);
    }
  });
}
