// Writes the script that loads and starts a program of compiled web modules
// (see `web_module_page.dart`).
//
//   web_module_page_tool --output=main.dart.js --entry=package:app/main.dart \
//     --module-loader=<url> --dart-sdk=<url> --stack-trace-mapper=<url> \
//     --module=<directory>=<url>...
//
// `--shared=<directory>=<url>` after a module that a flavour fixed up names the
// shared one, for when the module is a note that it is the same.
//
// The modules are given dependencies first. Every URL is relative to the page's
// root; `--root-depth` says how many directories below it the script lies.
//
// With `--persistent_worker` it is a Bazel worker, which keeps the notes and
// the checksum of each file that they are compared with, and nothing else.
import 'dart:io';

import 'lib/same_note.dart';
import 'lib/worker_protocol.dart';
import 'web_module_page.dart';

Future<void> main(List<String> rawArgs) async {
  final DateTime started = wallNow();
  final List<String> args = expandParamFiles(rawArgs, skipEmptyLines: true);
  final Duration clockOffset = takeWorkerClockOffset(args);
  if (args.contains('--persistent_worker')) {
    await servePages(
      input: stdin,
      output: stdout,
      started: started,
      clockOffset: clockOffset,
    );
    return;
  }
  exitCode = writeWebModulePage(args, errSink: stderr);
}

/// Answers the requests of Bazel on [input] until it ends.
Future<void> servePages({
  required Stream<List<int>> input,
  required IOSink output,
  DateTime? started,
  Duration clockOffset = Duration.zero,
}) {
  final files = NotedFiles();
  return serveWorker(
    input: input,
    output: output,
    maxConcurrent: 1,
    started: started,
    clockOffset: clockOffset,
    handle: (bytes, _, arrival) async {
      final request = WorkerRequest.read(bytes);
      files
        ..inputs = request.inputs
        ..arrival = arrival;
      final errors = StringBuffer();
      final int code = writeWebModulePage(
        expandParamFiles(request.arguments, skipEmptyLines: true),
        errSink: errors,
        files: files,
      );
      return (exitCode: code, output: errors.toString());
    },
  );
}

/// Runs one request; returns the exit code. A worker gives the same [files] for
/// each.
int writeWebModulePage(
  List<String> args, {
  required StringSink errSink,
  NotedFiles? files,
}) {
  final NotedFiles read = files ?? NotedFiles();
  final values = <String, String>{};
  final modules = <_Module>[];
  final shared = <String, _Module>{};
  const required = {
    '--output',
    '--entry',
    '--module-loader',
    '--dart-sdk',
    '--stack-trace-mapper',
  };
  const known = {...required, '--root-depth', '--native-non-null-asserts'};
  int usage(String message) {
    errSink.writeln('web_module_page_tool: $message');
    return 64;
  }

  for (final arg in args) {
    final int cut = arg.indexOf('=');
    final String key = cut < 0 ? arg : arg.substring(0, cut);
    final String value = cut < 0 ? '' : arg.substring(cut + 1);
    if (key == '--module' || key == '--shared') {
      // The directory may hold a `=`; the URL is the caller's own.
      final int split = value.lastIndexOf('=');
      if (split <= 0) return usage('$key needs <directory>=<url>: $value');
      final _Module module = (
        directory: value.substring(0, split),
        url: value.substring(split + 1),
      );
      if (key == '--module') {
        modules.add(module);
      } else if (modules.isEmpty) {
        return usage('--shared comes after its --module: $value');
      } else {
        shared[modules.last.directory] = module;
      }
    } else if (known.contains(key)) {
      values[key] = value;
    } else {
      return usage('unknown argument: $arg');
    }
  }
  for (final key in required) {
    if ((values[key] ?? '').isEmpty) return usage('$key is missing');
  }
  final int? rootDepth = int.tryParse(values['--root-depth'] ?? '0');
  if (rootDepth == null || rootDepth < 0) {
    return usage('--root-depth is not a number: ${values['--root-depth']}');
  }
  final String entry = values['--entry']!;
  final String script;
  try {
    final List<WebModuleFile> program = filesOfProgram([
      for (final module in modules)
        _read(module, shared[module.directory], read),
    ], entry);
    for (final file in program) {
      file.check(read);
    }
    script = webModulePageScript(
      files: program,
      entry: entry,
      sdk: (
        moduleLoader: values['--module-loader']!,
        dartSdk: values['--dart-sdk']!,
        stackTraceMapper: values['--stack-trace-mapper']!,
      ),
      rootDepth: rootDepth,
      nativeNonNullAsserts: values['--native-non-null-asserts'] == 'true',
    );
  } on WebModulePageException catch (e) {
    errSink.writeln('web_module_page_tool: $e');
    return 1;
  }
  File(values['--output']!).writeAsStringSync(script);
  return 0;
}

/// A module directory, and where the page finds it.
typedef _Module = ({String directory, String url});

/// Reads [module], or [shared] when [module] is a note of it.
WebModule _read(_Module module, _Module? shared, NotedFiles read) {
  final SharedDirectory? note = shared == null
      ? null
      : webModuleNote(module.directory, shared.directory, read);
  final _Module at = note == null ? module : shared!;
  return WebModule.read(
    at.directory,
    name: module.directory,
    url: at.url,
    notes: [?note],
  );
}
