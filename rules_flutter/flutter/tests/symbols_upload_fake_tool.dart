/// Fake upload executable used by `symbols_upload_action_test.dart` to
/// record exact argv and verify runtime-only token forwarding.
library;

import 'dart:convert';
import 'dart:io';

void main(List<String> args) {
  final String? outPath = Platform.environment['FAKE_TOOL_RECORD'];
  final payload = jsonEncode(<String, Object?>{
    'argv': args,
    'runtime_token': Platform.environment['UPLOAD_RUNTIME_TOKEN'] ?? '',
  });
  if (outPath != null && outPath.isNotEmpty) {
    File(outPath).writeAsStringSync(payload);
  }
  stdout.writeln('FAKE_UPLOADER_ARGS=$payload');
}
