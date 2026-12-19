import 'dart:convert';
import 'dart:io';

import 'check_bep.dart';

/// Runs [execLogProblems] on sample execution logs.
void main() {
  var failures = 0;
  void expectProblems(
    String name,
    List<Map<String, Object?>> spawns,
    String? want,
  ) {
    final String log = spawns
        .map(const JsonEncoder.withIndent('  ').convert)
        .join();
    final List<String> problems = execLogProblems(log);
    final bool ok = want == null
        ? problems.isEmpty
        : problems.any((String p) => p.contains(want));
    if (!ok) {
      failures++;
      stderr.writeln('FAIL $name: problems=$problems, want ${want ?? 'none'}');
    }
  }

  Map<String, Object?> spawn(String mnemonic, String output) =>
      <String, Object?>{
        'mnemonic': mnemonic,
        'listedOutputs': <String>[output],
        'targetLabel': '//a:a',
        'commandArgs': <String>['x"}{y'],
      };

  final Map<String, Object?> builderKernel = spawn(
    'DartKernel',
    'bazel-out/k8-opt-exec/bin/tool/tool.dill',
  );
  expectProblems('exec-only kernels', <Map<String, Object?>>[
    builderKernel,
    spawn('DartCompile', 'bazel-out/k8-opt-exec-ST-abc123/bin/tool/tool.aot'),
    spawn('FileWrite', 'bazel-out/k8-fastbuild/bin/a/a.json'),
  ], null);
  expectProblems('a target kernel', <Map<String, Object?>>[
    builderKernel,
    spawn('DartKernel', 'bazel-out/k8-fastbuild/bin/a/a.dill'),
  ], 'DartKernel of //a:a: bazel-out/k8-fastbuild/bin/a/a.dill');
  expectProblems('a renamed kernel mnemonic', <Map<String, Object?>>[
    spawn('DartFrontend', 'bazel-out/k8-opt-exec/bin/tool/tool.dill'),
  ], 'none ran');
  expectProblems('a cached build', <Map<String, Object?>>[], 'no spawn');
  if (failures > 0) exit(1);
  stdout.writeln('check_bep_test: ok');
}
