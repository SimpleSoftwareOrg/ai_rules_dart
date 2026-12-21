/// Minimal stand-in for `package:flutter_test`, for the golden comparator's
/// unit tests in the root workspace.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

/// The comparator interface `matchesGoldenFile` drives.
abstract class GoldenFileComparator {
  /// Creates a comparator.
  const GoldenFileComparator();

  /// Compares [imageBytes] with the golden at [golden].
  Future<bool> compare(Uint8List imageBytes, Uri golden);

  /// Replaces the golden at [golden] with [imageBytes].
  Future<void> update(Uri golden, Uint8List imageBytes);

  /// Returns the URI [key] resolves to for [version].
  Uri getTestUri(Uri key, int? version) => key;
}

/// A [GoldenFileComparator] that resolves keys against [basedir].
class LocalFileComparator extends GoldenFileComparator {
  /// Creates a comparator rooted at [testFile]'s directory.
  LocalFileComparator(Uri testFile) : basedir = testFile.resolve('.');

  /// The directory golden keys resolve against.
  final Uri basedir;

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async => false;

  @override
  Future<void> update(Uri golden, Uint8List imageBytes) async {
    final target = File.fromUri(basedir.resolveUri(golden));
    await target.parent.create(recursive: true);
    await target.writeAsBytes(imageBytes, flush: true);
  }

  /// Formats a failure message for [result].
  Future<String> generateFailureOutput(
    ComparisonResult result,
    Uri golden,
    Uri basedir, {
    String key = '',
  }) async => 'Golden "$golden": ${result.error}';

  /// Returns the diff file [failure] writes under [basedir].
  File getFailureFile(String failure, Uri golden, Uri basedir) => File.fromUri(
    basedir.resolve('failures/${golden.pathSegments.last}_$failure.png'),
  );
}

/// The outcome a comparison failure message describes.
class ComparisonResult {
  /// Creates a result with [error].
  ComparisonResult({this.error});

  /// The failure text, if any.
  final String? error;
}

/// The placeholder installed before a suite bootstraps its comparator.
class TrivialComparator extends GoldenFileComparator {
  /// Creates the placeholder comparator.
  const TrivialComparator();

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async => true;

  @override
  Future<void> update(Uri golden, Uint8List imageBytes) =>
      throw StateError('goldenFileComparator has not been initialized');
}

/// The active golden comparator.
GoldenFileComparator goldenFileComparator = const TrivialComparator();

/// Whether golden assertions update files instead of comparing against them.
bool autoUpdateGoldenFiles = false;

final List<FutureOr<dynamic> Function()> _setUps =
    <FutureOr<dynamic> Function()>[];

/// Records a setUp callback for the fixture to run.
void setUp(FutureOr<dynamic> Function() body) {
  _setUps.add(body);
}

/// Removes and returns the registered setUp callbacks.
List<FutureOr<dynamic> Function()> takeSetUps() {
  final result = List<FutureOr<dynamic> Function()>.of(_setUps);
  _setUps.clear();
  return result;
}
