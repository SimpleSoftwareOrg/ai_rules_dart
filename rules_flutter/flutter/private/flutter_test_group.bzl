"""Implementation of the experimental `flutter_test_group` rule.

Compiles each member `flutter_test`'s own sources as one small module with its
outline under the group's name (leaving every `flutter_test` target untouched),
generates one bootstrap entry that imports each member and calls its `main()`
inside `group('<test_path>', ...)`, compiles that entry against the members'
and dependencies' outlines, links it with the shared test part, and runs it in
one `flutter_tester` process with the shared framework snapshot.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@rules_dart//dart:utils.bzl", "runfiles_path")

# buildifier: disable=bzl-visibility
load(
    "@rules_dart//dart/internal:utils.bzl",
    "MODULAR_KERNEL_ATTRS",
    "MODULAR_KERNEL_TOOLCHAINS",
    "kernel_packages_consistent",
)
load(
    "//flutter/private:app_entrypoint.bzl",
    "app_main_location",
    "synthesize_app_package",
)
load(
    "//flutter/private:flutter_kernel_module.bzl",
    "compile_flutter_test_group_kernel",
)
load(
    "//flutter/private:flutter_kernel_tools.bzl",
    "required_flutter_kernel_tools",
)
load(
    "//flutter/private:flutter_test_common.bzl",
    "FlutterTestSuiteInfo",
    "flutter_test_runner",
    "make_test_artifacts",
    "make_test_selection",
)

# `//docs` extracts the rule's attribute docs (the macro of `//flutter:defs.bzl` has none).
visibility(["//docs", "//flutter/..."])

def _dart_string(s):
    """Quotes `s` as a single-quoted Dart string literal."""
    return "'%s'" % s.replace("\\", "\\\\").replace("'", "\\'").replace("$", "\\$").replace("\n", "\\n").replace("\r", "\\r")

def _assets_difference(first_label, first, other_label, other):
    """Describes how two members' `test_assets` / `flutter_assets` differ and what to do, or None."""
    if first.flutter_assets == other.flutter_assets:
        return None
    first_shared = first.flutter_assets.owner != first_label
    other_shared = other.flutter_assets.owner != other_label
    if first_shared and other_shared:
        return "`test_assets` / `flutter_assets` (%s uses %s, %s uses %s; set the same `test_assets` target on both or put them in separate groups)" % (
            first_label,
            first.flutter_assets.owner,
            other_label,
            other.flutter_assets.owner,
        )
    if first_shared or other_shared:
        shared_label, shared_owner, own_label = (
            (first_label, first.flutter_assets.owner, other_label) if first_shared else (other_label, other.flutter_assets.owner, first_label)
        )
        return "`test_assets` / `flutter_assets` (%s uses shared target %s, %s bundles its own; set the same `test_assets` target on both, set `test_assets = False` on both, or put them in separate groups)" % (
            shared_label,
            shared_owner,
            own_label,
        )
    asset_diffs = []
    if first.pubspec != other.pubspec:
        asset_diffs.append("`pubspec`")

    # lint-allow: depset-flatten terminal: flutter_test_group compares member pubspec_srcs
    first_srcs = sorted([f.short_path for f in first.pubspec_srcs.to_list()])

    # lint-allow: depset-flatten terminal: flutter_test_group compares member pubspec_srcs
    other_srcs = sorted([f.short_path for f in other.pubspec_srcs.to_list()])
    if first_srcs != other_srcs:
        asset_diffs.append("`pubspec_srcs`")
    if first.asset_transformers != other.asset_transformers:
        asset_diffs.append("`asset_transformers`")
    if first.build_name != other.build_name:
        asset_diffs.append("`build_name`")
    if first.build_number != other.build_number:
        asset_diffs.append("`build_number`")
    if not asset_diffs:
        return None
    return "`test_assets` / `flutter_assets` (differs in %s; make those match, set the same `test_assets` target on both, or put them in separate groups)" % ", ".join(asset_diffs)

def _differences(first_label, first, other_label, other):
    """The names of the settings in which two members cannot share a process.

    Args:
      first_label: Label of the first member.
      first: The `FlutterTestSuiteInfo` of the first member.
      other_label: Label of the other member.
      other: The `FlutterTestSuiteInfo` of another member.

    Returns:
      A list of names, empty when they can.
    """
    names = []
    if first.project_dir != other.project_dir:
        names.append("project directory (`pubspec`)")
    assets_diff = _assets_difference(first_label, first, other_label, other)
    if assets_diff != None:
        names.append(assets_diff)
    if first.defines != other.defines:
        names.append("`defines`")
    if first.track_widget_creation != other.track_widget_creation:
        names.append("`track_widget_creation`")
    if first.enable_impeller != other.enable_impeller:
        names.append("`enable_impeller`")
    if first.env != other.env:
        names.append("`env`")
    if sorted(first.env_inherit) != sorted(other.env_inherit):
        names.append("`env_inherit`")
    if first.include_tags != other.include_tags:
        names.append("`include_tags`")
    if first.exclude_tags != other.exclude_tags:
        names.append("`exclude_tags`")
    if first.dart_test_yaml != other.dart_test_yaml or first.dart_test_yaml_file != other.dart_test_yaml_file:
        names.append("`dart_test.yaml`")
    if first.test_config_file != other.test_config_file:
        names.append("`flutter_test_config.dart`")
    if first.has_flutter_test != other.has_flutter_test:
        names.append("`package:flutter_test` dependency")
    return names

def _member_packages(label, suite):
    """Rebuilds a member's package records lazily from its `transitive_packages` depset."""

    # lint-allow: depset-flatten terminal: flutter_test_group merges member package configs
    raw = suite.transitive_packages.to_list()
    seen = {}
    deduped = []
    for pkg in raw:
        key = (pkg.package_name, pkg.lib_root)
        if key not in seen:
            seen[key] = True
            deduped.append(pkg)
    return synthesize_app_package(label, deduped, suite.package_name, suite.lib_root, suite.language_version)

def _merge_packages(ctx, members):
    """Merges `DartPackageInfo` records across members, failing if any name conflicts."""
    per_member = []
    merged = []
    by_name = {}
    for label, suite in members:
        pkgs = _member_packages(label, suite)
        per_member.append(pkgs)
        for pkg in pkgs:
            if not pkg.package_name:
                continue
            owner, owned = by_name.get(pkg.package_name, (None, None))
            if owner == None:
                by_name[pkg.package_name] = (label, pkg)
                merged.append(pkg)
            elif owned.lib_root != pkg.lib_root:
                fail("%s: %s and %s have different packages named `%s` (%s and %s), and a group maps a name once" % (
                    ctx.label,
                    owner,
                    label,
                    pkg.package_name,
                    owned.lib_root or ".",
                    pkg.lib_root or ".",
                ))
    if not kernel_packages_consistent(merged):
        fail("%s: members' package records cannot share one package config" % ctx.label)
    return merged, per_member

def _check_members(ctx):
    """Fails unless every member can run in one `flutter_tester` process with the others."""
    if ctx.target_platform_has_constraint(ctx.attr._windows_constraint[platform_common.ConstraintValueInfo]):
        fail("%s: flutter_test_group is only supported on Linux and macOS, not Windows; set target_compatible_with on the group to leave it out there" % ctx.label)
    if not ctx.attr.tests:
        fail("%s: `tests` is empty" % ctx.label)
    if ctx.attr.shard_count > 1:
        fail("%s: a group takes no `shard_count`: every shard would load all the files; make several groups instead" % ctx.label)
    missing = [str(t.label) for t in ctx.attr.tests if FlutterTestSuiteInfo not in t]
    if missing:
        fail(("%s: `tests` takes `flutter_test` targets; " +
              "these are not: %s") % (ctx.label, ", ".join(missing)))
    members = [(t.label, t[FlutterTestSuiteInfo]) for t in ctx.attr.tests]
    first_label, first = members[0]
    paths = {}
    for label, suite in members:
        if suite.has_code_assets:
            fail("%s: %s has native code assets, which a group cannot run; leave it out" % (ctx.label, label))
        if suite.args:
            fail("%s: %s has `args`, which a group would drop; leave it out" % (ctx.label, label))
        if suite.shard_count > 1:
            fail("%s: %s has `shard_count` > 1, which a group cannot run; leave it out" % (ctx.label, label))
        differences = _differences(first_label, first, label, suite)
        if differences:
            fail("%s: %s and %s differ in %s, so they cannot share a process" % (
                ctx.label,
                first_label,
                label,
                ", ".join(differences),
            ))
        test_path = suite.main_file.short_path
        if test_path in paths:
            fail("%s: %s and %s are both the test path %s" % (ctx.label, paths[test_path], label, test_path))
        paths[test_path] = label
    packages, member_packages = _merge_packages(ctx, members)
    return members, packages, member_packages

def _failure_subdir(test_path):
    """Per-file subdirectory name under `failures/` for golden diff PNGs."""
    stem = test_path.removesuffix(".dart").replace("\\", "/")
    return stem.strip("/")

def same_package_rule_name(test, pkg):
    """Returns the rule name when `test` names a target in `pkg`, else None.

    Recognizes `:name`, bare `name`, `//pkg:name`, `@//pkg:name`, and
    `@@//pkg:name` (including the root package where `pkg == ""`).

    Args:
      test: Candidate target label string from `tests`.
      pkg: Result of `native.package_name()` for the calling package.

    Returns:
      The rule name string if `test` is in `pkg`, else None.
    """
    if type(test) != "string":
        return None
    if test.startswith(":"):
        return test[1:]
    normalized = test
    if normalized.startswith("@@//"):
        normalized = normalized[2:]
    elif normalized.startswith("@//"):
        normalized = normalized[1:]
    prefix = "//%s:" % pkg
    if normalized.startswith(prefix):
        return normalized[len(prefix):]
    if ":" not in test and "/" not in test:
        return test
    return None

_FLUTTER_IMPORTS = """import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
"""

# The part of a group's entry that needs `flutter_test`.
#
# The group makes its own binding before the first `main()`: only a messenger of
# its own can list the mock channels, because Flutter's keeps them private.
_FLUTTER_HELPERS = """
typedef _Mocks = Map<String, (MessageHandler, Object?)?>;

class _GroupMessenger extends TestDefaultBinaryMessenger {
  _GroupMessenger(super.delegate);

  final _Mocks _mocks = {};

  _Mocks get mocks => {..._mocks};

  @override
  void setMockMessageHandler(
    String channel,
    MessageHandler? handler, [
    Object? identity,
  ]) {
    super.setMockMessageHandler(channel, handler, identity);
    _mocks[channel] = handler == null ? null : (handler, identity);
  }

  void apply(_Mocks mocks) => mocks.forEach(
    (channel, mock) => setMockMessageHandler(channel, mock?.$1, mock?.$2),
  );

  void restore(_Mocks mocks) =>
      apply({for (final channel in _mocks.keys) channel: mocks[channel]});
}

class _GroupBinding extends AutomatedTestWidgetsFlutterBinding {
  bool sawWidgetTest = false;

  @override
  _GroupMessenger createBinaryMessenger() =>
      _GroupMessenger(super.createBinaryMessenger());

  @override
  _GroupMessenger get defaultBinaryMessenger =>
      super.defaultBinaryMessenger as _GroupMessenger;

  // `testWidgets` reads this while it declares a test.
  @override
  Timeout get defaultTestTimeout {
    sawWidgetTest = true;
    return super.defaultTestTimeout;
  }
}

_GroupBinding? _binding;
GoldenFileComparator? _defaultGoldenComparator;
int _fontLoads = 0;

// What a file finds when it runs alone: the state after flutter_test_config.dart.
late String _startFolder;
late HttpOverrides? _startHttp;
late GoldenFileComparator _startGolden;
late DebugPrintCallback _startDebugPrint;

// The same, read when the first file starts: all `main()`s ran, and
// `WidgetInspectorService` changed the error handlers.
bool _started = false;
late FlutterExceptionHandler? _startOnError;
late ErrorWidgetBuilder _startErrorWidget;
late int _startImageCacheSize;
late int _startImageCacheBytes;
late _Mocks _startMocks;
late AllMessagesHandler? _startAllMessages;

bool get _hasConfigGolden => !identical(_startGolden, _defaultGoldenComparator);

void _refuse(String message) => throw StateError('flutter_test_group: $message');

void _startGroup() {
  if (_binding == null && BindingBase.debugBindingType() != null) {
    _refuse(
      'flutter_test_config.dart creates a widget binding, and the group has '
      '`binding = "none"`. Set `binding = "widget"`.',
    );
  }
  _startFolder = Directory.current.path;
  _startHttp = HttpOverrides.current;
  _startGolden = goldenFileComparator;
  _startDebugPrint = debugPrint;
  if (_binding case final binding?) {
    binding.systemFonts.addListener(() => _fontLoads++);
  } else {
    ui.channelBuffers.setListener('flutter/system', (message, answer) {
      final text = message == null
          ? ''
          : utf8.decode(Uint8List.sublistView(message));
      if (text.contains('fontsChange')) _fontLoads++;
      answer(null);
    });
  }
}

void _startFirstFile() {
  if (_started) return;
  _started = true;
  _startOnError = FlutterError.onError;
  _startErrorWidget = ErrorWidget.builder;
  if (_binding case final binding?) {
    _startImageCacheSize = binding.imageCache.maximumSize;
    _startImageCacheBytes = binding.imageCache.maximumSizeBytes;
    _startMocks = binding.defaultBinaryMessenger.mocks;
    _startAllMessages = binding.defaultBinaryMessenger.allMessagesHandler;
  }
}

/// Runs one file's `main()` in a group of its own.
void _groupFile(String testPath, String failureSubdir, void Function() testMain) {
  group(testPath, () {
    final messenger = _binding?.defaultBinaryMessenger;
    final goldenBeforeGroup = goldenFileComparator;
    if (!_hasConfigGolden) {
      goldens.installBazelGoldenFileComparator(
        testPathOverride: testPath,
        testFileOverride: _resolveMemberTestFile(testPath),
        failureSubdir: failureSubdir,
      );
    }
    final goldenBefore = goldenFileComparator;
    final mocksBefore = messenger?.mocks;
    final allMessagesBefore = messenger?.allMessagesHandler;
    GoldenFileComparator? fileGolden;
    _Mocks fileMocks = const {};
    AllMessagesHandler? fileAllMessages;
    int? fontLoads;
    bool hadBinding = false;

    setUpAll(() async {
      _startFirstFile();
      messenger?.restore(_startMocks);
      messenger?.allMessagesHandler = _startAllMessages;
      await _resetBetweenFiles(testPath, failureSubdir, fileGolden);
      messenger?.apply(fileMocks);
      if (fileAllMessages != null) messenger?.allMessagesHandler = fileAllMessages;
      hadBinding = BindingBase.debugBindingType() != null;
      fontLoads = _fontLoads;
    });
    // Registered before the file's own, so it runs after them.
    tearDownAll(() {
      if (!hadBinding) _refuseBinding(testPath);
      if (fontLoads != null && fontLoads != _fontLoads) {
        _refuse(
          '$testPath loads a font, and Flutter cannot unload it: the text of '
          'later files gets another size. Load it in flutter_test_config.dart, '
          'or leave the file out of the group.',
        );
      }
    });

    testMain();

    _refuseBinding(testPath);
    if (!identical(HttpOverrides.current, _startHttp)) {
      _refuse(
        '$testPath sets HttpOverrides.global in main(); set it in setUpAll or '
        'leave the file out of the group.',
      );
    }
    if (!identical(goldenFileComparator, goldenBefore)) {
      fileGolden = goldenFileComparator;
    }
    goldenFileComparator = goldenBeforeGroup;
    if (messenger != null) {
      fileMocks = {
        for (final MapEntry(key: channel, value: mock) in messenger.mocks.entries)
          if (mock != mocksBefore![channel]) channel: mock,
      };
      if (messenger.allMessagesHandler != allMessagesBefore) {
        fileAllMessages = messenger.allMessagesHandler;
      }
      messenger.restore(mocksBefore!);
      messenger.allMessagesHandler = allMessagesBefore;
    }
  });
}

void _refuseBinding(String testPath) {
  if (_binding != null || BindingBase.debugBindingType() == null) return;
  _refuse(
    '$testPath creates a widget binding, and later files of this group would '
    'find it. Leave the file out of the group, or set `binding = "widget"` '
    'when all files need one.',
  );
}

String _resolveMemberTestFile(String testPath) {
  final String? runfilesRoot = Platform.environment['FLUTTER_TEST_RUNFILES_ROOT'];
  if (runfilesRoot != null && runfilesRoot.isNotEmpty) {
    return Directory(runfilesRoot).uri.resolve(testPath).toFilePath();
  }
  final String? firstFile = Platform.environment['FLUTTER_TEST_FILE'];
  final String? firstPath = Platform.environment['FLUTTER_TEST_PATH'];
  if (firstFile != null && firstPath != null && firstFile.endsWith(firstPath)) {
    final String root = firstFile.substring(0, firstFile.length - firstPath.length);
    return Directory(root).uri.resolve(testPath).toFilePath();
  }
  return File(testPath).absolute.path;
}

Future<void> _resetBetweenFiles(
  String testPath,
  String failureSubdir,
  GoldenFileComparator? fileGolden,
) async {
  // A comparator of the file's `main()` or of flutter_test_config.dart stays.
  if (fileGolden != null) {
    goldenFileComparator = fileGolden;
  } else if (_hasConfigGolden) {
    goldenFileComparator = _startGolden;
  } else {
    goldens.installBazelGoldenFileComparator(
      testPathOverride: testPath,
      testFileOverride: _resolveMemberTestFile(testPath),
      failureSubdir: failureSubdir,
    );
  }
  autoUpdateGoldenFiles = false;
  try {
    if (Directory.current.path != _startFolder) {
      Directory.current = Directory(_startFolder);
    }
  } catch (_) {}
  HttpOverrides.global = _startHttp;

  final binding = _binding;
  if (binding == null) {
    debugPrint = _startDebugPrint;
    debugDisableShadows = false;
  } else {
    // The binding's values, not those from before it: every widget test checks them.
    debugPrint = binding.debugPrintOverride;
    debugDisableShadows = binding.disableShadows;
    binding.reset();
    binding.platformDispatcher.clearAllTestValues();
    for (final view in binding.platformDispatcher.views) {
      view.reset();
    }
    binding.resetEpoch();
    binding.imageCache
      ..clear()
      ..clearLiveImages()
      ..maximumSize = _startImageCacheSize
      ..maximumSizeBytes = _startImageCacheBytes;
    binding.resetFirstFrameSent();
    binding.resetGestureBinding();
    binding.testTextInput.reset();
  }

  // Everything `debugAssertAll*VarsUnset` checks, and one more.
  timeDilation = 1.0;
  debugDefaultTargetPlatformOverride = null;
  debugBrightnessOverride = null;
  debugDoublePrecision = null;
  debugPrintGestureArenaDiagnostics = false;
  debugPrintHitTestResults = false;
  debugPrintRecognizerCallbacksTrace = false;
  debugPrintResamplingMargin = false;
  debugInvertOversizedImages = false;
  debugNetworkImageHttpClientProvider = null;
  debugOnPaintImage = null;
  debugCheckIntrinsicSizes = false;
  debugDisableClipLayers = false;
  debugDisableOpacityLayers = false;
  debugDisablePhysicalShapeLayers = false;
  debugOnProfilePaint = null;
  debugPaintBaselinesEnabled = false;
  debugPaintLayerBordersEnabled = false;
  debugPaintPointersEnabled = false;
  debugPaintSizeEnabled = false;
  debugPaintTextLayoutBoxes = false;
  debugPrintLayouts = false;
  debugPrintMarkNeedsLayoutStacks = false;
  debugPrintMarkNeedsPaintStacks = false;
  debugProfileLayoutsEnabled = false;
  debugProfilePaintsEnabled = false;
  debugRepaintRainbowEnabled = false;
  debugRepaintTextRainbowEnabled = false;
  debugHighlightDeprecatedWidgets = false;
  debugPrintBuildScope = false;
  debugPrintGlobalKeyedWidgetLifecycle = false;
  debugPrintRebuildDirtyWidgets = false;
  debugPrintScheduleBuildForStacks = false;
  debugProfileBuildsEnabled = false;
  debugProfileBuildsEnabledUserWidgets = false;
  debugOnRebuildDirtyWidget = null;
  debugPrintBeginFrameBanner = false;
  debugPrintEndFrameBanner = false;
  debugPrintScheduleFrameStacks = false;
  debugKeyEventSimulatorTransitModeOverride = null;
  debugPrintKeyboardEvents = false;

  FlutterError.onError = _startOnError;
  ErrorWidget.builder = _startErrorWidget;

  // Last, as it can throw: `runTest` checks the variables above.
  if (binding != null) {
    try {
      await binding.runTest(() async {
        await binding.setSurfaceSize(null);
        for (final view in binding.renderViews) {
          view.configuration = binding.createViewConfigurationFor(view);
        }
      }, () {});
    } finally {
      binding.postTest();
    }
  }
}
"""

_REFUSE_UNCLEAR_BINDING = """  if (!_binding!.sawWidgetTest) {
    _refuse(
      'no file calls `testWidgets`. Set `binding = "none"` on the group if its '
      'files need no widget binding, or `binding = "widget"` if they do: with '
      'one, a test that forgets to create it passes here and fails alone.',
    );
  }
"""

def make_group_bootstrap_content(members, golden_comparator_import = None, test_config_import = None, binding = "auto"):
    """Generates the bootstrap source that calls each member's `main()` in its own `group()`.

    Public inside `//flutter/...` so tests and the 14-package verification
    harness exercise the exact entry file the rule generates.

    Args:
      members: List of `(label, FlutterTestSuiteInfo)` pairs (or structs with
        `test_import` and `test_path`).
      golden_comparator_import: Basename of the staged golden comparator, or
        None for a `test_api`-only group.
      test_config_import: Import URI of the shared `flutter_test_config.dart`,
        or None.
      binding: The rule's `binding`; has no effect in a `test_api`-only group.

    Returns:
      Dart source string.
    """
    has_flutter = golden_comparator_import != None
    imports = []
    calls = []
    for i, (_, suite) in enumerate(members):
        alias = "t%d" % i
        test_path = suite.main_file.short_path if hasattr(suite, "main_file") else suite.test_path
        imports.append("import %s as %s;" % (_dart_string(suite.test_import), alias))
        if has_flutter:
            calls.append("  _groupFile(%s, %s, () => %s.main());" % (
                _dart_string(test_path),
                _dart_string(_failure_subdir(test_path)),
                alias,
            ))
        else:
            calls.append("  group(%s, () {\n    %s.main();\n  });" % (_dart_string(test_path), alias))

    test_import = "import 'package:flutter_test/flutter_test.dart';" if has_flutter else "import 'package:test_api/scaffolding.dart';"
    golden_import = "import %s as goldens;\n" % _dart_string(golden_comparator_import) if has_flutter else ""
    prepare = ""
    start = ""
    finish = ""
    if has_flutter:
        prepare = (
            "    goldens.installBazelGoldenFileComparator();\n" +
            "    _defaultGoldenComparator = goldenFileComparator;\n"
        )
        start = "  _startGroup();\n"
        finish = _REFUSE_UNCLEAR_BINDING if binding == "auto" else ""
    if test_config_import:
        config_import = "import %s as test_config;\n" % _dart_string(test_config_import)
        returned = "() => test_config.testExecutable(_runGroupMain)"
    else:
        config_import = ""
        returned = "_runGroupMain"
    if has_flutter and binding != "none":
        # Not earlier: the binding's `HttpOverrides` would answer the connection to the harness.
        returned = "() {\n      _binding = _GroupBinding();\n      return %s();\n    }" % (
            "(%s)" % returned if test_config_import else returned
        )

    return """// GENERATED by flutter_test_group — do not edit.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

{extra_imports}import 'package:test_api/backend.dart';
{test_import}

{member_imports}
{config_import}{golden_import}
void _catchIsolateErrors() {{
  final errorPort = ReceivePort();
  Isolate.current.setErrorsFatal(false);
  Isolate.current.addErrorListener(errorPort.sendPort);
  errorPort.listen((dynamic message) {{
    final list = message as List;
    final error = IsolateSpawnException(list[0] as String);
    final stack = list[1] == null
        ? StackTrace.empty
        : StackTrace.fromString(list[1] as String);
    Zone.current.handleUncaughtError(error, stack);
  }});
}}
{helpers}
Future<void> _runGroupMain() async {{
{start}{calls}
{finish}}}

Future<void> main() async {{
  final portStr = Platform.environment['FLUTTER_TEST_HARNESS_PORT'];
  if (portStr == null || portStr.isEmpty) {{
    stderr.writeln('flutter_test_group bootstrap: FLUTTER_TEST_HARNESS_PORT not set');
    exit(64);
  }}
  final port = int.parse(portStr);

  final testChannel = RemoteListener.start(() {{
    _catchIsolateErrors();
{prepare}    return {returned};
  }});

  final ws = await WebSocket.connect('ws://127.0.0.1:$port');
  unawaited(ws.map<dynamic>((dynamic m) => json.decode(m as String))
      .pipe(testChannel.sink));
  await ws.addStream(testChannel.stream.map<String>((dynamic m) => json.encode(m)));
  exit(0);
}}
""".format(
        extra_imports = _FLUTTER_IMPORTS if has_flutter else "",
        test_import = test_import,
        member_imports = "\n".join(imports),
        config_import = config_import,
        golden_import = golden_import,
        helpers = _FLUTTER_HELPERS if has_flutter else "",
        prepare = prepare,
        start = start,
        finish = finish,
        calls = "\n".join(calls),
        returned = returned,
    )

def _flutter_test_group_impl(ctx):
    members, packages, member_packages = _check_members(ctx)
    if ctx.configuration.coverage_enabled:
        fail("%s: flutter_test_group does not support `bazel coverage`; run the member targets separately: %s" % (
            ctx.label,
            ", ".join([str(label) for label, _ in members]),
        ))
    first = members[0][1]

    flutter_toolchain = ctx.toolchains["@rules_flutter//flutter:toolchain_type"]
    flutter_sdk_info = flutter_toolchain.flutter_sdk_info
    if not flutter_sdk_info.flutter_tester:
        fail("flutter_test_group requires the active Flutter toolchain to provide a flutter_tester binary.")
    tools = required_flutter_kernel_tools(ctx, flutter_sdk_info)

    staged_comparator = None
    if first.has_flutter_test:
        staged_comparator = ctx.actions.declare_file(ctx.label.name + ".golden_comparator.dart")
        ctx.actions.symlink(
            output = staged_comparator,
            target_file = ctx.file._golden_comparator_src,
        )
    test_config_uri = app_main_location(first.package_name, first.lib_root, first.test_config_file).uri if first.test_config_file else None
    bootstrap = ctx.actions.declare_file(ctx.label.name + "_bootstrap.dart")
    ctx.actions.write(
        output = bootstrap,
        content = make_group_bootstrap_content(
            members,
            golden_comparator_import = staged_comparator.basename if staged_comparator else None,
            test_config_import = test_config_uri,
            binding = ctx.attr.binding,
        ),
    )

    kernel_dill = ctx.actions.declare_file(ctx.label.name + ".dill")
    base_dill, part = compile_flutter_test_group_kernel(
        ctx = ctx,
        flutter_sdk_info = flutter_sdk_info,
        tools = tools,
        bootstrap = bootstrap,
        staged_comparator = staged_comparator,
        packages = packages,
        members = [suite for _, suite in members],
        output = kernel_dill,
        defines = first.defines,
        track_widget_creation = first.track_widget_creation,
        member_packages = member_packages,
    )

    workspace = ctx.workspace_name
    suites_manifest = ctx.actions.declare_file(ctx.label.name + ".suites.json")
    suites_data = [
        {
            "label": str(label),
            "path": suite.main_file.short_path,
        } | ({"libraryTags": runfiles_path(suite.library_tags, workspace)} if suite.library_tags != None else {})
        for label, suite in members
    ]
    ctx.actions.write(
        output = suites_manifest,
        content = json.encode({"suites": suites_data}),
    )
    library_tag_files = [suite.library_tags for _, suite in members if suite.library_tags != None]

    runner = flutter_test_runner(
        ctx = ctx,
        artifacts = make_test_artifacts(
            dill = kernel_dill,
            base_dill = None if first.snapshot_dir != None else base_dill,
            part = part,
            snapshot_dir = first.snapshot_dir,
            assets_dir = first.flutter_assets,
            dart_test_yaml = first.dart_test_yaml_json,
            dart_test_yaml_mode = first.dart_test_yaml,
            suites_manifest = suites_manifest,
        ),
        selection = make_test_selection(
            test_path = first.main_file.short_path,
            enable_impeller = first.enable_impeller,
            include_tags = first.include_tags,
            exclude_tags = first.exclude_tags,
            project_dir = first.project_dir,
        ),
        user_env = first.env,
        data = ctx.attr.data,
        extra_files = library_tag_files,
        env_inherit = first.env_inherit,
    )
    runfiles = runner.runfiles.merge_all([suite.data_runfiles for _, suite in members])
    return [
        DefaultInfo(executable = runner.executable, runfiles = runfiles),
        runner.env,
    ]

# Bazel wants a test rule's name to end in `_test`; the public name is the
# `flutter_test_group` macro of `//flutter:defs.bzl`.
flutter_group_test = rule(
    implementation = _flutter_test_group_impl,
    test = True,
    attrs = {
        "tests": attr.label_list(
            doc = "Experimental. The `flutter_test` targets whose files run in this group. They must " +
                  "share the project directory, assets, defines, `track_widget_creation`, " +
                  "`enable_impeller`, `env`, `env_inherit`, tag selectors, `dart_test.yaml` and " +
                  "`flutter_test_config.dart`.",
            mandatory = True,
        ),
        "data": attr.label_list(
            allow_files = True,
            doc = "Optional extra runtime data files for the group.",
        ),
        "binding": attr.string(
            default = "auto",
            doc = "Whether the files find a widget binding. `widget`: the group creates one before the " +
                  "first file. `none`: the group has none, and a file that creates one fails. `auto`: as " +
                  "`widget`, but the group fails when no file calls `testWidgets`, because its files " +
                  "may need `none`. No effect without `package:flutter_test`.",
            values = ["auto", "none", "widget"],
        ),
        "_extra_dart_defines": attr.label(
            doc = "The //flutter:extra_dart_defines build setting, appended after the members' defines.",
            default = Label("//flutter:extra_dart_defines"),
            providers = [BuildSettingInfo],
        ),
        "_flutter_test_part": attr.label(
            doc = "The //flutter:flutter_test_part build setting.",
            default = Label("//flutter:flutter_test_part"),
            providers = [BuildSettingInfo],
        ),
        "_branch_coverage": attr.label(
            doc = "The //flutter:branch_coverage build setting.",
            default = Label("//flutter:branch_coverage"),
            providers = [BuildSettingInfo],
        ),
        "_tool": attr.label(
            doc = "The test runner binary that hosts the `package:test` protocol and drives `flutter_tester`.",
            default = Label("@rules_flutter_tools//:flutter_test_runner"),
            cfg = "exec",
        ),
        "_golden_comparator_src": attr.label(
            doc = "Golden-file comparator staged into the generated bootstrap.",
            default = Label("//flutter/private/goldens:comparator.dart"),
            allow_single_file = [".dart"],
        ),
        "_windows_constraint": attr.label(
            doc = "Windows platform constraint value, matched against the target platform.",
            default = "@platforms//os:windows",
        ),
    } | MODULAR_KERNEL_ATTRS,
    toolchains = [
        "@rules_flutter//flutter:toolchain_type",
    ] + MODULAR_KERNEL_TOOLCHAINS,
    doc = "Experimental. Runs the files of several `flutter_test` targets in one `flutter_tester` process.",
)
