// The `wrap-frameworks` subcommand: an iOS app's build hook libraries as
// frameworks.
//
// A build hook names its libraries only when it runs, so Bazel cannot
// declare one `<name>.framework` per library. This subcommand takes the
// bundle directory of the app's native-assets manifest and writes one tree,
// the app's `Frameworks` directory, with `<name>.framework/<name>` and
// `<name>.framework/Info.plist` for each library, as flutter_tools'
// `copyNativeCodeAssetsIOS` does.

import 'dart:io';
import 'dart:typed_data';

import 'macho_cli.dart';
import 'macho_fat.dart' show isFatMachO, isMachO64;
import 'macho_patch.dart' show PatchOptions, patchMachO;

/// The framework flutter_tools wraps a bundled library in (`frameworkUri`):
/// `.dylib` and a leading `lib` dropped, then only `[A-Za-z0-9_-]` kept. The
/// hook runner names the library in the manifest the same way.
String frameworkNameOf(String fileName) {
  var name = fileName;
  if (name.endsWith('.dylib')) {
    name = name.substring(0, name.length - '.dylib'.length);
    if (name.startsWith('lib')) name = name.substring(3);
  }
  return name.replaceAll(RegExp('[^A-Za-z0-9_-]'), '');
}

/// Runs `wrap-frameworks`:
///
/// ```sh
/// wrap-frameworks --info-plist-template <file> --output-dir <dir>
///     [--code-assets-dir <dir> ...] [--taken <name>=<file> ...]
///     [--allow-non-macho <name> ...]
/// ```
///
/// Each file of each `--code-assets-dir` becomes
/// `<output-dir>/<name>.framework/<name>`, with the install name
/// `@rpath/<name>.framework/<name>` and its platform and lowest OS as built
/// (a build hook built it for the app's), and an Info.plist from the
/// template, whose `{name}` and `{bundle_id_name}` (the name with `-` for
/// `_`) are filled in. A framework name another library takes already
/// (`--taken`, the frameworks the app makes from files) or two files of the
/// directories share fails, naming both.
void runWrapFrameworks(List<String> args) {
  String? templatePath;
  String? outputDir;
  final codeAssetDirs = <String>[];
  final taken = <String, String>{};
  final allowNonMacho = <String>{};
  final flags = FlagCursor(args);
  while (flags.moveNext()) {
    switch (flags.current) {
      case '--info-plist-template':
        templatePath = flags.take('--info-plist-template');
      case '--output-dir':
        outputDir = flags.take('--output-dir');
      case '--code-assets-dir':
        codeAssetDirs.add(flags.take('--code-assets-dir'));
      case '--taken':
        final String value = flags.take('--taken');
        final int eq = value.indexOf('=');
        if (eq <= 0) usageError('--taken expects <name>=<file>, got "$value"');
        taken[value.substring(0, eq)] = value.substring(eq + 1);
      case '--allow-non-macho':
        addCommaParts(allowNonMacho, flags.take('--allow-non-macho'));
      default:
        usageError('wrap-frameworks: unknown argument "${flags.current}"');
    }
  }
  if (templatePath == null || outputDir == null) {
    usageError('wrap-frameworks needs --info-plist-template and --output-dir');
  }
  final String template = File(templatePath).readAsStringSync();
  Directory(outputDir).createSync(recursive: true);
  final made = <String, String>{};
  for (final dir in codeAssetDirs) {
    final List<FileSystemEntity> entries = Directory(dir).listSync()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final entity in entries) {
      final String file = entity.uri.pathSegments
          .where((s) => s.isNotEmpty)
          .last;
      if (!FileSystemEntity.isFileSync(entity.path)) {
        throw FormatException(
          'Code-asset directory "$dir" holds "$file", which is not a file. An '
          'iOS app wraps each library in a framework by its file name, so the '
          'directory must be flat.',
        );
      }
      final String name = frameworkNameOf(file);
      if (name.isEmpty) {
        throw FormatException(
          'Code asset "${entity.path}" has no framework name: "$file" keeps '
          'no letter, digit, "_" or "-". Rename the library.',
        );
      }
      final String? other = taken[name] ?? made[name];
      if (other != null) {
        throw FormatException(
          'Two native libraries would both be embedded as Frameworks/'
          '$name.framework:\n  $other\n  ${entity.path} (a library a build '
          'hook built; the native-assets manifest names its package)\n'
          'An iOS app loads each library from the framework of its name, so '
          'only one of them can ship. Rename one.',
        );
      }
      made[name] = entity.path;
      _wrap(entity.path, name, '$outputDir/$name.framework', allowNonMacho);
      File('$outputDir/$name.framework/Info.plist').writeAsStringSync(
        template
            .replaceAll('{name}', name)
            .replaceAll('{bundle_id_name}', name.replaceAll('_', '-')),
      );
    }
  }
}

/// Writes the library at [srcPath] as the binary of the framework at
/// [frameworkDir], `@rpath/<name>.framework/<name>`, its build version kept.
void _wrap(
  String srcPath,
  String name,
  String frameworkDir,
  Set<String> allowNonMacho,
) {
  Directory(frameworkDir).createSync(recursive: true);
  final destPath = '$frameworkDir/$name';
  final Uint8List bytes = File(srcPath).readAsBytesSync();
  if (!isMachO64(bytes) && !isFatMachO(bytes)) {
    if (isAllowedNonMacho(
      allowNonMacho,
      inputPath: srcPath,
      outputPath: destPath,
    )) {
      File(destPath).writeAsBytesSync(bytes);
      return;
    }
    throw FormatException(
      'Code asset "$srcPath" is not a 64-bit or universal Mach-O library. '
      'Only Mach-O binaries are permitted unless explicitly listed in '
      'allow_non_macho.',
    );
  }
  try {
    File(destPath).writeAsBytesSync(
      patchMachO(
        bytes,
        PatchOptions(installName: '@rpath/$name.framework/$name'),
      ),
    );
  } on FormatException catch (e) {
    throw FormatException(
      'Code asset "$srcPath" ($name.framework): ${e.message}',
    );
  }
}

/// Runs `check-hook-frameworks`, the validation of an iOS app that does not
/// say it embeds the `hook_frameworks` output group:
///
/// ```sh
/// check-hook-frameworks --label <label> --output <stamp>
///     [--code-assets-dir <dir> ...]
/// ```
///
/// Fails, naming the libraries, when a build hook built one: the app would
/// build without it and fail only when the library loads. Otherwise writes
/// the empty `--output` stamp.
void runCheckHookFrameworks(List<String> args) {
  String? label;
  String? output;
  final codeAssetDirs = <String>[];
  final flags = FlagCursor(args);
  while (flags.moveNext()) {
    switch (flags.current) {
      case '--label':
        label = flags.take('--label');
      case '--output':
        output = flags.take('--output');
      case '--code-assets-dir':
        codeAssetDirs.add(flags.take('--code-assets-dir'));
      default:
        usageError(
          'check-hook-frameworks: unknown argument "${flags.current}"',
        );
    }
  }
  if (label == null || output == null) {
    usageError('check-hook-frameworks needs --label and --output');
  }
  final libraries = <String>[
    for (final dir in codeAssetDirs)
      for (final entry in Directory(dir).listSync())
        if (entry is File) entry.uri.pathSegments.last,
  ]..sort();
  if (libraries.isNotEmpty) {
    throw FormatException(
      '$label: build hooks built ${libraries.join(', ')} for this iOS app, '
      'but nothing says the app embeds them, so it would build and then fail '
      'when it loads them. Use flutter_ios_app, which embeds them, or copy '
      "this target's `hook_frameworks` output group to the app root (see "
      'the flutter_ios_native_frameworks_gen docstring) and set '
      '`hook_frameworks_embedded = True` on it.',
    );
  }
  File(output).writeAsStringSync('');
}
