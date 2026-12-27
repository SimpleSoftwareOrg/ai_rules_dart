// What a `DartFormat` worker remembers between requests: which files it found
// formatted, and what decided it.
//
// A check of a package runs again for every edit, over all its files. What the
// formatter says of one file depends on that file's bytes and on the *setting*:
// the formatter, the SDK, the language version, and every options file, ruleset
// and package record of the staged project. [FormatMemory] keeps the SHA-256 of
// each clean file's bytes with the setting ([formatSetting]) it was clean in.
//
// Bazel sends the digest of every input with a worker request, so a file whose
// digest is the remembered one is not read again. A digest from Bazel is only
// ever compared: what is remembered is the SHA-256 this process computed from
// the very bytes it checked. A file edited while the build runs therefore never
// puts a verdict on bytes nobody checked, and a digest of another function
// (`--digest_function=blake3`) matches nothing: the file is read and hashed.
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:rules_dart_worker/worker_protocol.dart';

import 'project_layout.dart';

/// The most files a [FormatMemory] holds before the least recently used goes.
const int maxRememberedFiles = 50000;

/// One file found formatted: the SHA-256 of its bytes, the setting it was
/// checked in, and the formatter options that applied to it, where known.
typedef _Clean = ({Uint8List content, String? setting, String? options});

/// The files this process found formatted, by staged path, least recently
/// used first. No file's text is kept.
final class FormatMemory {
  FormatMemory({this.maxEntries = maxRememberedFiles});

  final int maxEntries;
  final LinkedHashMap<String, _Clean> _entries =
      LinkedHashMap<String, _Clean>();

  int get length => _entries.length;

  /// Whether the file at [path] was clean with the bytes [content] is the
  /// SHA-256 of, in the same [setting] or with the same [options]. Null says
  /// that the caller does not know, and matches nothing.
  bool isClean(
    String path,
    Uint8List content, {
    String? setting,
    String? options,
  }) {
    final _Clean? entry = _entries[path];
    if (entry == null || !_sameBytes(entry.content, content)) return false;
    final bool same =
        (setting != null && entry.setting == setting) ||
        (options != null && entry.options == options);
    if (!same) return false;
    _entries.remove(path);
    _entries[path] = entry;
    return true;
  }

  /// Remembers that the file at [path] is clean with the bytes [content] is
  /// the SHA-256 of.
  void put(String path, Uint8List content, {String? setting, String? options}) {
    _entries.remove(path);
    if (maxEntries <= 0 || (setting == null && options == null)) return;
    while (_entries.length >= maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    _entries[path] = (content: content, setting: setting, options: options);
  }

  void remove(String path) => _entries.remove(path);
}

/// Names everything but a checked file's own path and bytes that decides what
/// the formatter says of it, or null when something in it has no digest.
///
/// That is [tool] (the formatter, the SDK, the language version), the package
/// records, which file of the project is staged where, and the digest of every
/// input that is not a file being checked: options files, rulesets, the SDK.
/// The inputs that only list the request ([isRequestFile]: the arguments, the
/// layout manifest, the list of files) are left out: what counts of them is
/// named by the other parts, and a new file in the package changes them.
String? formatSetting({
  required List<String> tool,
  required LayoutManifest layout,
  required Map<String, Uint8List> inputs,
  required bool Function(String path) isRequestFile,
}) {
  final Set<String> own = checkedPaths(layout);
  final lines = <String>[
    ...tool,
    'named ${layout.allPackagesNamed}',
    for (final LayoutPackage p in layout.packages)
      'pkg\t${p.name}\t${p.libRoot}\t${p.languageVersion}\t${p.workspace}',
  ];
  for (final (String kind, List<LayoutFile> files) in [
    ('file', layout.files),
    ('options', layout.options),
  ]) {
    for (final f in files) {
      if (own.contains(f.path)) continue;
      if (f.isDirectory || !inputs.containsKey(f.path)) return null;
      lines.add('$kind\t${f.path}\t${f.shortPath}\t${f.ownerWorkspace}');
    }
  }
  final List<String> others = [
    for (final String path in inputs.keys)
      if (!own.contains(path) && !isRequestFile(path)) path,
  ]..sort();
  for (final path in others) {
    final Uint8List digest = inputs[path]!;
    if (digest.isEmpty) return null;
    lines.add('input\t$path\t${latin1.decode(digest)}');
  }
  return latin1.decode(sha256Of(utf8.encode(lines.join('\n'))));
}

bool _sameBytes(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// The 32 bytes of a digest as Bazel sends it (64 hexadecimal digits), or null
/// for anything else: no digest, an empty one, or one of another length.
Uint8List? sentDigest(Uint8List? sent) {
  if (sent == null || sent.length != 64) return null;
  final out = Uint8List(32);
  for (var i = 0; i < 32; i++) {
    final int high = _hexDigit(sent[2 * i]);
    final int low = _hexDigit(sent[2 * i + 1]);
    if (high < 0 || low < 0) return null;
    out[i] = high << 4 | low;
  }
  return out;
}

int _hexDigit(int c) {
  if (c >= 0x30 && c <= 0x39) return c - 0x30;
  if (c >= 0x61 && c <= 0x66) return c - 0x57;
  return -1;
}

/// The digests in [inputs] by the paths the arguments use, of which [output]
/// is one.
///
/// Under `--experimental_output_paths=strip` the arguments say
/// `bazel-out/cfg/...` and so does the sandbox, but a worker request goes on
/// naming its inputs `bazel-out/<configuration>/...`. Two inputs that come to
/// one path with different digests have an empty one: not known.
Map<String, Uint8List> inputsAsNamed(
  Map<String, Uint8List> inputs,
  String output,
) {
  if (!output.startsWith('bazel-out/cfg/')) return inputs;
  final named = <String, Uint8List>{};
  for (final MapEntry(key: path, value: digest) in inputs.entries) {
    final int end = path.startsWith('bazel-out/') ? path.indexOf('/', 10) : -1;
    final name = end < 0 ? path : 'bazel-out/cfg${path.substring(end)}';
    final Uint8List? other = named[name];
    named[name] = other == null || _sameBytes(other, digest)
        ? digest
        : Uint8List(0);
  }
  return named;
}

/// The exec paths of the Dart files [layout]'s project is checked for.
Set<String> checkedPaths(LayoutManifest layout) => {
  for (final LayoutFile f in layout.own)
    if (!f.isDirectory && f.shortPath.endsWith('.dart')) f.path,
};
