/// Checks a committed desktop plugin registrant (`generated_plugin_registrant.cc`
/// and `.h`) against the application's resolved native plugin graph.
///
/// Used when `flutter_linux_app` or `flutter_windows_app` sets
/// `generated_registrant = False`: fails loudly naming any missing or
/// unexpected `<plugin>_register_with_registrar` (Linux) or
/// `<Plugin>RegisterWithRegistrar` (Windows) registration.
library;

import 'dart:convert';
import 'dart:io';

/// Parsed CLI options for `desktop_registrant_check`.
final class CheckOptions {
  /// Creates options for [run].
  const CheckOptions({
    required this.platform,
    required this.expectedPath,
    required this.ccPath,
    required this.hPath,
    required this.outputPath,
  });

  /// Target desktop platform: `'linux'` or `'windows'`.
  final String platform;

  /// Path to JSON file listing expected plugins and their symbols.
  final String expectedPath;

  /// Path to committed `generated_plugin_registrant.cc`.
  final String ccPath;

  /// Path to committed `generated_plugin_registrant.h`.
  final String hPath;

  /// Path to output stamp file written when the check succeeds.
  final String outputPath;
}

/// An expected native plugin entry from the build graph.
final class ExpectedPlugin {
  /// Creates an expected plugin record.
  const ExpectedPlugin({
    required this.package,
    required this.pluginClass,
    required this.symbol,
  });

  /// Pub package name of the plugin.
  final String package;

  /// Native `pluginClass` declared for the target platform.
  final String pluginClass;

  /// Expected C/C++ registration symbol in the registrant `.cc` file.
  final String symbol;
}

CheckOptions _parseArgs(List<String> args) {
  String? platform;
  String? expectedPath;
  String? ccPath;
  String? hPath;
  String? outputPath;

  var i = 0;
  while (i < args.length) {
    final String arg = args[i];
    if (arg == '--platform' && i + 1 < args.length) {
      platform = args[++i];
    } else if (arg == '--expected' && i + 1 < args.length) {
      expectedPath = args[++i];
    } else if (arg == '--cc' && i + 1 < args.length) {
      ccPath = args[++i];
    } else if (arg == '--h' && i + 1 < args.length) {
      hPath = args[++i];
    } else if (arg == '--output' && i + 1 < args.length) {
      outputPath = args[++i];
    } else {
      throw FormatException('Unexpected argument: $arg');
    }
    i++;
  }

  if (platform == null || (platform != 'linux' && platform != 'windows')) {
    throw FormatException(
      '--platform must be "linux" or "windows", got ${platform ?? "(missing)"}',
    );
  }
  if (expectedPath == null ||
      ccPath == null ||
      hPath == null ||
      outputPath == null) {
    throw const FormatException(
      'Required flags: --platform, --expected, --cc, --h, --output',
    );
  }
  return CheckOptions(
    platform: platform,
    expectedPath: expectedPath,
    ccPath: ccPath,
    hPath: hPath,
    outputPath: outputPath,
  );
}

/// Strips C/C++ `//` comments, `/* ... */` comments, and string/char literals,
/// replacing stripped characters with spaces (preserving newlines) so tokens
/// never merge across comments or literals.
String stripCppCommentsAndStrings(String source) {
  final out = StringBuffer();
  var i = 0;
  final int n = source.length;
  while (i < n) {
    final String c = source[i];
    if (c == '/' && i + 1 < n && source[i + 1] == '/') {
      i += 2;
      while (i < n && source[i] != '\n') {
        out.write(' ');
        i++;
      }
      continue;
    }
    if (c == '/' && i + 1 < n && source[i + 1] == '*') {
      i += 2;
      out.write('  ');
      while (i < n) {
        if (source[i] == '*' && i + 1 < n && source[i + 1] == '/') {
          out.write('  ');
          i += 2;
          break;
        }
        out.write(source[i] == '\n' ? '\n' : ' ');
        i++;
      }
      continue;
    }
    if (c == '"' || c == "'") {
      final quote = c;
      out.write(' ');
      i++;
      while (i < n) {
        final String cur = source[i];
        if (cur == r'\' && i + 1 < n) {
          out.write('  ');
          i += 2;
          continue;
        }
        out.write(cur == '\n' ? '\n' : ' ');
        i++;
        if (cur == quote) {
          break;
        }
      }
      continue;
    }
    out.write(c);
    i++;
  }
  return out.toString();
}

/// Extracts plugin registration symbols called in [ccSource] for [platform].
///
/// Forward declarations such as `void FooRegisterWithRegistrar(...)` or
/// `extern void foo_register_with_registrar(...)` are excluded because their
/// preceding token is `void`.
Set<String> extractRegisteredSymbols(String ccSource, String platform) {
  final String stripped = stripCppCommentsAndStrings(ccSource);
  final pattern = platform == 'linux'
      ? RegExp(r'\b([A-Za-z_][A-Za-z0-9_]*_register_with_registrar)\s*\(')
      : RegExp(r'\b([A-Za-z_][A-Za-z0-9_]*RegisterWithRegistrar)\s*\(');
  final symbols = <String>{};
  for (final RegExpMatch match in pattern.allMatches(stripped)) {
    final String prefix = stripped.substring(0, match.start).trimRight();
    final bool isDeclaration = RegExp(
      r'(?:^|[^A-Za-z0-9_])void$',
    ).hasMatch(prefix);
    if (!isDeclaration) {
      symbols.add(match.group(1)!);
    }
  }
  return symbols;
}

/// Validates committed [hSource] and [ccSource] against [expected] plugins for
/// [platform], returning a human-readable error message on mismatch or `null`
/// when everything agrees.
String? validateCommittedRegistrant({
  required String platform,
  required List<ExpectedPlugin> expected,
  required String ccSource,
  required String hSource,
  required String ccPath,
  required String hPath,
}) {
  final entrySymbol = platform == 'linux'
      ? 'fl_register_plugins'
      : 'RegisterPlugins';
  final String strippedH = stripCppCommentsAndStrings(hSource);
  final String strippedCc = stripCppCommentsAndStrings(ccSource);
  final headerDeclPattern = RegExp('\\b$entrySymbol\\s*\\(');
  final implDefPattern = RegExp('\\b$entrySymbol\\s*\\([^)]*\\)\\s*\\{');

  final errors = <String>[];
  if (!headerDeclPattern.hasMatch(strippedH)) {
    errors.add('$hPath does not declare $entrySymbol(...)');
  }
  if (!implDefPattern.hasMatch(strippedCc)) {
    errors.add('$ccPath does not define $entrySymbol(...)');
  }

  final Set<String> foundSymbols = extractRegisteredSymbols(ccSource, platform);
  final expectedBySymbol = <String, ExpectedPlugin>{
    for (final plugin in expected) plugin.symbol: plugin,
  };

  final missing = <ExpectedPlugin>[
    for (final plugin in expected)
      if (!foundSymbols.contains(plugin.symbol)) plugin,
  ];
  final unexpected = <String>[
    for (final symbol in foundSymbols)
      if (!expectedBySymbol.containsKey(symbol)) symbol,
  ]..sort();

  if (missing.isNotEmpty) {
    final String desc = missing
        .map(
          (p) => "'${p.package}' (${p.pluginClass}: expected '${p.symbol}')",
        )
        .join(', ');
    errors.add('missing registration(s) for $desc');
  }
  if (unexpected.isNotEmpty) {
    final String desc = unexpected.map((s) => "'$s'").join(', ');
    errors.add(
      'unexpected registration(s) $desc not in the application $platform '
      'plugin graph',
    );
  }

  if (errors.isEmpty) {
    return null;
  }
  return 'Committed $platform plugin registrant $ccPath does not match the '
      'build graph:\n'
      '${errors.map((e) => '  - $e').join('\n')}\n'
      'Update $ccPath (and $hPath), or remove `generated_registrant = False` '
      'to generate the registrant from the build graph.';
}

List<ExpectedPlugin> _loadExpected(String expectedPath) {
  final Object? decoded = json.decode(File(expectedPath).readAsStringSync());
  if (decoded is! Map<String, Object?>) {
    throw FormatException('$expectedPath: expected JSON object');
  }
  final Object? pluginsRaw = decoded['plugins'];
  if (pluginsRaw is! List<Object?>) {
    throw FormatException('$expectedPath: expected "plugins" list');
  }
  final result = <ExpectedPlugin>[];
  for (final Object? item in pluginsRaw) {
    if (item is! Map<String, Object?>) {
      throw FormatException('$expectedPath: expected plugin object');
    }
    final Object? pkg = item['package'];
    final Object? pluginClass = item['plugin_class'];
    final Object? symbol = item['symbol'];
    if (pkg is! String || pluginClass is! String || symbol is! String) {
      throw FormatException(
        '$expectedPath: plugin entry must have package, plugin_class, symbol',
      );
    }
    result.add(
      ExpectedPlugin(
        package: pkg,
        pluginClass: pluginClass,
        symbol: symbol,
      ),
    );
  }
  return result;
}

/// Executes the check tool and returns the process exit code.
int run(List<String> args, {StringSink? errSink}) {
  final StringSink err = errSink ?? stderr;
  final CheckOptions options;
  try {
    options = _parseArgs(args);
  } on FormatException catch (e) {
    err.writeln('desktop_registrant_check: ${e.message}');
    return 2;
  }

  try {
    final List<ExpectedPlugin> expected = _loadExpected(options.expectedPath);
    final String ccSource = File(options.ccPath).readAsStringSync();
    final String hSource = File(options.hPath).readAsStringSync();
    final String? failure = validateCommittedRegistrant(
      platform: options.platform,
      expected: expected,
      ccSource: ccSource,
      hSource: hSource,
      ccPath: options.ccPath,
      hPath: options.hPath,
    );
    if (failure != null) {
      err.writeln(failure);
      return 1;
    }

    final outFile = File(options.outputPath);
    outFile.parent.createSync(recursive: true);
    outFile.writeAsStringSync('ok\n');
    return 0;
  } on Object catch (e) {
    err.writeln('desktop_registrant_check: $e');
    return 1;
  }
}

void main(List<String> args) {
  exitCode = run(args);
}
