// What the tests of `analyzer_summary`'s analyze requests share: a target's
// request, written to a directory of its own, and its result.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:analyzer/file_system/file_system.dart' as fs;
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'analysis_cache.dart';
import 'analyzer_summary.dart';
import 'lib/worker_timing.dart';

final Directory sdkDir = File(Platform.resolvedExecutable).parent.parent;

/// Where the running test file writes, and the summary of the SDK there.
late Directory tmp;
late File sdkSummary;

/// For a test that compiles many times.
const longTest = Timeout(Duration(minutes: 5));

/// One request's result.
typedef RequestRun = ({
  int code,
  String printed,
  Uint8List? stamp,
  String timing,
});

/// Has the tests of a file run with [tmp], which [create] makes, and
/// [sdkSummary].
void setUpRequests(Directory Function() create) {
  setUpAll(() async {
    tmp = create().absolute;
    sdkSummary = File(p.join(tmp.path, 'sdk.sum'));
    final err = StringBuffer();
    expect(
      await runSingleRequest(
        ['sdk', '--sdk', sdkDir.path, '--out', sdkSummary.path],
        outSink: err,
        errSink: err,
        resourceProvider: PhysicalResourceProvider.INSTANCE,
      ),
      0,
      reason: '$err',
    );
  });

  tearDownAll(() => tmp.deleteSync(recursive: true));
}

RequestTarget target(String name) =>
    RequestTarget(name, p.join(tmp.path, name), sdkSummary.path);

/// Runs [t]'s request, with [cache] when given. [digests] are given for inputs
/// in place of their own.
Future<RequestRun> run(
  RequestTarget t, {
  AnalysisCache? cache,
  fs.ResourceProvider? resourceProvider,
  Map<String, Uint8List> digests = const {},
}) async {
  final ({List<String> args, Map<String, Uint8List> digests}) r = t.write();
  if (File(t.stamp).existsSync()) File(t.stamp).deleteSync();
  final printed = StringBuffer();
  final timing = WorkerTiming('t');
  final int code = await runCachedRequest(
    r.args,
    outSink: printed,
    errSink: printed,
    resourceProvider: resourceProvider ?? PhysicalResourceProvider.INSTANCE,
    analysisCache: cache,
    inputDigests: {...r.digests, ...digests},
    timing: timing,
  );
  return (
    code: code,
    printed: printed.toString(),
    stamp: File(t.stamp).existsSync() ? File(t.stamp).readAsBytesSync() : null,
    timing: timing.line(),
  );
}

/// Runs [t] with [cache] and without, and expects the two to agree.
Future<RequestRun> runBoth(RequestTarget t, AnalysisCache cache) async {
  final RequestRun cached = await run(t, cache: cache);
  // Nothing is left in the action's output directory.
  expect(Directory(t.project).existsSync(), isFalse);
  final RequestRun fresh = await run(t);
  expect(cached.code, fresh.code, reason: cached.printed);
  expect(cached.printed, fresh.printed);
  expect(cached.stamp, fresh.stamp);
  return cached;
}

/// A package of [n] libraries in a chain, each calling the one before.
Map<String, String> chain(String prefix, int n, {String body = '1'}) => {
  for (var i = 0; i < n; i++)
    'f$i.dart': [
      if (i > 0) "import 'f${i - 1}.dart';",
      'int ${prefix}F$i() => ${i > 0 ? '${prefix}F${i - 1}() + ' : ''}$body;',
    ].join('\n'),
};

/// Writes [libraries], by file name, as package `dep`'s in [dep], and
/// summarizes them to `dep.sum` and `dep.digest` there.
Future<void> summarizeLibraries(
  Directory dep,
  Map<String, String> libraries, {
  String languageVersion = '3.3',
}) async {
  for (final MapEntry(:key, :value) in libraries.entries) {
    File(p.join(dep.path, 'lib', key))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(value);
  }
  File(p.join(dep.path, 'package_config.json')).writeAsStringSync(
    jsonEncode({
      'configVersion': 2,
      'packages': [
        {
          'name': 'dep',
          'rootUri': p.toUri(dep.path).toString(),
          'packageUri': 'lib/',
          'languageVersion': languageVersion,
        },
      ],
    }),
  );
  final out = StringBuffer();
  final int code = await runSingleRequest(
    [
      'summarize',
      '--sdk',
      sdkDir.path,
      '--sdk-summary',
      sdkSummary.path,
      '--packages',
      p.join(dep.path, 'package_config.json'),
      for (final String name in libraries.keys) ...[
        '--source',
        p.join(dep.path, 'lib', name),
        '--uri',
        'package:dep/$name',
      ],
      '--out',
      p.join(dep.path, 'dep.sum'),
      '--digest-out',
      p.join(dep.path, 'dep.digest'),
    ],
    outSink: out,
    errSink: out,
    resourceProvider: PhysicalResourceProvider.INSTANCE,
  );
  expect(code, 0, reason: '$out');
}

/// Writes [text] as package `dep`'s library in [dep], and [extra], if
/// any, as a second, and summarizes them to `dep.sum` there.
Future<void> summarizeDep(
  Directory dep,
  String text, {
  String? extra,
  String packageName = 'dep',
  ({String name, Directory dir})? uses,
}) async {
  File(p.join(dep.path, 'lib', 'd.dart'))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(text);
  if (extra != null) {
    File(p.join(dep.path, 'lib', 'e.dart')).writeAsStringSync(extra);
  }
  File(p.join(dep.path, 'package_config.json')).writeAsStringSync(
    jsonEncode({
      'configVersion': 2,
      'packages': [
        {
          'name': packageName,
          'rootUri': p.toUri(dep.path).toString(),
          'packageUri': 'lib/',
          'languageVersion': '3.0',
        },
        if (uses != null)
          {
            'name': uses.name,
            'rootUri': p.toUri(uses.dir.path).toString(),
            'packageUri': 'lib/',
            'languageVersion': '3.0',
          },
      ],
    }),
  );
  final out = StringBuffer();
  final int code = await runSingleRequest(
    [
      'summarize',
      '--sdk',
      sdkDir.path,
      '--sdk-summary',
      sdkSummary.path,
      '--packages',
      p.join(dep.path, 'package_config.json'),
      '--source',
      p.join(dep.path, 'lib', 'd.dart'),
      '--uri',
      'package:$packageName/d.dart',
      if (uses != null) ...['--summary', p.join(uses.dir.path, 'dep.sum')],
      if (extra != null) ...[
        '--source',
        p.join(dep.path, 'lib', 'e.dart'),
        '--uri',
        'package:$packageName/e.dart',
      ],
      '--out',
      p.join(dep.path, 'dep.sum'),
    ],
    outSink: out,
    errSink: out,
    resourceProvider: PhysicalResourceProvider.INSTANCE,
  );
  expect(code, 0, reason: '$out');
}

AnalysisCache newCache() =>
    AnalysisCache(maxBytes: 256 << 20, sessionMinFiles: 1, storeMinInputs: 0);

/// The number after `[name]=` in a worker timing [line].
int timingCount(String line, String name) =>
    int.parse(RegExp('\\b$name=(\\d+)').firstMatch(line)!.group(1)!);

/// A target's inputs and the `analyze` request over them.
final class RequestTarget {
  RequestTarget(this.name, this.dir, this.sdkSummary);

  final String name;
  final String dir;
  final String sdkSummary;
  final Map<String, String> files = {};
  String options = 'linter:\n  rules:\n    - avoid_print\n';
  final List<String> summaries = [];
  final List<String> digests = [];
  final List<String> extraPackages = [];
  bool named = false;
  String languageVersion = '3.0';
  String? unusedOut;

  String get project => p.join(dir, 'out', '$name.stage', '$name.proj');
  String get stamp => p.join(dir, 'out', '$name.analyzed');
  String input(String rel) => p.join(dir, 'in', rel);

  /// Writes the inputs and the manifest, and returns the arguments and
  /// the digest of every input.
  ({List<String> args, Map<String, Uint8List> digests}) write() {
    final String opts = input('analysis_options.yaml');
    final inputs = <String>[opts, sdkSummary, ...summaries, ...digests];
    File(opts)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(options);
    final records = <String>[
      'name\t$name',
      'sdk\t${Platform.version.split(' ').first}',
      'named\t${named ? '1' : '0'}',
      'pkg\t$name\tpkg/$name\t$languageVersion\t',
      ...extraPackages,
    ];
    for (final MapEntry(key: String rel, value: String text) in files.entries) {
      final String path = input('pkg/$name/lib/$rel');
      File(path)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);
      inputs.add(path);
      records.add('file\t$path\tpkg/$name/lib/$rel\t\t0');
    }
    records.add('file\t$opts\tanalysis_options.yaml\t\t0');
    for (final String rel in files.keys) {
      records.add('own\t${input('pkg/$name/lib/$rel')}\tpkg/$name/lib/$rel');
    }
    records.add('options\t$opts\tanalysis_options.yaml');
    final String manifest = p.join(dir, 'out', '$name.layout');
    File(manifest)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('${records.join('\n')}\n');
    inputs.add(manifest);
    return (
      args: [
        'analyze',
        '--sdk',
        sdkDir.path,
        '--layout',
        manifest,
        '--project',
        project,
        '--stamp',
        stamp,
        '--sdk-summary',
        sdkSummary,
        for (final String rel in files.keys) ...[
          '--source',
          'src/pkg/$name/lib/$rel',
        ],
        for (final String s in summaries) ...['--summary', s],
        for (final String d in digests) ...['--summary-digest', d],
        if (unusedOut case final String unused) ...[
          '--unused-inputs-out',
          unused,
        ],
      ],
      digests: {
        for (final String path in inputs)
          p.normalize(path): Uint8List.fromList(
            sha256.convert(File(path).readAsBytesSync()).bytes,
          ),
      },
    );
  }
}

/// Texts of a library with a supertype `Q`, for [shapesBelow].
final List<String> supertypeVariants = [
  for (final member in _supertypeMembers)
    'abstract mixin class Q {\n  $member\n}\n',
];

const _supertypeMembers = [
  '',
  "String m() => '';",
  'int m() => 1;',
  'int m();',
  '',
  'int get m => 1;',
  'int m() => 1;',
  'int m([int? more]) => 1;',
  'num m() => 1;',
  "String m() => '';",
  '',
];

/// Classes whose findings depend on a member `m` of `Q`, or on there being none;
/// `P` has one that gives an int.
const shapesBelow = [
  'abstract class A implements P, Q {}',
  'abstract class A extends Object with P implements Q {}',
  'class A extends Object with P implements Q {}',
  'class A with P, Q {}',
  'class A implements Q {}',
  'abstract class X implements Q {}\nclass A extends X {}',
  'class A with Q {}',
  'class A extends Object with Q {\n  int m() => 1;\n}',
  'class A implements Q {\n  int m() => 1;\n}',
  'class A extends Object with Q {\n  @override\n  int m() => 1;\n}',
  'class A extends Object with Q {\n  @override\n  int m() => super.m();\n}',
  'class A extends Object with Q {\n  int m = 1;\n}',
  'class A extends Object with Q {\n  int f() => super.m();\n}',
  'class A extends Object with Q {\n  int f() => m();\n}',
  'abstract class A extends Object with Q {}\nint f(A a) => a.m();',
  'abstract class A implements P, Q {\n  m();\n}',
  'enum A with Q { x }',
  'enum A with P implements Q { x }',
  '''
class R implements Q {
  int m() => 1;
}
extension type A(R r) implements Q {}''',
  'extension type A(Never r) implements P, Q {}',
  'mixin A on P, Q {}',
  'mixin A on Q {\n  int f() => super.m();\n}',
  '''
class N {
  @override
  dynamic noSuchMethod(Invocation i) => 1;
}
class A extends N implements Q {}''',
  '''
abstract class X implements Q {}
abstract class A extends X implements P {}''',
  '''
abstract class A implements P, Q {}
abstract class A2 extends A {
  int k() => 1;
}''',
];
