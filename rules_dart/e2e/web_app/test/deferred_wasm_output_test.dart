import 'dart:io';

import 'package:runfiles/runfiles.dart';

/// Asserts `dart_wasm_binary` exposes deferred-import `*_module*.wasm` files
/// in `web_dir`, copies matching main outputs to top-level paths, and removes
/// compiler-internal `.deps` and `.unopt.wasm` sidecars.
void main() {
  final r = Runfiles.create();
  final webDirPath = r.rlocation('_main/app_wasm_deferred.web');
  final webDir = Directory(webDirPath);
  if (!webDir.existsSync()) {
    throw StateError('web_dir missing at $webDirPath');
  }

  final entries = webDir.listSync(followLinks: false);
  final names = entries.map((e) => _basename(e.path)).toList()..sort();

  if (names.any((n) => n.endsWith('.deps') || n.endsWith('.unopt.wasm'))) {
    throw StateError('undeclared compiler sidecar leaked into web_dir: $names');
  }

  final moduleFiles = names
      .where(
        (n) => n.startsWith('app_wasm_deferred_module') && n.endsWith('.wasm'),
      )
      .toList();
  if (moduleFiles.isEmpty) {
    throw StateError(
      'no deferred *_module*.wasm files found in web_dir: $names',
    );
  }

  for (final name in [
    'app_wasm_deferred.wasm',
    'app_wasm_deferred.mjs',
    'app_wasm_deferred.support.js',
    'app_wasm_deferred.wasm.map',
  ]) {
    _expectSameBytes(r.rlocation('_main/$name'), '$webDirPath/$name', name);
  }

  stdout.writeln('PASS');
}

void _expectSameBytes(String topPath, String webPath, String label) {
  final topFile = File(topPath);
  final webFile = File(webPath);
  if (!topFile.existsSync()) {
    throw StateError('missing top-level output $label at $topPath');
  }
  if (!webFile.existsSync()) {
    throw StateError('missing web_dir output $label at $webPath');
  }
  final a = topFile.readAsBytesSync();
  final b = webFile.readAsBytesSync();
  if (a.length != b.length) {
    throw StateError('$label length differs (${a.length} vs ${b.length})');
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      throw StateError('$label bytes differ at offset $i');
    }
  }
}

String _basename(String path) {
  final norm = path.replaceAll(r'\', '/');
  final slash = norm.lastIndexOf('/');
  return slash < 0 ? norm : norm.substring(slash + 1);
}
