import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../sha256.dart';

// The digests below are FIPS 180-4 vectors (empty, "abc", one million "a"s)
// plus padding-boundary inputs of 55, 56, and 64 "a"s: 55 bytes pad into one
// block, 56 and 64 spill into two. Each was computed independently with
// `python3 -c "import hashlib; ..."` and recorded here, so any drift in the
// implementation fails this test.
const Map<String, String> _expectedHex = {
  'empty': 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
  'a1': 'ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb',
  'abc': 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
  'a55': '9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318',
  'a56': 'b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a',
  'a63': '7d3e74a05d7db15bce4ad9ec0658ea98e3f06eeecf16b4c6fff2da457ddc2f34',
  'a64': 'ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb',
  'a65': '635361c48bb9eab14198e76ea8ab7f1a41685d6ad62aa9146d301d4f17eb0ae0',
  'a119': '31eba51c313a5c08226adf18d4a359cfdfd8d2e816b13f4af952f7ea6584dcfb',
  'a120': '2f3d335432c70b580af0e8e1b3674a7c020d683aa5f73aaaedfdc55af904c21c',
  'a128': '6836cf13bac400e9105071cd6af47084dfacad4e5e302c94bfed24e013afb73e',
  'a1M': 'cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0',
};

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void main() {
  group('sha256 known vectors', () {
    test('empty input', () {
      expect(sha256Hex([]), _expectedHex['empty']);
      expect(_hex(sha256([])), _expectedHex['empty']);
    });
    test('"abc"', () {
      final Uint8List input = utf8.encode('abc');
      expect(sha256Hex(input), _expectedHex['abc']);
      expect(_hex(sha256(input)), _expectedHex['abc']);
    });
    test('block boundary lengths', () {
      final cases = <(int, String)>[
        (0, _expectedHex['empty']!),
        (1, _expectedHex['a1']!),
        (55, _expectedHex['a55']!),
        (56, _expectedHex['a56']!),
        (63, _expectedHex['a63']!),
        (64, _expectedHex['a64']!),
        (65, _expectedHex['a65']!),
        (119, _expectedHex['a119']!),
        (120, _expectedHex['a120']!),
        (128, _expectedHex['a128']!),
      ];
      for (final (length, expected) in cases) {
        final List<int> list = List.filled(length, 0x61);
        final typed = Uint8List.fromList(list);
        expect(sha256Hex(list), expected, reason: 'list length=$length');
        expect(_hex(sha256(typed)), expected, reason: 'typed length=$length');
        expect(
          _hex(sha256Range(typed, 0, length)),
          expected,
          reason: 'range length=$length',
        );
      }
    });
    test('sha256Range with unaligned start offsets', () {
      final padded = Uint8List.fromList(List.filled(200, 0x5a));
      for (final start in [1, 3, 7, 13, 63, 65]) {
        for (final (length, expected) in <(int, String)>[
          (0, _expectedHex['empty']!),
          (1, _expectedHex['a1']!),
          (55, _expectedHex['a55']!),
          (56, _expectedHex['a56']!),
          (63, _expectedHex['a63']!),
          (64, _expectedHex['a64']!),
          (65, _expectedHex['a65']!),
          (119, _expectedHex['a119']!),
          (120, _expectedHex['a120']!),
          (128, _expectedHex['a128']!),
        ]) {
          padded.fillRange(0, padded.length, 0x5a);
          padded.fillRange(start, start + length, 0x61);
          expect(
            _hex(sha256Range(padded, start, start + length)),
            expected,
            reason: 'start=$start length=$length',
          );
        }
      }
    });
    test('sha256Range validates bounds', () {
      final buf = Uint8List(8);
      expect(() => sha256Range(buf, -1, 4), throwsRangeError);
      expect(() => sha256Range(buf, 5, 4), throwsRangeError);
      expect(() => sha256Range(buf, 0, 9), throwsRangeError);
    });
    test('one million "a"s', () {
      final List<int> digest = sha256(List.filled(1000000, 0x61));
      expect(digest, hasLength(32));
      expect(_hex(digest), _expectedHex['a1M']);
    });
    test('sha256FileHex matches multi-chunk 1M vector', () {
      final Directory dir = Directory.systemTemp.createTempSync(
        'sha256_file_test_',
      );
      try {
        final file = File('${dir.path}/a1m.bin')
          ..writeAsBytesSync(List.filled(1000000, 0x61));
        expect(sha256FileHex(file), _expectedHex['a1M']);
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });
}
