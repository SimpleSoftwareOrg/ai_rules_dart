/// Random compiles for `DartKernel`: two small modules (`m0`, `m1`), each with
/// four libraries covering body edits, signature edits, compile errors,
/// `package_config.json` language-version switches, `part of` conflicts,
/// mixin member ordering, extension applicability, and defines.
library;

import 'dart:convert' show json;
import 'dart:math' show Random;

import 'package:late_read_driver/kept_state.dart';

const _bin = 'bazel-out/cfg/bin';
const _root = 'dart/tests/kept_state/mod';

enum _Edit {
  /// Change a function body inside a library (incremental recompile).
  body,

  /// Change a constant or return type that another library reads.
  signature,

  /// Introduce or clear a compile error in `b.dart`.
  error,

  /// Toggle `languageVersion` in `package_config.json` (catches `fbb3f659d`).
  langVersion,

  /// Toggle a second library declaring `part 'p.dart';` (catches `34990cf45`).
  partOfTwo,

  /// Edit a class applying a mixin + interface (catches `fa7a120d7`).
  mixinBody,

  /// Toggle whether `P1 extends P0` so an extension applies (catches `932af4d85`).
  extensionApply,

  /// Toggle a `-D` define (changes `_stateKey`).
  define,

  /// Switch between modules `m0` and `m1` (exercises multi-module cache/LRU).
  switchModule,
}

final class _ModuleData {
  _ModuleData(this.name, Random random)
    : bodyA = random.nextInt(5),
      bodyB = random.nextInt(5),
      bodyC = random.nextInt(5),
      bodyD = random.nextInt(5);

  final String name;
  int bodyA;
  int bodyB;
  int bodyC;
  int bodyD;
  bool sigIsString = false;
  bool hasError = false;
  bool newLangVersion = true;
  bool partOfTwo = false;
  bool mixinFlipped = false;
  bool extApplies = false;
  bool defineOn = false;

  _ModuleData copy() => _ModuleData(name, Random(0))
    ..bodyA = bodyA
    ..bodyB = bodyB
    ..bodyC = bodyC
    ..bodyD = bodyD
    ..sigIsString = sigIsString
    ..hasError = hasError
    ..newLangVersion = newLangVersion
    ..partOfTwo = partOfTwo
    ..mixinFlipped = mixinFlipped
    ..extApplies = extApplies
    ..defineOn = defineOn;
}

/// The inputs of a `DartKernel` request over two four-library modules.
final class ModuleEdits implements Edits {
  ModuleEdits(
    this._seed, {
    required this.platformPath,
    required this.target,
    required this.scheme,
    this._steps = const [],
  }) {
    final random = Random(_seed);
    _modules['m0'] = _ModuleData('m0', random);
    _modules['m1'] = _ModuleData('m1', random);
    for (final (int seed, _Edit kind) in _steps) {
      _apply(Random(seed), kind);
    }
  }

  final int _seed;
  final String platformPath;
  final String target;
  final String scheme;
  final List<(int, _Edit)> _steps;

  final Map<String, _ModuleData> _modules = {};
  String _active = 'm0';

  _ModuleData get _mod => _modules[_active]!;

  @override
  List<String> get edits => [
    for (var i = 0; i < 10; i++) _Edit.body.name,
    _Edit.signature.name,
    _Edit.error.name,
    _Edit.langVersion.name,
    _Edit.partOfTwo.name,
    _Edit.mixinBody.name,
    _Edit.extensionApply.name,
    _Edit.define.name,
    _Edit.switchModule.name,
  ];

  @override
  List<String> get requests => const ['m0', 'm1'];

  @override
  String get request => _active;

  @override
  String get edit => _last.name;
  _Edit _last = _Edit.body;

  @override
  String what = 'start';

  String _pkgPath(String name) => '$_root/$name';
  String _outDir(String name) => '$_bin/kept_state/$name';

  String _packageConfig(_ModuleData m) => json.encode({
    'configVersion': 2,
    'packages': [
      {
        'name': 'mod_${m.name}',
        'rootUri': '../',
        'packageUri': 'lib/',
        'languageVersion': m.newLangVersion ? '3.11' : '3.5',
      },
    ],
  });

  String _sourceA(_ModuleData m) {
    final sigType = m.sigIsString ? 'String' : 'int';
    final sigVal = m.sigIsString ? "'s${m.bodyA}'" : '${m.bodyA}';
    final p1Header = m.extApplies ? 'class P1 extends P0 {}' : 'class P1 {}';
    final partLine = m.partOfTwo ? "part 'p.dart';\n" : '';
    return '''
$partLine
$sigType valueA() => $sigVal;

class P0 {}
$p1Header

extension E0 on Function {
  String extCall() => 'e0';
}

extension E1 on void Function(P1) {
  String extCall() => 'e1';
}

String callExt(void Function(P1) f) => f.extCall();
''';
  }

  String _sourceB(_ModuleData m) {
    final errLine = m.hasError ? 'final int bad = "oops";' : '';
    return '''
import 'a.dart';

String valueB() => '\${valueA()}-b${m.bodyB}';
$errLine
''';
  }

  String _sourceC(_ModuleData m) {
    final bodyVal = m.mixinFlipped
        ? 'final x = ${m.bodyC} + 1; return x;'
        : 'return ${m.bodyC};';
    return '''
part 'p.dart';

abstract interface class I {
  int first();
  int second();
}

mixin M implements I {
  @override
  int first() => 1;
  @override
  int second() => 2;
}

class Impl with M {
  int own() {
    $bodyVal
  }
}
''';
  }

  String _sourceD(_ModuleData m) => 'int valueD() => ${m.bodyD};\n';

  String _sourceP(_ModuleData m) =>
      "part of 'c.dart';\nint partHelper() => ${m.bodyC};\n";

  @override
  Request get now {
    final _ModuleData m = _mod;
    final String dir = _pkgPath(m.name);
    final String out = _outDir(m.name);
    final pkgConfig = '$dir/.dart_tool/package_config.json';
    final files = <String, String>{
      pkgConfig: _packageConfig(m),
      '$dir/lib/a.dart': _sourceA(m),
      '$dir/lib/b.dart': _sourceB(m),
      '$dir/lib/c.dart': _sourceC(m),
      '$dir/lib/d.dart': _sourceD(m),
      '$dir/lib/p.dart': _sourceP(m),
    };
    final sources = ['a.dart', 'b.dart', 'c.dart', 'd.dart', 'p.dart'];
    return (
      arguments: [
        '--target',
        target,
        '--dart-sdk-summary',
        platformPath,
        '--packages-file',
        pkgConfig,
        '--multi-root-scheme',
        scheme,
        '--target-label',
        '//dart/tests/kept_state:${m.name}',
        if (m.defineOn) '-DMOD_FLAG=on',
        for (final file in sources) ...[
          '--source',
          'package:mod_${m.name}/$file',
          '--input-source',
          '$dir/lib/$file',
        ],
        '--output',
        '$out/kmod',
        '--output-outline',
        '$out/outline',
        '--excluded-output',
        '$out/excluded.txt',
        '--unused-inputs-list',
        '$out/unused.txt',
      ],
      files: files,
      outputs: {
        '$out/kmod': true,
        '$out/outline': true,
        '$out/excluded.txt': false,
        '$out/unused.txt': false,
      },
      unusedInputs: '$out/unused.txt',
    );
  }

  /// A copy of [request] with its own output directory so a cancelled request
  /// never writes into the directory the next request clears and reads.
  static Request forCancel(Request request, int id) {
    final cancelOut = '$_bin/kept_state/cancel_$id';
    final args = <String>[...request.arguments];
    for (var i = 0; i < args.length - 1; i++) {
      switch (args[i]) {
        case '--output':
          args[i + 1] = '$cancelOut/kmod';
        case '--output-outline':
          args[i + 1] = '$cancelOut/outline';
        case '--excluded-output':
          args[i + 1] = '$cancelOut/excluded.txt';
        case '--unused-inputs-list':
          args[i + 1] = '$cancelOut/unused.txt';
        case '--target-label':
          args[i + 1] = '//dart/tests/kept_state:cancel_$id';
      }
    }
    return (
      arguments: args,
      files: request.files,
      outputs: {
        '$cancelOut/kmod': true,
        '$cancelOut/outline': true,
        '$cancelOut/excluded.txt': false,
        '$cancelOut/unused.txt': false,
      },
      unusedInputs: '$cancelOut/unused.txt',
    );
  }

  /// Extracts `--target-label` for matching timing lines.
  static String labelOf(Request request) {
    final int at = request.arguments.indexOf('--target-label');
    return request.arguments[at + 1];
  }

  /// Extracts `--dart-sdk-summary`, `--target`, and `--multi-root-scheme` from
  /// a `DartKernel` action.
  static ({String platformPath, String target, String scheme}) fromAction(
    List<String> args,
  ) {
    String flag(String name, String fallback) {
      final int at = args.indexOf(name);
      return at >= 0 && at + 1 < args.length ? args[at + 1] : fallback;
    }

    return (
      platformPath: flag('--dart-sdk-summary', ''),
      target: flag('--target', 'vm'),
      scheme: flag('--multi-root-scheme', 'bazel-root'),
    );
  }

  @override
  ModuleEdits step(Random random, String kind) => ModuleEdits(
    _seed,
    platformPath: platformPath,
    target: target,
    scheme: scheme,
    steps: [..._steps, (random.nextInt(1 << 32), _Edit.values.byName(kind))],
  );

  void _apply(Random random, _Edit kind) {
    _last = kind;
    final _ModuleData m = _mod;
    // Clear rare failing states on the next edit so >75% of requests succeed.
    if (kind != _Edit.error) m.hasError = false;
    if (kind != _Edit.partOfTwo) m.partOfTwo = false;
    switch (kind) {
      case _Edit.body:
        switch (random.nextInt(4)) {
          case 0:
            m.bodyA = (m.bodyA + 1 + random.nextInt(4)) % 10;
            what = '${m.name}/a.dart body ${m.bodyA}';
          case 1:
            m.bodyB = (m.bodyB + 1 + random.nextInt(4)) % 10;
            what = '${m.name}/b.dart body ${m.bodyB}';
          case 2:
            m.bodyC = (m.bodyC + 1 + random.nextInt(4)) % 10;
            what = '${m.name}/c.dart body ${m.bodyC}';
          default:
            m.bodyD = (m.bodyD + 1 + random.nextInt(4)) % 10;
            what = '${m.name}/d.dart body ${m.bodyD}';
        }
      case _Edit.signature:
        m.sigIsString = !m.sigIsString;
        final type = m.sigIsString ? 'String' : 'int';
        what = '${m.name}/a.dart signature is $type';
      case _Edit.error:
        m.hasError = !m.hasError;
        what = '${m.name}/b.dart error is ${m.hasError}';
      case _Edit.langVersion:
        m.newLangVersion = !m.newLangVersion;
        final version = m.newLangVersion ? '3.11' : '3.5';
        what = '${m.name} languageVersion is $version';
      case _Edit.partOfTwo:
        m.partOfTwo = !m.partOfTwo;
        what = '${m.name} partOfTwo is ${m.partOfTwo}';
      case _Edit.mixinBody:
        m.mixinFlipped = !m.mixinFlipped;
        m.bodyC = (m.bodyC + 1) % 10;
        what = '${m.name}/c.dart mixin body ${m.mixinFlipped}';
      case _Edit.extensionApply:
        m.extApplies = !m.extApplies;
        what = '${m.name}/a.dart extApplies is ${m.extApplies}';
      case _Edit.define:
        m.defineOn = !m.defineOn;
        what = '${m.name} define is ${m.defineOn}';
      case _Edit.switchModule:
        _active = _active == 'm0' ? 'm1' : 'm0';
        what = 'switches to $_active';
    }
  }
}
