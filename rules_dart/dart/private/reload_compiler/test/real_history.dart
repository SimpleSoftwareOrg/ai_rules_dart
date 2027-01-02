/// The commits of an app in git, as the saves that a person makes.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' show max, min;
import 'dart:typed_data';

import 'real_source.dart';

/// A commit: what it changed, from the files `before` to the files `after`.
typedef AppCommit = ({
  String id,
  Map<String, String> before,
  Map<String, String> after,
});

/// The Dart files of an app at the commits of its repository.
class AppHistory {
  AppHistory(this._repository, this._folders);

  final String _repository;

  /// The folders of its packages in the repository, by the path of their files
  /// in the program: `/app/lib/` from `lib/`.
  final Map<String, String> _folders;

  List<String> _git(List<String> arguments) {
    final ProcessResult result = Process.runSync('git', [
      '-c',
      'safe.directory=*',
      '-C',
      _repository,
      ...arguments,
    ], stdoutEncoding: utf8);
    if (result.exitCode != 0) throw StateError('git: ${result.stderr}');
    return const LineSplitter().convert(result.stdout as String);
  }

  /// The commits that lead to [to], the oldest first, along the side of a merge
  /// where the work was done.
  List<String> commits(String to, int count) {
    final parents = <String, List<String>>{};
    String? at;
    for (final String line in _git(['log', '--format=%H %P', to])) {
      final List<String> ids = line.trim().split(' ');
      at ??= ids.first;
      parents[ids.first] = ids.sublist(1);
    }
    final Set<String> changing = {
      ..._git([
        'log',
        '--format=%H',
        '--no-merges',
        to,
        '--',
        ..._folders.values,
      ]),
    };
    final result = <String>[];
    while (at != null && result.length < count) {
      if (changing.contains(at)) result.add(at);
      at = parents[at]?.lastOrNull;
    }
    return [...result.reversed];
  }

  /// The files at [commit], by their path in the program.
  Future<Map<String, String>> files(String commit) async {
    final List<(String, String)> names = [
      for (final MapEntry(key: inside, value: folder) in _folders.entries)
        for (final String name in _git([
          'ls-tree', '-r', '--name-only', commit, '--', folder, //
        ]))
          if (name.endsWith('.dart'))
            ('$inside${name.substring(folder.length)}', name),
    ];
    final Process git = await Process.start('git', [
      '-c', 'safe.directory=*', '-C', _repository, 'cat-file', '--batch', //
    ]);
    final Future<List<int>> all = git.stdout
        .fold(BytesBuilder(copy: false), (to, data) => to..add(data))
        .then((to) => to.takeBytes());
    for (final (_, String name) in names) {
      git.stdin.writeln('$commit:$name');
    }
    await git.stdin.close();
    final List<int> bytes = await all;
    final files = <String, String>{};
    var at = 0;
    for (final (String path, _) in names) {
      final int line = bytes.indexOf(10, at);
      final int size = int.parse(
        ascii.decode(bytes.sublist(at, line)).split(' ').last,
      );
      files[path] = utf8.decode(
        bytes.sublist(line + 1, line + 1 + size),
        allowMalformed: true,
      );
      at = line + size + 2;
    }
    return files;
  }

  /// The pieces in which the files of `before` and `after` differ.
  Map<String, List<Hunk>> changes(AppCommit commit) {
    final result = <String, List<Hunk>>{};
    final Directory work = Directory.systemTemp.createTempSync('history');
    try {
      for (final String path in {...commit.before.keys, ...commit.after.keys}) {
        final String? old = commit.before[path];
        final String? now = commit.after[path];
        if (old == now) continue;
        if (old == null || now == null) {
          result[path] = const [];
          continue;
        }
        final a = File('${work.path}/a')..writeAsStringSync(old);
        final b = File('${work.path}/b')..writeAsStringSync(now);
        final ProcessResult diff = Process.runSync('git', [
          'diff', '--no-index', '-U0', '--inter-hunk-context=2', //
          '--no-color', '--no-ext-diff', a.path, b.path,
        ], stdoutEncoding: utf8);
        final List<Hunk> hunks = Hunk.parse(
          (diff.stdout as String).split('\n'),
        );
        result[path] = Hunk.apply(old, hunks) == now ? hunks : const [];
      }
    } finally {
      work.deleteSync(recursive: true);
    }
    return result;
  }
}

/// Lines of a file with others in their place.
class Hunk {
  Hunk(this.start, this.count, this.newStart, this.lines);

  /// The first line that goes, from nothing, and how many go.
  final int start;
  final int count;
  final int newStart;
  final List<String> lines;

  static final _head = RegExp(r'^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@');

  static List<Hunk> parse(List<String> diff) {
    final result = <Hunk>[];
    for (final line in diff) {
      if (_head.firstMatch(line) case final RegExpMatch m) {
        final int count = int.parse(m[2] ?? '1');
        final int newCount = int.parse(m[4] ?? '1');
        result.add(
          Hunk(
            int.parse(m[1]!) - (count == 0 ? 0 : 1),
            count,
            int.parse(m[3]!) - (newCount == 0 ? 0 : 1),
            [],
          ),
        );
      } else if (result.isNotEmpty &&
          (line.startsWith('+') || line.startsWith(' '))) {
        result.last.lines.add(line.substring(1));
      }
    }
    return result;
  }

  static String apply(String text, Iterable<Hunk> hunks) {
    final List<String> lines = text.split('\n');
    for (final hunk in [...hunks]..sort((a, b) => b.start.compareTo(a.start))) {
      lines.replaceRange(hunk.start, hunk.start + hunk.count, hunk.lines);
    }
    return lines.join('\n');
  }
}

/// What a person changes before the file is saved: a declaration, or a file
/// that is new, goes or has another form.
class Save {
  Save(this.path, this.hunks);

  final String path;

  /// The lines, or none for all of the file.
  final List<Hunk> hunks;

  /// Files that a generator writes along with it.
  final List<String> others = [];

  /// Names that it declares, and that it takes away.
  final Set<String> adds = {};
  final Set<String> removes = {};

  /// Words that come with it, and words that go.
  final Set<String> comes = {};
  final Set<String> goes = {};

  /// Whether it brings imports, or only takes some away.
  bool isImport = false;
  bool isImportGone = false;

  void take(Save other) {
    hunks.addAll(other.hunks);
    adds.addAll(other.adds);
    removes.addAll(other.removes);
    comes.addAll(other.comes);
    goes.addAll(other.goes);
    isImport = isImport || other.isImport;
    isImportGone = !isImport && (isImportGone || other.isImportGone);
  }

  String get what =>
      '${path.split('/').last}${hunks.isEmpty ? '' : ':${hunks.first.newStart + 1}'}';
}

final _word = RegExp(r'[A-Za-z_$][\w$]*');
final _directive = RegExp(r'^\s*(import|export|part)\s');
final _generated = RegExp(r'\.(g|freezed|gr|mocks|gen)\.dart$|/generated/');

/// The names that [text] declares, with the line of each: also parameters, as
/// callers name them.
List<(String, int)> _declared(String text) {
  final starts = <int>[0];
  for (int i = text.indexOf('\n'); i >= 0; i = text.indexOf('\n', i + 1)) {
    starts.add(i + 1);
  }
  int line(int offset) {
    var low = 0;
    int high = starts.length;
    while (high - low > 1) {
      final int middle = (low + high) ~/ 2;
      starts[middle] <= offset ? low = middle : high = middle;
    }
    return low;
  }

  return [
    for (final Place p in ParsedFile(text).places)
      if (!p.kind.isDirective) ...[
        (p.name, line(p.nameToken.charOffset)),
        for (final Parameter one in p.parameterList)
          if (one.name case final token?)
            (token.lexeme, line(token.charOffset)),
      ],
  ];
}

const Set<Kind> _types = {
  Kind.classType,
  Kind.mixin,
  Kind.extension,
  Kind.extensionType,
  Kind.enumType,
};

/// The lines of the members of [text], each from its first to its last.
List<(int, int)> _members(String text) {
  final result = <(int, int)>[];
  for (final Place p in ParsedFile(text).places) {
    if (p.kind.isDirective || _types.contains(p.kind)) continue;
    final int from = '\n'
        .allMatches(text.substring(0, p.first.charOffset))
        .length;
    final int to =
        from +
        '\n'
            .allMatches(text.substring(p.first.charOffset, p.last.charOffset))
            .length;
    result.add((from, to));
  }
  return result;
}

/// The saves of [commit], file by file and from top to bottom; each has the
/// changes of one member.
List<Save> savesOf(AppCommit commit, Map<String, List<Hunk>> changes) {
  final result = <Save>[];
  final made = <String, Save>{};
  final List<String> paths = [...changes.keys]..sort();
  for (final path in paths) {
    final List<Hunk> hunks = changes[path]!;
    final String before = commit.before[path] ?? '';
    final String after = commit.after[path] ?? '';
    final groups = <Save>[];
    if (hunks.isEmpty || _generated.hasMatch(path)) {
      groups.add(Save(path, []));
    } else {
      final List<(int, int)> members = _members(after);
      int? last;
      for (final hunk in hunks) {
        final int end = hunk.newStart + max(0, hunk.lines.length - 1);
        final int member = members.indexWhere(
          (m) => m.$1 <= hunk.newStart && end <= m.$2,
        );
        if (member >= 0 && member == last) {
          groups.last.hunks.add(hunk);
        } else {
          groups.add(Save(path, [hunk]));
        }
        last = member;
      }
    }
    final List<(String, int)> old = _declared(before);
    final List<(String, int)> now = _declared(after);
    final Set<String> oldNames = {for (final (String name, _) in old) name};
    final Set<String> newNames = {for (final (String name, _) in now) name};
    final List<String> oldLines = before.split('\n');
    for (final save in groups) {
      bool isIn(int line, int start, int count) =>
          line >= start && line < start + count;
      final bool whole = save.hunks.isEmpty;
      save
        ..adds.addAll([
          for (final (String name, int line) in now)
            if (!oldNames.contains(name) &&
                (whole ||
                    save.hunks.any(
                      (h) => isIn(line, h.newStart, h.lines.length),
                    )))
              name,
        ])
        ..removes.addAll([
          for (final (String name, int line) in old)
            if (!newNames.contains(name) &&
                (whole || save.hunks.any((h) => isIn(line, h.start, h.count))))
              name,
        ]);
      final List<String> there = whole
          ? oldLines
          : [
              for (final Hunk h in save.hunks)
                ...oldLines.sublist(
                  h.start,
                  min(h.start + h.count, oldLines.length),
                ),
            ];
      final List<String> here = whole
          ? after.split('\n')
          : [for (final Hunk h in save.hunks) ...h.lines];
      Set<String> words(List<String> lines) => {
        for (final line in lines)
          for (final RegExpMatch m in _word.allMatches(line)) m[0]!,
      };
      final Set<String> a = words(there);
      final Set<String> b = words(here);
      save
        ..comes.addAll(b.difference(a))
        ..goes.addAll(a.difference(b));
      if (!whole) {
        save
          ..isImport = here.any(_directive.hasMatch)
          ..isImportGone = !save.isImport && there.any(_directive.hasMatch);
      }
    }
    _joinFields(groups);
    // A generator writes all its files at once.
    if (_generated.firstMatch(path)?[0] case final String generator) {
      final Save save = groups.single;
      final Save? first = made[generator];
      if (first != null) {
        first
          ..others.add(path)
          ..take(save);
        continue;
      }
      made[generator] = save;
    }
    result.addAll(groups);
  }
  return result;
}

/// A field and the constructor that sets it are one save: neither compiles
/// without the other.
void _joinFields(List<Save> saves) {
  for (var i = 0; i < saves.length; i++) {
    final Save one = saves[i];
    for (final other in [...saves]) {
      if (other == one || one.hunks.isEmpty || other.hunks.isEmpty) continue;
      final String text = [for (final Hunk hunk in other.hunks) ...hunk.lines]
          .join('\n');
      if (!one.adds.any((name) => text.contains('this.$name'))) continue;
      one.take(other);
      saves.remove(other);
      i = -1;
      break;
    }
  }
}

/// [saves] in the order that keeps the app without errors when it can: what
/// declares a name before what uses it, and the other way round when it goes.
List<Save> inOrder(List<Save> saves, AppCommit commit) {
  bool isNew(Save s) => !commit.before.containsKey(s.path);
  bool isGone(Save s) => !commit.after.containsKey(s.path);
  bool comesFirst(Save a, Save b) {
    if (isNew(a) && !isNew(b) || isGone(b) && !isGone(a)) return true;
    if (a.path == b.path) {
      if (a.isImport && !b.isImport || b.isImportGone && !a.isImportGone) {
        return true;
      }
    }
    final String parts = a.path.replaceFirst('.dart', '.');
    if (_generated.hasMatch(b.path) &&
        [b.path, ...b.others].any((path) => path.startsWith(parts))) {
      return true;
    }
    return a.adds.any(b.comes.contains) && !b.adds.any(a.comes.contains) ||
        b.removes.any(a.goes.contains) && !a.removes.any(b.goes.contains);
  }

  final left = [...saves];
  final result = <Save>[];
  while (left.isNotEmpty) {
    Save next = left.first;
    int fewest = left.length;
    for (final save in left) {
      final int before = left
          .where((other) => other != save && comesFirst(other, save))
          .length;
      if (before < fewest) {
        next = save;
        fewest = before;
      }
      if (before == 0) break;
    }
    left.remove(next);
    result.add(next);
  }
  return result;
}
