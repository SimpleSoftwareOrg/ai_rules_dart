// A generated package and a random series of edits to it, for the test that a
// module compiled from the state a worker kept is the one a compile from
// scratch writes (see `module_compiler_test.dart`).

import 'dart:math' show Random;

/// The package `kedit` and its dependency `kdep`, as text, and the edits.
///
/// Library `l<i>` imports up to three before it, extends the class, reads the
/// constant and calls the functions of one of them, and every tenth is in an
/// import cycle with the next. Some have a part, one of every eight is
/// generated: it is below [generatedRoot], where the build writes files. Every
/// fifth uses a library of `kdep` that `kedit` may list too ([shared]), and one
/// may import that library's part, which only a library left out can. Some are
/// not for the target, or lack a file, and are left out ([_webSources]).
///
/// No class extends one and implements another that disagree about the
/// parameters of a member: a second such class over the first loses a default
/// value in a compile from scratch, and not after an edit
/// (https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1789).
class EditSeries {
  EditSeries(
    int seed,
    int libraries, {
    this.inputsEvery = 0,
    this.shares = true,
  }) : _random = Random(seed) {
    for (var i = 0; i < libraries; i++) {
      _add();
    }
  }

  static const generatedRoot = 'gen';

  /// Whether `kedit` ever lists a file of `kdep`, or imports a part of it: most
  /// of the package does not compile in groups then.
  final bool shares;

  /// Every how many steps the first edit is one of an input other than the
  /// module's own sources, and no other edit is; with 0 one edit in eight is.
  final int inputsEvery;
  int _steps = 0;

  final Random _random;
  final List<_Library> _libraries = [];
  int _shape = 0;
  int _depApi = 0;
  int _depBody = 0;
  int _sharedBody = 0;
  int _sharedPart = 0;
  bool _importsPart = false;
  int _renamed = 0;
  int _webBody = 0;
  bool _webFits = false;
  bool _webUsed = false;
  bool _late = false;
  bool _orphan = true;
  bool _adopted = false;
  int _splits = 0;
  bool _split = false;
  bool _gained = false;
  _Library? _broken;

  /// Whether `FLAG` is defined: a constant and a conditional import read it.
  bool flag = false;

  /// Whether the package has an error, which the next [step] corrects.
  bool get broken => _broken != null;

  /// The files of `kdep` that are sources of `kedit` too.
  final Set<String> shared = {};

  /// Whether [shared] has a part of a library of `kdep`.
  bool get sharesPart => shared.contains(_sharedPartFile);

  /// Whether a library imports that part.
  bool get importsPart => _importsPart;

  /// The language version of `kedit`.
  String version = '3.8';

  /// Whether `kdep` is the newer of its two releases.
  bool newDependency = false;

  int get length => _libraries.length;

  /// The kinds of the edits of the last [step].
  final Set<String> kinds = {};

  void _add() {
    final int i = _libraries.length;
    _libraries.add(
      _Library(
        name: 'l${'$i'.padLeft(4, '0')}',
        imports: {
          for (var k = 0; k < 3 && i > 0; k++)
            i - 1 - _random.nextInt(i < 12 ? i : 12),
        },
        part: i % 6 == 1,
        generated: i % 8 == 5,
      ),
    );
  }

  /// The edits, by name; the ones to the module's own sources, and to which
  /// they are, come first.
  static const _own = [
    'body',
    'body',
    'arrow',
    'signature',
    'constant',
    'comment',
    'enum',
    'extension',
    'mixin',
    'field',
    'partBody',
    'untouched',
    'error',
    'import',
    'part',
    'addFile',
    'addFile',
    'addUsedFile',
    'removeFile',
    'renameFile',
    'moveFile',
    'share',
    'share',
    'sharedBody',
    'sharedPart',
    'importsPart',
    'web',
    'webBody',
    'webUsed',
    'late',
    'orphan',
    'adopted',
    'splits',
    'split',
    'gained',
  ];
  static const _inputs = [
    'depBody',
    'depApi',
    'depShape',
    'depVersion',
    'version',
    'flag',
  ];

  /// Makes one to three edits and returns their names.
  String step() {
    kinds.clear();
    if (_broken case final _Library library) {
      _broken = null;
      library.broken = false;
      kinds.add('corrected');
      return 'corrected';
    }
    _steps++;
    return [
      for (var k = 0; k <= _random.nextInt(3); k++)
        _edit(
          (inputsEvery > 0
                  ? k > 0 || _steps % inputsEvery > 0
                  : _random.nextInt(8) > 0)
              ? _own[_random.nextInt(_own.length)]
              : _inputs[_random.nextInt(_inputs.length)],
        ),
    ].join('+');
  }

  String _edit(String name) {
    kinds.add(name);
    final int at = _random.nextInt(_libraries.length);
    final _Library library = _libraries[at];
    switch (name) {
      case 'body':
        library.body++;
      case 'arrow':
        library.arrow++;
      case 'signature':
        library.signature = (library.signature + 1) % 3;
      case 'constant':
        library.constant++;
      case 'comment':
        library.comments = (library.comments + 1) % 4;
      case 'enum':
        library.values = (library.values + 1) % 3;
      case 'extension':
        library.extension = !library.extension;
      case 'mixin':
        library.mixin++;
      case 'field':
        library.field = !library.field;
      case 'partBody':
        library.partBody++;
      case 'untouched':
        break;
      case 'error':
        // One error at a time, for the next step to correct.
        (_broken ??= library).broken = true;
      case 'part':
        library.part = !library.part;
      case 'addFile':
        _add();
      case 'addUsedFile':
        _add();
        library.later.add(_libraries.last);
      case 'renameFile':
        // Before or after the others, where the compile lists them.
        library.name = '${_random.nextBool() ? 'a' : 'z'}${_renamed++}';
      case 'moveFile':
        // The same URI in another root.
        library.generated = !library.generated;
      case 'removeFile':
        // The last library has no importer but its partner in a cycle.
        if (_libraries.length > 2) {
          final _Library gone = _libraries.removeLast();
          for (final _Library other in _libraries) {
            other.later.remove(gone);
          }
        }
        if (!_libraries.contains(_broken)) _broken = null;
      case 'import':
        if (at > 0) {
          final int other = _random.nextInt(at);
          if (!library.imports.remove(other) || library.imports.isEmpty) {
            library.imports.add(other);
          }
        }
      case 'share' when shares:
        final String file = const [
          _sharedFile,
          _sharedPartFile,
        ][_random.nextInt(2)];
        if (!shared.remove(file)) shared.add(file);
      case 'sharedBody':
        _sharedBody++;
      case 'sharedPart':
        _sharedPart++;
      case 'importsPart' when shares:
        _importsPart = !_importsPart;
      case 'web':
        _webFits = !_webFits;
      case 'webBody':
        _webBody++;
      case 'webUsed':
        _webUsed = !_webUsed;
      case 'late':
        _late = !_late;
      case 'orphan':
        _orphan = !_orphan;
      case 'adopted':
        _adopted = !_adopted;
      case 'splits':
        _splits++;
      case 'split':
        _split = !_split;
      case 'gained':
        _gained = !_gained;
      case 'depBody':
        _depBody++;
      case 'depApi':
        _depApi++;
      case 'depShape':
        _shape++;
      case 'depVersion':
        newDependency = !newDependency;
      case 'version':
        version = version == '3.8' ? '3.9' : '3.8';
      case 'flag':
        flag = !flag;
    }
    return '$name@$at';
  }

  /// The language version of `kdep`: another release of it has another one.
  String get dependencyVersion => newDependency ? '3.8' : '3.6';

  static const _sharedFile = 'kdep/lib/src/shared.dart';
  static const _sharedPartFile = 'kdep/lib/src/shared_p.dart';

  /// The sources of `kdep`, by path.
  Map<String, String> dependency() => {
    _sharedFile:
        '''
part 'shared_p.dart';

class Shared {
  const Shared([this.size = 5]) : list = const [1];

  final int size;
  final List<int> list;
}

const shared = Shared(7);

int sharedBody() {
  return $_sharedBody;
}
''',
    _sharedPartFile:
        '''
part of 'shared.dart';

int sharedPart() {
  return $_sharedPart;
}
''',
    'kdep/lib/kdep.dart':
        '''
export 'src/shape.dart';

const int depConst = ${_depApi ~/ 2};

int depFn(int x) {
  return x + $_depBody;
}

int depCount(List<int> list) {
  return list.fold(0, (_, ${newDependency ? '_' : '__'}) => 1);
}
${[for (var i = 0; i < _depApi; i++) 'int depMore$i() => $i;'].join('\n')}
''',
    'kdep/lib/src/shape.dart':
        '''
class Shape {
  const Shape() : tag = 'shape$_shape';

  final String tag;
}
''',
  };

  /// The sources of `kedit` that may be left out, and those that use them.
  Map<String, String> _webSources() => {
    'kedit/lib/src/web.dart':
        '''
${_webFits ? '' : "import 'dart:js_interop';\n"}import 'web_stub.dart';

part 'web_p.dart';

int web() {
  return webStub() + $_webBody;
}
''',
    'kedit/lib/src/web_p.dart': "part of 'web.dart';\n",
    'kedit/lib/src/web_stub.dart': 'int webStub() => ${_webBody ~/ 2};\n',
    'kedit/lib/src/web_api.dart': "export 'web.dart';\n",
    'kedit/lib/src/web_when.dart': '''
import 'web_stub.dart' if (dart.library.js_interop) 'web.dart';

int webWhen() => 1;
''',
    'kedit/lib/src/web_user.dart':
        '''
${_webUsed ? "import 'web_api.dart';\n" : ''}import 'web_stub.dart';

int webUser() => webStub()${_webUsed ? ' + web()' : ''};
''',
    'kedit/lib/src/web_users.dart': "export 'web_user.dart';\n",
    'kedit/lib/src/late_user.dart': "import 'late.dart';\n",
    if (_late) 'kedit/lib/src/late.dart': 'int late = $_webBody;\n',
    if (_orphan) 'kedit/lib/src/orphan.dart': "part of 'taker.dart';\n",
    'kedit/lib/src/taker.dart':
        '${_adopted && _orphan ? "part 'orphan.dart';\n" : ''}int taker = 0;\n',
    // Is left out, and names a library that is not.
    'kedit/lib/src/splits.dart': const [
      "import 'dart:js_interop';\npart 'split.dart';\n",
      "import 'dart:js_interop';\nimport 'package:kedit//src/split.dart';\n",
      "import 'gone.dart';\npart 'split.dart';\n",
    ][_splits % 3],
    'kedit/lib/src/split.dart': _split
        ? "part of 'splits.dart';\n"
        : 'int split = $_webBody;\n',
    'kedit/lib/src/part_user.dart':
        '''
${_importsPart ? "import 'package:kdep/src/shared_p.dart';\n" : ''}
int partUser() => ${_importsPart ? 'sharedPart()' : '0'};
''',
    // A part that becomes a library, and back.
    'kedit/lib/src/gained.dart': _gained
        ? "part of 'gains.dart';\n"
        : 'int gained = 0;\n',
    'kedit/lib/src/gains.dart': _gained
        ? "part 'gained.dart';\n"
        : 'int gains = 0;\n',
  };

  /// The sources of `kedit`, by path.
  Map<String, String> sources() {
    final files = <String, String>{
      'kedit/lib/kedit.dart': [
        for (var i = 0; i < length; i += 3)
          "export 'src/${_libraries[i].name}.dart';\n",
      ].join(),
      'kedit/lib/src/when_a.dart': "String when() => 'a';\n",
      'kedit/lib/src/when_b.dart': "String when() => 'b';\n",
      ..._webSources(),
    };
    for (final (int i, _Library library) in _libraries.indexed) {
      final root = library.generated ? '$generatedRoot/' : '';
      final path = '${root}kedit/lib/src/${library.name}';
      files['$path.dart'] = library.text(i, _libraries);
      if (library.part) {
        files['${path}_p.dart'] =
            '''
part of '${library.name}.dart';

int inPart$i() {
  return ${library.partBody};
}
''';
      }
    }
    return files;
  }
}

class _Library {
  _Library({
    required this.name,
    required this.imports,
    required this.part,
    required this.generated,
  });

  /// The name of its file.
  String name;
  final Set<int> imports;

  /// Libraries after it which it calls too.
  final List<_Library> later = [];
  bool generated;
  bool part;
  int body = 0;
  int arrow = 0;
  int signature = 0;
  int constant = 0;
  int comments = 0;
  int values = 0;
  int mixin = 0;
  int partBody = 0;
  bool extension = false;
  bool field = false;
  bool broken = false;

  String text(int i, List<_Library> libraries) {
    final int length = libraries.length;
    final List<int> before = [
      for (final int j in imports)
        if (j < i) j,
    ]..sort();
    // Library 3 of every ten and the next import each other.
    final int? next = i % 10 == 3 && i + 1 < length ? i + 1 : null;
    final calls = <int>[
      ...before,
      for (final _Library library in later) libraries.indexOf(library),
    ];
    final all = <int>{?next, if (i % 10 == 4) i - 1, ...calls};
    final int? up = before.isEmpty ? null : before.last;
    final result = signature == 1 ? 'num' : 'int';
    final more = signature == 2 ? ', [int y = 2]' : '';
    return '''
import 'package:kdep/kdep.dart';
${i % 5 == 1 ? "import 'package:kdep/src/shared.dart';\n" : ''}${i % 9 == 2 ? "import 'when_a.dart' if (FLAG) 'when_b.dart';\n" : ''}${[for (final int j in all) "import '${j.isEven ? 'package:kedit/src/' : ''}${libraries[j].name}.dart';\n"].join()}${part ? "part '${name}_p.dart';\n" : ''}
${'// A comment.\n' * comments}
class K$i extends ${up == null ? 'Shape' : 'K$up with M$up'} {
  ${up == null ? 'const K$i();' : 'K$i();'}
${field ? '\n  final int extra$i = $constant;\n' : ''}
  void add$i(List<int> list) {
    list.add($body);
  }

  int m$i(int x) {
    final list = <int>[for (var i = 0; i < x; i++) i * $body];
    return list.fold(depConst, (a, b) => a + b)${broken ? ' + nope' : ''};
  }
}

mixin M$i {
  int mm$i() {
    return $mixin;
  }
}

enum E$i { a, b${values > 0 ? ', c' : ''}${values > 1 ? ', d' : ''} }

const int c$i = ${up == null ? 'depConst' : 'c$up'} + $constant;
const shape$i = Shape();
const bool flag$i = ${i % 7 == 1 ? "bool.fromEnvironment('FLAG')" : 'false'};

$result f$i(int x$more) {
  num sum = K$i().m$i(x) + depFn(x) + depCount([x]) + $body;
${[for (final int j in calls) '  sum += f$j(x) + E$j.values.length;\n'].join()}${next == null ? '' : '  if (x < 0) sum += c$next;\n'}${part ? '  sum += inPart$i();\n' : ''}  return sum.toInt();
}

int a$i() => $arrow + c$i;

var inferred$i = f$i(1);
${up == null ? '' : 'var also$i = inferred$up;\n'}${i % 9 == 2 ? 'String when$i() => when();\n' : ''}${i % 5 == 1 ? 'const own$i = [Shared(), shared, Shared($values)];\n' : ''}
extension X$i on K$i {
  int ext$i() => a$i()${extension ? ' + 1' : ''};
${extension ? '\n  int more$i() => 2;\n' : ''}}
''';
  }
}
