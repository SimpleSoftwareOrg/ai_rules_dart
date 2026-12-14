// Generates a `package_config.json` for one kernel module from its closure's
// package records, either through this binary or, as the module compiler does
// for every library module, through `takePackageConfig` on a worker request.
//
// A chain of N `dart_library` targets used to format N package records into a
// JSON string in Starlark once per target, then to run one process per target
// to write it. The rule now passes the transitive records as `--record`
// arguments of the module request (`args.add_all` with `map_each`, expanded at
// execution) and the module worker keeps the config in memory for the compile,
// so analysis holds only a depset reference, no extra action runs and no module
// leaves a file as long as its closure behind.
//
// The bytes match `generate_stable_package_config` in `dart/private/common.bzl`
// called with every package kept (as `kernel_package_config` calls it): one
// entry per package name (first record wins), each root named by the stable
// multi-root scheme, `languageVersion` only when the record states one, and the
// same header, indentation and trailing newline. A record is one `--record`
// argument, `name|lib_root|language_version` (empty fields stay empty), in
// closure order; the tool keeps the first of each name.
//
// This binary takes no `dart_library` dependency on purpose (like
// `kernel_link`): every `dart_library` names it as an implicit exec tool, so
// a dependency would be a cycle. It imports only `dart:` libraries.

import 'dart:io';

/// The record argument, once per package record in closure order. A worker
/// request names its records with it too; the module compiler reads the config
/// they describe at the path its `--packages-file` names.
const _recordFlag = '--record';

/// A file of the arguments that grow with the closure: its records and outlines.
const _closureFlag = '--closure-file';

/// The worker request's package config path.
const _packagesFlag = '--packages-file';

/// The worker request's multi-root URI scheme.
const _schemeFlag = '--multi-root-scheme';

/// Splits a `--record` argument into its fields.
List<String> splitRecord(String raw) {
  final List<String> parts = raw.split('|');
  final String name = parts.isNotEmpty ? parts[0] : '';
  final String libRoot = parts.length > 1 ? parts[1] : '';
  final String languageVersion = parts.length > 2
      ? parts.sublist(2).join('|')
      : '';
  return <String>[name, libRoot, languageVersion];
}

/// The stable path a URI names, as `stable_path` in `dart/private/common.bzl`.
///
/// A file from another repository has the short path `../repo/x` and lives at
/// `external/repo/x` under the exec root, where the scheme's roots look.
String stablePath(String path) {
  if (path.startsWith('../')) return 'external/${path.substring(3)}';
  return path;
}

/// One package record the config names.
typedef PackageRecord = ({String name, String libRoot, String languageVersion});

/// Parses a `--record` argument.
PackageRecord parsePackageRecord(String raw) {
  final List<String> parts = splitRecord(raw);
  return (name: parts[0], libRoot: parts[1], languageVersion: parts[2]);
}

/// Builds the `package_config.json` content for [records] under [scheme].
///
/// Keeps the first record of each package name, in order, and names every kept
/// package (the caller passes the closure with every package kept, as
/// `kernel_package_config` does). Byte-identical to
/// `generate_stable_package_config` for that input.
String buildPackageConfig(List<PackageRecord> records, String scheme) {
  if (records.isEmpty) return '{"configVersion": 2, "packages": []}\n';
  final seen = <String>{};
  final entries = <String>[];
  for (final record in records) {
    if (!seen.add(record.name)) continue;
    var languageVersion = '';
    if (record.languageVersion.isNotEmpty) {
      languageVersion = ', "languageVersion": "${record.languageVersion}"';
    }
    entries.add(
      '    {"name": "${record.name}", '
      '"rootUri": "$scheme:///${stablePath(record.libRoot)}", '
      '"packageUri": "lib/"$languageVersion}',
    );
  }
  return '{\n  "configVersion": 2,\n  "packages": [\n'
      '${entries.join(',\n')}\n  ]\n}\n';
}

/// Removes the `--record` arguments from [args] and, when there were any,
/// builds the config they describe, under the `--multi-root-scheme` the same
/// request names.
///
/// Returns the remaining arguments and the config's content (null for a
/// request without records, whose arguments are returned untouched), or null
/// with a message in [log] when records came without `--packages-file`, the
/// path they are read at, or without the scheme.
({List<String> args, String? config})? takePackageConfig(
  List<String> args,
  StringBuffer log,
) {
  final rest = <String>[];
  final records = <PackageRecord>[];
  void take(List<String> args) {
    for (var i = 0; i < args.length; i++) {
      if (args[i] == _recordFlag && i + 1 < args.length) {
        records.add(parsePackageRecord(args[++i]));
      } else {
        rest.add(args[i]);
        // The closure's own arguments are in a file, which stays named: the
        // compile says whether it counts as used.
        if (args[i] == _closureFlag && i + 1 < args.length) {
          rest.add(args[++i]);
          take(File(args[i]).readAsLinesSync());
        }
      }
    }
  }

  take(args);
  if (records.isEmpty) return (args: args, config: null);
  final int file = rest.indexOf(_packagesFlag);
  final int scheme = rest.indexOf(_schemeFlag);
  if (file < 0 ||
      scheme < 0 ||
      file + 1 >= rest.length ||
      scheme + 1 >= rest.length) {
    log.writeln(
      'module_compiler: $_recordFlag needs $_packagesFlag and $_schemeFlag.',
    );
    return null;
  }
  return (args: rest, config: buildPackageConfig(records, rest[scheme + 1]));
}

/// [takePackageConfig], with the config written to the `--packages-file`.
List<String>? materializePackageConfig(List<String> args, StringBuffer log) {
  final ({List<String> args, String? config})? taken = takePackageConfig(
    args,
    log,
  );
  if (taken == null) return null;
  if (taken.config case final String config) {
    final int file = taken.args.indexOf(_packagesFlag);
    File(taken.args[file + 1]).writeAsStringSync(config);
  }
  return taken.args;
}

/// Expands `@file` arguments, one record per line, as Bazel writes them.
List<String> expandParamFiles(List<String> args) {
  final expanded = <String>[];
  for (final arg in args) {
    if (arg.startsWith('@')) {
      final file = File(arg.substring(1));
      if (file.existsSync()) {
        expanded.addAll(file.readAsLinesSync());
        continue;
      }
    }
    expanded.add(arg);
  }
  return expanded;
}

/// Writes the config a request of `--record`, `--packages-file` and
/// `--multi-root-scheme` arguments describes, as the module compiler does.
void main(List<String> argv) {
  final List<String> args = expandParamFiles(argv);
  final log = StringBuffer();
  final List<String>? rest = materializePackageConfig(args, log);
  if (rest == null || identical(rest, args)) {
    stderr.write(
      log.isEmpty
          ? 'package_config: pass $_recordFlag, $_packagesFlag and '
                '$_schemeFlag.\n'
          : log,
    );
    exitCode = 64;
  }
}
