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

  test('the package of an asset id', () {
    expect(
      packageOfAssetId('package:native_add/native_add.dart'),
      'native_add',
    );
    expect(packageOfAssetId('weird'), 'weird');
  });
}
