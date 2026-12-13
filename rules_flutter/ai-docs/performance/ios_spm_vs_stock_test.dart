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

/// Every case of the harness: each is measured on both sides (none is unmeasured any more), and only
/// [mustWin] must also be faster on the rules' side.
const List<String> allCases = <String>[
  'clean_downloads',
  'clean_warm_cache',
  'nothing_changed',
  'dart_edit',
  'swift_edit_comment',
  'swift_edit_signature',
  'plugin_added',
  // Where the clean build's time goes (issue #311): tools from a disk cache, and an app without plugins. Their
  // stock side is a clean stock build (stock has no tool cache), measured again in the same run.
  'tools_cached_all',
  'tools_cached_dart',
  'tools_cached_swift',
  'no_plugins',
];

/// The medians by `case` then `side` (seconds; null for `unmeasured`, which fails the test), from the TSV text.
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
  for (final String c in allCases) {
    for (final side in <String>['stock', 'rules']) {
      if (m[c]?[side] == null) {
        out.add(
          '$c: $side is unmeasured or missing; every case is measured on both sides',
        );
      }
    }
  }
  for (final String c in mustWin) {
    final double? stock = m[c]?['stock'];
    final double? rules = m[c]?['rules'];
    if (stock == null || rules == null) {
      continue; // reported above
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
  // The cases that need not win (the rules may be slower there), measured on both sides.
  const others =
      'clean_downloads\tstock\t25\t25\t25\t5\nclean_downloads\trules\t34\t34\t34\t5\n'
      'swift_edit_comment\tstock\t10\t10\t10\t5\nswift_edit_comment\trules\t3\t3\t3\t5\n'
      'swift_edit_signature\tstock\t10\t10\t10\t5\nswift_edit_signature\trules\t4\t4\t4\t5\n'
      'plugin_added\tstock\t12\t12\t12\t5\nplugin_added\trules\t9\t9\t9\t5\n'
      'tools_cached_all\tstock\t25\t25\t25\t5\ntools_cached_all\trules\t23\t23\t23\t5\n'
      'tools_cached_dart\tstock\t25\t25\t25\t5\ntools_cached_dart\trules\t34\t34\t34\t5\n'
      'tools_cached_swift\tstock\t25\t25\t25\t5\ntools_cached_swift\trules\t28\t28\t28\t4\n'
      'no_plugins\tstock\t7\t7\t7\t5\nno_plugins\trules\t28\t28\t28\t5\n';
  String rows(double nothing, double dart, double warm) =>
      '${header}nothing_changed\tstock\t5\t5\t5\t5\nnothing_changed\trules\t$nothing\t1\t1\t5\n'
      'dart_edit\tstock\t9\t9\t9\t5\ndart_edit\trules\t$dart\t1\t1\t5\n'
      'clean_warm_cache\tstock\t40\t40\t40\t5\nclean_warm_cache\trules\t$warm\t1\t1\t5\n$others';

  test('the check passes when the rules are faster', () {
    expect(problems(rows(1, 2, 20)), isEmpty);
  });

  test('the check names each case in which the rules are not faster', () {
    final List<String> p = problems(rows(6, 2, 40));
    expect(p, hasLength(2));
    expect(p[0], startsWith('nothing_changed:'));
    expect(p[1], startsWith('clean_warm_cache:'));
  });

  test('each new case of issue #311 fails the check when it is missing or unmeasured', () {
    for (final c in <String>[
      'tools_cached_all',
      'tools_cached_dart',
      'tools_cached_swift',
      'no_plugins',
    ]) {
      final String missing = rows(
        1,
        2,
        20,
      ).split('\n').where((String l) => !l.startsWith('$c\t')).join('\n');
      expect(problems(missing), hasLength(2), reason: c);
      final String unmeasured = rows(1, 2, 20).replaceFirst(
        RegExp('$c\\tstock\\t[^\\t]*\\t[^\\t]*\\t[^\\t]*\\t5'),
        '$c\tstock\tunmeasured\t-\t-\t0',
      );
      expect(
        problems(unmeasured).single,
        startsWith('$c: stock is unmeasured'),
      );
    }
  });

  test('a case that is unmeasured fails, a case that is missing too', () {
    final String t = rows(1, 2, 20).replaceFirst(
      'plugin_added\trules\t9\t9\t9\t5',
      'plugin_added\trules\tunmeasured\t-\t-\t0',
    );
    final List<String> p = problems(t);
    expect(p, hasLength(1));
    expect(p.single, startsWith('plugin_added: rules is unmeasured'));
    expect(problems(header), hasLength(allCases.length * 2));
  });
}
