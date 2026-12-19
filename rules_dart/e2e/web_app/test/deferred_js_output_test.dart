import 'dart:io';

import 'package:runfiles/runfiles.dart';

/// Asserts `dart_js_binary` exposes deferred-import `.part.js` files in
/// `web_dir`, copies matching main outputs to top-level paths, and executes the
/// deferred bundle under Node.js when available.
void main() {
  final r = Runfiles.create();
  final webDirPath = r.rlocation('_main/app_deferred.web');
  final webDir = Directory(webDirPath);
  if (!webDir.existsSync()) {
    throw StateError('web_dir missing at $webDirPath');
  }

  final entries = webDir.listSync(followLinks: false);
  final names = entries.map((e) => _basename(e.path)).toList()..sort();

  if (names.any((n) => n.endsWith('.deps'))) {
    throw StateError('undeclared .deps sidecar leaked into web_dir: $names');
  }

  final partFiles = names
      .where((n) => n.startsWith('app_deferred.js_') && n.endsWith('.part.js'))
      .toList();
  if (partFiles.isEmpty) {
    throw StateError('no deferred .part.js files found in web_dir: $names');
  }

  _expectSameBytes(
    r.rlocation('_main/app_deferred.js'),
    '$webDirPath/app_deferred.js',
    'app_deferred.js',
  );
  _expectSameBytes(
    r.rlocation('_main/app_deferred.js.map'),
    '$webDirPath/app_deferred.js.map',
    'app_deferred.js.map',
  );

  final node = _findNode();
  if (node == null) {
    final ci = Platform.environment['CI'] ?? '';
    final nodeEnv = Platform.environment['NODE_BINARY'] ?? '';
    if (ci.isNotEmpty || nodeEnv.isNotEmpty) {
      throw StateError(
        'node executable not found (CI="$ci", NODE_BINARY="$nodeEnv")',
      );
    }
    stdout.writeln('PASS (node not found; skipped JS execution)');
    return;
  }

  _runDeferredJsInNode(node, webDirPath);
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

String? _findNode() {
  final envNode = Platform.environment['NODE_BINARY'] ?? '';
  if (envNode.isNotEmpty) {
    return File(envNode).existsSync() ? envNode : null;
  }
  final candidates = Platform.isWindows
      ? [r'C:\Program Files\nodejs\node.exe']
      : ['/usr/bin/node', '/usr/local/bin/node', '/opt/homebrew/bin/node'];
  for (final candidate in candidates) {
    if (File(candidate).existsSync()) return candidate;
  }
  final exe = Platform.isWindows ? 'node.exe' : 'node';
  try {
    final probe = Process.runSync(exe, ['--version']);
    if (probe.exitCode == 0) return exe;
  } on ProcessException {
    // Not on minimal default PATH.
  }
  return null;
}

void _runDeferredJsInNode(String node, String webDirPath) {
  final tmp = Directory.systemTemp.createTempSync('web_app_node_test_');
  try {
    File('${tmp.path}/run_deferred.mjs').writeAsStringSync(_nodeRunnerScript);
    final result = Process.runSync(node, [
      '${tmp.path}/run_deferred.mjs',
      webDirPath,
    ]);
    if (result.exitCode != 0) {
      throw StateError(
        'node failed (${result.exitCode}):\n'
        '${result.stdout}\n${result.stderr}',
      );
    }
    final out = result.stdout.toString();
    if (!out.contains('hello from deferred library')) {
      throw StateError('deferred output missing greeting: $out');
    }
    if (!out.contains('LOADED_PART:')) {
      throw StateError('deferred loader was not invoked: $out');
    }
  } finally {
    tmp.deleteSync(recursive: true);
  }
}

String _basename(String path) {
  final norm = path.replaceAll(r'\', '/');
  final slash = norm.lastIndexOf('/');
  return slash < 0 ? norm : norm.substring(slash + 1);
}

const String _nodeRunnerScript = r'''
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';

const dir = process.argv[2];
const mainPath = path.join(dir, 'app_deferred.js');
const mainJs = fs.readFileSync(mainPath, 'utf8');

globalThis.self = globalThis;
globalThis.document = {
  currentScript: { src: mainPath.replaceAll('\\', '/') },
};
globalThis.dartDeferredLibraryLoader = (uri, successCallback, errorCallback) => {
  try {
    const file = path.isAbsolute(uri) ? uri : path.join(dir, uri);
    const code = fs.readFileSync(file, 'utf8');
    console.log('LOADED_PART:' + path.basename(file));
    vm.runInThisContext(code, { filename: file });
    successCallback();
  } catch (err) {
    errorCallback(err);
  }
};

vm.runInThisContext(mainJs, { filename: mainPath });
''';
