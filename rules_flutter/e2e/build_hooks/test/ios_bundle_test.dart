// The iOS simulator app carries every library as a framework in Frameworks:
// `<name>.framework/<name>` with an Info.plist, the install name
// `@rpath/<name>.framework/<name>` and the simulator platform, and the
// native-assets manifest names each by that path.
//
// cupertino_http's, native_add's and native_link's libraries come from their
// own build hooks (one tree the app copies to its root); objective_c's and
// sqlite3's from their iOS replacements (`dart_code_asset`s, one framework
// import each). native_none's hook built nothing, and nothing names it.

// This check's diagnostics are its product.
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

const _hookFrameworks = ['cupertino_http', 'native_add', 'native_link'];
const _replacementFrameworks = ['objective_c', 'sqlite3'];

void main() {
  final String root =
      '${Platform.environment['TEST_SRCDIR']}/'
      '${Platform.environment['TEST_WORKSPACE']}';
  final tmp = Directory.systemTemp.createTempSync('build_hooks_ios');
  final failures = <String>[];
  try {
    final ProcessResult unzip = Process.runSync('unzip', [
      '-q',
      '$root/app_ios.ipa',
      '-d',
      tmp.path,
    ]);
    if (unzip.exitCode != 0) {
      throw StateError('unzip failed: ${unzip.stderr}');
    }
    final app = '${tmp.path}/Payload/app_ios.app';
    final frameworks = '$app/Frameworks';

    for (final name in [..._hookFrameworks, ..._replacementFrameworks]) {
      final binary = '$frameworks/$name.framework/$name';
      if (!File(binary).existsSync()) {
        failures.add('$name.framework/$name is not in Frameworks');
        continue;
      }
      final plist = File('$frameworks/$name.framework/Info.plist');
      if (!plist.existsSync() ||
          !plist.readAsStringSync().contains('<string>$name</string>')) {
        failures.add('$name.framework has no Info.plist naming $name');
      }
      final String id = _run('otool', ['-D', binary]).trim().split('\n').last;
      if (id != '@rpath/$name.framework/$name') {
        failures.add(
          '$name has the install name "$id", not '
          '@rpath/$name.framework/$name',
        );
      }
      final String? platform = RegExp(
        r'platform (\S+)',
      ).firstMatch(_run('otool', ['-l', binary]))?.group(1);
      // LC_BUILD_VERSION platform 7 is the iOS simulator.
      if (platform != '7' && platform != 'IOSSIMULATOR') {
        failures.add('$name is built for platform $platform, not a simulator');
      }
      // A debug simulator app is not signed (rules_flutter sets
      // `apple.skip_codesign_simulator_bundles`); every library still carries
      // a valid ad-hoc signature, which the simulator's loader checks: the
      // linker's, its hashes recomputed after the install name changed.
      final ProcessResult signature = Process.runSync('codesign', [
        '--display',
        '--verbose=2',
        binary,
      ]);
      if (signature.exitCode != 0 ||
          !'${signature.stderr}'.contains('Signature=adhoc')) {
        failures.add('$name has no ad-hoc signature: ${signature.stderr}');
      }
      print('OK: $name.framework: $id, platform $platform');
    }
    if (Directory('$frameworks/native_none.framework').existsSync()) {
      failures.add('native_none, whose hook built nothing, has a framework');
    }

    final manifest = File(
      '$app/flutter_assets/NativeAssetsManifest.json',
    );
    final File found = manifest.existsSync()
        ? manifest
        : File(
            '$frameworks/App.framework/flutter_assets/'
            'NativeAssetsManifest.json',
          );
    if (!found.existsSync()) {
      failures.add('no NativeAssetsManifest.json at ${manifest.path}');
    } else {
      final json = jsonDecode(found.readAsStringSync()) as Map<String, Object?>;
      final perTarget = json['native-assets']! as Map<String, Object?>;
      final paths = <String>{};
      for (final Object? assets in perTarget.values) {
        for (final Object? path in (assets! as Map<String, Object?>).values) {
          paths.add('${(path! as List<Object?>).last}');
        }
      }
      for (final name in [..._hookFrameworks, ..._replacementFrameworks]) {
        if (!paths.contains('$name.framework/$name')) {
          failures.add('the manifest does not name $name: $perTarget');
        }
      }
      print('OK: the manifest names $paths');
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
