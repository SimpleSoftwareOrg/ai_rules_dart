// The registrant check: which plugins a committed desktop registrant lacks.
import 'dart:io';

import 'package:test/test.dart';

import '../registrant_check.dart';

/// What `flutter pub get` writes for url_launcher on Linux.
const String _linuxRegistrant = '''
//
//  Generated file. Do not edit.
//

// clang-format off

#include "generated_plugin_registrant.h"

#include <url_launcher_linux/url_launcher_plugin.h>

void fl_register_plugins(FlPluginRegistry* registry) {
  g_autoptr(FlPluginRegistrar) url_launcher_linux_registrar =
      fl_plugin_registry_get_registrar_for_plugin(registry, "UrlLauncherPlugin");
  url_launcher_plugin_register_with_registrar(url_launcher_linux_registrar);
}
''';

/// What `flutter pub get` writes for url_launcher on Windows.
const String _windowsRegistrant = '''
#include "generated_plugin_registrant.h"

#include <url_launcher_windows/url_launcher_windows.h>

void RegisterPlugins(flutter::PluginRegistry* registry) {
  UrlLauncherWindowsRegisterWithRegistrar(
      registry->GetRegistrarForPlugin("UrlLauncherWindows"));
}
''';

const ExpectedPlugin _urlLauncherLinux = (
  name: 'url_launcher_linux',
  function: 'url_launcher_plugin_register_with_registrar',
);

const ExpectedPlugin _urlLauncherWindows = (
  name: 'url_launcher_windows',
  function: 'UrlLauncherWindowsRegisterWithRegistrar',
);

const ExpectedPlugin _fileSelectorLinux = (
  name: 'file_selector_linux',
  function: 'file_selector_plugin_register_with_registrar',
);

void main() {
  group('missingPlugins', () {
    test('an up-to-date Linux registrant lacks nothing', () {
      expect(missingPlugins([_linuxRegistrant], [_urlLauncherLinux]), isEmpty);
    });

    test('an up-to-date Windows registrant lacks nothing', () {
      expect(
        missingPlugins([_windowsRegistrant], [_urlLauncherWindows]),
        isEmpty,
      );
    });

    test('an app without native plugins passes any registrant', () {
      expect(missingPlugins(['void fl_register_plugins(x) {}'], []), isEmpty);
    });

    test('names a plugin added after the file was written', () {
      expect(
        missingPlugins(
          [_linuxRegistrant],
          [
            _urlLauncherLinux,
            _fileSelectorLinux,
          ],
        ),
        [_fileSelectorLinux],
      );
    });

    test('a call in a comment does not count', () {
      const source = '''
// file_selector_plugin_register_with_registrar(r);
/* file_selector_plugin_register_with_registrar(r);
   still a comment */
void fl_register_plugins(FlPluginRegistry* registry) {}
''';
      expect(missingPlugins([source], [_fileSelectorLinux]), [
        _fileSelectorLinux,
      ]);
    });

    test('a name inside a longer identifier does not count', () {
      const source = 'my_file_selector_plugin_register_with_registrar(r);';
      expect(missingPlugins([source], [_fileSelectorLinux]), [
        _fileSelectorLinux,
      ]);
    });
  });

  group('missingPlugins over several files', () {
    const part = '''
void register_more(FlPluginRegistry* registry) {
  file_selector_plugin_register_with_registrar(nullptr);
}
''';

    test('a function called in another file of the registrant counts', () {
      expect(
        missingPlugins(
          [_linuxRegistrant, part],
          [_urlLauncherLinux, _fileSelectorLinux],
        ),
        isEmpty,
      );
    });

    test('a function no file calls is missing', () {
      expect(
        missingPlugins([part], [_urlLauncherLinux, _fileSelectorLinux]),
        [_urlLauncherLinux],
      );
    });
  });

  group('stripComments', () {
    test('keeps a // inside a string', () {
      expect(
        stripComments('f("http://x"); // gone\ng();'),
        'f("http://x");  \ng();',
      );
    });

    test('keeps an escaped quote inside a string', () {
      expect(stripComments(r'f("a\"//b"); g();'), r'f("a\"//b"); g();');
    });

    test('an unterminated block comment ends the text', () {
      expect(stripComments('a(); /* b();'), 'a();  ');
    });
  });

  group('missingMessage', () {
    test('names the plugin, the file and flutter pub get', () {
      final String message = missingMessage(
        ['app/linux/flutter/generated_plugin_registrant.cc'],
        'app',
        [_fileSelectorLinux],
      );
      expect(message, contains('file_selector_linux'));
      expect(
        message,
        contains('app/linux/flutter/generated_plugin_registrant.cc'),
      );
      expect(message, contains('`flutter pub get` in app'));
      expect(message, contains('--features=-flutter_registrant_check'));
    });
  });

  group('parsePlugin', () {
    test('splits name and function', () {
      expect(parsePlugin('a=b_c'), (name: 'a', function: 'b_c'));
    });

    test('refuses a value without both halves', () {
      expect(() => parsePlugin('a='), throwsFormatException);
      expect(() => parsePlugin('=b'), throwsFormatException);
    });
  });

  group('run', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('reg_check_'));
    tearDown(() => dir.deleteSync(recursive: true));

    List<String> args(String source, String plugin) {
      final file = File('${dir.path}/r.cc')..writeAsStringSync(source);
      return [
        '--registrant',
        file.path,
        '--shown',
        'linux/flutter/generated_plugin_registrant.cc',
        '--app-folder',
        '.',
        '--stamp',
        '${dir.path}/ok',
        '--plugin',
        plugin,
      ];
    }

    test('writes the stamp when every plugin is registered', () {
      final err = StringBuffer();
      final int code = run(
        args(
          _linuxRegistrant,
          'url_launcher_linux=url_launcher_plugin_register_with_registrar',
        ),
        err,
      );
      expect(code, 0, reason: '$err');
      expect(File('${dir.path}/ok').existsSync(), isTrue);
    });

    test('fails without a stamp when a plugin is missing', () {
      final err = StringBuffer();
      final int code = run(
        args(
          _linuxRegistrant,
          'file_selector_linux=file_selector_plugin_register_with_registrar',
        ),
        err,
      );
      expect(code, 1);
      expect(File('${dir.path}/ok').existsSync(), isFalse);
      expect(
        '$err',
        allOf(
          contains('file_selector_linux'),
          contains('linux/flutter/generated_plugin_registrant.cc'),
          contains('flutter pub get'),
        ),
      );
    });

    test('checks every --registrant file together', () {
      final a = File('${dir.path}/a.cc')..writeAsStringSync(_linuxRegistrant);
      final b = File('${dir.path}/b.cc')
        ..writeAsStringSync('file_selector_plugin_register_with_registrar(r);');
      List<String> twoFiles(String second) => [
        '--registrant',
        a.path,
        '--shown',
        'linux/flutter/generated_plugin_registrant.cc',
        '--registrant',
        second,
        '--shown',
        'linux/flutter/more.cc',
        '--stamp',
        '${dir.path}/ok',
        '--plugin',
        'url_launcher_linux=url_launcher_plugin_register_with_registrar',
        '--plugin',
        'file_selector_linux=file_selector_plugin_register_with_registrar',
      ];
      final err = StringBuffer();
      expect(run(twoFiles(b.path), err), 0, reason: '$err');
      final c = File('${dir.path}/c.cc')..writeAsStringSync('// nothing');
      final err2 = StringBuffer();
      expect(run(twoFiles(c.path), err2), 1);
      expect(
        '$err2',
        allOf(
          contains(
            'linux/flutter/generated_plugin_registrant.cc, '
            'linux/flutter/more.cc do not register the plugin '
            'file_selector_linux',
          ),
          isNot(contains('url_launcher_linux (')),
        ),
      );
    });

    test('refuses a --shown count that differs from --registrant', () {
      final err = StringBuffer();
      expect(
        run([
          '--registrant',
          'a.cc',
          '--registrant',
          'b.cc',
          '--shown',
          'a.cc',
          '--stamp',
          'ok',
        ], err),
        2,
      );
    });

    test('refuses an unknown argument', () {
      final err = StringBuffer();
      expect(run(['--nope', 'x'], err), 2);
    });
  });
}
