/// Random format checks for `DartFormat`: three Dart source files, an
/// `analysis_options.yaml`, an included ruleset, and language version changes.
library;

import 'dart:math' show Random;

import 'package:late_read_driver/kept_state.dart';

const _pkg = 'dart/tests/kept_state/fmt';
const _out = 'bazel-out/cfg/bin/kept_state';
const _layoutPath = '$_out/fmt.layout';
const _manifestPath = '$_out/fmt.format_manifest';
const stampPath = '$_out/fmt.formatted';
const _projPath = '$_out/fmt.proj';
const _optionsPath = '$_pkg/analysis_options.yaml';
const _rulesPath = '$_pkg/rules.yaml';
const _fileNames = ['a.dart', 'b.dart', 'c.dart'];

String _filePath(String name) => '$_pkg/lib/$name';

enum _FileState { clean, unformatted, mediumLine, trailingComma, error }

enum _Edit {
  /// Change a source file to another clean formatting.
  clean,

  /// Change a source file between clean and unformatted (or vice versa).
  unformatted,

  /// Change a source file to a line around 55 chars (sensitive to page_width).
  mediumLine,

  /// Change a source file with a trailing comma (sensitive to trailing_commas).
  trailingComma,

  /// Introduce or clear a syntax error in a source file.
  error,

  /// Change `page_width` in `rules.yaml` (included by `analysis_options.yaml`).
  pageWidth,

  /// Change `trailing_commas` in `analysis_options.yaml`.
  trailingCommas,

  /// Toggle a broken `include:` in `analysis_options.yaml` (warning path).
  missingInclude,

  /// Switch `--language-version` between two versions.
  languageVersion,
}

/// The inputs of a `DartFormat` request over a small three-file package.
final class FormatEdits implements Edits {
  FormatEdits(
    this._seed, {
    required this.dartPath,
    required this.sdkVersion,
    this.defaultLanguageVersion = '3.11',
    this._steps = const [],
  }) {
    final random = Random(_seed);
    for (final String name in _fileNames) {
      _versions[name] = random.nextInt(3);
      _states[name] = _FileState.clean;
    }
    _languageVersion = defaultLanguageVersion;
    for (final (int seed, _Edit kind) in _steps) {
      _apply(Random(seed), kind);
    }
  }

  final int _seed;
  final String dartPath;
  final String sdkVersion;
  final String defaultLanguageVersion;
  final List<(int, _Edit)> _steps;

  final Map<String, int> _versions = {};
  final Map<String, _FileState> _states = {};
  int _pageWidth = 80;
  bool _preserveCommas = false;
  bool _missingInclude = false;
  late String _languageVersion;

  @override
  List<String> get edits => [
    for (var i = 0; i < 6; i++) _Edit.clean.name,
    _Edit.unformatted.name,
    _Edit.mediumLine.name,
    _Edit.trailingComma.name,
    _Edit.error.name,
    _Edit.pageWidth.name,
    _Edit.pageWidth.name,
    _Edit.trailingCommas.name,
    _Edit.trailingCommas.name,
    _Edit.missingInclude.name,
    _Edit.languageVersion.name,
  ];

  @override
  List<String> get requests => const ['format'];

  @override
  String get request => 'format';

  @override
  String get edit => _last.name;
  _Edit _last = _Edit.clean;

  @override
  String what = 'start';

  String _source(String name) {
    final int v = _versions[name]!;
    return switch (_states[name]!) {
      _FileState.clean => 'final int value$v = $v;\n',
      _FileState.unformatted => 'final int   value$v  =   $v;\n',
      _FileState.mediumLine =>
        "final String text$v = 'value_${v}_${'x' * 20}';\n",
      _FileState.trailingComma =>
        'int fn$v(\n'
            '  int firstArg$v,\n'
            '  int secondArg$v,\n'
            ') => firstArg$v + secondArg$v;\n',
      _FileState.error => 'final int broken$v = ;\n',
    };
  }

  String _optionsText() {
    final lines = <String>[
      if (_missingInclude)
        'include: missing_rules.yaml'
      else
        'include: rules.yaml',
      'formatter:',
      '  trailing_commas: ${_preserveCommas ? 'preserve' : 'automate'}',
    ];
    return '${lines.join('\n')}\n';
  }

  String _rulesText() => 'formatter:\n  page_width: $_pageWidth\n';

  String _layoutText({String name = '$_out/fmt'}) => [
    'name\t$name',
    'sdk\t$sdkVersion',
    'named\t0',
    'pkg\tfmt_pkg\t$_pkg\t$_languageVersion\t',
    for (final file in _fileNames)
      'file\t${_filePath(file)}\t${_filePath(file)}\t\t0',
    for (final file in _fileNames)
      'own\t${_filePath(file)}\t${_filePath(file)}',
    'file\t$_optionsPath\t$_optionsPath\t\t0',
    'options\t$_optionsPath\t$_optionsPath',
    'file\t$_rulesPath\t$_rulesPath\t\t0',
  ].join('\n');

  String _manifestText() =>
      '${[for (final file in _fileNames) 'src/${_filePath(file)}'].join('\n')}'
      '\n';

  @override
  Request get now => (
    arguments: [
      '--dart',
      dartPath,
      '--sdk-version',
      sdkVersion,
      '--layout',
      _layoutPath,
      '--project',
      _projPath,
      '--manifest',
      _manifestPath,
      '--stamp',
      stampPath,
      '--language-version',
      _languageVersion,
    ],
    files: {
      for (final file in _fileNames) _filePath(file): _source(file),
      _optionsPath: _optionsText(),
      _rulesPath: _rulesText(),
      _layoutPath: _layoutText(),
      _manifestPath: _manifestText(),
    },
    outputs: const {stampPath: false},
    unusedInputs: null,
  );

  /// A copy of [request] with its own layout name and stamp path so a
  /// cancelled request never shares a temp directory or stamp with the next
  /// request on a multiplexed worker.
  static Request forCancel(Request request, int id) {
    final cancelLayout = '$_out/fmt_cancel_$id.layout';
    final cancelStamp = '$_out/fmt_cancel_$id.formatted';
    final cancelProj = '$_out/fmt_cancel_$id.proj';
    final String layout = request.files[_layoutPath]!.replaceFirst(
      'name\t$_out/fmt\n',
      'name\t$_out/fmt_cancel_$id\n',
    );
    final args = <String>[...request.arguments];
    for (var i = 0; i < args.length - 1; i++) {
      switch (args[i]) {
        case '--layout':
          args[i + 1] = cancelLayout;
        case '--project':
          args[i + 1] = cancelProj;
        case '--stamp':
          args[i + 1] = cancelStamp;
      }
    }
    return (
      arguments: args,
      files: {...request.files, cancelLayout: layout},
      outputs: {cancelStamp: false, cancelProj: true},
      unusedInputs: null,
    );
  }

  /// Extracts the `--stamp` argument for matching timing lines.
  static String stampOf(Request request) {
    final int at = request.arguments.indexOf('--stamp');
    return request.arguments[at + 1];
  }

  /// Extracts `--dart` and `--sdk-version` from a `DartFormat` action.
  static ({String dartPath, String sdkVersion, String languageVersion})
  fromAction(List<String> args) {
    String flag(String name) {
      final int at = args.indexOf(name);
      return args[at + 1];
    }

    return (
      dartPath: flag('--dart'),
      sdkVersion: flag('--sdk-version'),
      languageVersion: flag('--language-version'),
    );
  }

  @override
  FormatEdits step(Random random, String kind) => FormatEdits(
    _seed,
    dartPath: dartPath,
    sdkVersion: sdkVersion,
    defaultLanguageVersion: defaultLanguageVersion,
    steps: [..._steps, (random.nextInt(1 << 32), _Edit.values.byName(kind))],
  );

  void _apply(Random random, _Edit kind) {
    _last = kind;
    final String name = _fileNames[random.nextInt(_fileNames.length)];
    _missingInclude = false;
    for (final String file in _fileNames) {
      _states[file] = _FileState.clean;
    }
    switch (kind) {
      case _Edit.clean:
        _versions[name] = (_versions[name]! + 1 + random.nextInt(4)) % 10;
        what = '$name is clean v${_versions[name]}';
      case _Edit.unformatted:
        _states[name] = _FileState.unformatted;
        _versions[name] = (_versions[name]! + 1) % 10;
        what = '$name is unformatted';
      case _Edit.mediumLine:
        _states[name] = _FileState.mediumLine;
        _versions[name] = (_versions[name]! + 1) % 10;
        what = '$name is mediumLine';
      case _Edit.trailingComma:
        _states[name] = _FileState.trailingComma;
        _versions[name] = (_versions[name]! + 1) % 10;
        what = '$name is trailingComma';
      case _Edit.error:
        _states[name] = _FileState.error;
        what = '$name is error';
      case _Edit.pageWidth:
        _pageWidth = _pageWidth == 80 ? 40 : 80;
        if (_pageWidth == 40) _states['a.dart'] = _FileState.mediumLine;
        what = 'page_width is $_pageWidth';
      case _Edit.trailingCommas:
        _preserveCommas = !_preserveCommas;
        if (!_preserveCommas) _states['b.dart'] = _FileState.trailingComma;
        final mode = _preserveCommas ? 'preserve' : 'automate';
        what = 'trailing_commas is $mode';
      case _Edit.missingInclude:
        _missingInclude = true;
        what = 'missingInclude is true';
      case _Edit.languageVersion:
        final other = defaultLanguageVersion == '3.7' ? '3.11' : '3.7';
        _languageVersion = _languageVersion == defaultLanguageVersion
            ? other
            : defaultLanguageVersion;
        if (_languageVersion != defaultLanguageVersion) {
          _states['c.dart'] = _FileState.trailingComma;
        }
        what = 'language_version is $_languageVersion';
    }
  }
}
