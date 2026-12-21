/// Unit tests for the golden comparator installed by `flutter_test`.
///
/// The compiler is exercised against a minimal fake `package:flutter_test`, so
/// the update-mode root and the warning for a comparator that writes elsewhere
/// run without a Flutter SDK or a Bazel test action.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart' as flutter_test;
import 'package:test/test.dart';

import '../private/goldens/comparator.dart' as comparator;

const String _testPath = 'packages/app/test/golden_test.dart';

class _ToleranceComparator extends flutter_test.LocalFileComparator {
  _ToleranceComparator(super.testFile);
}

class _OwnLocationComparator implements flutter_test.GoldenFileComparator {
  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async => true;

  @override
  Future<void> update(Uri golden, Uint8List imageBytes) async {}

  @override
  Uri getTestUri(Uri key, int? version) => key;
}

class _Env {
  _Env({
    required this.root,
    required this.workspace,
    required this.runfiles,
    required this.update,
  });

  final Directory root;
  final Directory workspace;
  final Directory runfiles;
  final bool update;

  String get runfileTestFile =>
      File.fromUri(runfiles.uri.resolve(_testPath)).path;

  Map<String, String> get environment => <String, String>{
    'FLUTTER_TEST_PATH': _testPath,
    'FLUTTER_TEST_FILE': runfileTestFile,
    if (update) 'BUILD_WORKSPACE_DIRECTORY': workspace.path,
    if (update) 'FLUTTER_TEST_UPDATE_GOLDENS': '1',
  };

  Uri get workspaceTestDir => workspace.uri.resolve('packages/app/test/');
  Uri get runfilesTestDir => runfiles.uri.resolve(_testPath).resolve('.');
}

Future<_Env> _createEnv({required bool update}) async {
  final Directory root = await Directory.systemTemp.createTemp(
    'golden_comparator_',
  );
  addTearDown(() => root.delete(recursive: true));
  final workspace = Directory('${root.path}/workspace');
  final runfiles = Directory('${root.path}/runfiles');
  await workspace.create(recursive: true);
  await runfiles.create(recursive: true);
  return _Env(
    root: root,
    workspace: workspace,
    runfiles: runfiles,
    update: update,
  );
}

IOSink _logSink(_Env env, List<File> logs) {
  final log = File('${env.root.path}/stderr_${logs.length}.txt');
  logs.add(log);
  return log.openWrite();
}

Future<String> _readLog(List<File> logs, int index) async {
  await logs[index].parent.create(recursive: true);
  if (!logs[index].existsSync()) return '';
  return await logs[index].readAsString();
}

Future<void> _runSetUps(
  List<FutureOr<dynamic> Function()> callbacks,
) async {
  for (final callback in callbacks) {
    await callback();
  }
}

void main() {
  setUp(flutter_test.takeSetUps);

  test(
    'update mode roots the comparator at the source-tree test file',
    () async {
      final _Env env = await _createEnv(update: true);
      final logs = <File>[];
      final IOSink sink = _logSink(env, logs);
      comparator.installBazelGoldenFileComparator(
        environment: env.environment,
        log: sink,
      );

      expect(flutter_test.autoUpdateGoldenFiles, isTrue);
      final root =
          flutter_test.goldenFileComparator as flutter_test.LocalFileComparator;
      expect(root.basedir, env.workspaceTestDir);
      expect(root.basedir, isNot(env.runfilesTestDir));

      final derived = _ToleranceComparator(
        root.basedir.resolve('golden_test.dart'),
      );
      flutter_test.goldenFileComparator = derived;
      await derived.update(
        Uri.parse('goldens/scratch.png'),
        Uint8List.fromList(<int>[1, 2, 3]),
      );
      await derived.update(
        Uri.parse('goldens/../other_package.png'),
        Uint8List.fromList(<int>[4, 5]),
      );

      final written = File.fromUri(
        env.workspaceTestDir.resolve('goldens/scratch.png'),
      );
      expect(written.readAsBytesSync(), <int>[1, 2, 3]);
      expect(
        File.fromUri(
          env.runfilesTestDir.resolve('goldens/scratch.png'),
        ).existsSync(),
        isFalse,
      );
      expect(
        File.fromUri(
          env.workspaceTestDir.resolve('other_package.png'),
        ).readAsBytesSync(),
        <int>[4, 5],
      );

      comparator.installGoldenFileComparatorCheck();
      await _runSetUps(flutter_test.takeSetUps());
      await sink.close();
      expect(await _readLog(logs, 0), isEmpty);
    },
  );

  test('without update mode the root stays in runfiles', () async {
    final _Env env = await _createEnv(update: false);
    final logs = <File>[];
    final IOSink sink = _logSink(env, logs);
    comparator.installBazelGoldenFileComparator(
      environment: env.environment,
      log: sink,
    );

    expect(flutter_test.autoUpdateGoldenFiles, isFalse);
    final root =
        flutter_test.goldenFileComparator as flutter_test.LocalFileComparator;
    expect(root.basedir, env.runfilesTestDir);
    expect(root.basedir, isNot(env.workspaceTestDir));

    comparator.installGoldenFileComparatorCheck();
    expect(flutter_test.takeSetUps(), isEmpty);
    await sink.close();
    expect(await _readLog(logs, 0), isEmpty);
  });

  test('a comparator derived from basedir is inside the source tree', () async {
    final _Env env = await _createEnv(update: true);
    final logs = <File>[];
    final IOSink sink = _logSink(env, logs);
    comparator.installBazelGoldenFileComparator(
      environment: env.environment,
      log: sink,
    );

    final root =
        flutter_test.goldenFileComparator as flutter_test.LocalFileComparator;
    flutter_test.goldenFileComparator = _ToleranceComparator(
      root.basedir.resolve('goldens/../golden_test.dart'),
    );
    comparator.installGoldenFileComparatorCheck();
    final List<FutureOr<dynamic> Function()> callbacks = flutter_test
        .takeSetUps();
    expect(callbacks, hasLength(1));
    await _runSetUps(callbacks);
    await sink.close();
    expect(await _readLog(logs, 0), isEmpty);
  });

  test('a comparator rooted outside the source tree warns once', () async {
    final _Env env = await _createEnv(update: true);
    final Directory outside = await Directory(
      '${env.root.path}/outside',
    ).create(recursive: true);
    final logs = <File>[];
    final IOSink sink = _logSink(env, logs);
    comparator.installBazelGoldenFileComparator(
      environment: env.environment,
      log: sink,
    );

    flutter_test.goldenFileComparator = _ToleranceComparator(
      outside.uri.resolve('golden_test.dart'),
    );
    comparator.installGoldenFileComparatorCheck();
    final List<FutureOr<dynamic> Function()> callbacks = flutter_test
        .takeSetUps();
    expect(callbacks, hasLength(1));
    await _runSetUps(callbacks);
    await _runSetUps(callbacks);
    await sink.close();

    final String outsideDir = outside.uri.toFilePath(
      windows: Platform.isWindows,
    );
    final String text = await _readLog(logs, 0);
    expect(
      text,
      contains(
        'flutter_test: _ToleranceComparator writes goldens to '
        '$outsideDir, not to the source tree.',
      ),
    );
    expect(
      text,
      contains(
        'Build it from the `basedir` of the existing goldenFileComparator.',
      ),
    );
    expect('writes goldens to'.allMatches(text), hasLength(1));
  });

  test('a comparator of another class warns once', () async {
    final _Env env = await _createEnv(update: true);
    final logs = <File>[];
    final IOSink sink = _logSink(env, logs);
    comparator.installBazelGoldenFileComparator(
      environment: env.environment,
      log: sink,
    );

    flutter_test.goldenFileComparator = _OwnLocationComparator();
    comparator.installGoldenFileComparatorCheck();
    final List<FutureOr<dynamic> Function()> callbacks = flutter_test
        .takeSetUps();
    expect(callbacks, hasLength(1));
    await _runSetUps(callbacks);
    await sink.close();

    final String text = await _readLog(logs, 0);
    expect(
      text,
      contains(
        'flutter_test: _OwnLocationComparator writes goldens to '
        'a location of its own, not to the source tree.',
      ),
    );
    expect(
      text,
      contains(
        'Build it from the `basedir` of the existing goldenFileComparator.',
      ),
    );
    expect('writes goldens to'.allMatches(text), hasLength(1));
  });
}
