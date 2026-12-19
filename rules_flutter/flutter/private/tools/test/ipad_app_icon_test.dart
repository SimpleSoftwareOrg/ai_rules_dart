import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../ipad_app_icon.dart';

/// The iPad entries of `flutter create`'s `AppIcon.appiconset/Contents.json`.
const _template = '''
{
  "images" : [
    {"size" : "76x76", "idiom" : "ipad", "filename" : "Icon-App-76x76@1x.png", "scale" : "1x"},
    {"size" : "76x76", "idiom" : "ipad", "filename" : "Icon-App-76x76@2x.png", "scale" : "2x"},
    {"size" : "1024x1024", "idiom" : "ios-marketing", "filename" : "Icon-App-1024x1024@1x.png", "scale" : "1x"}
  ],
  "info" : {"version" : 1, "author" : "xcode"}
}
''';

void main() {
  test('removes only the iPad 76x76@1x entry', () {
    final Stripped stripped = stripContents(_template);
    final images = (json.decode(stripped.json) as Map)['images'] as List;
    expect(images.map((i) => (i as Map)['filename']), [
      'Icon-App-76x76@2x.png',
      'Icon-App-1024x1024@1x.png',
    ]);
    expect(stripped.removedFiles, {'Icon-App-76x76@1x.png'});
    expect((json.decode(stripped.json) as Map)['info'], {
      'version': 1,
      'author': 'xcode',
    });
  });

  test('a file another entry still names is not removed', () {
    final Stripped stripped = stripContents('''
{"images": [
  {"size": "76x76", "idiom": "ipad", "filename": "a.png", "scale": "1x"},
  {"size": "1024x1024", "idiom": "ios-marketing", "filename": "a.png", "scale": "1x"}
]}''');
    expect(stripped.removedFiles, isEmpty);
  });

  group('run', () {
    late Directory tmp;
    late String set;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('ipad_app_icon_test_');
      set = '${tmp.path}/in/Assets.xcassets/AppIcon.appiconset';
      Directory(set).createSync(recursive: true);
      File('$set/Contents.json').writeAsStringSync(_template);
      for (final name in [
        'Icon-App-76x76@1x.png',
        'Icon-App-76x76@2x.png',
        'Icon-App-1024x1024@1x.png',
      ]) {
        File('$set/$name').writeAsStringSync(name);
      }
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    String out(String name) => '${tmp.path}/out/AppIcon.appiconset/$name';

    test('copies the set without the 76x76@1x icon', () {
      final int code = run([
        '$set/Contents.json=${out('Contents.json')}',
        '$set/Icon-App-76x76@1x.png=-',
        '$set/Icon-App-76x76@2x.png=${out('Icon-App-76x76@2x.png')}',
        '$set/Icon-App-1024x1024@1x.png=${out('Icon-App-1024x1024@1x.png')}',
      ]);
      expect(code, 0);
      expect(
        File(out('Icon-App-76x76@2x.png')).readAsStringSync(),
        'Icon-App-76x76@2x.png',
      );
      expect(File(out('Icon-App-76x76@1x.png')).existsSync(), isFalse);
      expect(
        File(out('Contents.json')).readAsStringSync(),
        isNot(contains('76x76@1x')),
      );
    });

    test('fails when the left-out file is not the removed entry', () {
      File('$set/Contents.json').writeAsStringSync('{"images": []}');
      final int code = run([
        '$set/Contents.json=${out('Contents.json')}',
        '$set/Icon-App-76x76@1x.png=-',
      ]);
      expect(code, 1);
    });

    test('fails when the removed entry names a file under another name', () {
      File('$set/Contents.json').writeAsStringSync(
        '{"images": [{"size": "76x76", "idiom": "ipad", "filename": "small.png", "scale": "1x"}]}',
      );
      File('$set/small.png').writeAsStringSync('x');
      final int code = run([
        '$set/Contents.json=${out('Contents.json')}',
        '$set/small.png=${out('small.png')}',
      ]);
      expect(code, 1);
    });
  });
}
