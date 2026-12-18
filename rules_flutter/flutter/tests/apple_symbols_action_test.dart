// Copyright 2026 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

void main() {
  test('universal split-transition symbols materialize all architectures', () {
    final runfiles = Runfiles.create();
    final List<String> rawPaths = Platform.environment['UNIVERSAL_SYMBOLS']!
        .split(' ')
        .where((s) => s.isNotEmpty)
        .toList();
    final List<String> basenames =
        rawPaths
            .map((p) => File(runfiles.rlocation(p)).uri.pathSegments.last)
            .toList()
          ..sort();

    expect(basenames, <String>[
      'apple_symbols_test_universal_leaf.darwin-arm64.obfuscation_map.json',
      'apple_symbols_test_universal_leaf.darwin-arm64.symbols',
      'apple_symbols_test_universal_leaf.darwin-x86_64.obfuscation_map.json',
      'apple_symbols_test_universal_leaf.darwin-x86_64.symbols',
    ]);
    for (final rel in rawPaths) {
      expect(File(runfiles.rlocation(rel)).existsSync(), isTrue);
    }
  });

  test('apple_symbols fail prints diagnostic and exits non-zero', () {
    final runfiles = Runfiles.create();
    final String tool = runfiles.rlocation(
      Platform.environment['APPLE_SYMBOLS_TOOL']!,
    );
    const message =
        'no Dart symbols were emitted because split_debug_info is off; '
        'set split_debug_info = True on :app_flutter.';
    final ProcessResult result = Process.runSync(tool, <String>[
      'fail',
      message,
    ]);
    expect(result.exitCode, equals(1));
    expect(
      '${result.stderr}',
      contains('set split_debug_info = True on :app_flutter'),
    );
  });

  test('apple_symbols prints usage and exits 2 on invalid args', () {
    final runfiles = Runfiles.create();
    final String tool = runfiles.rlocation(
      Platform.environment['APPLE_SYMBOLS_TOOL']!,
    );
    for (final args in const <List<String>>[
      <String>[],
      <String>['bogus', 'msg'],
      <String>['fail'],
    ]) {
      final ProcessResult result = Process.runSync(tool, args);
      expect(result.exitCode, equals(2));
      expect(
        '${result.stderr}',
        contains('usage: apple_symbols fail <message>'),
      );
    }
  });
}
