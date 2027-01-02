/// Gives the stock tool the rules' reload compiler in place of its own compile server
/// (`--bazel-reload-compiler=rules`, the default).
///
/// The stock tool starts the file named by its hidden `--frontend-server-starter-path` with `dart`
/// and hands it the arguments and the pipes of its compile server. That file is the starter below,
/// which becomes the compiler Bazel built. Where the compiler cannot be used the stock one is. One
/// line says why when something failed, or when the command line asked for the rules' compiler.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_dev/src/bazel.dart';
import 'package:flutter_dev/src/options.dart';
import 'package:flutter_dev/src/reload_compiler_versions.dart';
import 'package:rules_dart_ide/rules_dart_ide.dart' show BuildOutputs;

/// The stock tool's option for the file it starts in place of its compile server.
const String starterOption = '--frontend-server-starter-path';

/// Why a session uses the stock compile server; `failed` when it could have had the rules' one.
typedef StockReason = ({String why, bool failed});

/// The Dart version of the stock SDK at [flutterRoot], or null when it does not say.
String? stockDartVersion(String flutterRoot) {
  final file = File('$flutterRoot/bin/cache/dart-sdk/version');
  return file.existsSync() ? file.readAsStringSync().trim() : null;
}

/// Why a session with [options] and a stock tool of [dartVersion] cannot use the rules' compiler,
/// or null when it can. Bazel is not asked for the compiler then.
String? sessionReason(Options options, String? dartVersion) {
  if (options.command == 'attach') {
    return 'stock `flutter attach` has no option for another one';
  }
  if (options.web) return 'the rules have none for a web device';
  if (options.mode != Mode.debug) {
    return 'a ${options.mode.name} session has no hot reload';
  }
  if (options.noHot) return 'a session with --no-hot has no hot reload';
  if (options.hasOption(starterOption)) {
    return 'the command line names its own ($starterOption)';
  }
  if (!reloadCompilerVersions.contains(dartVersion)) {
    return _noneFor(dartVersion);
  }
  return null;
}

String _noneFor(String? dartVersion) =>
    'the rules have none for Dart ${dartVersion ?? '(unknown)'}';

/// The reload compiler of the rules, as [reloadCompilerTarget] describes it.
class ReloadCompilerInfo {
  /// A compiler at [path] for [dartVersion].
  ReloadCompilerInfo({required this.path, required this.dartVersion});

  /// Reads the description in [outputs], those of a build of [reloadCompilerTarget]; null when
  /// Bazel left the target out.
  static ReloadCompilerInfo? from(BuildOutputs outputs) {
    for (final String f in outputs.allFiles('default')) {
      if (!f.endsWith('/reload_compiler.json')) continue;
      final json = jsonDecode(
        File(outputs.absolute(f)).readAsStringSync(),
      ) as Map<String, Object?>;
      final path = json['compiler'] as String?;
      return ReloadCompilerInfo(
        path: path == null ? null : outputs.absolute(path),
        dartVersion: json['dartVersion'] as String?,
      );
    }
    return null;
  }

  /// The absolute path of the compiler, an AOT snapshot; null when the rules have none.
  final String? path;

  /// The version of the Dart SDK that runs it.
  final String? dartVersion;
}

/// The starter of one project, in `<toolDir>/reload_compiler/`.
class ReloadStarter {
  ReloadStarter._(this._dir);

  static const _folder = 'reload_compiler';

  final String _dir;

  /// The file for [starterOption].
  String get path => '$_dir/starter.dart';

  /// Whether the stock tool has started the rules' compiler since [write].
  bool get started => File('$_dir/started').existsSync();

  /// Whether an earlier session of this project had the compiler for [dartVersion] and it is still
  /// there, so that Bazel has nothing to fetch or to compile, as a rule.
  static bool isBuilt(String toolDir, String dartVersion) {
    try {
      final written = jsonDecode(
        File('$toolDir/$_folder/starter.json').readAsStringSync(),
      ) as Map<String, Object?>;
      return written['dartVersion'] == dartVersion &&
          File(written['compiler']! as String).existsSync();
    } on Object {
      return false;
    }
  }

  /// Writes the starter of the compiler [info] for the stock SDK at [flutterRoot] into [toolDir].
  /// With [quiet] it does not say when it starts the stock compiler for a web device.
  ///
  /// Returns the starter, or the reason why the compiler does not run here: it is started once,
  /// without a program to compile.
  static Future<({ReloadStarter? starter, StockReason? reason})> write({
    required ReloadCompilerInfo? info,
    required String flutterRoot,
    required String toolDir,
    required Map<String, String> environment,
    required bool quiet,
  }) async {
    if (info == null) {
      return (
        starter: null,
        reason: (
          why:
              'Bazel left out $reloadCompilerTarget, which builds the one of the rules',
          failed: false,
        ),
      );
    }
    final String? built = info.path;
    if (built == null) {
      return (
        starter: null,
        reason: (why: _noneFor(info.dartVersion), failed: false),
      );
    }
    final dartSdk = '$flutterRoot/bin/cache/dart-sdk';
    final String? stockVersion = stockDartVersion(flutterRoot);
    if (stockVersion != info.dartVersion) {
      return (
        starter: null,
        reason: (
          why:
              'the one of the rules is for Dart ${info.dartVersion}, and the stock tool has '
              'Dart ${stockVersion ?? '(unknown)'}',
          failed: false,
        ),
      );
    }
    final dir = '$toolDir/$_folder';
    try {
      Directory(dir).createSync(recursive: true);
      final String compiler = Platform.isWindows ? _copied(built, dir) : built;
      final runtime =
          '$dartSdk/bin/dartaotruntime${Platform.isWindows ? '.exe' : ''}';
      final String? fault = await _fault(
        runtime,
        compiler,
        flutterRoot,
        environment,
      );
      if (fault != null) {
        return (
          starter: null,
          reason: (why: 'the one of the rules $fault', failed: true),
        );
      }
      final starter = ReloadStarter._(dir);
      final marker = File('$dir/started');
      if (marker.existsSync()) marker.deleteSync();
      File('$dir/starter.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'dartVersion': stockVersion,
          'quiet': quiet,
          'runtime': runtime,
          'compiler': compiler,
          'stock': '$dartSdk/bin/snapshots/frontend_server_aot.dart.snapshot',
        }),
      );
      File(starter.path).writeAsStringSync(starterSource);
      return (starter: starter, reason: null);
    } on FileSystemException catch (e) {
      return (
        starter: null,
        reason: (why: 'the one of the rules is not usable: $e', failed: true),
      );
    }
  }
}

/// Windows does not delete a file that a running program has open, so a session that ran Bazel's
/// own file would stop the next build of it.
String _copied(String built, String dir) {
  final copy = File('$dir/compiler.aot');
  final FileStat from = File(built).statSync();
  final FileStat have = copy.statSync();
  if (have.type == FileSystemEntityType.notFound ||
      have.size != from.size ||
      have.modified.isBefore(from.modified)) {
    File(built).copySync(copy.path);
  }
  return copy.path;
}

/// What is wrong with [compiler], run by [runtime]; null when it starts and, its input closed,
/// ends without an error.
Future<String?> _fault(
  String runtime,
  String compiler,
  String flutterRoot,
  Map<String, String> environment,
) async {
  final Process process;
  try {
    process = await Process.start(
      runtime,
      <String>[compiler, '--sdk-root', flutterRoot],
      environment: environment,
      includeParentEnvironment: false,
    );
  } on ProcessException catch (e) {
    return 'does not start: ${e.message}';
  }
  process.stdin.close().ignore();
  final List<String> output = await Future.wait(<Future<String>>[
    process.stderr.transform(const Utf8Decoder(allowMalformed: true)).join(),
    process.stdout.transform(const Utf8Decoder(allowMalformed: true)).join(),
  ]);
  final int code = await process.exitCode;
  if (code == 0) return null;
  final String said = output.join('\n').trim().split('\n').first;
  return 'does not run here (exit code $code${said.isEmpty ? '' : ': $said'})';
}

/// The program the stock tool starts. It reads `starter.json` beside it.
///
/// On Linux and macOS it becomes the compiler (`execv`): the stock tool then has the compiler
/// itself as its child, so that signals, the exit code and the end of a session are as with the
/// stock compile server, and no Dart VM stays in between (about 140 MB for the whole session).
/// Windows has no such call: there the starter waits for the compiler, which ends, as the stock
/// one does, when the stock tool closes its input.
const String starterSource = r'''
// Written by flutter_dev: starts the reload compiler of the rules in place of the stock compile
// server (--bazel-reload-compiler=stock: without it).
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

Future<void> main(List<String> args) async {
  final Map<String, Object?> paths = jsonDecode(
    File.fromUri(Platform.script.resolve('starter.json')).readAsStringSync(),
  ) as Map<String, Object?>;
  final String compiler = paths['compiler']! as String;
  final bool web = args.contains('--target=dartdevc');
  final String? reason = web
      ? 'the rules have none for a web device'
      : File(compiler).existsSync()
      ? null
      : '$compiler is gone';
  if (reason == null) {
    File.fromUri(Platform.script.resolve('started')).writeAsStringSync('$pid');
  } else if (!web || paths['quiet'] != true) {
    stderr.writeln('flutter_dev: the stock compile server is used: $reason.');
    await stderr.flush();
  }
  final List<String> command = <String>[
    paths['runtime']! as String,
    reason == null ? compiler : paths['stock']! as String,
    ...args,
  ];
  if (!Platform.isWindows) become(command);
  final Process process = await Process.start(
    command.first,
    command.sublist(1),
    mode: ProcessStartMode.inheritStdio,
  );
  exit(await process.exitCode);
}

/// Replaces this process by [command]; returns only when the system refuses.
void become(List<String> command) {
  final DynamicLibrary libc = DynamicLibrary.process();
  final Pointer<Void> Function(int) malloc = libc
      .lookupFunction<Pointer<Void> Function(Size), Pointer<Void> Function(int)>('malloc');
  final int Function(Pointer<Uint8>, Pointer<Pointer<Uint8>>) execv = libc
      .lookupFunction<
        Int32 Function(Pointer<Uint8>, Pointer<Pointer<Uint8>>),
        int Function(Pointer<Uint8>, Pointer<Pointer<Uint8>>)
      >('execv');
  final Pointer<Pointer<Uint8>> argv = malloc(
    (command.length + 1) * sizeOf<Pointer<Uint8>>(),
  ).cast<Pointer<Uint8>>();
  for (int i = 0; i < command.length; i++) {
    final List<int> bytes = utf8.encode(command[i]);
    final Pointer<Uint8> text = malloc(bytes.length + 1).cast<Uint8>();
    text.asTypedList(bytes.length).setAll(0, bytes);
    text[bytes.length] = 0;
    argv[i] = text;
  }
  argv[command.length] = nullptr;
  execv(argv[0], argv);
}
''';
