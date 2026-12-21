import 'dart:io';

const _sf = 'branch_coverage/lib/branch_logic.dart';
const _neverCalled = 'neverCalledFunction';

void main(List<String> args) {
  var mode = '';
  for (final arg in args) {
    if (arg.startsWith('--mode=')) {
      mode = arg.substring('--mode='.length);
    } else {
      stderr.writeln('FAIL: unexpected argument: $arg');
      stderr.writeln(
        'usage: check_branch_coverage --mode=no-branches|branches',
      );
      exit(1);
    }
  }
  if (mode != 'no-branches' && mode != 'branches') {
    stderr.writeln('usage: check_branch_coverage --mode=no-branches|branches');
    exit(1);
  }

  final workspace = Platform.environment['BUILD_WORKSPACE_DIRECTORY'] ?? '.';
  final reportPath = _join(
    workspace,
    'bazel-out/_coverage/_coverage_report.dat',
  );
  final reportFile = File(reportPath);
  if (!reportFile.existsSync() || reportFile.lengthSync() == 0) {
    stderr.writeln('FAIL: missing or empty coverage report at $reportPath');
    exit(1);
  }

  final sourcePath = _join(workspace, _sf);
  final sourceFile = File(sourcePath);
  if (!sourceFile.existsSync()) {
    stderr.writeln('FAIL: missing fixture source at $sourcePath');
    exit(1);
  }
  final elsePattern = RegExp(r'^\s*\} else \{');
  String? elseLine;
  final sourceLines = sourceFile.readAsLinesSync();
  for (var i = 0; i < sourceLines.length; i++) {
    if (elsePattern.hasMatch(sourceLines[i])) {
      elseLine = '${i + 1}';
      break;
    }
  }
  if (elseLine == null) {
    stderr.writeln('FAIL: could not locate the else branch in $_sf');
    exit(1);
  }

  final record = _extractRecord(reportFile.readAsStringSync(), _sf);
  if (record == null) {
    stderr.writeln('FAIL: report has no SF:$_sf record');
    exit(1);
  }

  final failures = <String>[];
  void fail(String message) => failures.add(message);

  var fnCount = 0;
  var fndaCount = 0;
  var fndaHitCount = 0;
  var hasUncalled = false;
  String? fnf;
  String? fnh;
  var hasBrda = false;
  var hasBrf = false;
  var hasBrh = false;
  var brdaCount = 0;
  var brdaHitCount = 0;
  String? brf;
  String? brh;
  var elseBrdaCount = 0;
  var elseBrdaZeroCount = 0;

  final numeric = RegExp(r'^[0-9]+$');
  for (final line in record) {
    if (line.isEmpty) continue;
    if (line.startsWith('FN:')) {
      fnCount++;
    } else if (line.startsWith('FNDA:')) {
      fndaCount++;
      final payload = line.substring('FNDA:'.length);
      final comma = payload.indexOf(',');
      if (comma < 0) continue;
      final count = payload.substring(0, comma);
      if (line == 'FNDA:0,$_neverCalled') {
        hasUncalled = true;
      }
      final parsed = int.tryParse(count);
      if (numeric.hasMatch(count) && parsed != null && parsed > 0) {
        fndaHitCount++;
      }
    } else if (line.startsWith('FNF:')) {
      fnf = line.substring('FNF:'.length);
    } else if (line.startsWith('FNH:')) {
      fnh = line.substring('FNH:'.length);
    } else if (line.startsWith('BRDA:')) {
      hasBrda = true;
      brdaCount++;
      final parts = line.substring('BRDA:'.length).split(',');
      if (parts.length < 4) continue;
      final branchLine = parts[0];
      final hits = parts[3];
      final parsed = int.tryParse(hits);
      if (numeric.hasMatch(hits) && parsed != null && parsed > 0) {
        brdaHitCount++;
      }
      if (branchLine == elseLine) {
        elseBrdaCount++;
        if (hits == '0') {
          elseBrdaZeroCount++;
        }
      }
    } else if (line.startsWith('BRF:')) {
      hasBrf = true;
      brf = line.substring('BRF:'.length);
    } else if (line.startsWith('BRH:')) {
      hasBrh = true;
      brh = line.substring('BRH:'.length);
    }
  }

  if (fnCount == 0) fail('expected FN records for $_sf');
  if (fndaCount == 0) fail('expected FNDA records for $_sf');
  if (!hasUncalled) fail('expected FNDA:0,$_neverCalled for $_sf');

  final parsedFnf = fnf == null ? null : int.tryParse(fnf);
  if (fnf == null || !numeric.hasMatch(fnf) || parsedFnf == null) {
    fail('missing FNF record for $_sf');
  } else if (parsedFnf != fnCount) {
    fail('FNF:$fnf does not match $fnCount FN records for $_sf');
  }

  final parsedFnh = fnh == null ? null : int.tryParse(fnh);
  if (fnh == null || !numeric.hasMatch(fnh) || parsedFnh == null) {
    fail('missing FNH record for $_sf');
  } else if (parsedFnh != fndaHitCount) {
    fail('FNH:$fnh does not match $fndaHitCount hit FNDA records for $_sf');
  }

  if (mode == 'no-branches') {
    if (hasBrda || hasBrf || hasBrh) {
      fail(
        'expected no BRDA/BRF/BRH records for $_sf without '
        '--@rules_flutter//flutter:branch_coverage',
      );
    }
  } else {
    if (brdaCount == 0) fail('expected BRDA records for $_sf');
    if (elseBrdaCount == 0 || elseBrdaZeroCount != elseBrdaCount) {
      fail(
        'expected the else branch on line $elseLine to have 0 hits for $_sf '
        '(saw $elseBrdaZeroCount of $elseBrdaCount at 0)',
      );
    }
    final parsedBrf = brf == null ? null : int.tryParse(brf);
    if (brf == null || !numeric.hasMatch(brf) || parsedBrf == null) {
      fail('missing BRF record for $_sf');
    } else if (parsedBrf != brdaCount) {
      fail('BRF:$brf does not match $brdaCount BRDA records for $_sf');
    }
    final parsedBrh = brh == null ? null : int.tryParse(brh);
    if (brh == null || !numeric.hasMatch(brh) || parsedBrh == null) {
      fail('missing BRH record for $_sf');
    } else if (parsedBrh != brdaHitCount) {
      fail('BRH:$brh does not match $brdaHitCount hit BRDA records for $_sf');
    }
  }

  if (failures.isNotEmpty) {
    for (final failure in failures) {
      stderr.writeln('FAIL: $failure');
    }
    exit(1);
  }
  stdout.writeln('OK: branch coverage check ($mode) passed');
}

List<String>? _extractRecord(String report, String sf) {
  final lines = <String>[];
  var inside = false;
  var found = false;
  for (final rawLine in report.split('\n')) {
    final line = rawLine.trimRight();
    if (line == 'SF:$sf') {
      inside = true;
      found = true;
      continue;
    }
    if (inside && line == 'end_of_record') {
      inside = false;
      continue;
    }
    if (inside) {
      lines.add(line);
    }
  }
  return found ? lines : null;
}

String _join(String root, String relativePath) {
  final trimmedRoot = (root.endsWith('/') || root.endsWith(r'\'))
      ? root.substring(0, root.length - 1)
      : root;
  final nativeRel = relativePath
      .replaceAll('/', Platform.pathSeparator)
      .replaceAll(r'\', Platform.pathSeparator);
  return '$trimmedRoot${Platform.pathSeparator}$nativeRel';
}
