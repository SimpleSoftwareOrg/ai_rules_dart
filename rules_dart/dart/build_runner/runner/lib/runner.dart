/// Runs `build_runner`'s own build engine as a Bazel action.
///
/// The builders, their `build.yaml` and their order come from the generated
/// entry point (written by `bin/gen_entry.dart` from the `build.yaml` of every
/// builder package in the user's lock, the way `build_runner` writes
/// `.dart_tool/build/entrypoint/build.dart`) and from `build_runner`'s own
/// planning code. Nothing here names a builder.
///
/// One request builds the declared outputs of one Dart package. Its arguments
/// (one per line in a parameter file):
///
///   --target <label>                identity of the Bazel target
///   --pubspec <path>                the package's pubspec.yaml; its directory
///                                   is the package root
///   --pkg <name>=<dir>=<version>    where a dependency's files live, and its
///                                   language version (may be empty)
///   --dep <name>=<name>             a package and one it depends on, as the
///                                   `deps` of their targets say; an empty
///                                   first name is the package being built
///   --bin-dir <path>                Bazel's output directory: each package
///                                   directory is also looked up below it
///   --package-graph <path>          the lock's package graph, as pub writes
///                                   `.dart_tool/package_graph.json`
///   --sdk-summary <path>            the SDK summary the analyzer uses
///   --in <path>                     a declared input (never pruned)
///   --dep-in <path>                 a dependency input eligible for
///                                   `--unused-inputs-out`
///   --outline-dir <name>=<dir>      an outline root directory for package <name>
///   --unused-inputs-out <path>      writes unused `--dep-in` paths for Bazel
///   --out <asset path>=<path>       a declared output of the package
///   --undeclared <asset path>       a file of the package that is not an
///                                   input; a builder glob that could see it
///                                   fails the action
///   --arg <flag>                    a `build_runner build` flag (`--release`,
///                                   `--define=...`, `--config=...`)
///
/// Inputs are read from disk on demand and `build_runner` writes stay in memory,
/// while declared outputs are collected from memory or from the staged root
/// package directory on disk when a builder writes directly there. When every
/// declared output is planned by an in-build phase and written via `BuildStep`,
/// outputs are selected with build filters and the worker keeps build state;
/// otherwise the build runs unfiltered without keeping worker state.
///
/// With `--persistent_worker` it serves Bazel's JSON worker protocol and keeps
/// `build_runner`'s build series per target, the state `build_runner watch`
/// keeps between builds. A request whose inputs differ from the previous
/// request for the same target by their digests is built incrementally from
/// that state, as `watch` builds after a file change. Anything else (a first
/// request, a changed `pubspec.yaml` or `build.yaml`, other arguments, a run
/// outside a worker) builds from nothing.
///
/// `--emit-sdk-summary <path>` (with `--embedder <label>` and the
/// `--embedder-yaml <path>` of Flutter's `sky_engine`) writes the SDK summary
/// instead, with the analyzer's own
/// `buildSdkSummary`, as `build_runner` does under `.dart_tool`.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:analyzer/dart/sdk/build_sdk_summary.dart';
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:build/build.dart';
// The internal entry points `build_runner`'s generated build script and
// `package:build_test` use: build_runner has no public in-process API.
// ignore_for_file: implementation_imports
import 'package:build_runner/src/bootstrap/build_process_state.dart';
import 'package:build_runner/src/build/build_result.dart';
import 'package:build_runner/src/build/build_series.dart';
import 'package:build_runner/src/build_plan/build_filter.dart';
import 'package:build_runner/src/build_plan/build_options.dart';
import 'package:build_runner/src/build_plan/build_package.dart';
import 'package:build_runner/src/build_plan/build_packages.dart';
import 'package:build_runner/src/build_plan/build_paths.dart';
import 'package:build_runner/src/build_plan/build_plan.dart';
import 'package:build_runner/src/build_plan/build_spec.dart';
import 'package:build_runner/src/build_plan/build_step_plan.dart';
import 'package:build_runner/src/build_plan/builder_factories.dart';
import 'package:build_runner/src/build_plan/testing_overrides.dart';
import 'package:build_runner/src/build_runner_command_line.dart';
import 'package:build_runner/src/commands/watch/asset_change.dart';
import 'package:build_runner/src/io/asset_finder.dart';
import 'package:build_runner/src/io/filesystem.dart';
import 'package:build_runner/src/io/reader_writer.dart';
import 'package:build_runner/src/logging/build_log.dart';
import 'package:build_runner/src/logging/build_log_logger.dart';
import 'package:built_collection/built_collection.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:glob/glob.dart';
import 'package:logging/logging.dart';
import 'package:package_config/package_config.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:watcher/watcher.dart' show ChangeType;
import 'package:yaml/yaml.dart';

import 'analysis.dart';
import 'compat.dart';
import 'declared_paths.dart';
import 'primary_const.dart';
import 'worker_protocol.dart' show WorkerSandbox, blake3Of, sentDigest;

/// Entry point called by the generated `entry.dart`.
///
/// [buildYamls] maps each builder package to the text of its `build.yaml`,
/// captured when the entry point was generated.
Future<void> runnerMain(
  List<String> args,
  BuilderFactories factories,
  Map<String, String> buildYamls,
) async {
  final runner = _Runner(factories, buildYamls);
  if (args.contains('--persistent_worker')) {
    await runner.serveJsonWorker();
    exit(0);
  }
  final response = await runner.handle(await _expandArgs(args), null);
  if (response.output.isNotEmpty) stderr.write(response.output);
  await runner.close();
  exit(response.exitCode);
}

class _Response {
  final int exitCode;
  final String output;
  _Response(this.exitCode, this.output);
}

/// One request's arguments, every path made absolute against the directory
/// the process started in (the execution root).
class _Request {
  final String execRoot;
  String? target;
  String? pubspec;
  String? binDir;
  String? packageGraph;
  String? sdkSummary;
  String? emitSdkSummary;
  String? embedder;
  final List<String> embedderYamls = [];
  final packageDirs = <_PackageDir>[];
  final outlineDirs = <_PackageDir>[];
  final languageVersions = <String, String>{};
  final inputs = <String>[];
  final keepInputs = <String>{};
  final depInputs = <String, String>{};
  String? unusedInputsOut;
  final outputs = <String, String>{};
  final undeclared = <String>[];

  /// Package name to the packages its targets' `deps` name; the package being
  /// built is the empty name.
  final targetDeps = <String, List<String>>{};
  final buildRunnerArgs = <String>[];
  bool timings = false;

  /// Everything that, when it changes, needs a build from nothing: all
  /// arguments but the inputs, outputs and undeclared files.
  final _signature = StringBuffer();

  String get signature => _signature.toString();

  _Request(this.execRoot);

  static _Request parse(List<String> args, String execRoot) {
    String abs(String path) => p.normalize(p.join(execRoot, path));
    final r = _Request(execRoot);
    for (var i = 0; i < args.length; i++) {
      final a = args[i];
      String next() {
        if (i + 1 >= args.length) throw ArgumentError('$a needs a value');
        return args[++i];
      }

      switch (a) {
        case '--in':
          final path = abs(next());
          r.inputs.add(path);
          r.keepInputs.add(path);
          continue;
        case '--dep-in':
          final raw = next();
          final path = abs(raw);
          r.inputs.add(path);
          r.depInputs[path] = raw;
          continue;
        case '--unused-inputs-out':
          r.unusedInputsOut = abs(next());
          continue;
        case '--out':
          final kv = next();
          final eq = kv.indexOf('=');
          r.outputs[kv.substring(0, eq)] = abs(kv.substring(eq + 1));
          continue;
        case '--undeclared':
          r.undeclared.add(next());
          continue;
        case '--timings':
          r.timings = true;
          continue;
      }
      final value = next();
      r._signature.writeln('$a $value');
      switch (a) {
        case '--target':
          r.target = value;
        case '--pubspec':
          r.pubspec = abs(value);
        case '--bin-dir':
          r.binDir = abs(value);
        case '--package-graph':
          r.packageGraph = abs(value);
        case '--sdk-summary':
          r.sdkSummary = abs(value);
        case '--emit-sdk-summary':
          r.emitSdkSummary = abs(value);
        case '--embedder':
          r.embedder = value;
        case '--embedder-yaml':
          r.embedderYamls.add(abs(value));
        case '--arg':
          r.buildRunnerArgs.add(value);
        case '--pkg':
          final parts = value.split('=');
          if (parts.length != 3) {
            throw ArgumentError('--pkg wants <name>=<dir>=<language version>');
          }
          r.packageDirs.add(_PackageDir(parts[0], abs(parts[1])));
          if (parts[2].isNotEmpty) r.languageVersions[parts[0]] = parts[2];
        case '--outline-dir':
          final eq = value.indexOf('=');
          if (eq <= 0 || eq == value.length - 1) {
            throw ArgumentError('--outline-dir wants <name>=<dir>');
          }
          r.outlineDirs.add(
            _PackageDir(value.substring(0, eq), abs(value.substring(eq + 1))),
          );
        case '--dep':
          final parts = value.split('=');
          if (parts.length != 2)
            throw ArgumentError('--dep wants <name>=<name>');
          r.targetDeps.putIfAbsent(parts[0], () => []).add(parts[1]);
        default:
          throw ArgumentError('Unknown argument: $a');
      }
    }
    if (r.emitSdkSummary != null) return r;
    for (final (name, value) in [
      ('--target', r.target),
      ('--pubspec', r.pubspec),
      ('--package-graph', r.packageGraph),
    ]) {
      if (value == null) throw ArgumentError('$name is required');
    }
    return r;
  }
}

class _PackageDir {
  final String package;
  final String dir;
  _PackageDir(this.package, this.dir);
}

Future<List<String>> _expandArgs(List<String> args) async {
  // Bazel passes a params file as the only argument; elsewhere an argument
  // starting with `@` is a value (a label).
  if (args.length != 1 || !args.single.startsWith('@')) return args;
  return (await File(
    args.single.substring(1),
  ).readAsLines()).where((l) => l.isNotEmpty).toList();
}

/// Whether the analysis a target kept may miss that the file at [path], now of
/// the bytes [read] gives, was edited; see `own_analysis.dart`.
bool _missesEdit(String path, List<int> Function() read) =>
    !TargetAnalysis.isShared &&
    path.endsWith('.dart') &&
    mayDeclarePrimaryConst(utf8.decode(read(), allowMalformed: true));

/// The inputs one request reads, and whether each had the digest Bazel sent.
///
/// Bazel looks at a file before the worker reads it, and the file may be saved
/// in between. The request is answered with what was read, as a run without a
/// worker would answer it. But the next request finds a target's state by the
/// digests: a state built from another text would be taken for one of the text
/// Bazel saw. So a target keeps its state only if [asSent].
class _SentInputs {
  _SentInputs(this._digests, {required this.inSandbox});

  /// The digests by input path, or null without a worker, which keeps nothing.
  final Map<String, String>? _digests;

  /// Whether the worker runs in a sandbox: only there Bazel lets it go on with a
  /// request that it gave up, while another build writes the inputs anew.
  final bool inSandbox;

  /// The length and hashes of each input whose first read had its digest.
  final _seen = <String, (int, int, int)>{};

  /// Whether every input had its digest. A missing digest, or one of another
  /// function than SHA-256 and BLAKE3, tells nothing: then it is false.
  bool asSent = true;

  Uint8List read(String path) {
    final Uint8List bytes;
    try {
      bytes = File(path).readAsBytesSync();
    } on FileSystemException {
      asSent = false;
      rethrow;
    }
    if (_digests != null && asSent) {
      final hashes = _digestBytes(bytes);
      final seen = _seen[path];
      asSent = seen == null
          // The JSON protocol has the bytes of the hexadecimal digest in base64.
          ? _isAsSent(base64.decode(_digests[path] ?? ''), bytes)
          : seen == hashes;
      _seen[path] = hashes;
    }
    return bytes;
  }

  String readText(String path) => utf8.decode(read(path));

  /// The bytes of [path], which an action wrote, and whether what is made of
  /// them may be kept under its digest: not once any input was read that is not
  /// [asSent]. Nobody edits such a file, so one with a digest is compared
  /// [inSandbox] only.
  ({Uint8List bytes, bool asSent}) readOutput(String path) {
    final bool compare = inSandbox || (_digests?[path] ?? '').isEmpty;
    final Uint8List bytes = compare ? read(path) : File(path).readAsBytesSync();
    return (bytes: bytes, asSent: asSent);
  }
}

/// What `isAsSent` of the other workers says, with the SHA-256 of `crypto`. The
/// runner is a JIT kernel by default, and the JIT gives up optimizing the one
/// written out for compiled workers: it takes four times the instructions there.
bool _isAsSent(Uint8List sent, Uint8List bytes) {
  final digest = sentDigest(sent);
  if (digest == null) return false;
  bool matches({required bool blake3}) {
    final own = blake3 ? blake3Of(bytes) : sha256.convert(bytes).bytes;
    for (var i = 0; i < digest.length; i++) {
      if (own[i] != digest[i]) return false;
    }
    return true;
  }

  if (matches(blake3: _sentIsBlake3)) return true;
  if (!matches(blake3: !_sentIsBlake3)) return false;
  _sentIsBlake3 = !_sentIsBlake3;
  return true;
}

/// Whether the digest that matched last was a BLAKE3 one.
bool _sentIsBlake3 = false;

/// The length of [bytes] and two hashes, to tell a changed file.
(int, int, int) _digestBytes(List<int> bytes) {
  var h1 = 0x811c9dc5;
  var h2 = 0x9e3779b9;
  for (var i = 0; i < bytes.length; i++) {
    final b = bytes[i];
    h1 = ((h1 ^ b) * 0x01000193) & 0x7fffffff;
    h2 = ((h2 * 33 + b) ^ (i & 0xff)) & 0x7fffffff;
  }
  return (bytes.length, h1, h2);
}

class _Runner {
  final BuilderFactories factories;
  final Map<String, String> buildYamls;

  /// Where relative paths in requests point: the directory Bazel started the
  /// process in. Each build temporarily switches `Directory.current` to the
  /// target's staged root package directory.
  final String _execRoot = Directory.current.path;
  late final Directory _scratch = _makeScratch();

  /// Any folder but Bazel's own is taken for a sandbox.
  late final bool _inSandbox =
      WorkerSandbox.at(Directory(_execRoot)).sentAfter != null;

  /// What the targets know of each other's packages.
  final _analysis = TargetAnalysis();

  /// Numbers the scratch directories of target states.
  var _stateCount = 0;

  /// Stable scratch directory per worker target so builders that cache
  /// `.dart_tool/package_config.json` across builds of the same target keep
  /// seeing a valid package directory when state is rebuilt.
  final _targetDirs = <String, String>{};

  /// Build series of recent targets, least recently used first.
  final _targets = LinkedHashMap<String, _TargetState>();

  /// How many targets keep their build series in one process. Each holds an
  /// analysis driver over its package's closure.
  static const _maxTargets = 8;

  _Runner(this.factories, this.buildYamls);

  Directory _makeScratch() {
    // The temporary directory of macOS is behind a link. A builder must find its
    // package under one path, by the package config and as current directory.
    final made = Directory.systemTemp.createTempSync('dart_build_runner');
    final dir = Platform.isMacOS
        ? Directory(made.resolveSymbolicLinksSync())
        : made;
    // What the parent `build_runner` process hands its child: the package
    // config. Only the SDK summary check reads it (for where `analyzer` and
    // `build_runner` are); every build gets its own package config.
    final config = File(p.join(dir.path, 'process_package_config.json'));
    config.writeAsStringSync(
      json.encode({
        'configVersion': 2,
        'packages': [
          for (final name in ['analyzer', 'build_runner'])
            {
              'name': name,
              'rootUri': Uri.directory(p.join(dir.path, 'process', name))
                  .toString(),
              'packageUri': 'lib/',
            },
        ],
      }),
    );
    buildProcessState.deserializeAndSet(
      json.encode({'packageConfigUri': p.toUri(config.path).toString()}),
    );
    return dir;
  }

  Future<void> close() async {
    for (final state in _targets.values) {
      await state.close();
    }
    _targets.clear();
    try {
      _deleteDirectorySync(_scratch.path);
    } on FileSystemException {
      // Best effort: the directory is under the system temp.
    }
  }

  Future<void> serveJsonWorker() async {
    final lines = stdin.transform(utf8.decoder).transform(const LineSplitter());
    await for (final line in lines) {
      if (line.trim().isEmpty) continue;
      final request = json.decode(line) as Map<String, Object?>;
      final args = (request['arguments'] as List? ?? const []).cast<String>();
      final id = request['requestId'] ?? 0;
      final digests = <String, String>{};
      for (final input in (request['inputs'] as List? ?? const [])) {
        final map = input as Map<String, Object?>;
        digests[p.normalize(p.join(_execRoot, map['path'] as String))] =
            (map['digest'] as String?) ?? '';
      }
      _Response response;
      try {
        // Bazel sends a worker the lines of the parameter file as arguments.
        response = await handle(args, digests);
      } catch (e, s) {
        response = _Response(1, '$e\n$s\n');
      }
      stdout.writeln(
        json.encode({
          'exitCode': response.exitCode,
          'output': response.output,
          'requestId': id,
        }),
      );
      await stdout.flush();
    }
    await close();
  }

  /// Runs one request. [digests] are the request's input digests in a
  /// worker, or `null` when there is no previous state to build on.
  Future<_Response> handle(
    List<String> args,
    Map<String, String>? digests,
  ) async {
    final log = StringBuffer();
    final sw = Stopwatch()..start();
    final request = _Request.parse(args, _execRoot);
    final ok = await IOOverrides.runZoned(
      () => request.emitSdkSummary != null
          ? _emitSdkSummary(request)
          : _build(request, digests, log),
      stdout: () => _BufferStdout(log),
      stderr: () => _BufferStdout(log),
    );
    if (request.timings) {
      log.writeln(
        'dart_build_runner: ${sw.elapsedMilliseconds} ms, analysis '
        '${TargetAnalysis.isShared ? 'shared between targets' : 'per target'}',
      );
    }
    return _Response(ok ? 0 : 1, log.toString());
  }

  Future<bool> _emitSdkSummary(_Request request) async {
    final embedder = request.embedder;
    if (embedder != null && request.embedderYamls.length != 1) {
      stderr.writeln(
        '`embedder` $embedder ships ${request.embedderYamls.length} '
        '`lib/_embedder.yaml` files in its closure; '
        'it needs exactly one (Flutter\'s `sky_engine`).',
      );
      return false;
    }
    final sdk = p.dirname(p.dirname(Platform.resolvedExecutable));
    final bytes = await buildSdkSummary(
      sdkPath: sdk,
      resourceProvider: PhysicalResourceProvider.INSTANCE,
      embedderYamlPath: embedder == null ? null : request.embedderYamls.single,
    );
    File(request.emitSdkSummary!).writeAsBytesSync(bytes);
    return true;
  }

  Future<bool> _build(
    _Request request,
    Map<String, String>? digests,
    StringBuffer log,
  ) async {
    final sent = _SentInputs(digests, inSandbox: _inSandbox);
    final model = _PackageModel.load(request, buildYamls, sent);
    final root = model.root;

    final records = <LogRecord>[];
    buildLog.configuration = buildLog.configuration.rebuild((b) {
      b.mode = BuildLogMode.build;
      b.verbose = false;
      b.verboseDurations = request.timings;
      b.onLog = records.add;
    });

    var state = _targets.remove(request.target);
    final previousDir = Directory.current;
    late final BuildResult result;
    late final bool allPlanned;
    String? pendingScratch;
    try {
      Set<AssetId>? updates;
      if (state != null && digests != null) {
        // Point Directory.current at this target's staged root package
        // directory while syncing, checking buildExtensions, and running.
        // Process-global Directory.current is safe only because a persistent
        // worker serves one request after another sequentially; multiplex
        // workers (`supports-multiplex-workers`) would race on it and break.
        Directory.current = state.rootPath;
        if (!state.allOutputsPlanned(root, request.outputs.keys, model)) {
          Directory.current = previousDir;
          await state.close(deleteScratch: true);
          _targetDirs.remove(request.target);
          state = null;
        } else {
          updates = await state.updatesFor(request, digests, model, sent);
          if (updates == null) {
            Directory.current = previousDir;
            await state.close();
            state = null;
          }
        }
      } else if (state != null) {
        await state.close(deleteScratch: true);
        _targetDirs.remove(request.target);
        state = null;
      }

      final isNew = state == null;
      if (state == null) {
        final scratch = digests != null && request.target != null
            ? _targetDirs.putIfAbsent(
                request.target!,
                () => p.join(_scratch.path, 'targets', '${_stateCount++}'),
              )
            : p.join(_scratch.path, 'targets', '${_stateCount++}');
        pendingScratch = scratch;
        state = await _TargetState.create(
          request: request,
          model: model,
          sent: sent,
          factories: factories,
          scratch: scratch,
          deleteScratchOnClose: digests == null,
          onLog: records.add,
          resolversFor: (packages) => _analysis.resolversFor(
            packages,
            sdkSummary: request.sdkSummary!,
            sdkSummaryDigest: digests?[request.sdkSummary],
            readSummary: sent.readOutput,
          ),
          // Set Directory.current to the staged root package directory before
          // `BuildSpec.load`, because builder factories may inspect files on
          // disk. Safe only for sequential single-request workers; multiplex
          // workers would break this.
          beforeLoad: (rootPath) => Directory.current = rootPath,
        );
        pendingScratch = null;
      }
      Directory.current = state.rootPath;
      // Also for a kept state: its first build may not have read the summary,
      // and a previous build may have deleted or replaced it.
      if (!TargetAnalysis.isShared) {
        await _seedSdkSummary(state, request, digests, sent);
      }
      allPlanned = isNew
          ? state.allOutputsPlannedInitial(root, request.outputs.keys)
          : state.allOutputsPlanned(root, request.outputs.keys, model);
      final filters = allPlanned
          ? {
              for (final asset in request.outputs.keys)
                BuildFilter(Glob(_escape(root)), Glob(_escape(asset))),
            }.build()
          : BuiltSet<BuildFilter>();
      result = await state.series.run(
        updates ?? {},
        recentlyBootstrapped: isNew,
        buildFilters: filters,
      );
    } catch (_) {
      Directory.current = previousDir;
      await state?.close(deleteScratch: true);
      if (state == null && pendingScratch != null) {
        try {
          _deleteDirectorySync(pendingScratch);
        } on FileSystemException {
          // Best effort: the directory is under the system temp.
        }
      }
      _targetDirs.remove(request.target);
      rethrow;
    }
    Directory.current = previousDir;

    for (final r in records) {
      if (r.level >= Level.WARNING || request.timings) {
        log.writeln('[${r.level}] ${r.loggerName}: ${r.message}');
        if (r.error != null) log.writeln(r.error);
        if (r.stackTrace != null) log.writeln(r.stackTrace);
      }
    }
    if (result.status != BuildStatus.success) {
      // Start the next build of this target from nothing.
      await state.close(deleteScratch: true);
      _targetDirs.remove(request.target);
      log.writeln(
        'build_runner failed${result.errors.isEmpty ? '' : ':\n${result.errors.join('\n')}'}',
      );
      return false;
    }

    final globErrors = state.undeclaredGlobMatches(result, request.undeclared);
    if (globErrors.isNotEmpty) {
      await state.close(deleteScratch: true);
      _targetDirs.remove(request.target);
      log.writeln(globErrors.join('\n'));
      return false;
    }

    final mutated = state.diskStage.mutatedInputs();
    if (mutated.isNotEmpty) {
      await state.close(deleteScratch: true);
      _targetDirs.remove(request.target);
      log.writeln(
        'A builder modified declared input(s) of package $root on disk: '
        '${mutated.map((m) => '`$m`').join(', ')}. Bazel actions cannot '
        'write back to inputs; omit builder-updated files from `srcs` and '
        'list them in `outs` instead.',
      );
      return false;
    }

    // Copy the declared outputs out of memory or from the staged package dir.
    final missing = <String>[];
    var readFromDisk = false;
    for (final entry in request.outputs.entries) {
      var bytes = state.fs.outputBytes(state.rootPath, root, entry.key);
      if (bytes == null && !state.diskStage.isStaged(entry.key)) {
        final diskPath = declaredPath(state.rootPath, entry.key);
        if (FileSystemEntity.typeSync(diskPath, followLinks: false) ==
            FileSystemEntityType.file) {
          bytes = File(diskPath).readAsBytesSync();
          readFromDisk = true;
        }
      }
      _deleteOutputIfExists(entry.value);
      if (bytes == null) {
        missing.add(entry.key);
        continue;
      }
      final out = File(entry.value);
      out.parent.createSync(recursive: true);
      out.writeAsBytesSync(bytes);
    }
    if (missing.isNotEmpty) {
      final one = missing.length == 1;
      log.writeln(
        'No builder wrote ${missing.map((m) => '`$m`').join(', ')} of package '
        '$root. '
        '${one ? 'It is' : 'They are'} in `outs` because a `part`, `import` or '
        '`export` of the package names ${one ? 'it' : 'them'} (Gazelle declares '
        'every generated file a source names), or because `outs` lists '
        '${one ? 'it' : 'them'} by hand. Either a builder should write '
        '${one ? 'it' : 'them'} (an annotation is missing, or the builder is '
        'disabled in `build.yaml`), or that directive should go; then re-run '
        'Gazelle, or edit `outs` if you wrote it by hand.',
      );
      final writtenOnDisk = state.diskStage.extraDiskFiles(
        exclude: request.outputs.keys.toSet(),
      );
      if (writtenOnDisk.isNotEmpty) {
        const limit = 20;
        final shown = writtenOnDisk.take(limit).join('\n  ');
        final more = writtenOnDisk.length > limit
            ? '\n  ... and ${writtenOnDisk.length - limit} more'
            : '';
        log.writeln(
          'Extra file(s) written directly to disk under ${state.rootPath} '
          '(not in `outs`):\n  $shown$more',
        );
      }
      // What the build did write, and where: a path spelled one way by the
      // builders and another here finds nothing.
      final written = state.fs.written.keys.toList()..sort();
      log.writeln(
        'The build wrote ${written.length} file(s) under ${state.rootPath}'
        '${written.isEmpty ? '' : ', among them:\n  ${written.take(8).join('\n  ')}'}',
      );
      // And what it was given: a source that no package directory contains
      // never becomes an asset, and no builder then has anything to read.
      log.writeln(
        'Declared inputs: ${request.inputs.length}, of which '
        '${model.assets.length} belong to a package directory.\n'
        'Package directories: ${model.dirs}\n'
        'First inputs: ${request.inputs.take(5).join(', ')}\n'
        'Execution root: ${request.execRoot}, output directory: '
        '${request.binDir}\n'
        'Declared (a sample): ${state.fs.declared.join(', ')}\n'
        'Asked for and not found (the first): ${state.fs.misses.join(', ')}\n'
        'Builder phases: ${state.plan.buildStepPlan.buildPhases.inBuildPhases.length}'
        ', of the root package: '
        '${state.plan.buildStepPlan.buildPhases.inBuildPhases.where((phase) => phase.package == root).length}',
      );
      await state.close(deleteScratch: true);
      _targetDirs.remove(request.target);
      return false;
    }

    state.recordTouched(model);
    if (request.unusedInputsOut != null) {
      _writeUnusedInputs(request, model, result, state);
    }

    // Never keep worker state when a target ran unfiltered or read outputs from
    // disk, so leftover files on disk cannot leak into subsequent builds and
    // skipped incremental steps cannot omit disk-written files. Nor when the
    // analyzer would miss that the next build generates a file differently.
    if (digests == null ||
        !allPlanned ||
        readFromDisk ||
        state.fs.written.entries.any(
          (e) => _missesEdit(e.key, () => e.value),
        )) {
      await state.close(deleteScratch: true);
      _targetDirs.remove(request.target);
    } else if (!sent.asSent) {
      // The state is of another text than its digests name. Its directory
      // stays, as when a state is built anew (see [_targetDirs]).
      await state.close();
    } else {
      if (request.timings) log.writeln('dart_build_runner: state kept');
      state.digests = digests;
      _targets[request.target!] = state;
      while (_targets.length > _maxTargets) {
        final oldest = _targets.keys.first;
        await _targets.remove(oldest)!.close();
      }
    }
    return true;
  }

  /// Puts the request's SDK summary where `build_runner`'s
  /// `defaultSdkSummaryGenerator` looks for it in [state]'s package directory,
  /// with the dependency file that generator writes beside it, so it is taken
  /// as fresh and not rebuilt.
  Future<void> _seedSdkSummary(
    _TargetState state,
    _Request request,
    Map<String, String>? digests,
    _SentInputs sent,
  ) async {
    final summary = request.sdkSummary!;
    final seed = '$summary ${digests?[summary]}';
    final dir = Directory(
      p.join(state.rootPath, '.dart_tool', 'build_resolvers'),
    );
    final target = p.join(dir.path, 'sdk.sum');
    if (seed == state.diskStage.seededSummary &&
        File(target).existsSync() &&
        File('$target.deps').existsSync()) {
      return;
    }
    dir.createSync(recursive: true);
    // A worker that serves a second summary (another configuration's)
    // replaces the first. The bytes are written rather than copied: a copy
    // keeps the Bazel output's read-only mode, which Windows then refuses
    // to delete or overwrite.
    _writeWritableBytesSync(target, sent.readOutput(summary).bytes);
    final config = await loadPackageConfigUri(
      Uri.parse(buildProcessState.packageConfigUri),
    );
    String packagePath(String name) =>
        p.dirname(p.fromUri(config.resolve(Uri.parse('package:$name/'))!));
    File('$target.deps').writeAsStringSync(
      jsonEncode({
        'sdk': Platform.version,
        'analyzer': packagePath('analyzer'),
        'build_runner': packagePath('build_runner'),
      }),
    );
    state.diskStage.seededSummary = seed;
  }
}

/// The packages of one request: where their files are, their language
/// versions and dependencies, and which declared input is which asset.
class _PackageModel {
  final String root;
  final String rootDir;

  /// Package name to its directories (source tree and output tree).
  final Map<String, List<String>> dirs;
  final Map<String, LanguageVersion?> languageVersions;
  final Map<String, List<String>> dependencies;

  /// Declared input path to its asset.
  final Map<String, AssetId> assets;

  /// Package name to the `build.yaml` text its build uses, if any.
  final Map<String, String> buildYamls;

  /// The root package's other `build.<config>.yaml` files, by asset path.
  final Map<String, String> rootConfigYamls;

  _PackageModel._(
    this.root,
    this.rootDir,
    this.dirs,
    this.languageVersions,
    this.dependencies,
    this.assets,
    this.buildYamls,
    this.rootConfigYamls,
  );

  static _PackageModel load(
    _Request request,
    Map<String, String> builderYamls,
    _SentInputs sent,
  ) {
    final pubspec =
        loadYaml(sent.readText(request.pubspec!)) as Map<Object?, Object?>;
    final root = pubspec['name'] as String;
    final rootDir = p.dirname(request.pubspec!);

    final dirs = <String, List<String>>{};
    void addDir(String name, String dir) {
      final list = dirs.putIfAbsent(name, () => []);
      if (!list.contains(dir)) list.add(dir);
      // Generated files of a package live below Bazel's output directory.
      final bin = request.binDir;
      if (bin != null && dir != bin && !p.isWithin(bin, dir)) {
        final rel = p.relative(dir, from: request.execRoot);
        final inBin = p.normalize(p.join(bin, rel));
        if (!list.contains(inBin)) list.add(inBin);
      }
    }

    addDir(root, rootDir);
    for (final d in request.packageDirs) {
      if (d.package == root) continue;
      addDir(d.package, d.dir);
    }
    for (final d in request.outlineDirs) {
      if (d.package == root) continue;
      final list = dirs.putIfAbsent(d.package, () => []);
      if (!list.contains(d.dir)) list.add(d.dir);
    }

    // Each input belongs to the package with the longest matching directory.
    final roots = [
      for (final e in dirs.entries)
        for (final d in e.value) MapEntry(e.key, d),
    ]..sort((a, b) => b.value.length.compareTo(a.value.length));
    final assets = <String, AssetId>{};
    for (final input in request.inputs) {
      MapEntry<String, String>? owner;
      for (final r in roots) {
        if (p.isWithin(r.value, input)) {
          owner = r;
          break;
        }
      }
      if (owner == null) continue;
      assets[input] = AssetId(owner.key, posixAssetPath(owner.value, input));
    }

    String? inputText(String package, String path) {
      for (final e in assets.entries) {
        if (e.value.package == package && e.value.path == path) {
          return sent.readText(e.key);
        }
      }
      return null;
    }

    final graph = json.decode(
      sent.readText(request.packageGraph!),
    ) as Map<String, Object?>;
    final dependencies = <String, List<String>>{};
    for (final entry in (graph['packages'] as List? ?? const []).cast<Map>()) {
      dependencies[entry['name'] as String] = [
        ...(entry['dependencies'] as List? ?? const []).cast<String>(),
      ];
    }

    // Packages outside the lock (the user's own, Flutter's) state their
    // dependencies in their pubspec when it is an input, else in the `deps` of
    // their targets; the root's dev dependencies count, as in pub's graph.
    List<String> pubspecDeps(Map<Object?, Object?> spec, {required bool dev}) =>
        [
          ...((spec['dependencies'] as Map?)?.keys.cast<String>() ?? const []),
          if (dev)
            ...((spec['dev_dependencies'] as Map?)?.keys.cast<String>() ??
                const []),
        ];
    dependencies[root] = pubspecDeps(pubspec, dev: true);
    final languageVersions = <String, LanguageVersion?>{
      root: _languageVersionOf(pubspec),
    };
    for (final name in dirs.keys) {
      if (name == root) continue;
      final declared = request.languageVersions[name];
      languageVersions[name] = declared == null
          ? null
          : LanguageVersion.parse(declared);
      if (!dependencies.containsKey(name)) {
        final text = inputText(name, 'pubspec.yaml');
        dependencies[name] = text == null
            ? [...?request.targetDeps[name]]
            : pubspecDeps(loadYaml(text) as Map, dev: false);
      }
    }
    _reachAll(request, root, dependencies, dirs.keys, builderYamls.keys);

    // A package's own build.yaml when it is an input (the root's, or a
    // dependency of the user's given in `data`), else the one captured from
    // a builder package in the entry point.
    final buildYamls = <String, String>{};
    for (final name in {
      ...dirs.keys,
      ...dependencies.keys,
      ...builderYamls.keys,
    }) {
      final yaml = inputText(name, 'build.yaml') ?? builderYamls[name];
      if (yaml != null) buildYamls[name] = yaml;
    }
    final rootConfigYamls = <String, String>{
      for (final e in assets.entries)
        if (e.value.package == root &&
            RegExp(r'^build\.[^/]+\.yaml$').hasMatch(e.value.path))
          e.value.path: sent.readText(e.key),
    };

    return _PackageModel._(
      root,
      rootDir,
      dirs,
      languageVersions,
      dependencies,
      assets,
      buildYamls,
      rootConfigYamls,
    );
  }
}

/// Makes every package of [packages] one that [root] leads to in [dependencies].
///
/// `build_runner` leaves the others out, and what they declare is then missing
/// from the generated files without a message. A dependency that only a
/// target's `deps` name (a pubspec forgot it) is added to the package that has
/// it there, and a package nothing says anything about to [root].
///
/// Which packages [root] itself depends on also decides which builders run on
/// it (`auto_apply: dependents`), and for that its pubspec counts, as in a stock
/// build. So a package of [builderPackages] is added to another one instead.
void _reachAll(
  _Request request,
  String root,
  Map<String, List<String>> dependencies,
  Iterable<String> packages,
  Iterable<String> builderPackages,
) {
  final reached = <String>{};
  void reach(String from) {
    final queue = [from];
    while (queue.isNotEmpty) {
      final name = queue.removeLast();
      if (reached.add(name)) queue.addAll(dependencies[name] ?? const []);
    }
  }

  void add(String dep, {required String to}) {
    if (reached.contains(dep)) return;
    final package = to == root && builderPackages.contains(dep)
        ? reached.firstWhere(
            (name) => name != root && dependencies.containsKey(name),
            orElse: () => root,
          )
        : to;
    dependencies.putIfAbsent(package, () => []).add(dep);
    reach(dep);
  }

  reach(root);
  final seen = <String>{};
  final pending = Queue.of([root]);
  while (pending.isNotEmpty) {
    final name = pending.removeFirst();
    if (!seen.add(name)) continue;
    for (final dep in [
      if (name == root) ...?request.targetDeps[''],
      // Of the root: what another target of the same package depends on.
      ...?request.targetDeps[name],
    ]) {
      add(dep, to: name);
      pending.add(dep);
    }
  }
  for (final name in packages.toList()..sort()) {
    add(name, to: root);
  }
}

/// The language version pub gives a package: the lower bound of its SDK
/// constraint.
LanguageVersion? _languageVersionOf(Map<Object?, Object?> pubspec) {
  final env = pubspec['environment'];
  final sdk = env is Map ? env['sdk'] : null;
  if (sdk is! String) return null;
  final constraint = VersionConstraint.parse(sdk);
  if (constraint is VersionRange && constraint.min != null) {
    return LanguageVersion(constraint.min!.major, constraint.min!.minor);
  }
  return null;
}

/// One target's build series and what it was built from.
class _TargetState {
  final String signature;
  final String scratchDir;
  final bool deleteScratchOnClose;
  final String rootName;
  final String rootPath;
  final BuilderFactories factories;
  final _RootDiskStage diskStage;
  final _DeclaredFilesystem fs;
  final BuildSeries series;
  final BuildPlan plan;
  BuildStepPlan stepPlan;

  /// Package name to the assets of its declared inputs, for the asset finder.
  final Map<String, Set<AssetId>> assetsByPackage;

  /// Input path to its digest, from the request that built this state.
  Map<String, String> digests = const {};

  /// Input path to its asset, from the request that built this state.
  Map<String, AssetId> assets;

  final Map<String, String> packagePaths;

  /// Assets and raw disk paths read or matched during this target's kept state.
  final touchedAssets = <AssetId>{};
  final touchedRawPaths = <String>{};

  _TargetState._(
    this.signature,
    this.scratchDir,
    this.deleteScratchOnClose,
    this.rootName,
    this.rootPath,
    this.factories,
    this.diskStage,
    this.fs,
    this.series,
    this.plan,
    this.stepPlan,
    this.assetsByPackage,
    this.assets,
    this.packagePaths,
  );

  Future<void> close({bool deleteScratch = false}) async {
    await series.close();
    if (!deleteScratch && !deleteScratchOnClose) return;
    try {
      _deleteDirectorySync(scratchDir);
    } on FileSystemException {
      // Best effort: the directory is under the system temp.
    }
  }

  static Future<_TargetState> create({
    required _Request request,
    required _PackageModel model,
    required _SentInputs sent,
    required BuilderFactories factories,
    required String scratch,
    required bool deleteScratchOnClose,
    required void Function(LogRecord) onLog,
    required Resolvers Function(PackageConfig) resolversFor,
    required void Function(String rootPath) beforeLoad,
  }) async {
    final root = model.root;
    final fs = _DeclaredFilesystem(sent);
    final packages = <String, BuildPackage>{};
    final packagePaths = <String, String>{};
    final configPackages = <Package>[];
    // Every package of the lock is in the build, as in a stock build, whether
    // or not this target reads its files: a builder applies to the root
    // because the root depends on the builder's package.
    final names = {...model.dirs.keys, ...model.dependencies.keys}.toList()
      ..sort();
    final packagesDir = Directory(p.join(scratch, 'packages'));
    if (packagesDir.existsSync()) {
      for (final entity in packagesDir.listSync(followLinks: false)) {
        final name = p.basename(entity.path);
        if (name != root) {
          entity.deleteSync(recursive: true);
        }
      }
    }
    for (final name in names) {
      final dir = p.canonicalize(p.join(scratch, 'packages', name));
      Directory(dir).createSync(recursive: true);
      packagePaths[name] = dir;
      // `build_config` reads build.yaml files from disk.
      final yaml = model.buildYamls[name];
      if (yaml != null) {
        final file = p.join(dir, 'build.yaml');
        File(file).writeAsStringSync(yaml);
        fs.addDisk(file, file);
      }
      if (name == root) {
        for (final e in model.rootConfigYamls.entries) {
          final file = p.join(dir, e.key);
          File(file).writeAsStringSync(e.value);
          fs.addDisk(file, file);
        }
      }
      packages[name] = BuildPackage(
        name: name,
        path: dir,
        languageVersion: model.languageVersions[name],
        isOutput: name == root,
        // A lock package can depend on an SDK package no file of which is in
        // this build (Flutter's); it is left out, as nothing here reads it.
        dependencies: [
          for (final d in model.dependencies[name] ?? const <String>[])
            if (model.dirs.containsKey(d) || model.dependencies.containsKey(d))
              d,
        ],
      );
      configPackages.add(
        Package(
          name,
          Uri.directory(dir),
          packageUriRoot: Uri.parse('lib/'),
          languageVersion: model.languageVersions[name],
        ),
      );
    }

    final rootPath = packagePaths[root]!;
    final diskStage = _RootDiskStage(rootPath, root);
    // Stage the root package's declared files and `.dart_tool/package_config.json`
    // before `BuildSpec.load` runs builder factories, which may read them via
    // `dart:io`.
    diskStage.sync(request, model, sent, null, null);
    beforeLoad(rootPath);

    final assetsByPackage = <String, Set<AssetId>>{};
    _fillInputs(fs, assetsByPackage, packagePaths, model);
    final buildPackages = BuildPackages.compute(
      currentPackage: root,
      singlePackageToBuild: root,
      outputRoot: root,
      packages: packages.build(),
    );
    final readerWriter = ReaderWriter.using(
      assetFinder: FunctionAssetFinder((glob, {required package}) {
        final ids = assetsByPackage[package] ?? const <AssetId>{};
        return Stream.fromIterable(ids.where((id) => glob.matches(id.path)));
      }),
      assetPathProvider: buildPackages,
      filesystem: fs,
    );

    final commandLine = await BuildRunnerCommandLine.parse([
      'build',
      ...request.buildRunnerArgs,
    ]);
    if (commandLine == null) {
      throw ArgumentError(
        'Not `build_runner build` flags: ${request.buildRunnerArgs}',
      );
    }
    if (commandLine.rest.isNotEmpty ||
        (commandLine.outputs?.isNotEmpty ?? false) ||
        (commandLine.buildFilter?.isNotEmpty ?? false)) {
      throw ArgumentError(
        '`build_runner_args` may not name directories, outputs or build '
        'filters: the target\'s `outs` are what is built. Got '
        '${request.buildRunnerArgs}',
      );
    }
    final options = BuildOptions.parse(
      commandLine,
      buildPaths: BuildPaths(packagePath: rootPath, buildWorkspace: false),
      currentPackage: root,
      restIsBuildDirs: true,
    );

    final spec = await BuildSpec.load(
      builderFactories: factories,
      buildOptions: options,
      testingOverrides: TestingOverrides(
        buildPackages: buildPackages,
        readerWriter: readerWriter,
        checkBuilderFreshness: false,
        onLog: onLog,
        // Each target gets its own analysis driver: its package config is
        // the target's closure, and its driver keeps that closure analyzed
        // between this target's builds.
        resolvers: resolversFor(PackageConfig(configPackages)),
      ),
    );
    final plan = await BuildPlan.load(spec);
    final state = _TargetState._(
      request.signature,
      scratch,
      deleteScratchOnClose,
      root,
      rootPath,
      factories,
      diskStage,
      fs,
      BuildSeries(plan),
      plan,
      plan.buildStepPlan,
      assetsByPackage,
      model.assets,
      packagePaths,
    );
    return state;
  }

  bool allOutputsPlannedInitial(String root, Iterable<String> outputs) =>
      outputs.every((asset) => stepPlan.isDeclaredOutput(AssetId(root, asset)));

  bool allOutputsPlanned(
    String root,
    Iterable<String> outputs,
    _PackageModel model,
  ) {
    if (!_sameAssetIds(assets.values, model.assets.values)) {
      stepPlan = BuildStepPlan.compute(
        buildPhases: plan.buildStepPlan.buildPhases,
        placeholderIds: plan.buildSpec.buildPackages.placeholderIds,
        sources: model.assets.values,
      );
    }
    return allOutputsPlannedInitial(root, outputs);
  }

  static bool _sameAssetIds(Iterable<AssetId> a, Iterable<AssetId> b) {
    final first = a.toSet();
    final second = b.toSet();
    return first.length == second.length && first.containsAll(second);
  }

  void recordTouched(_PackageModel model) {
    for (final diskPath in fs.touchedDiskPaths) {
      touchedRawPaths.add(diskPath);
      final asset = model.assets[diskPath];
      if (asset != null) touchedAssets.add(asset);
    }
    fs.touchedDiskPaths.clear();
  }

  /// Points [fs] and the asset finder's [assetsByPackage] at the declared
  /// inputs of [model].
  static void _fillInputs(
    _DeclaredFilesystem fs,
    Map<String, Set<AssetId>> assetsByPackage,
    Map<String, String> packagePaths,
    _PackageModel model,
  ) {
    fs.clearDisk();
    assetsByPackage.clear();
    for (final e in model.assets.entries) {
      final path = packagePaths[e.value.package];
      if (path == null) continue;
      fs.addDisk(declaredPath(path, e.value.path), e.key);
      assetsByPackage.putIfAbsent(e.value.package, () => {}).add(e.value);
    }
  }

  /// Points the filesystem at this request's inputs.
  void updateInputs(_PackageModel model) {
    _fillInputs(fs, assetsByPackage, packagePaths, model);
    assets = model.assets;
  }

  /// Points this state at the inputs of [request], syncs the staged disk copy
  /// of the root package, and returns the assets the next build has to look at
  /// again, or `null` when it cannot build on the previous one.
  ///
  /// `build_runner` leaves out the changes that cannot count in its own `watch`.
  /// An edit it leaves out is in a file whose content nothing read through
  /// `BuildStep`, or whose content is what the build wrote there. For the root
  /// package, a builder may also have read that file via `dart:io` (such as
  /// `.env`), so any unaccepted root change drops the state. An added or
  /// removed file may also change a builder's `buildExtensions` when its
  /// factory inspects files on disk, which likewise drops the state.
  Future<Set<AssetId>?> updatesFor(
    _Request request,
    Map<String, String> newDigests,
    _PackageModel model,
    _SentInputs sent,
  ) async {
    final changes = _changesTo(request, newDigests, model, sent);
    if (changes == null) return null;

    fs.sent = sent;
    diskStage.sync(request, model, sent, digests, newDigests);

    if (changes.any((c) => c.type != ChangeType.MODIFY) &&
        _buildExtensionsChanged()) {
      return null;
    }

    updateInputs(model);
    final accepted = await filterAcceptedChanges(
      series,
      changes,
      root: model.root,
    );
    if (accepted == null) return null;
    final lost = changes.any(
      (c) =>
          !accepted.contains(c.id) &&
          (c.type != ChangeType.MODIFY || c.id.package == model.root),
    );
    return lost ? null : accepted;
  }

  bool _buildExtensionsChanged() {
    final phases = plan.buildStepPlan.buildPhases.inBuildPhases;
    final counts = <(String, String), int>{};
    for (final phase in phases) {
      counts[(phase.key, phase.package)] =
          (counts[(phase.key, phase.package)] ?? 0) + 1;
    }
    final seen = <(String, String), int>{};
    for (final phase in phases) {
      final key = (phase.key, phase.package);
      final idx = seen[key] ?? 0;
      seen[key] = idx + 1;
      final list = factories.builderFactories[phase.key];
      if (list == null || list.isEmpty) return true;
      final groupSize = counts[key]! ~/ list.length;
      final factoryIndex = groupSize <= 1 ? idx : idx ~/ groupSize;
      if (factoryIndex >= list.length) return true;
      final factory = list[factoryIndex];
      final rebuilt = BuildLogLogger.scopeLogSync(
        () => factory(phase.options),
        buildLog.loggerForOther(phase.key),
      );
      if (rebuilt == null ||
          !_buildExtensionsEqual(
            rebuilt.buildExtensions,
            phase.builder.buildExtensions,
          )) {
        return true;
      }
    }
    return false;
  }

  static bool _buildExtensionsEqual(
    Map<String, List<String>> a,
    Map<String, List<String>> b,
  ) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      final other = b[e.key];
      if (other == null || other.length != e.value.length) return false;
      for (var i = 0; i < e.value.length; i++) {
        if (e.value[i] != other[i]) return false;
      }
    }
    return true;
  }

  /// The asset changes from the previous request to [request], or `null`
  /// when the previous state cannot be built on.
  List<AssetChange>? _changesTo(
    _Request request,
    Map<String, String> newDigests,
    _PackageModel model,
    _SentInputs sent,
  ) {
    if (request.signature != signature || model.root != rootName) return null;
    final changes = <AssetChange>[];
    final paths = {...digests.keys, ...newDigests.keys};
    for (final path in paths) {
      final before = digests[path];
      final after = newDigests[path];
      if (before == after) continue;
      final id = model.assets[path] ?? assets[path];
      if (id == null) {
        // Not a package file: the package graph, the SDK summary or the
        // runner itself.
        return null;
      }
      if (id.path == 'pubspec.yaml' ||
          RegExp(r'^build(\.[^/]+)?\.yaml$').hasMatch(id.path)) {
        return null;
      }
      if (after != null && _missesEdit(path, () => sent.read(path))) {
        return null;
      }
      changes.add(
        AssetChange(
          id,
          before == null
              ? ChangeType.ADD
              : after == null
              ? ChangeType.REMOVE
              : ChangeType.MODIFY,
        ),
      );
    }
    return changes;
  }

  /// Builder globs of this build that could match a file of the root package
  /// that is not an input, or a file a builder would generate from one.
  List<String> undeclaredGlobMatches(
    BuildResult result,
    List<String> undeclared,
  ) {
    if (undeclared.isEmpty) return const [];
    final root = plan.buildSpec.buildPackages.outputRoot;
    final shadow = <AssetId, AssetId>{
      for (final path in undeclared) AssetId(root, path): AssetId(root, path),
    };
    for (final phase in plan.buildStepPlan.buildPhases.inBuildPhases) {
      if (phase.package != root) continue;
      for (final entry in shadow.entries.toList()) {
        final id = entry.key;
        if (!phase.targetSources.matches(id) ||
            !phase.generateFor.matches(id)) {
          continue;
        }
        for (final out in expectedOutputs(phase.builder, id)) {
          shadow.putIfAbsent(out, () => entry.value);
        }
      }
    }
    final errors = <String>[];
    final globs = evaluatedGlobs(result);
    for (final globId in globs) {
      if (globId.package != root) continue;
      final glob = Glob(globId.glob);
      for (final entry in shadow.entries) {
        if (!glob.matches(entry.key.path)) continue;
        final from = entry.value == entry.key
            ? '`${entry.key.path}`'
            : '`${entry.key.path}` (generated from `${entry.value.path}`)';
        errors.add(
          'A builder searched package $root for `${globId.glob}`, which '
          'matches $from, and `${entry.value.path}` is not an input of '
          'this target. Add it to `srcs`.',
        );
      }
    }
    return errors;
  }
}

String _escape(String s) =>
    s.replaceAllMapped(RegExp(r'[*?\[\]{}\\,]'), (m) => '\\${m[0]}');

class _StagedInput {
  final String inputPath;
  final int length;
  final int hash1;
  final int hash2;
  _StagedInput(this.inputPath, this.length, this.hash1, this.hash2);
}

/// Manages the writable scratch copy of the root package's declared files and
/// `.dart_tool/package_config.json` on disk.
class _RootDiskStage {
  final String rootDir;
  final String rootName;
  final Map<String, _StagedInput> _staged = {};
  String? _packageConfigContent;
  String? seededSummary;

  _RootDiskStage(this.rootDir, this.rootName);

  void sync(
    _Request request,
    _PackageModel model,
    _SentInputs sent,
    Map<String, String>? prevDigests,
    Map<String, String>? newDigests,
  ) {
    Directory(rootDir).createSync(recursive: true);

    final expectedInputs = <String, String>{
      for (final e in model.assets.entries)
        if (e.value.package == model.root) e.value.path: e.key,
    };
    expectedInputs.putIfAbsent('pubspec.yaml', () => request.pubspec!);

    for (final assetPath in _staged.keys.toList()) {
      if (!expectedInputs.containsKey(assetPath)) {
        _deleteEntityAndPruneParents(declaredPath(rootDir, assetPath), rootDir);
        _staged.remove(assetPath);
      }
    }

    for (final e in expectedInputs.entries) {
      final assetPath = e.key;
      final inputPath = e.value;
      final diskPath = declaredPath(rootDir, assetPath);
      final prev = _staged[assetPath];
      final bazelUnchanged =
          prev != null &&
          prev.inputPath == inputPath &&
          prevDigests != null &&
          newDigests != null &&
          prevDigests[inputPath] != null &&
          prevDigests[inputPath] == newDigests[inputPath];
      if (bazelUnchanged &&
          FileSystemEntity.typeSync(diskPath, followLinks: false) ==
              FileSystemEntityType.file) {
        final onDisk = File(diskPath).readAsBytesSync();
        final (len, h1, h2) = _digestBytes(onDisk);
        if (len == prev.length && h1 == prev.hash1 && h2 == prev.hash2) {
          continue;
        }
      }
      // Write raw bytes rather than copying or linking: Bazel inputs are
      // read-only, a copy keeps the read-only mode, and a symlink would allow
      // mutating builders to modify the source tree.
      final bytes = sent.read(inputPath);
      _writeWritableBytesSync(diskPath, bytes);
      final (len, h1, h2) = _digestBytes(bytes);
      _staged[assetPath] = _StagedInput(inputPath, len, h1, h2);
    }

    final configText = packageConfigJson([
      (
        name: rootName,
        dir: rootDir,
        languageVersion: _formatLanguageVersion(
          model.languageVersions[rootName],
        ),
      ),
      for (final name
          in (model.dirs.keys.where((n) => n != rootName).toList()..sort()))
        (
          name: name,
          dir: _realPackageDir(model.dirs[name]!),
          languageVersion: _formatLanguageVersion(model.languageVersions[name]),
        ),
    ]);
    final configPath = declaredPath(rootDir, '.dart_tool/package_config.json');
    final configExists =
        FileSystemEntity.typeSync(configPath, followLinks: false) ==
        FileSystemEntityType.file;
    if (!configExists ||
        _packageConfigContent != configText ||
        File(configPath).readAsStringSync() != configText) {
      _writeWritableBytesSync(
        configPath,
        Uint8List.fromList(utf8.encode(configText)),
      );
      _packageConfigContent = configText;
    }

    _removeExtraneousDiskEntries();
  }

  void _removeExtraneousDiskEntries() {
    final allowedFiles = _allowedFiles();
    final allowedDirs = <String>{};
    for (final file in allowedFiles) {
      var dir = p.posix.dirname(file);
      while (dir != '.' && dir.isNotEmpty) {
        if (!allowedDirs.add(dir)) break;
        dir = p.posix.dirname(dir);
      }
    }

    void cleanDir(Directory dir) {
      for (final entity in dir.listSync(followLinks: false)) {
        final rel = posixAssetPath(rootDir, entity.path);
        if (entity is Directory) {
          if (!allowedDirs.contains(rel)) {
            _deleteDirectorySync(entity.path, renameFallback: false);
          } else {
            cleanDir(entity);
          }
        } else if (!allowedFiles.contains(rel)) {
          _deleteFileOrLinkSync(entity.path);
        }
      }
    }

    cleanDir(Directory(rootDir));
  }

  Set<String> _allowedFiles() => {
    ..._staged.keys,
    '.dart_tool/package_config.json',
    '.dart_tool/build_resolvers/sdk.sum',
    '.dart_tool/build_resolvers/sdk.sum.deps',
  };

  bool isStaged(String assetPath) => _staged.containsKey(assetPath);

  List<String> mutatedInputs() {
    final mutated = <String>[];
    for (final e in _staged.entries) {
      final diskPath = declaredPath(rootDir, e.key);
      if (FileSystemEntity.typeSync(diskPath, followLinks: false) !=
          FileSystemEntityType.file) {
        mutated.add(e.key);
        continue;
      }
      final (len, h1, h2) = _digestBytes(File(diskPath).readAsBytesSync());
      if (len != e.value.length || h1 != e.value.hash1 || h2 != e.value.hash2) {
        mutated.add(e.key);
      }
    }
    mutated.sort();
    return mutated;
  }

  List<String> extraDiskFiles({Set<String> exclude = const {}}) {
    final allowed = _allowedFiles();
    final extra = <String>[];
    void scan(Directory dir) {
      if (!dir.existsSync()) return;
      for (final entity in dir.listSync(followLinks: false)) {
        final rel = posixAssetPath(rootDir, entity.path);
        if (entity is Directory) {
          scan(entity);
        } else if (!allowed.contains(rel) && !exclude.contains(rel)) {
          extra.add(rel);
        }
      }
    }

    scan(Directory(rootDir));
    extra.sort();
    return extra;
  }

  static String? _formatLanguageVersion(LanguageVersion? v) =>
      v == null ? null : '${v.major}.${v.minor}';

  static String _realPackageDir(List<String> candidates) {
    for (final dir in candidates) {
      if (Directory(dir).existsSync()) return dir;
    }
    return candidates.first;
  }
}

int _renameCounter = 0;

String _chmodBinary() {
  for (final candidate in const ['/bin/chmod', '/usr/bin/chmod']) {
    if (File(candidate).existsSync()) return candidate;
  }
  return 'chmod';
}

void _clearReadOnly(String path, {required bool isDirectory}) {
  if (Platform.isWindows) {
    Process.runSync(
      'attrib',
      ['-R', path],
      environment: Platform.environment,
      includeParentEnvironment: false,
    );
  } else {
    Process.runSync(
      _chmodBinary(),
      [isDirectory ? 'u+rwx' : 'u+w', path],
      environment: Platform.environment,
      includeParentEnvironment: false,
    );
  }
}

void _deleteDirectorySync(
  String path, {
  bool renameFallback = true,
  void Function(String path, {required bool isDirectory}) clearReadOnly =
      _clearReadOnly,
}) {
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return;
  if (type != FileSystemEntityType.directory) {
    _deleteEntity(
      path,
      renameFallback: renameFallback,
      clearReadOnly: clearReadOnly,
    );
    return;
  }
  final dir = Directory(path);
  try {
    dir.deleteSync(recursive: true);
  } on FileSystemException {
    clearReadOnly(path, isDirectory: true);
    for (final entity in dir.listSync(followLinks: false)) {
      final entityType = FileSystemEntity.typeSync(
        entity.path,
        followLinks: false,
      );
      if (entityType == FileSystemEntityType.directory) {
        _deleteDirectorySync(
          entity.path,
          renameFallback: false,
          clearReadOnly: clearReadOnly,
        );
      } else {
        _deleteEntity(
          entity.path,
          renameFallback: false,
          clearReadOnly: clearReadOnly,
        );
      }
    }
    dir.deleteSync();
  }
}

void _writeWritableBytesSync(
  String path,
  Uint8List bytes, {
  bool renameFallback = false,
}) {
  final file = File(path);
  file.parent.createSync(recursive: true);
  _deleteEntity(path, renameFallback: renameFallback);
  file.writeAsBytesSync(bytes);
}

void _deleteFileOrLinkSync(String path, {bool renameFallback = false}) =>
    _deleteEntity(path, renameFallback: renameFallback);

void _deleteOutputIfExists(String path) =>
    _deleteEntity(path, renameFallback: false);

void _renameEntitySync(String path, FileSystemEntityType type) {
  final target = '$path.$pid.$_renameCounter.old';
  if (type == FileSystemEntityType.directory) {
    Directory(path).renameSync(target);
  } else if (type == FileSystemEntityType.link) {
    Link(path).renameSync(target);
  } else {
    File(path).renameSync(target);
  }
  _renameCounter++;
}

void _deleteEntity(
  String path, {
  required bool renameFallback,
  void Function(String path, {required bool isDirectory}) clearReadOnly =
      _clearReadOnly,
}) {
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return;
  void deleteOnce() {
    if (type == FileSystemEntityType.link) {
      Link(path).deleteSync();
    } else if (type == FileSystemEntityType.directory) {
      _deleteDirectorySync(
        path,
        renameFallback: renameFallback,
        clearReadOnly: clearReadOnly,
      );
    } else {
      File(path).deleteSync();
    }
  }

  try {
    deleteOnce();
  } on FileSystemException {
    if (type != FileSystemEntityType.link) {
      clearReadOnly(path, isDirectory: type == FileSystemEntityType.directory);
    }
    try {
      deleteOnce();
    } on FileSystemException {
      if (!renameFallback) rethrow;
      // A read-only copy an older runner or builder left: rename it aside.
      _renameEntitySync(path, type);
    }
  }
}

/// Deletes [path] using the runner's directory cleanup logic; exposed for tests.
void deleteDirectoryForTesting(
  String path, {
  bool renameFallback = true,
  void Function(String path, {required bool isDirectory})? clearReadOnly,
}) => _deleteDirectorySync(
  path,
  renameFallback: renameFallback,
  clearReadOnly: clearReadOnly ?? _clearReadOnly,
);

/// Deletes or renames aside [path] using the runner's cleanup logic; exposed
/// for tests.
void deleteEntityForTesting(
  String path, {
  required bool renameFallback,
  void Function(String path, {required bool isDirectory})? clearReadOnly,
}) => _deleteEntity(
  path,
  renameFallback: renameFallback,
  clearReadOnly: clearReadOnly ?? _clearReadOnly,
);

void _deleteEntityAndPruneParents(String path, String stopAtDir) {
  _deleteFileOrLinkSync(path);
  var dir = Directory(p.dirname(path));
  while (!p.equals(dir.path, stopAtDir) && p.isWithin(stopAtDir, dir.path)) {
    if (!dir.existsSync() || dir.listSync(followLinks: false).isNotEmpty) {
      break;
    }
    dir.deleteSync();
    dir = dir.parent;
  }
}

/// Declared inputs, read from disk on demand, plus an in-memory overlay for
/// everything the build writes or deletes.
class _DeclaredFilesystem implements Filesystem {
  _DeclaredFilesystem(this.sent);

  /// Takes note of the inputs the current request reads.
  _SentInputs sent;

  final Map<String, String> _disk = {};
  final Map<String, Uint8List> written = {};
  final Set<String> _deleted = {};

  /// The first paths the build asked for that no input or output answered:
  /// a path spelled another way than the declared one finds nothing here.
  final List<String> misses = [];

  /// Disk paths whose bytes were read since the last flush.
  final Set<String> touchedDiskPaths = {};

  /// A sample of the declared paths, to read [misses] against.
  List<String> get declared => [
    ..._disk.keys.where((k) => k.endsWith('.dart')).take(5),
  ];

  void _miss(String path) {
    // Every package is probed for a `build.yaml` it may not have.
    if (misses.length < 5 && !path.endsWith('build.yaml')) misses.add(path);
  }

  void addDisk(String path, String diskPath) {
    _disk[path] = diskPath;
    _deleted.remove(path);
  }

  /// Forgets the inputs; written files stay.
  void clearDisk() {
    final keep = {
      for (final e in _disk.entries)
        if (e.key == e.value) e.key: e.value,
    };
    _disk
      ..clear()
      ..addAll(keep);
  }

  /// The bytes the build wrote for [asset] of [root], at its package path or
  /// in the artifact tree.
  Uint8List? outputBytes(String rootPath, String root, String asset) =>
      written[declaredPath(rootPath, asset)] ??
      written[declaredPath(
        rootPath,
        '.dart_tool/build/generated/$root/$asset',
      )];

  @override
  bool existsSync(String path) {
    final found =
        written.containsKey(path) ||
        (_disk.containsKey(path) && !_deleted.contains(path));
    if (!found) _miss(path);
    return found;
  }

  @override
  Uint8List readAsBytesSync(String path) {
    final w = written[path];
    if (w != null) return w;
    if (_deleted.contains(path)) throw FileSystemException('deleted', path);
    final d = _disk[path];
    if (d == null) {
      _miss(path);
      throw FileSystemException('not a declared input', path);
    }
    touchedDiskPaths.add(d);
    // The other files are those the runner put there itself.
    return d == path ? File(d).readAsBytesSync() : sent.read(d);
  }

  @override
  String readAsStringSync(String path, {Encoding encoding = utf8}) =>
      encoding.decode(readAsBytesSync(path));

  @override
  void deleteSync(String path) {
    written.remove(path);
    if (_disk.containsKey(path)) _deleted.add(path);
  }

  @override
  void deleteDirectorySync(String path) {
    final prefix = '$path${p.separator}';
    written.removeWhere((k, _) => k.startsWith(prefix));
    _deleted.addAll(_disk.keys.where((k) => k.startsWith(prefix)));
  }

  @override
  void writeAsBytesSync(String path, List<int> contents) {
    written[path] = Uint8List.fromList(contents);
    _deleted.remove(path);
  }

  @override
  void writeAsStringSync(
    String path,
    String contents, {
    Encoding encoding = utf8,
  }) => writeAsBytesSync(path, encoding.encode(contents));
}

/// Writes dependency inputs that this build never read or matched to
/// `--unused-inputs-out`, so Bazel skips re-running when they are edited.
void _writeUnusedInputs(
  _Request request,
  _PackageModel model,
  BuildResult result,
  _TargetState state,
) {
  final out = File(request.unusedInputsOut!);
  out.parent.createSync(recursive: true);
  if (result.buildState == null) {
    out.writeAsStringSync('');
    return;
  }
  final usedAssets = <AssetId>{
    ...readOrMatchedAssets(result),
    ...state.touchedAssets,
  };
  final configPattern = RegExp(r'^build(\.[^/]+)?\.yaml$');
  final unused = <String>[];
  for (final entry in request.depInputs.entries) {
    final absPath = entry.key;
    if (request.keepInputs.contains(absPath)) continue;
    if (state.touchedRawPaths.contains(absPath)) continue;
    final id = model.assets[absPath];
    if (id != null) {
      if (id.package == model.root) continue;
      if (id.path == 'pubspec.yaml' || configPattern.hasMatch(id.path)) {
        continue;
      }
      if (usedAssets.contains(id)) continue;
    }
    unused.add(entry.value);
  }
  unused.sort();
  out.writeAsStringSync(unused.isEmpty ? '' : '${unused.join('\n')}\n');
}

/// Collects what `build_runner` prints, so the worker protocol on stdout stays
/// clean and the text reaches Bazel's action output.
class _BufferStdout implements Stdout {
  final StringBuffer _buffer;
  _BufferStdout(this._buffer);

  @override
  Encoding encoding = utf8;
  @override
  String lineTerminator = '\n';

  @override
  void write(Object? object) => _buffer.write(object);
  @override
  void writeln([Object? object = '']) => _buffer.writeln(object);
  @override
  void writeAll(Iterable objects, [String sep = '']) =>
      _buffer.writeAll(objects, sep);
  @override
  void writeCharCode(int charCode) => _buffer.writeCharCode(charCode);
  @override
  void add(List<int> data) =>
      _buffer.write(utf8.decode(data, allowMalformed: true));
  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _buffer.writeln(error);
  @override
  Future addStream(Stream<List<int>> stream) => stream.forEach(add);
  @override
  Future close() async {}
  @override
  Future get done => Future.value();
  @override
  Future flush() async {}
  @override
  bool get hasTerminal => false;
  @override
  IOSink get nonBlocking => this;
  @override
  bool get supportsAnsiEscapes => false;
  @override
  int get terminalColumns => 80;
  @override
  int get terminalLines => 24;
}
