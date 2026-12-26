// The C compiler a hook's input names, kept apart from `hook_runner.dart` (on
// `package:code_assets` alone) so that a test builds the input a hook gets
// for each target OS.

import 'dart:io';

import 'package:code_assets/code_assets.dart';

final RegExp _execSingleQuoted = RegExp("exec '([^']+)'");

bool _looksLikeZigWrapperPath(String path) =>
    path.contains('zig-wrapper') || path.contains('hermetic_cc_toolchain');

bool _symlinkTargetsZigWrapper(String path) {
  try {
    final link = Link(path);
    return link.existsSync() && _looksLikeZigWrapperPath(link.targetSync());
  } on FileSystemException {
    return false;
  }
}

/// The cache directory `hermetic_cc_toolchain`'s `zig-wrapper` falls back to
/// inside a Bazel action when `HOME` and `HERMETIC_CC_TOOLCHAIN_CACHE_PREFIX`
/// are unset, or null on hosts without a POSIX sandbox cache default.
String? get defaultSandboxZigCacheDir {
  if (Platform.isLinux) return '/tmp/zig-cache';
  if (Platform.isMacOS) return '/var/tmp/zig-cache';
  return null;
}

/// Whether [cc] points to `hermetic_cc_toolchain`'s `zig-wrapper` (directly,
/// via symlink, or through `build_hooks.bzl`'s generated `clang` wrapper).
bool isZigWrapperCompiler(String? cc) {
  if (cc == null || cc.isEmpty) return false;
  if (_looksLikeZigWrapperPath(cc)) return true;
  if (_symlinkTargetsZigWrapper(cc)) return true;
  try {
    final file = File(cc);
    if (!file.existsSync() || file.lengthSync() > 8192) return false;
    final String text = file.readAsStringSync();
    if (!text.startsWith('#!')) return false;
    if (_looksLikeZigWrapperPath(text)) return true;
    for (final RegExpMatch match in _execSingleQuoted.allMatches(text)) {
      if (_symlinkTargetsZigWrapper(match.group(1)!)) return true;
    }
  } on FileSystemException {
    return false;
  } on FormatException {
    return false;
  }
  return false;
}

/// Returns a one-line hint for stderr when a build hook ran
/// `hermetic_cc_toolchain`'s zig wrapper without a persistent cache outside
/// the sandbox, or null otherwise.
String? zigCacheHint({
  required String? cc,
  required Map<String, String> environment,
  required bool createdSandboxCache,
}) {
  if (!createdSandboxCache) return null;
  final String? prefix = environment['HERMETIC_CC_TOOLCHAIN_CACHE_PREFIX'];
  if (prefix != null && prefix.isNotEmpty) return null;
  if (!isZigWrapperCompiler(cc)) return null;
  return 'hint: hermetic_cc_toolchain (zig) rebuilt its cache in the '
      'sandbox; set common --repo_env=HERMETIC_CC_TOOLCHAIN_CACHE_PREFIX and '
      'build --sandbox_writable_path (see rules_dart pub "Build hooks" docs).';
}

/// The `c_compiler` of a hook's input, or null when Bazel resolved no C
/// toolchain ([cc] null).
///
/// For a Windows target `package:code_assets` requires a `windows` part, and
/// `package:native_toolchain_c` runs its [developerPrompt] script once to
/// get the environment (`INCLUDE`, `LIB`, `PATH`) of every MSVC call. Without
/// one it runs the `vcvars` script of the Visual Studio [cc] belongs to.
/// [absolute] makes Bazel's exec-root-relative paths absolute.
CCompilerConfig? cCompilerConfig({
  required OS targetOS,
  required String? cc,
  required String? ld,
  required String? ar,
  required String? developerPrompt,
  required String Function(String) absolute,
}) {
  if (cc == null) return null;
  return CCompilerConfig(
    compiler: Uri.file(absolute(cc)),
    linker: Uri.file(absolute(ld!)),
    archiver: Uri.file(absolute(ar!)),
    windows: targetOS != OS.windows
        ? null
        : WindowsCCompilerConfig(
            developerCommandPrompt: developerPrompt == null
                ? null
                : DeveloperCommandPrompt(
                    script: Uri.file(absolute(developerPrompt)),
                    arguments: const [],
                  ),
          ),
  );
}
