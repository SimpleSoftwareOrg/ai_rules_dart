/// Drift, ordering, and check-tool tests for Linux and Windows registrants.
///
/// Verifies that:
/// 1. `flutter_linux_registrant_gen` and `flutter_windows_registrant_gen`
///    register the exact same non-FFI plugins in the exact same package-sorted
///    order as stock `flutter_tools` (`flutter_plugins.dart`).
/// 2. `desktop_registrant_check` passes when committed files match the graph
///    (ignoring FFI-only plugins) and fails loudly naming any missing plugin
///    when mismatched.
library;

import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

const List<Map<String, String>> _sortedPlugins = [
  {'name': 'alpha_plugin', 'class': 'AlphaPlugin', 'filename': 'alpha_plugin'},
  {
    'name': 'middle_plugin',
    'class': 'MiddlePlugin',
    'filename': 'middle_plugin',
  },
  {'name': 'zeta_plugin', 'class': 'ZetaPlugin', 'filename': 'zeta_plugin'},
];

String _extractTemplate(String source, String name) {
  final marker = "const $name = '''";
  final int open = source.indexOf(marker);
  if (open < 0) throw StateError('$name not found in flutter_plugins.dart');
  final int bodyStart = open + marker.length;
  final int close = source.indexOf("'''", bodyStart);
  if (close < 0) throw StateError('$name never closes in flutter_plugins.dart');
  final String body = source.substring(bodyStart, close);
  if (!body.startsWith('\n')) {
    throw StateError('$name does not start with a newline');
  }
  return body.substring(1);
}

List<String> _extractLinuxCalls(String ccSource) {
  return RegExp(r'\b([a-z0-9_]+_register_with_registrar)\s*\(')
      .allMatches(ccSource)
      .where((m) {
        final String before = ccSource.substring(0, m.start).trimRight();
        return !RegExp(r'(?:^|\W)void$').hasMatch(before);
      })
      .map((m) => m.group(1)!)
      .toList();
}

List<String> _extractWindowsCalls(String ccSource) {
  return RegExp(r'\b([A-Za-z0-9_]+RegisterWithRegistrar)\s*\(')
      .allMatches(ccSource)
      .where((m) {
        final String before = ccSource.substring(0, m.start).trimRight();
        return !RegExp(r'(?:^|\W)void$').hasMatch(before);
      })
      .map((m) => m.group(1)!)
      .toList();
}

String _renderStockSection(String template, List<Map<String, String>> items) {
  const openTag = '{{#methodChannelPlugins}}\n';
  const closeTag = '{{/methodChannelPlugins}}\n';
  final out = StringBuffer();
  var i = 0;
  while (true) {
    final int open = template.indexOf(openTag, i);
    if (open < 0) {
      out.write(template.substring(i));
      break;
    }
    out.write(template.substring(i, open));
    final int innerStart = open + openTag.length;
    final int close = template.indexOf(closeTag, innerStart);
    if (close < 0) throw StateError('unclosed {{#methodChannelPlugins}}');
    final String body = template.substring(innerStart, close);
    for (final item in items) {
      var rendered = body;
      item.forEach((k, v) => rendered = rendered.replaceAll('{{$k}}', v));
      out.write(rendered);
    }
    i = close + closeTag.length;
  }
  return out.toString();
}

void main() {
  final runfiles = Runfiles.create();
  String envReq(String key) {
    final String? val = Platform.environment[key];
    if (val == null || val.isEmpty) {
      throw StateError('Missing env var $key');
    }
    return val;
  }

  final String toolSourceKey = envReq('FLUTTER_PLUGINS_DART');
  final List<String> linuxKeys = envReq('LINUX_FILES').split(RegExp(r'\s+'))
    ..sort();
  final List<String> windowsKeys = envReq('WINDOWS_FILES').split(RegExp(r'\s+'))
    ..sort();
  final String checkToolPath = runfiles.rlocation(envReq('CHECK_TOOL'));
  final String committedLinuxCc = runfiles.rlocation(
    envReq('COMMITTED_LINUX_CC'),
  );
  final String committedLinuxH = runfiles.rlocation(
    envReq('COMMITTED_LINUX_H'),
  );
  final String committedWinCc = runfiles.rlocation(envReq('COMMITTED_WIN_CC'));
  final String committedWinH = runfiles.rlocation(envReq('COMMITTED_WIN_H'));

  final String toolSource = File(
    runfiles.rlocation(toolSourceKey),
  ).readAsStringSync();

  group('Desktop registrant ordering matches stock flutter_tools', () {
    test('Linux registers same plugins in same alphabetical order', () {
      final String stockTemplate = _extractTemplate(
        toolSource,
        '_linuxPluginRegistryImplementationTemplate',
      );
      final String stockRendered = _renderStockSection(
        stockTemplate,
        _sortedPlugins,
      );
      final String ruleCcKey = linuxKeys.firstWhere((k) => k.endsWith('.cc'));
      final String ruleCc = File(
        runfiles.rlocation(ruleCcKey),
      ).readAsStringSync();

      expect(
        _extractLinuxCalls(ruleCc),
        equals(_extractLinuxCalls(stockRendered)),
      );
      expect(ruleCc, isNot(contains('ffi_only_plugin')));
    });

    test('Windows registers same plugins in same alphabetical order', () {
      final String stockTemplate = _extractTemplate(
        toolSource,
        '_cppPluginRegistryImplementationTemplate',
      );
      final String stockRendered = _renderStockSection(
        stockTemplate,
        _sortedPlugins,
      );
      final String ruleCcKey = windowsKeys.firstWhere((k) => k.endsWith('.cc'));
      final String ruleCc = File(
        runfiles.rlocation(ruleCcKey),
      ).readAsStringSync();

      expect(
        _extractWindowsCalls(ruleCc),
        equals(_extractWindowsCalls(stockRendered)),
      );
      expect(ruleCc, isNot(contains('ffi_only_plugin')));
    });
  });

  group('desktop_registrant_check binary on fixture files', () {
    test('passes on matching Linux committed pair and ignores FFI', () {
      final Directory tmp = Directory.systemTemp.createTempSync(
        'reg_drift_linux_',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));

      final matchingExpected = File('${tmp.path}/matching.json')
        ..writeAsStringSync(
          json.encode({
            'platform': 'linux',
            'plugins': [
              {
                'package': 'alpha_plugin',
                'plugin_class': 'AlphaPlugin',
                'symbol': 'alpha_plugin_register_with_registrar',
              },
            ],
          }),
        );
      final stamp = '${tmp.path}/ok.checked';
      final ProcessResult ok = Process.runSync(checkToolPath, [
        '--platform',
        'linux',
        '--expected',
        matchingExpected.path,
        '--cc',
        committedLinuxCc,
        '--h',
        committedLinuxH,
        '--output',
        stamp,
      ]);
      expect(ok.exitCode, equals(0), reason: '${ok.stderr}');

      final mismatchedExpected = File('${tmp.path}/mismatched.json')
        ..writeAsStringSync(
          json.encode({
            'platform': 'linux',
            'plugins': [
              {
                'package': 'alpha_plugin',
                'plugin_class': 'AlphaPlugin',
                'symbol': 'alpha_plugin_register_with_registrar',
              },
              {
                'package': 'beta_plugin',
                'plugin_class': 'BetaPlugin',
                'symbol': 'beta_plugin_register_with_registrar',
              },
            ],
          }),
        );
      final ProcessResult fail = Process.runSync(checkToolPath, [
        '--platform',
        'linux',
        '--expected',
        mismatchedExpected.path,
        '--cc',
        committedLinuxCc,
        '--h',
        committedLinuxH,
        '--output',
        '${tmp.path}/bad.checked',
      ]);
      expect(fail.exitCode, isNonZero);
      expect(fail.stderr as String, contains('beta_plugin'));
      expect(
        fail.stderr as String,
        contains('beta_plugin_register_with_registrar'),
      );
    });

    test('passes on matching Windows committed pair and fails on mismatch', () {
      final Directory tmp = Directory.systemTemp.createTempSync(
        'reg_drift_win_',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));

      final matchingExpected = File('${tmp.path}/matching.json')
        ..writeAsStringSync(
          json.encode({
            'platform': 'windows',
            'plugins': [
              {
                'package': 'alpha_plugin',
                'plugin_class': 'AlphaPlugin',
                'symbol': 'AlphaPluginRegisterWithRegistrar',
              },
            ],
          }),
        );
      final ProcessResult ok = Process.runSync(checkToolPath, [
        '--platform',
        'windows',
        '--expected',
        matchingExpected.path,
        '--cc',
        committedWinCc,
        '--h',
        committedWinH,
        '--output',
        '${tmp.path}/ok.checked',
      ]);
      expect(ok.exitCode, equals(0), reason: '${ok.stderr}');

      final mismatchedExpected = File('${tmp.path}/mismatched.json')
        ..writeAsStringSync(
          json.encode({
            'platform': 'windows',
            'plugins': [
              {
                'package': 'alpha_plugin',
                'plugin_class': 'AlphaPlugin',
                'symbol': 'AlphaPluginRegisterWithRegistrar',
              },
              {
                'package': 'beta_plugin',
                'plugin_class': 'BetaPlugin',
                'symbol': 'BetaPluginRegisterWithRegistrar',
              },
            ],
          }),
        );
      final ProcessResult fail = Process.runSync(checkToolPath, [
        '--platform',
        'windows',
        '--expected',
        mismatchedExpected.path,
        '--cc',
        committedWinCc,
        '--h',
        committedWinH,
        '--output',
        '${tmp.path}/bad.checked',
      ]);
      expect(fail.exitCode, isNonZero);
      expect(fail.stderr as String, contains('beta_plugin'));
      expect(
        fail.stderr as String,
        contains('BetaPluginRegisterWithRegistrar'),
      );
    });
  });
}
