/// The runner of `//stale_registrant:app_generated` registers `native_greeter`
/// although the committed registrant does not (#454): the generated registrant
/// asks the engine for the registrar named `NativeGreeterPluginCApi`, and
/// nothing else in the app holds that NUL-terminated string.
library;

import 'dart:io';

import 'package:runfiles/runfiles.dart';

void main() {
  final bundle = Platform.environment['APP_BUNDLE'];
  if (bundle == null || bundle.isEmpty) {
    stderr.writeln('APP_BUNDLE is not set');
    exit(1);
  }
  final bundlePath = Runfiles.create().rlocation(bundle);
  final runner = File('$bundlePath/app_generated.exe');
  if (!runner.existsSync()) {
    stderr.writeln('no runner at ${runner.path}');
    exit(1);
  }
  final bytes = String.fromCharCodes(runner.readAsBytesSync());
  // Match the complete C string literal, not just its prefix: the plugin's
  // own registration function `NativeGreeterPluginCApiRegisterWithRegistrar`
  // contains that prefix too.
  if (!bytes.contains('NativeGreeterPluginCApi\u0000')) {
    stderr.writeln(
      '${runner.path} does not register NativeGreeterPluginCApi: '
      'the stale committed registrant was compiled',
    );
    exit(1);
  }
}
