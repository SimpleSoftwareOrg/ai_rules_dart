/// Replays the history of an app as hot reloads, and makes plain edits in it
/// (see README.md).
library;

// The front end's own libraries: it has no others for this.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:kernel/util/graph.dart' show Graph, computeStrongComponents;
import 'package:vm/modular/target/flutter.dart' show FlutterTarget;

import 'compiler.dart';
import 'real_daily.dart';
import 'real_history.dart';
import 'real_source.dart';
import 'session.dart';

const replayUsage = '''
  replay      the commits of a Flutter app as hot reloads:
                --repository=DIR      its git repository
                --config=FILE         its package_config.json, in a folder like
                                      that of its pubspec.yaml
                --folder=DIR/         where that is in the repository
                --app=PACKAGE         the app, when that folder has several
                --entry=main.dart     its main file, in lib
                --platform=FILE       platform_strong.dill of Flutter
                --extra=DIR           files of the program that are not in git:
                                      DIR/PACKAGE/lib/...
                --to=COMMIT --commits=N --skip=N
                                      the N commits up to there, less the first
                --only=N              no more commits than that
                --order=careful       each declaration is saved by itself, in an
                                      order that avoids errors, or
                --order=plain         from top to bottom, or
                --order=commit        each commit is one save
                --errors=FILE         the output of a run before: its saves that
                                      had errors are not made by themselves
                --restarts=N          a hot restart at every Nth commit, which
                                      takes much memory
                --daily=N             N plain edits at --to, and no commits
                --alone=stock|reload  only that one compiles, for a count
                --counter=FD          an open counter of instructions''';

/// Reads a counter of perf_event_open that the caller opened.
class Counter {
  Counter(this._file) : _bytes = _allocate(24);

  final int _file;
  final Pointer<Uint8> _bytes;

  static final _libc = DynamicLibrary.process();
  static final Pointer<Uint8> Function(int) _allocate = _libc
      .lookupFunction<
        Pointer<Uint8> Function(IntPtr),
        Pointer<Uint8> Function(int)
      >('malloc');
  static final int Function(int, Pointer<Uint8>, int) _read = _libc
      .lookupFunction<
        IntPtr Function(Int32, Pointer<Uint8>, IntPtr),
        int Function(int, Pointer<Uint8>, int)
      >('read');

  int get now {
    if (_read(_file, _bytes, 24) != 24) throw StateError('no counter');
    final Pointer<Uint64> values = _bytes.cast();
    if (values[1] != values[2]) throw StateError('the counter was shared');
    return values[0];
  }
}

/// What compiles the steps: both, which are compared, or one, which is counted.
class _Runner {
  _Runner(this._platform, this._alone, this._counter);

  final Uint8List _platform;
  final String? _alone;
  final Counter? _counter;

  Session? _session;
  late TestFiles _files;
  AppCompiler? _compiler;
  final Set<String> _waiting = {};

  /// Starts with [files], and gives the errors if it cannot.
  Future<List<String>> start(Map<String, String> files) async {
    _waiting.clear();
    _compiler = null;
    if (_alone == null) {
      _session = null;
      try {
        _session = await Session.start(_platform, files, tracksWidgets: true);
        // What it throws for a first program with errors.
        // ignore: avoid_catching_errors
      } on StateError catch (error) {
        return [error.message];
      }
      return const [];
    }
    _files = TestFiles(_platform, tracksWidgets: true)..replace(files);
    final compiler = AppCompiler(_files, stock: _alone == 'stock');
    await compiler.compile();
    if (compiler.errors.isNotEmpty) return compiler.errors;
    compiler.accept();
    _compiler = compiler;
    return const [];
  }

  List<String> get errors => _session?.errors ?? _compiler!.errors;

  /// Makes the step, and gives what there is to tell of it.
  Future<Map<String, Object?>> take(Step step) async {
    if (_session case final Session session) {
      final Counts counts = session.counts;
      final int stock = counts.stockLibraries;
      final int reload = counts.reloadLibraries;
      final int told = counts.fell;
      final String? fault = await session.take(step);
      return {
        'errors': session.errors.length,
        if (session.errors.isNotEmpty) 'error': session.errors.first,
        'stock': counts.stockLibraries - stock,
        'reload': counts.reloadLibraries - reload,
        'wide': session.wide,
        if (counts.fell > told) 'told': true,
        'fault': ?fault,
      };
    }
    final AppCompiler compiler = _compiler!;
    _waiting.addAll(_files.replace(step.files));
    final int before = _counter?.now ?? 0;
    compiler.invalidate(_waiting);
    await compiler.compile();
    final bool isGood = compiler.errors.isEmpty;
    if (isGood) compiler.accept();
    final int after = _counter?.now ?? 0;
    if (isGood) _waiting.clear();
    return {
      'errors': compiler.errors.length,
      'libraries': isGood ? compiler.libraries : 0,
      'wide': compiler.wide,
      'bytes': compiler.kernel.length,
      'instructions': after - before,
    };
  }
}

/// Runs the command `replay`, and gives the exit code.
Future<int> runReplay(Uint8List platform, Map<String, String> options) async {
  final String? config = options['config'];
  final String? repository = options['repository'];
  if (config == null || repository == null) return 2;
  AppCompiler.target = FlutterTarget.new;
  final String? alone = options['alone'];
  if (alone != null) AppCompiler.takesImages = false;
  final app = _App(
    config,
    options['folder'] ?? '',
    options['app'],
    options['entry'] ?? 'main.dart',
  );
  if (options['extra'] case final String extra) {
    for (final FileSystemEntity f in Directory(
      extra,
    ).listSync(recursive: true)) {
      if (f is File) {
        app._others[f.path.substring(extra.length)] = f.readAsStringSync();
      }
    }
  }
  final history = AppHistory(repository, app.folders);
  final String to = options['to'] ?? 'HEAD';
  app
    ..load(await history.files(to))
    ..leaveOut();
  final int count = int.parse(options['commits'] ?? '10');
  final int daily = int.parse(options['daily'] ?? '0');
  final List<String> ids = history.commits(to, daily > 0 ? 1 : count + 1);
  ids.removeRange(0, int.parse(options['skip'] ?? '0'));
  final int only = int.parse(options['only'] ?? '$count');
  if (ids.length > only + 1) ids.length = only + 1;
  final String? fd = options['counter'];
  final runner = _Runner(
    platform,
    alone,
    fd == null ? null : Counter(int.parse(fd)),
  );
  void tell(Map<String, Object?> line) => stdout.writeln(jsonEncode(line));

  Map<String, String> now = await history.files(ids.first);
  app.load(now);
  List<String> errors = await runner.start(app.withFiles(now));
  tell({
    'start': ids.first,
    'files': app.reached,
    'own': app.own,
    'packages': app.folders.length,
    'circles': app.circles(now),
    'errors': errors,
  });
  if (daily > 0) {
    if (errors.isNotEmpty) return 1;
    return await _daily(
      app,
      now,
      runner,
      daily,
      seed: int.parse(options['seed'] ?? '1'),
      tell: tell,
    );
  }
  var faults = 0;
  bool isBroken = errors.isNotEmpty;
  final Set<String> skipped = _withErrors(options['errors']);
  final int every = int.parse(options['restarts'] ?? '0');
  final careful = options['order'] != 'plain';
  for (final (int i, String id) in ids.indexed.skip(1)) {
    final AppCommit commit = (
      id: id,
      before: now,
      after: await history.files(id),
    );
    now = commit.after;
    app.load(now);
    if (isBroken) {
      errors = await runner.start(app.withFiles(now));
      isBroken = errors.isNotEmpty;
      tell({'commit': id, 'jump': true, 'errors': errors.take(3).toList()});
      continue;
    }
    final Map<String, List<Hunk>> changes = history.changes(commit);
    List<Save> saves = savesOf(commit, changes);
    if (careful) saves = inOrder(saves, commit);
    if (options['order'] == 'commit') saves = [Save('all', [])];
    Map<String, String> files = {...commit.before};
    final done = <String, List<Hunk>>{};
    for (final (int k, Save save) in saves.indexed) {
      files = {...files};
      if (save.hunks.isNotEmpty) {
        files[save.path] = Hunk.apply(
          commit.before[save.path]!,
          (done[save.path] ??= [])..addAll(save.hunks),
        );
      } else {
        final Iterable<String> paths = save.path == 'all'
            ? changes.keys
            : [save.path, ...save.others];
        for (final path in paths) {
          if (commit.after[path] case final String text) {
            files[path] = text;
          } else {
            files.remove(path);
          }
        }
      }
      if (skipped.contains('$id $k') && k < saves.length - 1) continue;
      final bool restarts = every > 0 && k == 0 && i % every == 0;
      final Map<String, Object?> told;
      try {
        told = await runner.take(
          Step(app.withFiles(files), what: save.what, restart: restarts),
        );
      } on StockFault catch (fault) {
        tell({'commit': id, 'step': k, 'stockFault': '$fault'});
        isBroken = true;
        break;
      }
      tell({
        'commit': id,
        'step': k,
        'of': saves.length,
        'what': save.what,
        if (restarts) 'restart': true,
        ...told,
      });
      if (told.containsKey('fault')) {
        faults++;
        isBroken = true;
        break;
      }
    }
    if (!isBroken && runner.errors.isNotEmpty) {
      tell({'commit': id, 'broken': runner.errors.take(3).toList()});
      isBroken = true;
    }
    if (isBroken) {
      errors = await runner.start(app.withFiles(now));
      isBroken = errors.isNotEmpty;
    }
  }
  return faults == 0 ? 0 : 1;
}

/// The steps of the run that [file] tells of that had errors.
Set<String> _withErrors(String? file) {
  final result = <String>{};
  if (file == null) return result;
  for (final String line in File(file).readAsLinesSync()) {
    if (!line.startsWith('{"commit"')) continue;
    final Object? told = jsonDecode(line);
    if (told
        case {
          'commit': final String id,
          'step': final int step,
          'errors': final int errors,
        }
        when errors > 0) {
      result.add('$id $step');
    }
  }
  return result;
}

Future<int> _daily(
  _App app,
  Map<String, String> first,
  _Runner runner,
  int count, {
  required int seed,
  required void Function(Map<String, Object?>) tell,
}) async {
  final source = DailyEdits(seed, app.programFiles);
  var files = first;
  for (var i = 0; i < count;) {
    final DailyEdit? edit = source.next(files);
    if (edit == null) continue;
    final before = files;
    var failed = false;
    for (final (int k, Map<String, String> change) in edit.saves.indexed) {
      files = {...files, ...change};
      final Map<String, Object?> told = await runner.take(
        Step(app.withFiles(files), what: edit.kind),
      );
      tell({
        'daily': i,
        'step': k,
        'of': edit.saves.length,
        'kind': edit.kind,
        'what': change.keys.first,
        ...told,
      });
      if (told.containsKey('fault')) return 1;
      failed = runner.errors.isNotEmpty;
    }
    i++;
    if (!failed) continue;
    files = before;
    tell({
      'daily': i - 1,
      'kind': 'undo of an error',
      ...await runner.take(Step(app.withFiles(files), what: 'undo')),
    });
  }
  return 0;
}

/// An app with its packages, which stay as they are.
class _App {
  _App(String config, String folder, String? app, String entry) {
    final json =
        jsonDecode(File(config).readAsStringSync()) as Map<String, Object?>;
    final Uri root = File(config).absolute.uri.resolve('..');
    final packages = <Map<String, Object?>>[];
    for (final one in json['packages']! as List<Object?>) {
      final package = one! as Map<String, Object?>;
      final name = package['name']! as String;
      final Uri at = File(config).absolute.uri.resolve(
        (package['rootUri']! as String).replaceFirst(RegExp(r'/?$'), '/'),
      );
      final bool inside = '$at'.startsWith('$root');
      final String lib = at.resolve('lib/').toFilePath();
      if (inside) {
        folders['/$name/lib/'] =
            '$folder${'$at'.substring('$root'.length)}lib/';
        if (app == null ? at == root : app == name) _name = name;
      } else {
        _packages[name] = lib;
      }
      packages.add({
        'name': name,
        'rootUri': '$name/',
        'packageUri': 'lib/',
        'languageVersion': package['languageVersion'],
      });
    }
    packages.add({'name': 'app', 'rootUri': 'app/', 'packageUri': 'lib/'});
    _others['/packages.json'] = jsonEncode({
      'configVersion': 2,
      'packages': packages,
    });
    _others['/app/lib/main.dart'] =
        "import 'package:$_name/$entry' as app;\nvoid main() => app.main();\n";
  }

  /// The folders in the repository of the app's own packages, by their path in
  /// the program.
  final Map<String, String> folders = {};
  final Map<String, String> _packages = {};
  final Map<String, String> _others = {};
  late final String _name;
  int own = 0;
  int get reached => own + _others.length;

  /// The app's own files that are in the program.
  List<String> programFiles = [];

  static final _directives = RegExp(
    r'^\s*(?:import|export|part)\b[^;]*;',
    multiLine: true,
  );
  static final _string = RegExp(
    r'''["'](\w[\w./:+-]*\.dart|\.[\w./+-]*\.dart)["']''',
  );

  /// The files of packages whose imports were followed.
  final Set<String> _followed = {};

  /// Reads the packages that [files] lead to.
  void load(Map<String, String> files) {
    final Set<String> seen = _followed..removeWhere(files.containsKey);
    final List<String> todo = [
      '/app/lib/main.dart',
      for (final String path in files.keys) path,
    ];
    final ownReached = <String>{};
    void follow(List<String> todo, Set<String> seen) {
      while (todo.isNotEmpty) {
        final String path = todo.removeLast();
        if (!seen.add(path)) continue;
        String? text = files[path] ?? _others[path];
        if (text == null) {
          final List<String> parts = path.split('/');
          final String? lib = _packages[parts[1]];
          if (lib == null) continue;
          final file = File('$lib${parts.skip(3).join('/')}');
          if (!file.existsSync()) continue;
          text = _others[path] = utf8.decode(
            file.readAsBytesSync(),
            allowMalformed: true,
          );
        }
        for (final RegExpMatch directive in _directives.allMatches(text)) {
          for (final RegExpMatch uri in _string.allMatches(directive[0]!)) {
            if (ProgramIndex.resolve(path, uri[1]!) case final String target) {
              todo.add(target);
            }
          }
        }
      }
    }

    follow(todo, seen);
    follow(['/app/lib/main.dart'], ownReached);
    programFiles = [
      for (final String path in files.keys)
        if (ownReached.contains(path)) path,
    ]..sort();
    own = programFiles.length;
  }

  /// Leaves out the packages in the repository that the app does not use.
  void leaveOut() => folders.removeWhere(
    (inside, _) => !programFiles.any((path) => path.startsWith(inside)),
  );

  /// The sizes of the import circles among the app's own libraries, the
  /// largest first, and how many libraries are in none.
  Map<String, Object?> circles(Map<String, String> files) {
    final graph = _Imports({
      for (final String path in programFiles)
        if (!_partOf.hasMatch(files[path]!))
          path: [
            for (final RegExpMatch directive in _directives.allMatches(
              files[path]!,
            ))
              if (!directive[0]!.trimLeft().startsWith('part'))
                for (final RegExpMatch uri in _string.allMatches(directive[0]!))
                  ?ProgramIndex.resolve(path, uri[1]!),
          ],
    });
    final List<int> sizes = [
      for (final List<String> one in computeStrongComponents(graph)) one.length,
    ]..sort((a, b) => b.compareTo(a));
    return {
      'libraries': graph.imports.length,
      'sizes': [...sizes.where((n) => n > 1).take(12)],
      'alone': sizes.where((n) => n == 1).length,
    };
  }

  static final _partOf = RegExp(r'^part\s+of\b', multiLine: true);

  Map<String, String> withFiles(Map<String, String> files) => {
    ..._others,
    ...files,
  };
}

class _Imports implements Graph<String> {
  _Imports(this.imports);

  final Map<String, List<String>> imports;

  @override
  Iterable<String> get vertices => imports.keys;

  @override
  Iterable<String> neighborsOf(String vertex) =>
      imports[vertex]!.where(imports.containsKey);
}
