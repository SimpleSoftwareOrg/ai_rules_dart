import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../dart_test_yaml.dart';

Map<String, Object?> _asMap(Object? value) =>
    (value! as Map).cast<String, Object?>();

Map<String, Object?> _metadata({List<String> tags = const []}) => {
  'testOn': null,
  'timeout': {
    'duration': const Duration(seconds: 60).inMicroseconds,
    'scaleFactor': null,
  },
  'skip': null,
  'skipReason': null,
  'verboseTrace': null,
  'chainStackTraces': null,
  'retry': null,
  'tags': tags.toList(),
  'onPlatform': const <Object?>[],
  'forTag': const <String, Object?>{},
  'languageVersionComment': null,
};

void main() {
  group('DartTestYaml', () {
    test('no file leaves the run unchanged', () {
      expect(
        readDartTestYaml(const {}, (_) => fail('must not resolve a runfile')),
        isNull,
      );
      final Map<String, Object?> base = _metadata(tags: ['lib']);
      expect(
        applyDartTestYaml(base, DartTestYaml.parse(const {})),
        base,
      );
    });

    test('tag skip applies as forTag metadata and is reported', () {
      final yaml = DartTestYaml.parse({
        'tags': {
          'slow': {'skip': 'slow tag'},
        },
      });
      expect(yaml.warnings, isEmpty);

      final Map<String, Object?> applied = applyDartTestYaml(
        _metadata(),
        yaml,
      );
      final Map<String, Object?> forTag = _asMap(applied['forTag']);
      final Map<String, Object?> slow = _asMap(forTag['slow']);
      expect(slow['skip'], isTrue);
      expect(slow['skipReason'], 'slow tag');
      expect(slow['timeout'], {'duration': null, 'scaleFactor': 1});

      final Map<String, dynamic> root = {
        'type': 'group',
        'metadata': {
          'tags': <String>[],
        },
        'entries': [
          {
            'type': 'test',
            'name': 'slow case',
            'metadata': {
              'tags': ['slow'],
              'skip': false,
              'retry': null,
            },
          },
          {
            'type': 'test',
            'name': 'other case',
            'metadata': {
              'tags': <String>[],
              'skip': false,
              'retry': null,
            },
          },
        ],
      };
      final List<String> lines = dartTestYamlReportLines(yaml, root);
      expect(lines, hasLength(1));
      expect(lines.single, contains('would skip "slow case" (slow tag)'));
      expect(lines.single, contains('dart_test_yaml = "apply"'));

      final List<String> skipped = dartTestYamlSkippedLines(yaml, root);
      expect(skipped, [
        'flutter_test: dart_test.yaml skipped "slow case" (slow tag)',
      ]);

      final Map<String, dynamic> appliedRoot = {
        'type': 'group',
        'metadata': {
          'tags': <String>[],
        },
        'entries': [
          {
            'type': 'test',
            'name': 'slow case',
            'metadata': {
              'tags': ['slow'],
              'skip': true,
              'skipReason': 'slow tag',
              'retry': null,
            },
          },
        ],
      };
      expect(dartTestYamlSkippedLines(yaml, appliedRoot), [
        'flutter_test: dart_test.yaml skipped "slow case" (slow tag)',
      ]);
    });

    test('top-level skip reason wins over a tag reason', () {
      final yaml = DartTestYaml.parse({
        'skip': 'top level',
        'tags': {
          'slow': {'skip': 'slow tag'},
        },
      });
      final Map<String, dynamic> root = {
        'type': 'group',
        'entries': [
          {
            'type': 'test',
            'name': 'slow case',
            'metadata': {
              'tags': ['slow'],
              'skip': false,
              'retry': null,
            },
          },
        ],
      };
      expect(dartTestYamlReportLines(yaml, root), [
        'flutter_test: dart_test.yaml would skip "slow case" (top level); set dart_test_yaml = "apply" to apply',
      ]);
    });

    test('report names retry changes and leaves skipped cases now skipped', () {
      final yaml = DartTestYaml.parse({
        'tags': {
          'slow': {'retry': '2'},
        },
      });
      final Map<String, dynamic> root = {
        'type': 'group',
        'entries': [
          {
            'type': 'test',
            'name': 'would retry',
            'metadata': {
              'tags': ['slow'],
              'retry': null,
            },
          },
          {
            'type': 'test',
            'name': 'already retries',
            'metadata': {
              'tags': ['slow'],
              'retry': 3,
            },
          },
          {
            'type': 'test',
            'name': 'unmatched',
            'metadata': {'tags': <String>[], 'retry': null},
          },
        ],
      };
      final List<String> lines = dartTestYamlReportLines(yaml, root);
      expect(lines, hasLength(1));
      expect(lines.single, contains('would retry "would retry"'));
      expect(lines.single, contains('retry: 2'));
      expect(lines.single, contains('dart_test_yaml = "apply"'));
    });

    test('top-level settings apply to the suite metadata', () {
      final yaml = DartTestYaml.parse({
        'skip': 'all broken',
        'retry': '2',
        'timeout': '2x',
        'add_tags': ['suite'],
      });
      final Map<String, Object?> applied = applyDartTestYaml(
        _metadata(tags: ['lib']),
        yaml,
      );
      expect(applied['skip'], isTrue);
      expect(applied['skipReason'], 'all broken');
      expect(applied['retry'], 2);
      expect(applied['tags'], ['lib', 'suite']);
      // 60s is twice package:test's 30s default, and the file doubles it.
      expect(applied['timeout'], {'duration': null, 'scaleFactor': 4.0});
    });

    test('timeout formats serialize as package:test expects', () {
      expect(parseDartTestTimeout('none').serialize(), 'none');
      expect(parseDartTestTimeout('2x').serialize(), {
        'duration': null,
        'scaleFactor': 2.0,
      });
      expect(parseDartTestTimeout('1m 30s').serialize(), {
        'duration': const Duration(seconds: 90).inMicroseconds,
        'scaleFactor': null,
      });
      expect(
        () => parseDartTestTimeout('soon'),
        throwsA(isA<FormatException>()),
      );

      final yaml = DartTestYaml.parse({
        'timeout': 'none',
      });
      final Map<String, Object?> applied = applyDartTestYaml(
        _metadata(),
        yaml,
      );
      expect(applied['timeout'], 'none');
    });

    test('a tag timeout multiplies the case limit or replaces it', () {
      final tagFactor = DartTestYaml.parse({
        'tags': {
          'slow': {'timeout': '2x'},
        },
      });
      final Map<String, Object?> factorApplied = applyDartTestYaml(
        _metadata(),
        tagFactor,
      );
      expect(factorApplied['timeout'], {
        'duration': null,
        'scaleFactor': 2.0,
      });
      final Map<String, Object?> factorTag = _asMap(
        _asMap(factorApplied['forTag'])['slow'],
      );
      expect(factorTag['timeout'], {'duration': null, 'scaleFactor': 2.0});

      final tagDuration = DartTestYaml.parse({
        'tags': {
          'slow': {'timeout': '30s'},
        },
      });
      final Map<String, Object?> durationApplied = applyDartTestYaml(
        _metadata(),
        tagDuration,
      );
      expect(durationApplied['timeout'], {
        'duration': null,
        'scaleFactor': 2.0,
      });
      final Map<String, Object?> durationTag = _asMap(
        _asMap(durationApplied['forTag'])['slow'],
      );
      // The root's 2x base factor multiplies the stored 15s back to 30s.
      expect(durationTag['timeout'], {
        'duration': const Duration(seconds: 15).inMicroseconds,
        'scaleFactor': null,
      });
    });

    test(
      'unsupported keys warn once each and include warns without applying',
      () {
        final yaml = DartTestYaml.parse({
          'platforms': ['chrome'],
          'concurrency': '1',
          'include': 'other.yaml',
          'reporter': 'json',
          'tags': {
            'slow': {'skip': true, 'test_on': 'vm'},
            'fast': {'test_on': 'vm'},
          },
        });
        expect(yaml.warnings, [
          'flutter_test: dart_test.yaml key "platforms" has no effect',
          'flutter_test: dart_test.yaml key "concurrency" has no effect',
          'flutter_test: dart_test.yaml key "include" has no effect',
          'flutter_test: dart_test.yaml key "reporter" has no effect',
          'flutter_test: dart_test.yaml key "test_on" has no effect',
        ]);
        expect(yaml.top.hasEffect, isFalse);
        expect(yaml.tags['slow']!.skip, isTrue);
      },
    );

    test('a boolean selector tag name warns, is ignored, keeps processing', () {
      final yaml = DartTestYaml.parse({
        'tags': {
          'slow': {'skip': true},
          'chrome || slow': {'skip': true},
        },
      });
      expect(yaml.tags.keys, ['slow']);
      expect(yaml.warnings, [
        'flutter_test: dart_test.yaml tag selector "chrome || slow" has no effect',
      ]);
      final Map<String, Object?> applied = applyDartTestYaml(
        _metadata(),
        yaml,
      );
      expect(_asMap(applied['forTag']).keys, ['slow']);
    });

    test('reads the converted JSON file and validates the mode', () {
      final Directory dir = Directory.systemTemp.createTempSync(
        'dart_test_yaml_test_',
      );
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final file = File('${dir.path}/dart_test.yaml.json')
        ..writeAsStringSync(
          '${json.encode({
            'file': 'dart_test.yaml',
            'doc': 0,
            'duplicate_keys': false,
            'data': {
              'tags': {
                'slow': {'retry': '1'},
              },
            },
          })}\n',
        );
      final DartTestYaml? read = readDartTestYaml(
        {
          'FLUTTER_TEST_DART_TEST_YAML': 'dart_test.yaml.json',
          'FLUTTER_TEST_DART_TEST_YAML_MODE': 'apply',
        },
        (_) => file.path,
      );
      expect(read, isNotNull);
      expect(read!.mode, DartTestYamlMode.apply);
      expect(read.tags['slow']!.retry, 1);
      expect(
        () => readDartTestYaml(
          {
            'FLUTTER_TEST_DART_TEST_YAML': 'dart_test.yaml.json',
            'FLUTTER_TEST_DART_TEST_YAML_MODE': 'bogus',
          },
          (_) => file.path,
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('FLUTTER_TEST_DART_TEST_YAML_MODE'),
          ),
        ),
      );
      final empty = File('${dir.path}/empty.json')..writeAsStringSync('');
      final DartTestYaml? emptyRead = readDartTestYaml(
        {'FLUTTER_TEST_DART_TEST_YAML': 'empty.json'},
        (_) => empty.path,
      );
      expect(emptyRead, isNotNull);
      expect(emptyRead!.top.hasEffect, isFalse);
      final duplicate = File('${dir.path}/duplicate.json')
        ..writeAsStringSync(
          json.encode({
            'file': 'dart_test.yaml',
            'doc': 0,
            'duplicate_keys': true,
            'data': {
              'skip': true,
            },
          }),
        );
      expect(
        () => readDartTestYaml(
          {'FLUTTER_TEST_DART_TEST_YAML': 'duplicate.json'},
          (_) => duplicate.path,
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('repeats a key'),
          ),
        ),
      );
    });
  });
}
