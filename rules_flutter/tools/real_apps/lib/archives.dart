/// The release archives of the two rule modules a real app is built from.
library;

import 'dart:convert';
import 'dart:io';

import 'package:e2e_runner/runner.dart';
import 'package:path/path.dart' as p;
import 'package:real_apps/app.dart';

/// The two modules, by the prefix of their tags and archives.
const Map<String, String> moduleNames = {
  'rules_dart': 'ai_rules_dart',
  'rules_flutter': 'ai_rules_flutter',
};

/// The version a rehearsal tags (`--commit`): no release has it.
const String rehearsalVersion = '0.0.0';

final RegExp _archiveName = RegExp(
  r'^(rules_dart|rules_flutter)-v(\d+\.\d+\.\d+)\.tar\.gz$',
);

final RegExp _tagName = RegExp(
  r'^(rules_dart|rules_flutter)-v(\d+\.\d+\.\d+)$',
);

/// One release archive, as `release_prep.sh` names and makes it.
class ReleaseArchive {
  /// Creates a [ReleaseArchive].
  const ReleaseArchive({
    required this.module,
    required this.version,
    required this.path,
    required this.integrity,
  });

  /// `rules_dart` or `rules_flutter`.
  final String module;

  /// The release's version, `X.Y.Z`.
  final String version;

  /// The archive on this machine, absolute.
  final String path;

  /// Its sha256 as Bazel's `integrity` (`sha256-<base64>`).
  final String integrity;

  /// The Bazel module name (`ai_rules_dart`, `ai_rules_flutter`).
  String get moduleName => moduleNames[module]!;

  /// The directory every entry of the archive is under.
  String get stripPrefix => '$module-$version';

  /// The `archive_override` block a consumer's `MODULE.bazel` takes.
  String get override =>
      '''
archive_override(
    module_name = "$moduleName",
    urls = ["${Uri.file(path)}"],
    integrity = "$integrity",
    strip_prefix = "$stripPrefix",
)
''';
}

/// The sha256 of [path] as an SRI `integrity` value, as `release_prep.sh`
/// computes it.
String integrityOf(String path) {
  final List<int> bytes = File(path).readAsBytesSync();
  return 'sha256-${base64.encode(sha256(bytes))}';
}

/// The archives of both modules in [dir] (`rules_dart-vX.Y.Z.tar.gz` and
/// `rules_flutter-vX.Y.Z.tar.gz`). Docs, tools and scanner archives beside
/// them are not modules and are skipped. Exactly one of each module must be
/// there.
List<ReleaseArchive> findArchives(String dir) {
  if (!Directory(dir).existsSync()) {
    throw RealAppException('--archives: $dir does not exist');
  }
  final found = <String, List<File>>{};
  for (final File file in Directory(dir).listSync().whereType<File>()) {
    final RegExpMatch? m = _archiveName.firstMatch(p.basename(file.path));
    if (m != null) (found[m.group(1)!] ??= []).add(file);
  }
  final result = <ReleaseArchive>[];
  for (final String module in moduleNames.keys) {
    final List<File> files = found[module] ?? const [];
    if (files.length != 1) {
      throw RealAppException(
        '--archives: $dir has ${files.length} archives of $module '
        '($module-vX.Y.Z.tar.gz); it needs exactly one: '
        '${files.map((f) => p.basename(f.path)).join(', ')}',
      );
    }
    final String path = p.normalize(p.absolute(files.single.path));
    result.add(
      ReleaseArchive(
        module: module,
        version: _archiveName.firstMatch(p.basename(path))!.group(2)!,
        path: path,
        integrity: integrityOf(path),
      ),
    );
  }
  return result;
}

/// Adds the `archive_override` blocks of [archives] to [moduleFile].
///
/// The overlay's `MODULE.bazel` names both modules with `bazel_dep` and has
/// no override of them: the gate builds the archives, never a checkout.
void writeArchiveOverrides(String moduleFile, List<ReleaseArchive> archives) {
  final file = File(moduleFile);
  if (!file.existsSync()) {
    throw RealAppException('$moduleFile: the overlay has no MODULE.bazel');
  }
  final String text = file.readAsStringSync();
  for (final archive in archives) {
    final String name = archive.moduleName;
    if (!RegExp('bazel_dep\\(\\s*name\\s*=\\s*"$name"').hasMatch(text)) {
      throw RealAppException('$moduleFile: no bazel_dep on $name');
    }
    final override = RegExp(
      '_override\\([^)]*module_name\\s*=\\s*"$name"',
      multiLine: true,
    );
    if (override.hasMatch(text)) {
      throw RealAppException(
        '$moduleFile: overrides $name itself; the gate writes the override '
        'of the archive',
      );
    }
  }
  final buffer = StringBuffer(text.trimRight())
    ..writeln()
    ..writeln()
    ..writeln('# The release archives, written by //tools/real_apps.');
  for (final archive in archives) {
    buffer
      ..writeln()
      ..write(archive.override);
  }
  file.writeAsStringSync(buffer.toString());
}

/// The tags of `--release`: one of each module, `rules_dart-vX.Y.Z` and
/// `rules_flutter-vX.Y.Z`.
List<String> parseReleaseTags(String value) {
  final List<String> tags = value
      .split(',')
      .map((t) => t.trim())
      .where((t) => t.isNotEmpty)
      .toList();
  final Map<String, String> byModule = {};
  for (final tag in tags) {
    final RegExpMatch? m = _tagName.firstMatch(tag);
    if (m == null) {
      throw RealAppException(
        '--release: "$tag" is not rules_dart-vX.Y.Z or rules_flutter-vX.Y.Z',
      );
    }
    if (byModule.containsKey(m.group(1))) {
      throw RealAppException('--release: two tags of ${m.group(1)}');
    }
    byModule[m.group(1)!] = tag;
  }
  if (byModule.length != 2) {
    throw const RealAppException(
      '--release needs one tag of each module: '
      'rules_dart-vX.Y.Z,rules_flutter-vX.Y.Z',
    );
  }
  return [byModule['rules_dart']!, byModule['rules_flutter']!];
}

/// Downloads the module archive of each of [tags] from the GitHub releases of
/// [repo] into [outDir], with `curl`.
Future<void> downloadReleases({
  required List<String> tags,
  required String repo,
  required String outDir,
}) async {
  Directory(outDir).createSync(recursive: true);
  for (final tag in tags) {
    final url = 'https://github.com/$repo/releases/download/$tag/$tag.tar.gz';
    await runChecked('curl', [
      '--fail',
      '--silent',
      '--show-error',
      '--location',
      '--retry',
      '3',
      '--output',
      p.join(outDir, '$tag.tar.gz'),
      url,
    ]);
  }
}

/// Makes the release archives of both modules at [commit] the way a release
/// does, in a scratch clone of [repoRoot] (RELEASING.md, "Rehearse"): tags
/// both modules [rehearsalVersion] there and runs the clone's own
/// `.github/workflows/release_prep.sh` for each, with `RELEASE_OUT=[outDir]`.
/// The notes go to `<tag>.notes.txt` beside the archives.
///
/// [repoRoot] needs the history and the tags of the repository: the notes
/// start at the last published release.
Future<void> rehearseArchives({
  required String repoRoot,
  required String commit,
  required String outDir,
  required String scratchDir,
  Map<String, String>? environment,
}) async {
  final String clone = p.join(scratchDir, 'rehearsal');
  if (Directory(clone).existsSync()) {
    throw RealAppException('$clone exists; give an empty --work');
  }
  Directory(outDir).createSync(recursive: true);
  await runChecked('git', [
    'clone',
    '--no-hardlinks',
    '--quiet',
    repoRoot,
    clone,
  ]);
  Future<void> git(List<String> args) =>
      runChecked('git', ['-C', clone, ...args]);
  await git(['checkout', '--quiet', '--detach', commit]);
  await git(['remote', 'remove', 'origin']);
  await git(['remote', 'add', 'origin', '.']);
  await git(['config', 'remote.origin.pushurl', 'DISABLED']);
  for (final String module in moduleNames.keys) {
    final tag = '$module-v$rehearsalVersion';
    await git([
      '-c',
      'user.name=real_apps',
      '-c',
      'user.email=real_apps@invalid',
      'tag',
      '-a',
      tag,
      '-m',
      'rehearsal',
    ]);
    final IOSink notes = File(p.join(outDir, '$tag.notes.txt')).openWrite();
    try {
      await runChecked(
        'bash',
        [p.join(clone, '.github', 'workflows', 'release_prep.sh'), tag],
        workingDirectory: clone,
        environment: {...?environment, 'RELEASE_OUT': outDir},
        stdoutSink: notes,
      );
    } finally {
      await notes.close();
    }
  }
}

/// Runs [download] until it passes, at most four times, as `curl --retry 3`
/// does. [undo] removes what a failed try left; the last failure is thrown.
Future<void> retried(
  Future<void> Function() download, {
  void Function()? undo,
  Duration pause = const Duration(seconds: 10),
}) async {
  for (var left = 3; ; left--) {
    try {
      return await download();
    } on RealAppException catch (error) {
      if (left == 0) rethrow;
      stderr.writeln('real_apps: $error; trying again');
    }
    undo?.call();
    await Future<void>.delayed(pause);
  }
}

/// Runs [executable] and fails with its exit code when it is not 0. Its
/// standard error goes to this process's; its standard output to [stdoutSink],
/// or to this process's standard error.
Future<void> runChecked(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
  Map<String, String>? environment,
  IOSink? stdoutSink,
}) async {
  final Process process;
  try {
    process = await Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      // Without the variables of the `bazel run` this tool runs in, which a
      // nested Bazel must not inherit.
      environment: {
        ...buildSanitizedChildEnv(Platform.environment),
        ...?environment,
      },
      includeParentEnvironment: false,
    );
  } on ProcessException catch (error) {
    throw RealAppException('cannot start $executable: ${error.message}');
  }
  final Future<void> out = process.stdout.forEach(
    (bytes) => (stdoutSink ?? stderr).add(bytes),
  );
  final Future<void> err = process.stderr.forEach(stderr.add);
  final int code = await process.exitCode;
  await Future.wait([out, err]);
  if (code != 0) {
    throw RealAppException(
      '$executable ${arguments.join(' ')} exited with $code',
    );
  }
}

/// SHA-256 of [message] (FIPS 180-4).
List<int> sha256(List<int> message) {
  const k = <int>[
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, //
    0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
    0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
    0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
    0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
    0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
    0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
    0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
    0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
  ];
  final h = <int>[
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, //
    0x1f83d9ab, 0x5be0cd19,
  ];
  const mask = 0xffffffff;
  int rotr(int x, int n) => ((x >> n) | (x << (32 - n))) & mask;
  final int bitLength = message.length * 8;
  final padded = <int>[...message, 0x80];
  while (padded.length % 64 != 56) {
    padded.add(0);
  }
  for (var i = 7; i >= 0; i--) {
    padded.add((bitLength >> (8 * i)) & 0xff);
  }
  final w = List<int>.filled(64, 0);
  for (var chunk = 0; chunk < padded.length; chunk += 64) {
    for (var i = 0; i < 16; i++) {
      final int j = chunk + i * 4;
      w[i] =
          (padded[j] << 24) |
          (padded[j + 1] << 16) |
          (padded[j + 2] << 8) |
          padded[j + 3];
    }
    for (var i = 16; i < 64; i++) {
      final int s0 =
          rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
      final int s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & mask;
    }
    int a = h[0];
    int b = h[1];
    int c = h[2];
    int d = h[3];
    int e = h[4];
    int f = h[5];
    int g = h[6];
    int hh = h[7];
    for (var i = 0; i < 64; i++) {
      final int s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
      final int ch = (e & f) ^ (~e & mask & g);
      final int t1 = (hh + s1 + ch + k[i] + w[i]) & mask;
      final int s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
      final int maj = (a & b) ^ (a & c) ^ (b & c);
      final int t2 = (s0 + maj) & mask;
      hh = g;
      g = f;
      f = e;
      e = (d + t1) & mask;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) & mask;
    }
    h[0] = (h[0] + a) & mask;
    h[1] = (h[1] + b) & mask;
    h[2] = (h[2] + c) & mask;
    h[3] = (h[3] + d) & mask;
    h[4] = (h[4] + e) & mask;
    h[5] = (h[5] + f) & mask;
    h[6] = (h[6] + g) & mask;
    h[7] = (h[7] + hh) & mask;
  }
  return [
    for (final int word in h)
      for (var i = 3; i >= 0; i--) (word >> (8 * i)) & 0xff,
  ];
}
