/// Verifies iOS release `--apple_generate_dsym` outputs on macOS:
///
/// * `Runner` (the `.app` executable), `App.framework`, `Flutter.framework`,
///   and embedded dynamic frameworks (`DsymProbePlugin.framework`) all emit
///   `.dSYM` bundles whose `dwarfdump --uuid` matches the shipped binaries.
/// * `App.framework/App` inside the `.ipa` is stripped (`nlocalsym == 0`,
///   zero stab entries), while `App.framework.dSYM` keeps full DWARF.
/// * `xcrun atos` symbolicates a Dart code address from `App.framework.dSYM`
///   back to `MyApp`.
library;

// This script's diagnostics are its product: it reports what it found in the
// built artifact to the bazel test log, so `print` is its output channel
// rather than a stray debugging statement.
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

import 'ios_bundle_reader.dart';

const String _ipaName = 'app_release_dsym_device_app.ipa';
const String _obfuscatedIpaName = 'app_release_obfuscated_dsym_device_app.ipa';

void main() {
  final srcDir = Platform.environment['TEST_SRCDIR'];
  if (srcDir == null) {
    abort('FAIL: missing TEST_SRCDIR env var');
  }
  // Every repository's runfiles, not only this workspace's: Flutter's dSYM is
  // the engine's own, which stays in the engine repository.
  final files = allFiles(Directory(srcDir));
  final ipa = takeSingle(
    files,
    (f) => f.path.endsWith('/$_ipaName'),
    'one $_ipaName in runfiles',
  );

  final tmp = Directory.systemTemp.createTempSync('ios_dsym_verify_');
  try {
    final unzipped = Process.runSync('unzip', ['-q', ipa.path, '-d', tmp.path]);
    if (unzipped.exitCode != 0) {
      abort('FAIL: could not extract ${ipa.path}: ${unzipped.stderr}');
    }
    final payloadDir = Directory('${tmp.path}/Payload');
    final appDirs = payloadDir
        .listSync()
        .whereType<Directory>()
        .where((d) => d.path.endsWith('.app'))
        .toList();
    if (appDirs.length != 1) {
      abort('FAIL: expected one .app in Payload, found ${appDirs.length}');
    }
    final appBundle = appDirs.single;
    final bundleBasename = appBundle.uri.pathSegments
        .where((s) => s.isNotEmpty)
        .last;
    final exeName = bundleBasename.substring(
      0,
      bundleBasename.length - '.app'.length,
    );

    final runnerBin = File('${appBundle.path}/$exeName');
    final appFrameworkBin = File(
      '${appBundle.path}/Frameworks/App.framework/App',
    );
    final flutterFrameworkBin = File(
      '${appBundle.path}/Frameworks/Flutter.framework/Flutter',
    );
    final pluginFrameworkBin = File(
      '${appBundle.path}/Frameworks/DsymProbePlugin.framework/DsymProbePlugin',
    );

    final plainFiles = files
        .where(
          (f) => !f.path.contains('app_release_obfuscated_dsym_device_app'),
        )
        .toList();
    final runnerDsym = takeSingle(
      plainFiles,
      (f) => f.path.endsWith(
        '$bundleBasename.dSYM/Contents/Resources/DWARF/$exeName',
      ),
      'Runner $bundleBasename.dSYM DWARF binary',
    );
    final appDsym = takeSingle(
      plainFiles,
      (f) => f.path.endsWith('App.framework.dSYM/Contents/Resources/DWARF/App'),
      'App.framework.dSYM DWARF binary',
    );
    final flutterDsym = takeSingle(
      plainFiles,
      (f) => f.path.endsWith(
        'Flutter.framework.dSYM/Contents/Resources/DWARF/Flutter',
      ),
      'Flutter.framework.dSYM DWARF binary',
    );
    final pluginDsym = takeSingle(
      plainFiles,
      (f) => f.path.endsWith(
        'DsymProbePlugin.framework.dSYM/Contents/Resources/DWARF/DsymProbePlugin',
      ),
      'DsymProbePlugin.framework.dSYM DWARF binary',
    );

    final report = BundleReport();
    _checkStrippedApp(report, appFrameworkBin);
    _checkUuidParity(report, 'Runner', runnerBin, runnerDsym);
    _checkUuidParity(report, 'App.framework', appFrameworkBin, appDsym);
    _checkUuidParity(
      report,
      'Flutter.framework',
      flutterFrameworkBin,
      flutterDsym,
    );
    _checkUuidParity(
      report,
      'DsymProbePlugin.framework',
      pluginFrameworkBin,
      pluginDsym,
    );
    _checkAtosSymbolicatesDart(report, appDsym);

    _checkObfuscatedDsymApp(report, files);

    if (!report.passed) exit(1);
    print(
      'PASS: Runner, App, Flutter, and plugin dSYMs match binary UUIDs and '
      'atos symbolicates Dart symbols',
    );
  } finally {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  }
}

void _checkStrippedApp(BundleReport report, File appBin) {
  final bytes = readOrAbort(appBin);
  final macho = parseMachO(bytes);
  report
    ..check(
      'a stripped App.framework/App binary (nlocalsym 0)',
      ok: macho.localSymbolCount == 0,
      found: 'nlocalsym ${macho.localSymbolCount} in ${appBin.path}',
    )
    ..check(
      'an App.framework/App binary with zero stab entries',
      ok: macho.stabSymbolCount == 0,
      found: '${macho.stabSymbolCount} stabs in ${appBin.path}',
    );
}

Set<String> _dwarfdumpUuids(File binary) {
  final result = Process.runSync('/usr/bin/xcrun', [
    'dwarfdump',
    '--uuid',
    binary.path,
  ]);
  if (result.exitCode != 0) {
    abort('FAIL: dwarfdump --uuid failed on ${binary.path}: ${result.stderr}');
  }
  final uuids = <String>{};
  final pattern = RegExp(r'UUID:\s+([0-9A-Fa-f-]+)');
  for (final match in pattern.allMatches('${result.stdout}')) {
    uuids.add(match.group(1)!.toUpperCase());
  }
  return uuids;
}

void _checkUuidParity(
  BundleReport report,
  String label,
  File shippedBinary,
  File dsymBinary,
) {
  report
    ..check(
      '$label binary exists in the .ipa',
      ok: shippedBinary.existsSync(),
      found: shippedBinary.path,
    )
    ..check(
      '$label DWARF binary exists in dSYMs',
      ok: dsymBinary.existsSync(),
      found: dsymBinary.path,
    );
  if (!shippedBinary.existsSync() || !dsymBinary.existsSync()) return;

  final binUuids = _dwarfdumpUuids(shippedBinary);
  final dsymUuids = _dwarfdumpUuids(dsymBinary);
  report.check(
    '$label binary and .dSYM share non-empty UUIDs',
    ok:
        binUuids.isNotEmpty &&
        dsymUuids.isNotEmpty &&
        binUuids.containsAll(dsymUuids) &&
        dsymUuids.containsAll(binUuids),
    found: 'binary=$binUuids dsym=$dsymUuids',
  );
}

void _checkAtosSymbolicatesDart(BundleReport report, File appDsym) {
  final dump = Process.runSync('/usr/bin/xcrun', [
    'dwarfdump',
    '--debug-info',
    appDsym.path,
  ]);
  if (dump.exitCode != 0) {
    abort(
      'FAIL: dwarfdump --debug-info failed on ${appDsym.path}: ${dump.stderr}',
    );
  }
  // Find a subprogram DIE carrying a MyApp name and low_pc address.
  String? targetAddr;
  final lines = '${dump.stdout}'.split('\n');
  String? lowPc;
  String? dieName;
  for (final line in lines) {
    if (line.contains('DW_TAG_')) {
      if (lowPc != null && dieName != null && dieName.contains('MyApp')) {
        targetAddr = lowPc;
        break;
      }
      lowPc = null;
      dieName = null;
    } else if (line.contains('DW_AT_low_pc')) {
      final m = RegExp('0x[0-9a-fA-F]+').firstMatch(line);
      if (m != null) lowPc = m.group(0);
    } else if (line.contains('DW_AT_name') ||
        line.contains('DW_AT_abstract_origin')) {
      // gen_snapshot names a function once, in a DIE without an address; the
      // DIE with its address points back at that one.
      final m = RegExp('"([^"]+)"').firstMatch(line);
      if (m != null) dieName = m.group(1);
    }
  }
  report.check(
    'App.framework.dSYM DWARF contains a MyApp subprogram address',
    ok: targetAddr != null,
    found: 'targetAddr=$targetAddr in ${appDsym.path}',
  );
  if (targetAddr == null) return;

  final atos = Process.runSync('/usr/bin/xcrun', [
    'atos',
    '-arch',
    'arm64',
    '-o',
    appDsym.path,
    '-l',
    '0x0',
    targetAddr,
  ]);
  final resolved = '${atos.stdout}'.trim();
  report.check(
    'atos symbolicates $targetAddr back to MyApp',
    ok: atos.exitCode == 0 && resolved.contains('MyApp'),
    found: 'exit=${atos.exitCode} stdout="$resolved" stderr="${atos.stderr}"',
  );
}

void _checkObfuscatedDsymApp(BundleReport report, List<File> files) {
  final obfIpa = takeSingle(
    files,
    (f) => f.path.endsWith('/$_obfuscatedIpaName'),
    'one $_obfuscatedIpaName in runfiles',
  );
  final tmp = Directory.systemTemp.createTempSync('ios_obf_dsym_verify_');
  try {
    final unzipped = Process.runSync('unzip', [
      '-q',
      obfIpa.path,
      '-d',
      tmp.path,
    ]);
    if (unzipped.exitCode != 0) {
      abort('FAIL: could not extract ${obfIpa.path}: ${unzipped.stderr}');
    }
    final appBinary = takeSingle(
      allFiles(Directory('${tmp.path}/Payload')),
      (f) => f.path.endsWith('/Frameworks/App.framework/App'),
      'obfuscated App.framework/App binary',
    );
    final obfDsym = takeSingle(
      files,
      (f) =>
          f.path.contains('app_release_obfuscated_dsym_device_app') &&
          f.path.endsWith('App.framework.dSYM/Contents/Resources/DWARF/App'),
      'obfuscated App.framework.dSYM DWARF binary',
    );
    final bytes = readOrAbort(appBinary);
    final macho = parseMachO(bytes);
    report
      ..check(
        'obfuscated App.framework/App is stripped (nlocalsym 0)',
        ok: macho.localSymbolCount == 0 && macho.stabSymbolCount == 0,
        found:
            'locals=${macho.localSymbolCount} stabs=${macho.stabSymbolCount}',
      )
      ..check(
        'obfuscated App.framework/App drops __DWARF segment',
        ok: !macho.segmentNames.contains('__DWARF'),
        found: 'segments=${macho.segmentNames}',
      )
      ..check(
        'obfuscated App.framework/App omits MyApp Dart symbol bytes',
        ok: !hasBytes(bytes, utf8.encode('MyApp')),
        found: 'MyApp literal in ${appBinary.path}',
      );
    _checkUuidParity(report, 'Obfuscated App.framework', appBinary, obfDsym);
  } finally {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  }
}
