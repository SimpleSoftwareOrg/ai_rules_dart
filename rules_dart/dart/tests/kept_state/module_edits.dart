/// Random compiles for `DartKernel`: three modules (`base`, `mid`, `top`)
/// where `mid` depends on `base` and `top` depends on `mid` and `base`.
/// Covers body edits, signature/outline edits, constants, added/removed files,
/// renamed classes, dependency outlines under `bazel-out/`, late dependency
/// saves, environment defines and `--output-env-record`, `package_config.json`
/// language versions, `part of` conflicts, mixin member ordering, and
/// extension applicability.
library;

import 'dart:convert' show json;
import 'dart:math' show Random;

import 'package:late_read_driver/kept_state.dart';

const _bin = 'bazel-out/cfg/bin';
const _root = 'dart/tests/kept_state/mod';

/// Prefix for dependency source files carried inside a request's `files` so
/// `sameAsFresh` can pick them for late saves. The test wrapper compiles them
/// into real `outline/` inputs below `bazel-out/cfg/` before calling the
/// worker.
const depSourcePrefix = 'dep_src/';

enum _Edit {
  /// Change a function body inside the active module (incremental recompile).
  body,

  /// Change a return type that another library reads.
  signature,

  /// Introduce or clear a compile error in `top/lib/b.dart`.
  error,

  /// Toggle `languageVersion` in `package_config.json` (catches `fbb3f659d`).
  langVersion,

  /// Toggle `a.dart` declaring `part 'p.dart';` too (catches `34990cf45`).
  partOfTwo,

  /// Edit `Applied` in `c.dart` applying `Mix` (catches `fa7a120d7`).
  mixinBody,

  /// Toggle whether `P1 extends P0` so an extension applies.
  extensionApply,

  /// Toggle reading `MOD_FLAG` vs `dart:js_interop` in `d.dart` (`b94043920`).
  envRead,

  /// Toggle a `-DMOD_FLAG` define (changes `stateKey`).
  define,

  /// Body-only edit inside dependency `base`.
  depBody,

  /// Signature/outline edit inside dependency `base`.
  depOutline,

  /// Constant value edit inside dependency `base`.
  depConst,

  /// Add or remove `base/lib/base_extra.dart` (also edits `base` `index.json`).
  depFile,

  /// Rename the class exported by `mid` (and update `top`'s import usage).
  depRename,

  /// Switch between compiling `base`, `mid`, and `top`.
  switchModule,
}

final class _State {
  _State(Random random)
    : bodyA = random.nextInt(5),
      bodyB = random.nextInt(5),
      bodyC = random.nextInt(5),
      bodyD = random.nextInt(5),
      baseBody = random.nextInt(5),
      midBody = random.nextInt(5);

  int bodyA;
  int bodyB;
  int bodyC;
  int bodyD;
  int baseBody;
  int midBody;
  bool sigIsString = false;
  bool hasError = false;
  bool newLangVersion = true;
  bool partOfTwo = false;
  bool mixinFlipped = false;
  bool extApplies = false;
  bool envRead = true;
  bool defineOn = false;
  bool depSigIsString = false;
  int depConst = 1;
  bool depHasExtra = false;
  bool depClassRenamed = false;
  String active = 'top';

  _State copy() => _State(Random(0))
    ..bodyA = bodyA
    ..bodyB = bodyB
    ..bodyC = bodyC
    ..bodyD = bodyD
    ..baseBody = baseBody
    ..midBody = midBody
    ..sigIsString = sigIsString
    ..hasError = hasError
    ..newLangVersion = newLangVersion
    ..partOfTwo = partOfTwo
    ..mixinFlipped = mixinFlipped
    ..extApplies = extApplies
    ..envRead = envRead
    ..defineOn = defineOn
    ..depSigIsString = depSigIsString
    ..depConst = depConst
    ..depHasExtra = depHasExtra
    ..depClassRenamed = depClassRenamed
    ..active = active;
}

/// The inputs of a `DartKernel` request over `base -> mid -> top`.
final class ModuleEdits implements Edits {
  ModuleEdits(
    this._seed, {
    required this.platformPath,
    required this.target,
    required this.scheme,
    this._steps = const [],
  }) {
    final random = Random(_seed);
    _s = _State(random);
    for (final (int seed, _Edit kind) in _steps) {
      _apply(Random(seed), kind);
    }
  }

  final int _seed;
  final String platformPath;
  final String target;
  final String scheme;
  final List<(int, _Edit)> _steps;

  late final _State _s;

  @override
  List<String> get edits => [
    for (var i = 0; i < 24; i++) _Edit.body.name,
    _Edit.signature.name,
    _Edit.signature.name,
    _Edit.error.name,
    _Edit.error.name,
    _Edit.langVersion.name,
    _Edit.partOfTwo.name,
    _Edit.mixinBody.name,
    _Edit.mixinBody.name,
    _Edit.extensionApply.name,
    _Edit.extensionApply.name,
    _Edit.envRead.name,
    _Edit.envRead.name,
    _Edit.define.name,
    _Edit.depBody.name,
    _Edit.depBody.name,
    _Edit.depOutline.name,
    _Edit.depConst.name,
    _Edit.depFile.name,
    _Edit.depRename.name,
    _Edit.switchModule.name,
    _Edit.switchModule.name,
  ];

  @override
  List<String> get requests => const ['base', 'mid', 'top'];

  @override
  String get request => _s.active;

  @override
  String get edit => _last.name;
  _Edit _last = _Edit.body;

  @override
  String what = 'start';

  static String pkgPath(String name) => '$_root/$name';
  static String outDir(String name) => '$_bin/kept_state/own_$name';
  static String outlineDir(String name) => '$_bin/kept_state/dep_$name/outline';

  String _packageConfig() {
    final version = _s.newLangVersion ? '3.11' : '3.5';
    return json.encode({
      'configVersion': 2,
      'packages': [
        for (final name in const ['base', 'mid', 'top'])
          {
            'name': 'mod_$name',
            'rootUri': '$scheme:///$_root/$name/',
            'packageUri': 'lib/',
            'languageVersion': version,
          },
      ],
    });
  }

  String _midClassName() => _s.depClassRenamed ? 'MidHolder' : 'MidBox';

  Map<String, String> _baseSources() {
    final sigType = _s.depSigIsString ? 'String' : 'int';
    final sigVal = _s.depSigIsString ? "'db'" : '1';
    return {
      'base.dart':
          '''
const int kBase = ${_s.depConst};
$sigType baseVal() => $sigVal;
''',
      'base_util.dart': 'int baseUtil() => ${_s.baseBody};\n',
      if (_s.depHasExtra)
        'base_extra.dart': "import 'dart:js_interop';\nint webOnly() => 1;\n",
    };
  }

  Map<String, String> _midSources() {
    final String cls = _midClassName();
    return {
      'mid.dart':
          '''
import 'package:mod_base/base.dart';

class $cls {
  const $cls(this.value);
  final int value;
  int read() => value + kBase;
  String label() => '\${baseVal()}-\$value';
}
''',
      'mid_helper.dart': 'int midHelper() => ${_s.midBody};\n',
    };
  }

  Map<String, String> _topSources() {
    final sigType = _s.sigIsString ? 'String' : 'int';
    final sigVal = _s.sigIsString ? "'s${_s.bodyA}'" : '${_s.bodyA}';
    final p1Header = _s.extApplies ? 'class P1 extends P0 {}' : 'class P1 {}';
    final partLine = _s.partOfTwo ? "part 'p.dart';\n" : '';
    final errLine = _s.hasError ? 'final int bad = "oops";' : '';
    final String cls = _midClassName();
    final extraImport = _s.depHasExtra
        ? "import 'package:mod_base/base_extra.dart';\n"
        : '';
    final extraUse = _s.depHasExtra ? 'int useWeb() => webOnly();\n' : '';
    final envLine = _s.envRead
        ? "const bool envRead = bool.fromEnvironment('MOD_FLAG');"
        : "import 'dart:js_interop';\nconst bool envRead = false;";
    final bodyVal = _s.mixinFlipped
        ? 'final x = ${_s.bodyC} + 1; return x;'
        : 'return ${_s.bodyC};';
    return {
      'a.dart':
          '''
library names;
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
''',
      'b.dart':
          '''
import 'package:mod_base/base.dart';
import 'package:mod_mid/mid.dart';
import 'a.dart';
$extraImport
const int topConst = kBase + 1;
String valueB() => '\${valueA()}-\${$cls(topConst).label()}-b${_s.bodyB}';
$extraUse
$errLine
''',
      'face.dart': '''
abstract interface class Face<R> {
  R first(R it);
  R second(R it);
  R third(R it);
}
''',
      'mix.dart': '''
import 'face.dart';

mixin Mix<R> implements Face<R> {
  R any(R it) => it;
  @override
  R first(R it) => any(it);
  @override
  R second(R it) => any(it);
  @override
  R third(R it) => any(it);
}
''',
      'c.dart':
          '''
library names;
import 'mix.dart';
part 'p.dart';

class Applied<R> extends Object with Mix<R> {
  int body() {
    $bodyVal
  }
}
''',
      'd.dart':
          '''
import 'c.dart';
$envLine

final int asked = Applied<int>().third(${_s.bodyD});
final int next = Applied<int>().second(asked);
''',
      'p.dart':
          '''
part of names;
int partHelper() => ${_s.bodyC};
''',
    };
  }

  /// Builds a real compile request for [module] (`base`, `mid`, or `top`) with
  /// [sources] and [packageConfig].
  static Request buildCompileRequest({
    required String module,
    required String platformPath,
    required String target,
    required String scheme,
    required String packageConfig,
    required Map<String, String> sources,
    required List<String> depModules,
    required bool defineOn,
    Map<String, String> depFiles = const {},
  }) {
    final String dir = pkgPath(module);
    final String out = outDir(module);
    final pkgConfig = '$dir/.dart_tool/package_config.json';
    final List<String> names = sources.keys.toList()..sort();
    return (
      arguments: [
        '--target',
        target,
        '--dart-sdk-summary',
        platformPath,
        '--packages-file',
        pkgConfig,
        '--multi-root',
        '.',
        '--multi-root-scheme',
        scheme,
        '--target-label',
        '//dart/tests/kept_state:$module',
        if (defineOn) '-DMOD_FLAG=true',
        for (final dep in depModules) ...['--input-kmod', outlineDir(dep)],
        for (final name in names) ...[
          '--source',
          'package:mod_$module/$name',
          '--input-source',
          '$dir/lib/$name',
        ],
        '--output',
        '$out/kmod',
        '--output-outline',
        '$out/outline',
        '--excluded-output',
        '$out/excluded.txt',
        '--unused-inputs-list',
        '$out/unused.txt',
        '--output-env-record',
        '$out/env.txt',
      ],
      files: {
        pkgConfig: packageConfig,
        for (final MapEntry(:key, :value) in sources.entries)
          '$dir/lib/$key': value,
        ...depFiles,
      },
      outputs: {
        '$out/kmod': true,
        '$out/outline': true,
        '$out/excluded.txt': false,
        '$out/unused.txt': false,
        '$out/env.txt': false,
      },
      unusedInputs: '$out/unused.txt',
    );
  }

  @override
  Request get now {
    final String pkgConfig = _packageConfig();
    final Map<String, String> base = _baseSources();
    final Map<String, String> mid = _midSources();
    final Map<String, String> top = _topSources();
    final depFiles = <String, String>{
      if (_s.active != 'base') ...{
        '${depSourcePrefix}base.pkg': pkgConfig,
        for (final MapEntry(:key, :value) in base.entries)
          '${depSourcePrefix}base/lib/$key': value,
      },
      if (_s.active == 'top') ...{
        '${depSourcePrefix}mid.pkg': pkgConfig,
        for (final MapEntry(:key, :value) in mid.entries)
          '${depSourcePrefix}mid/lib/$key': value,
      },
    };
    return buildCompileRequest(
      module: _s.active,
      platformPath: platformPath,
      target: target,
      scheme: scheme,
      packageConfig: pkgConfig,
      sources: switch (_s.active) {
        'base' => base,
        'mid' => mid,
        _ => top,
      },
      depModules: switch (_s.active) {
        'base' => const [],
        'mid' => const ['base'],
        _ => const ['base', 'mid'],
      },
      defineOn: _s.defineOn,
      depFiles: depFiles,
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
        case '--output-env-record':
          args[i + 1] = '$cancelOut/env.txt';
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
        '$cancelOut/env.txt': false,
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
    // Clear rare failing states on the next edit so >75% of requests succeed.
    if (kind != _Edit.error) _s.hasError = false;
    if (kind != _Edit.partOfTwo) _s.partOfTwo = false;
    switch (kind) {
      case _Edit.body:
        switch (_s.active) {
          case 'base':
            _s.baseBody = (_s.baseBody + 1 + random.nextInt(4)) % 10;
            what = 'base/base_util.dart body ${_s.baseBody}';
          case 'mid':
            _s.midBody = (_s.midBody + 1 + random.nextInt(4)) % 10;
            what = 'mid/mid_helper.dart body ${_s.midBody}';
          default:
            switch (random.nextInt(4)) {
              case 0:
                _s.bodyA = (_s.bodyA + 1 + random.nextInt(4)) % 10;
                what = 'top/a.dart body ${_s.bodyA}';
              case 1:
                _s.bodyB = (_s.bodyB + 1 + random.nextInt(4)) % 10;
                what = 'top/b.dart body ${_s.bodyB}';
              case 2:
                _s.bodyC = (_s.bodyC + 1 + random.nextInt(4)) % 10;
                what = 'top/c.dart body ${_s.bodyC}';
              default:
                _s.bodyD = (_s.bodyD + 1 + random.nextInt(4)) % 10;
                what = 'top/d.dart body ${_s.bodyD}';
            }
        }
      case _Edit.signature:
        _s.sigIsString = !_s.sigIsString;
        _s.active = 'top';
        final type = _s.sigIsString ? 'String' : 'int';
        what = 'top/a.dart signature is $type';
      case _Edit.error:
        _s.hasError = !_s.hasError;
        _s.active = 'top';
        what = 'top/b.dart error is ${_s.hasError}';
      case _Edit.langVersion:
        _s.newLangVersion = !_s.newLangVersion;
        final version = _s.newLangVersion ? '3.11' : '3.5';
        what = 'languageVersion is $version';
      case _Edit.partOfTwo:
        _s.partOfTwo = !_s.partOfTwo;
        _s.active = 'top';
        what = 'top partOfTwo is ${_s.partOfTwo}';
      case _Edit.mixinBody:
        _s.mixinFlipped = !_s.mixinFlipped;
        _s.bodyC = (_s.bodyC + 1) % 10;
        _s.active = 'top';
        what = 'top/c.dart mixin body ${_s.mixinFlipped}';
      case _Edit.extensionApply:
        _s.extApplies = !_s.extApplies;
        _s.active = 'top';
        what = 'top/a.dart extApplies is ${_s.extApplies}';
      case _Edit.envRead:
        _s.envRead = !_s.envRead;
        _s.active = 'top';
        what = 'top/d.dart envRead is ${_s.envRead}';
      case _Edit.define:
        _s.defineOn = !_s.defineOn;
        what = 'define MOD_FLAG is ${_s.defineOn}';
      case _Edit.depBody:
        _s.baseBody = (_s.baseBody + 1 + random.nextInt(4)) % 10;
        _s.active = 'base';
        what = 'base/base_util.dart body ${_s.baseBody}';
      case _Edit.depOutline:
        _s.depSigIsString = !_s.depSigIsString;
        _s.active = 'top';
        final type = _s.depSigIsString ? 'String' : 'int';
        what = 'base/base.dart outline is $type';
      case _Edit.depConst:
        _s.depConst = (_s.depConst + 1) % 5;
        _s.active = 'top';
        what = 'base/base.dart kBase is ${_s.depConst}';
      case _Edit.depFile:
        _s.depHasExtra = !_s.depHasExtra;
        _s.active = 'top';
        what = 'base/base_extra.dart present is ${_s.depHasExtra}';
      case _Edit.depRename:
        _s.depClassRenamed = !_s.depClassRenamed;
        _s.active = 'top';
        what = 'mid class is ${_midClassName()}';
      case _Edit.switchModule:
        _s.active = switch (_s.active) {
          'top' => 'mid',
          'mid' => 'base',
          _ => 'top',
        };
        what = 'switches to ${_s.active}';
    }
  }
}
