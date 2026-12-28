// What a module's compile read of the Dart environment, and the per-flavour
// fix-up of a module compiled without it.
//
// The front end evaluates `String.fromEnvironment`, `int.fromEnvironment`,
// `bool.fromEnvironment` and `bool.hasEnvironment` where a library compiles,
// against the environment of the compile, and the VM target reads
// `dart.vm.product` from it. Every such read goes through the map the compile
// was given: [RecordingDefines] is that map, and records each key read and
// the value the compile saw. Any other use of the map (its keys, its length,
// a copy of it) records that the compile read all of it.
//
// A debug application compiles its modules once without its environment and
// then, per flavour, fixes each module up ([fixupReason]): a module whose
// compile read no key the flavour gives another value, and which used nothing
// of a dependency the flavour compiled again that changed, is the same bytes
// in the flavour, and is copied ([copyShared]); any other module compiles
// again with the flavour's environment, as it would without sharing.
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

/// The environment of one compile, recording what the compile reads of it
/// while [armed].
class RecordingDefines extends MapBase<String, String> {
  RecordingDefines(Map<String, String> defines) : _defines = Map.of(defines);

  final Map<String, String> _defines;

  /// Whether reads are recorded: only while the front end compiles.
  bool armed = false;

  /// Keys whose reads are not recorded, because the reader records them
  /// itself, only where they matter (see [record] and `_ProductRecording`).
  final Set<String> exempt = {};

  /// Records that the compile read [key], as a read of it would.
  void record(String key) {
    if (armed) read[key] = _defines[key];
  }

  /// Each key read, with the value the compile saw (null: not defined).
  final Map<String, String?> read = {};

  /// Keys read directly by Dart code (through [operator []] or [containsKey],
  /// excluding internal target-lowering calls to [record] such as `await for`).
  final Set<String> codeRead = {};

  /// Whether the compile used the map otherwise than by key.
  bool all = false;

  @override
  String? operator [](Object? key) {
    final String? value = _defines[key];
    if (armed && !exempt.contains(key)) {
      if (key is String) {
        read[key] = value;
        codeRead.add(key);
      } else {
        all = true;
      }
    }
    return value;
  }

  @override
  bool containsKey(Object? key) {
    if (armed && !exempt.contains(key)) {
      if (key is String) {
        read[key] = _defines[key];
        codeRead.add(key);
      } else {
        all = true;
      }
    }
    return _defines.containsKey(key);
  }

  @override
  Iterable<String> get keys {
    if (armed) all = true;
    return _defines.keys;
  }

  @override
  int get length {
    if (armed) all = true;
    return _defines.length;
  }

  @override
  bool get isEmpty {
    if (armed) all = true;
    return _defines.isEmpty;
  }

  @override
  bool get isNotEmpty => !isEmpty;

  @override
  void operator []=(String key, String value) {
    if (armed) all = true;
    _defines[key] = value;
  }

  @override
  String? remove(Object? key) {
    if (armed) all = true;
    return _defines.remove(key);
  }

  @override
  void clear() {
    if (armed) all = true;
    _defines.clear();
  }
}

/// What the compiles of one request read of the environment: the union of
/// every compile's reads, and, for a module the worker keeps, of the reads of
/// the compiles whose libraries it reuses.
class EnvReads {
  final Map<String, String?> read = {};
  final Set<String> codeRead = {};
  bool all = false;

  void add(EnvReads other) {
    read.addAll(other.read);
    codeRead.addAll(other.codeRead);
    all |= other.all;
  }

  void addRecorded(RecordingDefines defines) {
    read.addAll(defines.read);
    codeRead.addAll(defines.codeRead);
    all |= defines.all;
  }

  /// Writes the record `--output-env-record` names: a JSON object with
  /// `version` ([envRecordVersion]), `all` and `read`, each key read with its
  /// value, null for none; with `exports`, when the module has no library
  /// digests; and with `uses`: by the outline of a dependency module whose
  /// library digests are no inputs, the import URI of each of its libraries
  /// the compile used, but for one the module only exports, through which no
  /// flavour changes it. The compile used all of such a module that has no
  /// entry. With [unused]: the inputs the module's unused-inputs list does not
  /// name, though no flavour changes the module through them.
  void write(
    String path, {
    ModuleExports? exports,
    Map<String, Set<String>> uses = const {},
    List<String> unused = const [],
  }) {
    final List<String> keys = read.keys.toList()..sort();
    File(path).writeAsStringSync(
      '${jsonEncode({
        'version': envRecordVersion,
        'all': all,
        'read': {for (final String key in keys) key: read[key]},
        'exports': ?exports,
        if (uses.isNotEmpty) 'uses': {for (final String outline in uses.keys.toList()..sort()) outline: uses[outline]!.toList()..sort()},
        if (unused.isNotEmpty) 'unused': unused,
      })}\n',
    );
  }
}

/// The format of the record of the environment. A change of what a field
/// means changes it: a fix-up copies only by a record of this format.
const envRecordVersion = 1;

/// A record [EnvReads.write] wrote.
typedef _EnvRecord = ({
  bool all,
  Map<String, Object?> read,
  Map<String, Object?>? exports,
  Map<String, Object?> uses,
  Iterable<String> unused,
});

/// The record at [path], or null when it is not one of this format: cut,
/// changed, or of another compiler.
_EnvRecord? _envRecordOf(String path) => switch (_jsonOf(
  utf8.decode(File(path).readAsBytesSync(), allowMalformed: true),
)) {
  {
        'version': envRecordVersion,
        'all': final bool all,
        'read': final Map<String, Object?> read,
      } &&
      final Map<String, Object?> record =>
    switch ((record['exports'], record['uses'], record['unused'])) {
      (
        final Map<String, Object?>? exports,
        final Map<String, Object?>? uses,
        final List<Object?>? unused,
      ) =>
        (
          all: all,
          read: read,
          exports: exports,
          uses: uses ?? const {},
          unused: unused?.whereType<String>() ?? const [],
        ),
      _ => null,
    },
  _ => null,
};

/// The value of the JSON [text], null when it is none.
Object? _jsonOf(String text) {
  try {
    return jsonDecode(text);
  } on FormatException {
    return null;
  }
}

/// What a module that writes no library digests gives its dependants: the
/// digest of each of its libraries by import URI, and one of the rest
/// ([otherExports]).
typedef ModuleExports = Map<String, String>;

/// The key in [ModuleExports] of what counts for every dependant: the names
/// and extensions the libraries export, and the sources left out. A flavour
/// changes none of them, as a name does not depend on the environment.
const otherExports = '';

/// The marker of a module the flavour compiled again: [fixupSame] when it
/// has the [same] bytes, else [fixupCompiled] and, on a second line, the
/// keys of [exports] that differ from the shared compile's. The line is
/// missing when either compile has no exports to compare.
String fixupMarkerText(
  FixupOf of, {
  required bool same,
  required ModuleExports? exports,
}) {
  if (same) return '$fixupSame\n';
  final Map<String, Object?>? shared = _envRecordOf(of.envRecord)?.exports;
  if (shared == null || exports == null) return '$fixupCompiled\n';
  final Set<String> changed = {
    for (final String key in shared.keys.followedBy(exports.keys))
      if (shared[key] != exports[key]) key,
  };
  return '$fixupCompiled\n${jsonEncode(changed.toList()..sort())}\n';
}

/// What of the libraries [used] of a dependency module the flavour changed,
/// after the second line of the module's marker, [changes]; null for
/// nothing, and the whole module when either is not known.
String? _changedOf(Object? used, String? changes) =>
    switch ((used, changes == null ? null : _jsonOf(changes))) {
      (final List<Object?> used, final List<Object?> changed)
          when !changed.contains(otherExports) &&
              used.followedBy(changed).every((library) => library is String) =>
        used.where(changed.contains).map((library) => '$library').firstOrNull,
      _ => 'the whole module',
    };

/// Returns an error message when [reads] accessed any Dart environment key via
/// code outside [allowedKeys], or `null` when all reads are permitted.
String? envKeysError(
  EnvReads reads,
  Set<String> allowedKeys, {
  String targetLabel = '',
}) {
  final prefix = targetLabel.isNotEmpty
      ? 'module_compiler: $targetLabel: '
      : 'module_compiler: ';
  if (reads.all) {
    final List<String> allowed = allowedKeys.toList()..sort();
    return '${prefix}compiled module read the whole Dart environment, '
        'but env_keys restricts it to [${allowed.join(', ')}]; '
        'set env_keys = ["*"].';
  }
  final List<String> missing = [
    for (final String key in reads.codeRead)
      if (!allowedKeys.contains(key)) key,
  ]..sort();
  if (missing.isEmpty) return null;
  final List<String> allowed = allowedKeys.toList()..sort();
  final String joined = missing.map((String k) => "'$k'").join(', ');
  return '${prefix}module read undeclared Dart environment key(s) $joined '
      '(declared env_keys: [${allowed.join(', ')}]); '
      'add them to env_keys or set env_keys = ["*"].';
}

/// What a flavour's fix-up of a module is given of the module's shared
/// compile (`--fixup-of`).
typedef FixupOf = ({
  String kmod,
  String outline,
  String excluded,
  String unused,
  String envRecord,
  String? digests,
});

/// One dependency module of a fix-up (`--fixup-dep`): its outline in the
/// flavour, the flavour's marker of it, and its shared outline.
typedef FixupDep = ({String outline, String marker, String sharedOutline});

/// The marker of a module the flavour copied from the shared compile.
const fixupCopied = 'copied';

/// The marker of a module the flavour compiled again, to the shared bytes.
const fixupSame = 'compiled-same';

/// The marker of a module the flavour compiled again, to other bytes.
const fixupCompiled = 'compiled';

/// Why a flavour compiles its module again, or null when the shared module
/// is the flavour's own, byte for byte.
///
/// [defines] is the flavour's environment, [inputModules] the dependency
/// outlines of the flavour's compile, [inputLibraryDigests] the digest
/// directory of each that has them, and [sharedDigests] the shared digest
/// directory of each of those, by its outline in the flavour.
///
/// A record or a marker that is damaged, or of another compiler, is a reason
/// too, and [warn] is told: the flavour then has its module all the same.
String? fixupReason(
  FixupOf of,
  List<FixupDep> deps,
  Map<String, String> sharedDigests,
  Map<String, String> defines,
  List<String> inputModules,
  Map<String, String> inputLibraryDigests, {
  required void Function(String text) warn,
}) {
  String unknown(String path) {
    final text =
        '$path is damaged or of another compiler: the module compiles again';
    warn(text);
    return 'unknown: $text';
  }

  final _EnvRecord? record = _envRecordOf(of.envRecord);
  if (record == null) return unknown(of.envRecord);
  // For certainty: no program is known whose compile reads it all.
  if (record.all) return 'env: the shared compile read the whole environment';
  for (final MapEntry(:String key, :Object? value) in record.read.entries) {
    if (defines[key] != value) {
      return 'env: the module reads $key, which the flavour sets otherwise';
    }
  }
  final Set<String> dirs = inputModules.toSet();
  final Set<String> mapped = {for (final FixupDep dep in deps) dep.outline};
  if (deps.length != mapped.length ||
      mapped.length != dirs.length ||
      !dirs.containsAll(mapped)) {
    throw const FormatException(
      '--fixup-dep names each --input-kmod of the request once.',
    );
  }
  // A library is left out for what its directives name, and a flavour changes
  // constants only: the record says more than the list, which is empty when
  // the module leaves a library out.
  final unused = <String>{
    ...File(of.unused).readAsLinesSync(),
    ...record.unused,
  };
  for (final dep in deps) {
    final List<String> lines = const LineSplitter().convert(
      utf8.decode(File(dep.marker).readAsBytesSync(), allowMalformed: true),
    );
    final String? marker = lines.firstOrNull;
    // The flavour's outputs are the shared ones, byte for byte.
    if (marker == fixupCopied || marker == fixupSame) continue;
    if (marker != fixupCompiled) return unknown(dep.marker);
    // The dependency compiled again in the flavour. The shared compile used
    // its outline unless the unused-inputs list names it.
    if (!unused.contains(dep.sharedOutline)) {
      final String? changed = _changedOf(
        record.uses[dep.sharedOutline],
        lines.elementAtOrNull(1),
      );
      if (changed == null) continue;
      return 'dep: the module used $changed of ${dep.sharedOutline}, which '
          'the flavour compiled again';
    }
    final String? flavour = inputLibraryDigests[dep.outline];
    if (flavour == null) continue;
    final String shared =
        sharedDigests[dep.outline] ??
        (throw FormatException(
          '--fixup-dep-digests names no shared digests of ${dep.outline}.',
        ));
    for (final String file in digestFiles(shared)) {
      if (unused.contains('$shared/$file')) continue;
      final source = File(longPath('$shared/$file'));
      final target = File(longPath('$flavour/$file'));
      if (!target.existsSync() ||
          !_sameBytes(source.readAsBytesSync(), target.readAsBytesSync())) {
        return 'dep: the module used $shared/$file, which the flavour '
            'changed';
      }
    }
  }
  return null;
}

/// The spelling of [path] that Windows accepts past `MAX_PATH` (260
/// characters): absolute (against [cwd]), with `\` separators, no `.` or `..`
/// segment and no repeated separator, behind `\\?\` (`\\?\UNC\` for a
/// network share). A path already in that form is returned as it is.
///
/// A module's library digests mirror its packages' directories under the
/// output tree, so a listing of them passes 260 characters easily and then
/// fails with "The system cannot find the path specified".
String windowsLongPath(String path, {required String cwd}) {
  if (path.startsWith(r'\\?\')) return path;
  String native = path.replaceAll('/', r'\');
  final bool drive = RegExp(r'^[A-Za-z]:\\').hasMatch(native);
  final bool unc = native.startsWith(r'\\');
  if (!drive && !unc) {
    final String base = cwd.replaceAll('/', r'\');
    native = native.startsWith(r'\')
        ? base.substring(0, 2) + native
        : '$base\\$native';
  }
  final out = <String>[];
  for (final String part in native.split(r'\')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      // Never above the drive (`C:`) or the share (`server`, `share`).
      if (out.length > (unc ? 2 : 1)) out.removeLast();
      continue;
    }
    out.add(part);
  }
  final String joined = out.join(r'\');
  return unc
      ? r'\\?\UNC\' + joined
      : r'\\?\' + joined + (out.length == 1 ? r'\' : '');
}

/// [path] as a file operation of the fix-up spells it: its [windowsLongPath]
/// on Windows, [path] itself elsewhere.
String longPath(String path) => Platform.isWindows
    ? windowsLongPath(path, cwd: Directory.current.path)
    : path;

/// The files (or, with [directories], the directories) under [root],
/// relative to it with `/` separators, sorted. On Windows the tree is listed
/// under its [windowsLongPath].
List<String> _tree(String root, {bool directories = false}) {
  final String listed = longPath(root);
  final prefix = listed.endsWith(Platform.pathSeparator) || listed.endsWith('/')
      ? listed
      : '$listed${Platform.pathSeparator}';
  return [
    for (final FileSystemEntity entity in Directory(
      listed,
    ).listSync(recursive: true))
      if (directories ? entity is Directory : entity is File)
        entity.path.substring(prefix.length).replaceAll(r'\', '/'),
  ]..sort();
}

/// The files of a module's library digests, relative to their directory,
/// sorted: every file the compile wrote there (each library's digest, the
/// list of them, the name shards, the extensions).
List<String> digestFiles(String root) => _tree(root);

/// Copies [from] to [to], replacing a file already there: a fix-up that runs
/// again after a failed attempt (the worker's retry from a fresh state) finds
/// what the first attempt wrote, which Windows does not copy over.
void copyFileReplacing(String from, String to) {
  final target = File(longPath(to));
  target.parent.createSync(recursive: true);
  if (target.existsSync()) target.deleteSync();
  File(longPath(from)).copySync(target.path);
}

/// Writes the flavour's outputs as copies of the shared compile's: the
/// module, its outline, its left-out list and its library digests.
void copyShared(
  FixupOf of, {
  required String kmod,
  required String? outline,
  required String? excluded,
  required String? digests,
}) {
  copyTreeReplacing(of.kmod, kmod);
  if (outline != null) copyTreeReplacing(of.outline, outline);
  if (excluded != null) copyFileReplacing(of.excluded, excluded);
  if (digests != null) {
    final String? shared = of.digests;
    if (shared == null) {
      throw const FormatException(
        '--output-library-digests needs the shared digests in --fixup-of.',
      );
    }
    for (final String file in digestFiles(shared)) {
      copyFileReplacing('$shared/$file', '$digests/$file');
    }
  }
}

/// Whether the flavour's outputs, compiled again, are the shared ones byte for
/// byte: a dependant then needs no other look at them.
bool sameAsShared(
  FixupOf of, {
  required String kmod,
  required String? outline,
  required String? excluded,
  required String? digests,
}) {
  if (!_sameTree(of.kmod, kmod)) return false;
  if (outline != null && !_sameTree(of.outline, outline)) return false;
  if (excluded != null &&
      !_sameBytes(
        File(longPath(of.excluded)).readAsBytesSync(),
        File(longPath(excluded)).readAsBytesSync(),
      )) {
    return false;
  }
  if (digests != null) {
    final String? shared = of.digests;
    if (shared == null) return false;
    final List<String> files = digestFiles(shared);
    if (files.length != digestFiles(digests).length) return false;
    for (final file in files) {
      final target = File(longPath('$digests/$file'));
      if (!target.existsSync() ||
          !_sameBytes(
            File(longPath('$shared/$file')).readAsBytesSync(),
            target.readAsBytesSync(),
          )) {
        return false;
      }
    }
  }
  return true;
}

bool _sameTree(String a, String b) {
  final List<String> left = digestFiles(a);
  if (left.length != digestFiles(b).length) return false;
  for (final file in left) {
    final target = File(longPath('$b/$file'));
    if (!target.existsSync() ||
        !_sameBytes(
          File(longPath('$a/$file')).readAsBytesSync(),
          target.readAsBytesSync(),
        )) {
      return false;
    }
  }
  return true;
}

/// Copies the tree [from] to [to]: each directory, and each file, replacing
/// what is there ([copyFileReplacing]).
void copyTreeReplacing(String from, String to) {
  Directory(longPath(to)).createSync(recursive: true);
  for (final String dir in _tree(from, directories: true)) {
    Directory(longPath('$to/$dir')).createSync(recursive: true);
  }
  for (final String file in _tree(from)) {
    copyFileReplacing('$from/$file', '$to/$file');
  }
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
