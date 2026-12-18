import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../plist_parse.dart';
import '../plist_values.dart';

const String _samplePlist = r'''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>$(DEVELOPMENT_LANGUAGE)</string>
	<key>CFBundleDisplayName</key>
	<string>$(APP_DISPLAY_NAME)</string>
	<key>CFBundleExecutable</key>
	<string>$(EXECUTABLE_NAME)</string>
	<key>CFBundleIdentifier</key>
	<string>$(PRODUCT_BUNDLE_IDENTIFIER)</string>
	<key>CFBundleName</key>
	<string>$(PRODUCT_NAME)</string>
	<key>CFBundlePackageType</key>
	<string>$(PRODUCT_BUNDLE_PACKAGE_TYPE)</string>
	<key>CFBundleShortVersionString</key>
	<string>$(FLUTTER_BUILD_NAME)</string>
	<key>CFBundleVersion</key>
	<string>$(FLUTTER_BUILD_NUMBER)</string>
	<key>GMSApiKey</key>
	<string>${MAPS_API_KEY}</string>
</dict>
</plist>
''';

void main() {
  group('substitutePlistVariables', () {
    test(r'replaces $(VAR) and ${VAR} placeholders', () {
      const input = r'<string>$(FOO)</string><string>${BAR}</string>';
      final String out = substitutePlistVariables(input, <String, String>{
        'FOO': 'hello',
        'BAR': 'world',
      });
      expect(out, '<string>hello</string><string>world</string>');
    });

    test(r'supports $(VAR:default=x) and ${VAR:default=x}', () {
      const input =
          r'<string>$(A:default=fallback)</string>'
          r'<string>${B:default=other}</string>'
          r'<string>$(EMPTY:default=)</string>';
      final String out = substitutePlistVariables(input, <String, String>{
        'B': 'override',
      });
      expect(
        out,
        '<string>fallback</string><string>override</string><string></string>',
      );
    });

    test('escapes &, <, >, ", and \' in substituted and default values', () {
      const input =
          r'<string>$(SPECIAL)</string>'
          r'<string>$(DEF:default=A & B < "C" > '
          "'D')</string>";
      final String out = substitutePlistVariables(input, <String, String>{
        'SPECIAL': 'Tom & Jerry < "friends" > \'forever\'',
      });
      expect(
        out,
        '<string>Tom &amp; Jerry &lt; &quot;friends&quot; &gt; '
        '&apos;forever&apos;</string>'
        '<string>A &amp; B &lt; &quot;C&quot; &gt; &apos;D&apos;</string>',
      );
    });

    test('preserves rules_apple and rfc1034identifier variables', () {
      const input =
          r'<string>$(BUNDLE_NAME)</string>'
          r'<string>$(PRODUCT_NAME)</string>'
          r'<string>$(TARGET_NAME)</string>'
          r'<string>$(EXECUTABLE_NAME)</string>'
          r'<string>$(PRODUCT_BUNDLE_IDENTIFIER)</string>'
          r'<string>$(PRODUCT_BUNDLE_PACKAGE_TYPE)</string>'
          r'<string>${PRODUCT_NAME:rfc1034identifier}</string>'
          r'<string>$(PRODUCT_BUNDLE_IDENTIFIER:rfc1034identifier)</string>'
          r'<string>$(AppIdentifierPrefix)com.example.group</string>'
          r'<string>$(CFBundleIdentifier)</string>';
      expect(substitutePlistVariables(input, const <String, String>{}), input);
    });

    test('applies rfc1034identifier when user overrides variable', () {
      const input = r'<string>$(CUSTOM_ID:rfc1034identifier)</string>';
      final String out = substitutePlistVariables(input, <String, String>{
        'CUSTOM_ID': 'My App_1!',
      });
      expect(out, '<string>My-App-1-</string>');
    });

    test('refuses values containing nested variable references', () {
      expect(
        () => substitutePlistVariables(
          r'<string>$(A)</string>',
          <String, String>{'A': r'$(B)'},
        ),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            allOf(contains('"A"'), contains('variable reference')),
          ),
        ),
      );
      expect(
        () => substitutePlistVariables(
          r'<string>$(A)</string>',
          <String, String>{'A': r'prefix-${B}'},
        ),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => substitutePlistVariables(
          r'<string>$(VAR:default=$(OTHER))</string>',
          const <String, String>{},
        ),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            allOf(contains('"VAR"'), contains('variable reference')),
          ),
        ),
      );
      expect(
        () => substitutePlistVariables(
          r'<string>${VAR:default=${OTHER}}</string>',
          const <String, String>{},
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('fails loudly on unknown variable with file path and hint', () {
      expect(
        () => substitutePlistVariables(
          r'<string>$(MISSING_KEY)</string>',
          const <String, String>{},
          source: 'ios/Runner/Info.plist',
        ),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            allOf(
              contains(r'$(MISSING_KEY)'),
              contains('ios/Runner/Info.plist'),
              contains('info_plist_values'),
            ),
          ),
        ),
      );
    });

    test('skips variable placeholders inside XML comments', () {
      const input =
          r'<!-- <string>$(DEVELOPMENT_TEAM)</string> '
          r'<string>${UNSET_COMMENTED}</string> -->'
          '\n'
          r'<string>$(APP_NAME)</string>'
          '\n'
          r'<!-- trailing $(IGNORED) -->';
      final String out = substitutePlistVariables(input, <String, String>{
        'APP_NAME': 'MyApp',
      });
      expect(
        out,
        r'<!-- <string>$(DEVELOPMENT_TEAM)</string> '
        r'<string>${UNSET_COMMENTED}</string> -->'
        '\n<string>MyApp</string>\n'
        r'<!-- trailing $(IGNORED) -->',
      );
    });

    test('rejects = in variable key names', () {
      expect(
        () => substitutePlistVariables(
          '<string>ok</string>',
          const <String, String>{'BAD=KEY': 'value'},
        ),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            contains('Invalid plist variable name "BAD=KEY"'),
          ),
        ),
      );
    });
  });

  group('plist_values CLI', () {
    test('substitutes inline vars, defaults, and value files', () {
      final Directory tmp = Directory.systemTemp.createTempSync('pv_test_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final inFile = File('${tmp.path}/Info.plist')
        ..writeAsStringSync(_samplePlist);
      final outFile = File('${tmp.path}/Out.plist');
      final secretFile = File('${tmp.path}/maps_key.txt')
        ..writeAsStringSync('AIzaSy-file-key-&\n');

      final err = StringBuffer();
      final int code = run(
        <String>[
          '--input',
          inFile.path,
          '--output',
          outFile.path,
          '--source-name',
          'ios/Runner/Info.plist',
          '--preserve',
          'FLUTTER_BUILD_NAME',
          '--preserve',
          'FLUTTER_BUILD_NUMBER',
          '--default-var',
          'DEVELOPMENT_LANGUAGE=fr',
          '--var',
          'APP_DISPLAY_NAME=Café & Co',
          '--var-file',
          'MAPS_API_KEY=${secretFile.path}',
        ],
        err: err,
      );

      expect(code, 0, reason: err.toString());
      final String result = outFile.readAsStringSync();
      expect(result, contains('<string>fr</string>'));
      expect(result, contains('<string>Café &amp; Co</string>'));
      expect(result, contains('<string>AIzaSy-file-key-&amp;</string>'));
      expect(result, contains(r'<string>$(EXECUTABLE_NAME)</string>'));
      expect(result, contains(r'<string>$(FLUTTER_BUILD_NAME)</string>'));
    });

    test('fails on nested variable in value file without leaking secret', () {
      final Directory tmp = Directory.systemTemp.createTempSync('pv_test_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final inFile = File('${tmp.path}/Info.plist')
        ..writeAsStringSync(r'<string>$(SECRET_VAR)</string>');
      final outFile = File('${tmp.path}/Out.plist');
      final secretFile = File('${tmp.path}/secret.txt')
        ..writeAsStringSync(r'super-secret-$(OTHER)');

      final err = StringBuffer();
      final int code = run(
        <String>[
          '--input',
          inFile.path,
          '--output',
          outFile.path,
          '--var-file',
          'SECRET_VAR=${secretFile.path}',
        ],
        err: err,
      );

      expect(code, 1);
      expect(err.toString(), contains('SECRET_VAR'));
      expect(err.toString(), isNot(contains('super-secret')));
    });

    test(
      'handles binary plist cleanly (converts on macOS or fails clearly)',
      () {
        final Directory tmp = Directory.systemTemp.createTempSync('pv_test_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final binFile = File('${tmp.path}/Info.plist')
          ..writeAsBytesSync(
            utf8.encode('bplist00') + <int>[0, 1, 2, 3],
          );
        final outFile = File('${tmp.path}/Out.plist');
        final err = StringBuffer();
        final int code = run(
          <String>['--input', binFile.path, '--output', outFile.path],
          err: err,
        );

        expect(code, 1);
        expect(err.toString(), contains('binary plist'));
      },
    );
  });
}
