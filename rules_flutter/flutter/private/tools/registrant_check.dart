/// Checks that a committed desktop plugin registrant registers every native
/// plugin of the app.
///
/// `flutter pub get` writes `linux/flutter/generated_plugin_registrant.cc` and
/// `windows/flutter/generated_plugin_registrant.cc`. A plugin added to the app
/// after that is compiled into the runner but never registered, and the app
/// throws `MissingPluginException` when it calls the plugin. The runner rules
/// run this tool as a validation action: it fails the build and names what is
/// missing.
///
/// Usage:
///
///     registrant_check --registrant <path> --shown <path> --app-folder <dir>
///         --stamp <path> [--plugin <name>=<function>]...
///
/// Each `--plugin` names a native plugin of the app and the registration
/// function the registrant must call. Comments in the file do not count.
library;

import 'dart:io';

/// A native plugin of the app and the function that registers it.
typedef ExpectedPlugin = ({String name, String function});

/// [source] without its `//` and `/* */` comments.
///
/// String and character literals are kept as they are, so a `//` inside a
/// string does not start a comment. A comment becomes one space, so the
/// tokens on either side stay apart.
String stripComments(String source) {
  final out = StringBuffer();
  var i = 0;
  final int n = source.length;
  while (i < n) {
    final String c = source[i];
    final String next = i + 1 < n ? source[i + 1] : '';
    if (c == '/' && next == '/') {
      i = source.indexOf('\n', i);
      if (i < 0) break;
      out.write(' ');
    } else if (c == '/' && next == '*') {
      final int end = source.indexOf('*/', i + 2);
      out.write(' ');
      if (end < 0) break;
      i = end + 2;
    } else if (c == '"' || c == "'") {
      final start = i;
      i++;
      while (i < n && source[i] != c && source[i] != '\n') {
        i += source[i] == r'\' ? 2 : 1;
      }
      i = i < n ? i + 1 : n;
      out.write(source.substring(start, i));
    } else {
      out.write(c);
      i++;
    }
  }
  return out.toString();
}

/// The identifiers of the C++ [source], comments left out.
Set<String> identifiers(String source) =>
    RegExp('[A-Za-z_][A-Za-z0-9_]*')
        .allMatches(stripComments(source))
        .map((m) => m[0]!)
        .toSet();

/// The plugins of [expected] whose registration function [source] does not
/// name outside a comment, in the order given.
List<ExpectedPlugin> missingPlugins(
  String source,
  List<ExpectedPlugin> expected,
) {
  final Set<String> names = identifiers(source);
  return [
    for (final p in expected)
      if (!names.contains(p.function)) p,
  ];
}

/// The error for a registrant at [shown] that lacks [missing].
String missingMessage(
  String shown,
  String appFolder,
  List<ExpectedPlugin> missing,
) {
  final String list = missing
      .map((p) => '${p.name} (${p.function})')
      .join(', ');
  final plugins = missing.length == 1 ? 'plugin' : 'plugins';
  return '$shown does not register the $plugins $list. The app would build '
      'and throw MissingPluginException when it calls '
      '${missing.length == 1 ? 'it' : 'them'}.\n'
      'The file is older than the plugins of the app. Write it again: run '
      '`flutter pub get` in $appFolder, and check in the file.\n'
      'To turn this check off: --features=-flutter_registrant_check';
}

/// The value of each `--plugin` argument as an [ExpectedPlugin].
ExpectedPlugin parsePlugin(String value) {
  final int eq = value.indexOf('=');
  if (eq <= 0 || eq == value.length - 1) {
    throw FormatException('--plugin wants <name>=<function>, got "$value"');
  }
  return (name: value.substring(0, eq), function: value.substring(eq + 1));
}

/// Runs the check with [args], writes errors to [err], and returns the exit
/// code: 0 when every plugin is registered (the stamp is written), 1 when one
/// is missing, 2 for wrong arguments.
int run(List<String> args, StringSink err) {
  String? registrant;
  String? shown;
  String? appFolder;
  String? stamp;
  final expected = <ExpectedPlugin>[];
  for (var i = 0; i < args.length; i += 2) {
    if (i + 1 >= args.length) {
      err.writeln('registrant_check: ${args[i]} has no value');
      return 2;
    }
    final String value = args[i + 1];
    switch (args[i]) {
      case '--registrant':
        registrant = value;
      case '--shown':
        shown = value;
      case '--app-folder':
        appFolder = value;
      case '--stamp':
        stamp = value;
      case '--plugin':
        expected.add(parsePlugin(value));
      default:
        err.writeln('registrant_check: unknown argument ${args[i]}');
        return 2;
    }
  }
  if (registrant == null || stamp == null) {
    err.writeln(
      'Usage: registrant_check --registrant <path> --stamp <path> '
      '[--shown <path>] [--app-folder <dir>] [--plugin <name>=<function>]...',
    );
    return 2;
  }
  final List<ExpectedPlugin> missing = missingPlugins(
    File(registrant).readAsStringSync(),
    expected,
  );
  if (missing.isNotEmpty) {
    err.writeln(missingMessage(shown ?? registrant, appFolder ?? '.', missing));
    return 1;
  }
  File(stamp).writeAsStringSync('');
  return 0;
}

void main(List<String> args) {
  exitCode = run(args, stderr);
}
