// Build-action runner for the `dart_analyze` aspect's format check: `dart format`
// over a staged project directory.
//
// `dart format` produces no output artifact, but a Bazel action must; this
// runner forwards the formatter's diagnostics and writes the stamp file only
// on success. Pure Dart (no shell) so the action is portable to Windows.
//
// Files are named individually from a manifest rather than by handing the
// formatter the project directory. The staged project also holds the harness
// (stub pubspecs, package_config.json), the target's dependencies and any lint
// ruleset an options file pulls in — none of which are the target's to format.
//
// Supports both one-shot execution (with `@flagfile` expansion) and Bazel's
// multiplexed `--persistent_worker` binary protobuf protocol over
// stdin/stdout, running `package:dart_style` in-process when the target's
// language version is supported and falling back to the SDK's `dart format` CLI
// otherwise.
//
// A worker remembers the files it found formatted (`format_memory.dart`) and
// hands only the others to the formatter, whichever of the two it is. Those are
// laid out and read; a remembered file costs a comparison of the digest Bazel
// sends. What the check prints is what a check of all files prints.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dart_style/dart_style.dart';
// ignore: implementation_imports
import 'package:dart_style/src/analysis_options/analysis_options_file.dart';
// ignore: implementation_imports
import 'package:dart_style/src/analysis_options/file_system.dart';
// ignore: implementation_imports
import 'package:dart_style/src/analysis_options/io_file_system.dart';
import 'package:package_config/package_config.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:rules_dart_worker/worker_protocol.dart';
import 'package:rules_dart_worker/worker_tool_fs.dart';

import 'format_memory.dart';
import 'format_options.dart';
import 'lib/worker_timing.dart';
import 'private_home.dart';
import 'project_layout.dart';

const _argvBudget = 8000;

Future<void> main(List<String> rawArgs) async {
  final List<String> args = expandParamFiles(rawArgs);
  final Duration clockOffset = takeWorkerClockOffset(args);
  if (args.contains('--persistent_worker')) {
    await _runPersistentWorker(
      timed: takeWorkerTiming(args),
      clockOffset: clockOffset,
    );
    exit(0);
  }
  final int rc = await runFormatRequest(args, outSink: stdout, errSink: stderr);
  if (rc != 0) exit(rc);
}

Future<void> _runPersistentWorker({
  required bool timed,
  required Duration clockOffset,
}) async {
  final memory = FormatMemory();
  await serveWorker(
    input: stdin,
    output: stdout,
    maxConcurrent: 4,
    clockOffset: clockOffset,
    handle: (Uint8List bytes, _, _) async {
      final request = WorkerRequest.read(bytes, copyDigests: false);
      final output = StringBuffer();
      final WorkerTiming? timing = timed ? WorkerTiming('format_runner') : null;
      var code = 1;
      try {
        final List<String> expanded = expandParamFiles(request.arguments);
        code = await runFormatRequest(
          expanded,
          outSink: output,
          errSink: output,
          memory: memory,
          inputs: request.inputs,
          timing: timing,
        );
      } on Object catch (e, st) {
        // A worker must answer every request, so this stays broad; the error
        // goes to the work response and to stderr (Bazel keeps worker stderr
        // in the worker log).
        stderr.writeln('format_runner: unhandled exception: $e');
        stderr.writeln(st);
        output
          ..writeln('format_runner: unhandled exception: $e')
          ..writeln(st);
        code = 1;
      }
      if (timing != null) {
        timing.fact('exit', code);
        stderr.writeln(timing.line());
      }
      return (exitCode: code, output: output.toString());
    },
  );
}

/// The SDK `<major>.<minor>` series whose `dart format` rules match the
/// vendored `package:dart_style`, and the minimum patch within that series.
/// Mirrors `FORMATTER_SDK_SERIES` and `FORMATTER_MIN_SDK_PATCH` in
/// `dart/private/dart_analyze_aspect.bzl`.
const formatterSdkSeries = (3, 14);
const formatterMinSdkPatch = 0;
const formatterMinLanguageVersion = (2, 12);
const formatterMax2xMinor = 19;

final class FormatMode {
  const FormatMode({
    required this.inProcess,
    required this.languageVersion,
    required this.parsedLanguageVersion,
    required this.sdkLanguageVersion,
  });

  final bool inProcess;
  final String languageVersion;
  final Version? parsedLanguageVersion;
  final Version? sdkLanguageVersion;
}

(int, int, int)? _parseSdkVersion(String version) {
  final List<String> v = version.split('-').first.split('+').first.split('.');
  if (v.length < 2) return null;
  final int? major = int.tryParse(v[0]);
  final int? minor = int.tryParse(v[1]);
  if (major == null || minor == null || major < 0 || minor < 0) return null;
  var patch = 0;
  if (v.length >= 3) {
    final int? parsedPatch = int.tryParse(v[2]);
    if (parsedPatch == null || parsedPatch < 0) return null;
    patch = parsedPatch;
  }
  return (major, minor, patch);
}

(int, int)? _parseMajorMinor(String version) {
  final List<String> parts = version.split('.');
  if (parts.length != 2) return null;
  final int? major = int.tryParse(parts[0]);
  final int? minor = int.tryParse(parts[1]);
  if (major == null || minor == null || major < 0 || minor < 0) return null;
  return (major, minor);
}

/// Decides which formatter and language version `format_runner` uses.
///
/// Mirrors `resolve_format_mode` in `dart/private/dart_analyze_aspect.bzl`.
FormatMode resolveFormatMode(String sdkVersion, String languageVersion) {
  final (int, int, int)? sdk = _parseSdkVersion(sdkVersion);
  if (sdk == null) {
    return FormatMode(
      inProcess: false,
      languageVersion: languageVersion.isEmpty ? 'latest' : languageVersion,
      parsedLanguageVersion: null,
      sdkLanguageVersion: null,
    );
  }
  final (int sdkMajor, int sdkMinor, int sdkPatch) = sdk;
  final sdkLv = Version(sdkMajor, sdkMinor, 0);
  final (int, int) lv;
  final String effectiveLv;
  if (languageVersion.isEmpty || languageVersion == 'latest') {
    lv = (sdkMajor, sdkMinor);
    effectiveLv = '$sdkMajor.$sdkMinor';
  } else {
    final (int, int)? parsed = _parseMajorMinor(languageVersion);
    if (parsed == null) {
      return FormatMode(
        inProcess: false,
        languageVersion: languageVersion,
        parsedLanguageVersion: null,
        sdkLanguageVersion: sdkLv,
      );
    }
    lv = parsed;
    effectiveLv = '${lv.$1}.${lv.$2}';
  }

  final parsedLv = Version(lv.$1, lv.$2, 0);
  final minLv = Version(
    formatterMinLanguageVersion.$1,
    formatterMinLanguageVersion.$2,
    0,
  );
  final bool sdkMatches =
      (sdkMajor, sdkMinor) == formatterSdkSeries &&
      sdkPatch >= formatterMinSdkPatch;
  final bool lvValid2x =
      lv.$1 == 2 &&
      lv.$2 >= formatterMinLanguageVersion.$2 &&
      lv.$2 <= formatterMax2xMinor;
  final bool ok3x = lv.$1 == 3 && lv.$2 >= 0 && lv.$2 <= formatterSdkSeries.$2;
  final bool lvSupported =
      (lvValid2x || ok3x) && parsedLv >= minLv && parsedLv <= sdkLv;
  final bool inProcess = sdkMatches && lvSupported;
  return FormatMode(
    inProcess: inProcess,
    languageVersion: effectiveLv,
    parsedLanguageVersion: inProcess ? parsedLv : null,
    sdkLanguageVersion: sdkLv,
  );
}

String _resolveSdkVersion(String? sdkVersionArg, String? dartPath) {
  if (sdkVersionArg != null && sdkVersionArg.isNotEmpty) {
    return sdkVersionArg;
  }
  if (dartPath != null && dartPath.isNotEmpty) {
    final versionFile = File(
      p.join(File(dartPath).parent.parent.path, 'version'),
    );
    if (versionFile.existsSync()) {
      return versionFile.readAsStringSync().trim();
    }
  }
  return Platform.version.split(' ').first;
}

final _langOverridePattern = RegExp(
  r'^(\s*//\s*@dart\s*=\s*)([0-9]+)\.([0-9]+)',
  multiLine: true,
);

String? _probeForSdkOverride(String text, Version? sdkLanguageVersion) {
  if (sdkLanguageVersion == null) return null;
  final RegExpMatch? match = _langOverridePattern.firstMatch(text);
  if (match == null) return null;
  final String majorStr = match[2]!;
  final String minorStr = match[3]!;
  final int? major = int.tryParse(majorStr);
  final int? minor = int.tryParse(minorStr);
  if (major == null || minor == null) return null;
  final overrideLv = Version(major, minor, 0);
  if (overrideLv <= sdkLanguageVersion) return null;
  final String highMajor = '9' * majorStr.length;
  final String highMinor = '9' * minorStr.length;
  return text.replaceRange(
    match.start,
    match.end,
    '${match[1]!}$highMajor.$highMinor',
  );
}

/// Runs one request, `--format-options` or a format check.
///
/// With [memory] (a worker's), files it holds as clean are not handed to the
/// formatter, and those found clean are added. [inputs] are the digests Bazel
/// sent, by exec path. [timing] gets the numbers of files.
Future<int> runFormatRequest(
  List<String> args, {
  required StringSink outSink,
  required StringSink errSink,
  FormatMemory? memory,
  Map<String, Uint8List> inputs = const {},
  WorkerTiming? timing,
}) async {
  if (args.isNotEmpty && args.first == '--format-options') {
    return runFormatOptions(args.sublist(1), errSink: errSink);
  }
  final String? layout = args.contains(layoutFlag)
      ? args.elementAtOrNull(args.indexOf(layoutFlag) + 1)
      : null;
  final _Recall? recall = memory == null
      ? null
      : _Recall(memory, sentInputs: inputs, layoutPath: layout);
  final int? code = await _runLaidOut(
    args,
    recall,
    outSink: outSink,
    errSink: errSink,
  );
  if (recall != null) {
    timing
      ?..subject = recall.stamp
      ..fact('files', recall.fileCount)
      ..fact('remembered', recall.clean.length)
      ..fact('checked', recall.fileCount - recall.clean.length);
  }
  if (code != null) return code;
  // `dart format` answered a check of some files in words that do not say what
  // a check of all would print: check them all.
  timing?.reason('unknown answer of dart format');
  final int? whole = await _runLaidOut(
    args,
    null,
    outSink: outSink,
    errSink: errSink,
  );
  return whole!;
}

/// Lays the project out and checks it. Null when the check has to run again
/// without [recall]; nothing was printed then.
Future<int?> _runLaidOut(
  List<String> args,
  _Recall? recall, {
  required StringSink outSink,
  required StringSink errSink,
}) async {
  // The project may be named by a layout manifest: built here, before
  // anything reads it, and removed afterwards.
  final ({List<String> args, String? project}) laidOut;
  try {
    laidOut = applyLayoutArgs(args, narrow: recall?.narrow);
  } on FormatException catch (e) {
    errSink.writeln('format_runner: ${e.message}');
    return 64;
  } on LayoutException catch (e) {
    errSink.writeln(e.message);
    return 1;
  }
  try {
    return await _runFormat(
      laidOut.args,
      recall,
      fresh: laidOut.project != null,
      outSink: outSink,
      errSink: errSink,
    );
  } finally {
    if (laidOut.project case final String project) removeLayout(project);
  }
}

/// What a request knows from the worker's memory before anything is laid out.
class _Recall {
  _Recall(this.memory, {required this.sentInputs, required this.layoutPath});

  final FormatMemory memory;

  /// The digests Bazel sent, by the paths it uses ([inputsAsNamed]).
  final Map<String, Uint8List> sentInputs;
  final String? layoutPath;

  /// What decides the verdict on a file beside its bytes; null when unknown
  /// ([formatSetting]).
  String? setting;

  /// The files found clean in [memory], by staged path.
  final Set<String> clean = {};

  /// The files `dart format` has to check and nobody has staged yet: the exec
  /// path of each, by staged path ([_openFiles]).
  final Map<String, String> unstaged = {};

  /// The digest that Bazel sent for each file to check, by staged path.
  final Map<String, Uint8List> sent = {};
  int fileCount = 0;
  String stamp = '?';

  /// Whether every file is clean, so that nothing was laid out.
  bool allClean = false;

  /// The digest that Bazel sent for the file at [path], if it is that of
  /// [bytes], which this process read. Null says that nothing may be remembered
  /// of them: the file was saved in between, or its digest says nothing.
  Uint8List? digestOf(String path, Uint8List bytes) {
    final Uint8List? digest = sent[path];
    return isAsSent(digest, bytes) ? digest : null;
  }

  /// Remembers [path] as clean with the bytes that [digest] names, if any.
  void found(String path, Uint8List? digest) {
    if (digest != null) memory.put(path, digest, setting: setting);
  }

  /// [layout] without the files [memory] holds as clean in this setting; null
  /// when it holds them all. The whole one when the setting is not known.
  LayoutManifest? narrow(LayoutManifest layout, List<String> args) {
    final _FormatArgs? parsed = _parseFormatArgs(args, errSink: StringBuffer());
    if (parsed == null) return layout;
    final String sdk = _resolveSdkVersion(parsed.sdkVersion, parsed.dart);
    final FormatMode mode = resolveFormatMode(sdk, parsed.languageVersion);
    final Map<String, Uint8List> inputs = inputsAsNamed(
      sentInputs,
      parsed.stamp,
    );
    final Set<String> checked = checkedPaths(layout);
    // The first file of a short path is the one laid out.
    final pathOf = <String, String>{};
    for (final LayoutFile f in layout.files) {
      if (!f.isExternal) pathOf.putIfAbsent('src/${f.shortPath}', () => f.path);
    }
    final List<String> listed = _listedFiles(parsed.manifest);
    final own = <({String line, String path, String staged})>[];
    for (final line in listed) {
      final String? path = pathOf[line];
      if (path == null || !checked.contains(path)) continue;
      final String staged = _join(parsed.project, line);
      own.add((line: line, path: path, staged: staged));
      if (inputs[path] case final Uint8List digest) sent[staged] = digest;
    }
    final LayoutManifest? read = readBesideChecked(layout);
    if (read == null) return layout;
    setting = formatSetting(
      tool: [
        if (mode.inProcess) 'in process' else 'dart format',
        '${parsed.dart}',
        sdk,
        mode.languageVersion,
      ],
      layout: read,
      inputs: inputs,
      isRequestFile: (path) =>
          path == layoutPath ||
          path == parsed.manifest ||
          // Bazel puts the arguments of the file it wrote them to into the
          // request, and names the file after the first output.
          (path.startsWith('${parsed.stamp}-') && path.endsWith('.params')),
    );
    final String? known = setting;
    if (known == null) return layout;
    // By staged place: a second file of the same short path must not be staged
    // where the first is written.
    final leftOut = <String>{};
    for (final (:line, :path, :staged) in own) {
      if (sent[staged] case final Uint8List digest
          when memory.isClean(staged, digest, setting: known) &&
              File(path).existsSync()) {
        clean.add(staged);
        leftOut.add(line);
        continue;
      }
      if (!mode.inProcess) {
        unstaged[staged] = path;
        leftOut.add(line);
      }
    }
    allClean = listed.isNotEmpty && clean.length == listed.length;
    if (allClean) {
      removeLayout(parsed.project);
      return null;
    }
    return read.withFiles([
      for (final LayoutFile f in read.files)
        if (f.isExternal || !leftOut.contains('src/${f.shortPath}')) f,
    ]);
  }
}

Future<int?> _runFormat(
  List<String> args,
  _Recall? recall, {
  required bool fresh,
  required StringSink outSink,
  required StringSink errSink,
}) async {
  final _FormatArgs? parsed = _parseFormatArgs(args, errSink: errSink);
  if (parsed == null) return 64;
  final String project = parsed.project;
  final String stamp = parsed.stamp;
  final String languageVersion = parsed.languageVersion;
  recall?.stamp = stamp;
  if (recall != null && recall.allClean) {
    recall.fileCount = recall.clean.length;
    File(stamp).writeAsStringSync('formatted\n');
    return 0;
  }

  // A project just laid out holds what its manifest lists and nothing else.
  final Set<String>? stagedPaths = fresh ? _stagedPaths(project) : null;
  final Set<String>? allowedSrcPaths = fresh
      ? null
      : pruneStagedSrcFiles(project);

  final List<String>? files = _readFormatManifest(
    project: project,
    manifest: parsed.manifest,
    allowedSrcPaths: allowedSrcPaths,
    stagedPaths: stagedPaths,
    elsewhere: {...?recall?.clean, ...?recall?.unstaged.keys},
    errSink: errSink,
  );
  if (files == null) return 1;
  recall?.fileCount = files.length;
  final String projectRoot = p.normalize(p.absolute(project));
  final String srcRoot = p.normalize(p.join(projectRoot, 'src'));

  final String sdk = _resolveSdkVersion(parsed.sdkVersion, parsed.dart);
  final FormatMode mode = resolveFormatMode(sdk, languageVersion);
  final Version? parsedVersion = mode.parsedLanguageVersion;
  if (!mode.inProcess || parsedVersion == null) {
    if (parsed.dart case final dart?) {
      return _runSubprocessFallback((
        dart: dart,
        project: project,
        files: files,
        languageVersion: mode.languageVersion,
        stamp: stamp,
        outSink: outSink,
        errSink: errSink,
      ), recall);
    }
    errSink.writeln(
      'format_runner: unsupported --language-version "$languageVersion" '
      'for SDK "$sdk"',
    );
    return 64;
  }

  final outBuf = StringBuffer();
  final errBuf = StringBuffer();
  final session = _FormatSession(
    fileSystem: _BoundedFileSystem(
      IOFileSystem(),
      srcRoot: srcRoot,
      projectRoot: projectRoot,
    ),
    projectRoot: projectRoot,
    errBuf: errBuf,
    recall: recall,
  );

  final stopwatch = Stopwatch()..start();
  final ({int changedCount, bool hadError}) outcome = await session.formatFiles(
    files,
    parsedVersion: parsedVersion,
    sdkLanguageVersion: mode.sdkLanguageVersion,
    outBuf: outBuf,
  );
  stopwatch.stop();
  return _reportFormatResult((
    project: project,
    stamp: stamp,
    fileCount: files.length,
    changedCount: outcome.changedCount,
    hadError: outcome.hadError,
    elapsedSeconds: (stopwatch.elapsedMilliseconds / 1000).toStringAsFixed(2),
    outBuf: outBuf,
    errBuf: errBuf,
    outSink: outSink,
    errSink: errSink,
  ));
}

/// Parsed `format_runner` command line; null after reporting a bad flag.
typedef _FormatArgs = ({
  String? dart,
  String? sdkVersion,
  String project,
  String manifest,
  String stamp,
  String languageVersion,
});

/// Parses the command line, requiring the project inputs.
_FormatArgs? _parseFormatArgs(
  List<String> args, {
  required StringSink errSink,
}) {
  String? dart;
  String? sdkVersion;
  String? project;
  String? manifest;
  String? stamp;
  String? languageVersion;
  for (var i = 0; i < args.length; i++) {
    final String arg = args[i];
    if (arg.isEmpty) continue;
    switch (arg) {
      case '--dart':
        dart = args[++i];
      case '--sdk-version':
        sdkVersion = args[++i];
      case '--project':
        project = args[++i];
      case '--manifest':
        manifest = args[++i];
      case '--stamp':
        stamp = args[++i];
      case '--language-version':
        languageVersion = args[++i];
      default:
        errSink.writeln('format_runner: unknown argument $arg');
        return null;
    }
  }
  if (project == null ||
      manifest == null ||
      stamp == null ||
      languageVersion == null) {
    errSink.writeln(
      'format_runner: --project, --manifest, --stamp, and '
      '--language-version are required',
    );
    return null;
  }
  return (
    dart: dart,
    sdkVersion: sdkVersion,
    project: project,
    manifest: manifest,
    stamp: stamp,
    languageVersion: languageVersion,
  );
}

/// The lines of the manifest of files to check: `src/<short path>`.
List<String> _listedFiles(String manifest) => [
  for (final String line in File(manifest).readAsLinesSync())
    if (line.trim() case final String file when file.isNotEmpty) file,
];

/// The lines of a laid out project's `src_manifest.txt`, below `src/`; null
/// when a directory input stands for files it does not list.
Set<String>? _stagedPaths(String project) {
  final Set<String> lines = File('$project/.dart_tool/src_manifest.txt')
      .readAsLinesSync()
      .toSet();
  return lines.contains('*') ? null : lines;
}

/// The manifest's files, refused when empty or outside the staged sources.
/// Those in [elsewhere] are the project's too, but not staged.
///
/// Returns null after reporting the problem.
List<String>? _readFormatManifest({
  required String project,
  required String manifest,
  required Set<String>? allowedSrcPaths,
  required Set<String>? stagedPaths,
  required Set<String> elsewhere,
  required StringSink errSink,
}) {
  final List<String> files = [
    for (final String line in _listedFiles(manifest)) _join(project, line),
  ];
  if (files.isEmpty) {
    errSink.writeln('format_runner: no files listed in manifest $manifest');
    return null;
  }
  if (stagedPaths != null) {
    for (final file in files) {
      final String path = file.substring(project.length + 1);
      if (path.startsWith('src/') &&
          !elsewhere.contains(file) &&
          !stagedPaths.contains(path.substring(4))) {
        errSink.writeln(
          'format_runner: file not listed in src_manifest.txt: $file',
        );
        return null;
      }
    }
  }
  final String projectRoot = p.normalize(p.absolute(project));
  final String srcRoot = p.normalize(p.join(projectRoot, 'src'));
  if (allowedSrcPaths != null) {
    for (final file in files) {
      final String normFile = p.normalize(p.absolute(file));
      if (p.isWithin(srcRoot, normFile) &&
          !allowedSrcPaths.contains(normFile)) {
        errSink.writeln(
          'format_runner: file not listed in src_manifest.txt: $file',
        );
        return null;
      }
    }
  }
  return files;
}

/// Per-file formatter options resolved against the staged project.
typedef _FormatOptions = ({
  int? pageWidth,
  TrailingCommas? trailingCommas,
  List<String> experimentFlags,
});

/// Formats one request's files with cached per-directory options.
class _FormatSession {
  _FormatSession({
    required this.fileSystem,
    required this.projectRoot,
    required this.errBuf,
    required this.recall,
  });

  final _BoundedFileSystem fileSystem;
  final String projectRoot;
  final StringBuffer errBuf;
  final _Recall? recall;
  final Map<String, PackageConfig?> directoryConfigs = {};
  final Map<String, _FormatOptions> directoryOptions = {};
  final Set<String> failedReadPaths = {};

  /// The directories whose options were read with a warning, printed or
  /// already printed for another directory. A file there is never clean by its
  /// setting alone: the next check has to read the options and warn again.
  final Set<String> warnedDirectories = {};
  bool _warnedNow = false;

  /// Formats [files], reporting each file's outcome into [outBuf].
  Future<({int changedCount, bool hadError})> formatFiles(
    List<String> files, {
    required Version parsedVersion,
    required Version? sdkLanguageVersion,
    required StringBuffer outBuf,
  }) async {
    var changedCount = 0;
    var hadError = false;
    final _Recall? recall = this.recall;
    final FormatMemory? memory = recall?.memory;
    for (final path in files) {
      if (recall != null && recall.clean.contains(path)) continue;
      final file = File(path);
      if (!file.existsSync()) {
        errBuf.writeln('No file or directory found at "$path".');
        hadError = true;
        continue;
      }
      final _FormatOptions opts = await findOptions(file);
      final formatter = DartFormatter(
        languageVersion: parsedVersion,
        pageWidth: opts.pageWidth ?? DartFormatter.defaultPageWidth,
        trailingCommas: opts.trailingCommas,
        experimentFlags: opts.experimentFlags,
      );
      final String known = [
        parsedVersion,
        sdkLanguageVersion,
        opts.pageWidth,
        opts.trailingCommas,
        ...opts.experimentFlags,
      ].join('\t');
      final String? setting = warnedDirectories.contains(file.parent.path)
          ? null
          : recall?.setting;
      // Clean in another setting that gave this file the same options.
      if (recall?.sent[path] case final Uint8List digest
          when memory!.isClean(path, digest, options: known)) {
        memory.put(path, digest, setting: setting, options: known);
        recall!.clean.add(path);
        continue;
      }
      try {
        final String text;
        Uint8List? digest;
        if (recall == null) {
          text = file.readAsStringSync();
        } else {
          final Uint8List bytes = file.readAsBytesSync();
          digest = recall.digestOf(path, bytes);
          text = _decode(bytes, file);
        }
        final String? probe = _probeForSdkOverride(text, sdkLanguageVersion);
        if (probe != null) {
          formatter.formatSource(SourceCode(probe, uri: file.path));
        }
        final source = SourceCode(text, uri: file.path);
        final SourceCode output = formatter.formatSource(source);
        final changed = source.text != output.text;
        if (changed) {
          outBuf.writeln('Changed ${file.path}');
          changedCount++;
          memory?.remove(path);
        } else if (digest != null) {
          memory?.put(path, digest, setting: setting, options: known);
        }
      } on FormatterException catch (err) {
        errBuf.writeln(err.message(color: false));
        hadError = true;
      } on UnexpectedOutputException catch (err) {
        errBuf.writeln(
          '''Hit a bug in the formatter when formatting ${file.path}.
$err
Please report at github.com/dart-lang/dart_style/issues.''',
        );
        hadError = true;
      } on Object catch (err, stack) {
        errBuf.writeln(
          '''Hit a bug in the formatter when formatting ${file.path}.
Please report at github.com/dart-lang/dart_style/issues.
$err
$stack''',
        );
        hadError = true;
      }
    }
    return (changedCount: changedCount, hadError: hadError);
  }

  /// The nearest `package_config.json` at or above [file]'s directory,
  /// stopping at the staged project root.
  Future<PackageConfig?> findDirPackageConfig(File file) async {
    final String dir = file.parent.path;
    if (directoryConfigs.containsKey(dir)) {
      return directoryConfigs[dir];
    }
    try {
      var cur = Directory(p.normalize(p.absolute(dir)));
      while (true) {
        final PackageConfig? cfg = await findPackageConfig(cur, recurse: false);
        if (cfg != null) {
          return directoryConfigs[dir] = cfg;
        }
        final String normCurrent = p.normalize(cur.path);
        if (normCurrent == projectRoot) break;
        final Directory parent = cur.parent;
        if (p.normalize(parent.path) == normCurrent) break;
        cur = parent;
      }
      return directoryConfigs[dir] = null;
    } on FileSystemException {
      // An unreadable package config resolves nothing: format without
      // package URIs, as when no config exists.
      return directoryConfigs[dir] = null;
    } on PackageConfigError {
      // An unparsable config (bad JSON, unknown version) resolves nothing
      // either: same fallback. Anything else propagates.
      return directoryConfigs[dir] = null;
    }
  }

  Future<String?> resolvePackageUri(File file, Uri packageUri) async {
    final PackageConfig? config = await findDirPackageConfig(file);
    if (config == null) return null;
    return config.resolve(packageUri)?.toFilePath();
  }

  void reportFailedRead(String path) {
    _warnedNow = true;
    if (failedReadPaths.add(path)) {
      errBuf.writeln('Warning: Couldn\'t read file "$path".');
    }
  }

  /// The formatter options for [file]'s directory, read once and cached.
  Future<_FormatOptions> findOptions(File file) async {
    final String dir = file.parent.path;
    if (directoryOptions[dir] case final cached?) return cached;
    final int printed = errBuf.length;
    _warnedNow = false;
    _FormatOptions options = (
      pageWidth: null,
      trailingCommas: null,
      experimentFlags: <String>[],
    );
    try {
      final AnalysisOptions optionsFile = await findAnalysisOptions(
        fileSystem,
        await fileSystem.makePath(file.path),
        reportFailedRead: reportFailedRead,
        resolvePackageUri: (uri) => resolvePackageUri(file, uri),
      );
      options = (
        pageWidth: options.pageWidth,
        trailingCommas: options.trailingCommas,
        experimentFlags: _experimentFlags(optionsFile['analyzer']),
      );
      final ({int? pageWidth, TrailingCommas? trailingCommas})
      formatterOptions = _formatterSettings(optionsFile['formatter']);
      options = (
        pageWidth: formatterOptions.pageWidth ?? options.pageWidth,
        trailingCommas:
            formatterOptions.trailingCommas ?? options.trailingCommas,
        experimentFlags: options.experimentFlags,
      );
    } on PackageResolutionException catch (exception) {
      errBuf.writeln(
        'Warning: Package resolution error when reading '
        '"analysis_options.yaml" file for "${file.path}":\n$exception',
      );
    }
    if (_warnedNow || errBuf.length != printed) warnedDirectories.add(dir);
    return directoryOptions[dir] = options;
  }

  /// The `enable-experiment` flags in an `analyzer` options section.
  List<String> _experimentFlags(Object? analyzer) {
    if (analyzer case Map<Object?, Object?> analyzerMap) {
      if (analyzerMap case {'enable-experiment': final experiment?}) {
        switch (experiment) {
          case final String flag:
            return [flag];
          case final List<Object?> flags:
            final parsed = <String>[];
            for (final flag in flags) {
              switch (flag) {
                case final String flag:
                  parsed.add(flag);
                default:
                  errBuf.writeln(
                    'Warning: "enable-experiment" option list should contain '
                    'only strings, but contained "$flag".',
                  );
              }
            }
            return parsed;
          default:
            errBuf.writeln(
              'Warning: "enable-experiment" option should be a string or '
              'list of strings, but was "$experiment".',
            );
        }
      }
    }
    return <String>[];
  }

  /// The `formatter` options section: page width and trailing commas.
  ({int? pageWidth, TrailingCommas? trailingCommas}) _formatterSettings(
    Object? formatter,
  ) {
    if (formatter case Map<Object?, Object?> formatterMap) {
      int? pageWidth;
      TrailingCommas? trailingCommas;
      if (formatterMap case {'page_width': int width}) {
        pageWidth = width;
      }
      if (formatterMap case {'trailing_commas': var commas}) {
        switch (commas) {
          case 'automate':
            trailingCommas = TrailingCommas.automate;
          case 'preserve':
            trailingCommas = TrailingCommas.preserve;
          default:
            errBuf.writeln(
              'Warning: "trailing_commas" option should be "automate" or '
              '"preserve", but was "$commas".',
            );
        }
      }
      return (pageWidth: pageWidth, trailingCommas: trailingCommas);
    }
    return (pageWidth: null, trailingCommas: null);
  }
}

/// The text of [bytes], read from [file], as `readAsStringSync` gives it: its
/// own error where they are not UTF-8.
String _decode(Uint8List bytes, File file) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return file.readAsStringSync();
  }
}

/// Writes the run's summary and stamp file, returning its exit code.
typedef _FormatReport = ({
  String project,
  String stamp,
  int fileCount,
  int changedCount,
  bool hadError,
  String elapsedSeconds,
  StringBuffer outBuf,
  StringBuffer errBuf,
  StringSink outSink,
  StringSink errSink,
});

/// Writes the run's summary and stamp file, returning its exit code.
int _reportFormatResult(_FormatReport report) {
  final String time = report.elapsedSeconds;
  if (report.fileCount == 0) {
    report.outBuf.writeln('Formatted no files in $time seconds.');
  } else if (report.fileCount == 1) {
    report.outBuf.writeln(
      'Formatted 1 file (${report.changedCount} changed) in $time seconds.',
    );
  } else {
    report.outBuf.writeln(
      'Formatted ${report.fileCount} files (${report.changedCount} changed) '
      'in $time seconds.',
    );
  }

  var failed = false;
  final errStr = report.errBuf.toString();
  final outStr = report.outBuf.toString();
  report.errSink.write(_unstage(errStr, report.project));
  if (report.changedCount > 0 || report.hadError) {
    report.outSink.write(_unstage(outStr, report.project));
    failed = true;
  }
  if (_warned(errStr)) {
    report.errSink.writeln(
      'format_runner: `dart format` warned while reading analysis options, '
      'so the check would have run at stock defaults rather than the '
      'configured ones. Fix the options file named above.',
    );
    failed = true;
  }

  if (failed) {
    return 1;
  }
  File(report.stamp).writeAsStringSync('formatted\n');
  return 0;
}

/// A `dart format` CLI fallback invocation for one format request.
typedef _FallbackRequest = ({
  String dart,
  String project,
  List<String> files,
  String languageVersion,
  String stamp,
  StringSink outSink,
  StringSink errSink,
});

/// Checks the request's files with the SDK's `dart format`, all but those
/// [recall] knows to be clean, in the groups a check of all files makes. Null,
/// with nothing printed, when a group's answer cannot be told for all of its
/// files.
int? _runSubprocessFallback(_FallbackRequest request, _Recall? recall) {
  final said = <(StringSink, String)>[];
  var failed = false;
  var unknown = false;
  try {
    withPrivateHome('rules_dart_format_home.', (env) {
      for (final List<String> chunk in _chunks(request.files)) {
        final Map<String, Uint8List?> open = _openFiles(chunk, recall);
        if (open.isEmpty) continue;
        final ProcessResult result = Process.runSync(
          request.dart,
          [
            'format',
            '--output=none',
            '--set-exit-if-changed',
            '--language-version=${request.languageVersion}',
            ...open.keys,
          ],
          environment: env,
          stdoutEncoding: systemEncoding,
          stderrEncoding: systemEncoding,
        );
        final err = result.stderr as String;
        var out = result.stdout as String;
        final int known = chunk.length - open.length;
        if (result.exitCode == 0) {
          if (recall != null && err.isEmpty && _allClean(out, open.length)) {
            open.forEach(recall.found);
          }
        } else if (known > 0) {
          final String? whole = _withKnownFiles(out, known);
          if (whole == null) {
            unknown = true;
            return;
          }
          out = whole;
        }
        said.add((request.errSink, _unstage(err, request.project)));
        if (result.exitCode != 0) {
          said.add((request.outSink, _unstage(out, request.project)));
          failed = true;
        }
        if (_warned(err)) {
          said.add((
            request.errSink,
            'format_runner: `dart format` warned while reading analysis '
                'options, so the check would have run at stock defaults rather '
                'than the configured ones. Fix the options file named above.\n',
          ));
          failed = true;
        }
      }
    });
  } finally {
    if (!unknown) {
      for (final (StringSink sink, String text) in said) {
        sink.write(text);
      }
    }
  }
  if (unknown) return null;
  if (failed) return 1;
  File(request.stamp).writeAsStringSync('formatted\n');
  return 0;
}

/// The files of [chunk] that `dart format` has to check, each with the digest
/// that Bazel sent for it, or null for one that cannot be remembered.
///
/// `dart format` reads a file after this process did. So that it reads the
/// bytes that were compared with the digest, those are staged and not a link to
/// the file.
Map<String, Uint8List?> _openFiles(List<String> chunk, _Recall? recall) {
  final open = <String, Uint8List?>{};
  final folders = <String>{};
  for (final path in chunk) {
    if (recall != null && recall.clean.contains(path)) continue;
    open[path] = null;
    final String? source = recall?.unstaged[path];
    if (recall == null || source == null) continue;
    final staged = File(path);
    if (folders.add(p.dirname(path))) staged.parent.createSync(recursive: true);
    final Uint8List bytes;
    try {
      bytes = File(source).readAsBytesSync();
    } on FileSystemException {
      // For `dart format` to report.
      Link(path).createSync(File(source).absolute.path);
      continue;
    }
    staged.writeAsBytesSync(bytes);
    open[path] = recall.digestOf(path, bytes);
  }
  return open;
}

/// The last line of `dart format`: how many files it formatted and changed.
final _summaryPattern = RegExp(
  r'^Formatted (?:no files|(\d+) files? \((\d+) changed\)) in '
  r'([0-9.]+) seconds\.(\r?\n)?$',
);

/// The start of the last line of [out].
int _lastLine(String out) =>
    out.length < 2 ? 0 : out.lastIndexOf('\n', out.length - 2) + 1;

/// Whether [out] says that all [count] files were formatted already.
bool _allClean(String out, int count) {
  final RegExpMatch? line = _summaryPattern.firstMatch(
    out.substring(_lastLine(out)),
  );
  return line != null && line[1] == '$count' && line[2] == '0';
}

/// [out] as `dart format` prints it when it is given [known] more files that
/// are formatted already, or null when it does not end as expected.
String? _withKnownFiles(String out, int known) {
  final int at = _lastLine(out);
  final RegExpMatch? line = _summaryPattern.firstMatch(out.substring(at));
  if (line == null) return null;
  final int count = known + int.parse(line[1] ?? '0');
  return '${out.substring(0, at)}Formatted $count file${count == 1 ? '' : 's'} '
      '(${line[2] ?? 0} changed) in ${line[3]} seconds.${line[4] ?? ''}';
}

/// Wraps [IOFileSystem] so upward directory walks for `analysis_options.yaml`
/// stop at `<project>/src` (or `<project>`) and never escape into the shared
/// Bazel execroot or host filesystem.
final class _BoundedFileSystem implements FileSystem {
  const _BoundedFileSystem(
    this._delegate, {
    required this.srcRoot,
    required this.projectRoot,
  });

  final IOFileSystem _delegate;
  final String srcRoot;
  final String projectRoot;

  Future<IOFileSystemPath> makePath(String path) => _delegate.makePath(path);

  @override
  Future<bool> fileExists(covariant IOFileSystemPath path) =>
      _delegate.fileExists(path);

  @override
  Future<FileSystemPath> join(covariant IOFileSystemPath from, String to) =>
      _delegate.join(from, to);

  @override
  Future<FileSystemPath?> parentDirectory(
    covariant IOFileSystemPath path,
  ) async {
    final String norm = p.normalize(p.absolute(path.path));
    if (norm == srcRoot || norm == projectRoot) {
      return null;
    }
    return _delegate.parentDirectory(path);
  }

  @override
  Future<String> readFile(covariant IOFileSystemPath path) =>
      _delegate.readFile(path);
}

String _unstage(String out, String project) {
  String fwd(String path) => path.replaceAll(r'\', '/');
  final String absolute = fwd(Directory(project).absolute.path);
  final String normalized = fwd(p.normalize(p.absolute(project)));
  return out
      .replaceAll('$normalized/src/', '')
      .replaceAll('$absolute/src/', '')
      .replaceAll('${fwd(project)}/src/', '');
}

bool _warned(String err) =>
    const LineSplitter().convert(err).any((l) => l.startsWith('Warning:'));

Iterable<List<String>> _chunks(List<String> files) sync* {
  var current = <String>[];
  var length = 0;
  for (final f in files) {
    if (current.isNotEmpty && length + f.length + 1 > _argvBudget) {
      yield current;
      current = <String>[];
      length = 0;
    }
    current.add(f);
    length += f.length + 1;
  }
  if (current.isNotEmpty) {
    yield current;
  }
}

String _join(String project, String relative) =>
    '${project.replaceAll(r'\', '/')}/$relative';
