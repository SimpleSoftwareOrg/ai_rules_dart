// Writes the script that loads and starts a program of compiled web modules
// (see `web_module_page.dart`).
//
//   web_module_page_tool --output=main.dart.js --entry=package:app/main.dart \
//     --module-loader=<url> --dart-sdk=<url> --stack-trace-mapper=<url> \
//     --module=<directory>=<url>...
//
// The modules are given dependencies first. Every URL is relative to the page's
// root; `--root-depth` says how many directories below it the script lies.
import 'dart:io';

import 'package:rules_dart_worker/worker_protocol.dart';

import 'web_module_page.dart';

void main(List<String> rawArgs) {
  exitCode = writeWebModulePage(
    expandParamFiles(rawArgs, skipEmptyLines: true),
    errSink: stderr,
  );
}

/// Runs one request; returns the exit code.
int writeWebModulePage(List<String> args, {required StringSink errSink}) {
  final values = <String, String>{};
  final modules = <({String directory, String url})>[];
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
    if (key == '--module') {
      // The directory may hold a `=`; the URL is the caller's own.
      final int split = value.lastIndexOf('=');
      if (split <= 0) return usage('--module needs <directory>=<url>: $value');
      modules.add((
        directory: value.substring(0, split),
        url: value.substring(split + 1),
      ));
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
    script = webModulePageScript(
      files: filesOfProgram([
        for (final (:directory, :url) in modules)
          WebModule.read(directory, name: directory, url: url),
      ], entry),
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
