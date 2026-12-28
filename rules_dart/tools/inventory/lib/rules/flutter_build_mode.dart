/// `flutter-build-mode`: Starlark that reads Bazel's compilation mode itself
/// instead of asking for Flutter's build mode.
library;

import 'package:inventory/finding.dart';
import 'package:inventory/source_tree.dart';
import 'package:inventory/starlark.dart';

/// The rule's name in debt files and allow comments.
const String flutterBuildModeRule = 'flutter-build-mode';

/// The usual ways to read the mode: `ctx.var`, a `config_setting`, a
/// transition's settings under any name, and a constant that names the option.
/// A transition that only sets the option, or lists it among its inputs and
/// outputs, is no reader. Not seen: the option inside a list or dict constant,
/// `$(COMPILATION_MODE)`, `ctx.fragments.cpp.compilation_mode()`, a
/// configuration's name in a path, and an attribute that decides a mode.
final RegExp _reader = RegExp(
  '"COMPILATION_MODE"'
  r'|"compilation_mode"\s*:'
  r'|\w(?:\[|\.get\()\s*"//command_line_option:compilation_mode"(?!\s*\]\s*=[^=])'
  r'|=\s*"//command_line_option:compilation_mode"',
);

/// Every such read in the Starlark files under [dir] that [isProduction]
/// accepts.
///
/// `flutter/private/build_mode.bzl` decides the mode for the engine, the
/// compilers, the runner and the packers. A rule that looks at `-c` itself
/// can disagree with it, and then a debug engine gets AOT code. A site that
/// means Bazel's mode and not Flutter's carries
/// `# lint-allow: flutter-build-mode <reason>` on its line or the line above.
List<Finding> checkFlutterBuildMode(
  SourceTree tree,
  bool Function(String path) isProduction, {
  required String dir,
}) {
  final findings = <Finding>[];
  for (final String path in tree.paths) {
    if (!path.startsWith('$dir/') ||
        !(path.endsWith('.bzl') || path.endsWith('.bazel')) ||
        !isProduction(path)) {
      continue;
    }
    final String text = tree.read(path);
    final lines = Lines(text);
    for (final RegExpMatch m in _reader.allMatches(
      blank(text, blankStrings: false),
    )) {
      final Finding? finding = findingAt(
        rule: flutterBuildModeRule,
        file: path,
        lines: lines,
        offset: m.start,
        message:
            "Bazel's compilation mode read directly; ask flutter_build_mode "
            'or is_debug_build, select on //flutter/private:dbg, or allow it '
            'with a reason',
      );
      if (finding != null) findings.add(finding);
    }
  }
  return findings;
}
