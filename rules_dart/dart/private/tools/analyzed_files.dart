/// Which files of a staged project the analysis reports on, as the SDK's
/// `dart analyze` decides it in the workspace the project is staged from.
///
/// The rule, from the analysis server of Dart 3.13 and 3.14:
///
/// 1. A pattern of `analyzer: exclude:` is relative to the directory of the
///    options file that governs, also when it arrives through an `include:`.
///    A leading `**/` stands for one directory or more before Dart 3.14, whose
///    `package:glob` lets it stand for none.
/// 2. The server walks the directories from the top. It does not look into
///    one that a pattern matches or whose name starts with a `.`, so an
///    options file there is not read. The Dart files it finds that no pattern
///    matches are the ones it analyzes.
/// 3. A Dart file is analyzed with the whole library it belongs to. The
///    diagnostics of every file of that library are reported, whatever their
///    severity, unless a pattern matches the file's own path or a directory
///    above it is hidden. So `lib/gen/**` keeps a part in `lib/gen` quiet, and
///    `lib/gen` does not if its library is elsewhere.
///
/// One case is left out: a file reached only through a `part of` that names
/// its library, when the two are files of different targets. The analyzer finds
/// such a library among the files it has read, and the aspect reads those of
/// one target.
///
/// The pinned `package:analyzer` is newer than these SDKs and takes an
/// included pattern relative to the file that declares it. Its context locator
/// skips directories and maps options files by that, so both are done again
/// here.
library;

import 'package:analyzer/file_system/file_system.dart';
import 'package:analyzer/src/analysis_options/analysis_options.dart'
    show AnalysisOptionsExcludePattern, AnalysisOptionsImpl;
import 'package:analyzer/src/analysis_options/analysis_options_parser.dart'
    show AnalysisOptionsParseSession;
import 'package:analyzer/src/dart/analysis/analysis_options_map.dart'
    show AnalysisOptionsMap;
import 'package:analyzer/src/dart/analysis/context_root.dart' show LocatedGlob;
import 'package:analyzer/src/dart/analysis/driver_based_analysis_context.dart';
import 'package:analyzer/src/dart/analysis/file_state.dart'
    show FileKind, FileState, PartOfNameFileKind, PartOfUriKnownFileKind;
import 'package:glob/glob.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart' show Version;

const _optionsBasename = 'analysis_options.yaml';

/// The first Dart SDK whose `package:glob` is 2.2.0, as the pinned one is.
final _zeroDirectoriesSince = Version(3, 14, 0);

/// A `**/` that glob 2.2.0 lets match no directory.
final _leadingDoubleStar = RegExp(r'(^|[/{,])\*\*/');

/// The files [context] reports on, whose root is the staged [project].
final class AnalyzedFiles {
  AnalyzedFiles(this.project, this.context);

  final String project;
  final DriverBasedAnalysisContext context;

  /// The user's patterns.
  final List<LocatedGlob> _patterns = [];

  /// Whether the `**/` of a pattern matches no directory as well.
  late final bool _zeroDirectories =
      (context.driver.sourceFactory.dartSdk?.languageVersion ??
          _zeroDirectoriesSince) >=
      _zeroDirectoriesSince;

  /// Whether the analyzer looks into a directory, by its path. The staged
  /// `src` is the workspace, where the walk starts.
  final Map<String, bool> _entered = {};

  /// The paths the staging excludes: what is there to resolve against only. A
  /// directory stands for all that is in it.
  final Set<String> _staged = {};
  final Map<String, bool> _inStaged = {};

  /// Whether [among] kept a file or left one out for the library it belongs
  /// to, so that an edit of a Dart file can change the answer.
  bool get dependsOnLibraries => _dependsOnLibraries;
  bool _dependsOnLibraries = false;

  /// Reads the options files above [paths] that the analyzer reads, and takes
  /// back what the locator took from others.
  ///
  /// Must come before the driver knows any file of the project: it keeps the
  /// options of each.
  void readOptions(Iterable<String> paths) {
    final ResourceProvider resources = context.resourceProvider;
    final AnalysisOptionsMap options = context.driver.analysisOptionsMap;
    final mapped = <String>{for (final f in options.folders) f.path};
    final above = <String>{};
    for (final path in paths) {
      String directory = p.dirname(path);
      while (p.isWithin(project, directory) && above.add(directory)) {
        directory = p.dirname(directory);
      }
    }
    final List<String> directories = {
      ...above,
      for (final directory in mapped)
        if (p.isWithin(project, directory)) directory,
    }.toList()..sort();

    _staged.clear();
    final File top = resources.getFile(p.join(project, _optionsBasename));
    if (mapped.contains(project)) {
      for (final AnalysisOptionsExcludePattern e
          in options[top].excludePatterns2) {
        _staged.add(p.normalize(p.join(project, e.pattern)));
      }
    }

    // A path sorts before those below it, so what a directory's options
    // exclude is known when its subdirectories are asked for.
    _patterns.clear();
    _startWalk();
    for (final directory in directories) {
      final File file = resources.getFile(p.join(directory, _optionsBasename));
      final bool isMapped = mapped.contains(directory);
      if (!_enters(directory)) {
        if (isMapped) {
          options[file.parent] =
              options[resources.getFile(
                p.join(p.dirname(directory), _optionsBasename),
              )];
        }
        continue;
      }
      if (!isMapped) {
        if (!file.exists) continue;
        options[file.parent] = AnalysisOptionsParseSession()
            .parse(
              sourceFactory: context.driver.sourceFactory,
              contextRoot: resources.getFolder(project),
              file: file,
            )
            .analysisOptions;
      }
      _addPatterns(options[file], file.parent);
    }
    // The walk for files starts when all patterns are known.
    _startWalk();
  }

  /// The files among [paths], Dart and options files of the project, that are
  /// reported on, sorted.
  List<String> among(Iterable<String> paths) {
    final reported = <String>[];
    final inLibraryOnly = <String>[];
    for (final path in paths) {
      if (_isStaged(path)) continue;
      if (_finds(path)) {
        reported.add(path);
      } else if (path.endsWith('.dart') && !_matches(path) && !_hidden(path)) {
        inLibraryOnly.add(path);
      }
    }
    _dependsOnLibraries = inLibraryOnly.isNotEmpty;
    if (inLibraryOnly.isNotEmpty) {
      final found = <String>{
        for (final path in reported)
          if (path.endsWith('.dart')) path,
      };
      // As the driver does: it reads the files it is given, then looks for the
      // library of each. A `part of` by name finds only what was read before.
      found.forEach(context.driver.fsState.getFileForPath);
      final analyzed = <String>{
        for (final path in found)
          for (final FileState file in _analyzedWith(path)) file.path,
      };
      for (final path in inLibraryOnly) {
        if (analyzed.contains(path) || _isFoundByOthers(path, found)) {
          reported.add(path);
        }
      }
    }
    return reported..sort();
  }

  /// Whether [path] is reported on whatever library it belongs to.
  bool finds(String path) => !_isStaged(path) && _finds(path);

  bool _finds(String path) =>
      p.isWithin(project, path) &&
      _enters(p.dirname(path)) &&
      !p.basename(path).startsWith('.') &&
      !_matches(path);

  void _startWalk() => _entered
    ..clear()
    ..[project] = true
    ..[p.join(project, 'src')] = true;

  bool _enters(String directory) => _entered[directory] ??=
      _enters(p.dirname(directory)) &&
      !p.basename(directory).startsWith('.') &&
      !_matches(directory);

  bool _matches(String path) => _patterns.any((g) => g.matches(path));

  bool _hidden(String path) =>
      p.split(p.relative(path, from: project)).any((s) => s.startsWith('.'));

  bool _isStaged(String path) =>
      _staged.contains(path) ||
      (p.isWithin(project, path) &&
          (_inStaged[p.dirname(path)] ??= _isStaged(p.dirname(path))));

  /// The files of the library that the driver analyzes [path] as a part of, or
  /// as if it were one.
  List<FileState> _analyzedWith(String path) {
    final FileKind kind = context.driver.fsState.getFileForPath(path).kind;
    return (kind.library ?? kind.asLibrary).files;
  }

  /// Whether [path] is analyzed with a file that the walk finds in the
  /// workspace and that is not one of [found], whose libraries are known.
  bool _isFoundByOthers(String path, Set<String> found) {
    final others = <String>{
      for (final FileState file in _analyzedWith(path)) file.path,
    };
    // A container above need not be in the same library: a relative URI that
    // leaves `lib` names no file, and cuts the chain.
    FileKind kind = context.driver.fsState.getFileForPath(path).kind;
    while (kind is PartOfUriKnownFileKind && others.add(kind.uriFile.path)) {
      kind = kind.uriFile.kind;
    }
    return others.any(
      (other) =>
          !found.contains(other) &&
          _finds(other) &&
          context.driver.fsState.getFileForPath(other).kind
              is! PartOfNameFileKind &&
          _analyzedWith(other).any((file) => file.path == path),
    );
  }

  void _addPatterns(AnalysisOptionsImpl options, Folder directory) {
    for (final AnalysisOptionsExcludePattern exclude
        in options.excludePatterns2) {
      final List<String> parts = p.posix.split(
        _zeroDirectories
            ? exclude.pattern
            : exclude.pattern.replaceAllMapped(
                _leadingDoubleStar,
                (match) => '${match[1]}*/**/',
              ),
      );
      for (final List<String> glob in [
        parts,
        // `dir/**` matches `dir` as well, as in the analyzer's own locator.
        if (parts.length > 1 && parts.last == '**')
          parts.sublist(0, parts.length - 1),
      ]) {
        _patterns.add(
          LocatedGlob(
            directory,
            Glob(
              p.posix.joinAll(glob),
              context: context.resourceProvider.pathContext,
            ),
          ),
        );
      }
    }
  }
}
