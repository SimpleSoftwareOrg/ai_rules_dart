import 'dart:io';
import 'dart:ui' show ViewPadding;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

String _pad(ViewPadding p) => '${p.left},${p.top},${p.right},${p.bottom}';

Future<Map<String, String>> _captureState() async {
  final TestWidgetsFlutterBinding b =
      WidgetsBinding.instance as TestWidgetsFlutterBinding;
  final TestPlatformDispatcher pd = b.platformDispatcher;
  final TestFlutterView v = pd.views.first;
  final ImageCache cache = PaintingBinding.instance.imageCache;
  final ByteData? reply = await b.defaultBinaryMessenger.send(
    'probe/test_channel',
    null,
  );

  final golden = goldenFileComparator;
  final String goldenDesc = golden is LocalFileComparator
      ? 'LocalFileComparator(endsWithTest=${golden.basedir.path.endsWith('/test/')})'
      : golden.runtimeType.toString();

  final String onErrorDesc = FlutterError.onError == null
      ? 'null'
      : identical(FlutterError.onError, FlutterError.dumpErrorToConsole)
      ? 'dumpErrorToConsole'
      : identical(FlutterError.onError, FlutterError.presentError)
      ? 'presentError'
      : FlutterError.onError.runtimeType.toString();

  final String errorWidgetDesc = ErrorWidget.builder.runtimeType.toString();

  final String debugPrintDesc = identical(debugPrint, b.debugPrintOverride)
      ? 'binding.debugPrintOverride'
      : identical(debugPrint, debugPrintSynchronously)
      ? 'debugPrintSynchronously'
      : identical(debugPrint, debugPrintThrottled)
      ? 'debugPrintThrottled'
      : debugPrint.runtimeType.toString();

  return <String, String>{
    'automatedBinding': '${b is AutomatedTestWidgetsFlutterBinding}',
    'pubspecExists': '${File('pubspec.yaml').existsSync()}',
    'httpOverride': '${HttpOverrides.current?.runtimeType}',
    'golden': goldenDesc,
    'autoUpdateGoldenFiles': '$autoUpdateGoldenFiles',
    'onError': onErrorDesc,
    'errorWidgetBuilder': errorWidgetDesc,
    'debugPrint': debugPrintDesc,
    'debugDisableShadows': '$debugDisableShadows',
    'disableShadowsMatchesBinding':
        '${debugDisableShadows == b.disableShadows}',
    'timeDilation': '$timeDilation',
    'debugDefaultTargetPlatformOverride': '$debugDefaultTargetPlatformOverride',
    'debugBrightnessOverride': '$debugBrightnessOverride',
    'debugDoublePrecision': '$debugDoublePrecision',
    'debugPrintGestureArenaDiagnostics': '$debugPrintGestureArenaDiagnostics',
    'debugPrintHitTestResults': '$debugPrintHitTestResults',
    'debugPrintRecognizerCallbacksTrace': '$debugPrintRecognizerCallbacksTrace',
    'debugPrintResamplingMargin': '$debugPrintResamplingMargin',
    'debugInvertOversizedImages': '$debugInvertOversizedImages',
    'debugNetworkImageHttpClientProvider':
        '${debugNetworkImageHttpClientProvider != null}',
    'debugOnPaintImage': '${debugOnPaintImage != null}',
    'debugCheckIntrinsicSizes': '$debugCheckIntrinsicSizes',
    'debugDisableClipLayers': '$debugDisableClipLayers',
    'debugDisableOpacityLayers': '$debugDisableOpacityLayers',
    'debugDisablePhysicalShapeLayers': '$debugDisablePhysicalShapeLayers',
    'debugOnProfilePaint': '${debugOnProfilePaint != null}',
    'debugPaintBaselinesEnabled': '$debugPaintBaselinesEnabled',
    'debugPaintLayerBordersEnabled': '$debugPaintLayerBordersEnabled',
    'debugPaintPointersEnabled': '$debugPaintPointersEnabled',
    'debugPaintSizeEnabled': '$debugPaintSizeEnabled',
    'debugPaintTextLayoutBoxes': '$debugPaintTextLayoutBoxes',
    'debugPrintLayouts': '$debugPrintLayouts',
    'debugPrintMarkNeedsLayoutStacks': '$debugPrintMarkNeedsLayoutStacks',
    'debugPrintMarkNeedsPaintStacks': '$debugPrintMarkNeedsPaintStacks',
    'debugProfileLayoutsEnabled': '$debugProfileLayoutsEnabled',
    'debugProfilePaintsEnabled': '$debugProfilePaintsEnabled',
    'debugRepaintRainbowEnabled': '$debugRepaintRainbowEnabled',
    'debugRepaintTextRainbowEnabled': '$debugRepaintTextRainbowEnabled',
    'debugHighlightDeprecatedWidgets': '$debugHighlightDeprecatedWidgets',
    'debugPrintBuildScope': '$debugPrintBuildScope',
    'debugPrintGlobalKeyedWidgetLifecycle':
        '$debugPrintGlobalKeyedWidgetLifecycle',
    'debugPrintRebuildDirtyWidgets': '$debugPrintRebuildDirtyWidgets',
    'debugPrintScheduleBuildForStacks': '$debugPrintScheduleBuildForStacks',
    'debugProfileBuildsEnabled': '$debugProfileBuildsEnabled',
    'debugProfileBuildsEnabledUserWidgets':
        '$debugProfileBuildsEnabledUserWidgets',
    'debugOnRebuildDirtyWidget': '${debugOnRebuildDirtyWidget != null}',
    'debugPrintBeginFrameBanner': '$debugPrintBeginFrameBanner',
    'debugPrintScheduleFrameStacks': '$debugPrintScheduleFrameStacks',
    'debugPrintEndFrameBanner': '$debugPrintEndFrameBanner',
    'debugKeyEventSimulatorTransitModeOverride':
        '$debugKeyEventSimulatorTransitModeOverride',
    'debugPrintKeyboardEvents': '$debugPrintKeyboardEvents',
    'pd.platformBrightness': '${pd.platformBrightness}',
    'pd.textScaleFactor': '${pd.textScaleFactor}',
    'pd.locales': '${pd.locales}',
    'pd.a11y.boldText': '${pd.accessibilityFeatures.boldText}',
    'pd.a11y.highContrast': '${pd.accessibilityFeatures.highContrast}',
    'pd.a11y.disableAnimations':
        '${pd.accessibilityFeatures.disableAnimations}',
    'pd.brieflyShowPassword': '${pd.brieflyShowPassword}',
    'pd.alwaysUse24HourFormat': '${pd.alwaysUse24HourFormat}',
    'pd.semanticsEnabled': '${pd.semanticsEnabled}',
    'pd.defaultRouteName': pd.defaultRouteName,
    'v.physicalSize': '${v.physicalSize}',
    'v.devicePixelRatio': '${v.devicePixelRatio}',
    'v.viewInsets': _pad(v.viewInsets),
    'v.padding': _pad(v.padding),
    'v.viewPadding': _pad(v.viewPadding),
    'v.systemGestureInsets': _pad(v.systemGestureInsets),
    'v.gestureSettings': '${v.gestureSettings}',
    'renderView.size': b.renderViews.isEmpty
        ? 'none'
        : '${b.renderViews.first.size}',
    'imageCache.currentSize': '${cache.currentSize}',
    'imageCache.currentSizeBytes': '${cache.currentSizeBytes}',
    'imageCache.liveImageCount': '${cache.liveImageCount}',
    'imageCache.maximumSize': '${cache.maximumSize}',
    'imageCache.maximumSizeBytes': '${cache.maximumSizeBytes}',
    'imageCache.pendingImageCount': '${cache.pendingImageCount}',
    'messenger.probeReply': reply == null
        ? 'null'
        : 'len=${reply.lengthInBytes}',
  };
}

Map<String, String> _expectedState(String expectedOnError) => <String, String>{
  'automatedBinding': 'true',
  'pubspecExists': 'true',
  'httpOverride': '_MockHttpOverrides',
  'golden': 'LocalFileComparator(endsWithTest=true)',
  'autoUpdateGoldenFiles': 'false',
  'onError': expectedOnError,
  'errorWidgetBuilder': '(FlutterErrorDetails) => Widget',
  'debugPrint': 'binding.debugPrintOverride',
  'debugDisableShadows': 'true',
  'disableShadowsMatchesBinding': 'true',
  'timeDilation': '1.0',
  'debugDefaultTargetPlatformOverride': 'null',
  'debugBrightnessOverride': 'null',
  'debugDoublePrecision': 'null',
  'debugPrintGestureArenaDiagnostics': 'false',
  'debugPrintHitTestResults': 'false',
  'debugPrintRecognizerCallbacksTrace': 'false',
  'debugPrintResamplingMargin': 'false',
  'debugInvertOversizedImages': 'false',
  'debugNetworkImageHttpClientProvider': 'false',
  'debugOnPaintImage': 'false',
  'debugCheckIntrinsicSizes': 'false',
  'debugDisableClipLayers': 'false',
  'debugDisableOpacityLayers': 'false',
  'debugDisablePhysicalShapeLayers': 'false',
  'debugOnProfilePaint': 'false',
  'debugPaintBaselinesEnabled': 'false',
  'debugPaintLayerBordersEnabled': 'false',
  'debugPaintPointersEnabled': 'false',
  'debugPaintSizeEnabled': 'false',
  'debugPaintTextLayoutBoxes': 'false',
  'debugPrintLayouts': 'false',
  'debugPrintMarkNeedsLayoutStacks': 'false',
  'debugPrintMarkNeedsPaintStacks': 'false',
  'debugProfileLayoutsEnabled': 'false',
  'debugProfilePaintsEnabled': 'false',
  'debugRepaintRainbowEnabled': 'false',
  'debugRepaintTextRainbowEnabled': 'false',
  'debugHighlightDeprecatedWidgets': 'false',
  'debugPrintBuildScope': 'false',
  'debugPrintGlobalKeyedWidgetLifecycle': 'false',
  'debugPrintRebuildDirtyWidgets': 'false',
  'debugPrintScheduleBuildForStacks': 'false',
  'debugProfileBuildsEnabled': 'false',
  'debugProfileBuildsEnabledUserWidgets': 'false',
  'debugOnRebuildDirtyWidget': 'false',
  'debugPrintBeginFrameBanner': 'false',
  'debugPrintScheduleFrameStacks': 'false',
  'debugPrintEndFrameBanner': 'false',
  'debugKeyEventSimulatorTransitModeOverride': 'null',
  'debugPrintKeyboardEvents': 'false',
  'pd.platformBrightness': 'Brightness.light',
  'pd.textScaleFactor': '1.0',
  'pd.locales': '[en_US, zh_CN]',
  'pd.a11y.boldText': 'false',
  'pd.a11y.highContrast': 'false',
  'pd.a11y.disableAnimations': 'false',
  'pd.brieflyShowPassword': 'true',
  'pd.alwaysUse24HourFormat': 'false',
  'pd.semanticsEnabled': 'false',
  'pd.defaultRouteName': '/',
  'v.physicalSize': 'Size(2400.0, 1800.0)',
  'v.devicePixelRatio': '3.0',
  'v.viewInsets': '0.0,0.0,0.0,0.0',
  'v.padding': '0.0,0.0,0.0,0.0',
  'v.viewPadding': '0.0,0.0,0.0,0.0',
  'v.systemGestureInsets': '0.0,0.0,0.0,0.0',
  'v.gestureSettings':
      'GestureSettings(physicalTouchSlop: null, physicalDoubleTapSlop: null)',
  'renderView.size': 'Size(800.0, 600.0)',
  'imageCache.currentSize': '0',
  'imageCache.currentSizeBytes': '0',
  'imageCache.liveImageCount': '0',
  'imageCache.maximumSize': '1000',
  'imageCache.maximumSizeBytes': '104857600',
  'imageCache.pendingImageCount': '0',
};

void _check(
  String phase,
  Map<String, String> state,
  String expectedOnError, {
  bool requireRenderView = false,
}) {
  final expected = _expectedState(expectedOnError);
  for (final entry in expected.entries) {
    if (entry.key == 'renderView.size' &&
        !requireRenderView &&
        state[entry.key] == 'none') {
      continue;
    }
    expect(
      state[entry.key],
      entry.value,
      reason: '[$phase] ${entry.key} differed from standalone run',
    );
  }
  // TestDefaultBinaryMessenger has no clear/reset API in flutter_test; print
  // it so runs can observe that mock handlers remain shared across files.
  // ignore: avoid_print
  print('PROBE[$phase] messenger.probeReply=${state['messenger.probeReply']}');
}

void main() {
  setUpAll(() async {
    final state = await _captureState();
    _check('setUpAll', state, 'presentError');
  });

  testWidgets('first testWidgets checks initial state', (tester) async {
    final state = await tester.runAsync(_captureState);
    _check(
      'firstTestWidgets',
      state!,
      '(FlutterErrorDetails) => void',
      requireRenderView: true,
    );
  });

  test('plain test checks initial state', () async {
    final state = await _captureState();
    _check('plainTest', state, 'presentError');
  });
}
