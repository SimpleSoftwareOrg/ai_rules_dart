// `flutter/dev.bazelrc` holds only opt-in settings, each under its config and
// backed by a paired A/B measurement, and keeps CI and remote builds untouched.
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

/// Allowed `--flag=value` settings in `flutter/dev.bazelrc` by the config that
/// holds them, each admitted by a paired A/B measurement (issue #925).
///
/// `fast_tests` is no part of `dev`: its label resolves only in a workspace that
/// calls the module `rules_flutter`, and `--config=dev` must work in every one.
const Map<String, Set<String>> _known = {
  'build:dev': {'--strategy=ObjcCompile=local'},
  'build:fast_tests': {
    '--@rules_flutter//flutter:test_snapshot_kind=compiled',
  },
};

/// Flag prefixes/substrings that must never appear in `flutter/dev.bazelrc`.
const List<String> _forbidden = [
  'lockfile_mode',
  'spawn_strategy',
  'check_visibility',
  'noexperimental_check_',
  'ignore_',
  'remote_',
  'sandbox',
];

void main(List<String> args) {
  final runfiles = Runfiles.create();
  final List<List<String>> settings = [
    for (final String l in File(runfiles.rlocation(args[0])).readAsLinesSync())
      if (l.trim().isNotEmpty && !l.trim().startsWith('#'))
        l.trim().split(RegExp(r'\s+')),
  ];
  final String readme = File(runfiles.rlocation(args[1])).readAsStringSync();

  test('has at least one setting', () => expect(settings, isNotEmpty));

  for (final words in settings) {
    test('`${words.join(' ')}` is an opt-in measured setting', () {
      expect(words.length, 2, reason: 'one flag per line');
      expect(
        _known,
        contains(words[0]),
        reason:
            'must be under a build config so query/mod and CI are untouched',
      );
      final int eq = words[1].indexOf('=');
      expect(eq, greaterThan(0), reason: 'expected --flag=value');
      final String flag = words[1].substring(0, eq);
      for (final String bad in _forbidden) {
        expect(flag, isNot(contains(bad)));
      }
      expect(
        _known[words[0]],
        contains(words[1]),
        reason: 'measure it first, then list it',
      );
    });
  }

  test('every known setting is used', () {
    final Set<String> used = {
      for (final List<String> w in settings) w.join(' '),
    };
    final Set<String> expected = {
      for (final MapEntry<String, Set<String>> e in _known.entries)
        for (final String v in e.value) '${e.key} $v',
    };
    expect(used, expected);
  });

  test('README documents flutter/dev.bazelrc and its CI/remote caveat', () {
    expect(readme, contains('flutter/dev.bazelrc'));
    expect(readme, contains('build:dev --strategy=ObjcCompile=local'));
    expect(readme, contains('--config=dev'));
    expect(readme, contains('--config=fast_tests'));
    expect(readme, contains('Keep it out of CI and remote builds'));
  });
}
