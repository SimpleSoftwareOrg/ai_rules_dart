// The gen-kernel wrapper's per-source path work (copied verbatim from
// app_jit_snapshot.dart at main 5c7ee7d04: _stripFsRootPrefix, _normFsPath,
// _hasShadowRisk) against a variant that normalizes the roots once, timed over
// a real source list and the real filesystem roots, in the exec root.
// Usage: dart gkbench.dart <sources-file> <root>...
import 'dart:io';

String _stripFsRootPrefix(String path, List<String> fsRoots) {
  final String slashPath = path.replaceAll(r'\', '/');
  var bestRootLen = -1;
  String? bestRel;
  for (final rawRoot in fsRoots) {
    final String root = rawRoot
        .replaceAll(r'\', '/')
        .replaceFirst(RegExp(r'/+$'), '');
    if (root.isEmpty || root == '.') continue;
    final prefix = '$root/';
    if (slashPath.startsWith(prefix) && root.length > bestRootLen) {
      bestRootLen = root.length;
      bestRel = slashPath.substring(prefix.length);
    }
  }
  return bestRel ?? slashPath.replaceFirst(RegExp(r'^(?:\./)+'), '');
}

String _normFsPath(String path) =>
    path.replaceAll(r'\', '/').replaceFirst(RegExp(r'^(?:\./)+'), '');

bool _hasShadowRisk(List<String> declaredInputSources, List<String> fsRoots) {
  if (declaredInputSources.isEmpty || fsRoots.isEmpty) return false;
  final normRoots = <String>[
    for (final root in fsRoots)
      _normFsPath(root).replaceFirst(RegExp(r'/+$'), ''),
  ];
  for (final srcPath in declaredInputSources) {
    final String normSrc = _normFsPath(srcPath);
    final String normKey = _normFsPath(_stripFsRootPrefix(srcPath, fsRoots));
    if (normKey.isEmpty) return true;
    for (final normRoot in normRoots) {
      final candidate = normRoot == '.' || normRoot.isEmpty
          ? normKey
          : '$normRoot/$normKey';
      if (candidate == normSrc) continue;
      if (File(candidate).existsSync()) return true;
    }
  }
  return false;
}

// Variant: roots trimmed once, no regular expression per path; same stats.
final _dotSlash = RegExp(r'^(?:\./)+');
String _norm2(String p) {
  final s = p.contains(r'\') ? p.replaceAll(r'\', '/') : p;
  return s.startsWith('./') ? s.replaceFirst(_dotSlash, '') : s;
}

bool _hasShadowRisk2(List<String> sources, List<String> fsRoots) {
  if (sources.isEmpty || fsRoots.isEmpty) return false;
  final roots = <String>[];
  for (final r in fsRoots) {
    var root = r.replaceAll(r'\', '/');
    while (root.endsWith('/')) {
      root = root.substring(0, root.length - 1);
    }
    roots.add(root);
  }
  final prefixRoots = [
    for (final r in roots)
      if (r.isNotEmpty && r != '.') r,
  ];
  final normRoots = [for (final r in roots) _norm2(r)];
  for (final srcPath in sources) {
    final slash = srcPath.replaceAll(r'\', '/');
    var best = -1;
    String? rel;
    for (final root in prefixRoots) {
      if (root.length > best &&
          slash.length > root.length &&
          slash.startsWith(root) &&
          slash.codeUnitAt(root.length) == 0x2f) {
        best = root.length;
        rel = slash.substring(root.length + 1);
      }
    }
    final normSrc = _norm2(srcPath);
    final normKey = _norm2(rel ?? _norm2(slash));
    if (normKey.isEmpty) return true;
    for (final normRoot in normRoots) {
      final candidate = normRoot == '.' || normRoot.isEmpty
          ? normKey
          : '$normRoot/$normKey';
      if (candidate == normSrc) continue;
      if (File(candidate).existsSync()) return true;
    }
  }
  return false;
}

void main(List<String> args) {
  final sources = File(args[0])
      .readAsLinesSync()
      .where((l) => l.isNotEmpty)
      .toList();
  final roots = args.sublist(1);
  // The same answer, then the time of each, several rounds.
  final a = _hasShadowRisk(sources, roots), b = _hasShadowRisk2(sources, roots);
  print('sources ${sources.length}, roots ${roots.length}: shadow risk $a / $b');
  if (a != b) exit(1);
  for (var round = 0; round < 5; round++) {
    final s1 = Stopwatch()..start();
    _hasShadowRisk(sources, roots);
    s1.stop();
    final s2 = Stopwatch()..start();
    _hasShadowRisk2(sources, roots);
    s2.stop();
    // The regular-expression part alone (no stat): the keys of every source.
    final s3 = Stopwatch()..start();
    var n = 0;
    for (final p in sources) {
      n += _normFsPath(_stripFsRootPrefix(p, roots)).length + _normFsPath(p).length;
    }
    s3.stop();
    print('round $round: main ${s1.elapsedMicroseconds / 1000} ms, variant ${s2.elapsedMicroseconds / 1000} ms, main keys only ${s3.elapsedMicroseconds / 1000} ms ($n)');
  }
}
