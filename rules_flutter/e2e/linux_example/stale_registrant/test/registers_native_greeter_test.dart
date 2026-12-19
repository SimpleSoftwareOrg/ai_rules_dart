/// The runner of `//stale_registrant:app_generated` registers `native_greeter`
/// although the committed registrant does not (#454): the generated registrant
/// asks the engine for the registrar named `NativeGreeterPlugin`, and nothing
/// else in the app holds that string.
library;

import 'dart:io';

void main() {
  final root =
      '${Platform.environment['TEST_SRCDIR']}/'
      '${Platform.environment['TEST_WORKSPACE']}';
  final runner = File(
    '$root/stale_registrant/app_generated/app_generated/app_generated',
  );
  if (!runner.existsSync()) {
    stderr.writeln('no runner at ${runner.path}');
    exit(1);
  }
  final bytes = String.fromCharCodes(runner.readAsBytesSync());
  if (!bytes.contains('NativeGreeterPlugin')) {
    stderr.writeln(
      '${runner.path} does not register NativeGreeterPlugin: '
      'the stale committed registrant was compiled',
    );
    exit(1);
  }
}
