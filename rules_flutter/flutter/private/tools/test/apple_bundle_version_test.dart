import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../apple_bundle_version.dart';

void main() {
  group('appleVersion', () {
    test('1.2.3+4 gives 1.2.3 and 4', () {
      final AppleVersion v = appleVersion('1.2.3', '4');
      expect((v.shortVersion, v.buildVersion), ('1.2.3', '4'));
      expect(v.notes, isEmpty);
    });

    test('without a number, the number is the name', () {
      final AppleVersion v = appleVersion('1.2.3', '');
      expect((v.shortVersion, v.buildVersion), ('1.2.3', '1.2.3'));
    });

    test('1.2.3-beta+4 builds with 1.2.3 and 4, and says so', () {
      final AppleVersion v = appleVersion('1.2.3-beta', '4');
      expect((v.shortVersion, v.buildVersion), ('1.2.3', '4'));
      expect(v.notes, hasLength(1));
      expect(v.notes.single, contains('"1.2.3-beta" is "1.2.3"'));
    });

    test('the name is padded to three parts, the fallback number is not', () {
      expect(appleVersion('1.2', '7').shortVersion, '1.2.0');
      // flutter_tools' parsedBuildNumber: --build-name=5 alone gives 5.0.0
      // and 5.
      final AppleVersion v = appleVersion('5', '');
      expect((v.shortVersion, v.buildVersion), ('5.0.0', '5'));
      expect(appleVersion('1.2-rc', '').buildVersion, '1.2');
    });

    test('more than three parts is an error for both keys', () {
      final AppleVersion name = appleVersion('1.2.3.4', '5');
      expect(
        name.errors.single,
        contains('CFBundleShortVersionString "1.2.3.4"'),
      );
      final AppleVersion number = appleVersion('1.2.3', '1.2.3.4');
      expect(number.errors.single, contains('CFBundleVersion "1.2.3.4"'));
      final AppleVersion both = appleVersion('1.2.3.4', '');
      expect(both.errors, hasLength(2));
      expect(appleVersion('1.2.3', '1.2.3').errors, isEmpty);
      expect(appleVersion('1.2.3', '4').errors, isEmpty);
    });

    test('no version keeps 1.0', () {
      final AppleVersion v = appleVersion('', '');
      expect((v.shortVersion, v.buildVersion), ('1.0', '1.0'));
      expect(v.notes, isEmpty);
      expect(v.errors, isEmpty);
    });

    test('a number without digits falls back to the name', () {
      final AppleVersion v = appleVersion('2.0.0', 'abc');
      expect(v.buildVersion, '2.0.0');
      expect(v.notes.single, contains('no digits'));
    });
  });

  test('run fails on a four-part build number and writes nothing', () {
    final Directory tmp = Directory.systemTemp.createTempSync('abv_test_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File('${tmp.path}/in.json').writeAsStringSync(
      '{"build_name":"1.2.3","build_number":"1.2.3.4"}',
    );
    expect(
      run(['version', '${tmp.path}/in.json', '${tmp.path}/out.json', '//x']),
      1,
    );
    expect(File('${tmp.path}/out.json').existsSync(), isFalse);
  });

  test('substitute sets both spellings of both variables', () {
    const plist =
        r'<string>$(FLUTTER_BUILD_NAME)</string>'
        r'<string>${FLUTTER_BUILD_NUMBER}</string>'
        r'<string>v$(FLUTTER_BUILD_NAME) ($(FLUTTER_BUILD_NUMBER))</string>';
    expect(
      substitute(plist, '1.2.3', '4'),
      '<string>1.2.3</string><string>4</string><string>v1.2.3 (4)</string>',
    );
  });

  test('run writes rules_apple JSON and a plist', () {
    final Directory tmp = Directory.systemTemp.createTempSync('abv_test_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File('${tmp.path}/in.json').writeAsStringSync(
      '{"build_name":"3.4.5","build_number":"678"}',
    );
    expect(
      run(['version', '${tmp.path}/in.json', '${tmp.path}/out.json', '//x']),
      0,
    );
    expect(json.decode(File('${tmp.path}/out.json').readAsStringSync()), {
      'build_version': '678',
      'short_version_string': '3.4.5',
    });
    File(
      '${tmp.path}/Info.plist',
    ).writeAsStringSync(r'<string>$(FLUTTER_BUILD_NUMBER)</string>');
    expect(
      run([
        'plist',
        '${tmp.path}/out.json',
        '${tmp.path}/Info.plist',
        '${tmp.path}/Out.plist',
      ]),
      0,
    );
    expect(
      File('${tmp.path}/Out.plist').readAsStringSync(),
      '<string>678</string>',
    );
  });
}
