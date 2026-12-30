/// The Dart defines of an application, and how the stock tool gets them.
///
/// Bazel compiles an app with its `defines`, its `dart_defines` file and `//flutter:extra_dart_defines`.
/// The stock tool knows none of them, so `flutter_dev` passes them as `--dart-define`s: the stock
/// tool's own compiles (a hot restart, a reload, the web) then see what the app Bazel built saw.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_dev/src/options.dart';

/// The defines the stock tool sets itself, whatever its command line says (`--flavor`, the pubspec's
/// version, `flutter --version`, `flutter config`), and refuses in `--dart-define`.
const Set<String> stockToolDefines = <String>{
  'FLUTTER_APP_FLAVOR',
  'FLUTTER_BUILD_NAME',
  'FLUTTER_BUILD_NUMBER',
  'FLUTTER_VERSION',
  'FLUTTER_CHANNEL',
  'FLUTTER_GIT_URL',
  'FLUTTER_FRAMEWORK_REVISION',
  'FLUTTER_ENGINE_REVISION',
  'FLUTTER_DART_VERSION',
  'FLUTTER_ENABLED_FEATURE_FLAGS',
};

/// The defines an application compiled with, as the `flutter_dev_files` aspect names them.
class AppDefines {
  /// [defines] after the lines of [definesFile] (absolute), the last one of a key winning.
  AppDefines({required this.defines, required this.definesFile});

  /// Its `KEY=VALUE` defines.
  final List<String> defines;

  /// Its `dart_defines` file, one `-DKEY=VALUE` per line, or null.
  final String? definesFile;

  /// The environment it compiled with: the file's lines, then [defines] (the last one wins).
  Map<String, String> environment() {
    final env = <String, String>{};
    final String? file = definesFile;
    if (file != null) {
      for (final String line in File(file).readAsLinesSync()) {
        final String l = line.trim();
        if (l.startsWith('-D')) putDefine(env, l.substring(2));
      }
    }
    for (final String d in defines) {
      putDefine(env, d);
    }
    return env;
  }
}

/// Sets the `KEY=VALUE` [define] in [env]; ignores one without a key.
void putDefine(Map<String, String> env, String define) {
  final int eq = define.indexOf('=');
  if (eq <= 0) return;
  env[define.substring(0, eq)] = define.substring(eq + 1);
}

/// What a stock `run` or `attach` command line says about what the stock tool compiles.
class StockArgs {
  /// Reads [args], the stock arguments after the command.
  factory StockArgs.parse(List<String> args) {
    final defines = <String, String>{};
    final webDefines = <String, String>{};
    String? flavor;
    bool? track;
    var definesFromFile = false;
    String? frontEndOption;
    for (var i = 0; i < args.length; i++) {
      final String a = args[i];
      final String? next = i + 1 < args.length ? args[i + 1] : null;
      // The value of option [name] at [a], given as `name=value` or as the next argument.
      String? valueOf(String name) => a == name
          ? next
          : a.startsWith('$name=')
          ? a.substring(name.length + 1)
          : null;

      if (a == '--track-widget-creation') track = true;
      if (a == '--no-track-widget-creation') track = false;
      if (a.startsWith('--dart-define-from-file')) definesFromFile = true;
      if (a.startsWith('--extra-front-end-options') ||
          a.startsWith('--enable-experiment')) {
        frontEndOption ??= a.split('=').first;
      }
      final String? define = a == '-D'
          ? next
          : a.startsWith('-D')
          ? a.substring(2)
          : valueOf('--dart-define') ?? valueOf('--dart-defines');
      final String? webDefine =
          valueOf('--web-define') ?? valueOf('--web-defines');
      final String? flavorValue = valueOf('--flavor');
      if (define != null) {
        putDefine(defines, define);
      } else if (webDefine != null) {
        putDefine(webDefines, webDefine);
      } else if (flavorValue != null) {
        flavor = flavorValue;
      } else {
        continue;
      }
      if (a == '-D' ||
          a == '--dart-define' ||
          a == '--dart-defines' ||
          a == '--web-define' ||
          a == '--web-defines' ||
          a == '--flavor') {
        i++;
      }
    }
    return StockArgs._(
      defines: defines,
      webDefines: webDefines,
      flavor: flavor,
      trackWidgetCreation: track,
      definesFromFile: definesFromFile,
      frontEndOption: frontEndOption,
    );
  }

  StockArgs._({
    required this.defines,
    required this.webDefines,
    required this.flavor,
    required this.trackWidgetCreation,
    required this.definesFromFile,
    required this.frontEndOption,
  });

  /// The `--dart-define`s (`-D`), the last one of a key winning.
  final Map<String, String> defines;

  /// The `--web-define`s, the last one of a key winning.
  final Map<String, String> webDefines;

  /// `--flavor`, or null.
  final String? flavor;

  /// `--[no-]track-widget-creation`, or null when not given (the stock tool tracks then).
  final bool? trackWidgetCreation;

  /// Whether it reads defines from a file (`--dart-define-from-file`).
  final bool definesFromFile;

  /// The first option that changes how the front end compiles (`--extra-front-end-options`,
  /// `--enable-experiment`), or null.
  final String? frontEndOption;
}

/// The `--dart-define`s that give the stock tool, run with [given], the app's [environment]: one
/// per key, sorted, except the keys the stock tool sets itself and the ones [given] defines, which
/// win as they would over any define. None when [given] reads a defines file, whose entries a
/// `--dart-define` would override.
List<String> appDefineArgs(Map<String, String> environment, StockArgs given) {
  if (given.definesFromFile) return const <String>[];
  final List<String> keys =
      environment.keys
          .where(
            (String k) =>
                !stockToolDefines.contains(k) && !given.defines.containsKey(k),
          )
          .toList()
        ..sort();
  return <String>[for (final k in keys) '--dart-define=$k=${environment[k]}'];
}

/// The options that give the stock tool the version the application compiled with, read from its
/// [versionFile]: the stock tool itself knows only the pubspec's, which it compiles the framework's
/// constants with when it does not start from Bazel's kernel, and refuses these keys in
/// `--dart-define`. They reach its compiler after its own values, and the last one wins. A value
/// with a comma is left out, since the option splits there, and [err] gets a line about it.
List<String> appVersionArgs(String versionFile, StringSink err) {
  final version =
      jsonDecode(File(versionFile).readAsStringSync()) as Map<String, Object?>;
  final args = <String>[];
  for (final (String key, String define) in const <(String, String)>[
    ('build_name', 'FLUTTER_BUILD_NAME'),
    ('build_number', 'FLUTTER_BUILD_NUMBER'),
  ]) {
    if (version[key] case final String value when value.contains(',')) {
      err.writeln(
        "flutter_dev: the stock tool does not get the app's $key, $value: it has a comma.",
      );
    } else if (version[key] case final String value when value.isNotEmpty) {
      args.add('--extra-front-end-options=-D$define=$value');
    }
  }
  return args;
}

/// Tells [err] when the version in [versionFile] is not the [pubspec]'s and the stock tool cannot get
/// it: `flutter attach` has no option for it, and dart2js and dart2wasm
/// (`Options.webReleaseCompiler`) get the pubspec's after every option that `appVersionArgs` could
/// give.
void warnPubspecVersion(
  String versionFile,
  String pubspec,
  StringSink err, {
  required bool attach,
}) {
  final version =
      jsonDecode(File(versionFile).readAsStringSync()) as Map<String, Object?>;
  final Object number = version['build_number'] ?? '';
  final app = '${version['build_name'] ?? ''}${number == '' ? '' : '+$number'}';
  final String stock =
      RegExp(
        r'''^version:[ \t]*["']?([^\s"'#]+)''',
        multiLine: true,
      ).firstMatch(pubspec)?.group(1) ??
      'none';
  if (app.isEmpty || app == stock) return;
  err.writeln(
    attach
        ? "flutter_dev: after a hot reload or restart the app can show the pubspec's version, "
              "$stock, and not the target's, $app: stock `flutter attach` has no option for it."
        : "flutter_dev: the web app shows the pubspec's version, $stock, and not the target's, $app: "
              'the stock tool has no option for it with --profile, --release or --wasm.',
  );
}

/// The `--web-define`s that give the stock tool, run with [given], the web bundle's [webDefines]:
/// one per key, sorted, except the keys [given] already defines, which win.
List<String> appWebDefineArgs(
  Map<String, String> webDefines,
  StockArgs given,
) {
  final List<String> keys =
      webDefines.keys
          .where((String k) => !given.webDefines.containsKey(k))
          .toList()
        ..sort();
  return <String>[for (final k in keys) '--web-define=$k=${webDefines[k]}'];
}

/// The flavor the application compiled with (`FLUTTER_APP_FLAVOR` in [environment]), or null when
/// unset or empty.
String? appFlavorOf(Map<String, String>? environment) {
  final String? flavor = environment?['FLUTTER_APP_FLAVOR'];
  return flavor == null || flavor.isEmpty ? null : flavor;
}

/// Fails with [UsageException] when the user's `--flavor` ([givenFlavor]) disagrees with the
/// built application's [appFlavor] for [label].
void validateFlavor({
  required String? appFlavor,
  required String? givenFlavor,
  required String label,
}) {
  if (givenFlavor == null) return;
  if (givenFlavor.isEmpty) {
    throw UsageException('--flavor needs a value: --flavor=<value>');
  }
  if (appFlavor == null) {
    throw UsageException(
      '--flavor $givenFlavor was given, but $label has no flavor.',
    );
  }
  if (givenFlavor != appFlavor) {
    throw UsageException(
      '--flavor $givenFlavor was given, but $label is built with flavor "$appFlavor".',
    );
  }
}

/// Returns [args] without any `--flavor <value>` or `--flavor=<value>` options.
List<String> stripFlavorArgs(List<String> args) {
  final result = <String>[];
  for (var i = 0; i < args.length; i++) {
    final String a = args[i];
    if (a == '--flavor') {
      if (i + 1 < args.length) i++;
      continue;
    }
    if (a.startsWith('--flavor=')) continue;
    result.add(a);
  }
  return result;
}
