import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class _DirtyAllHttpOverrides extends HttpOverrides {}

class _DirtyAllGoldenComparator extends GoldenFileComparator {
  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async => true;

  @override
  Future<void> update(Uri golden, Uint8List imageBytes) async {}

  @override
  Uri getTestUri(Uri key, int? version) => key;
}

class _FakeAccessibilityFeatures implements AccessibilityFeatures {
  const _FakeAccessibilityFeatures();

  @override
  bool get accessibleNavigation => true;
  @override
  bool get boldText => true;
  @override
  bool get disableAnimations => true;
  @override
  bool get highContrast => true;
  @override
  bool get invertColors => true;
  @override
  bool get onOffSwitchLabels => true;
  @override
  bool get reduceMotion => true;
  @override
  bool get supportsAnnounce => true;
  @override
  bool get autoPlayAnimatedImages => true;
  @override
  bool get autoPlayVideos => true;
  @override
  bool get deterministicCursor => true;
}

void main() {
  testWidgets('dirty surface size', (tester) async {
    await tester.binding.setSurfaceSize(const Size(321, 654));
    await tester.pump();
    expect(tester.binding.renderViews.first.size, const Size(321, 654));
  });

  // Mutate globals outside testWidgets so testWidgets' own teardown invariants
  // do not mask whether flutter_test_group resets them between files.
  test('dirty all global state', () {
    final TestWidgetsFlutterBinding binding =
        WidgetsBinding.instance as TestWidgetsFlutterBinding;

    Directory.current = Directory.systemTemp;
    HttpOverrides.global = _DirtyAllHttpOverrides();
    goldenFileComparator = _DirtyAllGoldenComparator();
    autoUpdateGoldenFiles = true;
    FlutterError.onError = (FlutterErrorDetails details) {};
    ErrorWidget.builder = (FlutterErrorDetails details) =>
        const SizedBox.shrink();
    debugPrint = (String? message, {int? wrapWidth}) {};
    debugDisableShadows = !binding.disableShadows;

    // Debug variables.
    timeDilation = 7.0;
    debugDefaultTargetPlatformOverride = TargetPlatform.fuchsia;
    debugBrightnessOverride = ui.Brightness.dark;
    debugDoublePrecision = 3;
    debugPrintGestureArenaDiagnostics = true;
    debugPrintHitTestResults = true;
    debugPrintRecognizerCallbacksTrace = true;
    debugPrintResamplingMargin = true;
    debugInvertOversizedImages = true;
    debugNetworkImageHttpClientProvider = () => HttpClient();
    debugOnPaintImage = (_) {};
    debugCheckIntrinsicSizes = true;
    debugDisableClipLayers = true;
    debugDisableOpacityLayers = true;
    debugDisablePhysicalShapeLayers = true;
    debugOnProfilePaint = (_) {};
    debugPaintBaselinesEnabled = true;
    debugPaintLayerBordersEnabled = true;
    debugPaintPointersEnabled = true;
    debugPaintSizeEnabled = true;
    debugPaintTextLayoutBoxes = true;
    debugPrintLayouts = true;
    debugPrintMarkNeedsLayoutStacks = true;
    debugPrintMarkNeedsPaintStacks = true;
    debugProfileLayoutsEnabled = true;
    debugProfilePaintsEnabled = true;
    debugRepaintRainbowEnabled = true;
    debugRepaintTextRainbowEnabled = true;
    debugHighlightDeprecatedWidgets = true;
    debugPrintBuildScope = true;
    debugPrintGlobalKeyedWidgetLifecycle = true;
    debugPrintRebuildDirtyWidgets = true;
    debugPrintScheduleBuildForStacks = true;
    debugProfileBuildsEnabled = true;
    debugProfileBuildsEnabledUserWidgets = true;
    debugOnRebuildDirtyWidget = (_, __) {};
    debugPrintBeginFrameBanner = true;
    debugPrintScheduleFrameStacks = true;
    debugPrintEndFrameBanner = true;
    debugKeyEventSimulatorTransitModeOverride = KeyDataTransitMode.rawKeyData;
    debugPrintKeyboardEvents = true;

    // PlatformDispatcher and view test values.
    final TestPlatformDispatcher pd = binding.platformDispatcher;
    pd.platformBrightnessTestValue = ui.Brightness.dark;
    pd.textScaleFactorTestValue = 2.5;
    pd.localesTestValue = const <ui.Locale>[ui.Locale('fr', 'CA')];
    pd.accessibilityFeaturesTestValue = const _FakeAccessibilityFeatures();
    pd.brieflyShowPasswordTestValue = false;
    pd.alwaysUse24HourFormatTestValue = true;
    pd.semanticsEnabledTestValue = true;
    pd.defaultRouteNameTestValue = '/dirty';
    final TestFlutterView view = pd.views.first;
    view.physicalSize = const Size(1234, 567);
    view.devicePixelRatio = 2.0;
    view.viewInsets = const FakeViewPadding(bottom: 100);
    view.padding = const FakeViewPadding(top: 40);
    view.viewPadding = const FakeViewPadding(top: 40, bottom: 100);
    view.systemGestureInsets = const FakeViewPadding(left: 12);
    view.gestureSettings = const ui.GestureSettings(physicalTouchSlop: 42);

    // Image cache.
    final ImageCache cache = PaintingBinding.instance.imageCache;
    cache.maximumSize = 123;
    cache.maximumSizeBytes = 456789;

    // Binary messenger mock handler.
    binding.defaultBinaryMessenger.setMockMessageHandler(
      'probe/test_channel',
      (ByteData? message) async => ByteData(1)..setUint8(0, 99),
    );
  });
}
