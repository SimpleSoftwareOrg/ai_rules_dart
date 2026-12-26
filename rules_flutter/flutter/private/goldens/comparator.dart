// Golden-file comparator for tests run by the `flutter_test` rule.
//
// Flutter installs `TrivialComparator` as a sentinel meaning "no tool has
// bootstrapped this test": its `compare()` prints "Golden file comparison
// requested ...; skipping..." and returns true unconditionally. Without a real
// comparator installed, every golden assertion passes while comparing
// nothing.
//
// `flutter test` never leaves it in place. The tool writes a bootstrap and
// installs the real comparator there — `flutter_tools`'
// `test/flutter_platform.dart` emits, inside the `RemoteListener.start`
// callback and only when the suite depends on `package:flutter_test`:
//
//     goldenFileComparator = LocalFileComparator(Uri.parse('$testUrl'));
//     autoUpdateGoldenFiles = $updateGoldens;
//
// `flutter_test` generates its own bootstrap, so the same two lines go in at
// the same point — see `make_bootstrap_content` in
// `flutter/private/flutter_test.bzl`. `flutter_test_config.dart` is upstream's
// *user override* hook, applied after the tool has installed a default; it is
// not the install mechanism, and using it as one would leave the silent skip
// as the default for anyone who forgot to wire it.
//
// Three things differ under Bazel, and this subclass is exactly those three:
//
//   1. **Diffs must land in the undeclared-outputs dir.** A sandboxed test's
//      working tree is deleted when it exits, so upstream's
//      `<basedir>/failures/` is gone before anyone can look. Bazel archives
//      `TEST_UNDECLARED_OUTPUTS_DIR` to `bazel-testlogs/<target>/test.outputs/`
//      instead, so the bytes go there and the "Failure feedback can be found
//      at" hint names that path rather than the dead sandbox one.
//   2. **`update()` must reach the source tree.** A test action cannot write
//      to it, so regeneration is a `bazel run` and the destination comes from
//      `BUILD_WORKSPACE_DIRECTORY`, which only `bazel run` sets. In update
//      mode the comparator's root is the test file in the source tree, so a
//      custom comparator built from the existing comparator's `basedir` also
//      writes there.
//   3. **Update mode arrives by environment, not by codegen.** Upstream bakes
//      `autoUpdateGoldenFiles = true` into a bootstrap it regenerates per run;
//      here the bootstrap is a build artifact shared by every run of the
//      target, so the flag has to cross the process boundary at runtime.
//
// Everything else — the basedir convention, the "non-existent file" failure,
// the four diff PNGs, the pixel-percentage message — is inherited unchanged,
// so `matchesGoldenFile('goldens/x.png')` means the same thing it means under
// `flutter test`.
//
// Imports only `package:flutter_test` and `dart:*`. Staged next to the
// generated bootstrap by `flutter_test` and imported from it by basename.

// The constructor's public parameter names differ from the private fields.
// ignore_for_file: prefer_initializing_formals

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

/// The workspace root when [installBazelGoldenFileComparator] enabled update
/// mode, or null otherwise.
Uri? _sourceTreeRoot;

/// Whether this run regenerates goldens instead of comparing against them.
bool _updateMode = false;

/// Whether the update-mode comparator check has already reported.
bool _warnedAboutComparator = false;

/// Where the update-mode comparator check writes its warning.
IOSink _warningSink = stderr;

/// Installs the comparator, and sets `autoUpdateGoldenFiles` from the
/// environment.
///
/// Called from the generated bootstrap inside `RemoteListener.start`, which is
/// where `flutter test` installs its own — before the user's `main` registers
/// any test, and before a `flutter_test_config.dart`-style hook would run, so
/// a test that replaces `goldenFileComparator` itself still wins.
///
/// [environment] and [log] are the process environment and warning sink;
/// production callers omit them. [testPathOverride] and [testFileOverride]
/// re-root the comparator for a specific member file of a `flutter_test_group`,
/// and [failureSubdir] puts its diff images under a per-file subdirectory of
/// `failures/` so identically named goldens do not overwrite each other.
void installBazelGoldenFileComparator({
  Map<String, String>? environment,
  IOSink? log,
  String? testPathOverride,
  String? testFileOverride,
  String? failureSubdir,
}) {
  final Map<String, String> env = environment ?? Platform.environment;
  _warningSink = log ?? stderr;
  _warnedAboutComparator = false;

  final String? testPath = testPathOverride ?? env['FLUTTER_TEST_PATH'];
  if (testPath == null || testPath.isEmpty) {
    throw StateError(
      'flutter_test: FLUTTER_TEST_PATH is not set, so the golden comparator '
      'cannot name the test file in the source tree. The rule always sets '
      'it; this means the test was launched by something other than the '
      'flutter_test runner.',
    );
  }

  final bool update =
      testPathOverride == null && env['FLUTTER_TEST_UPDATE_GOLDENS'] == '1';
  final Uri? workspace = update ? _workspaceUri(env) : null;
  final Uri? sourceTestFile = workspace == null
      ? null
      : _sourceTestFile(workspace, testPath);
  _updateMode = update;
  _sourceTreeRoot = workspace;

  final Uri root;
  if (sourceTestFile != null) {
    root = sourceTestFile;
  } else {
    final String? testFile = testFileOverride ?? env['FLUTTER_TEST_FILE'];
    if (testFile == null || testFile.isEmpty) {
      throw StateError(
        'flutter_test: FLUTTER_TEST_FILE is not set, so the golden comparator '
        'has no test file to root itself at. The flutter_test runner always '
        'sets it; this means the test was launched by something else.',
      );
    }
    root = Uri.file(testFile);
  }

  goldenFileComparator = BazelGoldenFileComparator(
    // `FLUTTER_TEST_FILE` is the test file's absolute path in runfiles (the
    // tester runs in the project's directory, so `Uri.base` is not where
    // `FLUTTER_TEST_PATH` is relative to), and `LocalFileComparator` roots
    // goldens at its *directory*, as `flutter test`'s absolute test URI does.
    // That is upstream's whole convention: `matchesGoldenFile('goldens/x.png')`
    // reads `<dir of the test file>/goldens/x.png`.
    //
    // In update mode the root is instead the test file in the source tree: no
    // old image is read, and a custom comparator that derives its own root
    // from this one's `basedir` then writes into the source tree too.
    //
    // Under the sandbox that directory holds only what the target declared, so
    // a golden that exists in the source tree but was never added to `data`
    // fails as "non-existent" rather than being read behind Bazel's back. That
    // is the property that keeps a cached result honest, and it is why no
    // "find the workspace and read from there" shortcut belongs here.
    root,
    outputsDir: _dirUri(env['TEST_UNDECLARED_OUTPUTS_DIR']),
    failureHintDir: _failureHintDir(env['TEST_TARGET']),
    updateDir: sourceTestFile?.resolve('.'),
    failureSubdir: failureSubdir,
  );
  autoUpdateGoldenFiles = update;
}

/// Registers the update-mode check that the active comparator writes into the
/// source tree.
///
/// Called by the generated bootstrap after the test file has loaded, so its
/// `setUp` runs after the test's own root `setUp` and before each case.
void installGoldenFileComparatorCheck() {
  if (!_updateMode) return;
  setUp(_checkGoldenFileComparator);
}

/// Reports once when update mode's active comparator writes outside the source
/// tree, where the update would silently change nothing there.
void _checkGoldenFileComparator() {
  if (!_updateMode || _warnedAboutComparator) return;
  final Uri? sourceTree = _sourceTreeRoot;
  if (sourceTree == null) return;

  final GoldenFileComparator comparator = goldenFileComparator;
  final String destination;
  if (comparator is LocalFileComparator) {
    if (_isWithinSourceTree(comparator.basedir, sourceTree)) return;
    destination = _displayPath(comparator.basedir);
  } else {
    destination = 'a location of its own';
  }
  _warnedAboutComparator = true;
  _warningSink.writeln(
    'flutter_test: ${comparator.runtimeType} writes goldens to $destination, '
    'not to the source tree.\n'
    'Build it from the `basedir` of the existing goldenFileComparator.',
  );
}

/// Whether [basedir] names the source tree root or a directory below it.
bool _isWithinSourceTree(Uri basedir, Uri sourceTree) {
  final String? dir = _canonicalFileUri(basedir);
  final String? root = _canonicalFileUri(sourceTree);
  if (dir == null || root == null) return false;
  return dir == root || dir.startsWith(root.endsWith('/') ? root : '$root/');
}

/// A file URI's path with `.`/`..` resolved and Windows spelling normalized,
/// or null for a non-file URI.
String? _canonicalFileUri(Uri uri) {
  final Uri resolved = uri.isAbsolute
      ? uri
      : Directory.current.uri.resolveUri(uri);
  if ((resolved.scheme.isNotEmpty && resolved.scheme != 'file') ||
      resolved.hasQuery ||
      resolved.hasFragment) {
    return null;
  }
  return _canonicalPath(
    resolved.normalizePath().toFilePath(windows: Platform.isWindows),
  );
}

/// Normalizes a filesystem path for comparison, including Windows separators,
/// drive letters and case.
String _canonicalPath(String path) {
  String normalized = path.replaceAll(RegExp(r'\\'), '/');
  var prefix = '';
  if (RegExp('^[A-Za-z]:').hasMatch(normalized)) {
    prefix = normalized.substring(0, 2);
    normalized = normalized.substring(2);
  }
  if (!normalized.startsWith('/')) normalized = '/$normalized';
  final parts = <String>[];
  for (final String part in normalized.split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (parts.isNotEmpty) parts.removeLast();
    } else {
      parts.add(part);
    }
  }
  var canonical = '$prefix/${parts.join('/')}';
  if (prefix.isEmpty && parts.isEmpty) canonical = '/';
  if (Platform.isWindows) canonical = canonical.toLowerCase();
  return canonical;
}

/// [basedir] as text for the update-mode warning.
String _displayPath(Uri basedir) {
  if ((basedir.scheme.isNotEmpty && basedir.scheme != 'file') ||
      basedir.hasQuery ||
      basedir.hasFragment) {
    return basedir.toString();
  }
  return basedir.toFilePath(windows: Platform.isWindows);
}

/// `TEST_TARGET` (`//pkg:name`) as `bazel-testlogs/pkg/name/test.outputs/`.
///
/// Display only: it is the path a developer types after the run, once Bazel
/// has archived the undeclared outputs out of the sandbox. Null when
/// `TEST_TARGET` is unset — `bazel run` on a test target is not obliged to set
/// it — in which case the hint falls back to the real directory.
Uri? _failureHintDir(String? testTarget) {
  if (testTarget == null || testTarget.isEmpty) return null;
  final String label = testTarget.startsWith('//')
      ? testTarget.substring(2)
      : testTarget;
  final Iterable<String> segments = label
      .split(':')
      .where(
        (s) => s.isNotEmpty,
      );
  if (segments.isEmpty) return null;
  return Uri.parse('bazel-testlogs/${segments.join('/')}/test.outputs/');
}

/// A directory path from the environment as a directory `Uri`, or null.
///
/// `Directory.uri` is what makes this platform-correct: it appends the
/// trailing slash `Uri.resolve` needs and turns a Windows `C:\x` into
/// `file:///C:/x/`, so every join below is plain URI arithmetic.
Uri? _dirUri(String? path) {
  if (path == null || path.isEmpty) return null;
  return Directory(path).uri;
}

/// The workspace root as a directory URI when regenerating goldens.
Uri _workspaceUri(Map<String, String> env) {
  final String? workspace = env['BUILD_WORKSPACE_DIRECTORY'];
  if (workspace == null || workspace.isEmpty) {
    throw StateError(
      'flutter_test: golden update was requested but BUILD_WORKSPACE_DIRECTORY '
      'is not set, so there is no source tree to write to. Regenerate goldens '
      'with `bazel run //<pkg>:<target> -- --update-goldens`.',
    );
  }
  return Directory(workspace).uri;
}

/// The test file in the *source* tree, the comparator's root in update mode.
Uri _sourceTestFile(Uri workspace, String testPath) {
  if (testPath.startsWith('../')) {
    throw StateError(
      'flutter_test: cannot update goldens for a test in an external '
      'repository ($testPath). Its sources are not in this workspace, so '
      'there is nowhere here to write them.',
    );
  }
  return workspace.resolve(testPath);
}

/// `LocalFileComparator` with Bazel's three differences and nothing else.
///
/// Deliberately a subclass rather than a reimplementation: `compare()`'s
/// decode-and-diff logic, the "non-existent file" failure, and the message
/// format all stay upstream's, so a Flutter developer reads the same output
/// here that they read from `flutter test`.
class BazelGoldenFileComparator extends LocalFileComparator {
  /// Creates a comparator rooted at [testFile]'s directory in runfiles.
  ///
  /// [outputsDir] is `TEST_UNDECLARED_OUTPUTS_DIR`, where diff PNGs are
  /// written; [failureHintDir] is the archived location to *name* in the
  /// failure message; [updateDir] is the source-tree directory `update()`
  /// writes to, and null when not regenerating. All three fall back to
  /// upstream's behaviour when null.
  BazelGoldenFileComparator(
    super.testFile, {
    Uri? outputsDir,
    Uri? failureHintDir,
    Uri? updateDir,
    String? failureSubdir,
  }) : _outputsDir = outputsDir,
       _failureHintDir = failureHintDir,
       _updateDir = updateDir,
       _failureSubdir = failureSubdir;

  final Uri? _outputsDir;
  final Uri? _failureHintDir;
  final Uri? _updateDir;
  final String? _failureSubdir;

  /// Redirects the failure *message* to the archived output location.
  ///
  /// `generateFailureOutput` uses its `basedir` argument for exactly two
  /// things: the "Failure feedback can be found at ..." hint, and the argument
  /// it hands `getFailureFile`. `getFailureFile` is overridden below to ignore
  /// it, so passing the display path here changes only the text — which is the
  /// point. Left as the real basedir when there is no undeclared-outputs dir
  /// to redirect to, because then upstream's answer is already right.
  @override
  Future<String> generateFailureOutput(
    ComparisonResult result,
    Uri golden,
    Uri basedir, {
    String key = '',
  }) => super.generateFailureOutput(
    result,
    golden,
    _outputsDir == null ? basedir : (_failureHintDir ?? _outputsDir),
    key: key,
  );

  /// Writes diff PNGs under `TEST_UNDECLARED_OUTPUTS_DIR/failures/`.
  ///
  /// Bazel archives that directory to `bazel-testlogs/<target>/test.outputs/`
  /// after the test exits. Upstream's default — `<basedir>/failures/` — is
  /// inside the sandbox, which is deleted before anyone can read it.
  @override
  File getFailureFile(String failure, Uri golden, Uri basedir) {
    final Uri? outputs = _outputsDir;
    if (outputs == null) return super.getFailureFile(failure, golden, basedir);
    final String name = golden.pathSegments.last;
    final int dot = name.lastIndexOf('.');
    final String stem = dot < 0 ? name : name.substring(0, dot);
    final String? subdir = _failureSubdir;
    final prefix = (subdir == null || subdir.isEmpty)
        ? 'failures/'
        : 'failures/${subdir.endsWith('/') ? subdir : '$subdir/'}';
    return File.fromUri(outputs.resolve('$prefix${stem}_$failure.png'));
  }

  /// Writes a regenerated golden into the source tree.
  ///
  /// Reached only when `autoUpdateGoldenFiles` is set, which only
  /// `--update-goldens` under `bazel run` does. `LocalFileComparator.update`
  /// would write into runfiles, where the file is an input Bazel replaces on
  /// the next build — the update would appear to work and change nothing.
  @override
  Future<void> update(Uri golden, Uint8List imageBytes) async {
    final Uri? dir = _updateDir;
    if (dir == null) {
      throw StateError(
        'flutter_test: a golden update reached the comparator without an '
        'update destination. Regenerate goldens with '
        '`bazel run //<pkg>:<target> -- --update-goldens`.',
      );
    }
    final target = File.fromUri(dir.resolveUri(golden));
    await target.parent.create(recursive: true);
    await target.writeAsBytes(imageBytes, flush: true);
    // Named on stderr because the run is otherwise silent about it: a golden
    // update reports as a passing test, and "which files did that rewrite" is
    // the one thing the developer needs before committing.
    stderr.writeln('flutter_test: wrote golden ${target.path}');
  }
}
