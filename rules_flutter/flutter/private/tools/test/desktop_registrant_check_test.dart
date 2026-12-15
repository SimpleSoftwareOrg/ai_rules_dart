import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../desktop_registrant_check.dart';

const _linuxHeader = '''
#ifndef GENERATED_PLUGIN_REGISTRANT_
#define GENERATED_PLUGIN_REGISTRANT_
#include <flutter_linux/flutter_linux.h>
void fl_register_plugins(FlPluginRegistry* registry);
#endif
''';

const _windowsHeader = '''
#ifndef GENERATED_PLUGIN_REGISTRANT_
#define GENERATED_PLUGIN_REGISTRANT_
#include <flutter/plugin_registry.h>
void RegisterPlugins(flutter::PluginRegistry* registry);
#endif
''';

void main() {
  group('Linux committed registrant check', () {
    test('passes when committed registrations match graph', () {
      const cc = '''
#include "generated_plugin_registrant.h"
#include <url_launcher_linux/url_launcher_plugin.h>

void fl_register_plugins(FlPluginRegistry* registry) {
  g_autoptr(FlPluginRegistrar) url_launcher_linux_registrar =
      fl_plugin_registry_get_registrar_for_plugin(registry, "UrlLauncherPlugin");
  url_launcher_plugin_register_with_registrar(url_launcher_linux_registrar);
}
''';
      final String? err = validateCommittedRegistrant(
        platform: 'linux',
        expected: const [
          ExpectedPlugin(
            package: 'url_launcher_linux',
            pluginClass: 'UrlLauncherPlugin',
            symbol: 'url_launcher_plugin_register_with_registrar',
          ),
        ],
        ccSource: cc,
        hSource: _linuxHeader,
        ccPath: 'linux/flutter/generated_plugin_registrant.cc',
        hPath: 'linux/flutter/generated_plugin_registrant.h',
      );
      expect(err, isNull);
    });

    test('passes with empty plugin graph and empty registrant', () {
      const cc = '''
#include "generated_plugin_registrant.h"
void fl_register_plugins(FlPluginRegistry* registry) {}
''';
      final String? err = validateCommittedRegistrant(
        platform: 'linux',
        expected: const [],
        ccSource: cc,
        hSource: _linuxHeader,
        ccPath: 'linux/flutter/generated_plugin_registrant.cc',
        hPath: 'linux/flutter/generated_plugin_registrant.h',
      );
      expect(err, isNull);
    });

    test('fails naming missing plugin when committed file is stale', () {
      const cc = '''
#include "generated_plugin_registrant.h"
void fl_register_plugins(FlPluginRegistry* registry) {}
''';
      final String? err = validateCommittedRegistrant(
        platform: 'linux',
        expected: const [
          ExpectedPlugin(
            package: 'url_launcher_linux',
            pluginClass: 'UrlLauncherPlugin',
            symbol: 'url_launcher_plugin_register_with_registrar',
          ),
        ],
        ccSource: cc,
        hSource: _linuxHeader,
        ccPath: 'linux/flutter/generated_plugin_registrant.cc',
        hPath: 'linux/flutter/generated_plugin_registrant.h',
      );
      expect(err, isNotNull);
      expect(err, contains('url_launcher_linux'));
      expect(err, contains('url_launcher_plugin_register_with_registrar'));
    });

    test('ignores commented-out registrations and forward declarations', () {
      const cc = '''
#include "generated_plugin_registrant.h"
extern void url_launcher_plugin_register_with_registrar(FlPluginRegistrar* r);
void fl_register_plugins(FlPluginRegistry* registry) {
  // url_launcher_plugin_register_with_registrar(r);
  /* url_launcher_plugin_register_with_registrar(r); */
}
''';
      final String? err = validateCommittedRegistrant(
        platform: 'linux',
        expected: const [
          ExpectedPlugin(
            package: 'url_launcher_linux',
            pluginClass: 'UrlLauncherPlugin',
            symbol: 'url_launcher_plugin_register_with_registrar',
          ),
        ],
        ccSource: cc,
        hSource: _linuxHeader,
        ccPath: 'linux/flutter/generated_plugin_registrant.cc',
        hPath: 'linux/flutter/generated_plugin_registrant.h',
      );
      expect(err, isNotNull);
      expect(err, contains('url_launcher_linux'));
    });

    test('fails naming unexpected plugin left after removal', () {
      const cc = '''
#include "generated_plugin_registrant.h"
void fl_register_plugins(FlPluginRegistry* registry) {
  stale_plugin_register_with_registrar(r);
}
''';
      final String? err = validateCommittedRegistrant(
        platform: 'linux',
        expected: const [],
        ccSource: cc,
        hSource: _linuxHeader,
        ccPath: 'linux/flutter/generated_plugin_registrant.cc',
        hPath: 'linux/flutter/generated_plugin_registrant.h',
      );
      expect(err, isNotNull);
      expect(err, contains('stale_plugin_register_with_registrar'));
    });
  });

  group('Windows committed registrant check', () {
    test('passes when RegisterWithRegistrar calls match graph', () {
      const cc = '''
#include "generated_plugin_registrant.h"
#include <url_launcher_windows/url_launcher_windows.h>

void RegisterPlugins(flutter::PluginRegistry* registry) {
  UrlLauncherWindowsRegisterWithRegistrar(
      registry->GetRegistrarForPlugin("UrlLauncherWindows"));
}
''';
      final String? err = validateCommittedRegistrant(
        platform: 'windows',
        expected: const [
          ExpectedPlugin(
            package: 'url_launcher_windows',
            pluginClass: 'UrlLauncherWindows',
            symbol: 'UrlLauncherWindowsRegisterWithRegistrar',
          ),
        ],
        ccSource: cc,
        hSource: _windowsHeader,
        ccPath: 'windows/flutter/generated_plugin_registrant.cc',
        hPath: 'windows/flutter/generated_plugin_registrant.h',
      );
      expect(err, isNull);
    });

    test('fails naming missing Windows plugin', () {
      const cc = '''
#include "generated_plugin_registrant.h"
void RegisterPlugins(flutter::PluginRegistry* registry) {}
''';
      final String? err = validateCommittedRegistrant(
        platform: 'windows',
        expected: const [
          ExpectedPlugin(
            package: 'url_launcher_windows',
            pluginClass: 'UrlLauncherWindows',
            symbol: 'UrlLauncherWindowsRegisterWithRegistrar',
          ),
        ],
        ccSource: cc,
        hSource: _windowsHeader,
        ccPath: 'windows/flutter/generated_plugin_registrant.cc',
        hPath: 'windows/flutter/generated_plugin_registrant.h',
      );
      expect(err, isNotNull);
      expect(err, contains('url_launcher_windows'));
      expect(err, contains('UrlLauncherWindowsRegisterWithRegistrar'));
    });

    test('ignores forward declaration without call', () {
      const cc = '''
#include "generated_plugin_registrant.h"
void UrlLauncherWindowsRegisterWithRegistrar(
    flutter::PluginRegistrarWindows* registrar);
void RegisterPlugins(flutter::PluginRegistry* registry) {}
''';
      final String? err = validateCommittedRegistrant(
        platform: 'windows',
        expected: const [
          ExpectedPlugin(
            package: 'url_launcher_windows',
            pluginClass: 'UrlLauncherWindows',
            symbol: 'UrlLauncherWindowsRegisterWithRegistrar',
          ),
        ],
        ccSource: cc,
        hSource: _windowsHeader,
        ccPath: 'windows/flutter/generated_plugin_registrant.cc',
        hPath: 'windows/flutter/generated_plugin_registrant.h',
      );
      expect(err, isNotNull);
      expect(err, contains('url_launcher_windows'));
    });
  });

  group('CLI run', () {
    test('writes stamp on match and returns non-zero on mismatch', () {
      final Directory tmp = Directory.systemTemp.createTempSync(
        'desktop_reg_check_',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));

      final expectedFile = File('${tmp.path}/expected.json')
        ..writeAsStringSync(
          json.encode({
            'platform': 'linux',
            'plugins': [
              {
                'package': 'my_plugin',
                'plugin_class': 'MyPlugin',
                'symbol': 'my_plugin_register_with_registrar',
              },
            ],
          }),
        );
      final hFile = File('${tmp.path}/reg.h')..writeAsStringSync(_linuxHeader);
      final okCcFile = File('${tmp.path}/ok.cc')
        ..writeAsStringSync(
          'void fl_register_plugins(FlPluginRegistry* r) {\n'
          '  my_plugin_register_with_registrar(x);\n'
          '}\n',
        );
      final badCcFile = File('${tmp.path}/bad.cc')
        ..writeAsStringSync(
          'void fl_register_plugins(FlPluginRegistry* r) {}\n',
        );
      final stampFile = File('${tmp.path}/out.checked');

      final int okCode = run([
        '--platform',
        'linux',
        '--expected',
        expectedFile.path,
        '--cc',
        okCcFile.path,
        '--h',
        hFile.path,
        '--output',
        stampFile.path,
      ]);
      expect(okCode, 0);
      expect(stampFile.existsSync(), isTrue);

      final errBuf = StringBuffer();
      final int badCode = run([
        '--platform',
        'linux',
        '--expected',
        expectedFile.path,
        '--cc',
        badCcFile.path,
        '--h',
        hFile.path,
        '--output',
        '${tmp.path}/bad.checked',
      ], errSink: errBuf);
      expect(badCode, 1);
      expect(errBuf.toString(), contains('my_plugin'));
      expect(
        errBuf.toString(),
        contains('my_plugin_register_with_registrar'),
      );
    });
  });
}
