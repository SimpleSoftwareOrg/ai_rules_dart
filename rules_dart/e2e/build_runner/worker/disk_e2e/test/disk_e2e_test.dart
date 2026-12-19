import 'dart:io';

import 'package:disk_e2e/gen/assets.gen.dart';
import 'package:disk_e2e/gen/sub/nested.gen.dart';
import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

void main() {
  test('direct disk, subdirectory, and post-process outputs are built', () {
    expect(directDiskTag, 'direct_disk');
    expect(nestedDiskTag, 'nested_disk');

    final runfiles = Runfiles.create();
    String readEnvFile(String key) =>
        File(runfiles.rlocation(Platform.environment[key]!)).readAsStringSync();

    expect(readEnvFile('POST_TXT'), contains('// post=from_e2e'));
    expect(readEnvFile('POST_DISK'), contains('// post_disk=from_e2e'));
    expect(readEnvFile('PLANNED_A'), contains('// ranB=true'));
  });
}
