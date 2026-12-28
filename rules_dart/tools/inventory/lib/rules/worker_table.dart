/// `worker-table`: a persistent worker that the table of workers does not name.
library;

import 'package:inventory/finding.dart';
import 'package:inventory/source_tree.dart';
import 'package:inventory/starlark.dart';

/// The rule's name in debt files and allow comments.
const String workerTableRule = 'worker-table';

/// Either of the first two is enough for Bazel to use a worker. With the third
/// it gets requests side by side in a sandbox, and `WorkerSandbox` of
/// worker_protocol.dart cannot tell when each was sent.
final RegExp _supportsWorkers = RegExp(
  '["\']supports-((multiplex-)?workers|multiplex-sandboxing)["\']',
);

/// Every place outside [table] that has an action run in a worker.
///
/// `//dart/tests/late_read` runs each worker of the table. One that is
/// declared elsewhere would be tested only if somebody thought of it.
List<Finding> checkWorkerTable(
  SourceTree tree,
  bool Function(String path) isProduction, {
  required String table,
}) {
  final findings = <Finding>[];
  for (final String path in tree.paths) {
    if (!path.endsWith('.bzl') || path == table || !isProduction(path)) {
      continue;
    }
    final String text = tree.read(path);
    for (final RegExpMatch m in _supportsWorkers.allMatches(
      blank(text, blankStrings: false),
    )) {
      final Finding? finding = findingAt(
        rule: workerTableRule,
        file: path,
        lines: Lines(text),
        offset: m.start,
        message:
            'a worker declared outside $table, so no test saves a file while '
            'it runs; use `worker_requirements`, or allow it with a reason',
      );
      if (finding != null) findings.add(finding);
    }
  }
  return findings;
}
