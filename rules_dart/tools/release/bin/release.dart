/// The decisions of a release of one module of this repository.
///
///     cd rules_dart/tools
///     bazel run //release:release -- <command> [options]
///
/// See `--help`.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:release/floor.dart';
import 'package:release/git.dart';
import 'package:release/macho.dart';
import 'package:release/modules.dart';
import 'package:release/pack.dart';
import 'package:release/release.dart';
import 'package:release/tools.dart';

const _usage = '''
The decisions of a release of one module of this repository.

  bazel run //release:release -- <command> [options]

Commands (each takes --module=rules_dart|rules_flutter)
  latest                 Print the newest released version (`v0.28.3`): the
                         module's baseline, or its newest tag.
  tag --version=vX.Y.Z   Print the tag for that version (`rules_dart-v0.29.0`)
                         when it may be created: a new, newer one. Else exit 1.
  next --to=REV [--published=FILE] [--since=REF]
                         Print the version REV should be released as, when a
                         commit since the newest published release that
                         touches the module carries a `Changelog:` entry other
                         than `skip`. Print nothing when there is none, or
                         when REV is already tagged.
  base --tag=TAG --published=FILE
                         Print the git ref the release notes of TAG start at.
  notes --file=FILE      Print the release notes git-cliff wrote into FILE,
                         with no floor line for rules_dart and only the newest
                         one for rules_flutter.
  floor check            Fail, listing the places, when the floor of
                         rules_flutter on ai_rules_dart differs between
                         MODULE.bazel files, tables, docs, README and the
                         initializers' default constants.
  floor set X.Y.Z [--integrity=sha256-...]
                         Write that floor at all of them, including the
                         README archive_override URL, strip_prefix and
                         integrity of the ai_rules_dart release, the
                         examples that depend on ai_rules_dart, and the
                         version constants the Dart and Flutter initializers
                         write into new projects.
  floor verify --base=REF --head=REF [--integrity=sha256-...] X.Y.Z
                         Exit 0 and print `floor-only X.Y.Z` only when the
                         change from REF to REF is exactly what `floor set
                         X.Y.Z` writes on REF's tree: the same files, the
                         same bytes, nothing else. Else list what differs and
                         exit 1. The floor PR automation refuses with it.
  examples current --module=M
                         Print the version all examples name for module M, or
                         nothing when they disagree or none names it.
  examples check X.Y.Z --module=M [--integrity=sha256-...]
                         Fail, listing the places, unless every example that
                         depends on module M names X.Y.Z in its bazel_dep and
                         archive_override.
  examples set X.Y.Z --module=M --integrity=sha256-...
                         Write X.Y.Z and that release integrity into every
                         example that depends on module M.
  examples verify --base=REF --head=REF X.Y.Z --module=M
                  [--integrity=sha256-...]
                         Exit 0 and print `examples-only M X.Y.Z` only when
                         the change from REF to REF is exactly what `examples
                         set X.Y.Z --module=M` writes on REF's tree. Else list
                         what differs and exit 1.
  tools build --platform=P --out=DIR [--version=V] [--work=DIR] [--bazel=CMD]
                         Build the module's prebuilt tool set twice, in two
                         consumer workspaces of the checkout with no cache,
                         and write tools-P.tar.gz and tools-P.json to DIR, and
                         rules_dart's pub archive scanner as pub_scanner-P.tar.gz.
                         When the two builds differ, write only the sidecar,
                         which says what differed: that platform ships no tools.
                         A failed build exits non-zero. --version selects the
                         SDK version the release builds beside the default.
                         For rules_flutter each build also fills, with the
                         compiler it just built, one pack of prebuilt modules
                         per lock in rules_flutter/tools/module_pack/V, and puts
                         the merge of them in the archive. The same without
                         widget creation tracking goes into
                         untracked_pack-P.tar.gz, and for debug web applications
                         on modules into web_pack-P.tar.gz; when only such a one
                         differs, the platform ships without it.
  tools pack-check --platform=P --out=DIR --work=DIR [--bazel=CMD]
                         Exit 1 unless a real flutter_test of an empty project
                         takes package:flutter from the pack of the archive in
                         DIR, with the bytes of a compile (rules_flutter only),
                         and the same without widget creation tracking, whose
                         archive must not be fetched with the setting on.
  tools smoke --platform=P --archive=FILE
                         Run a pub scanner archive (pub_scanner-P.tar.gz, or
                         a release's asset) on this host, which must be P, the
                         way a pub fetch does, over a small clean package.
                         Exit 1 unless it prints {"ok":true}. `tools build`
                         does the same for the archive it writes.
  tools table --tag=TAG --artifacts=DIR --out=DIR --table=FILE [--download=URL]
                         Gather the tools-*.json sidecars under --artifacts,
                         check each archive against its sidecar, copy it to
                         --out under its release name, and write the table the
                         released module reads to --table. Prints one line for
                         the release notes.

Options
  --published=FILE       The tags that have a published release, one per line;
                         `-` reads them from standard input.
  --root=DIR             The repository root (default: found from the current
                         directory or \$BUILD_WORKING_DIRECTORY).

A commit is the module's when it touches the module's directory; one that
touches both modules belongs to both. The modules are listed in
.github/release.json.
''';

Future<void> main(List<String> args) async {
  if (args.isEmpty || args.first == '--help' || args.first == '-h') {
    stdout.write(_usage);
    return;
  }
  final String command = args.first;
  final rest = <String>[];
  final options = <String, String>{};
  for (final a in args.skip(1)) {
    if (a.startsWith('--') && a.contains('=')) {
      final int i = a.indexOf('=');
      options[a.substring(2, i)] = a.substring(i + 1);
    } else {
      rest.add(a);
    }
  }

  final String root =
      options['root'] ??
      await _gitRoot(
        Platform.environment['BUILD_WORKING_DIRECTORY'] ??
            Platform.environment['BUILD_WORKSPACE_DIRECTORY'] ??
            Directory.current.path,
      );
  try {
    switch (command) {
      case 'floor':
        await _floor(root, rest, options);
      case 'examples':
        await _examples(root, rest, options);
      case 'tools':
        await _tools(root, rest, options);
      default:
        await _moduleCommand(command, root, options);
    }
  } on FormatException catch (e) {
    stderr.writeln('release: ${e.message}');
    exit(1);
  } on StateError catch (e) {
    stderr.writeln('release: ${e.message}');
    exit(1);
  }
}

Future<void> _floor(
  String root,
  List<String> rest,
  Map<String, String> options,
) async {
  if (rest.length == 1 && rest.first == 'check') {
    final List<String> problems = checkFloor(
      root,
      integrity: options['integrity'],
    );
    if (problems.isEmpty) {
      stdout.writeln(declaredFloor(root));
      return;
    }
    problems.forEach(stderr.writeln);
    stderr.writeln(
      'release: ${problems.length} place(s) disagree; '
      '`bazel run //release:release -- floor set X.Y.Z --integrity=sha256-...` '
      'writes one floor',
    );
    exit(1);
  }
  if (rest.length == 2 && rest.first == 'set') {
    final List<String> changed = setFloor(
      root,
      rest.last,
      integrity: options['integrity'],
    );
    stdout.writeln('floor ${rest.last}: changed ${changed.length} file(s)');
    changed.forEach((f) => stdout.writeln('  $f'));
    return;
  }
  if (rest.length == 2 && rest.first == 'verify') {
    final String? base = options['base'];
    final String? head = options['head'];
    if (base == null || head == null) {
      stderr.writeln('release: floor verify needs --base=REF and --head=REF');
      exit(2);
    }
    final List<String> problems = await verifyFloorDiff(
      root,
      base: base,
      head: head,
      version: rest.last,
      integrity: options['integrity'],
    );
    if (problems.isEmpty) {
      stdout.writeln('floor-only ${rest.last}');
      return;
    }
    problems.forEach(stderr.writeln);
    stderr.writeln(
      'release: $base..$head is not exactly `floor set ${rest.last}`',
    );
    exit(1);
  }
  stderr.write(
    'usage: floor check | floor set X.Y.Z [--integrity=sha256-...] | '
    'floor verify --base=REF --head=REF [--integrity=sha256-...] X.Y.Z\n',
  );
  exit(2);
}

Future<void> _examples(
  String root,
  List<String> rest,
  Map<String, String> options,
) async {
  final String? asked = options['module'];
  final String? module = switch (asked) {
    'rules_dart' || 'ai_rules_dart' => 'ai_rules_dart',
    'rules_flutter' || 'ai_rules_flutter' => 'ai_rules_flutter',
    _ => null,
  };
  if (module == null) {
    stderr.writeln(
      'release: examples needs --module=rules_dart or rules_flutter',
    );
    exit(2);
  }
  if (rest.length == 1 && rest.first == 'current') {
    final String? version = exampleVersion(root, module);
    if (version != null) stdout.writeln(version);
    return;
  }
  if (rest.length == 2 && rest.first == 'check') {
    final String version = rest.last;
    final List<String> problems = checkExamples(
      root,
      module,
      version,
      integrity: options['integrity'],
    );
    if (problems.isEmpty) {
      stdout.writeln('examples $module $version');
      return;
    }
    problems.forEach(stderr.writeln);
    stderr.writeln(
      'release: ${problems.length} place(s) do not name $module $version',
    );
    exit(1);
  }
  if (rest.length == 2 && rest.first == 'set') {
    final String version = rest.last;
    final List<String> changed = setExamples(
      root,
      module,
      version,
      integrity: options['integrity'],
    );
    stdout.writeln(
      'examples $module $version: changed ${changed.length} file(s)',
    );
    changed.forEach((f) => stdout.writeln('  $f'));
    return;
  }
  if (rest.length == 2 && rest.first == 'verify') {
    final String? base = options['base'];
    final String? head = options['head'];
    if (base == null || head == null) {
      stderr.writeln(
        'release: examples verify needs --base=REF and --head=REF',
      );
      exit(2);
    }
    final String version = rest.last;
    final List<String> problems = await verifyExamplesDiff(
      root,
      base: base,
      head: head,
      module: module,
      version: version,
      integrity: options['integrity'],
    );
    if (problems.isEmpty) {
      stdout.writeln('examples-only $module $version');
      return;
    }
    problems.forEach(stderr.writeln);
    stderr.writeln(
      'release: $base..$head is not exactly `examples set $version` for '
      '$module',
    );
    exit(1);
  }
  stderr.write(
    'usage: examples current --module=M | examples check X.Y.Z --module=M | '
    'examples set X.Y.Z --module=M --integrity=sha256-... | examples verify '
    '--base=REF --head=REF X.Y.Z --module=M [--integrity=sha256-...]\n',
  );
  exit(2);
}

Future<void> _moduleCommand(
  String command,
  String root,
  Map<String, String> options,
) async {
  final Map<String, ReleaseModule> modules = parseModules(
    File(p.join(root, '.github', 'release.json')).readAsStringSync(),
  );
  final String? name = options['module'];
  final ReleaseModule? module = modules[name];
  if (module == null) {
    stderr.writeln(
      'release: --module must be one of ${modules.keys.join(', ')}',
    );
    exit(2);
  }
  final List<String> tags = (await git(root, [
    'tag',
    '--list',
  ])).split('\n').where((t) => t.isNotEmpty).toList();

  switch (command) {
    case 'latest':
      stdout.writeln(showVersion(latestVersion(module, tags)));
    case 'tag':
      final String version = options['version'] ?? '';
      final String? problem = tagProblem(module, version, tags);
      if (problem != null) {
        stderr.writeln('release: $problem');
        exit(1);
      }
      stdout.writeln(module.tagOf(parseVersion(version)!));
    case 'base':
      final Version? target = parseVersion(
        _versionOfTag(module, options['tag']),
      );
      if (target == null) {
        stderr.writeln('release: --tag must be a tag of ${module.name}');
        exit(2);
      }
      stdout.writeln(notesBase(module, _published(options), before: target));
    case 'notes':
      final String? file = options['file'];
      if (file == null) {
        stderr.writeln('release: notes needs --file=FILE');
        exit(2);
      }
      stdout.write(tidyNotes(module, File(file).readAsStringSync()));
    case 'next':
      await _next(root, module, tags, options);
    default:
      stderr.write('release: unknown command "$command"\n$_usage');
      exit(2);
  }
}

String _versionOfTag(ReleaseModule module, String? tag) {
  final Version? v = tag == null ? null : module.versionOfTag(tag);
  return v == null ? '' : showVersion(v);
}

Future<void> _next(
  String root,
  ReleaseModule module,
  List<String> tags,
  Map<String, String> options,
) async {
  final String? to = options['to'];
  if (to == null) {
    stderr.writeln('release: next needs --to=REV');
    exit(2);
  }
  final String pointsAt = await git(root, ['tag', '--points-at', to]);
  if (pointsAt.split('\n').any((t) => module.versionOfTag(t) != null)) {
    stderr.writeln('release: $to is already tagged ($pointsAt)');
    return;
  }
  final String from =
      options['since'] ??
      notesBase(
        module,
        options.containsKey('published') ? _published(options) : tags,
      );
  // A branch can have the name of a tag, so a tag is named in full.
  final since = module.versionOfTag(from) == null ? from : 'refs/tags/$from';
  final List<Commit> commits = await commitsTouching(
    root,
    since,
    to,
    module.name,
  );
  final Version? next = nextVersion(
    latestVersion(module, tags),
    moduleEntries(module, commits),
  );
  if (next == null) {
    stderr.writeln(
      'release: no Changelog entry in $since..$to that touches '
      '${module.name} (${commits.length} commits); nothing to release',
    );
    return;
  }
  stdout.writeln(showVersion(next));
}

List<String> _published(Map<String, String> options) {
  final String? file = options['published'];
  if (file == null) {
    stderr.writeln('release: this command needs --published=FILE');
    exit(2);
  }
  final String text = file == '-'
      ? _readStdin()
      : File(file).readAsStringSync();
  return const LineSplitter().convert(text).where((l) => l.isNotEmpty).toList();
}

String _readStdin() {
  final buffer = StringBuffer();
  String? line;
  while ((line = stdin.readLineSync()) != null) {
    buffer.writeln(line);
  }
  return buffer.toString();
}

Future<String> _gitRoot(String from) async {
  final ProcessResult r = await Process.run('git', [
    'rev-parse',
    '--show-toplevel',
  ], workingDirectory: from);
  if (r.exitCode != 0) {
    stderr.writeln('release: $from is not inside a git repository');
    exit(2);
  }
  return (r.stdout as String).trim();
}

ToolSet _toolSet(Map<String, String> options) {
  final ToolSet? set = toolSets[options['module']];
  if (set == null) {
    stderr.writeln('release: tools needs --module=${toolSets.keys.join('|')}');
    exit(2);
  }
  return set;
}

String _option(Map<String, String> options, String name) {
  final String? value = options[name];
  if (value == null || value.isEmpty) {
    stderr.writeln('release: this command needs --$name');
    exit(2);
  }
  return value;
}

Future<void> _tools(
  String root,
  List<String> rest,
  Map<String, String> options,
) async {
  final ToolSet set = _toolSet(options);
  switch (rest.join(' ')) {
    case 'build':
      await _toolsBuild(root, set, options);
    case 'pack-check':
      final String platform = _option(options, 'platform');
      await checkPack(
        (
          root: root,
          work: _option(options, 'work'),
          n: 1,
          platform: platform,
          bazel: options['bazel'] ?? 'bazel',
          run: _run,
        ),
        File(
          p.join(
            _option(options, 'out'),
            '${Sidecar.baseName(platform)}.tar.gz',
          ),
        ).readAsBytesSync(),
        _packsBeside(_option(options, 'out'), platform),
      );
    case 'table':
      _toolsTable(set, options);
    case 'smoke':
      final String platform = _option(options, 'platform');
      final String archive = p.join(
        Platform.environment['BUILD_WORKING_DIRECTORY'] ?? '',
        _option(options, 'archive'),
      );
      final Directory work = Directory.systemTemp.createTempSync('smoke_');
      await _scannerSmoke(File(archive).readAsBytesSync(), work.path, platform);
      try {
        work.deleteSync(recursive: true);
      } on FileSystemException {
        // Left in the system temp directory.
      }
    default:
      stderr.write(
        'usage: tools build|table|smoke|pack-check --module=M ...\n',
      );
      exit(2);
  }
}

/// The pack archives a job for [platform] left in [dir].
Map<OwnPack, List<int>> _packsBeside(String dir, String platform) => {
  for (final pack in OwnPack.values)
    if (File(p.join(dir, pack.fileName(platform))) case final File file
        when file.existsSync())
      pack: file.readAsBytesSync(),
};

/// Makes the macOS executables among [files] reproducible (see
/// `normalizeScratchPath`) and signs each again with `codesign`: ad hoc, with
/// no timestamp, under its own file name. The tools of the release only; a
/// user's build of the same program keeps what `dart compile exe` wrote.
Future<void> _reproducibleMacho(
  SetFiles files,
  String work,
  String platform,
) async {
  final scratch = Directory(p.join(work, 'sign'))..createSync(recursive: true);
  for (final String path in files.keys.toList()) {
    final Uint8List bytes = Uint8List.fromList(files[path]!);
    if (bytes.length < 4 ||
        ByteData.sublistView(bytes).getUint32(0, Endian.little) != 0xfeedfacf) {
      continue;
    }
    final Uint8List? fixed = normalizeScratchPath(bytes, '$platform $path');
    if (fixed == null) continue;
    final file = File(p.join(scratch.path, p.basename(path)))
      ..writeAsBytesSync(fixed);
    final ProcessResult sign = await Process.run('codesign', [
      '--force',
      '--sign',
      '-',
      file.path,
    ]);
    if (sign.exitCode != 0) {
      stderr.writeln('release: codesign of $path failed: ${sign.stderr}');
      exit(1);
    }
    files[path] = file.readAsBytesSync();
    file.deleteSync();
  }
}

Future<void> _toolsBuild(
  String root,
  ToolSet set,
  Map<String, String> options,
) async {
  final String platform = _option(options, 'platform');
  if (!platforms.contains(platform)) {
    stderr.writeln(
      'release: --platform must be one of ${platforms.join(', ')}',
    );
    exit(2);
  }
  final String asked = options['version'] ?? '';
  if (asked.isNotEmpty && asked != set.alsoVersion) {
    stderr.writeln('release: --version must be ${set.alsoVersion}');
    exit(2);
  }
  final out = Directory(_option(options, 'out'))..createSync(recursive: true);
  final String bazel = options['bazel'] ?? 'bazel';
  final work = Directory(
    options['work'] ??
        Directory.systemTemp.createTempSync('prebuilt_tools_').path,
  )..createSync(recursive: true);
  final String bazelVersion = File(p.join(root, set.module, '.bazelversion'))
      .readAsStringSync();
  final builds = <SetFiles>[];
  for (final n in [1, 2]) {
    final ws = Directory(p.join(work.path, 'build-$n'))
      ..createSync(recursive: true);
    File(p.join(ws.path, 'MODULE.bazel')).writeAsStringSync(
      consumerModule(set, root, asked.isEmpty ? null : asked),
    );
    File(p.join(ws.path, 'BUILD.bazel')).writeAsStringSync('');
    File(p.join(ws.path, '.bazelversion')).writeAsStringSync(bazelVersion);
    // No cache: the second build must make every byte again.
    const noCache = ['--disk_cache=', '--remote_cache='];
    await _run(
      bazel,
      consumerBazelArgs(work.path, n, ['build', ...noCache, set.target]),
      ws.path,
    );
    final String files = await _run(
      bazel,
      consumerBazelArgs(work.path, n, [
        'cquery',
        ...noCache,
        '--output=files',
        set.target,
      ]),
      ws.path,
      capture: true,
    );
    final set_ = <String, List<int>>{};
    for (final line in const LineSplitter().convert(files)) {
      if (line.trim().isEmpty) continue;
      final int at = line.indexOf('/prebuilt_set/');
      if (at < 0) continue;
      set_[line.substring(at + '/prebuilt_set/'.length)] = File(
        p.isAbsolute(line) ? line : p.join(ws.path, line),
      ).readAsBytesSync();
    }
    if (platform.startsWith('macos-')) {
      await _reproducibleMacho(set_, work.path, platform);
    }
    if (!set_.containsKey('tools.json')) {
      stderr.writeln('release: build $n of ${set.target} made no tools.json');
      exit(1);
    }
    await _run(bazel, consumerBazelArgs(work.path, n, ['shutdown']), ws.path);
    builds.add(
      set.module == 'rules_flutter'
          ? await addPack((
              root: root,
              work: work.path,
              n: n,
              platform: platform,
              bazel: bazel,
              run: _run,
            ), set_)
          : set_,
    );
  }
  final Object? manifest = jsonDecode(utf8.decode(builds.first['tools.json']!));
  final Object? version = manifest is Map<String, Object?>
      ? manifest[set.versionKey]
      : null;
  if (version is! String) {
    stderr.writeln('release: tools.json has no ${set.versionKey}');
    exit(1);
  }
  if ((asked.isNotEmpty || version == set.alsoVersion) && version != asked) {
    stderr.writeln('release: the set is of $version, not "$asked"');
    exit(1);
  }
  final List<String> all = differences(builds[0], builds[1]);
  // A pack of its own can stay away: a project then compiles the module.
  final packProblems = <OwnPack, List<String>>{};
  final problems = <String>[];
  for (final l in all) {
    final OwnPack? pack = ownPackOf(l);
    (pack == null ? problems : packProblems.putIfAbsent(pack, () => [])).add(l);
  }
  // A pack that differs must not end as a release without tools.
  if (problems.any((l) => l.contains(packFile))) {
    stderr.writeln('release: ${problems.join('\n')}');
    exit(1);
  }
  final String base = Sidecar.baseName(platform);
  String? digest;
  String? scannerDigest;
  final packDigests = <OwnPack, String>{};
  final List<String> elf = elfOnMacos(platform, builds.first);
  if (elf.isNotEmpty) {
    stderr.writeln('release: ${set.target} on $platform:');
    elf.forEach((l) => stderr.writeln('  $l'));
    exit(1);
  }
  if (problems.isEmpty) {
    final split = splitSet(builds.first);
    final List<int> archive = tarGz(split.tools);
    File(p.join(out.path, '$base.tar.gz')).writeAsBytesSync(archive);
    digest = sha256.convert(archive).toString();
    stdout.writeln(
      'tools: ${set.module} $version $platform: ${split.tools.length} files, '
      'reproducible, $digest',
    );
    if (split.scanner.isNotEmpty) {
      final List<int> scanner = tarGz(split.scanner);
      File(p.join(out.path, Sidecar.scannerName(platform)))
          .writeAsBytesSync(scanner);
      scannerDigest = sha256.convert(scanner).toString();
      stdout.writeln(
        'tools: ${set.module} pub scanner $platform: '
        '${split.scanner.length} files, reproducible, $scannerDigest',
      );
      await _scannerSmoke(scanner, work.path, platform);
    }
    for (final MapEntry(key: pack, value: files) in split.packs.entries) {
      if (packProblems[pack] case final List<String> differ) {
        stderr.writeln(
          'tools: ${set.module} $version $platform ships without its '
          '${pack.id}, two builds of it differ:',
        );
        differ.forEach((l) => stderr.writeln('  $l'));
        continue;
      }
      final List<int> archive = tarGz(files);
      File(p.join(out.path, pack.fileName(platform))).writeAsBytesSync(archive);
      final String digest = packDigests[pack] = sha256
          .convert(archive)
          .toString();
      stdout.writeln(
        'tools: ${set.module} $version ${pack.id} $platform: '
        '${archive.length} bytes, reproducible, $digest',
      );
    }
  } else {
    stderr.writeln(
      'tools: ${set.module} $version $platform is not reproducible; it ships '
      'no prebuilt tools:',
    );
    problems.forEach((l) => stderr.writeln('  $l'));
  }
  File(p.join(out.path, '$base.json')).writeAsStringSync(
    Sidecar(
      module: set.module,
      platform: platform,
      version: version,
      sha256: digest,
      problems: problems,
      pubScannerSha256: scannerDigest,
      packSha256: packDigests,
      packProblems: problems.isEmpty ? packProblems : const {},
    ).encode(),
  );
}

/// Runs the scanner archive [archive] the way a pub fetch on [platform] does
/// (`run_pub_archive_scans`: its `dartaotruntime` over its snapshot) on a
/// small clean package, on this job's host, which is [platform]. Exits 1 when
/// a macOS archive holds an ELF image (which a host can still run under
/// Rosetta: the 0.44.0 macos-x64 scanner did), or the verdict is not
/// `{"ok":true}` within 2 minutes: 0.44.0 shipped a macOS scanner that the
/// runtime was killed for at every fetch (#909), and nothing ran it before
/// the release.
Future<void> _scannerSmoke(
  List<int> archive,
  String work,
  String platform,
) async {
  final dir = Directory(p.join(work, 'scanner-smoke'));
  if (dir.existsSync()) dir.deleteSync(recursive: true);
  dir.createSync(recursive: true);
  final entries = untarGzEntries(archive);
  final List<String> elf = elfOnMacos(platform, {
    for (final e in entries) e.name: e.data,
  });
  if (elf.isNotEmpty) {
    stderr.writeln('release: pub scanner $platform: ${elf.join('; ')}');
    exit(1);
  }
  for (final e in entries) {
    final String path = p.join(dir.path, e.name);
    File(path)
      ..createSync(recursive: true)
      ..writeAsBytesSync(e.data);
    // The archive's own modes, as a fetch extracts them: a runtime that lost
    // its exec bit fails here as it would for a user.
    if (!Platform.isWindows) {
      final ProcessResult chmod = await Process.run('chmod', [
        e.mode.toRadixString(8),
        path,
      ]);
      if (chmod.exitCode != 0) {
        stderr.writeln('release: chmod of $path failed: ${chmod.stderr}');
        exit(1);
      }
    }
  }
  final names = scannerFiles(platform);
  final String runtime = p.join(dir.path, names.runtime);
  final String snapshot = p.join(dir.path, names.snapshot);
  final package = File(p.join(dir.path, 'smoke.tar.gz'))
    ..writeAsBytesSync(scannerSmokePackage());
  final Process run = await Process.start(runtime, [snapshot, package.path]);
  final Future<String> out = run.stdout.transform(utf8.decoder).join();
  final Future<String> err = run.stderr.transform(utf8.decoder).join();
  // A scanner that hangs fails here, not at the job's time limit.
  final int code = await run.exitCode.timeout(
    const Duration(minutes: 2),
    onTimeout: () {
      run.kill(ProcessSignal.sigkill);
      stderr.writeln(
        'release: pub scanner $platform: no verdict within 2 minutes',
      );
      exit(1);
    },
  );
  final String? problem = scannerSmokeProblem(code, await out, await err);
  if (problem != null) {
    stderr.writeln('release: pub scanner $platform: $problem');
    exit(1);
  }
  stdout.writeln('tools: pub scanner $platform runs: {"ok":true}');
  // Best effort: on Windows the image can still be locked (a virus scan).
  try {
    dir.deleteSync(recursive: true);
  } on FileSystemException {
    // Left under the work directory.
  }
}

void _toolsTable(ToolSet set, Map<String, String> options) {
  final String tag = _option(options, 'tag');
  final artifacts = Directory(_option(options, 'artifacts'));
  final out = Directory(_option(options, 'out'))..createSync(recursive: true);
  final String download =
      options['download'] ??
      'https://github.com/${Platform.environment['GITHUB_REPOSITORY'] ?? 'SimpleSoftwareOrg/ai_rules_dart'}/releases/download';
  final archives = <Sidecar, List<int>?>{};
  final scanners = <Sidecar, List<int>?>{};
  final Map<Sidecar, File> files = {};
  final Map<Sidecar, File> scannerFiles = {};
  final packs = <Sidecar, Map<OwnPack, List<int>>>{};
  if (artifacts.existsSync()) {
    for (final e in artifacts.listSync(recursive: true)) {
      final String name = p.basename(e.path);
      if (e is! File || !name.startsWith('tools-') || !name.endsWith('.json')) {
        continue;
      }
      final s = Sidecar.parse(e.readAsStringSync());
      if (s.module != set.module) continue;
      final archive = File(e.path.replaceFirst(RegExp(r'\.json$'), '.tar.gz'));
      archives[s] = archive.existsSync() ? archive.readAsBytesSync() : null;
      files[s] = archive;
      final scanner = File(
        p.join(p.dirname(e.path), Sidecar.scannerName(s.platform)),
      );
      scanners[s] = scanner.existsSync() ? scanner.readAsBytesSync() : null;
      scannerFiles[s] = scanner;
      packs[s] = _packsBeside(p.dirname(e.path), s.platform);
    }
  }
  final result = toolsTable(
    set: set,
    tag: tag,
    download: download,
    archives: archives,
    scanners: scanners,
    packs: packs,
  );
  for (final MapEntry<Sidecar, List<int>?> e in archives.entries) {
    if (e.key.sha256 == null) continue;
    files[e.key]!.copySync(
      p.join(out.path, assetName(tag, e.key.version, e.key.platform)),
    );
    for (final OwnPack pack in e.key.packSha256.keys) {
      File(p.join(out.path, pack.assetName(tag, e.key.version, e.key.platform)))
          .writeAsBytesSync(packs[e.key]![pack]!);
    }
    if (e.key.pubScannerSha256 == null) continue;
    scannerFiles[e.key]!.copySync(
      p.join(out.path, scannerAssetName(tag, e.key.platform)),
    );
  }
  File(_option(options, 'table')).writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(result.table)}\n',
  );
  // What differed stays in the job's log; the notes get one readable line.
  for (final line in result.absent) {
    stderr.writeln('release: built from source on $line');
  }
  stdout.writeln(
    toolsNote(
      table: result.table,
      differed: result.differed,
      missing: result.missing,
      packless: result.packless,
    ),
  );
}

Future<String> _run(
  String exe,
  List<String> args,
  String dir, {
  bool capture = false,
}) async {
  final Process process = await Process.start(
    exe,
    args,
    workingDirectory: dir,
    mode: capture ? ProcessStartMode.normal : ProcessStartMode.inheritStdio,
  );
  final Future<String> out = capture
      ? process.stdout.transform(utf8.decoder).join()
      : Future.value('');
  if (capture) process.stderr.listen(stderr.add);
  final int code = await process.exitCode;
  if (code != 0) {
    stderr.writeln('release: $exe ${args.join(' ')} failed ($code) in $dir');
    exit(1);
  }
  return out;
}
