/// The checked-in numbers of `harness/ios_spm_vs_stock.py` say the rules-built iOS app is faster than
/// stock's with nothing changed, with one Dart edit and with a warm disk cache (slice 11 of
/// `docs/swiftpm-model.md`). The test reads `results/ios_spm_vs_stock.tsv`: it does not measure.
library;

import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

/// The cases the rules must win, with the reason for each in the message of a failure.
const List<String> mustWin = <String>[
  'nothing_changed',
  'dart_edit',
  'clean_warm_cache',
];

/// The medians by `case` then `side` (seconds; null for `unmeasured`), from the TSV text.
Map<String, Map<String, double?>> parse(String tsv) {
  final result = <String, Map<String, double?>>{};
  final List<String> lines = tsv.trim().split('\n');
  if (lines.first.split('\t').take(3).join('\t') != 'case\tside\tmedian_s') {
    throw FormatException('unexpected header: ${lines.first}');
  }
  for (final String line in lines.skip(1)) {
    final List<String> f = line.split('\t');
    result.putIfAbsent(f[0], () => {})[f[1]] = double.tryParse(f[2]);
  }
  return result;
}

/// What is wrong with [tsv], one line each; empty when the rules win every case in [mustWin].
List<String> problems(String tsv) {
  final Map<String, Map<String, double?>> m = parse(tsv);
  final out = <String>[];
  for (final String c in mustWin) {
    final double? stock = m[c]?['stock'];
    final double? rules = m[c]?['rules'];
    if (stock == null || rules == null) {
      out.add(
        '$c: not measured (a number that was not measured is called unmeasured, and it fails here)',
      );
    } else if (rules >= stock) {
      out.add(
        '$c: rules $rules s is not faster than stock $stock s; '
        'put the --profile critical path in the document and file an issue',
      );
    }
  }
  return out;
}

void main() {
  test(
    'the checked-in numbers have the rules faster in every case that must win',
    () {
      final String path = Runfiles.create().rlocation(
        Platform.environment['IOS_SPM_VS_STOCK_TSV']!,
      );
      expect(problems(File(path).readAsStringSync()), isEmpty);
    },
  );

  const header = 'case\tside\tmedian_s\tmin_s\tmax_s\truns\n';
  String rows(double nothing, double dart, double warm) =>
      '${header}nothing_changed\tstock\t5\t5\t5\t5\nnothing_changed\trules\t$nothing\t1\t1\t5\n'
      'dart_edit\tstock\t9\t9\t9\t5\ndart_edit\trules\t$dart\t1\t1\t5\n'
      'clean_warm_cache\tstock\t40\t40\t40\t5\nclean_warm_cache\trules\t$warm\t1\t1\t5\n';

  test('the check passes when the rules are faster', () {
    expect(problems(rows(1, 2, 20)), isEmpty);
  });

  test('the check names each case in which the rules are not faster', () {
    final List<String> p = problems(rows(6, 2, 40));
    expect(p, hasLength(2));
    expect(p[0], startsWith('nothing_changed:'));
    expect(p[1], startsWith('clean_warm_cache:'));
  });

  test('a case that is unmeasured fails', () {
    const t =
        '${header}nothing_changed\tstock\t5\t5\t5\t5\nnothing_changed\trules\tunmeasured\t-\t-\t0\n';
    expect(problems(t), hasLength(3));
  });
}
