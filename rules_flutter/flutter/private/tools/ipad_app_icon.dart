/// Copies app icon sets for an iPad build, without the 76x76@1x iPad icon.
///
/// `flutter create`'s `AppIcon.appiconset` lists `Icon-App-76x76@1x.png` for
/// `idiom: ipad, size: 76x76, scale: 1x`. actool builds an iPad app with it
/// but prints a notice ("76x76@1x app icons only apply to iPad apps targeting
/// releases of iOS prior to 10.0"). rules_apple's `xctoolrunner.py` means to
/// drop that notice, but its pattern ends in three `[]` where actool prints
/// four, so it turns the notice into an error. Xcode builds the same set.
///
/// This tool writes each set's `Contents.json` without that entry and copies
/// every other file. The file the entry named is not copied: a file of a set
/// that no entry names is an "unassigned child", a warning rules_apple turns
/// into an error too. Which output files exist is fixed before the tool runs
/// (Bazel declares them), so the caller leaves out the files whose name
/// contains `76x76@1x`, and this tool fails with a clear text when the
/// `Contents.json` says otherwise.
///
/// Usage: `ipad_app_icon <src>=<dst> ...`. A `<dst>` that is `-` is a file
/// the caller left out.
library;

import 'dart:convert';
import 'dart:io';

/// Whether [image], an entry of `Contents.json`'s `images`, is the iPad
/// 76x76@1x icon that actool rejects for a current iOS.
bool isIpad76At1x(Map<String, Object?> image) =>
    image['idiom'] == 'ipad' &&
    image['size'] == '76x76' &&
    image['scale'] == '1x';

/// The result of [stripContents]: the new JSON text and the file names the
/// removed entries named.
class Stripped {
  /// Creates a result.
  Stripped(this.json, this.removedFiles);

  /// The `Contents.json` text to write.
  final String json;

  /// Files that only removed entries named.
  final Set<String> removedFiles;
}

/// Removes the iPad 76x76@1x entries from the `Contents.json` text [source].
Stripped stripContents(String source) {
  final Object? decoded = json.decode(source);
  if (decoded is! Map<String, Object?>) {
    throw const FormatException('Contents.json is not a JSON object');
  }
  final Object? images = decoded['images'];
  final kept = <Object?>[];
  final removedFiles = <String>{};
  final keptFiles = <String>{};
  if (images is List) {
    for (final Object? image in images) {
      final Object? name = image is Map<String, Object?>
          ? image['filename']
          : null;
      if (image is Map<String, Object?> && isIpad76At1x(image)) {
        if (name is String) removedFiles.add(name);
      } else {
        kept.add(image);
        if (name is String) keptFiles.add(name);
      }
    }
    decoded['images'] = kept;
  }
  removedFiles.removeAll(keptFiles);
  const encoder = JsonEncoder.withIndent('  ');
  return Stripped('${encoder.convert(decoded)}\n', removedFiles);
}

/// Runs the tool for [args]; returns the exit code.
int run(List<String> args) {
  final pairs = <(String, String)>[];
  for (final arg in args) {
    final int at = arg.lastIndexOf('=');
    if (at <= 0) {
      stderr.writeln('ipad_app_icon: expected <src>=<dst>, got "$arg"');
      return 2;
    }
    pairs.add((arg.substring(0, at), arg.substring(at + 1)));
  }
  // The set folder of each source file, and what the caller declared in it.
  final declared = <String, Map<String, String>>{};
  for (final (src, dst) in pairs) {
    final String dir = File(src).parent.path;
    declared.putIfAbsent(dir, () => {})[src.split('/').last] = dst;
  }
  for (final MapEntry(key: dir, value: files) in declared.entries) {
    final String? contents = files['Contents.json'];
    if (contents == null || contents == '-') {
      stderr.writeln('ipad_app_icon: $dir has no Contents.json');
      return 1;
    }
    final Stripped stripped;
    try {
      stripped = stripContents(File('$dir/Contents.json').readAsStringSync());
    } on FormatException catch (e) {
      stderr.writeln('ipad_app_icon: $dir/Contents.json: ${e.message}');
      return 1;
    }
    for (final MapEntry(key: name, value: dst) in files.entries) {
      final leftOut = dst == '-';
      if (leftOut && !stripped.removedFiles.contains(name)) {
        stderr.writeln(
          'ipad_app_icon: $dir/$name has 76x76@1x in its name, but '
          'Contents.json does not name it only for the iPad 76x76@1x icon. '
          'Rename the file, or remove it from the set.',
        );
        return 1;
      }
      if (!leftOut && stripped.removedFiles.contains(name)) {
        stderr.writeln(
          'ipad_app_icon: $dir/Contents.json names $name for the iPad '
          '76x76@1x icon, which actool rejects for an iPad app. Remove that '
          'entry and the file from the set, or name the file '
          'Icon-App-76x76@1x.png as flutter create does.',
        );
        return 1;
      }
      if (leftOut) continue;
      final out = File(dst)..parent.createSync(recursive: true);
      if (name == 'Contents.json') {
        out.writeAsStringSync(stripped.json);
      } else {
        out.writeAsBytesSync(File('$dir/$name').readAsBytesSync());
      }
    }
  }
  return 0;
}

void main(List<String> args) {
  exitCode = run(args);
}
