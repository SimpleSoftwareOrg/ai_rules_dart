// The macOS app carries the libraries of the packages' build hooks: each in
// Contents/Frameworks under its file name, with the install name
// `@rpath/<file>` and the app's lowest macOS (the only argument), named so in
// the native-assets manifest, and signed so that
// `codesign --verify --deep --strict` accepts the bundle.
//
// sqlite3's library comes from rules_dart's Apple replacement (a
// `dart_code_asset`); cupertino_http's, objective_c's, native_add's and
// native_link's from their own hooks: both kinds arrive through the
// manifest's bundle directory.

// This check's diagnostics are its product.
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

const _hookLibraries = [
  'libcupertino_http.dylib',
  'libnative_add.dylib',
  'libnative_link.dylib',
  'objective_c.dylib',
];
const _codeAssetLibraries = ['libsqlite3.dylib'];

void main(List<String> args) {
  final String minimumOs = args.single;
  final String root =
      '${Platform.environment['TEST_SRCDIR']}/'
      '${Platform.environment['TEST_WORKSPACE']}';
  final tmp = Directory.systemTemp.createTempSync('build_hooks_macos');
  final failures = <String>[];
  try {
    final ProcessResult unzip = Process.runSync('unzip', [
      '-q',
      '$root/app_macos.zip',
      '-d',
      tmp.path,
    ]);
    if (unzip.exitCode != 0) {
      throw StateError('unzip failed: ${unzip.stderr}');
    }
    final app = '${tmp.path}/app_macos.app';
    final frameworks = '$app/Contents/Frameworks';

    for (final name in [..._hookLibraries, ..._codeAssetLibraries]) {
      final path = '$frameworks/$name';
      if (!File(path).existsSync()) {
        failures.add('$name is not in Contents/Frameworks');
        continue;
      }
      final String id = _run('otool', ['-D', path]).trim().split('\n').last;
      if (id != '@rpath/$name') {
        failures.add('$name has the install name "$id", not @rpath/$name');
      }
      final String? minos = RegExp(
        r'minos (\S+)',
      ).firstMatch(_run('otool', ['-l', path]))?.group(1);
      if (minos != minimumOs) {
        failures.add('$name needs macOS $minos, the app $minimumOs');
      }
      print('OK: $name: @rpath/$name, minos $minos');
    }

    // The manifest names each library by its file name, which the loader
    // finds in Contents/Frameworks.
    final manifest = File(
      '$frameworks/App.framework/Versions/A/Resources/flutter_assets/'
      'NativeAssetsManifest.json',
    );
    if (!manifest.existsSync()) {
      failures.add('no ${manifest.path}');
    } else {
      final json = jsonDecode(
        manifest.readAsStringSync(),
      ) as Map<String, Object?>;
      final perTarget = json['native-assets']! as Map<String, Object?>;
      final names = <String>{};
      for (final Object? assets in perTarget.values) {
        for (final MapEntry<String, Object?> asset
            in (assets! as Map<String, Object?>).entries) {
          final path = asset.value! as List<Object?>;
          if (path.first != 'absolute' || '${path.last}'.contains('/')) {
            failures.add('the manifest names ${asset.key} as $path');
          }
          names.add('${path.last}');
        }
      }
      for (final name in [..._hookLibraries, ..._codeAssetLibraries]) {
        if (!names.contains(name)) {
          failures.add('the manifest does not name $name: $perTarget');
        }
      }
      print('OK: the manifest names $names');
    }

    final ProcessResult verify = Process.runSync('codesign', [
      '--verify',
      '--deep',
      '--strict',
      '--verbose=2',
      app,
    ]);
    if (verify.exitCode != 0) {
      failures.add('codesign --verify --deep --strict: ${verify.stderr}');
    } else {
      print('OK: codesign --verify --deep --strict');
    }
  } finally {
    tmp.deleteSync(recursive: true);
  }
  if (failures.isNotEmpty) {
    stderr.writeln(failures.map((f) => 'FAIL: $f').join('\n'));
    exit(1);
  }
}

String _run(String executable, List<String> args) {
  final ProcessResult result = Process.runSync(executable, args);
  if (result.exitCode != 0) {
    throw StateError('$executable ${args.join(' ')}: ${result.stderr}');
  }
  return result.stdout as String;
}
