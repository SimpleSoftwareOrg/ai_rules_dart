/// Cross-platform Flutter application bundler.
///
/// Takes a JSON config describing the bundle layout and copies files accordingly.
/// Used by macOS, Linux, and Windows bundle rules to avoid platform-specific
/// shell scripts.
///
/// Config JSON schema:
/// {
///   "output_dir": "/path/to/output",
///   "copies": [
///     {"src": "/path/to/src", "dst": "relative/path/in/output", "executable": false},
///     ...
///   ],
///   "copy_dirs": [
///     {"src": "/path/to/dir", "dst": "relative/path/in/output",
///      "exclude": ["*.deps"], "label": "//pkg:target"},
///     ...
///   ],
///   "labels": {"relative/path/in/output": "//pkg:target"},
///   "case_insensitive": false,
///   "extracts": [
///     {"src": "/path/to/dir/file.json", "dst": "declared/output/path"},
///     ...
///   ],
///   "symlinks": [
///     {"target": "relative/target", "link": "relative/link/path"},
///     ...
///   ],
///   "write_files": [
///     {"path": "relative/path", "content": "file content", "executable": true},
///     ...
///   ]
/// }
library;

import 'dart:convert';
import 'dart:io';

import 'chmod.dart' as chmodlib;
import 'copy_file.dart';

Future<void> main(List<String> args) async {
  if (args.length != 2 || args[0] != '--config') {
    stderr.writeln('Usage: bundle_app.dart --config <config.json>');
    exit(1);
  }

  final config =
      json.decode(File(args[1]).readAsStringSync()) as Map<String, Object?>;
  final outputDir = config['output_dir']! as String;
  final bool caseInsensitive = (config['case_insensitive'] as bool?) ?? false;
  final Map<String, Object?> labels =
      (config['labels'] as Map<String, Object?>?) ?? const <String, Object?>{};
  final written = <String, String>{};

  // Ensure output directory exists.
  Directory(outputDir).createSync(recursive: true);

  // Process file copies.
  final List<Object?> copies =
      (config['copies'] as List<Object?>?) ?? const <Object?>[];
  for (final raw in copies) {
    final copy = raw! as Map<String, Object?>;
    final src = copy['src']! as String;
    final String dstRel = _normalizeRelPath(copy['dst']! as String);
    final String source =
        (copy['label'] as String?) ?? (labels[dstRel] as String?) ?? src;
    _recordPath(written, dstRel, source, caseInsensitive: caseInsensitive);
    final dst = '$outputDir/$dstRel';
    final Directory dstDir = File(dst).parent;
    if (!dstDir.existsSync()) dstDir.createSync(recursive: true);
    copyFollowingLinks(src, dst);
    final bool executable = (copy['executable'] as bool?) ?? false;
    if (!Platform.isWindows && (executable || _isExecutable(src))) {
      chmodlib.chmodFile(dst, 0x1ed);
    }
  }

  // Process directory copies.
  final List<Object?> copyDirs =
      (config['copy_dirs'] as List<Object?>?) ?? const <Object?>[];
  for (final raw in copyDirs) {
    final copy = raw! as Map<String, Object?>;
    final src = copy['src']! as String;
    final String dstRel = _normalizeRelPath(copy['dst']! as String);
    final String source = (copy['label'] as String?) ?? src;
    final dst = dstRel == '.' ? outputDir : '$outputDir/$dstRel';
    final List<String> exclude =
        ((copy['exclude'] as List<Object?>?) ?? const <Object?>[])
            .cast<String>()
            .toList();
    _copyDirectory(
      Directory(src),
      Directory(dst),
      dstRel,
      exclude,
      written,
      source,
      caseInsensitive: caseInsensitive,
    );
  }

  // Process extracts: lift one file out of a copied tree to a path the build
  // declared for it. Separate from `copies` because the destination is a
  // declared output of its own — an execroot-relative path, which resolves
  // because the action runs at the execroot — rather than a place inside the
  // bundle.
  final List<Object?> extracts =
      (config['extracts'] as List<Object?>?) ?? const <Object?>[];
  for (final raw in extracts) {
    final extract = raw! as Map<String, Object?>;
    final src = extract['src']! as String;
    final dst = extract['dst']! as String;
    if (!File(src).existsSync()) {
      // The build declared this output, so producing nothing would fail the
      // action anyway — but with Bazel's generic "not all outputs were
      // created" rather than the name of the file that was missing.
      throw FileSystemException('extract source not found', src);
    }
    File(dst).parent.createSync(recursive: true);
    File(src).copySync(dst);
  }

  // Process symlinks.
  final List<Object?> symlinks =
      (config['symlinks'] as List<Object?>?) ?? const <Object?>[];
  for (final raw in symlinks) {
    final sym = raw! as Map<String, Object?>;
    final target = sym['target']! as String;
    final String linkRel = _normalizeRelPath(sym['link']! as String);
    _recordPath(
      written,
      linkRel,
      'symlink:$linkRel',
      caseInsensitive: caseInsensitive,
    );
    final link = '$outputDir/$linkRel';
    final Directory linkDir = File(link).parent;
    if (!linkDir.existsSync()) linkDir.createSync(recursive: true);
    Link(link).createSync(target);
  }

  // Process write_files.
  final List<Object?> writeFiles =
      (config['write_files'] as List<Object?>?) ?? const <Object?>[];
  for (final raw in writeFiles) {
    final wf = raw! as Map<String, Object?>;
    final String relPath = _normalizeRelPath(wf['path']! as String);
    _recordPath(
      written,
      relPath,
      'write_file:$relPath',
      caseInsensitive: caseInsensitive,
    );
    final path = '$outputDir/$relPath';
    final content = wf['content']! as String;
    final bool executable = (wf['executable'] as bool?) ?? false;
    final file = File(path);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(content);
    if (executable && !Platform.isWindows) {
      chmodlib.chmodFile(path, 0x1ed);
    }
  }
}

bool _isExecutable(String path) => (File(path).statSync().mode & 0x49) != 0;

String _normalizeRelPath(String raw) {
  final parts = <String>[
    for (final String seg in raw.split('/'))
      if (seg.isNotEmpty && seg != '.') seg,
  ];
  return parts.isEmpty ? '.' : parts.join('/');
}

String _joinRelPath(String dirDst, String name) {
  if (dirDst.isEmpty || dirDst == '.') return name;
  return '$dirDst/$name';
}

void _recordPath(
  Map<String, String> written,
  String relPath,
  String source, {
  required bool caseInsensitive,
}) {
  final String key = caseInsensitive ? relPath.toLowerCase() : relPath;
  final String? existing = written[key];
  if (existing != null) {
    throw FileSystemException(
      'Bundle path conflict at $relPath: $existing and $source both map to it.',
      relPath,
    );
  }
  written[key] = source;
}

void _copyDirectory(
  Directory src,
  Directory dst,
  String dirDst,
  List<String> exclude,
  Map<String, String> written,
  String source, {
  required bool caseInsensitive,
}) {
  dst.createSync(recursive: true);
  final List<FileSystemEntity> entities = src.listSync()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final entity in entities) {
    final String name = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
    if (_excluded(name, exclude)) continue;
    final dstPath = '${dst.path}/$name';
    final String relPath = _joinRelPath(dirDst, name);
    if (entity is File) {
      _recordPath(written, relPath, source, caseInsensitive: caseInsensitive);
      copyFollowingLinks(entity.path, dstPath);
      if (!Platform.isWindows && _isExecutable(entity.path)) {
        chmodlib.chmodFile(dstPath, 0x1ed);
      }
    } else if (entity is Directory) {
      _copyDirectory(
        entity,
        Directory(dstPath),
        relPath,
        exclude,
        written,
        source,
        caseInsensitive: caseInsensitive,
      );
    } else if (entity is Link) {
      _recordPath(written, relPath, source, caseInsensitive: caseInsensitive);
      Link(dstPath).createSync(entity.targetSync());
    }
  }
}

/// Whether [name] matches any entry of [exclude].
///
/// Two forms only: an exact basename, or a `*.<suffix>` extension pattern.
/// Anything else throws rather than quietly matching nothing — a pattern that
/// silently never fires would let the file it was meant to keep out of the
/// bundle ship anyway, which is the failure this list exists to prevent.
bool _excluded(String name, List<String> exclude) {
  for (final pattern in exclude) {
    // The suffix is checked for wildcards BEFORE it is used. Testing only the
    // `*.` prefix would let `*.info.*` through the extension branch, where it
    // matches nothing and reports nothing — the exact silence this validation
    // exists to prevent, reintroduced by the validation's own shortcut.
    final String? suffix = pattern.startsWith('*.')
        ? pattern.substring(1)
        : null;
    final String rest = suffix ?? pattern;
    if (rest.contains('*') || rest.contains('?')) {
      throw ArgumentError.value(
        pattern,
        'exclude',
        'only an exact basename or a `*.<suffix>` pattern is supported',
      );
    }
    if (suffix != null ? name.endsWith(suffix) : name == pattern) return true;
  }
  return false;
}
