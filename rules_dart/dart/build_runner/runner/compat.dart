/// Compatibility helpers for `build_runner` 2.16.1 and later.
library;

// ignore_for_file: implementation_imports
import 'package:build/build.dart';
import 'package:build_runner/src/build/build_result.dart';
import 'package:build_runner/src/build/build_series.dart';
import 'package:build_runner/src/build/build_state/glob_id.dart';
import 'package:build_runner/src/commands/watch/asset_change.dart';

/// Returns the asset IDs from [changes] that [series] accepts for an
/// incremental build, or `null` if the worker state must be dropped.
Future<Set<AssetId>?> filterAcceptedChanges(
  BuildSeries series,
  List<AssetChange> changes, {
  required String root,
}) async {
  final filtered = await series.filterChanges(changes);
  return {for (final c in filtered.accepted) c.id};
}

/// Returns every glob evaluated during the build that produced [result].
Iterable<GlobId> evaluatedGlobs(BuildResult result) =>
    result.buildState?.incremental.globResults.keys ?? const [];

/// Returns every asset ID read or matched during the build that produced [result].
Iterable<AssetId> readOrMatchedAssets(BuildResult result) {
  final buildState = result.buildState;
  if (buildState == null) return const [];
  return {
    ...buildState.incremental.digests.keys,
    for (final glob in buildState.incremental.globResults.values)
      ...glob.results,
  };
}
