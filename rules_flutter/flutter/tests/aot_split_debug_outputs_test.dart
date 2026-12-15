// Copyright 2026 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:typed_data';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

String _linuxPlatformArch() {
  return switch (Abi.current()) {
    Abi.linuxX64 => 'linux-x64',
    Abi.linuxArm64 => 'linux-arm64',
    final other => throw UnsupportedError('Unexpected Linux ABI: $other'),
  };
}

void main() {
  test(
    'aot_split_debug_target writes <target>.<platform>-<arch>.symbols and '
    '.obfuscation_map.json',
    () {
      final String platformArch = _linuxPlatformArch();
      final runfiles = Runfiles.create();

      final String symbolsPath = runfiles.rlocation(
        Platform.environment['SYMBOLS']!,
      );
      final String mapPath = runfiles.rlocation(
        Platform.environment['OBFUSCATION_MAP']!,
      );

      expect(
        symbolsPath,
        endsWith('/aot_split_debug_target.$platformArch.symbols'),
      );
      expect(
        mapPath,
        endsWith('/aot_split_debug_target.$platformArch.obfuscation_map.json'),
      );

      final Uint8List symbolsBytes = File(symbolsPath).readAsBytesSync();
      expect(symbolsBytes.length, greaterThan(4));
      expect(symbolsBytes.sublist(0, 4), <int>[0x7f, 0x45, 0x4c, 0x46]);

      final Object? decodedMap = jsonDecode(File(mapPath).readAsStringSync());
      expect(decodedMap, isA<List<Object?>>());
    },
  );
}
