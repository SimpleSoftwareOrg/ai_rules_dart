/// CLI tool for substituting Xcode-style `$(VAR)` / `${VAR}` placeholders
/// in XML property lists and entitlements files.
///
/// Inline values arrive via `--var KEY=VALUE` (plus `--default-var KEY=VALUE`
/// for macro defaults). File-backed values arrive via `--var-file KEY=PATH` and
/// are read inside this action so their contents never appear on the command
/// line.
library;

import 'dart:convert';
import 'dart:io';

import 'plist_parse.dart';

(String, String) _splitKeyValue(String spec, String flag) {
  final int eq = spec.indexOf('=');
  if (eq <= 0) {
    throw FormatException(
      'Invalid $flag argument "$spec": expected KEY=VALUE.',
    );
  }
  return (spec.substring(0, eq), spec.substring(eq + 1));
}

String _readValueFile(String key, String path) {
  final file = File(path);
  if (!file.existsSync()) {
    throw FormatException(
      'Value file "$path" for plist variable "$key" does not exist.',
    );
  }
  final List<int> bytes = file.readAsBytesSync();
  final String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException catch (e) {
    throw FormatException(
      'Value file "$path" for plist variable "$key" is not valid UTF-8: '
      '${e.message}',
    );
  }
  return text.replaceFirst(RegExp(r'(?:\r?\n)+$'), '');
}

/// Runs the CLI with [args]; returns an exit code (0 on success).
int run(List<String> args, {StringSink? err}) {
  final StringSink stderrSink = err ?? stderr;
  String? inputPath;
  String? outputPath;
  String? sourceName;
  var hint = 'info_plist_values (or info_plist_value_files)';
  final inlineVars = <String, String>{};
  final varFiles = <String, String>{};
  final defaultVars = <String, String>{};
  final preserved = Set<String>.of(rulesApplePreservedVariables);

  try {
    for (var i = 0; i < args.length; i++) {
      final String arg = args[i];
      String nextArg() {
        if (i + 1 >= args.length) {
          throw FormatException('Missing argument after $arg.');
        }
        return args[++i];
      }

      if (arg == '--input') {
        inputPath = nextArg();
      } else if (arg == '--output') {
        outputPath = nextArg();
      } else if (arg == '--source-name') {
        sourceName = nextArg();
      } else if (arg == '--hint') {
        hint = nextArg();
      } else if (arg == '--preserve') {
        preserved.add(nextArg());
      } else if (arg == '--var') {
        final (String k, String v) = _splitKeyValue(nextArg(), '--var');
        inlineVars[k] = v;
      } else if (arg == '--var-file') {
        final (String k, String v) = _splitKeyValue(nextArg(), '--var-file');
        varFiles[k] = v;
      } else if (arg == '--default-var') {
        final (String k, String v) = _splitKeyValue(nextArg(), '--default-var');
        defaultVars[k] = v;
      } else {
        throw FormatException('Unrecognized argument: $arg');
      }
    }

    if (inputPath == null ||
        inputPath.isEmpty ||
        outputPath == null ||
        outputPath.isEmpty) {
      stderrSink.writeln(
        'Usage: plist_values --input <path> --output <path> '
        '[--source-name <name>] [--hint <attr>] [--preserve <var> ...] '
        '[--var KEY=VALUE ...] [--var-file KEY=PATH ...] '
        '[--default-var KEY=VALUE ...]',
      );
      return 2;
    }

    final overlap = <String>[
      for (final String k in inlineVars.keys)
        if (varFiles.containsKey(k)) k,
    ]..sort();
    if (overlap.isNotEmpty) {
      throw FormatException(
        'Plist variable(s) ${overlap.join(', ')} provided in both values and '
        'value_files.',
      );
    }

    final variables = <String, String>{...defaultVars, ...inlineVars};
    final fileKeys = <String>{};
    for (final MapEntry<String, String> entry in varFiles.entries) {
      variables[entry.key] = _readValueFile(entry.key, entry.value);
      fileKeys.add(entry.key);
    }

    final String source = sourceName ?? inputPath;
    final String xml = readPlistAsXml(inputPath, source: source);
    final String substituted = substitutePlistVariables(
      xml,
      variables,
      source: source,
      preserved: preserved,
      hint: hint,
      fileKeys: fileKeys,
    );
    File(outputPath).writeAsStringSync(substituted);
    return 0;
  } on FormatException catch (e) {
    stderrSink.writeln(e.message);
    return 1;
  } on FileSystemException catch (e) {
    stderrSink.writeln('plist_values: ${e.message}');
    return 1;
  }
}

void main(List<String> args) {
  exitCode = run(args);
}
