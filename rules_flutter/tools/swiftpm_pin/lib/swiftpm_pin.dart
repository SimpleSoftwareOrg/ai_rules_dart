/// `bazel run //:swiftpm_pin`: SwiftPM evaluates the app's packages, once; the result is checked in.
///
/// The target is a `flutter_swiftpm_pin` (`@rules_flutter//flutter:ios.bzl`) in the BUILD file beside
/// the app's `pubspec.yaml`. Running it lets SwiftPM resolve and evaluate the packages of the plugins
/// that have a `Package.swift` and writes `swiftpm_model.json` (docs/swiftpm-model.md). `--check`
/// checks inputs without evaluating manifests and, when Swift is present, compares `toolchain.swift`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;
import 'package:rules_flutter_stock_flutter/stock_flutter.dart';
import 'package:runfiles/runfiles.dart';
import 'package:swiftpm_pin/src/app.dart';
import 'package:swiftpm_pin/src/check.dart';
import 'package:swiftpm_pin/src/pin.dart';
import 'package:swiftpm_pin/src/swift.dart';
import 'package:swiftpm_pin/src/util.dart';

StringSink _out = stdout;
StringSink _err = stderr;

final ArgParser _parser = ArgParser()
  ..addOption(
    'app',
    help: 'The package of the app, relative to the workspace.',
    defaultsTo: '.',
  )
  ..addOption(
    'out',
    help:
        'The model file, relative to the app. Default: swiftpm_model.json '
        '(or swiftpm_model_macos.json with --platform=macos).',
    defaultsTo: 'swiftpm_model.json',
  )
  ..addOption(
    'platform',
    help: 'Apple platform to pin: ios or macos.',
    allowed: ['ios', 'macos'],
    defaultsTo: 'ios',
  )
  ..addOption(
    'target',
    help: 'The pin target, for messages.',
    defaultsTo: '//:swiftpm_pin',
  )
  ..addOption(
    'resolved',
    help:
        "The app's Package.resolved, relative to the app. Default: the one Xcode writes in "
        'ios/Runner.xcworkspace or macos/Runner.xcworkspace.',
  )
  ..addMultiOption(
    'host-input',
    help:
        'A file outside the packages that a manifest reads, as <root>:<path> (app:ios/x or '
        'flutter_pub:<plugin>:<path>). It is hashed into the model and by --check.',
  )
  ..addMultiOption(
    'host-env',
    help:
        'An environment variable name a manifest reads; recorded in the model.',
  )
  ..addMultiOption(
    'extra-product',
    help:
        'Extra SwiftPM product to resolve, from a package a plugin brings in or '
        "from one of the app's own Xcode project (its Package.resolved), as "
        '<package-identity>:<product>.',
  )
  ..addFlag(
    'check',
    negatable: false,
    help:
        'Fail when the committed model is stale; compares `toolchain.swift` '
        'with `swift --version` when Swift is available.',
  )
  ..addOption(
    'swift-version-check',
    help:
        'How --check compares `toolchain.swift` with host `swift --version`: '
        'warn (default), error (fail on mismatch), or off (do not run swift).',
    allowed: ['warn', 'error', 'off'],
    defaultsTo: 'warn',
  )
  ..addOption(
    'swift',
    help: 'The swift executable; also SWIFTPM_PIN_SWIFT. Default: swift.',
  )
  ..addOption(
    'cache-dir',
    help:
        "The pin's cache (evaluated packages, SwiftPM's scratch); also SWIFTPM_PIN_CACHE_DIR. Default: a "
        'directory in the temporary directory.',
  )
  ..addOption(
    'jobs',
    help: 'Packages and plugin manifests evaluated at once.',
    defaultsTo: '4',
  )
  ..addFlag('help', abbr: 'h', negatable: false);

/// Runs the tool with [args]; returns the exit code. [environment] defaults to the process's.
///
/// [out] and [err] default to standard output and error; a test passes its own.
Future<int> swiftpmPin(
  List<String> args, {
  Map<String, String>? environment,
  StringSink? out,
  StringSink? err,
}) async {
  _out = out ?? stdout;
  _err = err ?? stderr;
  final Map<String, String> env = environment ?? Platform.environment;
  try {
    final ArgResults options;
    try {
      options = _parser.parse(args);
    } on FormatException catch (e) {
      throw PinException('${e.message}\n${_parser.usage}');
    }
    if (options.flag('help')) {
      _out.writeln(
        'bazel run ${options.option('target')} -- [options]\n${_parser.usage}',
      );
      return 0;
    }
    final String? workspace = env['BUILD_WORKSPACE_DIRECTORY'];
    if (workspace == null) throw PinException('run this with `bazel run`');
    final String platform = options.option('platform')!;
    final String outName = options.wasParsed('out')
        ? options.option('out')!
        : (platform == 'macos'
              ? 'swiftpm_model_macos.json'
              : 'swiftpm_model.json');
    final String target = options.wasParsed('target')
        ? options.option('target')!
        : (platform == 'macos' ? '//:swiftpm_pin_macos' : '//:swiftpm_pin');
    final app = App(
      p.normalize(p.join(workspace, options.option('app'))),
      platform: platform,
      resolvedOverride: options.option('resolved'),
    );
    final String out = p.join(app.dir, outName);
    final Map<String, List<String>> extraProducts = _parseExtraProducts(
      options.multiOption('extra-product'),
    );
    if (options.flag('check')) {
      return await _check(app, out, target, options, env, extraProducts);
    }
    return await _pin(app, out, target, options, env, extraProducts);
  } on PinException catch (e) {
    _err.writeln('swiftpm_pin: ${e.message}');
    return 1;
  }
}

Future<int> _check(
  App app,
  String out,
  String target,
  ArgResults options,
  Map<String, String> env,
  Map<String, List<String>> extraProducts,
) async {
  final String name = p.basename(out);
  final file = File(out);
  Object? model;
  if (file.existsSync()) {
    try {
      model = jsonDecode(file.readAsStringSync());
    } on FormatException {
      model = null;
    }
  }
  if (model == null) {
    throw PinException(
      '$out does not exist or is not JSON. Pin and commit the result: bazel run $target',
    );
  }
  if (schemaProblem(model, target: target) case final String problem) {
    throw PinException(
      '$name $problem. Pin again and commit the result: bazel run $target',
    );
  }
  final List<String> stale = staleness(
    model as Map<String, Object?>,
    app,
    extraProducts: extraProducts,
  );
  if (stale.isNotEmpty) {
    _err.writeln('swiftpm_pin: $name is stale:');
    for (final line in stale) {
      _err.writeln('  $line');
    }
    _err.writeln('Pin again and commit the result:\n  bazel run $target');
    return 1;
  }
  final Object? toolchain = model['toolchain'];
  final String? pinnedSwift = toolchain is Map && toolchain['swift'] is String
      ? toolchain['swift']! as String
      : null;
  final String mode = options.option('swift-version-check')!;
  if (mode == 'off') {
    _out.writeln(
      'swiftpm_pin: $name is current. It was pinned with Swift $pinnedSwift; '
      '--swift-version-check=off skipped comparing with the host',
    );
    return 0;
  }
  final String swiftExe =
      options.option('swift') ?? env['SWIFTPM_PIN_SWIFT'] ?? 'swift';
  final ({String? version, String? unavailable}) probed = await Swift(
    swiftExe,
    env,
  ).probeVersion();
  if (probed.version == null) {
    if (probed.unavailable != null) {
      _err.writeln(
        'swiftpm_pin: WARNING: $name was pinned with Swift $pinnedSwift, and could not read '
        'host Swift (${probed.unavailable})',
      );
    }
    _out.writeln(
      'swiftpm_pin: $name is current. It was pinned with Swift $pinnedSwift; no host Swift '
      'toolchain was compared (`bazel run $target` checks on macOS)',
    );
    return 0;
  }
  final String hostSwift = probed.version!;
  if (pinnedSwift != null && pinnedSwift != hostSwift) {
    if (mode == 'error') {
      _err.writeln(
        'swiftpm_pin: $name was pinned with Swift $pinnedSwift, host has Swift $hostSwift.',
      );
      _err.writeln('Pin again and commit the result:\n  bazel run $target');
      return 1;
    }
    _err.writeln(
      'swiftpm_pin: WARNING: $name was pinned with Swift $pinnedSwift, host has Swift $hostSwift. '
      'Manifests with `#if compiler(...)` or `Package@swift-*.swift` may evaluate differently; '
      'run `bazel run $target` on this Xcode, or silence with --swift-version-check=off.',
    );
  }
  _out.writeln(
    'swiftpm_pin: $name is current (pinned with Swift $pinnedSwift; host has Swift $hostSwift).',
  );
  return 0;
}

Future<int> _pin(
  App app,
  String out,
  String target,
  ArgResults options,
  Map<String, String> env,
  Map<String, List<String>> extraProducts,
) async {
  final int? jobs = int.tryParse(options.option('jobs')!);
  if (jobs == null || jobs < 1) {
    throw PinException('--jobs is a positive number');
  }
  final String cache =
      options.option('cache-dir') ??
      env['SWIFTPM_PIN_CACHE_DIR'] ??
      p.join(env['TMPDIR'] ?? '/tmp', 'swiftpm_pin');
  if (!File(app.pluginsFile).existsSync()) {
    await _runPubGetForPin(app.dir, env);
  }
  final pin = Pin(
    app: app,
    swift: Swift(
      options.option('swift') ?? env['SWIFTPM_PIN_SWIFT'] ?? 'swift',
      env,
    ),
    cacheDir: p.absolute(cache),
    curl: env['SWIFTPM_PIN_CURL'] ?? 'curl',
    jobs: jobs,
    hostInputs: options.multiOption('host-input'),
    hostEnv: options.multiOption('host-env'),
    extraProducts: extraProducts,
    appleModelPath: app.platform == 'ios'
        ? _adjacentAppleModel(out, app.dir)
        : null,
    log: (line) => _err.writeln('swiftpm_pin: $line'),
  );
  final PinResult result = await pin.run();
  final file = File(out);
  if (file.existsSync() && file.readAsStringSync() == result.bytes) {
    _out.writeln('swiftpm_pin: unchanged: $out');
  } else {
    file.writeAsStringSync(result.bytes);
    _out.writeln('swiftpm_pin: wrote $out; check it in');
  }
  return 0;
}

String? _adjacentAppleModel(String out, String appDir) {
  final String besideOut = p.join(p.dirname(out), 'apple_model.json');
  if (File(besideOut).existsSync()) return besideOut;
  final String inApp = p.join(appDir, 'apple_model.json');
  if (File(inApp).existsSync()) return inApp;
  return null;
}

Future<void> _runPubGetForPin(String appDir, Map<String, String> env) async {
  CliSdkInfo? info;
  final String? cliInfoKey = env['SWIFTPM_PIN_CLI_INFO'];
  if (cliInfoKey != null && cliInfoKey.isNotEmpty) {
    final String infoPath = Runfiles.create().rlocation(cliInfoKey);
    info = CliSdkInfo.fromJson(File(infoPath).readAsStringSync());
  }
  try {
    await runFlutterPubGet(
      toolName: 'swiftpm_pin',
      appDir: appDir,
      self: Platform.resolvedExecutable,
      environment: env,
      wantedVersion: info?.version,
      localPath: info?.localPath,
      workspaceDir: env['BUILD_WORKSPACE_DIRECTORY'],
      log: _err,
    );
  } on StockFlutterException catch (e) {
    throw PinException(e.message);
  }
}

Map<String, List<String>> _parseExtraProducts(List<String> entries) {
  final raw = <String, List<String>>{};
  for (final entry in entries) {
    final int colon = entry.indexOf(':');
    if (colon <= 0 || colon == entry.length - 1) {
      throw PinException(
        'invalid --extra-product `$entry`: expected <package-identity>:<product>',
      );
    }
    final String identity = entry.substring(0, colon);
    final String product = entry.substring(colon + 1);
    if (product.contains(':')) {
      throw PinException(
        'invalid --extra-product `$entry`: expected <package-identity>:<product>',
      );
    }
    raw.putIfAbsent(identity, () => <String>[]).add(product);
  }
  return normalizeExtraProducts(raw);
}
