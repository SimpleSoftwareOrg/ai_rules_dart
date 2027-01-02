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
import 'package:flutter_dev/src/desktop_launch.dart' show ofEndedSessions;
import 'package:flutter_dev/src/options.dart';
import 'package:flutter_dev/src/reload_compiler_versions.dart';
import 'package:rules_dart_ide/rules_dart_ide.dart' show BuildOutputs;

/// The stock tool's option for the file it starts in place of its compile server.
const String starterOption = '--frontend-server-starter-path';

/// Why a session uses the stock compile server; `failure` when it could have had the rules' one.
typedef StockReason = ({String why, Failure? failure});

/// Whether what failed is worth another attempt at the next session.
enum Failure {
  /// It may be gone by then: a full disk, a build that somebody stopped.
  passing,

  /// It would fail again, after the same wait: a compile, or a download from a host that does not
  /// answer.
  lasting,
}

/// What an attempt to build and run the compiler for [dartVersion] depends on, beside [setup]
/// (`Bazel.setup`): one that failed is not made again while this is the same.
String attemptKey(
  String dartVersion,
  List<Object> setup,
  Map<String, String> environment,
) => jsonEncode(<Object?>[
  dartVersion,
  ...setup,
  for (final name in const <String>['http_proxy', 'https_proxy', 'no_proxy'])
    for (final n in <String>[name, name.toUpperCase()])
      // Without a password: this is written to a file.
      environment[n]?.replaceFirst(RegExp('//.*@'), '//'),
]);

/// The Dart version of the stock SDK at [flutterRoot], or null when it does not say.
String? stockDartVersion(String flutterRoot) {
  final file = File('$flutterRoot/bin/cache/dart-sdk/version');
  return file.existsSync() ? file.readAsStringSync().trim() : null;
}

/// Why a session with [options] and a stock tool of [dartVersion] cannot use the rules' compiler for
/// an app that is a debug build or not ([debugApp]), or null when it can. Bazel is not asked for the
/// compiler then.
String? sessionReason(
  Options options,
  String? dartVersion, {
  required bool debugApp,
}) {
  if (options.command == 'attach') {
    return 'stock `flutter attach` has no option for another one';
  }
  if (options.web) return 'the rules have none for a web device';
  if (options.mode != Mode.debug) {
    return 'a ${options.mode.name} session has no hot reload';
  }
  if (options.noHot) return 'a session with --no-hot has no hot reload';
  if (options.hasOption('--no-resident')) {
    return 'a session with --no-resident has no hot reload';
  }
  if (!debugApp) return 'the app is no debug build and has no hot reload';
  if (options.hasOption(starterOption)) {
    return 'the command line names its own ($starterOption)';
  }
  if (options.hasOption('--local-engine')) {
    return 'the engine of --local-engine has its own';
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

/// The starter of one session, in `<toolDir>/reload_compiler/<process id>/`.
class ReloadStarter {
  ReloadStarter._(this._dir);

  static const _folder = 'reload_compiler';

  static const _marker = 'started';

  final String _dir;

  /// The file for [starterOption], as a URI: `dart` takes a `#`, `%` or `?` in a path for more than
  /// a part of a name.
  String get path => '${File('$_dir/starter.dart').absolute.uri}';

  /// Whether the stock tool has started the rules' compiler since [write].
  bool get started => File('$_dir/$_marker').existsSync();

  /// The files that say, each for one session of the project, that the stock tool has started the
  /// rules' compiler.
  static List<File> marks(String toolDir) {
    final root = Directory('$toolDir/$_folder');
    if (!root.existsSync()) return const <File>[];
    return <File>[
      for (final Directory session in root.listSync().whereType())
        if (File('${session.path}/$_marker') case final File mark
            when mark.existsSync())
          mark,
    ];
  }

  /// Whether an earlier session of this project had the compiler for [dartVersion] and it is still
  /// there, so that Bazel has nothing to fetch or to compile, as a rule.
  static bool isBuilt(String toolDir, String dartVersion) {
    try {
      final written = jsonDecode(
        File('$toolDir/$_folder/built.json').readAsStringSync(),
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
  /// Returns the starter, or the reason why the compiler does not run here: it is started once, as
  /// the stock tool starts it, without a program to compile.
  static Future<({ReloadStarter? starter, StockReason? reason})> write({
    required ReloadCompilerInfo? info,
    required String flutterRoot,
    required String toolDir,
    required Map<String, String> environment,
    required bool quiet,
  }) async {
    ({ReloadStarter? starter, StockReason? reason}) stock(
      String why, [
      Failure? failure,
    ]) => (starter: null, reason: (why: why, failure: failure));
    if (info == null) {
      return stock(
        'Bazel left out $reloadCompilerTarget, which builds the one of the rules',
      );
    }
    final String? built = info.path;
    if (built == null) return stock(_noneFor(info.dartVersion));
    final dartSdk = '$flutterRoot/bin/cache/dart-sdk';
    final String? stockVersion = stockDartVersion(flutterRoot);
    if (stockVersion != info.dartVersion) {
      return stock(
        'the one of the rules is for Dart ${info.dartVersion}, and the stock tool has '
        'Dart ${stockVersion ?? '(unknown)'}',
      );
    }
    final root = Directory('$toolDir/$_folder');
    ofEndedSessions(root, pid).forEach(_delete);
    final starter = ReloadStarter._('${root.path}/$pid');
    try {
      Directory(starter._dir).createSync(recursive: true);
      final exe = Platform.isWindows ? '.exe' : '';
      File('${starter._dir}/starter.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'quiet': quiet,
          'runtime': '$dartSdk/bin/dartaotruntime$exe',
          'compiler': Platform.isWindows ? _copied(built, starter._dir) : built,
          'stock': '$dartSdk/bin/snapshots/frontend_server_aot.dart.snapshot',
        }),
      );
      File('${starter._dir}/starter.dart').writeAsStringSync(starterSource);
      final String? fault = await starter._fault(
        '$dartSdk/bin/dart$exe',
        flutterRoot,
        environment,
      );
      if (fault != null) {
        starter.remove();
        return stock('the one of the rules $fault', Failure.lasting);
      }
      File('${starter._dir}/$_marker').deleteSync();
      File('${root.path}/built.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'dartVersion': stockVersion,
          'compiler': built,
        }),
      );
      return (starter: starter, reason: null);
    } on FileSystemException {
      starter.remove();
      rethrow;
    }
  }

  /// What is wrong with the compiler, started by [dart] through this starter; null when it runs and,
  /// its input closed, ends without an error.
  Future<String?> _fault(
    String dart,
    String flutterRoot,
    Map<String, String> environment,
  ) async {
    final Process process;
    try {
      process = await Process.start(
        dart,
        <String>[path, '--sdk-root', flutterRoot],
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
    if (code == 0 && started) return null;
    final String said = output.join('\n').trim().split('\n').first;
    return 'does not run here (exit code $code${said.isEmpty ? '' : ': $said'})';
  }

  /// Deletes the starter, when its session has ended.
  void remove() => _delete(Directory(_dir));
}

void _delete(FileSystemEntity entity) {
  try {
    entity.deleteSync(recursive: true);
  } on FileSystemException {
    // A later session tries again: another one deletes it too, or Windows still has it open.
  }
}

/// Windows does not delete a file that a running program has open, so a session that ran Bazel's
/// own file would stop the next build of it.
String _copied(String built, String dir) =>
    File(built).copySync('$dir/compiler.aot').path;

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
    // As a URI, like this file: the runtime decodes a `%` in a path.
    '${Uri.file(reason == null ? compiler : paths['stock']! as String)}',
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
