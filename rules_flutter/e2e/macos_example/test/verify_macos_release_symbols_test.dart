/// Verifies `:app_release_symbols` for a `flutter_macos_app` built with
/// `obfuscate = True` and `split_debug_info = True`:
///
/// * `<application>.darwin-<arch>.symbols` and
///   `<application>.darwin-<arch>.obfuscation_map.json` are materialized;
/// * the shipped `App.framework/Versions/A/App` hides `MyApp` and
///   `_macosExampleStackTraceCanary` (obfuscated);
/// * the `.obfuscation_map.json` lists both `MyApp` and
///   `_macosExampleStackTraceCanary`;
/// * the `.symbols` Mach-O carries `__DWARF` and its `LC_UUID` matches the
///   shipped `App.framework/Versions/A/App` binary.
///
/// When `VERIFY_MACOS_STACK_TRACE=1` (used by the manual GUI target
/// `:verify_macos_release_stack_trace_test`), this also launches the shipped
/// `.app`, captures the obfuscated release stack trace, confirms raw symbol and
/// source file names are absent, and symbolizes its frame addresses against
/// `.symbols` via `dwarfdump --lookup`.
library;

// This check's diagnostics are its product: it reports what it found in the
// built artifact to the bazel test log, so `print` is its output channel
// rather than a stray debugging statement.
// ignore_for_file: avoid_print

import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:typed_data';

const int _machOMagic64 = 0xfeedfacf;
const int _lcUuid = 0x1b;
const _canarySymbol = '_macosExampleStackTraceCanary';
const _stackBegin = 'MACOS_EXAMPLE_STACK_BEGIN';
const _stackLine = 'MACOS_EXAMPLE_STACK_LINE ';
const _stackEnd = 'MACOS_EXAMPLE_STACK_END';
const _launchTimeout = Duration(seconds: 30);

final _isolateInstrRe = RegExp(r'isolate_instructions(?::\s*|=)([0-9a-fA-F]+)');
final _frameRe = RegExp(
  r'#\d+\s+abs\s+([0-9a-fA-F]+)'
  r'(?:.*?virt\s+([0-9a-fA-F]+))?'
  r'(?:.*?(_kDart(?:Isolate|Vm)SnapshotInstructions)\+0x([0-9a-fA-F]+))?',
);

String _darwinArch() => switch (Abi.current()) {
  Abi.macosArm64 => 'arm64',
  Abi.macosX64 => 'x86_64',
  final other => throw UnsupportedError('Unexpected macOS ABI: $other'),
};

String? _readMachOUuid(Uint8List bytes, String path) {
  if (bytes.length < 32) {
    throw FormatException('$path is shorter than a 64-bit Mach-O header');
  }
  final data = ByteData.sublistView(bytes);
  final magic = data.getUint32(0, Endian.little);
  if (magic != _machOMagic64) {
    throw FormatException(
      '$path is not a 64-bit Mach-O (0x${magic.toRadixString(16)})',
    );
  }
  final ncmds = data.getUint32(16, Endian.little);
  var offset = 32;
  for (var i = 0; i < ncmds; i++) {
    if (offset + 8 > bytes.length) {
      throw FormatException('$path load command $i runs past EOF');
    }
    final cmd = data.getUint32(offset, Endian.little);
    final cmdsize = data.getUint32(offset + 4, Endian.little);
    if (cmdsize < 8 || offset + cmdsize > bytes.length) {
      throw FormatException('$path load command $i invalid size $cmdsize');
    }
    if (cmd == _lcUuid) {
      if (cmdsize < 24) {
        throw FormatException('$path LC_UUID too short ($cmdsize)');
      }
      return [
        for (var j = 0; j < 16; j++)
          bytes[offset + 8 + j].toRadixString(16).padLeft(2, '0'),
      ].join();
    }
    offset += cmdsize;
  }
  return null;
}

bool _hasBytes(Uint8List haystack, List<int> needle) {
  if (needle.isEmpty) return true;
  for (var i = 0; i + needle.length <= haystack.length; i++) {
    var hit = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        hit = false;
        break;
      }
    }
    if (hit) return true;
  }
  return false;
}

int _readSymbolAddress(File symbolsFile, String symbolName) {
  final nm = Process.runSync('nm', ['-n', symbolsFile.path]);
  if (nm.exitCode != 0) {
    stderr.writeln('FAIL: nm -n ${symbolsFile.path} failed: ${nm.stderr}');
    exit(1);
  }
  final re = RegExp(
    '^([0-9a-fA-F]+)\\s+\\S+\\s+_?${RegExp.escape(symbolName)}\$',
  );
  for (final raw in '${nm.stdout}'.split('\n')) {
    final match = re.firstMatch(raw.trim());
    if (match != null) {
      return int.parse(match.group(1)!, radix: 16);
    }
  }
  stderr.writeln('FAIL: $symbolName not found in ${symbolsFile.path} symtab');
  exit(1);
}

Future<List<String>> _captureReleaseStackTrace(String appPath) async {
  final executable = '$appPath/Contents/MacOS/Flutter App Release';
  print('Launching $executable ...');
  final app = await Process.start(executable, const []);
  final done = Completer<void>();
  final allLines = <String>[];
  final traceLines = <String>[];
  var capturing = false;

  for (final stream in [app.stdout, app.stderr]) {
    stream.transform(utf8.decoder).transform(const LineSplitter()).listen((
      line,
    ) {
      allLines.add(line);
      if (line.contains(_stackBegin)) {
        capturing = true;
        return;
      }
      if (line.contains(_stackEnd)) {
        if (!done.isCompleted) done.complete();
        capturing = false;
        return;
      }
      final idx = line.indexOf(_stackLine);
      if (capturing && idx >= 0) {
        traceLines.add(line.substring(idx + _stackLine.length));
      }
    });
  }

  try {
    await done.future.timeout(_launchTimeout);
  } on TimeoutException {
    stderr
      ..writeln(
        'FAIL: app did not emit $_stackEnd within ${_launchTimeout.inSeconds}s',
      )
      ..writeln(allLines.join('\n'));
    exit(1);
  } finally {
    app.kill();
    await app.exitCode.timeout(const Duration(seconds: 5), onTimeout: () => -1);
  }

  if (traceLines.isEmpty) {
    stderr.writeln('FAIL: captured empty stack trace between markers');
    exit(1);
  }
  return traceLines;
}

void _verifyStackTraceSymbolization(List<String> traceLines, File symbolsFile) {
  final traceText = traceLines.join('\n');
  if (traceText.contains(_canarySymbol) || traceText.contains('main.dart')) {
    stderr
      ..writeln('FAIL: obfuscated release trace leaked symbol or file name:')
      ..writeln(traceText);
    exit(1);
  }
  print('OK: captured raw obfuscated stack trace (${traceLines.length} lines)');

  int? runtimeIsolate;
  for (final line in traceLines) {
    final m = _isolateInstrRe.firstMatch(line);
    if (m != null) {
      runtimeIsolate = int.parse(m.group(1)!, radix: 16);
      break;
    }
  }
  final symIsolate = _readSymbolAddress(
    symbolsFile,
    '_kDartIsolateSnapshotInstructions',
  );

  final lookupAddrs = <int>[];
  for (final line in traceLines) {
    final m = _frameRe.firstMatch(line);
    if (m == null) continue;
    final absAddr = int.parse(m.group(1)!, radix: 16);
    final virtStr = m.group(2);
    final symTag = m.group(3);
    final symOffStr = m.group(4);
    int? target;
    if (symTag == '_kDartIsolateSnapshotInstructions' && symOffStr != null) {
      target = symIsolate + int.parse(symOffStr, radix: 16);
    } else if (runtimeIsolate != null && absAddr >= runtimeIsolate) {
      target = symIsolate + (absAddr - runtimeIsolate);
    } else if (virtStr != null) {
      target = int.parse(virtStr, radix: 16);
    }
    if (target != null) {
      lookupAddrs.add(target);
      if (target > 0) lookupAddrs.add(target - 1);
    }
  }

  if (lookupAddrs.isEmpty) {
    stderr
      ..writeln('FAIL: no DWARF frame addresses found in captured trace:')
      ..writeln(traceText);
    exit(1);
  }

  for (final addr in lookupAddrs) {
    final res = Process.runSync('dwarfdump', [
      '--lookup=0x${addr.toRadixString(16)}',
      symbolsFile.path,
    ]);
    if (res.exitCode != 0) continue;
    final out = '${res.stdout}';
    if (out.contains('main.dart') && out.contains(_canarySymbol)) {
      print(
        'OK: symbolized 0x${addr.toRadixString(16)} -> '
        '$_canarySymbol (main.dart)',
      );
      return;
    }
  }

  stderr
    ..writeln(
      'FAIL: dwarfdump did not recover $_canarySymbol in main.dart from '
      '${symbolsFile.path}',
    )
    ..writeln(traceText);
  exit(1);
}

Future<void> main() async {
  final testSrcDir = Platform.environment['TEST_SRCDIR'];
  final testWorkspace = Platform.environment['TEST_WORKSPACE'];
  if (testSrcDir == null || testWorkspace == null) {
    stderr.writeln('Missing TEST_SRCDIR or TEST_WORKSPACE env vars');
    exit(1);
  }

  final root = '$testSrcDir/$testWorkspace';
  final arch = _darwinArch();
  final symbolsFile = File('$root/app_flutter_release.darwin-$arch.symbols');
  final mapFile = File(
    '$root/app_flutter_release.darwin-$arch.obfuscation_map.json',
  );
  final zipFile = File('$root/app_release.zip');

  for (final f in [symbolsFile, mapFile, zipFile]) {
    if (!f.existsSync()) {
      stderr.writeln('FAIL: missing expected artifact ${f.path}');
      exit(1);
    }
  }

  final tmpDir = Directory.systemTemp.createTempSync('macos_release_symbols_');
  try {
    final unzip = Process.runSync('unzip', [
      '-q',
      zipFile.path,
      '-d',
      tmpDir.path,
    ]);
    if (unzip.exitCode != 0) {
      stderr.writeln(
        'FAIL: could not extract ${zipFile.path}: ${unzip.stderr}',
      );
      exit(1);
    }

    final appPath = '${tmpDir.path}/Flutter App Release.app';
    final appBinary = File(
      '$appPath/Contents/Frameworks/App.framework/Versions/A/App',
    );
    if (!appBinary.existsSync()) {
      stderr.writeln('FAIL: missing ${appBinary.path}');
      exit(1);
    }

    final appBytes = appBinary.readAsBytesSync();
    final symbolsBytes = symbolsFile.readAsBytesSync();
    final appUuid = _readMachOUuid(appBytes, appBinary.path);
    final symbolsUuid = _readMachOUuid(symbolsBytes, symbolsFile.path);
    if (appUuid == null || symbolsUuid == null || appUuid != symbolsUuid) {
      stderr.writeln(
        'FAIL: LC_UUID mismatch: app=$appUuid vs symbols=$symbolsUuid',
      );
      exit(1);
    }
    print('OK: LC_UUID matches ($appUuid)');

    if (!_hasBytes(symbolsBytes, utf8.encode('__DWARF'))) {
      stderr.writeln('FAIL: ${symbolsFile.path} does not contain __DWARF');
      exit(1);
    }
    print('OK: ${symbolsFile.path} carries __DWARF debug info');

    for (final secret in ['MyApp', _canarySymbol]) {
      if (_hasBytes(appBytes, utf8.encode(secret))) {
        stderr.writeln(
          'FAIL: shipped App binary still contains unobfuscated $secret',
        );
        exit(1);
      }
    }
    print('OK: shipped App binary hides MyApp and $_canarySymbol (obfuscated)');

    final Object? decoded = jsonDecode(mapFile.readAsStringSync());
    if (decoded is! List<Object?> ||
        !decoded.contains('MyApp') ||
        !decoded.contains(_canarySymbol)) {
      stderr.writeln(
        'FAIL: ${mapFile.path} does not name MyApp and $_canarySymbol',
      );
      exit(1);
    }
    print(
      'OK: ${mapFile.path} names MyApp and $_canarySymbol '
      '(${decoded.length} entries)',
    );

    if (Platform.environment['VERIFY_MACOS_STACK_TRACE'] == '1') {
      final traceLines = await _captureReleaseStackTrace(appPath);
      _verifyStackTraceSymbolization(traceLines, symbolsFile);
    }
  } finally {
    if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
  }
}
