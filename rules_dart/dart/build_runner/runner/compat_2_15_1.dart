/// Compatibility helpers for `build_runner` 2.15.1 and 2.15.2.
library;

// ignore_for_file: implementation_imports
import 'package:build/build.dart';
import 'package:build_runner/src/build/build_result.dart';
import 'package:build_runner/src/build/build_series.dart';
import 'package:build_runner/src/build/build_state/build_step_result.dart';
import 'package:build_runner/src/build/build_state/glob_id.dart';
import 'package:build_runner/src/commands/watch/asset_change.dart';
import 'package:watcher/watcher.dart' show ChangeType;

/// Returns the asset IDs from [changes] that [series] accepts for an
/// incremental build, or `null` if the worker state must be dropped.
///
/// `build_runner` 2.15.1–2.16.0 calls `readerWriter.delete` on deleted
/// sources inside `BuildPlan._createIncremental`, which throws
/// `InvalidOutputException` when a deleted file belongs to a dependency
/// package rather than [root]. Dropping the worker state avoids that crash.
Future<Set<AssetId>?> filterAcceptedChanges(
  BuildSeries series,
  List<AssetChange> changes, {
  required String root,
}) async {
  if (changes.any((c) => c.type == ChangeType.REMOVE && c.id.package != root)) {
    return null;
  }
  final filtered = await series.filterChanges(changes, <AssetId>{});
  return {for (final c in filtered) c.id};
}

/// Returns every glob evaluated during the build that produced [result].
Iterable<GlobId> evaluatedGlobs(BuildResult result) => {
  for (final step
      in result.buildState?.actualStepResults ?? const <BuildStepResult>[])
    ...step.globsEvaluated,
};

/// Returns every asset ID read or matched during the build that produced [result].
Iterable<AssetId> readOrMatchedAssets(BuildResult result) {
  final buildState = result.buildState;
  if (buildState == null) return const [];
  return {
    for (final id in buildState.sources)
      if (!buildState.isUnreadSource(id)) id,
    for (final step in buildState.actualStepResults) ...step.inputs,
    for (final globId in evaluatedGlobs(result))
      ...?buildState.globResultFor(globId)?.results,
  };
}
