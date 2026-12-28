/// Verifies what lets a debug bundle start in Firefox and Safari.
///
/// A debug build has WebAssembly only. `flutter.js` takes it in Chromium alone
/// unless `wasmAllowList` says otherwise, and leaves the page blank in every
/// other browser, so rules_flutter adds a few lines behind `flutter.js`. A
/// release has a JavaScript build beside it and keeps Flutter's own choice.
library;

// This script's diagnostics are its product: it reports what it found in
// the built artifact to the bazel test log, so `print` is its output
// channel rather than a stray debugging statement.
// ignore_for_file: avoid_print

import 'dart:io';

void main() {
  final root =
      '${Platform.environment['TEST_SRCDIR']}/'
      '${Platform.environment['TEST_WORKSPACE']}';
  final plainIsDebug = Platform.environment['PLAIN_MODE'] == 'debug';
  var failed = false;

  void check(String bundle, {required bool added}) {
    for (final name in ['flutter.js', 'flutter_bootstrap.js']) {
      final script = File('$root/$bundle/$name').readAsStringSync();
      final loader = script.indexOf('_flutter.loader=');
      final ours = script.indexOf('wasmAllowList = {');
      final call = script.lastIndexOf('_flutter.loader.load(');
      final inPlace = ours > loader && (name == 'flutter.js' || ours < call);
      if (added ? inPlace : ours < 0) {
        print('OK: $bundle/$name');
      } else {
        stderr.writeln(
          'FAIL: $bundle/$name: flutter.js at $loader, our lines at $ours, '
          'the call at $call; wanted ours ${added ? 'between' : 'absent'}',
        );
        failed = true;
      }
    }
  }

  check('app_no_pwa_web', added: plainIsDebug);
  // `:release_app_wasm` forwards the folder of `:app_wasm`.
  check('app_wasm_web', added: false);
  if (failed) exit(1);
}
