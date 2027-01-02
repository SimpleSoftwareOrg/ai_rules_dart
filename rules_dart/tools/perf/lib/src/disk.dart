/// What a build of an example leaves on disk: downloads, unpacked
/// repositories and build outputs, the outputs by kind and by identical
/// content, and the check of these sizes against recorded ones.
///
/// Sizes are apparent sizes in bytes, and a file with several names counts
/// once, so they do not depend on the file system. Needs GNU `find`, so it
/// runs on Linux only.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

import 'bazel.dart';
import 'workspace.dart';

/// A build whose disk use is counted.
final class DiskExample {
  /// The example [id]: the command [args] in the repository's [workspace].
  const DiskExample(this.id, this.workspace, this.args);

  /// Its name on the command line and in the limits file.
  final String id;

  /// Its workspace, from the repository's root.
  final String workspace;

  /// The Bazel command and its arguments. It names its targets: with `//...`
  /// a test added to the workspace would change the sizes.
  final List<String> args;
}

/// The examples: debug builds, as the rules' READMEs set a workspace up.
const diskExamples = [
  DiskExample('linux', 'rules_flutter/e2e/hello_world', [
    'test',
    '--@rules_flutter//flutter:fastbuild_mode=debug',
    '//:hello_world_linux',
    '//:golden_test',
    '//:hello_test',
    '//:widget_test',
  ]),
  DiskExample('android', 'examples/flutter_app', ['build', '//:app_android']),
  DiskExample('web', 'examples/flutter_app', [
    'build',
    '--@rules_flutter//flutter:web_debug_compiler=dartdevc',
    '//:app_web',
  ]),
];

/// A file on disk: device and inode, apparent size, path.
typedef DiskFile = ({String inode, int size, String path});

/// The rows of a count, in the order of the report.
const diskRows = [
  'total',
  'downloads',
  'unpacked repositories',
  'build outputs',
  ...outputKinds,
  'identical copies',
];

/// The kinds of build outputs; together they are the row `build outputs`.
const outputKinds = [
  "the rules' own tools",
  'web page',
  'per-app copies',
  'shared modules',
  'kernels',
  'snapshots',
  'native libraries and packages',
  'other outputs',
];

// The modules themselves, and the repositories that hold the pub packages and
// the SDK-bound snapshots of their tools. A Flutter user's pub hubs are
// `ai_rules_flutter++flutter+<hub>__<package>`, so they do not match.
final _ownTools = RegExp(
  r'^external/ai_rules_(dart|flutter)'
  r'(\+/|\+\+(dart|pub)\+|\+\+flutter\+(rules_flutter_tools|flutter_(linux|macos|windows)-))',
);
final _module = RegExp(r'\.(kmod|koutline|jsmod|sum|texts|module_pack)(/|$)');
final _kernel = RegExp(r'(\.dill|/kernel_blob\.bin)$');
final _snapshot = RegExp(r'(snapshot(/.*)?|\.aot|\.jit)$');
final _native = RegExp(r'\.(so|a|o|jar|aar|aab|apk|dex|zip)$');

/// The directories that hold a web page: those with a `flutter_bootstrap.js`.
Set<String> webPages(Iterable<String> paths) => {
  for (final p in paths)
    if (p.endsWith('/flutter_bootstrap.js')) p.substring(0, p.lastIndexOf('/')),
};

/// The kind of the build output at [path], relative to `bazel-out`; [pages]
/// are the [webPages] of the same build.
String outputKind(String path, Set<String> pages) {
  // `<configuration>/bin/<path in the repository>`.
  final inBin = path.split('/').skip(2).join('/');
  // First: the SDK that runs them holds DevTools, a web page.
  if (_ownTools.hasMatch(inBin)) return "the rules' own tools";
  // Before the rest: a page holds copies of the app's own files.
  for (
    var end = path.lastIndexOf('/');
    end > 0;
    end = path.lastIndexOf('/', end - 1)
  ) {
    if (pages.contains(path.substring(0, end))) return 'web page';
  }
  if (path.contains('.flavour/')) return 'per-app copies';
  if (_module.hasMatch(inBin)) return 'shared modules';
  if (_kernel.hasMatch(inBin)) return 'kernels';
  if (_snapshot.hasMatch(inBin)) return 'snapshots';
  if (_native.hasMatch(inBin)) return 'native libraries and packages';
  return 'other outputs';
}

/// The sizes of one build.
final class DiskCount {
  /// The sizes of example [id]: [bytes] by row of [diskRows], and what Bazel
  /// keeps for itself in [notCounted].
  const DiskCount(this.id, this.bytes, {required this.notCounted});

  /// A count written by [toJson].
  factory DiskCount.fromJson(Map<String, Object?> json) => DiskCount(
    json['example']! as String,
    (json['bytes']! as Map).cast<String, int>(),
    notCounted: json['not_counted']! as int,
  );

  /// The example.
  final String id;

  /// Bytes by row.
  final Map<String, int> bytes;

  /// Bytes of the sandbox, the logs, the action cache and the server's files.
  final int notCounted;

  /// The JSON of a counts file.
  Map<String, Object?> toJson() => {
    'example': id,
    'bytes': bytes,
    'not_counted': notCounted,
  };
}

/// Adds up the files of one build. [digest] names the content of a file; it
/// is asked only for outputs of equal size.
DiskCount countDisk(
  String id, {
  required List<DiskFile> downloads,
  required List<DiskFile> unpacked,
  required List<DiskFile> outputBase,
  required String Function(String path) digest,
}) {
  final bytes = {for (final row in diskRows) row: 0};
  final seen = <String>{};
  void add(String row, DiskFile file) => bytes[row] = bytes[row]! + file.size;

  downloads.where((f) => seen.add(f.inode)).forEach((f) => add('downloads', f));
  for (final f in unpacked.where((f) => seen.add(f.inode))) {
    add('unpacked repositories', f);
  }
  final outputs = <String, DiskFile>{};
  var notCounted = 0;
  for (final f in outputBase.where((f) => seen.add(f.inode))) {
    final parts = f.path.split('/');
    if (parts.first == 'external') {
      add('unpacked repositories', f);
    } else if (parts.length > 4 &&
        parts[0] == 'execroot' &&
        parts[2] == 'bazel-out' &&
        // The output of actions, and of tests: logs.
        parts[3] != '_tmp' &&
        parts[4] != 'testlogs') {
      outputs[parts.skip(3).join('/')] = f;
    } else {
      notCounted += f.size;
    }
  }
  final pages = webPages(outputs.keys);
  final bySize = <int, List<DiskFile>>{};
  outputs.forEach((path, f) {
    add('build outputs', f);
    add(outputKind(path, pages), f);
    if (f.size > 0) (bySize[f.size] ??= []).add(f);
  });
  for (final same in bySize.values.where((same) => same.length > 1)) {
    final contents = {for (final f in same) digest(f.path)};
    bytes['identical copies'] =
        bytes['identical copies']! +
        same.first.size * (same.length - contents.length);
  }
  bytes['total'] =
      bytes['downloads']! +
      bytes['unpacked repositories']! +
      bytes['build outputs']!;
  return DiskCount(id, bytes, notCounted: notCounted);
}

/// The regular files below [dir], with paths relative to it, or none when it
/// does not exist. Symbolic links are not followed.
List<DiskFile> listFiles(String dir) {
  if (!Directory(dir).existsSync()) return const [];
  final found = Process.runSync('find', [
    dir,
    '-type',
    'f',
    '-printf',
    r'%D:%i %s %P\0',
  ], stdoutEncoding: utf8);
  if (found.exitCode != 0) {
    throw StateError('find $dir failed:\n${found.stderr}');
  }
  return [
    for (final line in (found.stdout as String).split('\x00'))
      if (line.isNotEmpty) _parse(line),
  ];
}

DiskFile _parse(String line) {
  final first = line.indexOf(' ');
  final second = line.indexOf(' ', first + 1);
  return (
    inode: line.substring(0, first),
    size: int.parse(line.substring(first + 1, second)),
    path: line.substring(second + 1),
  );
}

/// Builds [example] of [repo] with the rule modules of [rules] and counts
/// what it left. Everything goes into a new directory below [scratch], which
/// must not exist: a warm one would count an earlier build too.
Future<DiskCount> measureDisk(
  DiskExample example, {
  required String repo,
  required String rules,
  required String scratch,
  required List<String> bazel,
  List<String> rcLines = const [],
}) async {
  final root = '$scratch/disk-${example.id}';
  if (Directory(root).existsSync()) {
    throw StateError('$root exists: give a --scratch without an earlier count');
  }
  final workspace = '$root/ws';
  copyTree('$repo/${example.workspace}', workspace);
  writeBazelrcUser(workspace, rules, rcLines, flutter: true);
  final version = File('$workspace/.bazelversion');
  if (!version.existsSync()) {
    File('$repo/rules_flutter/.bazelversion').copySync(version.path);
  }
  final outputBase = '$root/output_base';
  final build = Bazel(
    [...bazel, '--output_base=$outputBase'],
    workspace,
    log: File('$root/bazel.log'),
  );
  try {
    await build.must([
      example.args.first,
      '--repository_cache=$root/downloads',
      '--repo_contents_cache=$root/unpacked',
      '--disk_cache=',
      '--remote_cache=',
      ...example.args.skip(1),
    ]);
  } finally {
    await build.shutdown();
  }
  return countDisk(
    example.id,
    downloads: listFiles('$root/downloads'),
    unpacked: listFiles('$root/unpacked'),
    outputBase: listFiles(outputBase),
    digest: (path) => _sha256('$outputBase/$path'),
  );
}

String _sha256(String path) {
  late Digest digest;
  final hash = sha256.startChunkedConversion(
    ChunkedConversionSink.withCallback((digests) => digest = digests.single),
  );
  final file = File(path).openSync();
  try {
    while (true) {
      final chunk = file.readSync(1 << 20);
      if (chunk.isEmpty) break;
      hash.add(chunk);
    }
  } finally {
    file.closeSync();
  }
  hash.close();
  return '$digest';
}

/// The recorded sizes of the examples, and the room a build has above them.
final class DiskLimits {
  /// Limits from the recorded [examples], bytes by example and row.
  const DiskLimits(
    this.examples, {
    this.room = 0.05,
    this.floor = 10000000,
    this.how = '',
  });

  /// Reads the JSON of a limits file.
  factory DiskLimits.fromJson(Map<String, Object?> json) => DiskLimits(
    {
      for (final e in (json['examples']! as Map).entries)
        e.key as String: (e.value as Map).cast<String, int>(),
    },
    room: (json['room']! as num).toDouble(),
    floor: json['floor']! as int,
    how: json['how']! as String,
  );

  /// The recorded sizes.
  final Map<String, Map<String, int>> examples;

  /// The allowed growth, as a fraction.
  final double room;

  /// The allowed growth of a small row, in bytes.
  final int floor;

  /// Where the recorded sizes come from.
  final String how;

  int _slack(int recorded) => math.max((recorded * room).round(), floor);

  /// The most bytes a row may take that was recorded with [recorded].
  int limit(int recorded) => recorded + _slack(recorded);

  /// The size under which the recorded size is asked to come down.
  int low(int recorded) => recorded - _slack(recorded);

  /// These limits with the sizes of [counts] (the largest of several counts
  /// of one example) in place of the recorded ones.
  DiskLimits record(List<DiskCount> counts, {required String how}) {
    final now = <String, Map<String, int>>{};
    for (final c in counts) {
      final rows = now[c.id] ??= {};
      c.bytes.forEach((k, v) => rows[k] = math.max(rows[k] ?? 0, v));
    }
    return DiskLimits(
      {...examples, ...now},
      room: room,
      floor: floor,
      how: how,
    );
  }

  /// The JSON of a limits file.
  Map<String, Object?> toJson() => {
    'how': how,
    'room': room,
    'floor': floor,
    'examples': examples,
  };
}

/// What the check says about one count.
typedef DiskVerdict = ({
  /// Rows over their limit, as sentences. Any fails the check.
  List<String> over,

  /// Rows far below their recorded size, as sentences.
  List<String> under,
});

/// Checks [count] against [limits].
DiskVerdict checkDisk(DiskCount count, DiskLimits limits) {
  final recorded = limits.examples[count.id];
  if (recorded == null) {
    return (over: ['no size is recorded for ${count.id}'], under: const []);
  }
  final over = <String>[];
  final under = <String>[];
  for (final row in diskRows) {
    final now = count.bytes[row]!;
    final then = recorded[row] ?? 0;
    final text =
        '$row: ${megabytes(now)} MB, recorded ${megabytes(then)} MB '
        '(${now < then ? '' : '+'}${megabytes(now - then)} MB)';
    if (now > limits.limit(then)) over.add(text);
    if (now < limits.low(then)) under.add(text);
  }
  return (over: over, under: under);
}

/// [bytes] in megabytes (10^6) with one decimal.
String megabytes(int bytes) => (bytes / 1e6).toStringAsFixed(1);

/// The Markdown table of [count], with the recorded sizes of [limits].
String diskReport(DiskCount count, [DiskLimits? limits]) {
  final recorded = limits?.examples[count.id];
  final out = StringBuffer('## Disk use of the example `${count.id}`\n\n')
    ..writeln('| | MB | recorded | limit | |')
    ..writeln('|---|--:|--:|--:|---|');
  for (final row in diskRows) {
    final now = count.bytes[row]!;
    final then = recorded == null ? null : recorded[row] ?? 0;
    final limit = then == null ? null : limits!.limit(then);
    final name = outputKinds.contains(row) ? '- $row' : '**$row**';
    final mark = limit == null
        ? ''
        : now > limit
        ? 'OVER'
        : now < limits!.low(then!)
        ? 'lower the limit'
        : '';
    out.writeln(
      '| $name | ${megabytes(now)} | ${then == null ? '' : megabytes(then)} | '
      '${limit == null ? '' : megabytes(limit)} | $mark |',
    );
  }
  out.writeln(
    "\nNot counted: ${megabytes(count.notCounted)} MB of Bazel's own files "
    '(sandbox, logs, action cache).',
  );
  return '$out';
}
