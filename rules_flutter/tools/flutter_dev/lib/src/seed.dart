/// Starts the stock tool's compiler from the debug kernel Bazel built (`--initialize-from-dill`),
/// so its first compile is incremental instead of the whole program again.
///
/// The stock frontend server keeps every library of a starting kernel whose file it can match and
/// whose text it holds unchanged, and recompiles the rest (see `kernel_seed.dart`). The kept
/// libraries keep what they compiled to, so the seed is only offered when the stock compile would
/// produce the same: the same widget tracking, the same front-end options, and the same defines.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_dev/src/defines.dart';
import 'package:flutter_dev/src/kernel_seed.dart';
import 'package:path/path.dart' as p;

export 'package:flutter_dev/src/kernel_seed.dart'
    show registrantLookupLibrary, seedUriMap, stockFileUri;

/// The debug kernel of an application, as the `flutter_dev_files` aspect describes it.
class SeedKernel {
  /// A kernel at [path] (absolute).
  SeedKernel({required this.path, required this.trackWidgetCreation});

  /// The kernel file.
  final String path;

  /// Whether it was compiled with `--track-widget-creation`.
  final bool trackWidgetCreation;
}

/// Why the stock tool, run with [args], would not compile the libraries of a kernel as they are,
/// or null when it would: the kernel was compiled with [trackWidgetCreation] and [environment]
/// (`AppDefines.environment`). The defines the stock tool sets itself ([stockToolDefines]) keep
/// the kernel's values: the libraries of `package:flutter` that read them keep the values the
/// Bazel build gave them, as in the app Bazel installed. An explicit `--flavor` is compared.
String? seedMismatch(
  List<String> args, {
  required bool trackWidgetCreation,
  required Map<String, String> environment,
}) {
  final given = StockArgs.parse(args);
  if (given.definesFromFile) {
    return 'it reads defines from a file (--dart-define-from-file)';
  }
  if (given.frontEndOption case final String option) {
    return 'it compiles with front-end options of its own ($option)';
  }
  final stock = <String, String>{
    ...given.defines,
    if (given.flavor case final String flavor) 'FLUTTER_APP_FLAVOR': flavor,
  };
  final bool? track = given.trackWidgetCreation;
  if ((track ?? true) != trackWidgetCreation) {
    return trackWidgetCreation
        ? 'Bazel compiled the app with widget tracking and the stock tool runs without it'
        : 'Bazel compiled the app without widget tracking (track_widget_creation = False)';
  }
  final differ = <String>[];
  for (final key in <String>{...environment.keys, ...stock.keys}) {
    // The stock tool sets these itself; an explicit --flavor is compared.
    if (stockToolDefines.contains(key) && !stock.containsKey(key)) continue;
    if (environment[key] != stock[key]) differ.add(key);
  }
  if (differ.isEmpty) return null;
  differ.sort();
  return 'its defines differ from the ones Bazel compiled the app with (${differ.join(', ')})';
}

/// Marks the start of a build: writes `build_start` in [dir] and returns its modification time.
///
/// The time comes from the file system that holds the sources, so [writeSeed] compares their
/// modification times with a time of the same clock and resolution.
DateTime markBuildStart(String dir) {
  Directory(dir).createSync(recursive: true);
  final marker = File('$dir/build_start')..writeAsStringSync('$pid');
  return marker.lastModifiedSync();
}

/// A Dart source below `lib/` of the packages in [workspace] that [config] names, or [entry], that is
/// not older than [buildStart]; null when there is none. Links lead to what Bazel generated.
String? sourceSince(
  DateTime buildStart, {
  required Map<String, Object?> config,
  required String workspace,
  String? entry,
}) {
  bool changed(String path) =>
      !FileSystemEntity.isLinkSync(path) &&
      !File(path).statSync().modified.isBefore(buildStart);

  if (entry != null && changed(entry)) {
    return p.relative(entry, from: workspace);
  }
  for (final package in config['packages']! as List<Object?>) {
    final Uri root = Uri.parse(
      (package! as Map<String, Object?>)['rootUri']! as String,
    );
    if (!root.isScheme('file')) continue;
    final String path = p.normalize(root.toFilePath());
    if (path != p.normalize(workspace) && !p.isWithin(workspace, path)) {
      continue;
    }
    final lib = Directory(p.join(path, 'lib'));
    if (!lib.existsSync()) continue;
    try {
      for (final FileSystemEntity file in lib.listSync(
        recursive: true,
        followLinks: false,
      )) {
        if (file.path.endsWith('.dart') && changed(file.path)) {
          return p.relative(file.path, from: workspace);
        }
      }
    } on FileSystemException {
      // A folder that somebody deletes at this moment is a change too.
      return p.relative(lib.path, from: workspace);
    }
  }
  return null;
}

/// Writes the seed of [kernel] to `<dir>/seed.dill`, or keeps the one there when it was written
/// from the same kernel file with the same [stockConfig]; returns its path and what was written.
///
/// A file gets its text in the seed only when it is older than [buildStart]: Bazel compiled what
/// the seed then holds. A newer file keeps the text the kernel has of it when that is still the
/// file's: Bazel fetches the Flutter SDK's packages during the first build. Any other newer file,
/// and the registrant lookup library, get none, so the stock compiler recompiles them. A seed with
/// such a newer file is written again the next time, when the file may be older than the build: a
/// kernel without source text (`embed_sources=false`) says nothing about the file.
({String path, SeedStats? stats}) writeSeed({
  required SeedKernel kernel,
  required String dir,
  required Map<String, Object?> bazelConfig,
  required Map<String, Object?> stockConfig,
  required DateTime buildStart,
}) {
  final seed = '$dir/seed.dill';
  final stamp = File('$dir/seed.json');
  final FileStat stat = File(kernel.path).statSync();
  final String key = jsonEncode(<String, Object?>{
    'version': 3,
    'kernel': kernel.path,
    'size': stat.size,
    'modified': stat.modified.microsecondsSinceEpoch,
    'config': stockConfig,
  });
  if (File(seed).existsSync() &&
      stamp.existsSync() &&
      stamp.readAsStringSync() == key) {
    return (path: seed, stats: null);
  }
  if (stamp.existsSync()) stamp.deleteSync();
  Directory(dir).createSync(recursive: true);
  final String? registrant = stockFileUri(stockConfig, registrantLookupLibrary);
  var complete = true;
  final SeedStats stats = writeKernelSeed(
    kernel.path,
    seed,
    mapUri: seedUriMap(bazelConfig, stockConfig),
    dropSource: (String uri, Uint8List text) {
      if (!uri.startsWith('file:')) return false;
      if (uri == registrant) return true;
      final file = File.fromUri(Uri.parse(uri));
      final FileStat s = file.statSync();
      final bool drop =
          s.type != FileSystemEntityType.notFound &&
          !s.modified.isBefore(buildStart) &&
          !_same(file.readAsBytesSync(), text);
      if (drop) complete = false;
      return drop;
    },
    sourceOf: (String uri) {
      if (!uri.startsWith('file:') || uri == registrant) return null;
      final file = File.fromUri(Uri.parse(uri));
      final FileStat s = file.statSync();
      if (s.type == FileSystemEntityType.notFound ||
          !s.modified.isBefore(buildStart)) {
        return null;
      }
      final Uint8List bytes = file.readAsBytesSync();
      return bytes;
    },
  );
  if (complete) stamp.writeAsStringSync(key);
  return (path: seed, stats: stats);
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
