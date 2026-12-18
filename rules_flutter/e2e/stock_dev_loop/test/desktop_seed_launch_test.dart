import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:runfiles/runfiles.dart';

void main() {
  test('app_linux exposes debug desktop bundle layout and seed metadata for flutter_dev', () {
    final runfiles = Runfiles.create();
    final String bundleDir = runfiles.rlocation('_main/app_linux/app_linux');
    final String recordPath = runfiles.rlocation(
      '_main/app_flutter.flutter_stock_dev.json',
    );
    final String pkgConfigPath = runfiles.rlocation(
      '_main/app_flutter.package_config.json',
    );
    final String dillPath = runfiles.rlocation('_main/app_flutter.dill');

    final record =
        jsonDecode(File(recordPath).readAsStringSync()) as Map<String, Object?>;
    expect(record['debug'], isTrue);
    expect(record['web'], isFalse);
    expect(record['main'], 'lib/main.dart');
    expect(record['trackWidgetCreation'], isTrue);
    expect(record['kernel'], endsWith('.dill'));
    expect(record['packageConfig'], endsWith('.package_config.json'));

    expect(File(pkgConfigPath).existsSync(), isTrue);
    expect(File(dillPath).existsSync(), isTrue);
    expect(File(dillPath).lengthSync(), greaterThan(0));

    // Verify the Linux desktop bundle layout stageDesktopLaunch expects:
    // executable at <bundle>/app_linux, lib/, data/icudtl.dat, and
    // data/flutter_assets/kernel_blob.bin.
    final exe = File('$bundleDir/app_linux');
    expect(exe.existsSync(), isTrue);
    expect(exe.statSync().mode & 0x111, isNonZero);
    expect(File('$bundleDir/lib/libflutter_linux_gtk.so').existsSync(), isTrue);
    expect(File('$bundleDir/data/icudtl.dat').existsSync(), isTrue);
    final kernelBlob = File('$bundleDir/data/flutter_assets/kernel_blob.bin');
    expect(kernelBlob.existsSync(), isTrue);
    expect(kernelBlob.lengthSync(), greaterThan(0));
  });
}
