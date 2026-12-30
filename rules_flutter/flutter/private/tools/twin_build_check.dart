/// Compares two builds of one debug Flutter module (`.koutline` and `.kmod`)
/// byte for byte, writing a deterministic stamp when equal.
library;

import 'dart:io';

String _long(String p) {
  if (!Platform.isWindows || p.startsWith(r'\\?\')) return p;
  final String abs = File(p).absolute.path;
  if (abs.length < 240) return p;
  return abs.startsWith(r'\\') ? r'\\?\UNC\' + abs.substring(2) : r'\\?\' + abs;
}

Map<String, File>? _listFiles(String dir) {
  final root = Directory(_long(dir));
  if (!root.existsSync()) return null;
  final String sep = Platform.pathSeparator;
  final String prefix = root.path.endsWith(sep)
      ? root.path
      : '${root.path}$sep';
  final out = <String, File>{};
  // followLinks defaults to true, which Bazel's sandboxed tree artifacts need.
  for (final FileSystemEntity e in root.listSync(recursive: true)) {
    if (e is Directory) continue;
    if (e is! File) return null;
    out[e.path.substring(prefix.length).replaceAll(sep, '/')] = e;
  }
  return out;
}

/// Returns null when [a] and [b] hold identical files, else the difference.
String? compareDirectories(String a, String b) {
  final Map<String, File>? fa = _listFiles(a);
  final Map<String, File>? fb = _listFiles(b);
  if (fa == null || fb == null) return 'cannot read ${fa == null ? a : b}';
  final List<String> names = (fa.keys.toSet()..addAll(fb.keys)).toList()
    ..sort();
  for (final name in names) {
    final File? x = fa[name];
    final File? y = fb[name];
    if (x == null || y == null) return 'missing $name';
    if (x.lengthSync() != y.lengthSync()) return 'different size: $name';
    final List<int> bx = x.readAsBytesSync();
    final List<int> by = y.readAsBytesSync();
    for (var i = 0; i < bx.length; i++) {
      if (bx[i] != by[i]) return 'different bytes: $name';
    }
  }
  return null;
}

/// Runs the CLI check and returns its exit code.
int runTwinBuildCheck(List<String> args, StringSink err) {
  final opts = <String, String>{};
  for (var i = 0; i < args.length; i += 2) {
    if (i + 1 >= args.length) return 2;
    opts[args[i]] = args[i + 1];
  }
  const need = [
    '--first-outline',
    '--second-outline',
    '--first-kmod',
    '--second-kmod',
    '--stamp',
    '--message',
  ];
  if (!need.every(opts.containsKey)) {
    err.writeln('Usage: twin_build_check ${need.join(' <v> ')} <v>');
    return 2;
  }
  final String? diff =
      compareDirectories(opts[need[0]]!, opts[need[1]]!) ??
      compareDirectories(opts[need[2]]!, opts[need[3]]!);
  if (diff != null) {
    err.writeln('${opts['--message']}\nFirst difference: $diff.');
    return 1;
  }
  File(_long(opts['--stamp']!)).writeAsStringSync('ok\n');
  return 0;
}

void main(List<String> args) => exit(runTwinBuildCheck(args, stderr));
