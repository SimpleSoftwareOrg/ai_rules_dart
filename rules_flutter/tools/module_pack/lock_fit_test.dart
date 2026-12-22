// The locks of the packs must be ones the Flutter SDK of the rules allows,
// or no project's package:flutter has their key: `renew.sh` writes them again.
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

/// Whether [version] is [constraint], or is in the range of its caret.
bool allows(String constraint, String version) {
  if (!constraint.startsWith('^')) return constraint == version;
  List<int> parts(String v) => v.split('.').map(int.parse).toList();
  final List<int> low = parts(constraint.substring(1));
  final List<int> got = parts(version);
  final breaking = low.first == 0 ? 1 : 0;
  for (var i = 0; i <= breaking; i++) {
    if (got[i] != low[i]) return false;
  }
  for (int i = breaking + 1; i < low.length; i++) {
    if (got[i] != low[i]) return got[i] > low[i];
  }
  return true;
}

void main(List<String> args) {
  final runfiles = Runfiles.create();
  YamlMap read(String path) =>
      loadYaml(File(runfiles.rlocation(path)).readAsStringSync()) as YamlMap;

  test('caret ranges', () {
    expect(allows('^1.18.3', '1.19.0'), isTrue);
    expect(allows('^1.18.3', '1.18.2'), isFalse);
    expect(allows('^0.13.0', '0.14.0'), isFalse);
    expect(allows('0.7.12', '0.7.13'), isFalse);
  });

  for (final String lock in args.skip(2)) {
    test('${lock.split('/').last} fits the Flutter SDK', () {
      final locked = read(lock)['packages'] as YamlMap;
      String has(Object? name) => '${(locked[name] as YamlMap?)?['version']}';
      final unfit = <String>[
        for (final String pubspec in args.take(2))
          for (final MapEntry(:key, :value)
              in (read(pubspec)['dependencies'] as YamlMap).entries)
            if (value is String && !allows(value, has(key)))
              '$key: the SDK wants $value, the lock has ${has(key)}',
      ];
      expect(unfit, isEmpty);
    });
  }
}
