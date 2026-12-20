/// Verifies `flutter_dist` over real Linux bundles and symbols, and starts
/// the copied Linux binary from the distribution folder.
library;

import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';

void main() {
  final distRel = Platform.environment['DIST_BIN'];
  final testSrcDir = Platform.environment['TEST_SRCDIR'];
  if (distRel == null || testSrcDir == null) {
    stderr.writeln('FAIL: Missing DIST_BIN or TEST_SRCDIR');
    exit(1);
  }

  final distExe = Runfiles.create().rlocation(distRel);
  final tmp = Directory.systemTemp.createTempSync('linux_dist_e2e_');
  try {
    final outDir = '${tmp.path}/dist';
    final distRes = Process.runSync(
      distExe,
      ['--out', outDir],
      environment: <String, String>{
        'BUILD_WORKSPACE_DIRECTORY': tmp.path,
        'BUILD_WORKING_DIRECTORY': tmp.path,
        'FLUTTER_DIST_CONFIG': '${distRel}_dist_config.json',
        'TEST_SRCDIR': testSrcDir,
      },
    );
    if (distRes.exitCode != 0) {
      stderr
        ..writeln('FAIL: flutter_dist exited ${distRes.exitCode}')
        ..writeln(distRes.stdout)
        ..writeln(distRes.stderr);
      exit(1);
    }

    final stdoutText = '${distRes.stdout}';
    if (!stdoutText.contains("flutter_dist: skipped 'ios'")) {
      stderr.writeln(
        'FAIL: expected skipped ios notice in stdout:\n$stdoutText',
      );
      exit(1);
    }

    final manifestFile = File('$outDir/manifest.json');
    final sumsFile = File('$outDir/SHA256SUMS');
    if (!manifestFile.existsSync() || !sumsFile.existsSync()) {
      stderr.writeln('FAIL: missing manifest.json or SHA256SUMS in $outDir');
      exit(1);
    }

    final decoded = jsonDecode(manifestFile.readAsStringSync());
    final manifest = decoded! as Map<String, Object?>;
    final artifacts = (manifest['artifacts']! as List<Object?>)
        .cast<Map<String, Object?>>();

    final smokeEntry = artifacts.cast<Map<String, Object?>?>().firstWhere(
      (e) => e!['key'] == 'linux-smoke',
      orElse: () => null,
    );
    final gtkEntry = artifacts.cast<Map<String, Object?>?>().firstWhere(
      (e) => e!['key'] == 'linux',
      orElse: () => null,
    );
    final symbolsEntry = artifacts.cast<Map<String, Object?>?>().firstWhere(
      (e) => e!['key'] == 'symbols',
      orElse: () => null,
    );
    if (smokeEntry == null || gtkEntry == null || symbolsEntry == null) {
      stderr.writeln('FAIL: missing expected dist artifacts: $artifacts');
      exit(1);
    }

    final gtkPath = '$outDir/${gtkEntry['path']}';
    final gtkBin = File('$gtkPath/app');
    if (!gtkBin.existsSync() || FileSystemEntity.isLinkSync(gtkBin.path)) {
      stderr.writeln('FAIL: copied GTK binary missing or still a symlink');
      exit(1);
    }

    final smokePath = '$outDir/${smokeEntry['path']}';
    final smokeBin = File('$smokePath/Smoke App');
    if (!smokeBin.existsSync() || FileSystemEntity.isLinkSync(smokeBin.path)) {
      stderr.writeln('FAIL: copied smoke binary missing or still a symlink');
      exit(1);
    }

    final appRes = Process.runSync(smokeBin.path, ['--dist-ok']);
    if (appRes.exitCode != 0 ||
        !'${appRes.stdout}'.contains('ARG[1]=--dist-ok')) {
      stderr
        ..writeln('FAIL: copied Linux app did not run cleanly')
        ..writeln(appRes.stdout)
        ..writeln(appRes.stderr);
      exit(1);
    }

    // Re-running on identical build produces byte-identical manifest & sums.
    final manifestBytes1 = manifestFile.readAsBytesSync();
    final sums1 = sumsFile.readAsStringSync();
    final rerun = Process.runSync(
      distExe,
      ['--out', outDir],
      environment: <String, String>{
        'BUILD_WORKSPACE_DIRECTORY': tmp.path,
        'BUILD_WORKING_DIRECTORY': tmp.path,
        'FLUTTER_DIST_CONFIG': '${distRel}_dist_config.json',
        'TEST_SRCDIR': testSrcDir,
      },
    );
    if (rerun.exitCode != 0 ||
        manifestFile.readAsBytesSync().toString() !=
            manifestBytes1.toString() ||
        sumsFile.readAsStringSync() != sums1) {
      stderr.writeln('FAIL: second run did not produce identical manifest');
      exit(1);
    }
    stdout.writeln('OK: flutter_dist e2e passed (${artifacts.length} items)');
  } finally {
    tmp.deleteSync(recursive: true);
  }
}
