// How `flutter_test` applies Bazel's test protocol to a `RemoteListener` tree.
import 'package:test/test.dart';

import '../bazel_test_protocol.dart';

/// A test entry, named in full as `package:test` names it.
Map<String, dynamic> _test(String name) => {'type': 'test', 'name': name};

/// A test entry carrying `package:test` metadata tags.
Map<String, dynamic> _taggedTest(String name, List<String> tags) => {
  'type': 'test',
  'name': name,
  'metadata': {'tags': tags},
};

Map<String, dynamic> _group(
  String name,
  List<Map<String, dynamic>> entries, {
  bool fixtures = false,
}) => {
  'type': 'group',
  'name': name,
  'entries': entries,
  if (fixtures) 'setUpAll': _test('$name (setUpAll)'),
  if (fixtures) 'tearDownAll': _test('$name (tearDownAll)'),
};

/// A suite shaped like `bazel_protocol_test.dart` in e2e/hello_world, with a
/// fourth test so three shards split it unevenly.
Map<String, dynamic> _suite() => _group('', [
  _group('outer', [
    _test('outer runs its setUpAll once'),
    _test('outer ignores a per-test timeout'),
    _group('outer inner', [
      _test('outer inner is reached through both groups'),
    ]),
  ], fixtures: true),
  _test('a widget test is a case like any other'),
]);

/// A suite with tags at every level `package:test` reports them: group tags
/// and test tags. Library-level `@Tags` ride on the root group; they get
/// their own suite below so they do not colour this one.
Map<String, dynamic> _taggedSuite() => _group('', [
  _taggedTest('untagged case', []),
  _taggedTest('slow case', ['slow']),
  {
    'type': 'group',
    'name': 'golden group',
    'metadata': {
      'tags': ['golden'],
    },
    'entries': [_test('golden group case')],
    'setUpAll': _test('golden group (setUpAll)'),
    'tearDownAll': _test('golden group (tearDownAll)'),
  },
  _group('mixed group', [
    _taggedTest('mixed group slow case', ['slow']),
    _taggedTest('mixed group golden slow case', ['golden', 'slow']),
  ]),
]);

/// A suite whose root group carries a library-level `@Tags`, as `package:test`
/// reports it: every test in the file inherits it.
Map<String, dynamic> _libraryTaggedSuite() => {
  'type': 'group',
  'name': '',
  'metadata': {
    'tags': ['library'],
  },
  'entries': [_test('first case'), _test('second case')],
};

List<String> _names(Map<String, dynamic>? group) => [
  for (final entry in group?['entries'] as List? ?? const [])
    if ((entry as Map)['type'] == 'group')
      ..._names(entry.cast<String, dynamic>())
    else
      entry['name'] as String,
];

void main() {
  group('TestSelection', () {
    test('keeps the whole tree when nothing narrows it', () {
      final selection = TestSelection.fromEnvironment(const {});
      expect(selection.narrows, isFalse);
      expect(_names(selection.select(_suite())), hasLength(4));
    });

    test('--test_filter is a regular expression over the full name', () {
      final selection = TestSelection.fromEnvironment(const {
        'TESTBRIDGE_TEST_ONLY': r'inner|widget\b',
      });
      expect(_names(selection.select(_suite())), [
        'outer inner is reached through both groups',
        'a widget test is a case like any other',
      ]);
    });

    test('a group the filter empties goes, fixtures and all', () {
      final selection = TestSelection.fromEnvironment(const {
        'TESTBRIDGE_TEST_ONLY': 'widget',
      });
      final Map<String, dynamic> selected = selection.select(_suite())!;
      expect(selected['entries'], hasLength(1));
      expect(_names(selected), ['a widget test is a case like any other']);
    });

    test('a group that keeps a test keeps its fixtures', () {
      final selection = TestSelection.fromEnvironment(const {
        'TESTBRIDGE_TEST_ONLY': 'setUpAll once',
      });
      final dynamic outer =
          (selection.select(_suite())!['entries'] as List).single;
      expect((outer as Map)['setUpAll'], isNotNull);
      expect(outer['tearDownAll'], isNotNull);
    });

    test('a filter that matches nothing leaves no tree', () {
      final selection = TestSelection.fromEnvironment(const {
        'TESTBRIDGE_TEST_ONLY': 'no such test',
      });
      expect(selection.narrows, isTrue);
      expect(selection.select(_suite()), isNull);
    });

    test(
      'shards split the tests into contiguous shares, each exactly once',
      () {
        final List<List<String>> shards = [
          for (var i = 0; i < 3; i++)
            _names(
              TestSelection.fromEnvironment({
                'TEST_TOTAL_SHARDS': '3',
                'TEST_SHARD_INDEX': '$i',
              }).select(_suite()),
            ),
        ];
        expect(shards.expand((s) => s), _names(_suite()));
        expect(shards.map((s) => s.length), [1, 2, 1]);
      },
    );

    test('a shard with no share has no tree, and passes', () {
      final selection = TestSelection.fromEnvironment(const {
        // Four tests over eight shards: shard 0 takes [0, 1), shard 1 the
        // empty [1, 1).
        'TEST_TOTAL_SHARDS': '8',
        'TEST_SHARD_INDEX': '1',
      });
      expect(selection.narrows, isTrue);
      expect(selection.select(_suite()), isNull);
    });

    test('the filter applies before the shards split what is left', () {
      final List<List<String>> shards = [
        for (var i = 0; i < 2; i++)
          _names(
            TestSelection.fromEnvironment({
              'TESTBRIDGE_TEST_ONLY': 'outer',
              'TEST_TOTAL_SHARDS': '2',
              'TEST_SHARD_INDEX': '$i',
            }).select(_suite()),
          ),
      ];
      expect(shards.expand((s) => s), hasLength(3));
      expect(shards.expand((s) => s), everyElement(contains('outer')));
    });

    test('refuses a filter that is not a regular expression', () {
      expect(
        () =>
            TestSelection.fromEnvironment(const {'TESTBRIDGE_TEST_ONLY': '('}),
        throwsFormatException,
      );
    });

    test('refuses shard numbers Bazel would not send', () {
      expect(
        () => TestSelection.fromEnvironment(const {
          'TEST_TOTAL_SHARDS': 'two',
          'TEST_SHARD_INDEX': '0',
        }),
        throwsFormatException,
      );
      expect(
        () => TestSelection.fromEnvironment(const {
          'TEST_TOTAL_SHARDS': '2',
          'TEST_SHARD_INDEX': '2',
        }),
        throwsFormatException,
      );
    });

    test('exclude_tags drops every test carrying an excluded tag', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_EXCLUDE_TAGS': 'golden',
      });
      expect(selection.narrows, isTrue);
      expect(_names(selection.select(_taggedSuite())), [
        'untagged case',
        'slow case',
        'mixed group slow case',
      ]);
    });

    test('exclude_tags is comma-separated, trimmed, and skips empties', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_EXCLUDE_TAGS': ' golden ,, slow ',
      });
      expect(_names(selection.select(_taggedSuite())), ['untagged case']);
    });

    test('include_tags keeps only tests carrying an included tag', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS': 'slow',
      });
      expect(selection.narrows, isTrue);
      expect(_names(selection.select(_taggedSuite())), [
        'slow case',
        'mixed group slow case',
        'mixed group golden slow case',
      ]);
    });

    test(
      'several include_tags mean ALL of them, as flutter test intersects',
      () {
        final selection = TestSelection.fromEnvironment(const {
          'FLUTTER_TEST_TAGS': 'slow,golden',
        });
        expect(_names(selection.select(_taggedSuite())), [
          'mixed group golden slow case',
        ]);
      },
    );

    test('comma-separated include_tags trim and skip empties', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS': ' slow ,, golden ',
      });
      expect(_names(selection.select(_taggedSuite())), [
        'mixed group golden slow case',
      ]);
    });

    test('an include_tags entry is a boolean selector: &&', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS': 'slow && golden',
      });
      expect(_names(selection.select(_taggedSuite())), [
        'mixed group golden slow case',
      ]);
    });

    test('an include_tags entry is a boolean selector: ||', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS': 'slow || golden',
      });
      expect(_names(selection.select(_taggedSuite())), [
        'slow case',
        'golden group case',
        'mixed group slow case',
        'mixed group golden slow case',
      ]);
    });

    test('an include_tags entry is a boolean selector: !', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS': '!slow',
      });
      expect(_names(selection.select(_taggedSuite())), [
        'untagged case',
        'golden group case',
      ]);
    });

    test('an include_tags entry is a boolean selector: parentheses', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS': '(slow || golden) && !golden',
      });
      expect(_names(selection.select(_taggedSuite())), [
        'slow case',
        'mixed group slow case',
      ]);
    });

    test('attribute entries join the same intersection', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS_ATTR': 'slow,golden',
      });
      expect(_names(selection.select(_taggedSuite())), [
        'mixed group golden slow case',
      ]);
    });

    test('exclude_tags drops tests matching ANY selector', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_EXCLUDE_TAGS': 'golden || slow',
      });
      expect(_names(selection.select(_taggedSuite())), ['untagged case']);
    });

    test('exclude_tags entries are selectors too: !', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_EXCLUDE_TAGS': '!slow',
      });
      expect(_names(selection.select(_taggedSuite())), [
        'slow case',
        'mixed group slow case',
        'mixed group golden slow case',
      ]);
    });

    test('an entry that is not a boolean selector is an error', () {
      expect(
        () => TestSelection.fromEnvironment(const {
          'FLUTTER_TEST_TAGS': 'slow &&',
        }),
        throwsFormatException,
      );
      expect(
        () => TestSelection.fromEnvironment(const {
          'FLUTTER_TEST_TAGS_ATTR': 'slow &&',
        }),
        throwsFormatException,
      );
      expect(
        () => TestSelection.fromEnvironment(const {
          'FLUTTER_TEST_EXCLUDE_TAGS': '(slow',
        }),
        throwsFormatException,
      );
    });

    test('an attribute include selection that matches nothing fails', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS_ATTR': 'nosuchtag',
      });
      expect(selection.narrows, isTrue);
      expect(() => selection.select(_taggedSuite()), throwsFormatException);
    });

    test('an attribute selector that matches nothing fails', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS_ATTR': 'slow && golden && nosuchtag',
      });
      expect(() => selection.select(_taggedSuite()), throwsFormatException);
    });

    test('the typo guard runs before sharding', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS_ATTR': 'nosuchtag',
        'TEST_TOTAL_SHARDS': '8',
        'TEST_SHARD_INDEX': '1',
      });
      expect(() => selection.select(_taggedSuite()), throwsFormatException);
    });

    test('an attribute selection the filter empties still passes', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS_ATTR': 'slow',
        'TESTBRIDGE_TEST_ONLY': 'no such test',
      });
      expect(selection.select(_taggedSuite()), isNull);
    });

    test('an attribute selection a shard empties still passes', () {
      final selection = TestSelection.fromEnvironment(const {
        // Three slow tests over eight shards: shard 2 draws the empty [1, 1).
        'FLUTTER_TEST_TAGS_ATTR': 'slow',
        'TEST_TOTAL_SHARDS': '8',
        'TEST_SHARD_INDEX': '2',
      });
      expect(selection.select(_taggedSuite()), isNull);
    });

    test('a --test_env value clears the typo guard with the attribute', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS': '',
        'FLUTTER_TEST_TAGS_ATTR': 'nosuchtag',
      });
      expect(selection.narrows, isFalse);
      expect(_names(selection.select(_taggedSuite())), hasLength(5));
    });

    test('a --test_env selection that matches nothing passes', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS': 'nosuchtag',
        'FLUTTER_TEST_TAGS_ATTR': 'nosuchattrtag',
      });
      expect(selection.narrows, isTrue);
      expect(selection.select(_taggedSuite()), isNull);
    });

    test('exclusion wins over inclusion', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS': 'slow',
        'FLUTTER_TEST_EXCLUDE_TAGS': 'golden',
      });
      expect(_names(selection.select(_taggedSuite())), [
        'slow case',
        'mixed group slow case',
      ]);
    });

    test('a group tag reaches every case in the group', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS': 'golden',
      });
      expect(_names(selection.select(_taggedSuite())), [
        'golden group case',
        'mixed group golden slow case',
      ]);
    });

    test('a library-level tag on the root group reaches every test', () {
      final keeping = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS': 'library',
      });
      expect(_names(keeping.select(_libraryTaggedSuite())), [
        'first case',
        'second case',
      ]);
      final dropping = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_EXCLUDE_TAGS': 'library',
      });
      expect(dropping.narrows, isTrue);
      expect(dropping.select(_libraryTaggedSuite()), isNull);
    });

    test('a group the tags empty goes, fixtures and all', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS': 'slow',
      });
      final Map<String, dynamic> selected = selection.select(_taggedSuite())!;
      expect(_names(selected), [
        'slow case',
        'mixed group slow case',
        'mixed group golden slow case',
      ]);
      final entries = selected['entries'] as List;
      // The golden group kept nothing, so its setUpAll/tearDownAll went with
      // it; the mixed group kept tests, so it stays.
      expect(entries, hasLength(2));
    });

    test('tags apply before the filter and the shards split what is left', () {
      final List<List<String>> shards = [
        for (var i = 0; i < 2; i++)
          _names(
            TestSelection.fromEnvironment({
              'FLUTTER_TEST_EXCLUDE_TAGS': 'golden',
              'TESTBRIDGE_TEST_ONLY': 'case',
              'TEST_TOTAL_SHARDS': '2',
              'TEST_SHARD_INDEX': '$i',
            }).select(_taggedSuite()),
          ),
      ];
      expect(shards.expand((s) => s), hasLength(3));
      expect(
        shards.expand((s) => s),
        everyElement(isNot(contains('golden'))),
      );
    });

    test('a --test_env tag selection that matches nothing passes', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS': 'nosuchtag',
      });
      expect(selection.narrows, isTrue);
      expect(selection.select(_taggedSuite()), isNull);
    });

    test('the rule forwards attributes under _ATTR keys', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_TAGS_ATTR': 'slow',
        'FLUTTER_TEST_EXCLUDE_TAGS_ATTR': 'golden',
      });
      expect(selection.narrows, isTrue);
      expect(_names(selection.select(_taggedSuite())), [
        'slow case',
        'mixed group slow case',
      ]);
    });

    test('a --test_env value overrides the attribute', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_EXCLUDE_TAGS': 'slow',
        'FLUTTER_TEST_EXCLUDE_TAGS_ATTR': 'golden',
      });
      expect(_names(selection.select(_taggedSuite())), [
        'untagged case',
        'golden group case',
      ]);
    });

    test('an empty --test_env value clears the attribute', () {
      final selection = TestSelection.fromEnvironment(const {
        'FLUTTER_TEST_EXCLUDE_TAGS': '',
        'FLUTTER_TEST_EXCLUDE_TAGS_ATTR': 'golden',
      });
      expect(selection.narrows, isFalse);
      expect(_names(selection.select(_taggedSuite())), [
        'untagged case',
        'slow case',
        'golden group case',
        'mixed group slow case',
        'mixed group golden slow case',
      ]);
    });
  });

  group('junitXml', () {
    final String xml = junitXml([
      TestCaseResult.passed(
        'adds <two> & "two"',
        const Duration(milliseconds: 1500),
        'printed\n',
      ),
      TestCaseResult.failed(
        'fails',
        Duration.zero,
        '',
        failureType: 'TestFailure',
        message: 'Expected: 1\nActual: 2',
        detail: 'TestFailure: Expected: 1\nActual: 2',
      ),
      TestCaseResult.failed(
        'throws',
        Duration.zero,
        '',
        failureType: 'StateError',
        message: 'bad state',
        detail: 'StateError: bad state',
      ),
      TestCaseResult.skipped('skipped'),
    ], suiteName: 'test/foo_test.dart');

    test('counts each outcome on the suite', () {
      expect(
        xml,
        contains(
          '<testsuite name="test/foo_test.dart" tests="4" failures="1" '
          'errors="1" skipped="1" time="1.500">',
        ),
      );
    });

    test('keeps a failed expectation apart from an error', () {
      expect(xml, contains('<failure message="Expected: 1">'));
      expect(xml, contains('<error message="bad state">'));
    });

    test('escapes names and carries what the case printed', () {
      expect(xml, contains('name="adds &lt;two&gt; &amp; &quot;two&quot;"'));
      expect(xml, contains('<system-out>printed\n</system-out>'));
      expect(xml, contains('<skipped/>'));
    });

    test('replaces what XML cannot hold, such as colour codes', () {
      final String coloured = junitXml([
        TestCaseResult.failed(
          'nul\x00',
          Duration.zero,
          '\x1B[31mred\x1B[0m\t\r\n',
          failureType: 'StateError',
          message: 'bad\x07',
          detail: 'bad\uFFFF',
        ),
      ], suiteName: 'test/foo_test.dart');
      expect(coloured, contains('name="nul\uFFFD"'));
      expect(
        coloured,
        contains('<error message="bad\uFFFD">bad\uFFFD</error>'),
      );
      expect(coloured, contains('\uFFFD[31mred\uFFFD[0m\t\r\n'));
    });
  });

  group('testerWorkingDirectory', () {
    bool exists(String path) =>
        {'/r/_main/', '/r/_main/app/', '/r/other/pkg/'}.contains(path);

    test('is the project directory under the workspace root', () {
      expect(
        testerWorkingDirectory(
          {'FLUTTER_TEST_PROJECT_DIR': 'app'},
          '/r/_main',
          exists,
        ),
        '/r/_main/app/',
      );
    });

    test('is normalised for a project of another repository', () {
      expect(
        testerWorkingDirectory(
          {'FLUTTER_TEST_PROJECT_DIR': '../other/pkg'},
          '/r/_main',
          exists,
        ),
        '/r/other/pkg/',
      );
    });

    test('is the workspace root for a project there, or none', () {
      for (final env in [
        <String, String>{},
        {'FLUTTER_TEST_PROJECT_DIR': ''},
        {'FLUTTER_TEST_PROJECT_DIR': 'absent'},
      ]) {
        expect(testerWorkingDirectory(env, '/r/_main', exists), '/r/_main/');
      }
    });
  });

  group('resolveTestRunfiles', () {
    Map<String, String> env({
      String? baseDill = 'base-key',
      String? part = 'part-key',
      String? snapshot = 'snap-key',
      String? assets = 'assets-key',
    }) => {
      'FLUTTER_TEST_TESTER': 'tester-key',
      'FLUTTER_TEST_ICU': 'icu-key',
      'FLUTTER_TEST_DILL': 'dill-key',
      'FLUTTER_TEST_BASE_DILL': ?baseDill,
      'FLUTTER_TEST_PART': ?part,
      'FLUTTER_TEST_SNAPSHOT': ?snapshot,
      'FLUTTER_TEST_ASSETS': ?assets,
    };

    String rlocation(String key) => '/runfiles/$key';

    bool exists(Set<String> present, String path) => present.contains(path);

    Set<String> allPresent() => {
      '/runfiles/tester-key',
      '/runfiles/icu-key',
      '/runfiles/dill-key',
      '/runfiles/base-key',
      '/runfiles/part-key',
      '/runfiles/snap-key',
      '/runfiles/snap-key/$vmSnapshotDataFile',
      '/runfiles/snap-key/$vmSnapshotInstrFile',
      '/runfiles/assets-key',
    };

    test('resolves every runfile the rule hands the runner', () {
      final Set<String> present = allPresent();
      final TestRunfiles files = resolveTestRunfiles(
        env(),
        rlocation,
        (path) => exists(present, path),
      );
      expect(files.tester, '/runfiles/tester-key');
      expect(files.icu, '/runfiles/icu-key');
      expect(files.dill, '/runfiles/dill-key');
      expect(files.baseDill, '/runfiles/base-key');
      expect(files.part, '/runfiles/part-key');
      expect(files.snapshotDir, '/runfiles/snap-key');
      expect(files.snapshotFiles, sharedCoreSnapshot);
      expect(files.assetsDir, '/runfiles/assets-key');
    });

    test('the VM files serve as the isolate snapshot too (Flutter 3.47+)', () {
      final TestRunfiles files = resolveTestRunfiles(
        env(),
        rlocation,
        (path) => exists(allPresent(), path),
      );
      expect(files.snapshotFiles, (
        vmData: 'vm_snapshot_data.bin',
        vmInstr: 'vm_snapshot_instructions.bin',
        isolateData: 'vm_snapshot_data.bin',
        isolateInstr: 'vm_snapshot_instructions.bin',
      ));
    });

    test('isolate files of their own are used when present (Flutter 3.44)', () {
      final Set<String> present = allPresent()
        ..add('/runfiles/snap-key/$isolateSnapshotDataFile')
        ..add('/runfiles/snap-key/$isolateSnapshotInstrFile');
      final TestRunfiles files = resolveTestRunfiles(
        env(),
        rlocation,
        (path) => exists(present, path),
      );
      expect(files.snapshotFiles, (
        vmData: 'vm_snapshot_data.bin',
        vmInstr: 'vm_snapshot_instructions.bin',
        isolateData: 'isolate_snapshot_data.bin',
        isolateInstr: 'isolate_snapshot_instructions.bin',
      ));
    });

    test('one isolate file without the other fails naming the missing one', () {
      for (final (String there, String missing) in [
        (isolateSnapshotDataFile, isolateSnapshotInstrFile),
        (isolateSnapshotInstrFile, isolateSnapshotDataFile),
      ]) {
        final Set<String> present = allPresent()
          ..add('/runfiles/snap-key/$there');
        expect(
          () => resolveTestRunfiles(
            env(),
            rlocation,
            (path) => exists(present, path),
          ),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              allOf(contains('FLUTTER_TEST_SNAPSHOT'), contains(missing)),
            ),
          ),
        );
      }
    });

    test('a missing file fails naming the variable, the key and the path', () {
      final Set<String> present = allPresent()..remove('/runfiles/dill-key');
      expect(
        () => resolveTestRunfiles(
          env(),
          rlocation,
          (path) => exists(present, path),
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('FLUTTER_TEST_DILL'),
              contains('dill-key'),
              contains('/runfiles/dill-key'),
            ),
          ),
        ),
      );
    });

    test('each of the seven variables missing names that variable', () {
      for (final variable in [
        'FLUTTER_TEST_TESTER',
        'FLUTTER_TEST_ICU',
        'FLUTTER_TEST_DILL',
        'FLUTTER_TEST_BASE_DILL',
        'FLUTTER_TEST_PART',
        'FLUTTER_TEST_SNAPSHOT',
        'FLUTTER_TEST_ASSETS',
      ]) {
        // Set but absent on disk: the rule handed the runner a key whose
        // file never arrived. (Unset optionals pass; the next tests cover
        // that.)
        final Map<String, String> full = env();
        final String key = full[variable]!;
        final Set<String> present = allPresent()..remove('/runfiles/$key');
        expect(
          () => resolveTestRunfiles(
            full,
            rlocation,
            (path) => exists(present, path),
          ),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains(variable),
            ),
          ),
          reason: 'missing $variable should name $variable',
        );
      }
    });

    test('a missing snapshot file inside FLUTTER_TEST_SNAPSHOT names it', () {
      for (final String fileName in [vmSnapshotDataFile, vmSnapshotInstrFile]) {
        final Set<String> present = allPresent()
          ..remove('/runfiles/snap-key/$fileName');
        expect(
          () => resolveTestRunfiles(
            env(baseDill: null),
            rlocation,
            (path) => exists(present, path),
          ),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('FLUTTER_TEST_SNAPSHOT'),
                contains(fileName),
              ),
            ),
          ),
          reason: 'missing $fileName should fail naming FLUTTER_TEST_SNAPSHOT',
        );
      }
    });

    test(
      'an unset FLUTTER_TEST_BASE_DILL, FLUTTER_TEST_PART, FLUTTER_TEST_SNAPSHOT or FLUTTER_TEST_ASSETS passes',
      () {
        final present = {
          '/runfiles/tester-key',
          '/runfiles/icu-key',
          '/runfiles/dill-key',
        };
        final TestRunfiles files = resolveTestRunfiles(
          env(baseDill: null, part: null, snapshot: null, assets: null),
          rlocation,
          (path) => exists(present, path),
        );
        expect(files.baseDill, isNull);
        expect(files.part, isNull);
        expect(files.snapshotDir, isNull);
        expect(files.snapshotFiles, isNull);
        expect(files.assetsDir, isNull);
      },
    );

    test(
      'an empty FLUTTER_TEST_BASE_DILL, FLUTTER_TEST_PART or FLUTTER_TEST_SNAPSHOT counts as unset',
      () {
        final present = {
          '/runfiles/tester-key',
          '/runfiles/icu-key',
          '/runfiles/dill-key',
          '/runfiles/assets-key',
        };
        final TestRunfiles files = resolveTestRunfiles(
          env(baseDill: '', part: '', snapshot: ''),
          rlocation,
          (path) => exists(present, path),
        );
        expect(files.baseDill, isNull);
        expect(files.part, isNull);
        expect(files.snapshotDir, isNull);
      },
    );

    test('an unset required variable fails naming it', () {
      final Map<String, String> missing = env()..remove('FLUTTER_TEST_TESTER');
      final Set<String> present = allPresent();
      expect(
        () => resolveTestRunfiles(
          missing,
          rlocation,
          (path) => exists(present, path),
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('FLUTTER_TEST_TESTER'),
          ),
        ),
      );
    });
  });

  group('TestSelection.suiteHasTests & selectSuiteTests', () {
    final emptySuite = <String, dynamic>{
      'type': 'group',
      'name': '',
      'entries': <Object?>[
        <String, Object?>{
          'type': 'group',
          'name': 'nested empty',
          'entries': <Object?>[],
        },
      ],
    };

    final singleSuite = <String, dynamic>{
      'type': 'group',
      'name': '',
      'entries': <Object?>[
        <String, Object?>{
          'type': 'test',
          'name': 'alpha',
          'channel': 2,
          'metadata': <String, Object?>{'skip': false},
        },
      ],
    };

    test('suiteHasTests distinguishes empty and non-empty suites', () {
      expect(TestSelection.suiteHasTests(emptySuite), isFalse);
      expect(TestSelection.suiteHasTests(singleSuite), isTrue);
    });

    test('reports zero-test suite as error even when filtered or sharded', () {
      for (final selection in [
        TestSelection(),
        TestSelection.fromEnvironment({'TESTBRIDGE_TEST_ONLY': 'alpha'}),
        TestSelection.fromEnvironment({
          'TEST_TOTAL_SHARDS': '2',
          'TEST_SHARD_INDEX': '0',
        }),
      ]) {
        final errors = <String>[];
        var emptyMarked = false;
        final Map<String, dynamic>? selected = selectSuiteTests(
          selection: selection,
          root: emptySuite,
          runnerName: 'flutter_test',
          onError: errors.add,
          onEmptySelection: () => emptyMarked = true,
        );
        expect(selected, isNull);
        expect(emptyMarked, isFalse);
        expect(errors, [contains('zero tests')]);
      }
    });

    test('marks empty selection when non-empty suite is narrowed to empty', () {
      final errors = <String>[];
      final logs = <String>[];
      var emptyMarked = false;
      final Map<String, dynamic>? selected = selectSuiteTests(
        selection: TestSelection.fromEnvironment({
          'TESTBRIDGE_TEST_ONLY': 'does_not_match',
        }),
        root: singleSuite,
        runnerName: 'flutter_test',
        onError: errors.add,
        onEmptySelection: () => emptyMarked = true,
        log: logs.add,
      );
      expect(selected, isNull);
      expect(errors, isEmpty);
      expect(emptyMarked, isTrue);
      expect(logs, hasLength(1));
    });
  });

  group('flutter_test_group protocol helpers', () {
    final suites = <GroupSuiteEntry>[
      (label: '//pkg:a', path: 'pkg/test/a_test.dart', libraryTagsKey: 'k/a'),
      (label: '//pkg:b', path: 'pkg/test/b_test.dart', libraryTagsKey: null),
    ];

    test(
      'parseFlutterGroupSuites parses valid manifest and rejects bad ones',
      () {
        final List<GroupSuiteEntry> parsed = parseFlutterGroupSuites('''
{"suites":[
  {"label":"//pkg:a","path":"pkg/test/a_test.dart","libraryTags":"k/a"},
  {"label":"//pkg:b","path":"pkg/test/b_test.dart"}
]}
''');
        expect(parsed, suites);
        expect(
          () => parseFlutterGroupSuites('not json'),
          throwsA(isA<FormatException>()),
        );
        expect(
          () => parseFlutterGroupSuites('{"wrong":[]}'),
          throwsA(isA<FormatException>()),
        );
        expect(
          () => parseFlutterGroupSuites('{"suites":[{"label":"//pkg:a"}]}'),
          throwsA(isA<FormatException>()),
        );
      },
    );

    test('unsupported/incomplete/empty messages name all relevant members', () {
      for (final mode in ['debug', 'update-goldens', 'coverage']) {
        final String msg = groupUnsupportedMessage(mode, suites);
        expect(msg, contains('//pkg:a'));
        expect(msg, contains('//pkg:b'));
      }
      expect(
        groupIncompleteMessage(suites),
        allOf(contains('//pkg:a'), contains('//pkg:b')),
      );
      expect(
        groupEmptyFilesMessage([suites[1]]),
        allOf(contains('//pkg:b'), isNot(contains('//pkg:a'))),
      );
    });

    test('stripGroupPrefix strips leading suite path only', () {
      expect(
        stripGroupPrefix(
          'pkg/test/a_test.dart exact name',
          'pkg/test/a_test.dart',
        ),
        'exact name',
      );
      expect(
        stripGroupPrefix('other name', 'pkg/test/a_test.dart'),
        'other name',
      );
    });

    test('groupEmptyFiles catches missing and empty files', () {
      final root = <String, dynamic>{
        'type': 'group',
        'name': '',
        'entries': <Object?>[
          <String, dynamic>{
            'type': 'group',
            'name': 'pkg/test/a_test.dart',
            'entries': <Object?>[
              <String, dynamic>{
                'type': 'test',
                'name': 'pkg/test/a_test.dart ok',
                'channel': 2,
              },
            ],
          },
          <String, dynamic>{
            'type': 'group',
            'name': 'pkg/test/b_test.dart',
            'entries': <Object?>[],
          },
        ],
      };
      expect(groupEmptyFiles(root, suites), [suites[1]]);
      expect(countGroupTestsByPath(root), {
        'pkg/test/a_test.dart': 1,
        'pkg/test/b_test.dart': 0,
      });
    });

    test('selectGroupSuiteTests strips prefix for --test_filter and handles library tags', () {
      final rawRoot = <String, dynamic>{
        'type': 'group',
        'name': '',
        'metadata': <String, dynamic>{'tags': <String>[]},
        'entries': <Object?>[
          <String, dynamic>{
            'type': 'group',
            'name': 'pkg/test/a_test.dart',
            'metadata': <String, dynamic>{'tags': <String>[]},
            'entries': <Object?>[
              <String, dynamic>{
                'type': 'test',
                'name': 'pkg/test/a_test.dart exact',
                'channel': 2,
                'metadata': <String, dynamic>{'tags': <String>[]},
              },
            ],
          },
          <String, dynamic>{
            'type': 'group',
            'name': 'pkg/test/b_test.dart',
            'metadata': <String, dynamic>{'tags': <String>[]},
            'entries': <Object?>[
              <String, dynamic>{
                'type': 'test',
                'name': 'pkg/test/b_test.dart other',
                'channel': 4,
                'metadata': <String, dynamic>{'tags': <String>[]},
              },
            ],
          },
        ],
      };

      final Map<String, dynamic> tagged = applyGroupLibraryTags(rawRoot, {
        'pkg/test/a_test.dart': {'alpha'},
        'pkg/test/b_test.dart': {'beta'},
      });

      // Anchored filter matches without `<suitePath> ` prefix; only file A survives.
      final Map<String, dynamic> filtered = selectGroupSuiteTests(
        selection: TestSelection.fromEnvironment({
          'TESTBRIDGE_TEST_ONLY': r'^exact$',
        }),
        root: tagged,
        runnerName: 'flutter_test_group',
        onError: (e) => fail('unexpected error: $e'),
        onEmptySelection: () => fail('unexpected empty selection'),
      )!;
      final List<Map<String, dynamic>> keptFiles = (filtered['entries'] as List)
          .cast<Map<String, dynamic>>();
      expect(keptFiles.map((g) => g['name']), ['pkg/test/a_test.dart']);
      final List<Map<String, dynamic>> keptEntries =
          (keptFiles.first['entries'] as List).cast<Map<String, dynamic>>();
      expect(
        keptEntries.map((t) => t['name']),
        ['pkg/test/a_test.dart exact'],
      );

      // Tag selection uses per-file library @Tags.
      final Map<String, dynamic> byTag = selectGroupSuiteTests(
        selection: TestSelection.fromEnvironment({'FLUTTER_TEST_TAGS': 'beta'}),
        root: tagged,
        runnerName: 'flutter_test_group',
        onError: (e) => fail('unexpected error: $e'),
        onEmptySelection: () => fail('unexpected empty selection'),
      )!;
      final List<Map<String, dynamic>> tagFiles = (byTag['entries'] as List)
          .cast<Map<String, dynamic>>();
      expect(tagFiles.map((g) => g['name']), ['pkg/test/b_test.dart']);

      // Narrowing to zero tests marks emptySelection instead of error.
      var empty = false;
      final Map<String, dynamic>? none = selectGroupSuiteTests(
        selection: TestSelection.fromEnvironment({
          'TESTBRIDGE_TEST_ONLY': 'nomatch',
        }),
        root: tagged,
        runnerName: 'flutter_test_group',
        onError: (e) => fail('unexpected error: $e'),
        onEmptySelection: () => empty = true,
        log: (_) {},
      );
      expect(none, isNull);
      expect(empty, isTrue);
    });

    test(
      'junitGroupXml writes one testsuite per file with stripped case names',
      () {
        final String xml = junitGroupXml([
          (
            suiteName: 'pkg/test/a_test.dart',
            cases: [
              TestCaseResult.passed(
                'pkg/test/a_test.dart first',
                const Duration(milliseconds: 50),
                '',
              ),
            ],
          ),
          (
            suiteName: 'pkg/test/b_test.dart',
            cases: [
              TestCaseResult.failed(
                'pkg/test/b_test.dart boom',
                const Duration(milliseconds: 10),
                '',
                failureType: 'TestFailure',
                message: 'expected 1 got 2',
                detail: 'expected 1 got 2',
              ),
              TestCaseResult.failed(
                'pkg/test/b_test.dart crash',
                Duration.zero,
                '',
                failureType: 'Error',
                message: 'disconnected',
                detail: 'disconnected',
              ),
            ],
          ),
        ]);
        expect(
          xml,
          contains(
            '<testsuite name="pkg/test/a_test.dart" tests="1" failures="0" errors="0" skipped="0"',
          ),
        );
        expect(
          xml,
          contains('<testcase name="first" classname="pkg/test/a_test.dart"'),
        );
        expect(
          xml,
          contains(
            '<testsuite name="pkg/test/b_test.dart" tests="2" failures="1" errors="1" skipped="0"',
          ),
        );
        expect(
          xml,
          contains('<testcase name="boom" classname="pkg/test/b_test.dart"'),
        );
        expect(xml, contains('<failure message="expected 1 got 2">'));
        expect(xml, contains('<error message="disconnected">'));
      },
    );

    test('countTestsInGroup counts tests in nested groups', () {
      final group = <String, dynamic>{
        'type': 'group',
        'name': 'pkg/test/a_test.dart',
        'entries': <Object?>[
          <String, dynamic>{
            'type': 'test',
            'name': 'pkg/test/a_test.dart t1',
          },
          <String, dynamic>{
            'type': 'group',
            'name': 'pkg/test/a_test.dart sub',
            'entries': <Object?>[
              <String, dynamic>{
                'type': 'test',
                'name': 'pkg/test/a_test.dart sub t2',
              },
              <String, dynamic>{
                'type': 'test',
                'name': 'pkg/test/a_test.dart sub t3',
              },
            ],
          },
        ],
      };
      expect(countTestsInGroup(group), 3);
    });
  });
}
