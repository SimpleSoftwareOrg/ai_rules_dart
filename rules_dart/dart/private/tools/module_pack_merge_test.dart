import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

import 'module_pack_merge.dart' as merge;
import 'module_prebuilt.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('merge_'));
  tearDown(() => dir.deleteSync(recursive: true));

  String pack(String name, String key, List<int> bytes) {
    final path = '${dir.path}/$name';
    writePrebuiltPack(path, {
      key: {'kmod/a': Uint8List.fromList(bytes), 'kmod/b': Uint8List(3)},
    });
    return path;
  }

  test('keeps every key, and equal files once', () {
    final String a = pack('a', 'a' * 64, [1, 2]);
    final String b = pack('b', 'b' * 64, [1, 2]);
    final out = '${dir.path}/out';
    merge.main([out, a, b, a]);
    final merged = PrebuiltPack.open(out);
    for (final String key in ['a' * 64, 'b' * 64]) {
      final PrebuiltRequest request = (
        key: key,
        root: 'bin',
        outputs: ['kmod'],
        envRecord: null,
        texts: null,
      );
      expect(merged.extract(request, inputs: {}, into: dir.path), isTrue);
      expect(File('${dir.path}/bin/kmod/a').readAsBytesSync(), [1, 2]);
    }
    expect(
      File(out).lengthSync(),
      lessThan(File(a).lengthSync() + 200),
      reason: 'a second key with the same files costs its index entry',
    );
  });

  test('writes a pack without modules from none', () {
    final out = '${dir.path}/out';
    merge.main([out]);
    final PrebuiltRequest request = (
      key: 'a' * 64,
      root: 'bin',
      outputs: ['kmod'],
      envRecord: null,
      texts: null,
    );
    expect(
      PrebuiltPack.open(out).extract(request, inputs: {}, into: dir.path),
      isFalse,
    );
  });
}
