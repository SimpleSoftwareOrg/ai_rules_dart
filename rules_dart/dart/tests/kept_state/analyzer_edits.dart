/// Random requests for `DartAnalyzerSummary` (`summarize`) and `DartAnalyze`
/// (lint): a dependency package `dep` summarized to `bazel-out/cfg/` plus an
/// `app` package covering body edits, signature edits, primary const field
/// edits, lint errors, `analysis_options.yaml` changes, language version
/// changes, added/removed files, and dependency edits (body, outline, const,
/// renamed class).
library;

import 'dart:math' show Random;

import 'package:late_read_driver/kept_state.dart';

const _bin = 'bazel-out/cfg/bin';
const _root = 'dart/tests/kept_state/an';

/// Prefix for dependency source files carried inside a request's `files` so
/// `sameAsFresh` can pick them for late saves. The test wrapper summarizes them
/// into `dep.sum` and `dep.digest` under `bazel-out/cfg/` before calling the
/// worker.
const depSourcePrefix = 'an_dep_src/';

enum AnalyzerMode { summarize, analyze }

enum _Edit {
  /// Change a function body inside `app`.
  body,

  /// Change a return type in `app/lib/a.dart`.
  signature,

  /// Change a final field initializer of a primary const constructor (`#1719`).
  constField,

  /// Introduce or clear a lint warning / compile error in `app/lib/b.dart`.
  error,

  /// Toggle `prefer_single_quotes` in `analysis_options.yaml` (analyze mode).
  options,

  /// Toggle language version between `3.13` and `3.5`.
  langVersion,

  /// Add or remove `app/lib/extra.dart`.
  addRemove,

  /// Body-only edit inside dependency `dep`.
  depBody,

  /// Signature/outline edit inside dependency `dep`.
  depOutline,

  /// Constant field/value edit inside dependency `dep`.
  depConst,

  /// Rename the class exported by `dep` (and update `app`'s usage).
  depRename,
}

final class _State {
  _State(Random random)
    : bodyA = random.nextInt(5),
      bodyB = random.nextInt(5),
      depBody = random.nextInt(5);

  int bodyA;
  int bodyB;
  int depBody;
  bool sigIsString = false;
  int constVal = 1;
  bool hasError = false;
  bool singleQuotes = false;
  bool newLangVersion = true;
  bool hasExtra = false;
  bool depSigIsString = false;
  int depConst = 1;
  bool depRenamed = false;
}

/// The inputs of a `DartAnalyzerSummary` or `DartAnalyze` request.
final class AnalyzerEdits implements Edits {
  AnalyzerEdits(
    this._seed, {
    required this.mode,
    required this.sdkPath,
    required this.sdkSummaryPath,
    required this.sdkVersion,
    this._steps = const [],
  }) {
    final random = Random(_seed);
    _s = _State(random);
    for (final (int seed, _Edit kind) in _steps) {
      _apply(Random(seed), kind);
    }
  }

  final int _seed;
  final AnalyzerMode mode;
  final String sdkPath;
  final String sdkSummaryPath;
  final String sdkVersion;
  final List<(int, _Edit)> _steps;

  late final _State _s;

  @override
  List<String> get edits => [
    for (var i = 0; i < (mode == AnalyzerMode.analyze ? 1 : 6); i++)
      _Edit.body.name,
    _Edit.signature.name,
    _Edit.constField.name,
    _Edit.constField.name,
    _Edit.error.name,
    if (mode == AnalyzerMode.analyze) ...[
      _Edit.error.name,
      _Edit.options.name,
      _Edit.options.name,
    ],
    _Edit.langVersion.name,
    _Edit.addRemove.name,
    _Edit.depBody.name,
    _Edit.depOutline.name,
    _Edit.depOutline.name,
    _Edit.depConst.name,
    _Edit.depConst.name,
    _Edit.depRename.name,
    _Edit.depRename.name,
  ];

  @override
  List<String> get requests => [mode.name];

  @override
  String get request => mode.name;

  @override
  String get edit => _last.name;
  _Edit _last = _Edit.body;

  @override
  String what = 'start';

  static String depOutDir(AnalyzerMode mode) =>
      '$_bin/kept_state/an_${mode.name}_dep';
  static String depSumPath(AnalyzerMode mode) => '${depOutDir(mode)}/dep.sum';
  static String depDigestPath(AnalyzerMode mode) =>
      '${depOutDir(mode)}/dep.digest';
  static String appOutDir(AnalyzerMode mode) =>
      '$_bin/kept_state/an_${mode.name}_app';

  String _depClassName() => _s.depRenamed ? 'DepHolder' : 'DepBox';
  String _langVersion() => _s.newLangVersion ? '3.11' : '3.5';

  Map<String, String> _depSources() {
    final sigType = _s.depSigIsString ? 'String' : 'int';
    final sigVal = _s.depSigIsString ? "'d${_s.depBody}'" : '${_s.depBody}';
    final String cls = _depClassName();
    return {
      'd.dart':
          '''
const int kDep = ${_s.depConst};
$sigType depVal() => $sigVal;

class $cls {
  const $cls(this.n);
  final int n;
  int read() => n + kDep + ${_s.depBody};
}
''',
    };
  }

  Map<String, String> _appSources() {
    final sigType = _s.sigIsString ? 'String' : 'int';
    final sigVal = _s.sigIsString ? "'s${_s.bodyA}'" : '${_s.bodyA}';
    final String cls = _depClassName();
    final errLine = _s.hasError ? 'final int bad = "oops";' : '';
    final extraImport = _s.hasExtra ? "import 'extra.dart';\n" : '';
    final extraUse = _s.hasExtra ? 'int useExtra() => extraVal();\n' : '';
    return {
      'a.dart':
          '''
$sigType valueA() => $sigVal;

class ConstBox {
  const ConstBox();
  final int field = ${_s.constVal};
}
''',
      'b.dart':
          '''
import 'package:dep/d.dart';
import 'a.dart';
$extraImport
const int appConst = kDep + 1;
const ConstBox box = ConstBox();
final String quoted = "q${_s.bodyB}";
String valueB() => '\${valueA()}-\${depVal()}-\${$cls(appConst).read()}-\${box.field}-${_s.bodyB}';
$extraUse
$errLine
''',
      if (_s.hasExtra) 'extra.dart': 'int extraVal() => ${_s.bodyA};\n',
    };
  }

  String _optionsText() => _s.singleQuotes
      ? 'linter:\n  rules:\n    - prefer_single_quotes\n'
      : 'linter:\n  rules: []\n';

  /// Builds a `summarize` request for package `dep`.
  static Request buildDepSummaryRequest({
    required AnalyzerMode mode,
    required String sdkPath,
    required String sdkSummaryPath,
    required String languageVersion,
    required Map<String, String> sources,
  }) {
    final String depOut = depOutDir(mode);
    final stage = '$depOut/stage';
    final List<String> names = sources.keys.toList()..sort();
    return (
      arguments: [
        'summarize',
        '--sdk',
        sdkPath,
        '--sdk-summary',
        sdkSummaryPath,
        '--stage-dir',
        stage,
        '--summary-root',
        stage,
        '--packages',
        '$stage/package_config.json',
        '--out',
        depSumPath(mode),
        '--digest-out',
        depDigestPath(mode),
        '--unused-inputs-out',
        '$depOut/dep.unused',
        for (final name in names) ...[
          '--source',
          '$stage/lib/$name',
          '--stage-from',
          '$_root/dep/lib/$name',
          '--uri',
          'package:dep/$name',
        ],
        '--package-record',
        'dep\t\t$languageVersion',
        '--own-root',
        'dep\t$stage',
      ],
      files: {
        for (final MapEntry(:key, :value) in sources.entries)
          '$_root/dep/lib/$key': value,
      },
      outputs: {
        stage: true,
        depSumPath(mode): false,
        depDigestPath(mode): false,
        '$depOut/dep.unused': false,
      },
      unusedInputs: '$depOut/dep.unused',
    );
  }

  @override
  Request get now {
    final String lang = _langVersion();
    final Map<String, String> dep = _depSources();
    final Map<String, String> app = _appSources();
    final String out = appOutDir(mode);
    final String depSum = depSumPath(mode);
    final String depDigest = depDigestPath(mode);
    final depVirtual = <String, String>{
      '${depSourcePrefix}lang': lang,
      for (final MapEntry(:key, :value) in dep.entries)
        '${depSourcePrefix}lib/$key': value,
    };
    final List<String> names = app.keys.toList()..sort();

    if (mode == AnalyzerMode.summarize) {
      final stage = '$out/stage';
      final unused = '$out/app.unused';
      return (
        arguments: [
          'summarize',
          '--sdk',
          sdkPath,
          '--sdk-summary',
          sdkSummaryPath,
          '--stage-dir',
          stage,
          '--summary-root',
          stage,
          '--summary',
          depSum,
          '--packages',
          '$stage/package_config.json',
          '--out',
          '$out/app.sum',
          '--digest-out',
          '$out/app.digest',
          '--unused-inputs-out',
          unused,
          for (final name in names) ...[
            '--source',
            '$stage/lib/$name',
            '--stage-from',
            '$_root/app/lib/$name',
            '--uri',
            'package:app/$name',
          ],
          '--package-record',
          'app\t\t$lang',
          '--own-root',
          'app\t$stage',
          '--package-record',
          'dep\t\t$lang',
        ],
        files: {
          for (final MapEntry(:key, :value) in app.entries)
            '$_root/app/lib/$key': value,
          ...depVirtual,
        },
        outputs: {
          stage: true,
          '$out/app.sum': false,
          '$out/app.digest': false,
          unused: false,
        },
        unusedInputs: unused,
      );
    }

    final proj = '$out/app.proj';
    final stamp = '$out/app.analyzed';
    final unused = '$out/app.unused';
    final layout = '$out/app.layout';
    const opts = '$_root/app/analysis_options.yaml';
    final layoutLines = <String>[
      'name\tan_app',
      'sdk\t$sdkVersion',
      'named\t0',
      'pkg\tapp\tpkg/app\t$lang\t',
      for (final name in names)
        'file\t$_root/app/lib/$name\tpkg/app/lib/$name\t\t0',
      'file\t$opts\tanalysis_options.yaml\t\t0',
      for (final name in names) 'own\t$_root/app/lib/$name\tpkg/app/lib/$name',
      'options\t$opts\tanalysis_options.yaml',
    ];
    return (
      arguments: [
        'analyze',
        '--sdk',
        sdkPath,
        '--layout',
        layout,
        '--project',
        proj,
        '--stamp',
        stamp,
        '--sdk-summary',
        sdkSummaryPath,
        for (final name in names) ...['--source', 'src/pkg/app/lib/$name'],
        '--summary',
        depSum,
        '--summary-digest',
        depDigest,
        '--unused-inputs-out',
        unused,
      ],
      files: {
        for (final MapEntry(:key, :value) in app.entries)
          '$_root/app/lib/$key': value,
        opts: _optionsText(),
        layout: '${layoutLines.join('\n')}\n',
        ...depVirtual,
      },
      outputs: {proj: true, stamp: false, unused: false},
      unusedInputs: unused,
    );
  }

  /// Extracts `--sdk` and `--sdk-summary` from a `DartAnalyzerSummary` or
  /// `DartAnalyze` action.
  static ({String sdkPath, String sdkSummaryPath}) fromAction(
    List<String> args,
  ) {
    String flag(String name) {
      final int at = args.indexOf(name);
      return args[at + 1];
    }

    return (sdkPath: flag('--sdk'), sdkSummaryPath: flag('--sdk-summary'));
  }

  @override
  AnalyzerEdits step(Random random, String kind) => AnalyzerEdits(
    _seed,
    mode: mode,
    sdkPath: sdkPath,
    sdkSummaryPath: sdkSummaryPath,
    sdkVersion: sdkVersion,
    steps: [..._steps, (random.nextInt(1 << 32), _Edit.values.byName(kind))],
  );

  void _apply(Random random, _Edit kind) {
    _last = kind;
    if (kind != _Edit.error) _s.hasError = false;
    switch (kind) {
      case _Edit.body:
        if (random.nextBool()) {
          _s.bodyA = (_s.bodyA + 1 + random.nextInt(4)) % 10;
          what = 'app/a.dart body ${_s.bodyA}';
        } else {
          _s.bodyB = (_s.bodyB + 1 + random.nextInt(4)) % 10;
          what = 'app/b.dart body ${_s.bodyB}';
        }
      case _Edit.signature:
        _s.sigIsString = !_s.sigIsString;
        what = 'app/a.dart signature is ${_s.sigIsString ? 'String' : 'int'}';
      case _Edit.constField:
        _s.constVal = (_s.constVal + 1) % 5;
        what = 'app/a.dart ConstBox.field is ${_s.constVal}';
      case _Edit.error:
        _s.hasError = !_s.hasError;
        what = 'app/b.dart error is ${_s.hasError}';
      case _Edit.options:
        _s.singleQuotes = !_s.singleQuotes;
        what = 'prefer_single_quotes is ${_s.singleQuotes}';
      case _Edit.langVersion:
        _s.newLangVersion = !_s.newLangVersion;
        what = 'languageVersion is ${_langVersion()}';
      case _Edit.addRemove:
        _s.hasExtra = !_s.hasExtra;
        what = 'app/extra.dart present is ${_s.hasExtra}';
      case _Edit.depBody:
        _s.depBody = (_s.depBody + 1 + random.nextInt(4)) % 10;
        what = 'dep/d.dart body ${_s.depBody}';
      case _Edit.depOutline:
        _s.depSigIsString = !_s.depSigIsString;
        final depSig = _s.depSigIsString ? 'String' : 'int';
        what = 'dep/d.dart outline is $depSig';
      case _Edit.depConst:
        _s.depConst = (_s.depConst + 1) % 5;
        what = 'dep/d.dart kDep is ${_s.depConst}';
      case _Edit.depRename:
        _s.depRenamed = !_s.depRenamed;
        what = 'dep class is ${_depClassName()}';
    }
  }
}
