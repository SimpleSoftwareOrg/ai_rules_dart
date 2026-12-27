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
// digest is the remembered one is not read again. For the files checked and
// what they are checked with, that digest is only compared: what is remembered
// is the SHA-256 this process computed from the very bytes it gave the
// formatter. A file saved while the build runs therefore never puts a verdict
// on bytes nobody checked, and a digest of another function
// (`--digest_function=blake3`) matches nothing: the file is read and hashed.
// Only the SDK and this tool are named by Bazel's digest ([formatSetting] says
// why that is enough).
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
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

/// [layout] with the bytes of every file that is not checked, as they are now:
/// the options files and the rulesets they include. Null when one is a
/// directory or cannot be read.
///
/// These bytes name the setting ([formatSetting]) and are staged for the
/// formatter, so a file saved after Bazel looked at it, or after this process
/// did, never decides a verdict that is remembered under other bytes.
LayoutManifest? readBesideChecked(LayoutManifest layout) {
  final Set<String> own = checkedPaths(layout);
  final files = <LayoutFile>[];
  for (final LayoutFile f in layout.files) {
    if (own.contains(f.path)) {
      files.add(f);
      continue;
    }
    if (f.isDirectory) return null;
    final Uint8List bytes;
    try {
      bytes = File(f.path).readAsBytesSync();
    } on FileSystemException {
      return null;
    }
    files.add(
      LayoutFile(f.path, f.shortPath, f.ownerWorkspace, false, bytes: bytes),
    );
  }
  return layout.withFiles(files);
}

/// Names everything but a checked file's own path and bytes that decides what
/// the formatter says of it, or null when something in it is not known.
///
/// - [tool]: the formatter, the SDK's path and version and the language
///   version, all from the arguments this request runs with.
/// - The package records, and where each file is staged, from the [layout] the
///   project is built from; the manifest is read once.
/// - The options files and rulesets, by the SHA-256 of the bytes that are
///   staged ([readBesideChecked]).
/// - The other [inputs], by the digest Bazel sent: the SDK and this tool. They
///   are too large to read for every request (`dart format` alone starts from
///   tens of megabytes), and they do not change during a build: they are files
///   of a fetched repository or the output of an action. An SDK that is a
///   source of the workspace could, so nothing is remembered with one. Not
///   covered is an SDK in a repository on this machine
///   (`local_path_override`), written anew while a build uses it: its path is
///   that of a fetched one.
///
/// The inputs that only list the request ([isRequestFile]: the arguments, the
/// layout manifest, the list of files) are left out: what counts of them is
/// named by the other parts, and a new file in the package changes them.
String? formatSetting({
  required List<String> tool,
  required LayoutManifest layout,
  required Map<String, Uint8List> inputs,
  required bool Function(String path) isRequestFile,
}) {
  if (inputs.isEmpty) return null;
  final Set<String> named = checkedPaths(layout);
  final lines = <String>[
    ...tool,
    'named ${layout.allPackagesNamed}',
    for (final LayoutPackage p in layout.packages)
      'pkg\t${p.name}\t${p.libRoot}\t${p.languageVersion}\t${p.workspace}',
  ];
  for (final LayoutFile f in layout.files) {
    final Uint8List? bytes = f.bytes;
    if (bytes == null) continue;
    named.add(f.path);
    lines.add(
      'file\t${f.path}\t${f.shortPath}\t${f.ownerWorkspace}\t'
      '${base64.encode(sha256Of(bytes))}',
    );
  }
  for (final LayoutFile f in layout.options) {
    lines.add('options\t${f.path}\t${f.shortPath}');
  }
  final List<String> others = [
    for (final String path in inputs.keys)
      if (!named.contains(path) && !isRequestFile(path)) path,
  ]..sort();
  for (final path in others) {
    final Uint8List digest = inputs[path]!;
    if (digest.isEmpty || !_isExternalOrBuilt(path)) return null;
    lines.add('input\t$path\t${latin1.decode(digest)}');
  }
  return latin1.decode(sha256Of(utf8.encode(lines.join('\n'))));
}

/// Whether the exec path [path] is in another repository, fetched or local
/// (`../` with `--experimental_sibling_repository_layout`), or an output, and
/// not a source of the main repository.
bool _isExternalOrBuilt(String path) =>
    path.startsWith('external/') ||
    path.startsWith('../') ||
    path.startsWith('bazel-out/');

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
