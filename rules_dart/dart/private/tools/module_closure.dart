// Closed outlines: a module's outline directory carries the outlines of the
// modules it names, so a dependant declares its direct dependencies only.
//
// A dependant compiled against the whole outline closure of its dependencies
// declares every outline of it, which at ten thousand libraries is half the
// cost of a cold build (`ai-docs/performance/kernel-closure.md`). With
// `--write-closure` the compile instead writes, beside `outline.dill`:
//
//  * `closure/<id>/outline.dill` and `closure/<id>/index.json`: a copy of
//    each module the outline reaches, `<id>` being the SHA-256 of that
//    module's `outline.dill`;
//  * in `index.json`: `id` (the same digest of this outline), `refs` (the
//    import URI of each library, of another module, that this outline's
//    declarations name or re-export, never the ones it only imports) and
//    `closure` (the ids it carries).
//
// An external module (`--static-outline`) is carried by no outline: its index
// says `static`, every dependant declares it in full (`static_outlines` of
// `DartKernelInfo`), and an outline that names it records the name in `refs`
// and carries nothing, so a large module the whole graph names exists once.
//
// A module is reached when the outline names one of its libraries, and the
// modules that one reaches in turn. What the front end loads of a dependency
// outline is what the outline names, so a dependant that is given the
// outlines of its direct dependencies and what they carry reads exactly
// what it read from the whole closure, and Bazel declares less.
//
// This file holds what needs no front end: reading the carried modules at
// the start of a request, and finding the modules to carry at the end.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'lib/worker_protocol.dart' show sha256Of;

/// The directories that a closure file means by its short names, `=<rel>` or
/// `=<st>|<kind>|<rel>`: names without the first part of their configuration
/// (`k8-dbg`), so that `--experimental_output_paths=strip` shares the file.
///
/// Two output folders can differ in that part only, and a dependency that a
/// transition builds in another mode lies in one that no `--closure-root`
/// names. So a name means the directories that the request declares, never
/// what is on the disk: an output folder keeps what an earlier build wrote.
/// There are two when one library is built in two modes ([twinModules]).
class ClosureNames {
  /// The names in [file], under the output folders [roots]. [declared] holds
  /// the inputs of a worker's request, and is empty in a process of its own.
  ClosureNames(this.roots, {required this.declared, this.file});

  final List<String> roots;
  final Map<String, Object?> declared;
  final String? file;

  final _seen = <String>{};

  /// The [roots] below `bazel-out`, each once.
  late final Set<String> _outRoots = {
    for (final root in roots)
      if (root.startsWith(_out) && root.split('/').length == 3) root,
  };

  /// Whether Bazel mapped the paths: every configuration is `cfg` then.
  late final bool _mapped = _outRoots.any(
    (r) => r.startsWith('bazel-out/cfg/'),
  );

  /// Every folder a name can lie in: those of the [declared] inputs, which are
  /// a handful however many modules there are, else the roots.
  late final Set<String> _folders = declared.isEmpty
      ? _outRoots
      : _foldersOf(declared.keys);

  /// Of each start of a name, `=<st>|<kind>|`: the [_folders] that fit it.
  final _fitting = <String, List<String>>{};

  /// The directories that [name] means: none for a name that came before.
  /// Throws where nothing says which of two it is.
  List<String> directoriesOf(String name) {
    if (roots.isEmpty) {
      throw FormatException(
        'Relative --input-kmod "$name" in --closure-file requires '
        '--closure-root.',
      );
    }
    final bool again = !_seen.add(name);
    final int bar = name.indexOf('|');
    final int kind = bar < 0 ? -1 : name.indexOf('|', bar + 1);
    final String rel = name.substring(kind + 1);
    if (kind < 0 || _outRoots.isEmpty) {
      final String dir = kind < 0 ? name.substring(1) : rel;
      return [if (roots.first.isEmpty) dir else '${roots.first}/$dir'];
    }
    // Bazel maps the paths only where no two of them become one.
    if (_mapped) return ['bazel-out/cfg/${name.substring(bar + 1, kind)}/$rel'];
    if (again && declared.isNotEmpty) return const [];
    final String start = name.substring(0, kind);
    final List<String> folders = _fitting[start] ??= () {
      final String short = start.substring(1).replaceFirst('|', '/');
      return [
        for (final folder in _folders)
          if (folder.substring(_shortStart(folder)) == short) folder,
      ];
    }();
    final found = <String>[
      for (final folder in folders)
        if (declared.isEmpty || declared.containsKey('$folder/$rel/index.json'))
          '$folder/$rel',
    ];
    if (declared.isEmpty && (again || found.length > 1)) {
      throw FormatException(
        '$file: --input-kmod "$name" names more than one module'
        '${found.length > 1 ? ': ${found.join(' and ')}' : ''}.',
      );
    }
    if (found.isNotEmpty) return found;
    // No input, which the read of its index refuses, or not known here: the
    // folder beside the first root.
    final String root = _outRoots.first;
    final String beside = root.substring(0, _shortStart(root));
    final String short = start.substring(1).replaceFirst('|', '/');
    return ['$beside$short/$rel'];
  }
}

/// Of each of [dirs] that is the same module as an earlier one in another
/// output root (`bazel-out/<config>/<kind>/...`): that earlier one.
Map<String, String> twinModules(Iterable<String> dirs) {
  final Set<String> folders = _foldersOf(dirs);
  if (folders.length < 2) return const {};
  final first = <String, String>{};
  final twins = <String, String>{};
  for (final dir in dirs) {
    final String norm = _posix(dir);
    final int rel = _moduleRelStart(norm);
    if (rel < 0) continue;
    final String other = first.putIfAbsent(norm.substring(rel), () => dir);
    if (other != dir) twins[dir] = other;
  }
  return twins;
}

const _out = 'bazel-out/';

String _posix(String path) =>
    path.contains(r'\') ? path.replaceAll(r'\', '/') : path;

/// Where the module path starts after `bazel-out/<config>/<kind>/`, or -1
/// when [path] is not below an output root.
int _moduleRelStart(String path) {
  if (!path.startsWith(_out)) return -1;
  final int config = path.indexOf('/', _out.length);
  if (config < 0) return -1;
  final int kind = path.indexOf('/', config + 1);
  return kind < 0 ? -1 : kind + 1;
}

/// The output folders, `bazel-out/<configuration>/<kind>`, of [paths].
Set<String> _foldersOf(Iterable<String> paths) {
  final result = <String>{};
  var last = '$_out/';
  for (final raw in paths) {
    if (raw.startsWith(last)) continue;
    final String path = _posix(raw);
    if (path.startsWith(last) || !path.startsWith(_out)) continue;
    final int config = path.indexOf('/', _out.length);
    final int kind = config < 0 ? -1 : path.indexOf('/', config + 1);
    if (kind < 0) continue;
    last = path.substring(0, kind + 1);
    result.add(path.substring(0, kind));
  }
  return result;
}

/// Where [path], below [_out], goes on after the first part of its
/// configuration (`k8-opt`): at `-ST-` or at the folder's kind.
int _shortStart(String path) {
  final int slash = path.indexOf('/', _out.length);
  final int st = path.indexOf('-ST-', _out.length);
  return st < 0 || st > slash ? slash : st;
}

/// A module's parsed location: its output folder (`bazel-out/k8-opt/bin`),
/// its path below that folder, its estimated target label, and the `filter`
/// pattern that matches the true label in `bazel cquery`.
typedef ModuleLocation = ({
  String folder,
  String path,
  String label,
  String pattern,
});

final _modulePath = RegExp(
  r'^(bazel-out/[^/]+/[^/]+)/((?:external/([^/]+)/)?(?:(.*)/)?([^/]+)\.(?:koutline|kmod))$',
);

final _flutterVariant = RegExp(r'((?:\.app_debug)?(?:\.tracked)?)\.flutter$');

final _flutterEntryVariant = RegExp(
  r'((?:\.app_debug)?(?:\.tracked)?)\.flutter(?:_entry)?$',
);

final _entrySuffix = RegExp(r'\.entry$');

/// Parses a module directory or output path [dir] (`.koutline` or `.kmod`),
/// returning null when it does not live below `bazel-out/<config>/<kind>/`.
/// [flutter] strips Flutter variant suffixes; [entry] also strips entry
/// suffixes (`.entry` or `.flutter_entry`) when deriving a program label.
ModuleLocation? moduleLocationOf(
  String dir, {
  required bool flutter,
  bool entry = false,
}) {
  final Match? match = _modulePath.firstMatch(_posix(dir));
  if (match == null) return null;
  final repo = match[3] == null ? '' : '@@${match[3]}';
  String package = match[4] ?? '';
  if (package == '_test_vm') {
    package = '';
  } else if (package.endsWith('/_test_vm')) {
    package = package.substring(0, package.length - '/_test_vm'.length);
  }
  final String rawName = match[5]!;
  final Match? variant = flutter
      ? (entry ? _flutterEntryVariant : _flutterVariant).firstMatch(rawName)
      : (entry ? _entrySuffix.firstMatch(rawName) : null);
  final String name = rawName.substring(0, variant?.start);
  // The name of a target can end like a variant.
  final maybe = flutter && variant != null && (variant[1] ?? '').isNotEmpty
      ? r'(\.app_debug|\.tracked)*'
      : '';
  final path = package.isEmpty ? name : '$package/$name';
  return (
    folder: match[1]!,
    path: match[2]!,
    label: '$repo//$package:$name',
    pattern: '//:?${path.replaceAll(RegExp(r'[^\w-]'), '.')}$maybe\$',
  );
}

/// Formats the error when a target has two different builds of one library,
/// at [firstDir] and [secondDir]. The `bazel cquery` line matches the link
/// warning for equal outlines with different bodies.
String formatTwoBuildsError({
  required String label,
  required String? output,
  required String firstDir,
  required String secondDir,
  required bool flutter,
}) {
  final String normLabel = label.startsWith('@@//')
      ? label.substring(2)
      : label;
  final ModuleLocation? outLoc = output == null
      ? null
      : moduleLocationOf(output, flutter: flutter, entry: true);
  final String shown = normLabel.isNotEmpty ? normLabel : (output ?? 'PROGRAM');
  final String program = normLabel.isNotEmpty
      ? normLabel
      : (outLoc?.label ?? 'PROGRAM');
  final ModuleLocation? first = moduleLocationOf(firstDir, flutter: flutter);
  final ModuleLocation? second = moduleLocationOf(secondDir, flutter: flutter);
  final String lib = first?.label ?? second?.label ?? secondDir;
  final String? pattern = first?.pattern ?? second?.pattern;
  final buf = StringBuffer()
    ..writeln(
      '$shown: its dependencies hold two different builds of one library:',
    )
    ..writeln('  $lib')
    ..writeln('    $firstDir')
    ..writeln('    $secondDir')
    ..writeln(
      'A transition changes the build options on one way to it, for example '
      'the mode (`-c`), a define, a flavor or the platform, and what it '
      'declares is not the same there. A program can hold only one.',
    );
  if (pattern != null) {
    buf
      ..writeln(
        'How to find it: run this with the flags of your build, such as '
        '`-c opt`:',
      )
      ..writeln(
        '  bazel cquery --noimplicit_deps '
        '"allpaths($program, filter(\'$pattern\', deps($program)))"',
      )
      ..writeln(
        'It lists every target on the ways to the library, by its exact name '
        '(above it is read from the folder of the build). The code in brackets '
        'is the build, and the library is there once for each. The targets '
        'that share a code with it are one way. The topmost of them changes '
        'the options, or the target that has it in its `deps` does.',
      );
  }
  buf.write(
    'How to repair it: take the change away, or make it for the whole '
    'program with a flag, or make the library the same either way (no '
    '`select()`, define or generated file in it that follows the option).',
  );
  return buf.toString();
}

/// The directory a module's index names its carried modules by.
const closureDir = 'closure';

/// The dependency modules of one request: the directories it declares, then
/// the modules those carry that no declared directory is.
class InputModules {
  InputModules(this.dirs, this.carrier, this.ids, this.indexes);

  /// Every module directory the compile reads, declared ones first.
  final List<String> dirs;

  /// The declared directory each carried module is read from; a declared one
  /// is its own carrier.
  final Map<String, String> carrier;

  /// The SHA-256 of the `outline.dill` of each carried module (hex), which
  /// its directory is named by.
  final Map<String, String> ids;

  /// The index of each declared directory, as read, null when it has none.
  final Map<String, Map<String, dynamic>?> indexes;

  /// The declared directories that carry at least one other module matching
  /// [predicate].
  Set<String> carriersOf(bool Function(String moduleDir) predicate) {
    final result = <String>{};
    for (final String dir in dirs) {
      final String? declared = carrier[dir];
      if (declared == null || declared == dir) continue;
      if (!result.contains(declared) && predicate(dir)) {
        result.add(declared);
      }
    }
    return result;
  }
}

/// The module directories [declared] and the modules they carry, each module
/// once: a carried module whose id a declared directory has, or an earlier
/// directory carries, is read from that one. Declared directories come first
/// in the order given, then carried ones in the order their carriers name
/// them, so the result does not depend on anything but the request.
/// [readIndex] reads the index of a declared directory.
InputModules expandInputModules(
  List<String> declared, {
  Map<String, dynamic>? Function(String dir) readIndex = readModuleIndex,
}) {
  final dirs = List<String>.of(declared);
  final carrier = <String, String>{for (final dir in declared) dir: dir};
  final ids = <String, String>{};
  final seen = <String>{};
  final indexes = <String, Map<String, dynamic>?>{
    for (final String dir in declared) dir: readIndex(dir),
  };
  final bool carries = indexes.values.any((index) => index?['closure'] != null);
  for (final dir in declared) {
    final Map<String, dynamic>? index = indexes[dir];
    if (index?['id'] case final String id) {
      seen.add(id);
    } else if (carries) {
      final Object? name = index?['outline'];
      if (name is! String) continue;
      // An outline that does not say what it is: what a carried copy of it
      // would be named.
      final Uint8List bytes = File('$dir/$name').readAsBytesSync();
      seen.add(
        sha256Of(bytes).map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
      );
    }
  }
  for (final dir in declared) {
    final Object? names = indexes[dir]?['closure'];
    if (names == null) continue;
    for (final String id in (names as List).cast<String>()) {
      if (!seen.add(id)) continue;
      final nested = '$dir/$closureDir/$id';
      dirs.add(nested);
      carrier[nested] = dir;
      ids[nested] = id;
    }
  }
  return InputModules(dirs, carrier, ids, indexes);
}

/// The index of the module directory [dir], or null when it has none.
Map<String, dynamic>? readModuleIndex(String dir) {
  final file = File('$dir/index.json');
  if (!file.existsSync()) return null;
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

/// The libraries a module names, as its index records them, or null when it
/// records none (a module that was not written with `--write-closure`).
Set<String>? indexRefs(Map<String, dynamic>? index) {
  final Object? refs = index?['refs'];
  return refs == null ? null : (refs as List).cast<String>().toSet();
}

/// Whether [index] is a module no outline carries: a dependant declares it
/// itself (`--static-outline`).
bool isStaticIndex(Map<String, dynamic>? index) => index?['static'] == true;

/// The directories of the modules [named] reaches: the module that defines
/// each library in [named] (by [moduleOf]), and the modules those name in
/// turn (by [refsOf]).
///
/// Returns every directory of [all] when the reach cannot be known: a
/// reached module records no refs (null in [refsOf]), or a library [named]
/// or it names belongs to no module in [moduleOf] and is not one of
/// [ignored] (the module's own libraries and the platform's).
List<String> reachedModules({
  required Set<String> named,
  required Map<String, String> moduleOf,
  required Map<String, Set<String>?> refsOf,
  required List<String> all,
  required bool Function(String library) ignored,
}) {
  final reached = <String>{};
  final pending = <String>[];
  bool name(Iterable<String> libraries) {
    for (final library in libraries) {
      if (ignored(library)) continue;
      final String? dir = moduleOf[library];
      if (dir == null) return false;
      if (reached.add(dir)) pending.add(dir);
    }
    return true;
  }

  if (!name(named)) return List.of(all);
  while (pending.isNotEmpty) {
    final Set<String>? refs = refsOf[pending.removeLast()];
    if (refs == null || !name(refs)) return List.of(all);
  }
  return [
    for (final String dir in all)
      if (reached.contains(dir)) dir,
  ];
}
