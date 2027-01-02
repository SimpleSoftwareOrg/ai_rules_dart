/// Compares the reload compiler with the stock compiler over edits of real
/// packages (see README.md).
library;

// The front end's own libraries: it has no others for this.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:vm/modular/target/flutter.dart' show FlutterTarget;

import 'compiler.dart';
import 'real_app.dart';
import 'real_edits.dart';
import 'real_small.dart';
import 'real_source.dart';
import 'session.dart';

/// The options of the command, beside `--platform`, `--seed` and `--edits`.
const realUsage = '''
  real        edits of real packages:
                --packages=DIRECTORY  them, each in a folder with its name
                --program=NAME        which of them the app uses: builders,
                                      state, data, markup, assets or flutter
                --flutter=DIRECTORY   the Flutter SDK, for `flutter`; --platform
                                      has to be its platform_strong.dill
                --only=KIND           only edits of this kind
                --alone=stock         only that compiler makes the edits, or
                --alone=reload        the other, to count what each costs;
                --alone=none          what the edits cost without them
                --stop                ends at the first fault
                --save=DIRECTORY      writes each fault with the edits before it
                --again=DIRECTORY     makes the edits of one fault again, as
                                      --save wrote it; with --flutter for an app
                                      with Flutter, and with --shrink to have
                                      what it does not need taken out''';

/// The libraries that each app imports.
const Map<String, List<String>> _programs = {
  'builders': [
    'code_builder/code_builder.dart',
    'built_value/built_value.dart',
    'built_value/serializer.dart',
    'built_value/standard_json_plugin.dart',
    'built_collection/built_collection.dart',
    'collection/collection.dart',
    'async/async.dart',
  ],
  'state': [
    'riverpod/riverpod.dart',
    'riverpod/legacy.dart',
    'riverpod/misc.dart',
    'riverpod/experimental/mutation.dart',
    'state_notifier/state_notifier.dart',
    'async/async.dart',
  ],
  'data': [
    'drift/drift.dart',
    'drift/native.dart',
    'sqlite3/sqlite3.dart',
    'sqlite3/common.dart',
  ],
  'markup': [
    'xml/xml.dart',
    'xml/xml_events.dart',
    'xml/xpath.dart',
    'petitparser/petitparser.dart',
    'petitparser/expression.dart',
  ],
  'assets': [
    'hooks/hooks.dart',
    'code_assets/code_assets.dart',
    'protobuf/protobuf.dart',
    'protobuf/well_known_types/google/protobuf/any.pb.dart',
    'yaml/yaml.dart',
    'pub_semver/pub_semver.dart',
  ],
  'flutter': [
    'flutter/material.dart',
    'go_router/go_router.dart',
    'flutter/widgets.dart',
    'provider/provider.dart',
    'flutter/rendering.dart',
    'flutter/foundation.dart',
    'flutter/cupertino.dart',
  ],
};

/// Runs the command `real`, and gives the exit code.
Future<int> runReal(Uint8List platform, Map<String, String> options) async {
  if (options['again'] case final String directory) {
    return await _again(
      platform,
      directory,
      isFlutter: options.containsKey('flutter'),
      small: options.containsKey('shrink'),
    );
  }
  final String name = options['program'] ?? '';
  final String? packages = options['packages'];
  final isFlutter = name == 'flutter';
  if (packages == null ||
      !_programs.containsKey(name) ||
      isFlutter && options['flutter'] == null) {
    return 2;
  }
  if (isFlutter) AppCompiler.target = FlutterTarget.new;
  if (options.containsKey('alone')) AppCompiler.takesImages = false;
  final series = RealSeries(
    platform,
    _load(packages, options['flutter']),
    _programs[name]!,
    seed: int.parse(options['seed'] ?? '1'),
    tracksWidgets: isFlutter,
    only: options['only'],
    log: options.containsKey('show') ? stdout.writeln : null,
    save: options['save'],
    alone: options['alone'],
  );
  await series.run(
    int.parse(options['edits'] ?? '80'),
    stops: options.containsKey('stop'),
  );
  stdout.writeln(jsonEncode({'program': name, ...series.summary}));
  return series.faults == 0 ? 0 : 1;
}

/// Makes the edit that is in a directory, and a smaller one if [small].
Future<int> _again(
  Uint8List platform,
  String directory, {
  required bool isFlutter,
  required bool small,
}) async {
  if (isFlutter) AppCompiler.target = FlutterTarget.new;
  final steps = <RealStep>[];
  final List<Directory> parts =
      Directory(directory).listSync().whereType<Directory>().toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  for (final part in parts) {
    final files = <String, String>{
      for (final f in part.listSync(recursive: true))
        if (f is File)
          f.path.substring(part.path.length).replaceAll(r'\', '/'): f
              .readAsStringSync(),
    };
    steps.add((
      program: steps.isEmpty
          ? RealProgram(files)
          : steps.last.program.withFiles(files),
      restart: part.path.contains('-restart'),
      reject: part.path.contains('-reject'),
      hasErrors: part.path.contains('-errors'),
    ));
  }
  var fault = RealFault(steps);
  final shrinker = Shrinker(
    platform,
    tracksWidgets: isFlutter,
    log: small ? stdout.writeln : null,
  );
  if (small) {
    fault = await shrinker.shrink(fault);
    Map<String, String> before = const {};
    for (final (int i, RealStep step) in fault.steps.indexed) {
      if (i > 0) stdout.writeln('======== ${_stepName(i, step)}');
      step.program.files.forEach((path, text) {
        if (path.endsWith('.dart') && before[path] != text) {
          stdout.writeln('---- $path\n$text');
        }
      });
      before = step.program.files;
    }
  }
  final String? difference = await shrinker.faultOf(fault);
  stdout.writeln(difference ?? 'the two are the same');
  return difference == null ? 0 : 1;
}

/// The folder of a step of a fault: its number, and what the app did.
String _stepName(int number, RealStep step) => [
  '$number'.padLeft(3, '0'),
  if (step.restart) 'restart',
  if (step.reject) 'reject',
  if (step.hasErrors) 'errors',
].join('-');

/// The files of all packages by path, and the package configuration.
Map<String, String> _load(String packages, String? flutter) {
  final files = <String, String>{};
  final config = <Map<String, String>>[];
  void add(String name, String directory) {
    final String pubspec = File('$directory/pubspec.yaml').readAsStringSync();
    final RegExpMatch version = RegExp(
      r'''^\s+sdk:\s*["']?[>=^]*(\d+\.\d+)''',
      multiLine: true,
    ).firstMatch(pubspec)!;
    config.add({
      'name': name,
      'rootUri': '$name/',
      'packageUri': 'lib/',
      'languageVersion': version[1]!,
    });
    final lib = Directory('$directory/lib');
    final List<String> paths = [
      for (final f in lib.listSync(recursive: true))
        if (f is File && f.path.endsWith('.dart')) f.path,
    ]..sort();
    for (final path in paths) {
      final String inside = path
          .substring(lib.path.length)
          .replaceAll(r'\', '/');
      files['/$name/lib$inside'] = File(path).readAsStringSync();
    }
  }

  final List<String> directories = [
    for (final d in Directory(packages).listSync())
      if (d is Directory) d.path,
  ]..sort();
  for (final directory in directories) {
    add(directory.split(RegExp(r'[/\\]')).last, directory);
  }
  if (flutter != null) add('flutter', '$flutter/packages/flutter');
  config.add({'name': 'app', 'rootUri': 'app/', 'packageUri': 'lib/'});
  files['/packages.json'] = jsonEncode({
    'configVersion': 2,
    'packages': config,
  });
  return files;
}

/// What the edits of one kind came to.
class _Row {
  int made = 0;
  int withErrors = 0;
  int wide = 0;
  int stock = 0;
  int reload = 0;

  List<int> get numbers => [made, withErrors, wide, stock, reload];
}

/// What makes the steps: both compilers, or one or none for what it costs.
abstract interface class _Steps {
  Counts get counts;
  List<String> get errors;
  Future<String?> take(Step step);
}

class _Both implements _Steps {
  _Both(this._session);

  final Session _session;

  @override
  Counts get counts => _session.counts;

  @override
  List<String> get errors => _session.errors;

  @override
  Future<String?> take(Step step) => _session.take(step);
}

class _Alone implements _Steps {
  _Alone(this._files, this._compiler);

  final TestFiles _files;
  final AppCompiler? _compiler;
  final Set<String> _rejected = {};

  @override
  final Counts counts = Counts();

  @override
  List<String> get errors => _compiler?.errors ?? const [];

  @override
  Future<String?> take(Step step) async {
    counts.same++;
    final Set<String> changed = _files.replace(step.files);
    final AppCompiler? compiler = _compiler;
    if (compiler == null) return null;
    if (step.restart) compiler.restart();
    compiler.invalidate({...changed, ..._rejected});
    _rejected.addAll(changed);
    await compiler.compile();
    if (errors.isNotEmpty) {
      counts.withErrors++;
    } else if (step.reject) {
      await compiler.reject();
    } else {
      compiler.accept();
      _rejected.clear();
    }
    // The errors come without libraries, and the next step gives them all.
    if (errors.isEmpty) counts.reloadLibraries += compiler.libraries;
    if (compiler.wide case final String why) {
      final String kind = why.split(' ').first;
      counts.wide[kind] = (counts.wide[kind] ?? 0) + 1;
    }
    return null;
  }
}

/// A session of edits over one app.
class RealSeries {
  RealSeries(
    this._platform,
    Map<String, String> packages,
    this._roots, {
    required int seed,
    required this.tracksWidgets,
    this.only,
    this.log,
    this.save,
    this.alone,
  }) : _first = RealProgram(packages),
       _seed = seed,
       _source = EditSource(seed, ProgramIndex());

  static const _entry = '/app/lib/main.dart';

  final Uint8List _platform;
  final RealProgram _first;
  final List<String> _roots;
  final int _seed;
  final EditSource _source;
  final bool tracksWidgets;
  final String? only;
  final void Function(String)? log;
  final String? save;

  /// `stock` or `reload`, when only that one compiles, or `none`.
  final String? alone;

  int faults = 0;
  final Map<String, int> _stock = {};
  final Map<String, _Row> _kinds = {};
  final Map<String, _Row> _places = {};
  final Map<String, int> _sessions = {};
  final _counts = Counts();
  var _uses = 0;
  var _files = 0;

  Map<String, Object?> get summary => {
    'seed': _seed,
    'files': _files,
    'uses': _uses,
    'same': _counts.same,
    'withErrors': _counts.withErrors,
    'faults': faults,
    'missed': _counts.missed,
    'told': _counts.fell,
    'stock': _stock,
    'stockLibraries': _counts.stockLibraries,
    'reloadLibraries': _counts.reloadLibraries,
    'wide': _counts.wide,
    'messages': [
      _counts.fewerMessages,
      _counts.moreMessages,
      _counts.otherContext,
    ],
    'sessions': _sessions,
    'kinds': {
      for (final MapEntry(:key, :value) in _kinds.entries) key: value.numbers,
    },
    'places': {
      for (final MapEntry(:key, :value) in _places.entries) key: value.numbers,
    },
  };

  /// The app over the packages, without the lines that do not compile.
  Future<RealProgram> _start() async {
    final ProgramIndex index = _source.index;
    final List<String> roots = [
      for (final root in _roots) root.replaceFirst('/', '/lib/'),
    ].map((path) => '/$path').toList();
    final RealProgram imports = _first.withFiles({
      _entry: [
        for (final root in roots) "import '${ProgramIndex.uri(root)}';\n",
      ].join(),
    });
    final Set<String> reached = index.reach(imports, _entry)..remove(_entry);
    RealProgram program = _first.withFiles(
      appOf(index, seed: _seed, publicPaths: roots, reached: reached),
    );
    final files = TestFiles(_platform, tracksWidgets: tracksWidgets)
      ..replace(program.files);
    final compiler = AppCompiler(files, stock: true);
    for (var round = 0; ; round++) {
      await stockCompile(compiler);
      if (compiler.errors.isEmpty) break;
      final Map<String, String> changed = _without(program, compiler.errors);
      if (changed.isEmpty || round > 40) {
        throw StateError('The app does not compile: ${compiler.errors.first}');
      }
      program = program.withFiles(changed);
      compiler.invalidate(files.replace(program.files));
    }
    final List<String> paths = index.reach(program, _entry).toList()..sort();
    _source.paths = paths;
    _files = paths.length;
    for (final path in paths) {
      if (path.startsWith('/app/')) {
        _uses += '\n'.allMatches(program.files[path]!).length;
      }
    }
    return program;
  }

  static final _place = RegExp(r'org-dartlang-test://(/app/\S+?\.dart):(\d+):');

  /// The files of the app in which [errors] are, without those lines.
  static Map<String, String> _without(
    RealProgram program,
    List<String> errors,
  ) {
    final Map<String, Set<int>> lines = {};
    for (final error in errors) {
      for (final RegExpMatch place in _place.allMatches(error).take(1)) {
        (lines[place[1]!] ??= {}).add(int.parse(place[2]!) - 1);
      }
    }
    return {
      for (final MapEntry(key: path, value: wrong) in lines.entries)
        path: [
          for (final (int i, String line)
              in program.files[path]!.split('\n').indexed)
            if (wrong.contains(i)) '' else line,
        ].join('\n'),
    };
  }

  Future<_Steps> _session(RealProgram program) async {
    if (alone == null) {
      return _Both(
        await Session.start(
          _platform,
          program.files,
          tracksWidgets: tracksWidgets,
        ),
      );
    }
    final files = TestFiles(_platform, tracksWidgets: tracksWidgets)
      ..replace(program.files);
    if (alone == 'none') return _Alone(files, null);
    final compiler = AppCompiler(files, stock: alone == 'stock');
    await compiler.compile();
    compiler.accept();
    return _Alone(files, compiler);
  }

  void _count(String what) => _sessions[what] = (_sessions[what] ?? 0) + 1;

  /// Makes [edits] edits, and starts a new session after each fault.
  Future<void> run(int edits, {bool stops = false}) async {
    RealProgram now = await _start();
    log?.call('$_files files, $_uses lines of uses');
    _Steps session = await _session(now);
    List<RealStep> steps = [_begin(now)];
    var good = now;
    RealProgram? before;
    var brokenFor = 0;
    final List<String> kinds = only == null
        ? ([...EditSource.kinds]..shuffle(_source.random))
        : [only!];
    for (var i = 0, next = 0; i < edits; i++) {
      final made = <RealEdit>[];
      var after = now;
      var what = '';
      if (brokenFor > 0 && (brokenFor > 2 || !_source.once(4))) {
        after = good;
        what = 'cure';
      } else if (brokenFor == 0 && before != null && _source.once(6)) {
        after = before;
        what = 'undo';
      } else {
        Set<String>? about;
        for (var more = true; more && made.length < 3; more = _source.once(3)) {
          final String kind = kinds[next++ % kinds.length];
          if (only == null && !_source.isWanted(kind)) continue;
          final RealEdit? edit = _source.edit(after, kind, about: about);
          if (edit == null) continue;
          made.add(edit);
          about = edit.names;
          after = edit.after;
          _source.index.update(after, _source.paths);
        }
        if (made.isEmpty) continue;
        what = [for (final e in made) '${e.kind}: ${e.place.name} ${e.where}']
            .join(' + ');
      }
      _source.index.update(after, _source.paths);
      final step = Step(
        after.files,
        what: what,
        restart: _source.once(15),
        reject: _source.once(12),
      );
      final Counts counts = session.counts;
      final int wide = _sum(counts);
      final int stock = counts.stockLibraries;
      final int reload = counts.reloadLibraries;
      final int told = counts.fell;
      String? fault;
      StockFault? stockFault;
      try {
        fault = await session.take(step);
      } on StockFault catch (error) {
        stockFault = error;
      }
      final bool hasErrors = session.errors.isNotEmpty;
      steps.add((
        program: after,
        restart: step.restart,
        reject: step.reject && !hasErrors,
        hasErrors: hasErrors,
      ));
      final String state = [
        if (step.restart) 'restart',
        if (counts.fell > told) 'told',
        if (hasErrors)
          '${session.errors.length} errors'
        else if (step.reject)
          'rejected',
        'libraries ${counts.stockLibraries - stock}/${counts.reloadLibraries - reload}',
        if (_sum(counts) > wide) 'wide',
      ].join(', ');
      log?.call('$i $what ($state)');
      if (fault != null || stockFault != null) {
        if (fault != null) {
          faults++;
          stdout.writeln('FAULT seed $_seed, edit $i: $what ($state)\n$fault');
          _save('$_seed-$i', steps);
          if (stops) break;
        } else {
          final kind = stockFault!.isCrash ? 'crashed' : 'was wrong';
          _stock[kind] = (_stock[kind] ?? 0) + 1;
          stdout.writeln(
            'STOCK $kind, seed $_seed, edit $i: $what\n${stockFault.what}',
          );
        }
        _counts.add(counts);
        // From what the stock compiler takes: the last program without errors.
        now = fault != null && !hasErrors ? after : good;
        good = now;
        before = null;
        brokenFor = 0;
        session = await _session(now);
        steps = [_begin(now)];
        continue;
      }
      for (final edit in made) {
        for (final _Row row in [
          _kinds[edit.kind] ??= _Row(),
          _places[edit.place.name] ??= _Row(),
        ]) {
          row
            ..made += 1
            ..withErrors += hasErrors ? 1 : 0
            ..wide += _sum(counts) - wide
            ..stock += counts.stockLibraries - stock
            ..reload += counts.reloadLibraries - reload;
        }
      }
      if (made.isEmpty) _count(what);
      if (made.length > 1) _count('${made.length} at once');
      if (step.restart) _count('restart');
      if (step.reject && !hasErrors) _count('reject');
      if (hasErrors) {
        brokenFor++;
      } else {
        brokenFor = 0;
        before = made.isEmpty ? null : good;
        good = after;
      }
      now = after;
    }
    _counts.add(session.counts);
  }

  static RealStep _begin(RealProgram program) =>
      (program: program, restart: false, reject: false, hasErrors: false);

  static int _sum(Counts counts) =>
      counts.wide.values.fold(0, (sum, count) => sum + count);

  /// Writes [steps], each with the files that it changes.
  void _save(String name, List<RealStep> steps) {
    final String? directory = save;
    if (directory == null) return;
    Map<String, String> before = const {};
    for (final (int i, RealStep step) in steps.indexed) {
      final folder = '$directory/$name/${_stepName(i, step)}';
      Directory(folder).createSync(recursive: true);
      for (final String path in ['/packages.json', ..._source.paths]) {
        final String text = step.program.files[path]!;
        if (before[path] == text) continue;
        File('$folder$path')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(text);
      }
      before = step.program.files;
    }
  }
}
