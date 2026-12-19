import 'package:code_assets/code_assets.dart';
import 'package:test/test.dart';

import 'hook_bundle.dart';

void main() {
  test('a new name passes', () {
    final names = BundledNames();
    expect(
      names.add('liba.dylib', '/out/a.hook/liba.dylib', 'package:a/a.dart'),
      isNull,
    );
    expect(
      names.add('libb.dylib', '/out/b.hook/libb.dylib', 'package:b/b.dart'),
      isNull,
    );
  });

  test('one library under two asset ids passes', () {
    final names = BundledNames();
    expect(
      names.add('liba.dylib', '/out/a.hook/liba.dylib', 'package:a/a.dart'),
      isNull,
    );
    expect(
      names.add('liba.dylib', '/out/a.hook/liba.dylib', 'package:a/b.dart'),
      isNull,
    );
  });

  test('two libraries under one name fail, naming both packages', () {
    final names = BundledNames();
    expect(
      names.add('libsame.so', '/out/a.hook/libsame.so', 'package:pkg_a/a.dart'),
      isNull,
    );
    final String? error = names.add(
      'libsame.so',
      '/out/b.hook/libsame.so',
      'package:pkg_b/b.dart',
    );
    expect(error, isNotNull);
    expect(error, contains('bundled as libsame.so'));
    expect(error, contains('package:pkg_a'));
    expect(error, contains('package:pkg_b'));
    expect(error, contains('/out/a.hook/libsame.so'));
    expect(error, contains('/out/b.hook/libsame.so'));
  });

  test('two libraries under lib/ with one file name fail, naming both', () {
    final names = BundledNames();
    final String first = bundledName(
      'foo.dll',
      style: 'relative',
      libDir: 'lib',
    );
    final String second = bundledName(
      'foo.dll',
      style: 'relative',
      libDir: 'lib',
    );
    expect(first, 'lib/foo.dll');
    expect(names.add(first, '/out/a.hook/foo.dll', 'package:a/a.dart'), isNull);
    final String? error = names.add(
      second,
      '/out/b.hook/foo.dll',
      'package:b/b.dart',
    );
    expect(error, contains('bundled as lib/foo.dll'));
    expect(error, contains('package:a'));
    expect(error, contains('package:b'));
  });

  test('the package of an asset id', () {
    expect(
      packageOfAssetId('package:native_add/native_add.dart'),
      'native_add',
    );
    expect(packageOfAssetId('weird'), 'weird');
  });

  test('an Apple framework name is the bundled name', () {
    expect(
      bundledName('libnative_add.dylib', style: 'framework', libDir: ''),
      'native_add.framework',
    );
    expect(
      bundledName('libfoo.so', style: 'basename', libDir: 'lib'),
      'lib/libfoo.so',
    );
    expect(frameworkName('objective_c.dylib'), 'objective_c');
    expect(frameworkName('libweird+name.dylib'), 'weirdname');
  });

  test('two libraries that wrap into one iOS framework fail', () {
    final names = BundledNames();
    final String a = bundledName(
      'libfoo.dylib',
      style: 'framework',
      libDir: '',
    );
    final String b = bundledName('foo.dylib', style: 'framework', libDir: '');
    expect(
      names.add(a, '/out/a.hook/libfoo.dylib', 'package:a/a.dart'),
      isNull,
    );
    final String? error = names.add(
      b,
      '/out/b.hook/foo.dylib',
      'package:b/b.dart',
    );
    expect(error, contains('bundled as foo.framework'));
    expect(error, contains('package:a'));
    expect(error, contains('package:b'));
  });

  test('a static library is refused, naming the package', () {
    final String? message = unsupportedLinkMode(
      CodeAsset(
        package: 'native_static',
        name: 'native_static.dart',
        linkMode: StaticLinking(),
        file: Uri.file('/out/native_static.hook/libnative_static.a'),
      ),
    );
    expect(message, contains('package:native_static'));
    expect(message, contains('libnative_static.a'));
    expect(message, contains('a static library'));
  });

  test('a dynamic library passes', () {
    expect(
      unsupportedLinkMode(
        CodeAsset(
          package: 'native_add',
          name: 'native_add.dart',
          linkMode: DynamicLoadingBundled(),
          file: Uri.file('/out/native_add.hook/libnative_add.dylib'),
        ),
      ),
      isNull,
    );
  });
}
