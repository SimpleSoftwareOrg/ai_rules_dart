// Compiles one kernel module on the Dart SDK's own front end. See
// `kernel_module_action` in `dart/private/dart_kernel.bzl`.
//
// This program is built from `pkg/front_end`, `pkg/kernel` and `pkg/vm` at the
// tag of the SDK that runs it (see `dart/private/module_compiler_repo.bzl`), so
// nothing here knows the kernel binary format: reading and writing is
// `package:kernel`'s own `BinaryBuilder` and `BinaryPrinter`.
//
// One request compiles the sources of one `dart_library` (or of one
// executable's entry) against the platform and the outline of each dependency
// module, with one call of the front end's modular entry point, and writes:
//
//  * the module (`--output`, a directory): one kernel per strongly connected
//    component of the module's libraries, with offsets and line starts and
//    without the source text (or with it when `--embed-sources` is passed),
//    and an `index.json` that lists each kernel, the
//    keys of the libraries it defines and the keys it imports. `kernel_link`
//    links the kernels an executable reaches. A module of
//    `_defaultBundleMinKernels` or more components writes them in bundles of
//    `_defaultBundleKernels` consecutive components, one file each (`k<n>.bin`), and
//    each entry of the index says which bundle holds its kernel, at what
//    offset and how long: Bazel deletes, and a worker rewrites, every file of
//    the directory on each request, so per-component files cost an edit more
//    than the kernel it changed. An entry's module is one kernel, `entry.dill`,
//    which keeps its source text.
//  * the source text (`--output-texts`, one file; see `lib/kernel_text.dart`),
//    which `kernel_link` puts into the kernels of a program that a debugger
//    attaches to.
//  * the outline (`--output-outline`, a directory): `outline.dill`, the same
//    libraries without executable code (see `module_outline.dart`), which is
//    what a dependant compiles against; the sources this module left out,
//    under `sources/`; and an `index.json` naming both.
//  * the sidecar (`--excluded-output`): each source the module left out, and
//    why.
//  * the library digests (`--output-library-digests`, one file per source):
//    each library's digest changes when its outline does, and only then;
//    beside them, the names each library exports, in shards by a hash of
//    the name (`--name-shards`), and the extensions the module exports.
//  * the unused-inputs list (`--unused-inputs-list`): each dependency module
//    whose outline the front end did not need, and each extra source it did
//    not read. Bazel does not rerun the action when only those change. A
//    dependency whose library digests are inputs (`--input-library-digests`)
//    is named whenever the compile needed it, with the digest of each
//    library it did not use and each name shard none of the names its own
//    code looks up falls in: an edit to the outline of one library reruns
//    only the dependants that use that library, and a name added to a
//    library only those that look a name of its shard up, through a barrel
//    or not.
//
// Which libraries a module leaves out is decided on the front end's result,
// not by scanning directives. A library module leaves out a library of its own
// that imports a `dart:` library the target lacks, one that imports a library
// no dependency module defines, a `part of` file whose library it does not
// compile, and every library that imports one of those; it then compiles once
// more with exactly the libraries it keeps, so the result never depends on the
// first attempt. Any other error in a library it would keep fails the module,
// where the error is. An executable's entry (`--no-drop`) leaves nothing out:
// it compiles from source whatever it reaches that no module defines, so the
// genuine error is reported, and any error fails the action.
//
// The front end reads through a file system that serves only the files the
// request declares, so a compile cannot read a file Bazel does not track.
//
// With `--persistent_worker` this is a Bazel persistent worker. It keeps the
// front end's state between requests: the platform, and each dependency outline
// by the digest Bazel sent. A file may be saved after Bazel looked at it and
// before the worker reads it, so the worker hashes the sources it reads for a
// module it keeps: when a digest is another one, it answers and drops the state
// it used. The front end compiles one module at a time, so the worker is not
// multiplexed. The state of the last two targets and environments stays loaded,
// within two memory budgets, each checked after a request:
//
//  * over `--evict-others-above-mb=N` megabytes, the worker drops the states
//    of the other targets and environments and idle kept modules, never the
//    state or kept module in use. A worker that keeps only modules that are
//    being edited drops the states first, and those modules when the next
//    request still ends over the budget.
//  * over `--max-rss-mb=N`, it drops them too, and the state or kept module
//    in use when it is the only one left.
//
// For each flag the last one given wins, and 0 sets no budget. A module that is
// being edited costs a whole compile once dropped, so with
// `--kept-rss-cap-mb=N` (3072 by default, 0 with `--keep-module-min-sources`
// and when a limit is given again and is lower) such modules stay over both
// budgets while the worker holds less than N megabytes; the states of other
// targets and environments still go. At N the worker collects its heap and
// reads its memory again before it drops one, but only after an edit of a kept
// module, and only when it has grown by an eighth since the last collection.
// After it dropped one without that, it collects too, as the memory would go
// only with a later collection, and each request until then would drop its
// state for it. So a build that nobody edits waits for one at most once after
// an edit. Two collections that spare no module for its next edit are followed
// by one in 16 edits that start over. Before the whole of a large module is
// compiled, kept ones go that do not fit next to it below N, by the size of
// their sources: they would go afterwards, and the worker would hold all of
// them during the compile.
//
// A module of enough sources gets a state of its own, on which its next
// request compiles only the sources that changed: from its first request with
// `--keep-module-min-sources=N`, and with `--keep-edited-min-sources=N` on its
// first request when it arrives alone (unconfirmed until its next request with
// the same key; at most one per worker, dropped first at every limit) or once
// two requests in a row differ in its own sources only (see `ModuleEdits`).
// One that is being edited keeps its place when another input changes, and is
// compiled whole: on what its old state has of the inputs, or, with
// `--free-old-state-from-mb=N` megabytes of source or more (default 8), after
// the old state is gone.
//
// A module of `--group-from-mb=N` megabytes of source or more (0 for none;
// default 50) compiles in groups of about `--group-kb=N`, each after what it
// imports, and gives the bytes that a compile of the whole gives, but for a
// default value that the front end loses in a whole one
// (https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1789): of a group
// that is written the worker holds the outline only. An import cycle is never
// divided. When something does not go by groups, an error among them, the
// module compiles whole (see `Compiler._compileGroups`). With
// `--keep-large-from-first` (experimental, off by default), such a module is
// kept from its first compile with outline-only state so its first edit outside
// cycles compiles only what changed.
//
// A request whose compile throws (an internal error of the front end, not a
// diagnostic) is compiled once more from a fresh state, so a build never
// fails on a state the worker kept; a retry that succeeds is reported on
// stderr, the worker's log, with the requests that state served before.
//
// With `--worker-timing` (or `RULES_DART_WORKER_TIMING=1`; see
// `lib/worker_timing.dart`) each request also writes one line to stderr: the
// time each phase took, whether the front end's state was kept or started
// over, and why it started over.
//
// A library module can come from a pack (`--prebuilt-module`) in place of
// the compile, when its request has the key the pack was filled under
// (`--pack-output`): see `module_prebuilt.dart`.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show max, min;
import 'dart:typed_data';

import 'package:_fe_analyzer_shared/src/messages/diagnostic_message.dart'
    show getMessageUri;
import 'package:_fe_analyzer_shared/src/parser/experimental_features.dart'
    show DefaultExperimentalFeatures;
import 'package:_fe_analyzer_shared/src/parser/listener.dart' show Listener;
import 'package:_fe_analyzer_shared/src/parser/quote.dart' show unescapeString;
import 'package:_fe_analyzer_shared/src/parser/top_level_parser.dart'
    show TopLevelParser;
import 'package:_fe_analyzer_shared/src/scanner/scanner.dart' show scan;
import 'package:_fe_analyzer_shared/src/scanner/token.dart' show Token;
import 'package:_fe_analyzer_shared/src/util/libraries_specification.dart'
    show Importability;
import 'package:build_integration/file_system/multi_root.dart';
import 'package:front_end_compat/front_end_compat.dart';
import 'package:front_end/src/api_prototype/file_system.dart';
import 'package:front_end/src/api_prototype/incremental_kernel_generator.dart'
    show IncrementalCompilerResult;
import 'package:front_end/src/api_unstable/compiler_state.dart'
    show WorkerInputComponent;
import 'package:front_end/src/api_unstable/bazel_worker.dart' as fe;
import 'package:kernel/ast.dart';
import 'package:kernel/binary/ast_to_binary.dart';
import 'package:kernel/class_hierarchy.dart' show ClassHierarchy;
import 'package:kernel/clone.dart' show CloneVisitorNotMembers;
import 'package:kernel/core_types.dart' show CoreTypes;
import 'package:kernel/reference_from_index.dart' show ReferenceFromIndex;
import 'package:kernel/target/changed_structure_notifier.dart'
    show ChangedStructureNotifier;
import 'package:kernel/target/targets.dart';
import 'package:vm/modular/target/flutter.dart';
import 'package:vm/modular/target/vm.dart';
import 'package:vm/modular/transformations/mixin_full_resolution.dart'
    show transformLibraries;
import 'package:vm/native_assets/json_to_kernel_constant.dart';
import 'package:yaml/yaml.dart' show loadYaml;

import 'lib/layering_message.dart';
import 'lib/named_files.dart';
import 'lib/worker_protocol.dart';
import 'lib/worker_timing.dart';
import 'library_names.dart';
import 'module_closure.dart';
import 'module_env.dart';
import 'module_groups.dart';
import 'module_lru.dart';
import 'module_outline.dart';
import 'lib/kernel_text.dart';
import 'module_prebuilt.dart';
import 'module_uri_cache.dart';
import 'package_config.dart' show materializePackageConfig;

const _tool = 'module_compiler';
const _entryDill = 'entry.dill';

/// A module of at least this many kernels is written in bundles (see the
/// header; `--bundle-min-kernels=N`, 0 writes none): a single-kernel module
/// keeps one `.dill` file, while modules of two or more kernels bundle them.
const _defaultBundleMinKernels = 2;

/// How many consecutive kernels a bundle holds (`--bundle-kernels=N`): an
/// edit that leaves the order of the kernels as it was changes one bundle
/// (about 64 x 4 KB), and a module of 20,000 kernels is some 300 files.
const _defaultBundleKernels = 64;
const _outlineDill = 'outline.dill';

/// One compile, as `kernel_module_action` states it.
/// A library whose import, export or part names a file that is not an input
/// of the compile: why, and that file's key.
typedef _Undeclared = ({String reason, String file});

class Request {
  /// The compile [args] describe. [declared] holds the inputs a worker's
  /// request names, and is empty for one compile in its own process.
  Request(List<String> args, {Map<String, Uint8List> declared = const {}})
    : arguments = List.unmodifiable(args) {
    String value(int i) => i < args.length
        ? args[i]
        : throw FormatException('${args[i - 1]} needs a value.');
    for (var i = 0; i < args.length; i++) {
      final String arg = args[i];
      switch (arg) {
        case '--target':
          target = value(++i);
        case '--dart-sdk-summary':
          platform = value(++i);
        case '--packages-file':
          packages = value(++i);
        case '--multi-root':
          roots.add(Uri.base.resolveUri(Uri.directory(value(++i))));
        case '--multi-root-scheme':
          scheme = value(++i);
        case '--define-file':
          defineFiles.add(value(++i));
        case '--input-kmod':
          inputModules.add(value(++i));
        case '--closure-file':
          final String path = inputModulesFile = value(++i);
          _readClosureFile(path, inputModules, defines);
        case '--closure-root':
          closureRoots.add(value(++i));
        case '--write-closure':
          writeClosure = true;
        case '--static-outline':
          staticOutline = true;
        case '--source':
          sources.add(Uri.parse(value(++i)));
        case '--input-source':
          inputSources.add(value(++i));
        case '--source-dir':
          sourceDirs.add((uri: value(++i), dir: value(++i)));
        case '--own-source-file':
          ownSourceFiles.add(value(++i));
        case '--output':
          output = value(++i);
        case '--output-outline':
          outline = value(++i);
        case '--excluded-output':
          excluded = value(++i);
        case '--unused-inputs-list':
          unusedInputs = value(++i);
        case '--output-library-digests':
          libraryDigests = posixPath(value(++i));
        case '--library-digest':
          libraryDigestKeys.add(posixPath(value(++i)));
        case '--name-shards':
          nameShards = int.parse(value(++i));
        case '--input-library-digests':
          inputLibraryDigests[value(++i)] = posixPath(value(++i));
        case '--no-drop':
          entry = true;
        case '--native-assets':
          nativeAssets = value(++i);
        case '--track-widget-creation':
          trackWidgetCreation = true;
        case '--embed-sources':
          embedSources = true;
        case '--output-texts':
          texts = value(++i);
        case '--check-imports':
          checkImports = true;
        case '--target-label':
          label = value(++i);
        case '--own-package' || '--direct-package':
          allowedPackages.add(value(++i));
        case '--refused-library':
          refusedLibraries.add(value(++i));
        case '--enable-experiment':
          experiments.add(value(++i));
        case '--poison-state-for-test':
          poisonStateForTest = true;
        case '--fail-kept-for-test':
          failKeptForTest = true;
        case '--rss-mb-for-test':
          rssMbForTest = [
            for (final String mb in value(++i).split(',')) int.parse(mb),
          ];
        case '--check-dummy-parents-for-test':
          checkDummyParentsForTest = true;
        case '--drop-written-for-test':
          dropWrittenForTest = true;
        case '--output-env-record':
          envRecord = value(++i);
        case prebuiltPackFlag:
          prebuiltPack = value(++i);
        case packOutputFlag:
          packOutput = value(++i);
        case '--check-env-keys':
          checkEnvKeys = true;
        case '--env-key':
          envKeys.add(value(++i));
        case '--fixup-of':
          final String digests;
          fixupOf = (
            kmod: value(++i),
            outline: value(++i),
            excluded: value(++i),
            unused: value(++i),
            envRecord: value(++i),
            digests: (digests = value(++i)).isEmpty ? null : digests,
          );
        case '--fixup-dep':
          fixupDeps.add((
            outline: value(++i),
            marker: value(++i),
            sharedOutline: value(++i),
          ));
        case '--fixup-dep-digests':
          fixupDepDigests[value(++i)] = value(++i);
        case '--fixup-marker':
          fixupMarker = value(++i);
        default:
          final int eq = arg.indexOf('=');
          if (arg.startsWith('-D') && eq > 2) {
            defines[arg.substring(2, eq)] = arg.substring(eq + 1);
          } else if (arg.startsWith('--enable-experiment=')) {
            experiments.add(arg.substring(eq + 1));
          } else {
            throw FormatException('unknown argument: $arg');
          }
      }
    }
    if (inputModules.any((m) => m.startsWith('='))) {
      final names = ClosureNames(
        [
          if (closureRoots.isNotEmpty)
            ...closureRoots.map(posixPath)
          else if (_binRootOf(output) ?? _binRootOf(inputModulesFile)
              case final root?)
            root,
        ],
        declared: declared,
        file: inputModulesFile,
      );
      final dirs = <String>[
        for (final mod in inputModules)
          if (mod.startsWith('=')) ...names.directoriesOf(mod) else mod,
      ];
      inputModules
        ..clear()
        ..addAll(dirs);
    }
    if (platform == null || packages == null || output == null) {
      throw const FormatException(
        '--dart-sdk-summary, --packages-file and --output are required.',
      );
    }
    if (libraryDigests != null && outline == null) {
      throw const FormatException(
        '--output-library-digests digests the outline: it needs '
        '--output-outline.',
      );
    }
    if (libraryDigests != null && nameShards < 1) {
      throw const FormatException(
        '--output-library-digests writes the exported names in shards: it '
        'needs --name-shards, at least 1.',
      );
    }
    if (roots.isEmpty) roots.add(Uri.base);
    // A source directory (a `dart_library`'s `srcs_dir`) is one input whose
    // files the analysis phase cannot name: each `.dart` file under it is a
    // source of this module, under the URI prefix plus its relative path.
    for (final (:String uri, :String dir) in sourceDirs) {
      if (!uri.endsWith('/')) {
        throw FormatException('--source-dir $uri: the URI prefix ends in /.');
      }
      final root = Directory(dir);
      // A package with no `lib/` has no library to compile.
      if (!root.existsSync()) continue;
      final files = [
        for (final e in root.listSync(recursive: true))
          if (e is File && e.path.endsWith('.dart')) e.path,
      ]..sort();
      for (final String path in files) {
        final String rel = path
            .substring(root.path.length + 1)
            .replaceAll(Platform.pathSeparator, '/');
        sources.add(Uri.parse('$uri${Uri(path: rel)}'));
        inputSources.add(path);
        ownSourceFiles.add(path);
      }
    }
    if ((fixupOf == null) != (fixupMarker == null) ||
        (fixupOf == null &&
            (fixupDeps.isNotEmpty || fixupDepDigests.isNotEmpty))) {
      throw const FormatException(
        '--fixup-of and --fixup-marker go together, and --fixup-dep with '
        'them.',
      );
    }
    if (fixupOf != null && (entry || envRecord != null)) {
      throw const FormatException(
        'a fix-up is of a library module that records no environment.',
      );
    }
    if (nativeAssets != null && !entry) {
      throw const FormatException(
        '--native-assets is an entry option: it needs --no-drop.',
      );
    }
    // A defines file states `-DKEY=VALUE` lines that come before every `-D`
    // of the request, so a `-D` of the same key wins. A value is everything
    // after the first `=`, commas included.
    final fromFiles = <String, String>{};
    for (final String path in defineFiles) {
      for (final String line in File(path).readAsLinesSync()) {
        final int eq = line.indexOf('=');
        if (line.isEmpty) continue;
        if (!line.startsWith('-D') || eq < 3) {
          throw FormatException(
            "$path: expected a '-DKEY=VALUE' line, got '$line'.",
          );
        }
        fromFiles[line.substring(2, eq)] = line.substring(eq + 1);
      }
    }
    defines = {...fromFiles, ...defines};
  }

  static String? _binRootOf(String? path) {
    if (path == null) return null;
    final String norm = posixPath(path);
    final int out = norm.indexOf('bazel-out/');
    if (out < 0) return null;
    final int slashAfterCfg = norm.indexOf('/', out + 'bazel-out/'.length);
    if (slashAfterCfg < 0) return null;
    final int slashAfterRoot = norm.indexOf('/', slashAfterCfg + 1);
    if (slashAfterRoot < 0) return null;
    return norm.substring(0, slashAfterRoot);
  }

  /// Reads `--input-kmod` and `-D` define entries from a `--closure-file` at
  /// [path] into [inputModules] and [defines], skipping `--record` entries
  /// (already read by `materializePackageConfig`) and blank lines.
  static void _readClosureFile(
    String path,
    List<String> inputModules,
    Map<String, String> defines,
  ) {
    final List<String> lines = File(path).readAsLinesSync();
    for (var i = 0; i < lines.length; i++) {
      final String line = lines[i];
      if (line.isEmpty) continue;
      switch (line) {
        case '--input-kmod':
          if (i + 1 >= lines.length) {
            throw FormatException('$path: --input-kmod needs a value.');
          }
          inputModules.add(lines[++i]);
        case '--record':
          if (i + 1 >= lines.length) {
            throw FormatException('$path: --record needs a value.');
          }
          ++i;
        default:
          final int eq = line.indexOf('=');
          if (line.startsWith('-D') && eq > 2) {
            defines[line.substring(2, eq)] = line.substring(eq + 1);
          } else {
            throw FormatException('$path: unknown argument: $line');
          }
      }
    }
  }

  /// The request's arguments, its package records written out.
  final List<String> arguments;

  String target = 'vm';
  String? platform;
  String? packages;
  String scheme = 'org-dartlang-root';
  final List<Uri> roots = [];
  final List<String> defineFiles = [];
  Map<String, String> defines = {};
  final List<String> experiments = [];
  bool trackWidgetCreation = false;

  /// Whether library modules keep their own files' source text
  /// (`--embed-sources`), instead of writing textless kernels.
  bool embedSources = false;

  /// The file that gets the text of the module's own sources, which its
  /// kernels do not hold (see `lib/kernel_text.dart`).
  String? texts;

  /// The outline directory of each dependency module.
  final List<String> inputModules = [];

  /// The file that names the closure's outlines and package records
  /// (`--closure-file`), or null. A module that left nothing out names it as
  /// unused: a package joining the closure below that it did not need changes
  /// nothing.
  String? inputModulesFile;

  /// Roots matched against `=<st>|<kind>|<rel>` (and prepended to `=<rel>`)
  /// `--input-kmod` entries in `--closure-file`.
  final List<String> closureRoots = [];

  /// Whether the outline carries the modules it reaches, so a dependant
  /// declares only the outlines of its direct dependencies (see
  /// `module_closure.dart`).
  bool writeClosure = false;

  /// Whether the outline is one no outline carries: every dependant declares
  /// it (see `module_closure.dart`). Its index says `static`.
  bool staticOutline = false;

  /// The URI each source compiles under. An entry's entry point comes first.
  final List<Uri> sources = [];

  /// Source directories: a URI prefix and the directory its files sit in.
  final List<({String uri, String dir})> sourceDirs = [];

  /// Every source file the compile may read, and those that are its own.
  final List<String> inputSources = [];
  final Set<String> ownSourceFiles = {};
  String? output;
  String? outline;
  String? excluded;
  String? unusedInputs;

  /// A pack to take the module from (`--prebuilt-module`) or to write it to
  /// (`--pack-output`). See `module_prebuilt.dart`.
  String? prebuiltPack;
  String? packOutput;

  /// The directory the module writes its library digests under
  /// (`--output-library-digests`): one file per key of
  /// [libraryDigestKeys], at `<directory>/<key>`, and the list of them all,
  /// `<directory>/.libraries`, the directory with `/` between its segments
  /// ([posixPath]). A library's digest changes when its outline
  /// does, and only then, so a dependant that needs only some of the
  /// module's libraries reruns only when one of those changes.
  String? libraryDigests;

  /// The key of each source file of the module (`--library-digest`), with
  /// `/` between its segments ([posixPath]).
  final List<String> libraryDigestKeys = [];

  /// How many shards the module writes its exported names in
  /// (`--name-shards`), at `<directory>/.names/<i>`: each name a library of
  /// the module exports, with what it names, in the shard of the name's
  /// hash (`nameShard`). A dependant reruns for a name added to or removed
  /// from a library it does not use only when the name's shard holds a
  /// name its own code looks up.
  int nameShards = 0;

  /// The dependency modules whose library digests are inputs of the compile
  /// (`--input-library-digests <outline directory> <digest directory>`):
  /// the unused-inputs list then names the outline directory and the digest
  /// of each library of it the compile did not need, in place of the whole
  /// module only when it needed none of them.
  final Map<String, String> inputLibraryDigests = {};

  /// The native-assets mapping an entry embeds, as `frontend_server
  /// --native-assets` embeds it in a whole program.
  String? nativeAssets;

  /// An executable's entry module: nothing is left out, any error fails.
  bool entry = false;
  bool checkImports = false;
  String label = '';

  /// What a message calls this module: a program's request has no label.
  String get shownName => label.isEmpty ? '$output' : label;

  final Set<String> allowedPackages = {};

  /// The `dart:` libraries `//dart:refused_dart_libraries` refuses.
  final Set<String> refusedLibraries = {};

  /// Where the compile writes what it read of the environment
  /// (`--output-env-record`, see `module_env.dart`).
  String? envRecord;

  /// Whether to check that every environment key read by Dart code is in
  /// [envKeys] (`--check-env-keys` and `--env-key`).
  bool checkEnvKeys = false;
  final Set<String> envKeys = {};

  /// A flavour's fix-up of a module compiled without the flavour's
  /// environment (`--fixup-of <kmod> <outline> <excluded> <unused-inputs list>
  /// <env record> <library digests or ''>`): the request is the module's
  /// compile in the flavour, which runs only when the flavour changes what
  /// the module compiles to; otherwise the shared outputs are copied. The
  /// marker (`--fixup-marker`) says which happened.
  FixupOf? fixupOf;
  String? fixupMarker;

  /// Each dependency module of a fix-up (`--fixup-dep <outline> <marker>
  /// <shared outline>`).
  final List<FixupDep> fixupDeps = [];

  /// The shared library digests of each dependency module of a fix-up
  /// whose digests are inputs, by its outline (`--fixup-dep-digests
  /// <outline> <shared library digests>`).
  final Map<String, String> fixupDepDigests = {};

  /// Tests only: the front-end state this request leaves behind throws on
  /// its next use, as a state that went wrong would.
  bool poisonStateForTest = false;

  /// Tests only: a compile of this request from a state the worker kept
  /// reports an error, after it wrote its outputs.
  bool failKeptForTest = false;

  /// Tests only: the memory the worker holds after this request, in
  /// megabytes, as `--max-rss-mb` sees it, in place of what it measures. A
  /// second number is what is left after a collection.
  List<int>? rssMbForTest;

  /// Tests only: checks at request start that every `dummyTreeNodes` entry has
  /// a null `parent`, then sets `dummyStatement.parent` before cleanup runs.
  bool checkDummyParentsForTest = false;

  /// Tests only: drops previous written kernels so `_write` attempts to
  /// serialize stripped libraries and triggers the refusal start-over.
  bool dropWrittenForTest = false;

  /// What the front end's state is kept by: it starts over when the target
  /// or the environment changes.
  String get stateKey => [
    target,
    trackWidgetCreation,
    experiments,
    for (final String name in defines.keys.toList()..sort())
      '$name=${defines[name]}',
  ].join('\n');
}

/// The VM target's lowering reads `dart.vm.product` for every module, though
/// the key changes the lowering of one construct only: an `await for` (in
/// product mode the loop skips `_asyncStarMoveNextHelper`, a debugging aid).
/// A module's compile therefore records the key as read only when one of its
/// libraries holds an `await for`, so a module without one is the same bytes
/// whatever `dart.vm.product` is (see `module_env.dart`).
///
/// The key is read nowhere else in the VM target's modular transformations,
/// and any other read of the environment is recorded as ever.
mixin _ProductRecording on VmTarget {
  static const _key = 'dart.vm.product';

  @override
  void performModularTransformationsOnLibraries(
    Component component,
    CoreTypes coreTypes,
    ClassHierarchy hierarchy,
    List<Library> libraries,
    Map<String, String>? environmentDefines,
    DiagnosticReporter diagnosticReporter,
    ReferenceFromIndex? referenceFromIndex, {
    void Function(String msg)? logger,
    ChangedStructureNotifier? changedStructureNotifier,
  }) {
    final RecordingDefines? defines = switch (environmentDefines) {
      final RecordingDefines recording => recording,
      _ => null,
    };
    if (defines != null) {
      if (libraries.any(_hasAwaitFor)) defines.record(_key);
      defines.exempt.add(_key);
    }
    try {
      super.performModularTransformationsOnLibraries(
        component,
        coreTypes,
        hierarchy,
        libraries,
        environmentDefines,
        diagnosticReporter,
        referenceFromIndex,
        logger: logger,
        changedStructureNotifier: changedStructureNotifier,
      );
    } finally {
      defines?.exempt.remove(_key);
    }
  }
}

/// Shows the libraries the front end reuses as a compile from scratch sees
/// them, while a library that changed takes something over from them (see
/// [_ModuleState] for all that differs).
///
/// Until the types are inferred, the parameters that `--track-widget-creation`
/// added are hidden, and default values are those that were written: a tear-off
/// of a widget's constructor (`WidgetA.new`) would else have another type, and
/// a default value that is taken over (`super.child`, a mixin application, a
/// redirecting factory, a `noSuchMethod` forwarder) be an evaluated constant.
/// While mixins are copied into the classes that apply them, their members have
/// the bodies they had before the VM's target lowered them.
mixin _ReusedAsWritten on VmTarget {
  /// The tracker's name for the parameter, private in the SDK's
  /// `track_widget_constructor_locations.dart`.
  static const _parameter = r'$creationLocationd_0dea112b090073317d4';

  /// Whether the libraries of this compile are kept for the next.
  bool keepsLibraries = false;

  /// What puts the default values of a function back as they were written.
  final Expando<void Function() Function()> _written = Expando();

  /// The libraries with a function in [_written]: saved together with it, for
  /// a library node that is compiled once and replaced when it changes.
  final Expando<bool> _hasWrittenLib = Expando();

  /// What gives the members of a class that can be mixed in the bodies they
  /// had before the target's transformations.
  final Expando<void Function() Function()> _unlowered = Expando();

  /// The libraries with an external instance member in a class that can be
  /// mixed in, noted before the target gives the member a body.
  final Expando<bool> _externalInMixin = Expando();

  List<Library> _reused = const [];

  final List<void Function()> _undo = [];

  /// Shows [libraries], which the front end may reuse, as they were written.
  /// Without [trackWidgetCreation] no function has the parameter to hide, and
  /// a module of its own is kept for each value of it.
  void showAsWritten(
    Iterable<Library> libraries, {
    required bool trackWidgetCreation,
  }) {
    _reused = libraries.toList();
    for (final library in libraries) {
      final bool hasWritten = _hasWrittenLib[library] ?? false;
      if (!trackWidgetCreation && !hasWritten) continue;
      _eachFunction(library, (function) {
        if (_written[function] case final show?) _undo.add(show());
        if (!trackWidgetCreation) return;
        if (hideNamedParameter(function, _parameter) case final show?) {
          _undo.add(show);
        }
      });
    }
  }

  /// Whether [library] had an external instance member (`@Native`) in a class
  /// that can be mixed in. The target gives the member a body, takes its
  /// annotation away and adds a static one that the body calls: a class that
  /// mixes it in later would call the static member of the mixin, not its own.
  bool hasExternalInMixin(Library library) =>
      _externalInMixin[library] ?? false;

  /// Whether [library] has a default value that is not as it was written.
  bool hasWrittenDefaults(Library library) => _hasWrittenLib[library] ?? false;

  /// Undoes [showAsWritten], but for the bodies of mixins.
  void showAsCompiled() {
    for (final undo in _undo) {
      undo();
    }
    _undo.clear();
  }

  static void _eachFunction(
    Library library,
    void Function(FunctionNode function) visit,
  ) {
    for (final Procedure procedure in library.procedures) {
      visit(procedure.function);
    }
    for (final Class declared in library.classes) {
      for (final Constructor constructor in declared.constructors) {
        visit(constructor.function);
      }
      for (final Procedure procedure in declared.procedures) {
        visit(procedure.function);
      }
    }
  }

  @override
  void performPreConstantEvaluationTransformations(
    Component component,
    CoreTypes coreTypes,
    List<Library> libraries,
    DiagnosticReporter diagnosticReporter, {
    void Function(String msg)? logger,
    ChangedStructureNotifier? changedStructureNotifier,
  }) {
    // Types are inferred; the tracker and the constant evaluator come next.
    showAsCompiled();
    if (keepsLibraries) {
      for (final library in libraries) {
        var any = false;
        _eachFunction(library, (function) {
          final void Function() Function()? show = copyDefaultValues(function);
          _written[function] = show;
          any = any || show != null;
        });
        _hasWrittenLib[library] = any ? true : null;
      }
    }
    super.performPreConstantEvaluationTransformations(
      component,
      coreTypes,
      libraries,
      diagnosticReporter,
      logger: logger,
      changedStructureNotifier: changedStructureNotifier,
    );
  }

  @override
  void performModularTransformationsOnLibraries(
    Component component,
    CoreTypes coreTypes,
    ClassHierarchy hierarchy,
    List<Library> libraries,
    Map<String, String>? environmentDefines,
    DiagnosticReporter diagnosticReporter,
    ReferenceFromIndex? referenceFromIndex, {
    void Function(String msg)? logger,
    ChangedStructureNotifier? changedStructureNotifier,
  }) {
    for (final library in libraries) {
      if (library.classes.any(
        (declared) =>
            canBeMixedIn(declared) &&
            declared.procedures.any(
              (member) => member.isExternal && !member.isStatic,
            ),
      )) {
        _externalInMixin[library] = true;
      }
    }
    if (keepsLibraries) {
      final undo = <void Function()>[
        for (final Library library in _reused)
          for (final Class declared in library.classes)
            if (_unlowered[declared] case final show?) show(),
      ];
      try {
        // The first transformation of the target, by itself: it leaves nothing
        // for the target to copy.
        transformLibraries(
          this,
          coreTypes,
          hierarchy,
          libraries,
          referenceFromIndex,
        );
      } finally {
        for (final hide in undo) {
          hide();
        }
      }
      for (final library in libraries) {
        for (final Class declared in library.classes) {
          if (canBeMixedIn(declared)) _unlowered[declared] = _bodies(declared);
        }
      }
    }
    _reused = const [];
    super.performModularTransformationsOnLibraries(
      component,
      coreTypes,
      hierarchy,
      libraries,
      environmentDefines,
      diagnosticReporter,
      referenceFromIndex,
      logger: logger,
      changedStructureNotifier: changedStructureNotifier,
    );
  }

  /// Copies the bodies of the members of [declared] that a mixin application
  /// copies. Returns what puts the copies in the place of the bodies there are
  /// then, and returns what undoes it.
  static void Function() Function() _bodies(Class declared) {
    final functions = <Procedure, FunctionNode>{
      for (final Procedure procedure in declared.procedures)
        if (!procedure.isStatic && procedure.function.body != null)
          procedure: CloneVisitorNotMembers().cloneInContext(procedure.function)
            ..parent = procedure,
    };
    final values = <Field, Expression>{
      for (final Field field in declared.fields)
        if (field.initializer case final value? when !field.isStatic)
          field: CloneVisitorNotMembers().cloneInContext(value)..parent = field,
    };
    void swap() {
      for (final Procedure procedure in functions.keys) {
        final FunctionNode now = procedure.function;
        procedure.function = functions[procedure]!;
        functions[procedure] = now;
      }
      for (final Field field in values.keys) {
        final Expression now = field.initializer!;
        field.initializer = values[field];
        values[field] = now;
      }
    }

    return () {
      swap();
      return swap;
    };
  }
}

class _RecordingVmTarget extends VmTarget
    with _ProductRecording, _ReusedAsWritten {
  _RecordingVmTarget(super.flags);
}

class _RecordingFlutterTarget extends FlutterTarget
    with _ProductRecording, _ReusedAsWritten {
  _RecordingFlutterTarget(super.flags);
}

/// Whether `--track-widget-creation` made a class of [library] implement
/// `_HasCreationLocation` and gave it the field `_location`: a class with
/// `@pragma('track-creation-locations')`, or `Widget` itself, whose superclass
/// is not tracked. Two such classes have that interface in common, which
/// decides the type of `[A(), B()]`, and the front end keeps interfaces and
/// members of a library it reuses where [_ReusedAsWritten] does not reach.
bool _addsCreationLocation(Library library) => library.classes.any(
  (declared) => declared.implementedTypes.any(
    (type) => type.classNode.name == '_HasCreationLocation',
  ),
);

bool _hasAwaitFor(Library library) {
  final finder = _AwaitForFinder();
  library.accept(finder);
  return finder.found;
}

class _AllNodes extends RecursiveVisitor {
  final Set<TreeNode> nodes = Set.identity();

  @override
  void defaultTreeNode(TreeNode node) {
    nodes.add(node);
    super.defaultTreeNode(node);
  }
}

class _AwaitForFinder extends RecursiveVisitor {
  bool found = false;

  @override
  void visitForInStatement(ForInStatement node) {
    if (node.isAsync) found = true;
    if (!found) super.visitForInStatement(node);
  }
}

final _multiSlash = RegExp('/{2,}');

String _collapsePathSlashes(String path) =>
    path.contains('//') ? path.replaceAll(_multiSlash, '/') : path;

/// Collapses consecutive slashes in [uri]'s path (`a//b` -> `a/b`), as POSIX
/// and Dart's standard file system do when resolving `package:foo/a//b.dart`.
Uri _collapseSlashes(Uri uri) {
  final String path = uri.path;
  if (!path.contains('//')) return uri;
  return uri.replace(path: path.replaceAll(_multiSlash, '/'));
}

/// Serves only the files a request declares, and records which it read.
class _DeclaredFileSystem implements FileSystem {
  _DeclaredFileSystem(this.declared, this.named);

  final Set<Uri> declared;
  final NamedFiles named;
  final Set<Uri> read = {};

  /// Files that exist in memory only (the kernels of a seed).
  final Map<Uri, Uint8List> memory = {};

  @override
  FileSystemEntity entityForUri(Uri uri) {
    final Uri canonical = _collapseSlashes(uri);
    if (memory[canonical] case final Uint8List bytes) {
      return _MemoryEntity(uri, bytes);
    }
    if (!declared.contains(canonical)) return MissingFileSystemEntity(uri);
    read.add(canonical);
    final FileSystemEntity entity = fe.StandardFileSystem.instance.entityForUri(
      canonical,
    );
    return named.digests.containsKey(canonical)
        ? _NamedEntity(entity, (bytes) => named.check(canonical, bytes))
        : entity;
  }
}

/// Shows [_check] all that is read of [_entity], and null when it is not there.
class _NamedEntity implements FileSystemEntity {
  _NamedEntity(this._entity, this._check);

  final FileSystemEntity _entity;
  final void Function(Uint8List? bytes) _check;

  Future<bool> _found(Future<bool> exists) async {
    final bool found = await exists;
    if (!found) _check(null);
    return found;
  }

  Future<Uint8List> _checked(Future<Uint8List> Function() read) async {
    final Uint8List bytes;
    try {
      bytes = await read();
    } on Object {
      _check(null);
      rethrow;
    }
    _check(bytes);
    return bytes;
  }

  @override
  Uri get uri => _entity.uri;

  @override
  Future<bool> exists() => _found(_entity.exists());

  @override
  Future<bool> existsAsyncIfPossible() =>
      _found(_entity.existsAsyncIfPossible());

  @override
  Future<Uint8List> readAsBytes() => _checked(_entity.readAsBytes);

  @override
  Future<Uint8List> readAsBytesAsyncIfPossible() =>
      _checked(_entity.readAsBytesAsyncIfPossible);

  @override
  Future<String> readAsString() async => utf8.decode(await readAsBytes());
}

class _MemoryEntity implements FileSystemEntity {
  _MemoryEntity(this.uri, this.bytes);

  @override
  final Uri uri;
  final Uint8List bytes;

  @override
  Future<bool> exists() async => true;

  @override
  Future<bool> existsAsyncIfPossible() async => true;

  @override
  Future<Uint8List> readAsBytes() async => bytes;

  @override
  Future<Uint8List> readAsBytesAsyncIfPossible() async => bytes;

  @override
  Future<String> readAsString() async => utf8.decode(bytes);
}

/// Notes every file the compiler asks [_files] for, found or not, and the
/// SHA-256 of what it reads of each.
class _NotingFileSystem implements FileSystem {
  _NotingFileSystem(this._files, this._asked, this._read);

  final FileSystem _files;
  final Set<Object> _asked;
  final Map<Uri, Set<String>> _read;

  @override
  FileSystemEntity entityForUri(Uri uri) {
    _asked.add(uri);
    return _NotingEntity(_files.entityForUri(uri), _read);
  }
}

class _NotingEntity implements FileSystemEntity {
  _NotingEntity(this._entity, this._read);

  final FileSystemEntity _entity;
  final Map<Uri, Set<String>> _read;

  Uint8List _note(Uint8List bytes) {
    (_read[uri] ??= {}).add(_hex(sha256Of(bytes)));
    return bytes;
  }

  @override
  Uri get uri => _entity.uri;

  @override
  Future<bool> exists() => _entity.exists();

  @override
  Future<bool> existsAsyncIfPossible() => _entity.existsAsyncIfPossible();

  @override
  Future<Uint8List> readAsBytes() async => _note(await _entity.readAsBytes());

  @override
  Future<Uint8List> readAsBytesAsyncIfPossible() async =>
      _note(await _entity.readAsBytesAsyncIfPossible());

  @override
  Future<String> readAsString() async => utf8.decode(await readAsBytes());
}

/// A library the module leaves out, with every source file it is made of, and
/// the `names` of the libraries that its directives name.
typedef _LeftOut = ({
  String reason,
  List<Uri> files,
  List<Uri> sources,
  Set<Uri> names,
});

class Compiler {
  Compiler({
    this.persistent = false,
    this.startFlags = const [],
    this.maxRssMb,
    this.evictOthersAboveMb,
    this.keptRssCapMb = 0,
    this.timing = false,
    this.depEditSeed = false,
    this.verifyDepEdit = false,
    this.depEditRule = 'used',
    this.depEditClosurePercent = 50,
    this.keepModuleMinSources = defaultKeepModuleMinSources,
    this.keepEditedMinSources = defaultKeepEditedMinSources,
    this.keepLargeFromFirst = false,
    Duration aloneAfter = ModuleEdits.defaultAloneAfter,
    int? moduleBudgetMb,
    int moduleKbPerSource = defaultModuleKbPerSource,
    this.bundleMinKernels = _defaultBundleMinKernels,
    this.bundleKernels = _defaultBundleKernels,
    this.groupFromBytes = defaultGroupFromMb << 20,
    this.groupBytes = defaultGroupKb << 10,
    this.freeOldStateFromBytes = defaultFreeOldStateFromMb << 20,
  }) : _moduleBytesPerSource = moduleKbPerSource << 10,
       _edits = ModuleEdits(aloneAfter: shorterIdleDelay(aloneAfter)),
       _modules = ModuleLru<_ModuleState>(
         (moduleBudgetMb ??
                 (keepModuleMinSources > 0
                     ? defaultModuleBudgetMb
                     : defaultEditedBudgetMb)) <<
             20,
         atLeast: keepModuleMinSources > 0 ? 1 : 2,
       ) {
    _initKernelDummies();
  }

  /// What the kept modules of a worker may cost together, in megabytes
  /// (`--module-budget-mb=N`, or `RULES_DART_MODULE_BUDGET_MB`; 0 keeps one
  /// module). The module in use is always kept, however much it costs.
  ///
  /// A module is kept for the edits that come after it, and one the worker
  /// had to drop starts over: 13 to 16 s of compile and 12 to 38 s of writing
  /// for a 20,000-file package. The estimate of a module is below
  /// ([defaultModuleKbPerSource]); an app with packages of thousands of files
  /// sets a higher budget and a lower per-source cost for the worker that
  /// compiles them (see the README).
  static const defaultModuleBudgetMb = 768;

  /// The same for a worker that keeps only modules that are being edited
  /// (`--keep-module-min-sources=0`): after edits that took turns between 20
  /// packages of 100 files, an idle worker held 210 to 290 MB more than one
  /// that keeps none, and 480 MB more with a budget of 512. Such a worker keeps
  /// two modules whatever they cost, because an edit of an app's library
  /// compiles it twice: as every target reads it, and with the app's flavour.
  /// So packages of 300 files took 360 MB more in one worker, and 450 MB when
  /// edits of a declaration gave two workers states of their own.
  static const defaultEditedBudgetMb = 256;

  /// What a kept module costs at least, per source, in kilobytes
  /// (`--module-kb-per-source=N`): what a fresh compile adds to the process
  /// counts when it is more. A 300-file Flutter module held 100 to 150 MB
  /// (330 to 500 KB per source, mostly the outlines it loads), which is why
  /// the default is high; the generated 61,000-file app measured 39 KB per
  /// source for a 20,000-file package and 27 KB for a 9,000-file one, so a
  /// worker for such packages sets about 40.
  static const defaultModuleKbPerSource = 360;
  final int _moduleBytesPerSource;

  /// How many kernels make a module bundle its kernels (0 never does), and
  /// how many consecutive kernels a bundle holds.
  final int bundleMinKernels;
  final int bundleKernels;

  /// From how many bytes of source on a library module is compiled in groups
  /// (`--group-from-mb=N`; 0 never does), and how large a group is
  /// (`--group-kb=N`). See [_compileGroups].
  final int groupFromBytes;
  static const defaultGroupFromMb = 50;
  final int groupBytes;
  static const defaultGroupKb = 16 << 10;

  /// From how many bytes of source on the old state of a module that is being
  /// edited goes before the module is compiled for a changed input, not after
  /// (`--free-old-state-from-mb=N`; 0 from [groupFromBytes] on). The worker so
  /// never holds both, and reads the dependency outlines again: in Flutter
  /// packages that is 11 % more work over a change and the edits around it at
  /// 3 MB, 5 % at 4 MB and 2 % from 9 MB on, in Dart packages next to none.
  final int freeOldStateFromBytes;
  static const defaultFreeOldStateFromMb = 8;

  /// The fewest sources a library module has for the worker to keep it
  /// (`--keep-module-min-sources=N`; 0 keeps none). See [_ModuleState].
  final int keepModuleMinSources;
  static const defaultKeepModuleMinSources = 256;

  /// The fewest sources a smaller library module has for the worker to keep it
  /// once it is being edited (`--keep-edited-min-sources=N`; 0 keeps none):
  /// on its first request when it arrives alone (unconfirmed until its next
  /// request with the same key; at most one per worker, dropped first at every
  /// limit), or from the second of two requests that differ in the module's own
  /// sources alone. See [ModuleEdits]. A state of a Flutter module's own costs
  /// about 100 MB and 0.3 to 0.4 s once, whatever its size: at 60 sources each
  /// later edit saved 0.07 s, at 300 it saved 0.35 s.
  final int keepEditedMinSources;
  static const defaultKeepEditedMinSources = 100;

  /// Whether a large module (`--group-from-mb`) is kept from its first compile
  /// as outline-only state (`--keep-large-from-first`).
  final bool keepLargeFromFirst;

  /// Set by [_worthKeeping] to whether the last request was an edit of the
  /// same module inputs.
  bool _lastModuleEdited = false;

  /// Whether the request being compiled edits a module the worker keeps.
  bool _editsKept = false;

  /// The modules edited since the worker keeps them. In `DartKernelBig` it also
  /// keeps those that a build compiled once.
  final Set<String> _edited = {};

  /// Set by [_worthKeeping] to whether the last request keeps a module that was
  /// being edited although its inputs changed.
  bool _keptAtNewKey = false;

  /// Whether requests come from Bazel with a digest for each input.
  final bool persistent;

  /// The arguments the worker started with, which a pack's key counts.
  final List<String> startFlags;

  /// The digests of the running compiler and runtime, hashed once.
  late final (Uint8List, Uint8List) _toolDigests = (
    sha256Of(File.fromUri(Platform.script).readAsBytesSync()),
    sha256Of(File(Platform.resolvedExecutable).readAsBytesSync()),
  );

  /// In the compile that fills a pack: each URI the front end asked for, and
  /// each index and outline of a dependency module, by path.
  Set<Object>? _asked;

  /// In that compile: the SHA-256 of what the front end read, by URI.
  final Map<Uri, Set<String>> _read = {};
  final int? maxRssMb;

  /// Over this many megabytes after a request, the states of other targets
  /// and environments and idle kept modules are dropped, never the one in use.
  final int? evictOthersAboveMb;

  /// Below how many megabytes after a request the worker keeps the modules that
  /// are being edited though it is over a limit above (`--kept-rss-cap-mb=N`; 0
  /// for the limits alone).
  final int keptRssCapMb;

  /// The same for a worker that no flag tells, unless it keeps modules from
  /// their first compile (`DartKernelBig`), as its module budget drops them
  /// before, or a build sets a limit below this itself.
  static const defaultKeptRssCapMb = 3072;

  /// What the process held after the last collection, or the least it held after
  /// a request since; 0 before the first.
  int _collectedRss = 0;

  /// A collection for the modules that are being edited uses up this many edits
  /// that start over: about 5 % of one of them each, when nothing comes of it.
  static const _editsPerCollection = 16;

  /// How many such edits are left for collections. An edit of a module in
  /// [_spared] makes it two collections again: they are worth their price.
  int _collectable = 2 * _editsPerCollection;

  /// The modules that [keptRssCapMb] or a collection kept over a limit, until
  /// their next edit.
  final Set<String> _spared = {};

  /// What a package holds in the heap for each byte of its sources: near the
  /// most that packages of 55 to 95 MB held (20 to 26), as a wrong guess costs
  /// the memory of both once, then the most that a collection found.
  int _heapPerSourceByte = 25;

  /// The bytes of the sources of each module in [_modules], and of the last
  /// request on each of [_states], with [keptRssCapMb].
  final Map<String, int> _sourceBytes = {};

  /// Whether each request writes its timing line to stderr.
  final bool timing;

  /// Whether a kept module whose only change is a dependency outline (and
  /// perhaps some of its own sources) compiles from a seed of its last
  /// kernels, in a front-end state of its own, instead of starting over:
  /// only the libraries a dependency edit can reach, and what imports them,
  /// are compiled again (`--dep-edit-seed`, off by default; see
  /// `ai-docs/performance/dep-edit-seed.md`). Whatever the seed cannot decide
  /// (see [_seedModule]) falls back to the compile that starts over, with the
  /// reason in the timing line.
  final bool depEditSeed;

  /// Whether a request compiled from a seed is also compiled from scratch,
  /// by a worker of its own, and fails when any output differs
  /// (`--verify-dep-edit`).
  final bool verifyDepEdit;

  /// The outputs of the request in hand, when it was compiled from a seed, and
  /// what the seed did, for [verifyDepEdit] to report.
  String? _seedReport;

  /// Which libraries the seed invalidates: `used` (the default: one that
  /// refers to a declaration that changed or went away, or has an identifier
  /// that names a declaration that changed, went away or was added, or
  /// exports a library whose exported names changed), `used-no-negative` (the
  /// same without the names that were added: a known hole, to show the
  /// series finds it) or `direct` (one that names or imports a library whose
  /// outline changed: another, it misses a constant folded through a
  /// barrel).
  final String depEditRule;

  /// The share of a module's libraries, in percent, that the importer closure
  /// of the invalidated ones may reach before the seed gives up.
  final int depEditClosurePercent;

  /// The timing of the request being compiled, when [timing] is on.
  WorkerTiming? _timing;

  /// How many requests this compiler has served.
  int _requests = 0;

  /// The front end's state, by target and environment, least recently used
  /// first. The front end starts over when either changes, and a build
  /// alternates between a few (a test's modules and a binary's, an app's
  /// flavors, which share one worker pool), so the last two stay loaded.
  /// Each holds an outline of every library it has compiled against, so the
  /// worker keeps the second only while it is within [evictOthersAboveMb]
  /// and [maxRssMb] (see [compile]).
  final Map<String, fe.InitializedCompilerState> _states = {};
  static const _maxStates = 2;

  /// The state key of the request being compiled, and its memory for tests.
  String? _stateKey;
  List<int>? _rssMbForTest;
  final List<WeakReference<Component>> _weakComponentsForTest = [];

  /// The `--output` of each request a kept state served, oldest first, so a
  /// retry can say what the state had compiled before it went wrong.
  final Map<String, List<String>> _served = {};
  static const _maxServed = 200;

  /// The codes of the errors that the front end reported in the last compile,
  /// or null when that compile did not start from a state the worker kept.
  Set<String>? _keptErrors;

  /// The keys of the states a test poisoned (`--poison-state-for-test`).
  final Set<String> _poisoned = {};

  /// Why the state of each key was dropped, for the timing line of the next
  /// request that starts it over.
  final Map<String, String> _dropped = {};
  static const _maxDropped = 16;

  /// The modules the worker keeps, by their `--output`, least recently
  /// used first, within the module budget. See [_ModuleState].
  final ModuleLru<_ModuleState> _modules;

  /// The last request of each module the worker may keep.
  final ModuleEdits _edits;

  /// The module of the request being compiled, when the worker keeps it.
  String? _moduleInUse;

  /// The files of the request being compiled that the worker may keep something
  /// of. Empty between requests: a kept state holds its last file system.
  final NamedFiles _named = NamedFiles();

  /// The `--output` of the request being compiled.
  String? _output;

  /// What the compiles of the request being compiled read of the
  /// environment (see `module_env.dart`).
  EnvReads _envReads = EnvReads();

  /// What the last write says of the module it wrote, for a request that
  /// [_recordsExports], and what its compile used of the dependency modules
  /// that have no library digests.
  ModuleExports? _exports;
  Map<String, Set<String>> _uses = const {};

  /// The inputs through which no flavour changes the module, beside those its
  /// unused-inputs list names: what that list of a module that leaves libraries
  /// out would name, and the digests of libraries it only exports.
  List<String> _unusedByFlavours = const [];

  /// Why a kept module was dropped, for the timing line of its next request, and
  /// the [_moduleKey] it was kept under, when it was: a request with the same key
  /// is an edit of it.
  final Map<String, ({String reason, String? key})> _droppedModules = {};

  /// The modules that cannot be kept (see [_ModuleState]), by `--output`, with
  /// the [_moduleKey] they were compiled under: they are compiled on the shared
  /// state while it holds, or until one compiles that can be.
  final Map<String, String> _unkeepable = {};

  void _drop(String key, String reason) {
    _states.remove(key);
    _served.remove(key);
    _poisoned.remove(key);
    _sourceBytes.remove(key);
    _dropped.remove(key);
    _dropped[key] = reason;
    if (_dropped.length > _maxDropped) _dropped.remove(_dropped.keys.first);
  }

  /// Resolves input paths to canonical file URIs across requests while
  /// `Uri.base` stays unchanged.
  final FileUriCache _fileUris = FileUriCache();

  Uri _fileUri(String path, Uri base) =>
      _fileUris.resolve(path, baseOverride: base);

  /// The dependency indexes the worker has parsed, by the digest Bazel gives
  /// for their file, least recently used first, within [_indexBudgetBytes].
  /// A request reads the index of every module it depends on, and the next
  /// request reads most of the same ones again. The kept maps are shared
  /// between requests: nothing may change one after it is parsed.
  ModuleLru<Map<String, dynamic>> _indexes = ModuleLru(_indexBudgetBytes);

  /// What the kept indexes of a worker may cost together, by [_indexCost]:
  /// about 16,000 indexes of a hundred bytes, a module's usual size.
  static const _indexBudgetBytes = 16 << 20;

  /// What a parsed index of [bytes] bytes costs, an estimate: its text four
  /// times over (the strings and lists it holds) and the map itself.
  static int _indexCost(int bytes) => 512 + 4 * bytes;

  /// The index of the module directory [dir], or null when it has none, and
  /// what the module's key records of it: the digest Bazel gives for the
  /// file, or without one its text. An index with a digest is parsed once
  /// while the worker keeps it.
  ({Map<String, dynamic>? index, String key}) _readIndex(
    String dir,
    Map<String, Uint8List> digests,
  ) {
    final path = '$dir/index.json';
    final Uint8List? digest = digests[path];
    if (digest == null) {
      // A mapped path exists in the sandbox of the request alone, and the
      // request lists its inputs under the paths they have outside of it.
      if (digests.isNotEmpty && !path.startsWith('bazel-out/cfg/')) {
        // What lies there is of another build, if anything does.
        throw FormatException(
          '--input-kmod: $path is no input of the request.',
        );
      }
      final file = File(path);
      if (!file.existsSync()) return (index: null, key: '');
      final String text = file.readAsStringSync();
      return (index: jsonDecode(text) as Map<String, dynamic>, key: text);
    }
    final String key = _hex(digest);
    final LruEntry<Map<String, dynamic>>? kept = _indexes.take(key);
    if (kept != null) {
      _indexes.put(key, kept.value, kept.bytes);
      return (index: kept.value, key: key);
    }
    final Uint8List bytes = File(path).readAsBytesSync();
    final index = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    if (isTimely(path, _named.arrival) || hasDigest(bytes, digest)) {
      _indexes.put(key, index, _indexCost(bytes.length));
    } else {
      _named.late.add(path);
    }
    return (index: index, key: key);
  }

  /// Compiles the module [rawArgs] describe. Returns the exit code, with the
  /// diagnostics in [log] when it is not 0.
  ///
  /// A compile that throws anything but a [FormatException] (a request the
  /// tool refuses) is an internal error, not a diagnostic of the program: the
  /// state it used is dropped and the request is compiled once more from a
  /// fresh state. Only when that throws too does the request fail, with both
  /// traces.
  ///
  /// After each request in which the process holds more than
  /// [evictOthersAboveMb], the states of other targets and environments and
  /// idle kept modules are dropped, and the one in use stays. Over [maxRssMb]
  /// they are dropped too, and the request's own when it is the only one kept:
  /// a worker over that budget with one state starts over. With [timing] the
  /// request's timing line goes to stderr. Without the [arrival] of the request
  /// every file it reads to keep is hashed.
  Future<int> compile(
    List<String> rawArgs,
    Map<String, Uint8List> digests,
    StringBuffer log, {
    DateTime? arrival,
  }) async {
    if (arrival != null) _named.arrival = arrival;
    if (persistent) _edits.beginRequest();
    final WorkerTiming? timing = _timing = this.timing
        ? WorkerTiming(_tool)
        : null;
    _stateKey = _rssMbForTest = _moduleInUse = _output = null;
    _editsKept = false;
    var code = 1;
    try {
      return code = await _compileOnce(rawArgs, digests, log);
    } finally {
      _requests++;
      if (_named.late.isNotEmpty) _forgetLate(_named.late);
      _named.clear();
      // Not only after an edit of one of them: a small package edited between
      // two large ones must not cost them their states.
      final bool holdsEdited = _edited.any(_modules.contains);
      final int? hard = maxRssMb;
      final int? soft = evictOthersAboveMb;
      final List<int>? forTest = _rssMbForTest;
      int rss = forTest != null
          ? forTest.first << 20
          : hard != null || soft != null || timing != null
          ? ProcessInfo.currentRss
          : 0;
      ({String flag, int megabytes, bool inUse})? overLimit() =>
          hard != null && rss > hard << 20
          ? (flag: '--max-rss-mb', megabytes: hard, inUse: true)
          : soft != null && rss > soft << 20
          ? (flag: '--evict-others-above-mb', megabytes: soft, inUse: false)
          : null;
      ({String flag, int megabytes, bool inUse})? over = overLimit();
      bool collect(String fact) {
        if (_collectable < _editsPerCollection) return false;
        final watch = Stopwatch()..start();
        if (!compactHeap()) return false;
        _collectable -= _editsPerCollection;
        final int before = rss;
        rss = forTest != null ? forTest.last << 20 : ProcessInfo.currentRss;
        _collectedRss = rss;
        timing?.fact(
          fact,
          '${before >> 20}>${rss >> 20}MB/${watch.elapsedMilliseconds}ms',
        );
        return true;
      }

      if (rss < _collectedRss) _collectedRss = rss;
      final found = over;
      var trimmed = false;
      if (over != null &&
          keptRssCapMb > 0 &&
          rss >= keptRssCapMb << 20 &&
          _editsKept &&
          (over.inUse || _modules.length > 1) &&
          rss - _collectedRss >= _collectedRss >> 3) {
        // An edited module would go, and much of what the process holds after a
        // compile is garbage.
        trimmed = collect('trim');
        if (trimmed) over = overLimit();
        if (trimmed && _states.isEmpty) _measureHeap(rss);
      }
      final bool hasRoom = holdsEdited && rss < keptRssCapMb << 20;
      if (found != null && (over == null || hasRoom)) {
        final List<String> idle = [
          for (final String key in _modules.keys)
            if (key != _moduleInUse && _edited.contains(key)) key,
        ];
        // The one in use goes only over the hard limit, and after the others.
        final String? inUse = found.inUse ? _moduleInUse : null;
        _spared.addAll(idle.isEmpty && inUse != null ? [inUse] : idle);
      }
      var droppedEdited = false;
      if (over != null) {
        final reason =
            'max-rss: the worker held ${rss >> 20} MB after a request, over '
            '${over.flag}=${over.megabytes}';
        // A request on a kept module uses no shared state. Both `--max-rss-mb`
        // and `--evict-others-above-mb` drop idle shared states and idle kept
        // modules; only `--max-rss-mb` drops the state or kept module in use
        // when nothing else remains.
        final String? module = _moduleInUse;
        final String? inUse = module == null ? _stateKey : null;
        final List<String> others = [
          for (final String key in _states.keys)
            if (key != inUse) key,
        ];
        // Modules kept because they are being edited outlast the shared states,
        // which those edits do not use: they go when the next request still
        // finds the process over the budget. One that nobody has edited goes
        // with the shared states.
        final bool statesOnly =
            keepModuleMinSources <= 0 && !over.inUse && others.isNotEmpty;
        bool stays(String key) =>
            statesOnly && !_modules.isUnedited(key) ||
            hasRoom && _edited.contains(key);
        final List<String> otherModules = [
          for (final String key in _modules.keys)
            if (key != module && !stays(key)) key,
        ];
        final bool alone = others.isEmpty && otherModules.isEmpty;
        for (final String key in others) {
          _drop(key, reason);
        }
        for (final String key in otherModules) {
          droppedEdited |= _edited.contains(key);
          _edits.evicted(key);
          _dropModule(key, reason);
        }
        _indexes = ModuleLru(_indexBudgetBytes);
        var droppedInUse = false;
        if (over.inUse &&
            (alone && !hasRoom ||
                module != null && _modules.isUnedited(module))) {
          droppedInUse = true;
          if (module != null) {
            droppedEdited |= _edited.contains(module);
            _dropModule(module, reason);
          }
          if (alone && inUse != null) _drop(inUse, reason);
        }
        if (!alone || droppedInUse) {
          timing?.fact(
            'dropped',
            _states.isEmpty && _modules.isEmpty ? 'all' : 'others',
          );
        }
      }
      _clearKernelDummies();
      // What went is still in the memory of the process: over a limit, the
      // requests that follow would each drop a state that is not to blame.
      if (droppedEdited && !trimmed && keptRssCapMb > 0) collect('freed');
      if (timing != null) {
        timing
          ..fact('exit', code)
          ..fact('rss', '${rss >> 20}MB');
        stderr.writeln(timing.line());
        _timing = null;
      }
      if (persistent) _edits.endRequest();
    }
  }

  /// Drops what the request that ended made of [late] files: the state it used,
  /// and what it found out about keeping the module.
  void _forgetLate(Set<String> late) {
    final String first = late.reduce((a, b) => a.compareTo(b) < 0 ? a : b);
    _timing?.fact('late', late.length);
    if (_stateKey case final String key) {
      _dropUsed(
        key,
        'late: a file was saved after Bazel looked at it, or its digest is '
        'neither SHA-256 nor BLAKE3, so nothing made of it was kept ($first)',
      );
    }
    _unkeepable.remove(_output);
  }

  /// Drops the state the request being compiled used: its kept module's, or
  /// the shared state of [key].
  void _dropUsed(String key, String reason) {
    if (_moduleInUse case final String module) {
      _dropModule(module, reason);
    } else {
      _drop(key, reason);
    }
  }

  /// [compile], less the bookkeeping every request ends with: the memory
  /// budget and the timing line.
  Future<int> _compileOnce(
    List<String> rawArgs,
    Map<String, Uint8List> digests,
    StringBuffer log,
  ) async {
    try {
      // The key is made of the arguments as they came.
      PrebuiltRequest? prebuilt;
      final bool fills = rawArgs.contains(packOutputFlag);
      if (fills || rawArgs.contains(prebuiltPackFlag)) {
        var whyNot = '';
        prebuilt = _prebuiltRequest(rawArgs, digests, (why) => whyNot = why);
        if (prebuilt == null) {
          if (fills) {
            log.writeln('$_tool: no pack: $whyNot');
            return 1;
          }
          _timing
            ?..fact('prebuilt', 'miss')
            ..reason('prebuilt: $whyNot');
        } else if (fills) {
          // Nothing old gets into the pack.
          clearPrebuiltOutputs(prebuilt);
        }
      }
      final List<String>? args = materializePackageConfig(rawArgs, log);
      if (args == null) return 64;
      final request = _requestOf(args, digests);
      if (_requests > 0 && request.checkDummyParentsForTest) {
        final String? leaked = _leakedDummyState();
        if (leaked != null) {
          log.writeln('$_tool: dummy state leaked across requests: $leaked');
          return 1;
        }
        if (_weakComponentsForTest.isNotEmpty &&
            _states.isEmpty &&
            _modules.isEmpty) {
          if (compactHeap()) {
            final int live = _weakComponentsForTest
                .where((WeakReference<Component> w) => w.target != null)
                .length;
            if (live > 0) {
              log.writeln(
                '$_tool: $live dropped Component(s) retained across requests',
              );
              return 1;
            }
          }
          _weakComponentsForTest.clear();
        }
      }
      _timing?.subject = request.label.isNotEmpty
          ? request.label
          : '${request.output}';
      _output = request.output;
      final String key = _stateKey = request.stateKey;
      _rssMbForTest = request.rssMbForTest;
      final List<String> served = [...?_served[key]];
      final first = StringBuffer();
      final Object error;
      final StackTrace stack;
      try {
        final int code = await _attempt(
          request,
          digests,
          first,
          prebuilt: prebuilt,
        );
        log.write(first);
        if (request.poisonStateForTest) _poisoned.add(key);
        if (request.checkDummyParentsForTest) {
          _mutateDummiesForTest();
        }
        return code;
      } on FormatException {
        rethrow;
      } catch (e, s) {
        (error, stack) = (e, s);
      }
      final String firstLine = '$error'.split('\n').first;
      _dropUsed(
        key,
        'retry: an internal front-end error, compiled again from a fresh '
        'state ($firstLine)',
      );
      _clearKernelDummies();
      _timing?.lap('failed');
      final second = StringBuffer();
      try {
        final watch = Stopwatch()..start();
        final int code = await _attempt(
          request,
          digests,
          second,
          prebuilt: prebuilt,
        );
        log.write(second);
        stderr.writeln(
          '$_tool: an internal error of the front end; the same request '
          'compiled from a fresh state in ${watch.elapsedMilliseconds} ms '
          '(exit $code). To reproduce it, replay in one worker the requests '
          'that state served, oldest first, then this one.\n'
          '  request: ${request.output}\n'
          '${[for (final String output in served) '  served before: $output\n'].join()}'
          '  error: $error\n$stack',
        );
        // One line on the action's own output, so whoever builds sees it.
        final notice =
            '$_tool: recovered from an internal front-end error in '
            '${request.output} by compiling it again from a fresh state; '
            '${persistent ? 'the details are in the DartKernel worker log '
                      '(bazel-workers/ in the output base)' : 'the details are above'}. '
            'Please report it.';
        if (persistent) {
          log.writeln(notice);
        } else {
          stderr.writeln(notice);
        }
        return code;
      } on FormatException {
        rethrow;
      } catch (e, s) {
        _dropUsed(
          key,
          'failed: the previous request threw from a fresh state too '
          '($firstLine)',
        );
        log.writeln(
          '$_tool: $error\n$stack\n'
          '$_tool: the same request from a fresh state failed too: $e\n$s',
        );
        return 1;
      }
    } on FormatException catch (e) {
      log.writeln('$_tool: ${e.message}');
      return 64;
    }
  }

  /// The key of the request of [arguments], or null and why to [whyNot].
  PrebuiltRequest? _prebuiltRequest(
    List<String> arguments,
    Map<String, Uint8List> digests,
    void Function(String reason) whyNot,
  ) {
    if (Platform.environment[_moduleBudgetVariable]?.isNotEmpty ?? false) {
      whyNot('$_moduleBudgetVariable is set');
      return null;
    }
    final (Uint8List compiler, Uint8List runtime) = _toolDigests;
    return prebuiltRequest(
      compilerDigest: compiler,
      runtimeDigest: runtime,
      startFlags: startFlags,
      arguments: arguments,
      inputs: digests,
      readLines: (path) {
        try {
          return File(path).readAsLinesSync();
        } on FileSystemException {
          return null;
        }
      },
      whyNot: whyNot,
    );
  }

  /// Writes the outputs the pack of [request] has, and returns whether it has
  /// them. A damaged pack has none, and [log] says so.
  bool _extract(
    Request request,
    PrebuiltRequest prebuilt,
    Map<String, Uint8List> digests,
    StringBuffer log,
  ) {
    try {
      return PrebuiltPack.open(request.prebuiltPack!)
          .extract(prebuilt, inputs: digests);
    } on FormatException catch (e) {
      log.writeln(
        '$_tool: the pack of prebuilt modules is damaged: ${e.message}',
      );
      return false;
    }
  }

  /// Compiles [request] in a compiler that has done nothing else, and writes
  /// the pack, unless the key does not cover all the module was made from.
  Future<int> _fillPack(
    Request request,
    PrebuiltRequest prebuilt,
    Map<String, Uint8List> digests,
    StringBuffer log,
  ) async {
    final asked = <Object>{};
    final compiler = Compiler(
      persistent: persistent,
      keepModuleMinSources: keepModuleMinSources,
      bundleMinKernels: bundleMinKernels,
      bundleKernels: bundleKernels,
    ).._asked = asked;
    try {
      final int code = await compiler._attempt(request, digests, log);
      if (code != 0) return code;
    } on FormatException {
      rethrow;
    } catch (e, s) {
      // No second compile here: it would start on the outputs of this one.
      log.writeln('$_tool: no pack: $e\n$s');
      return 1;
    }

    // What the module was made from: every file needs a digest, but for the
    // package config, which is written from the arguments. The bytes of each
    // must still have it: the key is made of the digests, and a file may have
    // changed since Bazel read it.
    final Uri base = Uri.base;
    final own = <Uri, String>{
      for (final String path in [
        request.platform!,
        request.packages!,
        ...asked.whereType<String>(),
      ])
        _collapseSlashes(_fileUri(path, base)): path,
    };
    for (final Object one in [request.inputModulesFile!, ...asked]) {
      final String? name = switch (one) {
        String() => one,
        Uri() when one.isScheme(request.scheme) => one.pathSegments.join('/'),
        Uri() => own[_collapseSlashes(one)],
        _ => null,
      };
      if (name == request.packages) continue;
      final Uint8List? digest = digests[name];
      if (name == null || digest == null) {
        log.writeln('$_tool: no pack: ${name ?? one} is no input');
        return 1;
      }
      final String sent = String.fromCharCodes(digest);
      final File file = File(name);
      if ((compiler._read[one]?.any((read) => read != sent) ?? false) ||
          !file.existsSync() ||
          _hex(sha256Of(file.readAsBytesSync())) != sent) {
        log.writeln('$_tool: no pack: $name is not what Bazel sent');
        return 1;
      }
    }
    // No output may name this directory or the configuration.
    final List<String> here = [
      for (final String path in [
        Directory.current.path,
        base.path,
        '${prebuilt.root}/',
      ])
        latin1.decode(utf8.encode(path)),
    ];
    final files = <String, Uint8List>{};
    for (final String output in prebuilt.outputs) {
      final Map<String, Uint8List> below = _filesBelow(
        '${prebuilt.root}/$output',
      );
      for (final MapEntry(key: name, value: bytes) in below.entries) {
        final path = name.isEmpty ? output : '$output/$name';
        final Uint8List? packed = packedOutput(prebuilt, path, bytes);
        if (packed == null) {
          log.writeln('$_tool: no pack: $output is not made of the inputs');
          return 1;
        }
        final String content = latin1.decode(packed);
        if (here.any(content.contains)) {
          log.writeln(
            '$_tool: no pack: $output names its directory or configuration',
          );
          return 1;
        }
        files[path] = packed;
      }
    }
    writePrebuiltPack(request.packOutput!, {prebuilt.key: files});
    return 0;
  }

  /// One compile of [request], its diagnostics and the front end's prints in
  /// [log].
  ///
  /// A fix-up (`--fixup-of`) copies the shared module when the flavour
  /// compiles it to the same bytes, and compiles it otherwise. With the key
  /// [prebuilt], the module is taken from a pack that has it, or goes into
  /// the pack the request fills.
  Future<int> _attempt(
    Request request,
    Map<String, Uint8List> digests,
    StringBuffer log, {
    PrebuiltRequest? prebuilt,
  }) async {
    if (prebuilt != null) {
      if (request.packOutput != null) {
        return _fillPack(request, prebuilt, digests, log);
      }
      final bool hit;
      try {
        hit = _extract(request, prebuilt, digests, log);
      } on Exception catch (e) {
        log.writeln('$_tool: cannot take the module from the pack: $e');
        return 1;
      }
      _timing?.fact('prebuilt', hit ? 'hit' : 'miss');
      if (hit) {
        // The outputs are not those of a kept module's last compile.
        if (_modules.keys.contains(request.output)) {
          _dropModule(request.output!, 'prebuilt: it came from a pack since');
        }
        // Every input decided the module.
        _writeUnused(request, const []);
        return 0;
      }
    }
    if (request.fixupOf case final FixupOf of) {
      final String? reason = fixupReason(
        of,
        request.fixupDeps,
        request.fixupDepDigests,
        request.defines,
        request.inputModules,
        request.inputLibraryDigests,
        // To the worker's log: the compile that follows is as good.
        warn: (text) => stderr.writeln('$_tool: $text'),
      );
      _timing?.fact('fixup', reason == null ? fixupCopied : fixupCompiled);
      if (reason == null) {
        copyShared(
          of,
          kmod: request.output!,
          outline: request.outline,
          excluded: request.excluded,
          digests: request.libraryDigests,
        );
        // Every input decided the copy.
        _writeUnused(request, const []);
        File(request.fixupMarker!).writeAsStringSync('$fixupCopied\n');
        return 0;
      }
      _timing?.reason(reason);
    }
    final first = StringBuffer();
    int code;
    try {
      code = await _compileInZone(request, digests, first, _Mode.auto);
    } on FormatException {
      if (_keptErrors == null) rethrow;
      code = 64;
    }
    final Set<String>? keptErrors = _keptErrors;
    if (keptErrors != null && request.failKeptForTest) {
      first.writeln('an error of the kept state, forced by a test');
      code = 1;
    }
    if (code != 0 && keptErrors != null) {
      code = await _compileWhole(request, digests, log, keptErrors);
    } else {
      log.write(first);
    }
    if (code == 0 && request.checkEnvKeys) {
      final String? err = _checkEnvKeysError(request);
      if (err != null) {
        log.writeln(err);
        return 1;
      }
    }
    if (code == 0 && verifyDepEdit && _seedReport != null) {
      final String? difference = await _verifySeeded(request, digests);
      if (difference != null) {
        log.writeln(difference);
        return 1;
      }
    }
    if (code == 0) {
      if (request.envRecord case final String path) {
        _envReads.write(
          path,
          exports: _exports,
          uses: _uses,
          unused: _unusedByFlavours,
        );
      }
      if (request.fixupMarker case final String path) {
        final bool same = sameAsShared(
          request.fixupOf!,
          kmod: request.output!,
          outline: request.outline,
          excluded: request.excluded,
          digests: request.libraryDigests,
        );
        File(path).writeAsStringSync(
          fixupMarkerText(request.fixupOf!, same: same, exports: _exports),
        );
      }
    }
    return code;
  }

  Future<int> _compileInZone(
    Request request,
    Map<String, Uint8List> digests,
    StringBuffer log,
    _Mode mode, {
    bool inGroups = true,
    bool keepCycleBodies = false,
  }) {
    _envReads = EnvReads();
    _exports = null;
    _uses = const {};
    _unusedByFlavours = const [];
    _keptErrors = null;
    // The front end prints when it resets its state. In a worker, stdout
    // is the protocol's channel, so a print goes to the log instead.
    return runZoned(
      () => _compile(
        request,
        digests,
        log,
        mode: mode,
        inGroups: inGroups,
        keepCycleBodies: keepCycleBodies,
      ),
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, String line) => log.writeln(line),
      ),
    );
  }

  /// Compiles all of [request], whose compile from a state the worker kept
  /// failed with the errors [codes], as a worker does that keeps none: only
  /// this compile decides whether the request fails, and with what text.
  ///
  /// What the front end reuses is not what it would have compiled in every
  /// last detail (see [_ReusedAsWritten]). Where one is overlooked, a right
  /// program must not fail for it.
  Future<int> _compileWhole(
    Request request,
    Map<String, Uint8List> digests,
    StringBuffer log,
    Set<String> codes,
  ) async {
    _modules.remove(request.output!);
    _clearKernelDummies();
    _timing?.lap('failed');
    final int code = await _compileInZone(
      request,
      digests,
      log,
      // The state all modules share has the dependencies loaded. A worker for
      // big modules has none.
      _keepsFirst(request, large: _keepLarge(request))
          ? _Mode.auto
          : _Mode.shared,
      inGroups: false,
      keepCycleBodies: true,
    );
    _timing
      ?..fact('state', 'module-kept')
      ..fact('again', 'error');
    if (code == 0 && _named.late.isEmpty) {
      final List<String> sorted = codes.toList()..sort();
      stderr.writeln(
        '$_tool: ${request.shownName}: '
        'the compile from the kept state failed '
        '(${sorted.isEmpty ? 'no code' : sorted.join(', ')}), and a compile of '
        'the whole module did not. Please report it.',
      );
    }
    return code;
  }

  /// Compiles [request], which was compiled from a seed, once more from
  /// scratch in a worker that keeps nothing, into a directory beside its
  /// output, and compares every file of both. Null when they are the same;
  /// else what differs, the seed and the dependency libraries that changed.
  Future<String?> _verifySeeded(
    Request request,
    Map<String, Uint8List> digests,
  ) async {
    final String scratch = '${request.output}.verify';
    if (Directory(scratch).existsSync()) {
      Directory(scratch).deleteSync(recursive: true);
    }
    const outputs = {
      '--output',
      '--output-outline',
      '--excluded-output',
      '--unused-inputs-list',
      '--output-library-digests',
      '--output-texts',
    };
    final args = <String>[];
    final pairs = <(String, String)>[];
    for (final (int i, String arg) in request.arguments.indexed) {
      if (i > 0 && outputs.contains(request.arguments[i - 1])) {
        final String copy = '$scratch/${pairs.length}';
        pairs.add((arg, copy));
        args.add(copy);
      } else {
        args.add(arg);
      }
    }
    final log = StringBuffer();
    final int code = await Compiler(
      timing: false,
      keepModuleMinSources: keepModuleMinSources,
    )._attempt(_requestOf(args, digests), digests, log);
    if (code != 0) {
      return '$_tool: --verify-dep-edit: the compile from scratch of '
          '${request.output} failed (exit $code) where the seeded one '
          'succeeded.\n$log  $_seedReport';
    }
    final differ = <String>[];
    for (final (String original, String copy) in pairs) {
      final Map<String, Uint8List> was = _filesBelow(original);
      final Map<String, Uint8List> now = _filesBelow(copy);
      for (final String name in {...was.keys, ...now.keys}.toList()..sort()) {
        final Uint8List? a = was[name];
        final Uint8List? b = now[name];
        if (a == null || b == null || !_sameObjects(a, b)) {
          differ.add(
            '$original${name.isEmpty ? '' : '/$name'} '
            '(${a == null ? 'missing' : '${a.length} bytes'} seeded, '
            '${b == null ? 'missing' : '${b.length} bytes'} from scratch)',
          );
        }
      }
    }
    if (differ.isEmpty) {
      Directory(scratch).deleteSync(recursive: true);
      return null;
    }
    return '$_tool: --verify-dep-edit: the compile of ${request.output} from '
        'a seed differs from a compile from scratch (kept in $scratch):\n'
        '  ${differ.join('\n  ')}\n  $_seedReport\n'
        '  the request: ${request.arguments.join(' ')}';
  }

  /// The files at [path], by their path below it (a file by itself is `''`).
  Map<String, Uint8List> _filesBelow(String path) {
    // A path below an outline of `package:flutter` is too long for Windows.
    final String listed = longPath(path);
    final file = File(listed);
    if (file.existsSync()) return {'': file.readAsBytesSync()};
    final directory = Directory(listed);
    if (!directory.existsSync()) return const {};
    return {
      for (final File file
          in directory.listSync(recursive: true).whereType<File>())
        posixPath(file.path.substring(listed.length + 1)): file
            .readAsBytesSync(),
    };
  }

  /// Whether everything a later step can read from twin modules [dir] and
  /// [other] is equal. Anything that cannot be read or compared returns false.
  bool _sameTwin(String dir, String other, Map<String, Uint8List> digests) {
    bool sameRequired(String a, String b) {
      if (digests.isNotEmpty) {
        final Uint8List? x = digests[a];
        final Uint8List? y = digests[b];
        return x != null && y != null && _sameObjects(x, y);
      }
      final fileA = File(a);
      final fileB = File(b);
      return fileA.existsSync() &&
          fileB.existsSync() &&
          _sameObjects(fileA.readAsBytesSync(), fileB.readAsBytesSync());
    }

    try {
      if (!sameRequired('$dir/index.json', '$other/index.json')) return false;
      final Object? decoded = jsonDecode(
        File('$other/index.json').readAsStringSync(),
      );
      if (decoded is! Map<String, dynamic>) return false;
      final Object? outlineName = decoded['outline'];
      if (outlineName is String) {
        if (!sameRequired('$dir/$outlineName', '$other/$outlineName')) {
          return false;
        }
      } else if (outlineName != null) {
        return false;
      }
      final Object? excluded = decoded['excluded'];
      if (excluded != null) {
        if (excluded is! List) return false;
        for (final Object? key in excluded) {
          if (key is! String) return false;
          if (!sameRequired('$dir/sources/$key', '$other/sources/$key')) {
            return false;
          }
        }
      }
      final Object? closure = decoded['closure'];
      if (closure != null) {
        if (closure is! List) return false;
        for (final Object? id in closure) {
          if (id is! String) return false;
          final aIdx = '$dir/$closureDir/$id/index.json';
          final bIdx = '$other/$closureDir/$id/index.json';
          if (!sameRequired(aIdx, bIdx)) return false;
          final Object? carried = jsonDecode(File(bIdx).readAsStringSync());
          if (carried is! Map<String, dynamic>) return false;
          final Object? carriedOutline = carried['outline'];
          if (carriedOutline is String) {
            if (!sameRequired(
              '$dir/$closureDir/$id/$carriedOutline',
              '$other/$closureDir/$id/$carriedOutline',
            )) {
              return false;
            }
          } else if (carriedOutline != null) {
            return false;
          }
        }
      }
      return true;
    } on Object {
      return false;
    }
  }

  /// The request [args] describe, with a library that its closure holds in two
  /// output roots once. Throws where the two differ: a program holds one.
  Request _requestOf(List<String> args, Map<String, Uint8List> digests) {
    final request = Request(args, declared: digests);
    final Map<String, String> twins = twinModules(request.inputModules);
    twins.forEach((dir, other) {
      if (_sameTwin(dir, other, digests)) return;
      throw FormatException(
        formatTwoBuildsError(
          label: request.label,
          output: request.output,
          firstDir: other,
          secondDir: dir,
          flutter: request.target == 'flutter',
        ),
      );
    });
    if (twins.isNotEmpty) request.inputModules.removeWhere(twins.containsKey);
    return request;
  }

  List<int> _digest(String path, Map<String, Uint8List> digests) =>
      digests[path] ??
      (persistent ? sha256Of(File(path).readAsBytesSync()) : const [0]);

  Future<int> _compile(
    Request r,
    Map<String, Uint8List> digests,
    StringBuffer log, {
    _Mode mode = _Mode.auto,
    bool inGroups = true,
    bool keepCycleBodies = false,
  }) async {
    final Uri base = Uri.base;
    final Uri platform = _fileUri(r.platform!, base);
    // Not [_fileUri]: the front end reads the package config again only when
    // it is given another `Uri` object. With the one of the last request, a
    // module compiled twice in a row got the language versions and roots its
    // packages had the first time.
    final Uri packages = base.resolveUri(Uri.file(r.packages!));
    final declared = <Uri>{
      platform,
      packages,
      for (final String path in r.inputSources)
        _collapseSlashes(_fileUri(path, base)),
    };
    final inputDigests = <Uri, List<int>>{
      platform: _digest(r.platform!, digests),
    };
    // Each dependency module: its outline, and the sources it left out, which
    // an entry compiles from source when it reaches them.
    final outlineOf = <String, Uri>{};
    final outlinePaths = <String>[];
    final stagedOf = <String, List<Uri>>{};
    final stagedRoots = <Uri>[];
    // Each source a dependency module left out, by its key: the module's
    // directory and the reason it gave.
    final depLeftOut = <String, ({String dir, String reason})>{};
    // Each dependency module's index, by its digest (or as read): a kept
    // module is kept by it.
    final indexes = <String>[];
    final indexKeys = <String, String>{};
    Map<String, dynamic>? readIndex(String dir) {
      final ({Map<String, dynamic>? index, String key}) read = _readIndex(
        dir,
        digests,
      );
      indexKeys[dir] = read.key;
      return read.index;
    }

    // The declared directories, and the modules their outlines carry.
    final InputModules depModules = expandInputModules(
      r.inputModules,
      readIndex: readIndex,
    );
    final parsedIndexes = <String, Map<String, dynamic>>{};
    for (final String dir in depModules.dirs) {
      final Map<String, dynamic> index = parsedIndexes[dir] =
          (depModules.indexes.containsKey(dir)
              ? depModules.indexes[dir]
              : readIndex(dir)) ??
          // No index: the same error as reading it gives.
          (jsonDecode(File('$dir/index.json').readAsStringSync())
              as Map<String, dynamic>);
      indexes.add(indexKeys[dir]!);
      _asked?.add('$dir/index.json');
      if (index['outline'] case final String name) {
        final String path = '$dir/$name';
        _asked?.add(path);
        if (!outlineOf.containsKey(dir)) outlinePaths.add(path);
        final Uri uri = outlineOf[dir] = _fileUri(path, base);
        declared.add(uri);
        // A carried module is named by its digest: no file to hash.
        final String? id = depModules.ids[dir];
        inputDigests[uri] = id != null ? _unhex(id) : _digest(path, digests);
      }
      final List<String> staged = (index['excluded'] as List).cast<String>();
      final reasons = (index['reasons'] as Map<String, dynamic>?) ?? const {};
      for (final String key in staged) {
        depLeftOut[_collapsePathSlashes(key)] = (
          dir: dir,
          reason: reasons[key] as String? ?? 'left out for the target',
        );
      }
      if (r.entry && staged.isNotEmpty) {
        stagedRoots.add(base.resolveUri(Uri.directory('$dir/sources')));
        stagedOf[dir] = [
          for (final String key in staged)
            _collapseSlashes(_fileUri('$dir/sources/$key', base)),
        ];
        declared.addAll(stagedOf[dir]!);
      }
    }
    // The output must not depend on the order the build names the inputs in.
    outlinePaths.sort();
    final List<Uri> outlines = [
      for (final String path in outlinePaths) _fileUri(path, base),
    ];
    final files = _DeclaredFileSystem(declared, _named);
    // Not the platform: it is a file of the SDK, which does not change during a
    // build, and larger than most modules.
    if (persistent) {
      if (digests[r.packages!] case final Uint8List digest) {
        final Uri file = _collapseSlashes(packages);
        _named.digests[file] = digest;
        if (r.packages!.startsWith('bazel-out/')) {
          _named.outputs[file] = r.packages!;
        }
      }
      for (final (int i, Uri dill) in outlines.indexed) {
        final Uri file = _collapseSlashes(dill);
        _named
          ..digests[file] = inputDigests[dill]!
          ..outputs[file] = outlinePaths[i];
      }
    }
    // A staged source comes first, as the copy its own module compiled from.
    FileSystem fileSystem = MultiRootFileSystem(r.scheme, [
      ...stagedRoots,
      ...r.roots,
    ], files);
    if (_asked case final Set<Object> asked) {
      fileSystem = _NotingFileSystem(fileSystem, asked, _read);
    }
    final flags = targetFlags(trackWidgetCreation: r.trackWidgetCreation);
    Target newTarget() => switch (r.target) {
      'vm' => _RecordingVmTarget(flags),
      'flutter' => _RecordingFlutterTarget(flags),
      _ => throw FormatException('unknown target: ${r.target}'),
    };
    final String stateKey = r.stateKey;
    final WorkerTiming? timing = _timing;

    final bool keepLarge = _keepLarge(r);
    _lastModuleEdited = false;
    _keptAtNewKey = false;
    // A module the worker keeps (see [_ModuleState]): the request is compiled
    // on the state of its last compile when everything but the module's own
    // sources is as it was, and only the sources that changed are compiled
    // again. Otherwise it starts over from a state of its own.
    String? moduleId = mode != _Mode.shared && _keepsModule(r, large: keepLarge)
        ? r.output!
        : null;
    String? moduleKey;
    String? ownKey;
    _ModuleState? seedFrom;
    final seedChanged = <Uri>{};
    Map<String, String>? sourceDigests;
    _ModuleState? module;
    var moduleBytes = 0;
    var rssBefore = 0;
    // Whether the module, not small and being edited, had a state of its own
    // that goes before this compile because its inputs changed.
    var freed = false;
    // The state a module that starts over goes on from: for its second pass
    // that of the first, and for the first pass of one that is being edited, is
    // small and has other inputs now, its old one.
    fe.InitializedCompilerState? started;
    final changed = <Uri>{};
    var changedSources = 0;
    if (moduleId != null) {
      final List<int> packagesDigest = _digest(r.packages!, digests);
      moduleKey = _moduleKey(r, inputDigests, indexes, packagesDigest);
      ownKey = _ownKey(r, inputDigests[platform]!, packagesDigest);
      if (_unkeepable[moduleId] == moduleKey ||
          !_worthKeeping(moduleId, moduleKey, r, large: keepLarge)) {
        moduleId = null;
      }
    }
    _moduleInUse = moduleId;
    void addChangedPath(String path, Set<Uri> target) {
      final Uri file = _collapseSlashes(_fileUri(path, base));
      target.add(file);
      for (final Uri root in r.roots) {
        final String prefix = '$root';
        if ('$file'.startsWith(prefix)) {
          target.add(
            Uri.parse('${r.scheme}:///${'$file'.substring(prefix.length)}'),
          );
        }
      }
    }

    Future<void> addChangedLibraryUris(
      _ModuleState from,
      Set<Uri> target,
    ) async {
      if (target.isEmpty) return;
      final Uri Function(Uri) fileOf = await _fileOf(from.state);
      final extra = <Uri>[];
      for (final Library library in from.libraries) {
        final List<Uri> files = _filesOf(library, fileOf);
        if (files.any((Uri u) => target.contains(_collapseSlashes(u)))) {
          extra
            ..add(library.importUri)
            ..addAll(files);
        }
      }
      target.addAll(extra);
    }

    if (moduleId != null) {
      // Only here: the shared state reads every source of a request again.
      sourceDigests = {};
      for (final String path in r.inputSources) {
        final List<int> digest = _digest(path, digests);
        sourceDigests[_posix(path)] = _hex(digest);
        if (persistent) {
          _named.digests[_collapseSlashes(_fileUri(path, base))] = digest;
        }
      }
      LruEntry<_ModuleState>? taken = _modules.take(moduleId);
      _ModuleState? previous = taken?.value;
      moduleBytes = taken?.bytes ?? 0;
      rssBefore = ProcessInfo.currentRss;
      final ({String? key, String reason})? gone = _droppedModules.remove(
        moduleId,
      );
      String? why = gone?.reason;
      final Set<Uri> uris = r.sources.toSet();
      final bool sameLeftOut =
          previous == null ||
          _leavesOutTheSame(previous, uris, sourceDigests, addChangedPath);
      if (previous != null &&
          (previous.key != moduleKey ||
              !sameLeftOut ||
              !previous.continuesWith(uris, sourceDigests))) {
        why = sameLeftOut ? _inputsReason : _leftOutReason;
        moduleBytes = 0;
        if (depEditSeed && previous.ownKey != ownKey) {
          timing?.fact('seedskip', 'own-key: the module itself changed');
        } else if (depEditSeed && previous.leftOut.isNotEmpty) {
          // The dependency may have what a library was left out for.
          timing?.fact('seedskip', 'left-out: the module leaves libraries out');
        } else if (depEditSeed) {
          seedFrom = previous;
          for (final MapEntry(key: String path, value: String digest)
              in sourceDigests.entries) {
            if (previous.sources[path] == digest) continue;
            addChangedPath(path, seedChanged);
          }
          await addChangedLibraryUris(previous, seedChanged);
        }
      } else if (previous != null) {
        // A new source is one that changed: the state may know another file by
        // its URI, of another root.
        for (final MapEntry(key: String path, value: String digest)
            in sourceDigests.entries) {
          if (previous.sources[path] == digest) continue;
          changedSources++;
          addChangedPath(path, changed);
        }
        await addChangedLibraryUris(previous, changed);
        if ((await _ofDependencies(
          changed,
          previous.state,
          outlines,
        )).isNotEmpty) {
          why = _dependencySourceReason;
          moduleBytes = 0;
        } else {
          module = previous;
        }
      }
      if (_keptAtNewKey &&
          previous != null &&
          module == null &&
          seedFrom == null) {
        freed =
            _isLarge(r, freeOldStateFromBytes) || _isLarge(r, groupFromBytes);
        if (!freed) {
          // The front end has the platform and what did not change of the
          // outlines, and compiles every source again, as on a shared state.
          started = previous.state;
          moduleBytes = taken!.bytes;
        }
      }
      if (module != null ||
          _lastModuleEdited && !_edits.keptAlone ||
          gone?.key == moduleKey) {
        _editsKept = true;
        _edited.add(moduleId);
        if (module == null) {
          _collectable = min(_collectable + 1, 2 * _editsPerCollection);
        } else if (_spared.remove(moduleId)) {
          _collectable = 2 * _editsPerCollection;
        }
      }
      // Nothing may hold the old state while the module is compiled again.
      taken = previous = null;
      if (timing != null) {
        timing.fact('state', module != null ? 'module-kept' : 'module-fresh');
        if (module == null) {
          timing.reason(
            why ??
                (_keepsFirst(r, large: keepLarge)
                    ? 'module-new: the first request for this module (the '
                          'worker keeps up to ${_modules.budgetBytes >> 20} MB '
                          'of modules)'
                    : _edits.keptAlone
                    ? 'module-alone: the first request for this module '
                          'arrived alone'
                    : 'module-edited: the second request in a row that '
                          "changes only the module's own sources"),
          );
        }
      }
    }
    if (module == null &&
        seedFrom == null &&
        _makeRoom(r, moduleId == null ? stateKey : null)) {
      rssBefore = ProcessInfo.currentRss;
      timing?.lap('drop');
    }
    timing?.lap('read');
    final bool holdsModule = _served[stateKey]?.contains(r.output) ?? false;
    if (keepLarge) {
      final bool dropShared =
          moduleId != null &&
          module == null &&
          seedFrom == null &&
          _states.containsKey(stateKey);
      final List<String> uneditedIds = [
        for (final String id in _modules.uneditedKeys)
          if (id != moduleId) id,
      ];
      if (dropShared || uneditedIds.isNotEmpty) {
        if (dropShared) {
          // Both states must not stay live together while compiling a large module.
          _drop(
            stateKey,
            'module-large: a large module is compiled into a state of its own',
          );
        }
        for (final String id in uneditedIds) {
          // Clean builds must not pile up unedited states of large modules.
          _dropModule(id, 'module-unedited: another large module is compiled');
        }
        compactHeap();
        // What the drop frees is not part of what the module costs.
        rssBefore = ProcessInfo.currentRss;
        timing?.lap('drop');
      }
    } else if (moduleId != null &&
        module == null &&
        seedFrom == null &&
        (freed || holdsModule && _isLarge(r, groupFromBytes))) {
      // When a module is much, its old state and the shared state that holds it
      // go before it is compiled into a state of its own, not after.
      if (holdsModule) {
        _drop(
          stateKey,
          'module-edited: it held a module that now has a state of its own',
        );
      }
      compactHeap();
      // The old state is not part of what the new one costs.
      if (freed) rssBefore = ProcessInfo.currentRss;
      timing?.lap('drop');
    }
    if (moduleId == null) {
      if (_states.containsKey(stateKey)) {
        if (_poisoned.contains(stateKey)) {
          throw StateError('the front-end state was poisoned by a test');
        }
        timing?.fact('state', 'kept');
      } else {
        _served.remove(stateKey);
        _poisoned.remove(stateKey);
        final String? dropped = _dropped.remove(stateKey);
        if (timing != null) {
          timing
            ..fact('state', 'fresh')
            ..reason(
              dropped ??
                  (_requests == 0
                      ? 'cold-start: the first request of this worker'
                      : 'new: the first request for this target and '
                            'environment (the worker keeps $_maxStates)'),
            );
        }
      }
      if (keptRssCapMb > 0) _sourceBytes[stateKey] = _bytesOfSources(r);
      (_served[stateKey] ??= []).add(r.output!);
      if (_served[stateKey]!.length > _maxServed) {
        _served[stateKey]!.removeAt(0);
      }
    }
    timing?.fact('outlines', outlines.length);
    _seedReport = null;
    if (seedFrom != null) {
      module = await _seedModule(
        r,
        seedFrom,
        platform,
        packages,
        outlines,
        inputDigests,
        files,
        fileSystem,
        newTarget,
        seedChanged,
        moduleKey!,
        ownKey!,
        sourceDigests!,
      );
      timing?.lap('seed');
    }
    _keptErrors = module == null ? null : {};
    final sourceSet = r.sources.map(_collapseSlashes).toSet();
    final leftOut = <Uri, _LeftOut>{...?module?.leftOut};
    // The libraries a seed holds come from kernels, which know nothing of
    // their parts: a part is no entry point of them, the library is.
    var entryPoints = r.entry
        ? r.sources
        : module != null && module.seeded
        ? ([for (final Library library in module.libraries) library.importUri]
            ..sort((a, b) => '$a'.compareTo('$b')))
        : (r.sources.toList()..sort((a, b) => '$a'.compareTo('$b')));
    // The files of what the module leaves out, but for those that a library it
    // keeps has too: `web.dart` can say `part 'other.dart'` of a library.
    final gone = <Uri>{
      for (final _LeftOut library in leftOut.values)
        ...library.files.map(_collapseSlashes),
    };
    if (module != null && gone.isNotEmpty) {
      final Uri Function(Uri) fileOf = await _fileOf(module.state);
      for (final Library library in module.libraries) {
        gone.removeAll(_filesOf(library, fileOf).map(_collapseSlashes));
      }
      entryPoints = [
        for (final Uri uri in entryPoints)
          if (!gone.contains(_collapseSlashes(fileOf(uri)))) uri,
      ];
      timing?.fact('left', leftOut.length);
    }
    // Whether [module] is what [_compileGroups] made of most of the module.
    var grouped = false;
    var checked = false;
    final bool unedited =
        keepLarge &&
            module == null &&
            seedFrom == null &&
            !_lastModuleEdited ||
        module == null && _edits.keptAlone;
    final bool stripAll = keepLarge && unedited && !keepCycleBodies;
    final Map<Library, List<String>>? cachedCond =
        module != null || moduleId != null ? Map.identity() : null;

    /// Compiles the module once more, from a fresh state.
    Future<int> startOver(String reason) {
      final bool hadModule = module != null;
      if (moduleId case final String id when !grouped) {
        _dropModule(id, reason);
      } else {
        _drop(stateKey, reason);
      }
      if (keepLargeFromFirst) timing?.fact('start-over', 1);
      // Without what the module that goes away read in an earlier compile.
      _envReads = EnvReads();
      return _compile(
        r,
        digests,
        log,
        mode: mode,
        inGroups: !grouped,
        keepCycleBodies: keepCycleBodies || hadModule,
      );
    }

    if (keepLargeFromFirst && module != null && module.stripped.isNotEmpty) {
      timing?.fact('outline-state', 1);
      if (changed.isNotEmpty) {
        final Uri Function(Uri) fileOf = await _fileOf(module.state);
        final int expanded = _expandStrippedCycles(
          module.libraries,
          module.stripped,
          changed,
          fileOf,
        );
        if (expanded > 0) timing?.fact('cycle-again', expanded);
      }
    }

    while (true) {
      final out = StringBuffer();
      final errors = <fe.CfeDiagnosticMessage>[];
      final fe.InitializedCompilerState? kept = moduleId != null
          ? module?.state ?? started
          : _states.remove(stateKey);
      // What the front end had loaded of each input, to count what it loads.
      final List<Object?>? before = timing == null
          ? null
          : [for (final Uri dill in outlines) kept?.workerInputCache?[dill]];
      final fe.InitializedCompilerState state;
      if (module != null) {
        state = _reuseModule(module.state, fileSystem, newTarget(), outlines);
        changed.forEach(state.incrementalCompiler!.invalidate);
        timing?.fact('changed', changedSources);
      } else {
        state = await fe.initializeIncrementalCompiler(
          kept,
          {'target=${r.target}', 'track=${r.trackWidgetCreation}'},
          platform,
          packages,
          null,
          outlines,
          inputDigests,
          newTarget(),
          fileSystem,
          r.experiments,
          false,
          // The front end keeps the map of the state it reuses, which holds
          // equal defines: [_recorder] finds the one it reads.
          RecordingDefines(r.defines),
          trackNeededDillLibraries: true,
        );
      }
      if (module == null &&
          leftOut.isEmpty &&
          kept != null &&
          _partsOfDependencies(
            state,
            outlines,
          ).any({...entryPoints}.contains)) {
        if (moduleId != null) return await startOver(_dependencyPartReason);
        _drop(stateKey, _dependencyPartReason);
        return await _compile(
          r,
          digests,
          log,
          mode: mode,
          inGroups: inGroups,
          keepCycleBodies: keepCycleBodies,
        );
      }
      if (moduleId != null) {
        started = state;
      } else {
        _states[stateKey] = state;
        while (_states.length > _maxStates) {
          _drop(
            _states.keys.first,
            'evicted: requests for $_maxStates other targets or environments '
            'came since (the worker keeps $_maxStates)',
          );
          timing?.count('evicted');
        }
      }
      if (timing != null) {
        timing.count('passes');
        if (moduleId == null &&
            kept != null &&
            !identical(kept.incrementalCompiler, state.incrementalCompiler)) {
          timing.reason(
            'reset: the front end started over (the platform or an '
            'option changed)',
          );
        }
        timing.count(
          'loaded',
          [
            for (final (int i, Uri dill) in outlines.indexed)
              if (!identical(before![i], state.workerInputCache?[dill])) dill,
          ].length,
        );
        timing.lap('init');
      }
      _keepOneOutlinePerLibrary(state, [platform, ...outlines]);
      state.options.onDiagnostic = (fe.CfeDiagnosticMessage message) {
        fe.printDiagnosticMessage(message, out.writeln);
        if (message.severity == fe.CfeSeverity.error) {
          errors.add(message);
          _keptErrors?.add(message.codeName ?? 'no name');
        }
      };
      final compiler = state.incrementalCompiler!;
      final target = state.options.target! as _ReusedAsWritten;
      target.keepsLibraries = moduleId != null || grouped;
      // Compiled before the groups, only to know what the module leaves out.
      var first = const <Uri>[];
      Future<int> atOnce(String reason) {
        grouped = true;
        return startOver('groups: $reason');
      }

      if (module == null && !checked && inGroups && !r.entry) {
        final List<List<Uri>> groups;
        (:first, :groups) = await _groupsOf(
          r,
          state,
          entryPoints,
          platform,
          outlines,
          fileSystem,
        );
        if (first.isNotEmpty) {
          if (leftOut.isNotEmpty) return await atOnce(_dependencyPartReason);
          if (kept != null) return await startOver(_dependencyPartReason);
          timing?.fact('first', first.length);
        } else if (groups.isNotEmpty) {
          grouped = true;
          _keptErrors = {};
          try {
            module = await _compileGroups(
              r,
              state,
              groups,
              errors,
              keep: moduleId != null && !stripAll,
              key: moduleKey ?? '',
              sources: sourceDigests ?? const {},
            );
          } on _NotInGroups catch (e) {
            return await startOver('groups: ${e.reason}');
          }
          timing?.lap('grouped');
        }
      }
      if (module != null) {
        target.showAsWritten(
          module.libraries,
          trackWidgetCreation: r.trackWidgetCreation,
        );
      }
      // The libraries the front end reuses read the environment in the
      // compiles that built them, which the kept module recorded.
      if (module != null) _envReads.add(module.env);
      final IncrementalCompilerResult result;
      try {
        result = await _computeDelta(
          state,
          first.isEmpty ? entryPoints : first,
        );
      } on Object {
        // The front end reports a part that its library cannot take, and throws
        // when that part is an entry point too, as each source is. A state that
        // threw never answers again.
        if (!errors.any((e) => _refusedPartCodes.contains(e.codeName))) rethrow;
        if (first.isNotEmpty) return await atOnce('a part is refused');
        if (moduleId == null) {
          _drop(stateKey, 'refused-part: the front end threw at a part');
        }
        log.write(out);
        return 1;
      } finally {
        state.options.onDiagnostic = null;
      }
      timing?.lap('compile');
      final Component component = result.component;
      if (r.checkDummyParentsForTest) {
        _weakComponentsForTest.add(WeakReference(component));
        for (final WorkerInputComponent input
            in state.workerInputCache?.values ?? const []) {
          _weakComponentsForTest.add(WeakReference(input.component));
        }
        _mutateDummyParameterListsForTest(component);
      }
      final Map<Uri, Uri> fromDill = state.libraryToInputDill!;
      final translator = await state.processedOpts.getUriTranslator();
      Uri fileOf(Uri uri) => uri.isScheme('package')
          ? translator.translate(uri, false) ?? uri
          : uri;

      // The libraries this compile built from source, and which are the
      // module's own: its declared sources that no dependency defines.
      final List<Library> compiled = [
        for (final Library library in component.libraries)
          if (!library.importUri.isScheme('dart') &&
              !fromDill.containsKey(library.importUri))
            library,
      ];
      bool isOwn(Library library) =>
          r.entry || sourceSet.contains(_collapseSlashes(library.importUri));
      final List<Library> own = compiled.where(isOwn).toList();
      final ownSet = own.toSet();
      final Set<Library> reused = Set.identity();
      if (module != null) {
        // The front end reuses a library of the last compile, the very
        // node, only when none of its sources changed; one that did is a
        // state gone wrong, and the request starts over.
        for (final Library library in own) {
          if (!module.libraries.contains(library)) continue;
          reused.add(library);
          if (_filesOf(
            library,
            fileOf,
          ).any((Uri u) => changed.contains(_collapseSlashes(u)))) {
            return await startOver(
              'reused-wrong: the front end reused a library whose source '
              'changed; compiled again from a fresh state',
            );
          }
        }
        // Each source is in a library, is left out or is a dependency's; and what
        // is left out is in no library, as one that takes it up (an import of
        // it, or a part that had no library) may have made it fit.
        final placed = <Uri>{
          for (final Library library in own)
            ..._filesOf(library, fileOf).map(_collapseSlashes),
        };
        final Set<Uri> lost = {
          for (final Uri uri in r.sources) _collapseSlashes(fileOf(uri)),
        }.difference(placed).difference(gone);
        lost.removeAll(await _ofDependencies(lost, state, outlines));
        if (gone.any(placed.contains) || lost.isNotEmpty) {
          return await startOver(_leftOutReason);
        }
        // A file that is a part of two libraries is an error, which the front end
        // does not find when it reused one of them.
        final parts = <Uri>{};
        for (final Library library in own) {
          for (final Uri part in _filesOf(library, fileOf).skip(1)) {
            if (parts.add(_collapseSlashes(part))) continue;
            return await startOver(
              'part-of-two: $part is a part of two libraries; compiled again '
              'from a fresh state',
            );
          }
        }
        _carryMetadata(component, module.metadata, module.libraries, reused);
        timing?.fact('reused', reused.length);
      }

      final List<String> misspelled = await _misspelled(
        [
          for (final Uri dill in outlines)
            state.workerInputCache![dill]!.component,
        ],
        compiled,
        fromDill,
        fileSystem,
      );
      if (misspelled.isNotEmpty) {
        if (first.isNotEmpty) return await atOnce('a URI is misspelled');
        misspelled.forEach(log.writeln);
        return 1;
      }
      final Map<Library, _Undeclared> undeclared = await _undeclared(
        r,
        own,
        fromDill,
        fileSystem,
        (Uri uri) => translator.translate(uri, false),
        depLeftOut,
      );
      // An entry may not leave anything out: an undeclared file fails it. A
      // library module leaves the library out, naming the import (another
      // target of a package split across targets may declare the file).
      if (r.entry && undeclared.isNotEmpty) {
        _reportUndeclared(r, undeclared, depLeftOut).forEach(log.writeln);
        return 1;
      }
      // A module in groups was checked in its first pass, as one from scratch.
      if (r.checkImports && (module != null && !grouped || !checked)) {
        final List<String> violations = await _layering(
          r,
          own,
          fileSystem,
          reused: reused,
          previousUses: module?.uses,
          outCond: cachedCond,
        );
        if (violations.isNotEmpty) {
          if (first.isNotEmpty) return await atOnce('an import is refused');
          violations.forEach(log.writeln);
          return 1;
        }
      }
      checked = first.isEmpty;
      timing?.lap('check');
      if (r.entry) {
        if (errors.isNotEmpty) {
          log.write(out);
          _explainLeftOut(r, errors, depLeftOut).forEach(log.writeln);
          return 1;
        }
      } else {
        final kept = <fe.CfeDiagnosticMessage>[];
        final Map<Library, String>? bad = _unfit(
          r,
          compiled,
          ownSet,
          errors,
          depLeftOut,
          {for (final e in undeclared.entries) e.key: e.value.reason},
          kept,
          fileOf,
        );
        if (bad == null && module != null) {
          // The error is in a file that no library has, as when a file becomes a
          // part of a library that is left out.
          return await startOver(_leftOutReason);
        }
        if (first.isNotEmpty &&
            (bad == null || bad.isEmpty || kept.isNotEmpty)) {
          return await atOnce('an error');
        }
        if (bad == null) {
          log.write(out);
          return 1;
        }
        void explain(Library library, String reason) => log.writeln(
          '${library.fileUri} cannot be compiled for the target, and a '
          'library that compiles names it: $reason',
        );
        // An error of a library the module would keep is the module's own
        // mistake: it fails here, where it is, rather than in every module
        // and executable that reaches the library.
        if (kept.isNotEmpty) {
          for (final fe.CfeDiagnosticMessage error in kept) {
            fe.printDiagnosticMessage(error, log.writeln);
          }
          final listed = <Uri>{
            for (final Library library in own)
              if (!bad.containsKey(library))
                ..._filesOf(library, fileOf).skip(1),
          };
          for (final MapEntry(key: library, value: reason) in bad.entries) {
            if (listed.contains(library.fileUri)) explain(library, reason);
          }
          return 1;
        }
        if (bad.isNotEmpty &&
            module != null &&
            (!grouped || bad.keys.any(module.libraries.contains))) {
          return await startOver(_leftOutReason);
        }
        // A library that was left out stays out, and each pass leaves out one
        // more at least, so there are no more passes than libraries. What is
        // kept brings one back when it names the library's file as its part.
        final List<Library> back = [
          for (final Library library in own)
            if (leftOut.containsKey(library.importUri)) library,
        ];
        if (back.isNotEmpty &&
            bad.keys.every((e) => leftOut.containsKey(e.importUri))) {
          log.write(out);
          for (final Library library in back) {
            explain(library, leftOut[library.importUri]!.reason);
          }
          return 1;
        }
        if (bad.isNotEmpty) {
          for (final MapEntry<Library, String> entry in bad.entries) {
            final Library library = entry.key;
            leftOut[library.importUri] = (
              reason: entry.value,
              files: _filesOf(library, fileOf),
              sources: [
                library.importUri,
                for (final LibraryPart part in library.parts)
                  library.importUri.resolve(part.partUri),
              ],
              names: {
                for (final LibraryDependency dependency in library.dependencies)
                  for (final uri in [
                    dependency.targetLibrary.importUri,
                    dependency.targetLibrary.fileUri,
                  ])
                    _collapseSlashes(uri),
              },
            );
          }
          if (first.isNotEmpty) {
            for (final _LeftOut library in leftOut.values) {
              gone.addAll(library.files.map(_collapseSlashes));
            }
          }
          // Once more with exactly the libraries that are kept.
          entryPoints = {
            for (final Library library in own)
              if (!leftOut.containsKey(library.importUri)) library.importUri,
            if (first.isNotEmpty) ...entryPoints.toSet().difference({...first}),
          }.toList()..sort((a, b) => '$a'.compareTo('$b'));
          if (entryPoints.isNotEmpty) {
            if (grouped) {
              for (final _LeftOut library in leftOut.values) {
                gone.addAll(library.files.map(_collapseSlashes));
              }
              for (final Library library in own) {
                if (bad.containsKey(library)) continue;
                gone.removeAll(_filesOf(library, fileOf).map(_collapseSlashes));
              }
              // The groups stay; the rest is compiled again without these.
              for (final library in own) {
                if (module!.libraries.contains(library)) continue;
                state.incrementalCompiler!.invalidate(library.importUri);
              }
            }
            continue;
          }
          // Nothing is kept: the module is empty.
          await _write(r, component, [], leftOut, fileSystem, fileOf);
          _writeUnused(r, const []);
          if (r.envRecord != null) _recordNothingUsed(r);
          timing?.lap('write');
          return 0;
        }
      }

      // An entry point a dependency module defines (an app's `lib/main.dart`
      // that its library lists) is not compiled again: the program's `main`
      // is that library's, under the library's own URI, and the link reaches
      // its module through the entry's imports.
      Library? linkedMain;
      Procedure? linkedMainProcedure;
      if (r.entry &&
          r.sources.isNotEmpty &&
          !own.any((l) => l.importUri == r.sources.first)) {
        linkedMain = _dependencyLibrary(r.sources.first, component, [
          for (final Uri dill in outlines)
            state.workerInputCache![dill]!.component,
        ]);
        if (linkedMain == null) {
          log.writeln(
            '$_tool: the entry point ${r.sources.first} is neither a source '
            'of this compile nor a library of a dependency module.',
          );
          return 1;
        }
        linkedMainProcedure = _mainOf(linkedMain);
        if (linkedMainProcedure == null) {
          log.writeln(
            '$_tool: the entry point ${linkedMain.importUri} declares no '
            'top-level `main`.',
          );
          return 1;
        }
      }

      final neededLibraries = <Library>{
        ...result.neededDillLibraries!,
        // The module that defines the entry point is needed whatever the
        // front end read of it: the program's `main` is there.
        if (linkedMain != null) linkedMain,
      };
      final needed = <Uri?>{
        for (final Library library in neededLibraries)
          fromDill[library.importUri],
      };
      // The front end records what the libraries it compiled again used, not
      // what those it reused do: those are what the module's earlier compiles
      // recorded, against the same dependency outlines. When an import is gone,
      // what nothing in the module leads to any more is used by none.
      if (module != null) {
        final Set<Uri> gone = _imports(
          module.libraries.where((library) => !reused.contains(library)),
        ).difference(_imports(own.where((l) => !reused.contains(l))));
        final Set<Library>? led = gone.any(fromDill.containsKey)
            ? _ledTo(own, _outlineLibraries(fromDill, state))
            : null;
        needed.addAll(
          led == null
              ? module.needed
              : module.needed.intersection({
                  for (final Library library in led)
                    fromDill[library.importUri],
                }),
        );
      }
      // A constant of the module's own holds the values its class's const
      // constructor gave it, down its whole chain of super classes and
      // mixins: field initializers, initializer lists, defaults. The front
      // end marks a dependency needed when a constant reads one of its
      // static constants, not when it runs one of its constructors, so an
      // edit to a super class's const constructor in a module no other use
      // reaches would leave this module's constants stale. Read before the
      // write, which strips the libraries to their outline: a constant in a
      // body or in a non-const initializer is gone after it.
      //
      // The same walk collects what the module's own code names, bodies
      // included. With the names the module's own code looks up in scope
      // (`lookedUpNames`), it decides which library of a dependency whose
      // digests are inputs the module used (see [_usedOfDigests]); the
      // front end's own record is no guide there, as it holds every library
      // a barrel the module imports exports.
      final Map<String, _Listed> listed = _listedModules(r);
      // The dependency modules without them, of which the record of the
      // environment says what the compile used.
      final unlisted = <String>{
        if (r.envRecord != null)
          for (final String dir in outlineOf.keys)
            if (!listed.containsKey(dir)) dir,
      };
      final bool perLibrary = listed.isNotEmpty || unlisted.isNotEmpty;
      // A module that leaves libraries out names no unused input: an edit of
      // any may make one fit. A flavour cannot, so its record tells.
      final bool tellsUses = leftOut.isEmpty || r.envRecord != null;
      var named = const <Library>{};
      var constantClasses = const <Library>{};
      // What the walk and the scan below find in a library, for a kept
      // module: a library its next compile reuses finds the same.
      final Map<Library, _LibraryUses>? usesOf =
          module != null || moduleId != null ? Map.identity() : null;
      _LibraryUses? usesIn(Library library) => usesOf == null
          ? null
          : (usesOf[library] ??=
                (reused.contains(library) ? module?.uses[library] : null) ??
                _LibraryUses());
      if (tellsUses &&
          (perLibrary ||
              depModules.dirs.any((dir) => !needed.contains(outlineOf[dir])))) {
        final _ConstantClasses uses = usesOf == null
            ? _constantClasses(own)
            : _ConstantClasses.union([
                for (final Library library in own)
                  // Only the dependencies' libraries are kept: they are
                  // what is looked up, and they stay the same nodes while
                  // the module is kept, as its own need not.
                  usesIn(library)!.classes ??= _ConstantClasses.union(
                    [
                      _constantClasses([library]),
                    ],
                    (dependency) => fromDill.containsKey(dependency.importUri),
                  ),
              ]);
        for (final Library library in uses.libraries) {
          needed.add(fromDill[library.importUri]);
          neededLibraries.add(library);
        }
        named = uses.named;
        constantClasses = uses.libraries;
      }
      Set<String>? lookedUp;
      final exportsFrom = <String>{};
      final onlyImported = <Library>{};
      final withImport = <Library>{};
      final declaring = <Uri>{};
      var declaringUnknown = false;
      final onTypes = <Library>{};
      final Library? Function(Uri) libraryOf = _outlineLibraries(
        fromDill,
        state,
      );
      if (tellsUses &&
          (perLibrary ||
              depModules.dirs.any((dir) => !needed.contains(outlineOf[dir])))) {
        final dirOf = <Uri, String>{
          for (final MapEntry(key: String dir, value: Uri dill)
              in outlineOf.entries)
            dill: dir,
        };
        final ownUris = <Uri>{
          for (final Library library in own) library.importUri,
        };
        // The program's `main`, which the linked library may re-export.
        final names = <String>{if (linkedMain != null) 'main'};
        final identifiers = <String>{};
        final imported = <Library>{};
        var complete = true;
        for (final Library library in own) {
          final _LibraryUses? uses = usesIn(library);
          final LookedUp? found = uses != null && uses.scanned
              ? uses.names
              : lookedUpNames(
                  library,
                  _filesOf(library, fileOf),
                  (file) => switch (component.uriToSource[file]?.source) {
                    final Uint8List text when text.isNotEmpty => text,
                    _ => null,
                  },
                );
          uses
            ?..scanned = true
            ..names = found;
          if (found == null) {
            complete = false;
          } else {
            names.addAll(found.inScope);
            identifiers.addAll(found.identifiers);
          }
          // A library that re-exports a dependency's library exports each
          // name it gains: the whole of that module's names counts.
          for (final LibraryDependency dependency in library.dependencies) {
            final Uri targetUri = dependency.targetLibrary.importUri;
            if (targetUri.isScheme('dart') || ownUris.contains(targetUri)) {
              continue;
            }
            final Library? target = libraryOf(targetUri);
            if (target == null) {
              declaringUnknown = true;
              continue;
            }
            imported.add(target);
            if (dirOf[fromDill[targetUri]] case final String dir) {
              if (dependency.isExport) {
                exportsFrom.add(dir);
              } else {
                withImport.add(target);
              }
              if (listed.containsKey(dir) || unlisted.contains(dir)) {
                onlyImported.add(target);
              }
            }
          }
        }
        // A name looked up that the library exports is in a shard the module
        // reads, which changes when the library goes. When there is none,
        // only the library's digest tells whether the import still resolves.
        final checkExports = <Library>{...imported};
        if (linkedMain != null && !ownUris.contains(linkedMain.importUri)) {
          final Library? linked = libraryOf(linkedMain.importUri);
          if (linked == null) {
            declaringUnknown = true;
          } else {
            checkExports.add(linked);
          }
        }
        for (final Library library in checkExports) {
          try {
            for (final ExportedName entry in exportedNames(library)) {
              if (complete && !names.contains(entry.name)) continue;
              onlyImported.remove(library);
              if (entry.declaring.isScheme('dart') ||
                  ownUris.contains(entry.declaring)) {
                continue;
              }
              if (libraryOf(entry.declaring) == null) {
                declaringUnknown = true;
              } else {
                declaring.add(entry.declaring);
              }
            }
          } on StateError {
            declaringUnknown = true;
          }
        }
        // Whether an extension applies, and which of several does, depends
        // on the types of its `on` clause and bounds, which nothing else
        // names while it does not apply. Nothing names the extension either
        // where a constant it adds to a class is folded into the module.
        final types = _NamedLibraries();
        for (final Library library in imported) {
          for (final Extension extension in extensionsTried(
            library,
            complete ? identifiers : null,
          )) {
            types.libraries.add(extension.enclosingLibrary);
            extension.onType.accept(types);
            for (final TypeParameter parameter in extension.typeParameters) {
              parameter.bound.accept(types);
            }
          }
        }
        onTypes.addAll(types.libraries);
        // A source with no text (none should be) leaves every dependency's
        // outline governing.
        if (complete && perLibrary) lookedUp = names;
      }
      // The front end records the classes a compile asked about, each with all
      // its super types, and no extension type. So a module is needed too when
      // the outlines of what this one uses lead to a library of it that
      // declares an extension type. A constant of a dependency is folded and
      // names nothing: what declares a name looked up here counts as used.
      if (tellsUses &&
          depModules.dirs.any((dir) => !needed.contains(outlineOf[dir]))) {
        final Set<Library>? reached = declaringUnknown
            ? null
            : _outlineClosure({
                ...named,
                ...constantClasses,
                for (final Uri uri in declaring) ?libraryOf(uri),
                ...onTypes,
              }, libraryOf);
        needed.addAll(
          reached == null
              ? outlineOf.values
              : [
                  for (final Library library in reached)
                    if (library.extensionTypeDeclarations.isNotEmpty)
                      fromDill[library.importUri],
                ],
        );
      }

      final dirOfDill = <Uri, String>{
        for (final MapEntry(key: String dir, value: Uri dill)
            in outlineOf.entries)
          dill: dir,
      };
      final _ClosureRequest? closure = r.writeClosure && r.outline != null
          ? _ClosureRequest(
              depModules,
              {
                for (final MapEntry(key: Uri library, value: Uri dill)
                    in fromDill.entries)
                  if (dirOfDill[dill] case final String dir) '$library': dir,
              },
              {
                for (final String dir in depModules.dirs)
                  dir: indexRefs(parsedIndexes[dir]),
              },
              {
                for (final String dir in depModules.dirs)
                  if (isStaticIndex(parsedIndexes[dir])) dir,
              },
            )
          : null;
      _Written? written;
      try {
        await compiler.context.runInContext((_) async {
          _makeStable(component, compiled, fileOf);
          if (!r.entry) component.setMainMethodAndMode(null, true);
          if (linkedMainProcedure != null) {
            component.setMainMethodAndMode(linkedMainProcedure.reference, true);
          }
          written = await _write(
            r,
            component,
            own,
            leftOut,
            fileSystem,
            fileOf,
            linkedImports: [
              if (linkedMain != null) _key(linkedMain.fileUri, r),
            ],
            previous: () {
              if (module != null && r.dropWrittenForTest) {
                r.dropWrittenForTest = false;
                return null;
              }
              return module?.written;
            }(),
            reused: reused,
            keep: moduleId != null,
            closure: closure,
            stripped: module?.stripped ?? const {},
          );
        });
      } on _NotInGroups catch (e) {
        return await startOver('groups: ${e.reason}');
      }
      if (moduleKey != null &&
          (own.any(
                (state.options.target! as _ReusedAsWritten).hasExternalInMixin,
              ) ||
              r.trackWidgetCreation && own.any(_addsCreationLocation))) {
        _keepNoMore(r.output!, moduleKey);
        moduleId = null;
      } else if (moduleId == null) {
        _unkeepable.remove(r.output);
      }
      // What was left out was decided on everything the first pass read, which
      // the last one does not show: every input then counts as used.
      if (leftOut.isNotEmpty) _writeUnused(r, const []);
      if (tellsUses) {
        final Map<String, _Used> used = switch (lookedUp) {
          final Set<String> names => _usedOfDigests(
            r,
            {
              // A type that a member of an extension gives may have its name
              // nowhere here: these lead to it, and since the library of each
              // extension tried counts, that one's outline does too.
              ...named,
              // No program is known where the outlines of the others do not
              // lead to these. A constant holds what they give it, so they
              // are named.
              ...constantClasses,
              ...onTypes,
              for (final Uri uri in declaring) ?libraryOf(uri),
              if (linkedMain != null) linkedMain,
            },
            names,
            exportsFrom,
            onlyImported,
            onlyImported.difference(withImport),
            listed,
            unlisted,
            fromDill,
            outlineOf,
            state,
            allUsed: declaringUnknown,
          ),
          null => const {},
        };
        // A declared directory also stands for the modules it carries and the
        // compile read: it is used when one of them is, and then what its own
        // library digests say of its own libraries is not the whole of it.
        // The same holds of one that may take a source of this module over.
        final bool Function(String dir) sharesSources = _sharesSources(
          r,
          own,
          {
            for (final package in translator.packages.packages)
              package.name: package.root,
          },
          (Uri file) => translator.packages.packageOf(file)?.name,
          (String dir) => (
            component: listed[dir] == null && outlineOf[dir] != null
                ? state.workerInputCache![outlineOf[dir]]!.component
                : null,
            keys:
                listed[dir]?.kinds.keys ??
                (parsedIndexes[dir]!['excluded'] as List).cast<String>(),
          ),
        );
        final Set<String> copied = closure?.carried ?? const {};
        final wholeUsed = {
          ...copied,
          ...depModules.carriersOf(
            (String dir) =>
                needed.contains(outlineOf[dir]) ||
                copied.contains(dir) ||
                sharesSources(dir),
          ),
        };
        // The file also holds the defines: a compile that read nothing of its
        // environment is the same bytes under any other.
        final bool envRead = _envReads.all || _envReads.read.isNotEmpty;
        // No program is known where a module with a record reads a staged
        // source: what imports one is left out, and an entry has no record.
        bool inParts(String dir) =>
            !wholeUsed.contains(dir) &&
            !(stagedOf[dir] ?? const []).any(files.read.contains);
        _uses = {
          for (final String dir in unlisted)
            if (inParts(dir)) dir: ?used[dir]?.keys,
        };
        final unused = <String>[
          if (!envRead && r.inputModulesFile != null) r.inputModulesFile!,
          for (final String dir in r.inputModules)
            ..._unusedOfModule(
              dir,
              r.inputLibraryDigests[dir],
              listed[dir],
              needed:
                  needed.contains(outlineOf[dir]) || wholeUsed.contains(dir),
              readStaged: (stagedOf[dir] ?? const []).any(files.read.contains),
              used: wholeUsed.contains(dir) ? null : used[dir],
              shares: () => sharesSources(dir),
            ),
          if (r.entry)
            for (final String path in r.inputSources.toSet())
              if (!r.ownSourceFiles.contains(path) &&
                  !files.read.contains(_collapseSlashes(_fileUri(path, base))))
                path,
        ];
        if (leftOut.isEmpty) _writeUnused(r, unused);
        final onlyExported = <String>[
          for (final MapEntry(key: String dir, value: String root)
              in r.inputLibraryDigests.entries)
            if (inParts(dir))
              for (final String key in used[dir]?.exported ?? const {})
                '$root/$key',
        ];
        _unusedByFlavours = [
          if (leftOut.isNotEmpty)
            ..._withoutLeftOut(unused, unlisted, r, listed),
          ...onlyExported,
        ];
      }
      if (r.checkEnvKeys) {
        final String? err = _checkEnvKeysError(r);
        if (err != null) {
          log.writeln(err);
          if (moduleId != null) {
            _dropModule(
              moduleId,
              'env-keys: compiled module read undeclared environment key',
            );
          }
          return 1;
        }
      }
      Map<Library, _LibraryUses>? finalUses = usesOf;
      if (moduleId != null && cachedCond != null && cachedCond.isNotEmpty) {
        finalUses ??= Map.identity();
        for (final MapEntry<Library, List<String>> e in cachedCond.entries) {
          if (!ownSet.contains(e.key)) continue;
          (finalUses[e.key] ??=
                      (reused.contains(e.key) ? module?.uses[e.key] : null) ??
                      _LibraryUses())
                  .conditionalUris =
              e.value;
        }
      }
      if (moduleId != null) {
        final Set<Library> finalStripped;
        if (stripAll && written != null) {
          final bool covered =
              written!.groups.values.fold(
                0,
                (n, g) => n + g.libraries.length,
              ) ==
              own.length;
          if (covered) {
            final List<Library> toStrip = [
              for (final Library library in own)
                if (!(module?.stripped.contains(library) ?? false)) library,
            ];
            if (toStrip.isNotEmpty) {
              _stripBodies(toStrip, component);
              compactHeap();
            }
            finalStripped = Set.identity()..addAll(own);
          } else {
            finalStripped = module != null && module.stripped.isNotEmpty
                ? (Set.identity()
                    ..addAll(module.stripped.where(reused.contains)))
                : const {};
          }
        } else if (keepLargeFromFirst &&
            module != null &&
            module.stripped.isNotEmpty) {
          finalStripped = Set.identity()
            ..addAll(module.stripped.where(reused.contains));
        } else {
          finalStripped = module?.stripped ?? const {};
        }
        // What a module costs: what its compile added to the process when
        // it started over, or what it held on reuse, always at least what its
        // sources are worth (see [defaultModuleKbPerSource]).
        final int cost = max(
          moduleBytes > 0 ? moduleBytes : ProcessInfo.currentRss - rssBefore,
          sourceDigests!.length * _moduleBytesPerSource,
        );
        final dropped = _modules.put(
          moduleId,
          _ModuleState(
            moduleKey!,
            state,
            r.sources.toSet(),
            sourceDigests!,
            Set.identity()..addAll(own),
            needed,
            Map.of(component.metadata),
            written,
            finalUses ?? const {},
            EnvReads()..add(_envReads),
            stateKey: stateKey,
            ownKey: ownKey ?? '',
            leftOut: leftOut,
            stripped: finalStripped,
            seeded: module?.seeded ?? false,
            inputs: {
              for (final Uri dill in outlines) dill: inputDigests[dill]!,
            },
          ),
          cost,
          unedited: unedited,
        );
        _edits.setCost(moduleId, cost);
        if (keptRssCapMb > 0) _sourceBytes[moduleId] = _bytesOfSources(r);
        for (final String id in dropped) {
          _dropModule(
            id,
            id == moduleId
                ? 'module-unedited: the modules that are being edited fill the '
                      'budget of ${_modules.budgetBytes >> 20} MB'
                : _evictedReason,
          );
          timing?.count('evicted');
        }
        timing?.fact(
          'modules',
          '${_modules.length}/${_modules.totalBytes >> 20}MB',
        );
      }
      timing
        ?..lap('write')
        ..fact('hashed', _named.hashed);
      return 0;
    }
  }

  /// Whether the sources of [r] have [from] bytes or more, unless that is 0.
  bool _isLarge(Request r, int from) => from != 0 && _bytesOfSources(r) >= from;

  int _bytesOfSources(Request r) {
    var bytes = 0;
    for (final String path in r.inputSources) {
      bytes += max(0, File(path).statSync().size);
    }
    return bytes;
  }

  /// Learns [_heapPerSourceByte] from the [rss] after a collection, when the
  /// kept modules alone hold it. Modules that fit below [keptRssCapMb] teach
  /// nothing, nor do small ones: most of what the process holds is something
  /// else then.
  void _measureHeap(int rss) {
    if (rss < keptRssCapMb << 20) return;
    final int bytes = _keptSourceBytes;
    if (!_isLargePackage(bytes)) return;
    // Rounded up: what did not fit does not fit the next time.
    _heapPerSourceByte = max(_heapPerSourceByte, (rss / bytes).ceil());
  }

  /// Drops what does not fit below [keptRssCapMb] next to the whole of [r],
  /// before that is compiled: first the shared states that hold a large package
  /// and that [r] does not use, then kept modules in the order of eviction. They
  /// would go after the compile, and until then the worker would hold them and
  /// it. [stateKey] is the shared state that [r] uses, if any.
  ///
  /// A package below an eighth of the cap drops none: many small ones come
  /// between two edits of a large one. Nor does any without a limit below the
  /// cap: nothing would go after the compile either. Returns whether something
  /// went.
  bool _makeRoom(Request r, String? stateKey) {
    if (keptRssCapMb <= 0 || _modules.isEmpty) return false;
    if ((maxRssMb ?? keptRssCapMb) >= keptRssCapMb &&
        (evictOthersAboveMb ?? keptRssCapMb) >= keptRssCapMb) {
      return false;
    }
    final int own = _bytesOfSources(r);
    if (!_isLargePackage(own)) return false;
    final idle = <String, int>{
      for (final String key in _states.keys)
        if (_sourceBytes[key] case final int bytes
            when key != stateKey && _isLargePackage(bytes))
          key: bytes,
    };
    int beside = idle.values.fold(own, (int sum, int bytes) => sum + bytes);
    var dropped = 0;
    const reason =
        'max-rss: a package was compiled that does not fit next to it below '
        '--kept-rss-cap-mb';
    for (final MapEntry(:String key, value: int bytes) in idle.entries) {
      if (_fits(beside)) break;
      beside -= bytes;
      _drop(key, reason);
      dropped++;
    }
    for (final String id in _modules.evictionOrder.toList()) {
      if (_fits(beside)) break;
      _dropModule(id, reason);
      dropped++;
    }
    if (dropped == 0) return false;
    compactHeap();
    _timing?.fact('room', '$dropped');
    return true;
  }

  /// Whether [bytes] bytes of source take an eighth of [keptRssCapMb] or more.
  bool _isLargePackage(int bytes) =>
      bytes * _heapPerSourceByte >= keptRssCapMb << 17;

  /// Whether a module of [bytes] bytes of source fits below [keptRssCapMb] next
  /// to the kept ones.
  bool _fits(int bytes) =>
      (bytes + _keptSourceBytes) * _heapPerSourceByte < keptRssCapMb << 20;

  /// The bytes of the sources of all modules in [_modules].
  int get _keptSourceBytes => _modules.keys.fold(
    0,
    (int sum, String id) => sum + (_sourceBytes[id] ?? 0),
  );

  /// The groups to compile the sources [entryPoints] of [r] in, but for the
  /// last: none for a module that is compiled whole.
  ///
  /// Or the sources to compile `first`, with a new [state], as one of them names
  /// a part of a library of a dependency (see [_partsOfDependencies]): the
  /// module leaves something out, and the groups are of the rest.
  Future<({List<Uri> first, List<List<Uri>> groups})> _groupsOf(
    Request r,
    fe.InitializedCompilerState state,
    List<Uri> entryPoints,
    Uri platform,
    List<Uri> outlines,
    FileSystem fileSystem,
  ) async {
    if (_asked != null || !_isLarge(r, groupFromBytes)) {
      return (first: const <Uri>[], groups: const <List<Uri>>[]);
    }
    // The state may have compiled another package before, by whose packages file
    // it would still translate.
    await state.processedOpts.getUriTranslator(bypassCache: true);
    final Uri Function(Uri) fileOf = await _fileOf(state);
    final Set<Uri> parts = _partsOfDependencies(state, outlines).toSet();
    final sources = <GroupSource>[];
    for (final Uri uri in entryPoints) {
      final FileSystemEntity file = fileSystem.entityForUri(fileOf(uri));
      if (!await file.exists()) continue;
      final Uint8List text = await file.readAsBytes();
      sources.add((
        uri: uri,
        bytes: text.length,
        // A part of a dependency's library goes last, with what names it.
        directives: parts.contains(uri) ? null : directivesOf(text),
      ));
    }
    final inPlatform = <String, Library>{
      for (final Library library
          in state.workerInputCache![platform]!.component.libraries)
        if (library.importUri.isScheme('dart')) library.importUri.path: library,
    };
    final Map<Uri, Uri> fromDill = state.libraryToInputDill!;
    final Set<Uri> named = entryPoints.toSet();
    final (:List<List<Uri>> groups, :List<Uri> last) = groupSources(
      sources,
      groupBytes: groupBytes,
      isThere: (Uri uri) {
        if (uri.isScheme('dart')) {
          return inPlatform[uri.path]?.importability == Importability.always;
        }
        named.add(uri);
        return fromDill.containsKey(uri);
      },
      valueOf: (String key) => key.startsWith('dart.library.')
          ? (inPlatform[key.substring('dart.library.'.length)]
                        ?.conditionalImportSupported ??
                    false
                ? 'true'
                : null)
          // The front end reads no other key here, not even a define.
          : '',
    );
    // All groups but the first are compiled against the dependencies again.
    if (named.any(parts.contains)) {
      return (
        // In the order of a compile at once, which that of what is written is.
        first: entryPoints.where(last.toSet().contains).toList(),
        groups: const <List<Uri>>[],
      );
    }
    _timing
      ?..fact('groups', groups.length)
      ..fact('last', last.length);
    // The last group is compiled with the module.
    if (last.isEmpty && groups.isNotEmpty) groups.removeLast();
    return (first: const <Uri>[], groups: groups);
  }

  /// One compile of the front end that [state] holds, which notes what it reads
  /// of the environment.
  Future<IncrementalCompilerResult> _computeDelta(
    fe.InitializedCompilerState state,
    List<Uri> entryPoints,
  ) async {
    final RecordingDefines? recorder = _recorder(state);
    if (recorder == null) _envReads.all = true;
    recorder
      ?..read.clear()
      ..codeRead.clear()
      ..all = false
      ..armed = true;
    try {
      return await state.incrementalCompiler!.computeDelta(
        entryPoints: entryPoints,
        fullComponent: true,
        trackNeededDillLibraries: true,
      );
    } finally {
      (state.options.target! as _ReusedAsWritten).showAsCompiled();
      if (recorder != null) {
        recorder.armed = false;
        _envReads.addRecorded(recorder);
      }
    }
  }

  /// Compiles [groups] of the module's sources one after another on [state],
  /// so that the bodies of only one group are in memory at a time: the kernels
  /// of a group are written, and its libraries reduced to their outline, which
  /// is all that a library that imports them reads. The caller compiles the
  /// rest as it does the edit of a kept module, and writes the bytes that a
  /// compile of the whole module gives (but see issue 1789).
  ///
  /// To [keep] the state for the next edits, the libraries of an import cycle
  /// keep their bodies: they share a kernel, so an edit of one writes them all.
  ///
  /// Throws [_NotInGroups] when a group cannot be compiled by itself: it has an
  /// error, needs a file that is in no group before, or has a library that a
  /// later one must not reuse (see [_ModuleState]).
  Future<_ModuleState> _compileGroups(
    Request r,
    fe.InitializedCompilerState state,
    List<List<Uri>> groups,
    List<fe.CfeDiagnosticMessage> errors, {
    required bool keep,
    required String key,
    required Map<String, String> sources,
  }) async {
    final target = state.options.target! as _ReusedAsWritten;
    target.keepsLibraries = true;
    final Map<Uri, Uri> fromDill = state.libraryToInputDill!;
    final Uri Function(Uri) fileOf = await _fileOf(state);
    final entryPoints = <Uri>[];
    final Set<Library> libraries = Set.identity();
    final Set<Library> stripped = Set.identity();
    final needed = <Uri?>{};
    final uses = Map<Library, _LibraryUses>.identity();
    var metadata = <String, MetadataRepository<dynamic>>{};
    _Written? written;
    for (final List<Uri> group in groups) {
      final Set<Uri> inGroup = group.map(_collapseSlashes).toSet();
      entryPoints
        ..addAll(group)
        ..sort((a, b) => '$a'.compareTo('$b'));
      target.showAsWritten(
        libraries,
        trackWidgetCreation: r.trackWidgetCreation,
      );
      final IncrementalCompilerResult result;
      try {
        result = await _computeDelta(state, entryPoints);
      } on Object {
        if (errors.isEmpty) rethrow;
        throw _NotInGroups('an error (${errors.first.codeName})');
      }
      final Component component = result.component;
      final Set<Library> reused = Set.identity();
      final done = <Library>[];
      for (final Library library in component.libraries) {
        if (library.importUri.isScheme('dart') ||
            fromDill.containsKey(library.importUri)) {
          continue;
        }
        if (libraries.contains(library)) {
          reused.add(library);
          continue;
        }
        if (!inGroup.contains(_collapseSlashes(library.importUri))) {
          throw _NotInGroups('${library.importUri} came with another group');
        }
        if (target.hasExternalInMixin(library) ||
            r.trackWidgetCreation && _addsCreationLocation(library)) {
          throw _NotInGroups('${library.importUri} cannot be kept');
        }
        done.add(library);
      }
      if (errors.isNotEmpty) {
        throw _NotInGroups('an error (${errors.first.codeName})');
      }
      if (reused.length != libraries.length) {
        throw _NotInGroups('a library of an earlier group was not kept');
      }
      final placed = <Uri>{
        for (final library in done)
          ..._filesOf(library, fileOf).map(_collapseSlashes),
      };
      final Set<Uri> files = {
        for (final Uri uri in group) _collapseSlashes(fileOf(uri)),
      };
      if (placed.length != files.length || !placed.containsAll(files)) {
        throw const _NotInGroups('the libraries of a group are not its files');
      }
      for (final Library library in result.neededDillLibraries!) {
        needed.add(fromDill[library.importUri]);
      }
      _carryMetadata(component, metadata, libraries, reused);
      metadata = Map.of(component.metadata);
      await state.incrementalCompiler!.context.runInContext((_) async {
        _makeStable(component, done, fileOf);
        component.setMainMethodAndMode(null, true);
        written ??= _Written(component);
        _writeGroup(component, done, written!, [
          if (!r.embedSources)
            for (final library in [...libraries, ...done])
              ..._filesOf(library, fileOf),
        ]);
      });
      for (final library in done) {
        uses[library] = _LibraryUses()
          ..classes = _ConstantClasses.union([
            _constantClasses([library]),
          ], (dependency) => fromDill.containsKey(dependency.importUri));
      }
      final List<Library> noMore = keep
          ? [
              for (final List<Library> cycle in _stronglyConnected(done))
                if (cycle.length == 1) cycle.single,
            ]
          : done;
      _stripBodies(noMore, component);
      stripped.addAll(noMore);
      libraries.addAll(done);
      compactHeap();
    }
    return _ModuleState(
      key,
      state,
      r.sources.toSet(),
      sources,
      libraries,
      needed,
      metadata,
      written,
      uses,
      // The request's own record has what the groups read.
      EnvReads(),
      stripped: stripped,
    );
  }

  /// Serializes the kernels of the libraries [done], a group of the module,
  /// into [written], as [_write] writes those of a whole module: without the
  /// text of the files [textless].
  void _writeGroup(
    Component component,
    List<Library> done,
    _Written written,
    List<Uri> textless,
  ) {
    final position = <Library, int>{
      for (final (int i, Library library) in component.libraries.indexed)
        library: i,
    };
    _withTextless(component, textless, () {
      final fingerprinter = _SourceFingerprinter();
      for (final List<Library> group in _stronglyConnected(done)) {
        group.sort((a, b) => position[a]!.compareTo(position[b]!));
        final seen = <_SourceEntry>[];
        final Uint8List bytes = _serializeGroup(
          component,
          group,
          seen: seen,
          fingerprinter: fingerprinter,
        );
        written.groups[group.first] = _Kept(group, seen, bytes: bytes);
        for (final library in group) {
          library.parent = component;
        }
      }
    });
  }

  /// Reduces [libraries] to their outline for good, and drops what
  /// [component]'s metadata says of the rest.
  static void _stripBodies(List<Library> libraries, Component component) {
    libraries.forEach(stripToOutline);
    final left = _AllNodes();
    for (final library in libraries) {
      library.accept(left);
    }
    final Set<Library> gone = libraries.toSet();
    for (final MetadataRepository<dynamic> repository
        in component.metadata.values) {
      repository.mapping.removeWhere(
        (Node node, _) =>
            node is TreeNode &&
            !left.nodes.contains(node) &&
            gone.contains(_libraryOf(node)),
      );
    }
  }

  static Library? _libraryOf(TreeNode node) {
    TreeNode? at = node;
    while (at != null && at is! Library) {
      at = at.parent;
    }
    return at as Library?;
  }

  /// The module [from] was, compiled for [r] from a seed: its last kernels,
  /// loaded as modules beside the new dependency outlines in a front-end
  /// state of their own, with the libraries a dependency edit can reach (see
  /// [_probeAffected]) invalidated, so the front end compiles those and what
  /// imports them from source and leaves the rest as the kernels hold them.
  /// The caller finishes the request on that state as on a kept module's: the
  /// libraries of the kernels are the ones it reuses, and write the bytes they
  /// were written with.
  ///
  /// Null when the seed cannot decide, and the request starts over; the
  /// timing line says why (`seedskip`, `seedfail`).
  Future<_ModuleState?> _seedModule(
    Request r,
    _ModuleState from,
    Uri platform,
    Uri packages,
    List<Uri> outlines,
    Map<Uri, List<int>> inputDigests,
    _DeclaredFileSystem files,
    FileSystem fileSystem,
    Target Function() newTarget,
    Set<Uri> changedFiles,
    String moduleKey,
    String ownKey,
    Map<String, String> sourceDigests,
  ) async {
    final WorkerTiming? timing = _timing;
    final started = Stopwatch()..start();
    final _Written? last = from.written;
    if (last == null ||
        last.groups.isEmpty ||
        last.groups.values.any((_Kept kept) => kept.bytes == null) ||
        last.groups.values.fold(0, (n, kept) => n + kept.libraries.length) !=
            from.libraries.length) {
      timing?.fact('seedskip', 'no-kernels: the last compile kept none');
      return null;
    }
    if (from.uses.length != from.libraries.length ||
        from.uses.values.any((_LibraryUses uses) => !uses.scanned)) {
      timing?.fact('seedskip', 'no-used-sets: a library was never scanned');
      return null;
    }
    final seeds = <Uri>[];
    final digests = {...inputDigests};
    // Only an outline whose digest changed can hold a library that did.
    final List<Uri> edited = [
      for (final Uri dill in outlines)
        if (!_sameObjects(from.inputs[dill], inputDigests[dill])) dill,
    ];
    final Map<Uri, Library> oldDeps = {
      for (final Uri dill in edited)
        if (from.state.workerInputCache![dill] case final input?)
          for (final Library library in input.component.libraries)
            library.importUri: library,
    };
    final Map<Uri, String> oldHash = {
      for (final MapEntry(key: Uri uri, value: Library library)
          in oldDeps.entries)
        uri: _outlineHash(library),
    };
    try {
      // The decision first, on the new outlines alone: what the seeds cost to
      // load (a kernel each, digested and read) is not spent on a module the
      // closure sends back to start over.
      final fe.InitializedCompilerState decision = await fe
          .initializeIncrementalCompiler(
            null,
            {'target=${r.target}', 'track=${r.trackWidgetCreation}'},
            platform,
            packages,
            null,
            outlines,
            inputDigests,
            newTarget(),
            fileSystem,
            r.experiments,
            false,
            RecordingDefines(r.defines),
            trackNeededDillLibraries: true,
          );
      final cache = decision.workerInputCache!;
      final changed = <Uri>{};
      // The libraries of [changed], and those whose classes only moved in
      // their source: what is copied out of them (a mixin's members, with
      // their offsets) is different too.
      final copied = <Uri>{};
      final newUris = <Uri>{};
      for (final Uri dill in edited) {
        for (final Library library in cache[dill]!.component.libraries) {
          newUris.add(library.importUri);
          if (oldHash[library.importUri] != _outlineHash(library)) {
            changed.add(library.importUri);
          }
          final Library? before = oldDeps[library.importUri];
          if (before == null || offsetsOf(before) != offsetsOf(library)) {
            copied.add(library.importUri);
          }
        }
      }
      changed.addAll(oldDeps.keys.where((Uri uri) => !newUris.contains(uri)));
      copied.addAll(changed);
      final Uri Function(Uri) fileOf = await _fileOf(decision);
      final Set<Uri> affected = await _probeAffected(
        from,
        oldDeps,
        cache,
        outlines,
        changed,
        copied,
        changedFiles,
        fileSystem,
        fileOf,
      );
      // A library that keeps its offsets (it declares a class that can be
      // mixed in) is written from the compile that made it.
      for (final Library library in from.libraries) {
        if (library.classes.any(canBeMixedIn)) affected.add(library.importUri);
      }
      // A named mixin application (`class A = B with M;`) of a changed
      // dependency's mixin is written with the canonical names the compile
      // that made it had loaded, which a state started from a seed has not
      // (the kernels differ in that table alone): start over.
      for (final Library library in from.libraries) {
        for (final Class declared in library.classes) {
          final Class? mixin = declared.isAnonymousMixin
              ? null
              : _appliedMixin(declared);
          if (mixin != null &&
              copied.contains(mixin.enclosingLibrary.importUri)) {
            timing?.fact(
              'seedskip',
              'mixin-application: ${declared.name} of ${library.importUri}',
            );
            return null;
          }
        }
      }
      final Set<Uri> closure = _importerClosure(from.libraries, affected);
      timing
        ?..fact('seedclosure', '${closure.length}/${from.libraries.length}')
        ..fact('seedaffected', affected.length)
        ..fact('seedchanged', changed.length);
      if (closure.length * 100 >
          depEditClosurePercent * from.libraries.length) {
        // What imports an affected library compiles again: past that share
        // of the module, starting over costs about what the seed does.
        timing?.fact('seedskip', 'closure: over $depEditClosurePercent%');
        return null;
      }
      // A kernel has a library as it was compiled, not as it was written.
      final target = from.state.options.target! as _ReusedAsWritten;
      if (r.trackWidgetCreation ||
          from.libraries.any(
            (library) =>
                !closure.contains(library.importUri) &&
                target.hasWrittenDefaults(library),
          )) {
        timing?.fact('seedskip', 'as-written: a kernel lacks what was written');
        return null;
      }
      timing?.fact('seeddecide', '${started.elapsedMilliseconds}ms');
      for (final (int i, _Kept kept) in last.groups.values.indexed) {
        final seed = Uri.parse('file:///rdf-seed/$i.dill');
        seeds.add(seed);
        files.memory[seed] = kept.bytes!;
        files.declared.add(seed);
        digests[seed] = sha256Of(kept.bytes!);
      }
      final fe.InitializedCompilerState state = await fe
          .initializeIncrementalCompiler(
            null,
            {'target=${r.target}', 'track=${r.trackWidgetCreation}'},
            platform,
            packages,
            null,
            [...outlines, ...seeds],
            digests,
            newTarget(),
            fileSystem,
            r.experiments,
            false,
            RecordingDefines(r.defines),
            trackNeededDillLibraries: true,
          );
      _keepOneOutlinePerLibrary(state, [platform, ...outlines, ...seeds]);
      final compiler = state.incrementalCompiler!;
      final List<Uri> entries = [
        // The libraries, not the sources: a part file is not an entry.
        for (final Library library in from.libraries) library.importUri,
      ]..sort((a, b) => '$a'.compareTo('$b'));
      // The front end decides what to reuse before it loads the modules it
      // is given, so the first compile only loads the seed, and the second
      // one invalidates (as a hot reload does).
      await compiler.computeDelta(
        entryPoints: entries,
        fullComponent: true,
        trackNeededDillLibraries: true,
      );
      timing?.fact('seedload', '${started.elapsedMilliseconds}ms');
      affected.forEach(compiler.invalidate);
      (state.options.target! as _ReusedAsWritten).keepsLibraries = true;
      final errors = <fe.CfeDiagnosticMessage>[];
      state.options.onDiagnostic = (fe.CfeDiagnosticMessage message) {
        if (message.severity == fe.CfeSeverity.error) errors.add(message);
      };
      final IncrementalCompilerResult result;
      try {
        result = await compiler.computeDelta(
          entryPoints: entries,
          fullComponent: true,
          trackNeededDillLibraries: true,
        );
      } finally {
        state.options.onDiagnostic = null;
      }
      final Component component = result.component;
      if (r.checkDummyParentsForTest) {
        _weakComponentsForTest.add(WeakReference(component));
        for (final WorkerInputComponent input
            in state.workerInputCache?.values ?? const []) {
          _weakComponentsForTest.add(WeakReference(input.component));
        }
        _mutateDummyParameterListsForTest(component);
      }
      final Set<Uri> ownUris = {
        for (final Library library in from.libraries) library.importUri,
      };
      final List<Library> own = [
        for (final Library library in component.libraries)
          if (ownUris.contains(library.importUri)) library,
      ];
      if (errors.isNotEmpty || own.length != ownUris.length) {
        // The request compiles from scratch and reports what is wrong, as it
        // would without the seed.
        timing?.fact(
          'seedskip',
          'errors: the seed compile ${errors.isNotEmpty ? 'failed' : 'lost a library'}',
        );
        return null;
      }
      final Set<Library> seedNodes = Set.identity()
        ..addAll([
          for (final Uri seed in seeds)
            ...state.workerInputCache![seed]!.component.libraries,
        ]);
      final Set<Library> unaffected = Set.identity()
        ..addAll(own.where(seedNodes.contains));
      timing
        ?..fact('seedlibs', '${own.length}/${ownUris.length}')
        ..fact('seedrecompiled', own.length - unaffected.length);
      // What the last compile wrote and found of each library the seed
      // keeps, by its new node.
      final _Written written = _Written(component);
      final uses = Map<Library, _LibraryUses>.identity();
      final byUri = {
        for (final Library library in own) library.importUri: library,
      };
      for (final Library old in from.libraries) {
        final Library? now = byUri[old.importUri];
        if (now == null || !unaffected.contains(now)) continue;
        final _LibraryUses before = from.uses[old]!;
        // Its constant classes name nodes of the old outlines: found again.
        uses[now] = _LibraryUses()
          ..scanned = true
          ..names = before.names;
        if (last.digests[old] case final _Kept kept?) {
          written.digests[now] = _Kept(
            [now],
            const [],
            digest: kept.digest,
            whole: kept.whole,
          );
        }
      }
      for (final _Kept kept in last.groups.values) {
        // In the order the kernel holds them, by file: [_makeStable] puts
        // the module's libraries in that order before each write, and
        // [_write] looks a group up by the first and compares the order. The
        // seed's component is not sorted yet, so its order is no guide.
        final List<Library> now = [
          for (final Library library in kept.libraries)
            byUri[library.importUri]!,
        ];
        if (!now.every(unaffected.contains)) continue;
        written.groups[now.first] = _Kept(now, const [], bytes: kept.bytes);
      }
      final Set<Uri?> needed = {
        for (final Uri? dill in from.needed)
          if (dill != null && outlines.contains(dill)) dill,
        for (final Library library in result.neededDillLibraries!)
          if (state.libraryToInputDill![library.importUri] case final Uri dill
              when outlines.contains(dill))
            dill,
      };
      _seedReport =
          'seed: ${affected.length} affected of ${own.length} libraries '
          '(${[...affected.map((Uri u) => u.pathSegments.last)].take(8).join(', ')}), '
          'dependency libraries changed: '
          '${[...changed.map((Uri u) => '$u')].take(8).join(', ')}';
      timing?.fact('seed', depEditRule);
      return _ModuleState(
        moduleKey,
        state,
        r.sources.toSet(),
        sourceDigests,
        Set.identity()..addAll(own),
        needed,
        Map.of(component.metadata),
        written,
        uses,
        EnvReads()..add(from.env),
        ownKey: ownKey,
        seeded: true,
        inputs: {for (final Uri dill in outlines) dill: inputDigests[dill]!},
      );
    } on Object catch (error) {
      timing?.fact('seedskip', 'failed: ${error.runtimeType}');
      return null;
    } finally {
      timing?.fact('seedms', '${started.elapsedMilliseconds}ms');
      for (final Uri seed in seeds) {
        files.memory.remove(seed);
        files.declared.remove(seed);
      }
    }
  }

  /// The libraries of [from] a request invalidates under [depEditRule], of
  /// the dependency libraries in [changed] (by import URI, with their older
  /// outlines in [oldDeps] and the ones [outlines] load in [cache]) and the
  /// sources in [changedFiles].
  Future<Set<Uri>> _probeAffected(
    _ModuleState from,
    Map<Uri, Library> oldDeps,
    Map<Uri, WorkerInputComponent> cache,
    List<Uri> outlines,
    Set<Uri> changed,
    Set<Uri> copied,
    Set<Uri> changedFiles,
    FileSystem fileSystem,
    Uri Function(Uri) fileOf,
  ) async {
    final affected = <Uri>{
      for (final Library library in from.libraries)
        if (_filesOf(
          library,
          fileOf,
        ).any((Uri u) => changedFiles.contains(_collapseSlashes(u))))
          library.importUri,
    };
    if (depEditRule == 'direct') {
      for (final Library library in from.libraries) {
        final named = _NamedLibraries()..collect(library);
        if (named.libraries.any((l) => changed.contains(l.importUri)) ||
            library.dependencies.any(
              (d) => changed.contains(d.targetLibrary.importUri),
            )) {
          affected.add(library.importUri);
        }
      }
      return affected;
    }
    if (depEditRule != 'used' && depEditRule != 'used-no-negative') {
      throw ArgumentError('unknown --dep-edit-rule=$depEditRule');
    }
    final newDeps = <Uri, Library>{
      for (final Uri dill in outlines)
        for (final Library library in cache[dill]!.component.libraries)
          library.importUri: library,
    };
    final changedDecls = <String>{};
    final gone = <String>{}; // names of declarations that changed or went
    final added = <String>{};
    final renamed = <Uri>{}; // libraries whose exported names changed
    final interfaces = InterfaceChanges();
    for (final Uri uri in changed) {
      final Library? before = oldDeps[uri];
      final Library? after = newDeps[uri];
      interfaces.compare(uri, before, after);
      final Map<String, String> was = before == null
          ? {}
          : declarationTexts(before);
      final Map<String, String> now = after == null
          ? {}
          : declarationTexts(after);
      for (final String key in {...was.keys, ...now.keys}) {
        if (was[key] == now[key]) continue;
        changedDecls.add('$uri|$key');
        final String name = key.substring(key.lastIndexOf(' ') + 1);
        (was.containsKey(key) ? gone : added).add(name);
        if (key.startsWith('extension ') && !key.startsWith('extension type')) {
          for (final Library? library in [before, after]) {
            for (final Extension extension
                in library?.extensions ?? <Extension>[]) {
              if ('extension ${extension.name}' != key) continue;
              for (final ExtensionMemberDescriptor member
                  in extension.memberDescriptors) {
                (was.containsKey(key) ? gone : added).add(member.name.text);
              }
            }
          }
        }
      }
      final oldNames = <String>{
        for (final ExportedName e
            in before == null ? [] : exportedNames(before))
          '${e.name} ${e.kind} ${e.declaring}',
      };
      final newNames = <String>{
        for (final ExportedName e in after == null ? [] : exportedNames(after))
          '${e.name} ${e.kind} ${e.declaring}',
      };
      for (final String entry in oldNames.difference(newNames)) {
        gone.add(entry.split(' ').first);
      }
      for (final String entry in newNames.difference(oldNames)) {
        added.add(entry.split(' ').first);
      }
      if (oldNames.length != newNames.length ||
          !oldNames.containsAll(newNames)) {
        renamed.add(uri);
      }
    }
    if (interfaces.any) {
      interfaces.follow([...newDeps.values, ...oldDeps.values]);
      changedDecls.addAll(interfaces.reached);
    }
    final Set<String> names = depEditRule == 'used'
        ? {...gone, ...added, ...interfaces.memberNames}
        : gone;
    _timing
      ?..fact('seeddecls', changedDecls.length)
      ..fact('seednames', '+${added.length}-${gone.length}');
    // The names of a library reach another through an import, and through
    // the exports of the libraries between them: only a library with an
    // import or an export of one of [seen] can find a name that is new or
    // gone, so only those are read for the names they look up.
    final Set<Uri> seen = {...changed};
    final exporters = <Uri, List<Uri>>{};
    final importers = <Uri, List<Uri>>{};
    for (final Library library in [
      ...from.libraries,
      ...newDeps.values,
      ...oldDeps.values,
    ]) {
      for (final LibraryDependency dependency in library.dependencies) {
        (importers[dependency.targetLibrary.importUri] ??= []).add(
          library.importUri,
        );
        if (dependency.isExport) {
          (exporters[dependency.targetLibrary.importUri] ??= []).add(
            library.importUri,
          );
        }
      }
    }
    final List<Uri> queue = [...seen];
    while (queue.isNotEmpty) {
      for (final Uri exporter in exporters[queue.removeLast()] ?? <Uri>[]) {
        if (seen.add(exporter)) queue.add(exporter);
      }
    }
    // A type reaches a library through the signatures of what it imports, so
    // a changed interface can be met by any library that imports its library,
    // again and again. A changed header (a supertype, a bound) or a member
    // that is used without its name changes what a library infers from a type
    // it never names: those libraries are all compiled again.
    final Set<Uri> typeSeen = _importersOf(interfaces.libraries, importers);
    final Set<Uri> wide = interfaces.implicitChanged
        ? typeSeen
        : _importersOf({
            for (final String key in interfaces.headersReached)
              Uri.parse(key.substring(0, key.indexOf('|'))),
          }, importers);
    _timing?.fact('seedtypes', '${typeSeen.length}/${wide.length}');
    final refsWatch = Stopwatch();
    final scanWatch = Stopwatch();
    for (final Library library in from.libraries) {
      if (affected.contains(library.importUri)) continue;
      if (wide.contains(library.importUri) || _copiesFrom(library, copied)) {
        affected.add(library.importUri);
        continue;
      }
      // What a library exports of another's names changes with them.
      if (library.dependencies.any(
        (d) => d.isExport && renamed.contains(d.targetLibrary.importUri),
      )) {
        affected.add(library.importUri);
        continue;
      }
      refsWatch.start();
      final refs = _ReferencedDecls()..collect(library);
      final bool refers = refs.keys.any(changedDecls.contains);
      refsWatch.stop();
      if (refers) {
        affected.add(library.importUri);
        continue;
      }
      if (!typeSeen.contains(library.importUri) &&
          !library.dependencies.any(
            (d) => seen.contains(d.targetLibrary.importUri),
          )) {
        continue;
      }
      scanWatch.start();
      final sources = <Uri, Uint8List>{
        for (final Uri file in _filesOf(library, fileOf))
          file: await fileSystem.entityForUri(file).readAsBytes(),
      };
      final Set<String>? identifiers = identifiersOf(
        _filesOf(library, fileOf),
        (file) => sources[file],
      );
      scanWatch.stop();
      if (identifiers == null || identifiers.any(names.contains)) {
        affected.add(library.importUri);
      }
    }
    _timing
      ?..fact('seedrefs', '${refsWatch.elapsedMilliseconds}ms')
      ..fact('seedscan', '${scanWatch.elapsedMilliseconds}ms');
    return affected;
  }

  /// The mixin [declared] applies, if it does.
  Class? _appliedMixin(Class declared) =>
      declared.mixedInClass ??
      (declared.isEliminatedMixin && declared.implementedTypes.isNotEmpty
          ? declared.implementedTypes.last.classNode
          : null);

  /// Whether a class of [library] holds a copy of something a library of
  /// [changed] declares, with its file offsets, whatever else changed: a mixin
  /// applied in its chain of superclasses (the front end copies the mixin's
  /// members into the application class), or a superclass of that chain that
  /// declares a constructor with a default value (a forwarding constructor
  /// or a super parameter copies it). Such a library names nothing that
  /// changed, so only its kernel says so.
  bool _copiesFrom(Library library, Set<Uri> changed) {
    for (final Class declared in library.classes) {
      for (Class? at = declared; at != null; at = at.superclass) {
        final Class? mixin = _appliedMixin(at);
        if (mixin != null &&
            changed.contains(mixin.enclosingLibrary.importUri)) {
          return true;
        }
        final Class? parent = at.superclass;
        if (parent != null &&
            changed.contains(parent.enclosingLibrary.importUri) &&
            parent.constructors.any(
              (Constructor constructor) =>
                  declaresDefaultValue(constructor.function),
            )) {
          return true;
        }
      }
    }
    return false;
  }

  /// [seeds] and every library that imports or exports one of them, again and
  /// again, by the map [importers] of a library to those that do.
  Set<Uri> _importersOf(Set<Uri> seeds, Map<Uri, List<Uri>> importers) {
    final reached = {...seeds};
    final List<Uri> queue = [...seeds];
    while (queue.isNotEmpty) {
      for (final Uri importer in importers[queue.removeLast()] ?? <Uri>[]) {
        if (reached.add(importer)) queue.add(importer);
      }
    }
    return reached;
  }

  /// [affected] and every library of [own] that imports or exports one of
  /// them, again and again: what the front end compiles again.
  Set<Uri> _importerClosure(Iterable<Library> own, Set<Uri> affected) {
    final importers = <Uri, List<Uri>>{};
    for (final Library library in own) {
      for (final LibraryDependency dependency in library.dependencies) {
        (importers[dependency.targetLibrary.importUri] ??= []).add(
          library.importUri,
        );
      }
    }
    final closure = {...affected};
    final List<Uri> queue = [...affected];
    while (queue.isNotEmpty) {
      for (final Uri importer in importers[queue.removeLast()] ?? <Uri>[]) {
        if (closure.add(importer)) queue.add(importer);
      }
    }
    return closure;
  }

  /// The digest of [library]'s outline by itself: its kernel without
  /// offsets or sources.
  String _outlineHash(Library library) {
    final Component? component = library.parent as Component?;
    if (component == null) return '';
    final Uint8List bytes = _serializeGroup(component, [library], whole: false);
    library.parent = component;
    return _hex(sha256Of(bytes));
  }

  /// [state], a kept module's, set up for the module's next request, whose
  /// platform, options and dependency outlines are the same (the module's
  /// key says so): as `initializeIncrementalCompiler` in the SDK's
  /// `modular_incremental_compilation.dart` reuses a state, without what
  /// makes it compile every source again. That function invalidates every
  /// source the state compiled, and hands the front end its dependency
  /// outlines to load once more, which invalidates every library it
  /// compiled before too (`_invalidateNotKeptUserBuilders`). The outlines
  /// are those it loaded, so it keeps them, and the package config it read;
  /// the caller invalidates the sources that changed.
  fe.InitializedCompilerState _reuseModule(
    fe.InitializedCompilerState state,
    FileSystem fileSystem,
    Target target,
    List<Uri> outlines,
  ) {
    final Map<Uri, WorkerInputComponent> cache = state.workerInputCache!;
    for (final WorkerInputComponent input in cache.values) {
      input.component.adoptChildren();
    }
    state.options.fileSystem = fileSystem;
    state.processedOpts.clearFileSystemCache();
    adoptModularCompatibility(state.options.target!, target);
    final fromDill = <Uri, Uri>{};
    for (final Uri dill in outlines) {
      final WorkerInputComponent input =
          cache[dill] ??
          (throw StateError('the kept module lost the outline $dill'));
      for (final Library library in input.component.libraries) {
        fromDill[library.importUri] = dill;
      }
    }
    return fe.InitializedCompilerState(
      state.options,
      state.processedOpts,
      workerInputCache: cache,
      workerInputCacheLibs: state.workerInputCacheLibs,
      incrementalCompiler: state.incrementalCompiler,
      tags: state.tags,
      libraryToInputDill: fromDill,
    );
  }

  /// The environment [state]'s front end reads, when it records what it
  /// reads (see `module_env.dart`).
  RecordingDefines? _recorder(fe.InitializedCompilerState state) =>
      switch (state.processedOpts.environmentDefines) {
        final RecordingDefines defines => defines,
        _ => null,
      };

  /// Whether [r] is a large module kept from its first compile under
  /// `--keep-large-from-first`.
  bool _keepLarge(Request r) =>
      keepLargeFromFirst &&
      !r.entry &&
      keepModuleMinSources <= 0 &&
      keepEditedMinSources > 0 &&
      _isLarge(r, groupFromBytes);

  /// Expands [changed] with every library of any stripped import cycle it
  /// touches so the front end recompiles the whole cycle with bodies.
  static int _expandStrippedCycles(
    Set<Library> libraries,
    Set<Library> stripped,
    Set<Uri> changed,
    Uri Function(Uri) fileOf,
  ) {
    final List<List<Library>> sccs = _stronglyConnected(libraries.toList());
    var expanded = 0;
    for (final List<Library> cycle in sccs) {
      if (cycle.length <= 1 || !cycle.any(stripped.contains)) continue;
      final bool touched = cycle.any(
        (Library l) =>
            changed.contains(l.importUri) ||
            _filesOf(
              l,
              fileOf,
            ).any((Uri u) => changed.contains(_collapseSlashes(u))),
      );
      if (!touched) continue;
      expanded += cycle.length;
      for (final Library l in cycle) {
        changed.add(l.importUri);
        for (final Uri u in _filesOf(l, fileOf)) {
          changed.add(_collapseSlashes(u));
        }
      }
    }
    return expanded;
  }

  /// Whether the worker may keep [r]'s module for its next request: a library
  /// module of enough sources, in a worker.
  bool _keepsModule(Request r, {required bool large}) =>
      persistent &&
      !r.entry &&
      !r.poisonStateForTest &&
      (_keepsFirst(r, large: large) ||
          keepEditedMinSources > 0 && r.sources.length >= keepEditedMinSources);

  /// Whether [r]'s module is kept from its first compile.
  bool _keepsFirst(Request r, {required bool large}) =>
      keepModuleMinSources > 0 && r.sources.length >= keepModuleMinSources ||
      large;

  /// Whether [r]'s module, which [_keepsModule], gets or has a state of its
  /// own: it is kept from its first compile, or it is being edited (see
  /// [ModuleEdits]). A module that is no longer kept is dropped.
  bool _worthKeeping(String id, String key, Request r, {required bool large}) {
    final bool keepsFirst = _keepsFirst(r, large: large);
    if (keepsFirst && !large) return true;
    // One that went at a limit may come back next to the others once it fits.
    if (keptRssCapMb > 0 && _edits.isEvicted(id) && _fits(_bytesOfSources(r))) {
      _edits.readmit(id);
    }
    final dropped = <String>[];
    final bool edited = _edits.request(
      id,
      key,
      r.sources.length * _moduleBytesPerSource,
      _modules,
      dropped,
      // A large module starts from nothing after a changed dependency anyway,
      // so its next edit can have the state for free. Any other goes on from
      // the front end of its old state, unless that is for other options. One
      // kept from its first compile gets its state without this.
      keepAtNewKey: large
          ? null
          : () => _keptAtNewKey =
                !depEditSeed && _modules[id]?.stateKey == r.stateKey ||
                _isLarge(r, groupFromBytes),
      alone: large ? false : null,
    );
    _lastModuleEdited = edited;
    for (final other in dropped) {
      _dropModule(other, _evictedReason);
    }
    if (!edited && !keepsFirst && _modules.contains(id)) {
      _dropModule(id, _inputsReason);
    }
    return edited || keepsFirst;
  }

  static const _inputsReason =
      "module-inputs: an input other than the module's own sources changed (a "
      'dependency, the SDK, an option) or one of its sources is gone';

  static const _dependencySourceReason =
      'dependency-source: a file that changed or is new is one of a library '
      'that a dependency defines';

  /// Those of [files] that belong to a library that one of [outlines] defines.
  ///
  /// Two targets may list the same file. A module takes the library of its
  /// dependency then, and never reads the file. The front end does read it once
  /// it is told that the file changed, and compiles the library again.
  Future<Set<Uri>> _ofDependencies(
    Set<Uri> files,
    fe.InitializedCompilerState state,
    List<Uri> outlines,
  ) async {
    if (files.isEmpty) return const {};
    final Uri Function(Uri) fileOf = await _fileOf(state);
    return {
      for (final Uri dill in outlines)
        for (final Library library
            in state.workerInputCache![dill]!.component.libraries)
          for (final Uri uri in [
            library.importUri,
            ..._filesOf(library, fileOf),
          ])
            if (files.contains(_collapseSlashes(uri))) _collapseSlashes(uri),
    };
  }

  /// The parts of the libraries that [outlines] define.
  ///
  /// The front end finds such a part without its library when it is a source or
  /// is imported, and the module leaves it out. Once it has compiled against the
  /// dependency it takes the library in its place, and says nothing, or loses
  /// the library where another imports the part.
  static Iterable<Uri> _partsOfDependencies(
    fe.InitializedCompilerState state,
    List<Uri> outlines,
  ) sync* {
    for (final Uri dill in outlines) {
      for (final Library library
          in state.workerInputCache![dill]!.component.libraries) {
        for (final LibraryPart part in library.parts) {
          yield library.importUri.resolve(part.partUri);
          yield library.fileUri.resolve(part.partUri);
        }
      }
    }
  }

  static const _dependencyPartReason =
      'dependency-part: a source is a part of a library that a dependency '
      'defines';

  static const _leftOutReason =
      'left-out: what the module leaves out, or a file it lacks, changed';

  /// Whether the module of [previous] still leaves out what it left out, now
  /// that its sources are [uris], in files with [digests]; [addPath] adds each
  /// URI of a path to a set.
  ///
  /// What a library is left out for is in its own directives: a `dart:` library
  /// the target lacks, a file that is not there, a library that is left out, or
  /// the lack of a library that has it as a part. So it stays out until one of
  /// its own files changes or a file that it names is there. What else can
  /// change this shows in the compile: a library that is kept and imports it, or
  /// takes it as a part, compiles it.
  static bool _leavesOutTheSame(
    _ModuleState previous,
    Set<Uri> uris,
    Map<String, String> digests,
    void Function(String path, Set<Uri> into) addPath,
  ) {
    if (previous.leftOut.isEmpty) return true;
    final edited = <Uri>{};
    final Set<Uri> added = uris
        .difference(previous.uris)
        .map(_collapseSlashes)
        .toSet();
    for (final MapEntry(key: String path, value: String digest)
        in digests.entries) {
      final String? before = previous.sources[path];
      if (before == digest) continue;
      addPath(path, edited);
      if (before == null) addPath(path, added);
    }
    return !previous.leftOut.values.any(
      (library) =>
          library.names.any(added.contains) ||
          library.files.any((file) => edited.contains(_collapseSlashes(file))),
    );
  }

  String get _evictedReason =>
      'module-evicted: other kept modules came since and the worker keeps up '
      'to ${_modules.budgetBytes >> 20} MB of modules';

  String? _checkEnvKeysError(Request r) => envKeysError(
    _envReads,
    r.envKeys,
    targetLabel: r.label.isNotEmpty ? r.label : (r.output ?? ''),
  );

  /// Compiles the module [id] as every other module is until its [key] (see
  /// [_unkeepable]) changes, or until it turns out that it can be kept.
  void _keepNoMore(String id, String key) {
    _unkeepable[id] = key;
    while (_unkeepable.length > _maxDropped) {
      _unkeepable.remove(_unkeepable.keys.first);
    }
  }

  /// Drops the kept module [id], if the worker keeps it, and records why
  /// for the timing line of its next request.
  void _dropModule(String id, String reason) {
    final String? key = _modules.take(id)?.value.key;
    _edited.remove(id);
    _spared.remove(id);
    _sourceBytes.remove(id);
    _droppedModules.remove(id);
    _droppedModules[id] = (reason: reason, key: key);
    if (_droppedModules.length > _maxDropped) {
      _droppedModules.remove(_droppedModules.keys.first);
    }
  }

  /// The imports that reach a dependency's source by another URI than the
  /// one its module defines it under: the front end would compile a second
  /// copy of the library from source, where every other consumer links the
  /// module's. Each is refused, naming the importer, the URI as written and
  /// the URI to use.
  Future<List<String>> _misspelled(
    List<Component> dependencies,
    List<Library> compiled,
    Map<Uri, Uri> fromDill,
    FileSystem fileSystem,
  ) async {
    // Only an import of a library compiled from source can be one.
    final fromSource = compiled.toSet();
    if (!compiled.any(
      (l) => l.dependencies.any((d) => fromSource.contains(d.targetLibrary)),
    )) {
      return const [];
    }
    final defined = <Uri, Uri>{
      for (final Component dependency in dependencies)
        for (final Library library in dependency.libraries)
          _collapseSlashes(library.fileUri): library.importUri,
    };
    final lines = <String>[];
    for (final Library library in compiled) {
      for (final LibraryDependency dependency in library.dependencies) {
        final Library target = dependency.targetLibrary;
        final Uri? name = defined[_collapseSlashes(target.fileUri)];
        if (name == null || fromDill.containsKey(target.importUri)) continue;
        final String written =
            await _written(fileSystem, library, dependency) ??
            '${target.importUri}';
        lines.add(
          "$_tool: cannot compile ${library.importUri}: import '$written' "
          "reaches a source its dependencies define under '$name'; import "
          'that instead.',
        );
      }
    }
    return lines;
  }

  /// The URI of [dependency] as [library]'s source spells it, or null when
  /// the source does not show it at the directive's offset.
  Future<String?> _written(
    FileSystem fileSystem,
    Library library,
    LibraryDependency dependency,
  ) async {
    final FileSystemEntity entity = fileSystem.entityForUri(library.fileUri);
    if (dependency.fileOffset < 0 || !await entity.exists()) return null;
    final String text = await entity.readAsString();
    if (dependency.fileOffset >= text.length) return null;
    return RegExp(r"""(?:import|export)\s+r?(['"])(.*?)\1""")
        .matchAsPrefix(text, dependency.fileOffset)
        ?.group(2);
  }

  /// Writes the unused-inputs list: Bazel does not rerun the action when
  /// only files it names change.
  void _writeUnused(Request r, List<String> lines) {
    if (r.unusedInputs case final String path) {
      File(path).writeAsStringSync(lines.map((l) => '$l\n').join());
    }
  }

  /// Whether a dependency module has, or may come to have, a source this
  /// compile has too.
  ///
  /// A module does not compile a source of its own that a dependency defines
  /// (`duplicated_source` in `dart_kernel.bzl` allows the overlap), so which
  /// it compiles depends on what each dependency defines, whether it uses the
  /// dependency or not. It skips a source by its library URI, which names the
  /// package, so a dependency with no file of the packages this compile takes
  /// sources of has none, and can come to have one only with its first file
  /// of such a package. The answer is no then, and something else tells: the
  /// packages in its `.extensions`, which a compile that uses the dependency
  /// reads, or for one that uses nothing of it, the arguments, when the rule
  /// names there what each direct dependency owns of the compile's packages.
  /// Nothing tells for an indirect dependency it uses nothing of (#1614).
  ///
  /// An entry shares no source of its own with a dependency (analysis refuses
  /// it, and decides who owns `main`), so only the libraries it compiles for
  /// a dependency that left them out count.
  ///
  /// [roots] are the packages' roots, and [packageOf] the package a file is
  /// in. [filesOf] gives a dependency's files: its outline, and the keys of
  /// those no outline names.
  bool Function(String dir) _sharesSources(
    Request r,
    List<Library> own,
    Map<String, Uri> roots,
    String? Function(Uri file) packageOf,
    ({Component? component, Iterable<String> keys}) Function(String dir)
    filesOf,
  ) {
    final names = <String?>{
      for (final Uri uri in [
        ...r.sources,
        for (final Library library in own) library.importUri,
      ])
        if (packageOfUri('$uri') case final String name)
          name
        else if (!r.entry)
          packageOf(uri),
    };
    // What the key of a file of those packages starts with, as a URI spells
    // it and as Bazel does, so that few keys are looked up.
    final starts = <String>{};
    for (final String? name in names) {
      if (roots[name] case final Uri root) {
        final String key = _key(root, r);
        starts.addAll([key, Uri.decodeFull(key)]);
      }
    }
    bool shares(({Component? component, Iterable<String> keys}) files) {
      final Component? component = files.component;
      final Set<String?> packages = component == null
          ? const {}
          : _outlinePackages[component] ??= {
              for (final Library library in component.libraries)
                packageOfUri('${library.importUri}') ??
                    packageOf(library.fileUri),
            };
      // A source in no package, or a module with no file: nothing to tell.
      return names.contains(null) ||
          (packages.isEmpty && files.keys.isEmpty) ||
          packages.any(names.contains) ||
          files.keys.any(
            (key) =>
                starts.any(key.startsWith) &&
                names.contains(
                  packageOf(Uri(scheme: r.scheme, host: '', path: '/$key')),
                ),
          );
    }

    final answers = <String, bool>{};
    return (String dir) =>
        names.isNotEmpty && (answers[dir] ??= shares(filesOf(dir)));
  }

  /// The packages an outline's libraries are of. A worker keeps the outlines
  /// it loaded, and most compiles have most of a graph's below them.
  static final _outlinePackages = Expando<Set<String?>>();

  /// What the unused-inputs list names of the dependency module [dir]:
  ///
  ///  * the module, and each of its library digests and name shards, when
  ///    the compile [needed] none of its libraries and read none of its
  ///    staged sources; not its `.libraries` when it [shares] sources (see
  ///    [_sharesSources]), and nothing when it has none;
  ///  * when its library digests are inputs and the compile needed some of
  ///    its libraries, the module, the digest of every library [used] does
  ///    not name, and every name shard it does not name: Bazel then reruns
  ///    the compile only when the outline of a library it used changes, a
  ///    name it looks up is added or removed, or an extension the module
  ///    exports or a package it has sources of changes (`.extensions`).
  ///    `.libraries`, which changes with every source the module gains or
  ///    loses, is named too, unless the module [shares] sources: the compile
  ///    takes from it which of its own sources the module defines. The
  ///    number of shards, the other thing it tells, is the first line of
  ///    each shard;
  ///  * the library digests and name shards only, when [used] is not known,
  ///    or names a library with no digest of its own, or the compile read a
  ///    staged source: the module itself then stands for all of them;
  ///  * nothing, when it has no library digests and the compile needed it.
  ///
  /// [root] is where the module's digests are, and [listed] its
  /// `.libraries`, when they are inputs.
  List<String> _unusedOfModule(
    String dir,
    String? root,
    _Listed? listed, {
    required bool needed,
    required bool readStaged,
    required _Used? used,
    required bool Function() shares,
  }) {
    final Iterable<String> keys = listed?.kinds.keys ?? const [];
    final int shards = listed?.shards ?? 0;
    List<String> digests(bool Function(String key) unused) => [
      for (final String key in keys)
        if (unused(key)) '$root/$key',
    ];
    List<String> names(bool Function(int shard) unused) => [
      for (var i = 0; i < shards; i++)
        if (unused(i)) '$root/$_namesDir/$i',
    ];
    if (!needed && !readStaged) {
      if (root == null) return [if (!shares()) dir];
      return [
        dir,
        ...digests((_) => true),
        if (!shares()) '$root/.libraries',
        ...names((_) => true),
        '$root/$_extensionsFile',
      ];
    }
    if (root == null) return const [];
    final Set<String>? usedKeys = readStaged ? null : used?.keys;
    if (usedKeys == null ||
        shards == 0 ||
        !usedKeys.every(listed!.kinds.containsKey)) {
      return [
        ...digests((_) => true),
        '$root/.libraries',
        ...names((_) => true),
        '$root/$_extensionsFile',
      ];
    }
    final Set<int>? usedShards = used!.shards;
    return [
      dir,
      if (!shares()) '$root/.libraries',
      ...digests((key) => !usedKeys.contains(key)),
      if (usedShards != null) ...names((i) => !usedShards.contains(i)),
    ];
  }

  /// [unused] without what tells whether a dependency leaves other libraries
  /// out: the `.libraries` and the line of each file left out of a module
  /// that has digests, and every one of the [unlisted] modules, whose marker
  /// tells it ([otherExports]). A library may be left out for importing one
  /// of those.
  ///
  /// The lines of the files are for certainty: what changes one changes the
  /// `.libraries` too.
  List<String> _withoutLeftOut(
    List<String> unused,
    Set<String> unlisted,
    Request r,
    Map<String, _Listed> listed,
  ) {
    final tell = <String>{
      ...unlisted,
      for (final MapEntry(key: String dir, value: _Listed list)
          in listed.entries) ...[
        '${r.inputLibraryDigests[dir]}/.libraries',
        for (final MapEntry(key: String key, value: String kind)
            in list.kinds.entries)
          if (kind == 'left out') '${r.inputLibraryDigests[dir]}/$key',
      ],
    };
    return [
      for (final String path in unused)
        if (!tell.contains(path)) path,
    ];
  }

  /// Records that a module with every library left out used nothing of its
  /// dependencies, but for what they leave out ([_withoutLeftOut]).
  void _recordNothingUsed(Request r) {
    final Map<String, _Listed> listed = _listedModules(r);
    final unlisted = <String>{
      for (final String dir in r.inputModules)
        if (!listed.containsKey(dir)) dir,
    };
    _uses = {for (final String dir in unlisted) dir: const {}};
    _unusedByFlavours = _withoutLeftOut(
      [
        for (final String dir in r.inputModules)
          ..._unusedOfModule(
            dir,
            r.inputLibraryDigests[dir],
            listed[dir],
            needed: false,
            readStaged: false,
            used: null,
            shares: () => true,
          ),
      ],
      unlisted,
      r,
      listed,
    );
  }

  /// The [_libraryList] of each dependency module whose library digests are
  /// inputs.
  Map<String, _Listed> _listedModules(Request r) => {
    for (final MapEntry(key: String dir, value: String root)
        in r.inputLibraryDigests.entries)
      if (r.inputModules.contains(dir)) dir: _libraryList(root),
  };

  /// What a module's `.libraries` lists: the number of its name shards,
  /// and each source file's key with what the file is (a library, a part,
  /// left out, or none).
  _Listed _libraryList(String root) {
    var shards = 0;
    final kinds = <String, String>{};
    for (final String line in File('$root/.libraries').readAsLinesSync()) {
      final int tab = line.indexOf('\t');
      if (tab <= 0) continue;
      final String key = line.substring(0, tab);
      if (key == _shardsLine) {
        shards = int.tryParse(line.substring(tab + 1)) ?? 0;
      } else {
        kinds[key] = line.substring(tab + 1);
      }
    }
    return (kinds: kinds, shards: shards);
  }

  /// For each dependency module whose library digests are inputs, the key of
  /// each of its libraries the module used, and the shard of each name it
  /// looks up (null when it re-exports one of the module's libraries, and
  /// so every name counts); the keys are null when that is not known (also
  /// when [allUsed] is true).
  ///
  /// A library is used when the module's own code names it ([uses], bodies
  /// included, with the libraries of its constants' classes, the libraries
  /// that declare a name the module looks up through its own imports and
  /// exports — a constant the module read from one is folded into the
  /// module's own, and names nothing — and the libraries of the types that
  /// decide whether an extension the module may call a member of applies),
  /// or when the outline of a used library names it: a library the module
  /// used names in its outline what a dependant learns of other libraries
  /// through it (a type, a super class, a redirection, a constant), and a
  /// module, compiled as one, kept each of those up to date. What a library
  /// re-exports is not used through it: an importer that uses a declaration
  /// a barrel re-exports names the declaration itself, and the names the
  /// barrel exports are in the name shards. The libraries of [onlyImported],
  /// which the module imports and looks no name up in, are used by
  /// themselves: without them the module does not compile.
  ///
  /// The same is told of the libraries of the [unlisted] modules, which have
  /// no digests, each by its import URI.
  ///
  /// The libraries of [onlyExported], those of [onlyImported] that the module
  /// has no `import` of, give it their names and nothing else when no other
  /// way leads to them. A flavour changes the values of constants, and never a
  /// name, so it does not change the module through one: `exported` holds
  /// their keys, and the keys of an unlisted module leave them out.
  Map<String, _Used> _usedOfDigests(
    Request r,
    Set<Library> uses,
    Set<String> lookedUp,
    Set<String> exportsFrom,
    Set<Library> onlyImported,
    Set<Library> onlyExported,
    Map<String, _Listed> listed,
    Set<String> unlisted,
    Map<Uri, Uri> fromDill,
    Map<String, Uri> outlineOf,
    fe.InitializedCompilerState state, {
    bool allUsed = false,
  }) {
    final dirOf = <Uri, String>{
      for (final MapEntry(key: String dir, value: Uri dill)
          in outlineOf.entries)
        dill: dir,
    };
    final resolved = <Library>{...uses};
    // Null when an import or an outline names what no input defines, which a
    // module whose dependencies are all declared never has: all counts then.
    final Set<Library>? reached = allUsed
        ? null
        : _outlineClosure(resolved, _outlineLibraries(fromDill, state));
    final out = <String, _Used>{
      for (final MapEntry(key: String dir, value: _Listed list)
          in listed.entries)
        if (outlineOf.containsKey(dir))
          dir: (
            keys: reached == null ? null : <String>{},
            exported: <String>{},
            shards: exportsFrom.contains(dir) || list.shards == 0
                ? null
                : {
                    for (final String name in lookedUp)
                      nameShard(name, list.shards),
                  },
          ),
      for (final String dir in unlisted)
        dir: (
          keys: reached == null ? null : <String>{},
          exported: const {},
          shards: null,
        ),
    };
    if (reached == null) return out;
    for (final Library library in {...resolved, ...reached, ...onlyImported}) {
      final String? dir = dirOf[fromDill[library.importUri]];
      if (dir == null) continue;
      final bool exported =
          onlyExported.contains(library) && !reached.contains(library);
      if (unlisted.contains(dir)) {
        if (!exported) out[dir]?.keys?.add('${library.importUri}');
        continue;
      }
      // The key the module that compiled the library gave it, under its
      // own multi-root scheme.
      final Uri file = _collapseSlashes(library.fileUri);
      final String key = file.isScheme('file')
          ? '$file'
          : file.path.replaceFirst('/', '');
      out[dir]?.keys?.add(key);
      if (exported) out[dir]?.exported.add(key);
    }
    return out;
  }

  /// Finds a library by its URI in the outlines of a compile.
  Library? Function(Uri) _outlineLibraries(
    Map<Uri, Uri> fromDill,
    fe.InitializedCompilerState state,
  ) => (Uri uri) {
    final Uri? dill = fromDill[uri];
    if (dill == null) return null;
    final Component? component = state.workerInputCache?[dill]?.component;
    if (component == null) return null;
    return (_byImportUri[component] ??= {
      for (final Library library in component.libraries)
        library.importUri: library,
    })[uri];
  };

  /// The dependency libraries of [uses], and every library their outlines
  /// name, through the outlines of those in turn ([libraryOf] finds a
  /// library by its URI in the outlines of this compile). Null when an
  /// outline names a node no input defines.
  Set<Library>? _outlineClosure(
    Set<Library> uses,
    Library? Function(Uri) libraryOf,
  ) {
    final reached = <Library>{};
    final pending = <Library>[];
    void reach(Library? library) {
      if (library != null && reached.add(library)) pending.add(library);
    }

    for (final Library library in uses) {
      reach(libraryOf(library.importUri));
    }
    while (pending.isNotEmpty) {
      final Library library = pending.removeLast();
      final Set<Uri>? names = _outlineNames[library] ??= _namedBy(library);
      if (names == null) return null;
      for (final Uri uri in names) {
        reach(libraryOf(uri));
      }
    }
    return reached;
  }

  /// The URIs of the libraries that [libraries] import and export.
  static Set<Uri> _imports(Iterable<Library> libraries) => {
    for (final Library library in libraries)
      for (final LibraryDependency dependency in library.dependencies)
        if (dependency.importedLibraryReference.node case final Library node)
          node.importUri,
  };

  /// The dependency libraries that the imports and exports of [own] lead to,
  /// through what those export and what their outlines name. Null when it
  /// cannot be told (see [_outlineClosure]).
  Set<Library>? _ledTo(List<Library> own, Library? Function(Uri) libraryOf) {
    var from = <Library>{for (final Uri uri in _imports(own)) ?libraryOf(uri)};
    while (true) {
      final Set<Library>? reached = _outlineClosure(from, libraryOf);
      if (reached == null) return null;
      from = {...reached};
      for (final Library library in reached) {
        for (final Reference reference in library.additionalExports) {
          final TreeNode? declaring = reference.node?.parent;
          if (declaring is! Library) return null;
          if (libraryOf(declaring.importUri) case final Library exported) {
            from.add(exported);
          }
        }
      }
      if (from.length == reached.length) return reached;
    }
  }

  /// The URIs of the libraries each loaded outline library names. An outline
  /// the front end keeps between requests is walked once; the URIs, not the
  /// libraries, stay, as a newer outline of a library it names replaces
  /// that library.
  final Expando<Set<Uri>> _outlineNames = Expando();

  /// Each loaded outline's libraries, by import URI.
  final Expando<Map<Uri, Library>> _byImportUri = Expando();

  /// The URIs of the libraries [library] names: what its declarations refer
  /// to. Null when a reference is bound to no node.
  Set<Uri>? _namedBy(Library library) {
    final visitor = _NamedLibraries();
    try {
      visitor.collect(library);
    } on Object {
      return null;
    }
    return {
      for (final Library named in visitor.libraries)
        if (named != library && !named.importUri.isScheme('dart'))
          named.importUri,
    };
  }

  /// The library of the class of each instance constant in [own], and of
  /// every class in that class's chain of super classes and mixins; and the
  /// libraries [own] names.
  _ConstantClasses _constantClasses(List<Library> own) {
    final visitor = _ConstantClasses();
    for (final Library library in own) {
      library.accept(visitor);
    }
    return visitor;
  }

  /// The libraries of a library module that cannot stay, each with the
  /// reason, or null when an error belongs to none of them.
  ///
  /// A library cannot stay when the target cannot compile it, whatever its
  /// code: it imports a `dart:` library the target lacks (`dart:html` or
  /// `dart:ui` on the VM), or a file the request does not declare, or a
  /// library its dependency module left out, or it is a `part of` file whose
  /// library is not in the module; and so does every library that imports
  /// one that cannot stay. Each other error is in a library the module
  /// keeps, and is added to [kept]: the module fails on it.
  ///
  /// A library that lists one that cannot stay as its part, by mistake, is kept,
  /// so that its error is seen. In another repository, as in a package from pub,
  /// it is left out too: nobody can correct it there, and a program that does not
  /// import it is not to fail for it.
  Map<Library, String>? _unfit(
    Request r,
    List<Library> compiled,
    Set<Library> own,
    List<fe.CfeDiagnosticMessage> errors,
    Map<String, ({String dir, String reason})> depLeftOut,
    Map<Library, String> undeclared,
    List<fe.CfeDiagnosticMessage> kept,
    Uri Function(Uri) fileOf,
  ) {
    // A library may list the file of another as its part, by mistake: the file
    // is the other's.
    final owner = <Uri, Library>{
      for (final Library library in compiled)
        for (final Uri file in _filesOf(library, fileOf)) file: library,
      for (final Library library in compiled) library.fileUri: library,
    };
    final fromSource = compiled.toSet();
    final bad = <Library, String>{...undeclared};
    for (final Library library in own) {
      for (final LibraryDependency dependency in library.dependencies) {
        final Library target = dependency.targetLibrary;
        if (fromSource.contains(target) && !own.contains(target)) {
          final ({String dir, String reason})? upstream =
              depLeftOut[_canonicalKey(target.fileUri, r)];
          bad[library] ??= upstream != null
              ? 'imports ${target.importUri}, which its module left out '
                    '(${upstream.reason})'
              : 'imports ${target.importUri}, which no dependency module '
                    'defines';
        }
      }
    }
    for (final fe.CfeDiagnosticMessage error in errors) {
      final Library? library = owner[getMessageUri(error)];
      if (library == null && undeclared.isNotEmpty) continue;
      if (library == null) return null;
      // An error in a library that is not this module's is left to the
      // rule above: whatever imports that library is left out.
      if (own.contains(library) && _leftOutCodes.contains(error.codeName)) {
        bad[library] ??=
            'compile error: ${error.plainTextFormatted.first.split('\n').first}';
      }
    }
    for (var grew = true; grew;) {
      grew = false;
      for (final Library library in own) {
        if (bad.containsKey(library)) continue;
        for (final LibraryDependency dependency in library.dependencies) {
          if (bad.containsKey(dependency.targetLibrary)) {
            bad[library] =
                'imports ${dependency.targetLibrary.importUri}, which is left out';
            grew = true;
            break;
          }
        }
        if (bad.containsKey(library) || !_ofOtherRepository(library, r)) {
          continue;
        }
        for (final Uri file in _filesOf(library, fileOf).skip(1)) {
          final Library? listed = owner[file];
          if (listed != null && listed != library && bad.containsKey(listed)) {
            bad[library] =
                'lists ${listed.importUri} as its part, which is left out';
            grew = true;
            break;
          }
        }
      }
    }
    for (final fe.CfeDiagnosticMessage error in errors) {
      final Library? library = owner[getMessageUri(error)];
      if (library != null &&
          own.contains(library) &&
          !bad.containsKey(library)) {
        kept.add(error);
      }
    }
    return bad;
  }

  /// Whether [library] is of another repository than the one that is built.
  static bool _ofOtherRepository(Library library, Request r) =>
      RegExp(r'^(\.\./|(bazel-out/[^/]+/[^/]+/)?external/)')
          .hasMatch(_canonicalKey(library.fileUri, r));

  /// The codes of the front end's errors that leave a library out rather
  /// than fail the module: an import of a `dart:` library the target does
  /// not have, and a `part of` file whose library this module does not
  /// compile (a library of another target of the package adopts it).
  static const _leftOutCodes = {
    'UnavailableDartLibrary',
    'DeprecatedJsInteropLibraryImport',
    'PartOrphan',
  };

  /// The codes of the front end's errors for a part that the library that lists
  /// it cannot take: its `part of` names another library, or a part lists it.
  static const _refusedPartCodes = {
    'PartInPart',
    'PartOfLibraryNameMismatch',
    'PartOfUriMismatch',
    'PartOfUseUri',
  };

  /// The strict-layering violations of [own]: a `package:` import whose
  /// package is neither the target's own nor a direct dependency's, and an
  /// import or export of a refused `dart:` library.
  ///
  /// The front end resolves a conditional import to the one URI the target
  /// takes, so the others are read from the directives of the module's own
  /// sources: a branch the target does not take may not name an undeclared
  /// package either.
  Future<List<String>> _layering(
    Request r,
    List<Library> own,
    FileSystem fileSystem, {
    Set<Library> reused = const {},
    Map<Library, _LibraryUses>? previousUses,
    Map<Library, List<String>>? outCond,
  }) async {
    final lines = <String>{};
    final List<Library> sorted = own.toList()
      ..sort((a, b) => '${a.fileUri}'.compareTo('${b.fileUri}'));
    void check(Library library, String uri, {String kind = 'import'}) {
      if (r.refusedLibraries.contains(uri)) {
        lines.add(refusedLine(r.label, _key(library.fileUri, r), kind, uri));
        return;
      }
      final String? name = packageOfUri(uri);
      if (name == null || r.allowedPackages.contains(name)) return;
      lines.add(violationLine(r.label, _key(library.fileUri, r), uri, name));
    }

    for (final Library library in sorted) {
      for (final LibraryDependency dependency in library.dependencies) {
        check(
          library,
          '${dependency.targetLibrary.importUri}',
          kind: dependency.isExport ? 'export' : 'import',
        );
      }
      List<String>? curis;
      if (reused.contains(library) && previousUses != null) {
        curis = previousUses[library]?.conditionalUris;
      }
      if (curis == null) {
        final FileSystemEntity entity = fileSystem.entityForUri(
          library.fileUri,
        );
        if (!await entity.exists()) continue;
        curis = _conditionalUris(await entity.readAsBytes());
      }
      if (outCond != null) outCond[library] = curis;
      for (final String uri in curis) {
        check(library, '${library.importUri.resolve(uri)}');
      }
    }
    return lines.toList();
  }

  /// The imports and exports of [library] (and of its parts) that name a
  /// file the request does not declare, each refused with the URI as written.
  /// A library may still be left out for importing a `dart:` library the
  /// target lacks, for an error of its own, or for importing a library its
  /// dependency module left out; a file that is simply not an input is a
  /// mistake in the build, and leaving the library out would hide it until
  /// something reaches it. An import of a package the package config does not
  /// name is left to the layering check.
  Future<Map<Library, _Undeclared>> _undeclared(
    Request r,
    List<Library> own,
    Map<Uri, Uri> fromDill,
    FileSystem fileSystem,
    Uri? Function(Uri) translate,
    Map<String, ({String dir, String reason})> depLeftOut,
  ) async {
    final exists = <Uri, bool>{};
    Future<bool> present(Uri file) async =>
        exists[file] ??= await fileSystem.entityForUri(file).exists();
    final found = <Library, _Undeclared>{};
    final List<Library> sorted = own.toList()
      ..sort((a, b) => '${a.fileUri}'.compareTo('${b.fileUri}'));
    for (final Library library in sorted) {
      if (!r.entry && !await present(library.fileUri)) {
        final String file = _key(library.fileUri, r);
        found[library] = (
          reason: 'its file $file is not an input of this compile.',
          file: file,
        );
        continue;
      }
      for (final LibraryDependency dependency in library.dependencies) {
        final Library target = dependency.targetLibrary;
        final Uri uri = target.importUri;
        if (uri.isScheme('dart') || fromDill.containsKey(uri)) continue;
        if (uri.isScheme('package') && translate(uri) == null) continue;
        if (depLeftOut.containsKey(_canonicalKey(target.fileUri, r))) continue;
        if (await present(target.fileUri)) continue;
        if (found.containsKey(library)) continue;
        final String written =
            await _written(fileSystem, library, dependency) ?? '$uri';
        final String file = _key(target.fileUri, r);
        found[library] = (
          reason:
              "${dependency.isExport ? 'export' : 'import'} "
              "'$written' names $file, which is not an input of this "
              'compile. Add it to the srcs of the target that owns it, and '
              'that target to deps.',
          file: file,
        );
      }
      for (final LibraryPart part in library.parts) {
        final Uri partUri = library.fileUri.resolve(part.partUri);
        final Uri file = partUri.isScheme('package')
            ? translate(partUri) ?? partUri
            : partUri;
        if (await present(file) || found.containsKey(library)) continue;
        final String key = _key(file, r);
        found[library] = (
          reason:
              "part '${part.partUri}' names $key, which is not an input of "
              'this compile. Add it to the srcs of the target that owns the '
              'library.',
          file: key,
        );
      }
    }
    return found;
  }

  /// The lines an entry fails with when its program reaches a file that is
  /// not an input: one per missing file, naming the first library (by URI)
  /// that reaches it and how, and how many others do. Every library that
  /// imports a missing file is unfit, so one line per library would repeat
  /// one cause many times over.
  List<String> _reportUndeclared(
    Request r,
    Map<Library, _Undeclared> undeclared,
    Map<String, ({String dir, String reason})> depLeftOut,
  ) {
    final byFile = <String, List<Library>>{};
    for (final MapEntry<Library, _Undeclared> e in undeclared.entries) {
      (byFile[e.value.file] ??= []).add(e.key);
    }
    final lines = <String>[];
    for (final String file in byFile.keys.toList()..sort()) {
      final List<Library> libraries = byFile[file]!
        ..sort((a, b) => '${a.importUri}'.compareTo('${b.importUri}'));
      final Library first = libraries.first;
      final ({String dir, String reason})? upstream =
          depLeftOut[_canonicalKey(first.fileUri, r)];
      final int others = libraries.length - 1;
      lines.add(
        '$_tool: cannot compile ${first.importUri}: '
        '${undeclared[first]!.reason}'
        '${upstream == null ? '' : ' The module of ${upstream.dir} left it '
                  'out; this program reaches it.'}'
        '${others == 0 ? '' : ' $others more '
                  '${others == 1 ? 'library reaches' : 'libraries reach'} '
                  '$file the same way.'}',
      );
    }
    lines.add(
      '$_tool: a directory with a BUILD file of its own is a package of its '
      'own: a glob in a BUILD file above it does not list its files.',
    );
    return lines;
  }

  /// Why an entry that failed reached a source a dependency module left out:
  /// the entry compiled it from source, and its error is the front end's own,
  /// so each line names the module and the reason it gave.
  List<String> _explainLeftOut(
    Request r,
    List<fe.CfeDiagnosticMessage> errors,
    Map<String, ({String dir, String reason})> depLeftOut,
  ) {
    final lines = <String>{};
    for (final fe.CfeDiagnosticMessage error in errors) {
      final Uri? uri = getMessageUri(error);
      if (uri == null) continue;
      final String key = _canonicalKey(uri, r);
      final ({String dir, String reason})? upstream = depLeftOut[key];
      if (upstream == null) continue;
      lines.add(
        '$_tool: $key is not in the module of ${upstream.dir}, which left it '
        'out: ${upstream.reason}. This program reaches it, so it compiled it '
        'from source.',
      );
    }
    return lines.toList()..sort();
  }

  Future<Uri Function(Uri)> _fileOf(fe.InitializedCompilerState state) async {
    final translator = await state.processedOpts.getUriTranslator();
    return (Uri uri) =>
        uri.isScheme('package') ? translator.translate(uri, false) ?? uri : uri;
  }

  /// The file of [library] and of each of its parts.
  static List<Uri> _filesOf(Library library, Uri Function(Uri) fileOf) => [
    library.fileUri,
    for (final LibraryPart part in library.parts)
      fileOf(library.fileUri.resolve(part.partUri)),
  ];

  /// The files of [leftOut], each once. One that is a library has that library's
  /// reason, though another may list it as its part, by mistake.
  static List<({Uri file, Uri source, String reason})> _filesLeftOut(
    Map<Uri, _LeftOut> leftOut,
  ) {
    final seen = <Uri>{
      for (final _LeftOut library in leftOut.values)
        _collapseSlashes(library.files.first),
    };
    return [
      for (final _LeftOut library in leftOut.values)
        for (final (int i, Uri file) in library.files.indexed)
          if (i == 0 || seen.add(_collapseSlashes(file)))
            (file: file, source: library.sources[i], reason: library.reason),
    ];
  }

  /// The library [uri] names in the compile's result or in a dependency
  /// outline, or null.
  Library? _dependencyLibrary(
    Uri uri,
    Component component,
    List<Component> dependencies,
  ) {
    for (final Component c in [component, ...dependencies]) {
      for (final Library library in c.libraries) {
        if (library.importUri == uri) return library;
      }
    }
    return null;
  }

  /// The top-level `main` of [library], as the front end finds it for an
  /// entry point it compiles: declared there, or exported by it.
  Procedure? _mainOf(Library library) {
    for (final Procedure procedure in library.procedures) {
      if (procedure.name.text == 'main' && procedure.isStatic) {
        return procedure;
      }
    }
    for (final Reference reference in library.additionalExports) {
      final TreeNode? node = reference.node;
      if (node is Procedure && node.name.text == 'main') return node;
    }
    return null;
  }

  /// Writes the module's outputs from [component], whose [own] libraries
  /// the module defines.
  ///
  /// A kept module (see [_ModuleState]) passes [previous], what its last
  /// write wrote, and [reused], the libraries this compile took over from
  /// the last one: a kernel of only reused libraries whose every input is as
  /// it was then (see [_Kept]) is written from the bytes the last write
  /// made, and a library's digest likewise, rather than serialized again;
  /// so is the outline when no library's digest, export or kind changed.
  /// With [keep], what this write wrote is returned, for the next.
  Future<_Written?> _write(
    Request r,
    Component component,
    List<Library> own,
    Map<Uri, _LeftOut> leftOut,
    FileSystem fileSystem,
    Uri Function(Uri) fileOf, {
    List<String> linkedImports = const [],
    _Written? previous,
    Set<Library> reused = const {},
    bool keep = false,
    _ClosureRequest? closure,
    Set<Library> stripped = const {},
  }) async {
    own.sort((a, b) => '${a.fileUri}'.compareTo('${b.fileUri}'));
    final List<Uri> ownFiles = own
        .expand((Library library) => _filesOf(library, fileOf))
        .toList();
    final String output = r.output!;
    final outDir = Directory(output);
    if (outDir.existsSync()) {
      // Remove stale .dill and k*.bin files so reusing an output directory
      // across component-count or bundling-threshold changes leaves none
      // behind.
      for (final File file in outDir.listSync().whereType<File>()) {
        final String name = file.uri.pathSegments.last;
        if (name.endsWith('.dill') ||
            (name.startsWith('k') && name.endsWith('.bin'))) {
          file.deleteSync();
        }
      }
    } else {
      outDir.createSync(recursive: true);
    }
    final _Written? written = keep ? _Written(component) : null;
    // Every kernel holds the metadata the component holds for itself, and
    // a module's kernels and outline its problems too.
    final _Written? before =
        previous != null &&
            _sameObjects(
              previous.metadata,
              (written ?? _Written(component)).metadata,
            )
        ? previous
        : null;
    final _Written? same =
        before != null &&
            _sameObjects(before.problems, component.problemsAsJson)
        ? before
        : null;
    // The kernels and the outline the last write wrote, read once here and
    // never through a `bool` that promotes `before`: the AOT compiler hoisted
    // such a read (`sameProblems ? before.groups[...] : null`) out of the
    // loop below and above its test, so a module with no last write loaded a
    // field of `null`, a stray word, into a stack slot the GC visits as an
    // object; the x64 VM's scavenger crashed on it.
    final Map<Library, _Kept> keptGroups = same?.groups ?? const {};
    final _Outline? keptOutline = same?.outline;
    List<String> importsOf(Set<Library> group) => {
      for (final Library library in group)
        for (final LibraryDependency dependency in library.dependencies)
          if (!dependency.targetLibrary.importUri.isScheme('dart') &&
              !group.contains(dependency.targetLibrary))
            _key(dependency.targetLibrary.fileUri, r),
    }.toList()..sort();
    final List<Map<String, Object>> kernels;
    var bundled = false;
    if (r.entry) {
      // The entry keeps its source text. A native-assets mapping follows it
      // as a component of its own, as `frontend_server` writes it for a JIT
      // program: the VM loads the concatenation as one program.
      final bytes = BytesBuilder(copy: false)
        ..add(_serialize(component, own.toSet().contains));
      if (r.nativeAssets case final String path) {
        bytes.add(_nativeAssetsKernel(path));
      }
      File('$output/$_entryDill').writeAsBytesSync(bytes.takeBytes());
      kernels = [
        {
          'dill': _entryDill,
          'defines': const <String>[],
          'imports': {...importsOf(own.toSet()), ...linkedImports}.toList()
            ..sort(),
        },
      ];
    } else {
      final List<List<Library>> groups = _stronglyConnected(own);
      kernels = [
        for (final (int i, List<Library> group) in groups.indexed)
          {
            'dill': '$i.dill',
            'defines': [
              for (final Library library in group)
                for (final Uri file in _filesOf(library, fileOf)) _key(file, r),
            ]..sort(),
            'imports': importsOf(group.toSet()),
          },
      ];
      // Each group is written from a component of only its libraries, with
      // the own files' text swapped out once for the module: a filter over
      // the whole component walks every library of the closure for each
      // group, which made a module of many groups quadratic in its size.
      final position = <Library, int>{
        for (final (int i, Library library) in component.libraries.indexed)
          library: i,
      };
      final files = <String, Object>{};
      final bytesOf = <Uint8List>[];
      var serialized = 0;
      _withTextless(component, r.embedSources ? const [] : ownFiles, () {
        final fingerprinter = _SourceFingerprinter();
        try {
          for (final (int i, List<Library> group) in groups.indexed) {
            final List<Library> sorted = group.toList()
              ..sort((a, b) => position[a]!.compareTo(position[b]!));
            _Kept? kept = keptGroups[sorted.first];
            if (kept == null ||
                !kept.fits(
                  sorted,
                  reused,
                  component.uriToSource,
                  fingerprinter,
                )) {
              if (sorted.any(stripped.contains)) {
                throw _NotInGroups(
                  'the kernel of ${sorted.first.importUri} is to be written again',
                );
              }
              final List<_SourceEntry>? seen = written == null ? null : [];
              kept = _Kept(
                sorted,
                seen,
                bytes: _serializeGroup(
                  component,
                  sorted,
                  seen: seen,
                  fingerprinter: fingerprinter,
                ),
              );
              serialized++;
            }
            written?.groups[sorted.first] = kept;
            bytesOf.add(kept.bytes!);
          }
        } finally {
          for (final Library library in own) {
            library.parent = component;
          }
        }
      });
      if (written != null) {
        _timing?.fact('kernels', '$serialized/${groups.length}');
      }
      bundled = bundleMinKernels > 0 && groups.length >= bundleMinKernels;
      if (bundled) {
        _bundleKernels(kernels, bytesOf, output, files, bundleKernels);
        _timing?.fact('bundles', files.length);
      } else {
        for (final (int i, Uint8List bytes) in bytesOf.indexed) {
          files['$output/$i.dill'] = bytes;
        }
      }
      await _writeFiles(files);
    }
    if (r.texts case final String path) {
      final texts = <Uri, Uint8List>{};
      for (final file in <Uri>{
        ...ownFiles,
        // A flavour's own compile of this module may keep a library this one
        // leaves out, and its kernel takes the text from here.
        for (final _LeftOut library in leftOut.values) ...library.files,
      }) {
        Uint8List? text = component.uriToSource[file]?.source;
        if (text == null || text.isEmpty) {
          // Left out, or taken over from the module's last kernels (a seed),
          // which hold no text: its file has not changed since.
          final FileSystemEntity entity = fileSystem.entityForUri(file);
          if (!await entity.exists()) continue;
          text = await entity.readAsBytes();
        }
        if (text.isNotEmpty) texts[file] = text;
      }
      writeKernelTexts(path, texts);
    }
    const json = JsonEncoder.withIndent('  ');
    File('$output/index.json').writeAsStringSync(
      '${json.convert({'version': bundled ? 2 : 1, 'sccs': kernels})}\n',
    );

    final List<({Uri file, String reason, Uri source})> filesLeftOut =
        _filesLeftOut(leftOut);
    // The sidecar: a count for the build log, then each source left out.
    if (r.excluded != null) {
      final lines = StringBuffer();
      if (!r.entry) {
        final int listed = own.length + leftOut.length;
        lines.writeln(
          '# ${own.length} of $listed libraries compile; the others are left '
          'out for the target.',
        );
        final prefix = '${r.scheme}:///';
        for (final (:file, :source, :reason) in filesLeftOut) {
          lines.writeln('$source\t$reason');
          if (!'$source'.startsWith(prefix)) {
            lines.writeln('$prefix${_key(file, r)}\t$reason');
          }
        }
      }
      File(r.excluded!).writeAsStringSync('$lines');
    }

    final String? outline = r.outline;
    if (outline == null) return written;
    Directory(outline).createSync(recursive: true);
    final staged = <String>[];
    final reasons = <String, String>{};
    for (final (:file, source: _, :reason) in filesLeftOut) {
      final FileSystemEntity entity = fileSystem.entityForUri(file);
      if (!await entity.exists()) continue;
      final String key = _canonicalKey(file, r);
      if (reasons.containsKey(key)) continue;
      File('$outline/sources/$key')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(await entity.readAsBytes());
      staged.add(key);
      reasons[key] = reason;
    }
    // A library that declares a class that can be mixed in keeps its offsets
    // and line starts, so a copy of the mixin's members reports the right
    // positions; the others carry neither, so an edit that only moves code
    // leaves them byte-identical.
    final Set<Library> whole = {
      for (final Library library in own)
        if (library.classes.any(canBeMixedIn)) library,
    };
    // The libraries are stripped in place while the outline and the digests
    // are written, and put back after: a module the worker keeps compiles its
    // next request on them (see [_ModuleState]). All are stripped before any
    // is serialized, as the digests and the outline expect.
    final List<void Function()> restore = own.map(stripToOutline).toList();
    // A closed outline names only the modules its declarations reach, so the
    // imports it keeps would name libraries no module carries: the front end
    // binds the target of every import of a library it loads. A dependant
    // reads declarations, never what its dependency imports.
    final Set<String>? named = closure == null ? null : _namedOutside(own);
    final List<String>? carriedDirs = closure == null
        ? null
        : _reachedDirs(closure, own, named);
    if (closure != null) {
      final Set<Library> ownSet = own.toSet();
      closure.carried = carriedDirs!.toSet();
      final carriedSet = {...carriedDirs, ...closure.staticDirs};
      restore.addAll(
        own.map(
          (Library l) =>
              _withoutImports(l, ownSet, closure.moduleOf, carriedSet),
        ),
      );
    }
    Map<String, Object?> carried = const {};

    try {
      final bool records = _recordsExports(r);
      final Map<Library, String>? digests = r.libraryDigests == null && !records
          ? null
          : _digestsOf(
              component,
              own,
              whole,
              ownFiles,
              embedSources: r.embedSources,
              // Which imports a closed outline keeps, and so each digest,
              // follows from what all of the module's libraries name.
              before: closure == null ? before : null,
              reused: reused,
              written: written,
              timing: _timing,
            );
      // The outline, as the last write wrote it when each library's digest,
      // kind and exports are as they were, in the same order.
      final Set<Library> ownSet = own.toSet();
      final List<Library> order = [
        for (final Library library in component.libraries)
          if (ownSet.contains(library)) library,
      ];
      final _Outline? last = keptOutline;
      Uint8List? bytes;
      if (digests != null && last != null && last.fits(order, digests, whole)) {
        bytes = last.bytes;
      } else if (own.isNotEmpty) {
        final Set<Library> plain = ownSet.difference(whole);
        final builder = BytesBuilder(copy: false);
        if (plain.isNotEmpty) {
          builder.add(_serialize(component, plain.contains, sources: false));
        }
        if (whole.isNotEmpty) {
          builder.add(
            _serialize(
              component,
              whole.contains,
              textless: r.embedSources ? const [] : ownFiles,
            ),
          );
        }
        bytes = builder.takeBytes();
      }
      if (written != null) {
        _timing?.fact(
          'outline',
          identical(bytes, last?.bytes) ? 'kept' : 'written',
        );
        if (digests != null && bytes != null) {
          written.outline = _Outline(order, digests, whole, bytes);
        }
      }
      if (bytes != null) {
        File('$outline/$_outlineDill').writeAsBytesSync(bytes);
      }
      if (closure != null) {
        carried = _writeClosure(closure, bytes, outline, named, carriedDirs!);
      }
      if (digests != null) {
        if (records) {
          try {
            _exports = _exportsOf(r, own, digests, leftOut);
          } on StateError {
            // An export nothing binds: a dependant counts as using the whole.
          }
        } else {
          await _writeLibraryDigests(r, own, digests, leftOut);
        }
      }
    } finally {
      for (final void Function() undo in restore) {
        undo();
      }
    }
    File('$outline/index.json').writeAsStringSync(
      '${json.convert({
        'version': 2,
        'outline': own.isEmpty ? null : _outlineDill,
        'excluded': staged..sort(),
        'reasons': {for (final String key in staged) key: reasons[key]},
        if (r.staticOutline) 'static': true,
        ...carried,
      })}\n',
    );
    return written;
  }
}

/// The digest of each of [own]'s libraries (see [_writeLibraryDigests]):
/// the SHA-256 of its outline written by itself, without the declarations
/// it re-exports, [whole] ones with offsets and line starts, as the outline
/// writes them. Each library is already stripped to its outline.
///
/// A library of the module's last write ([before]) that this compile
/// [reused] keeps the digest it had when nothing its kernel holds changed
/// (see [_Kept]); [written] records each for the next write.
Map<Library, String> _digestsOf(
  Component component,
  List<Library> own,
  Set<Library> whole,
  List<Uri> ownFiles, {
  bool embedSources = false,
  required _Written? before,
  required Set<Library> reused,
  required _Written? written,
  required WorkerTiming? timing,
}) {
  final digests = Map<Library, String>.identity();
  var serialized = 0;
  _withTextless(component, embedSources ? const [] : ownFiles, () {
    final fingerprinter = _SourceFingerprinter();
    for (final Library library in own) {
      final bool isWhole = whole.contains(library);
      _Kept? kept = before?.digests[library];
      if (kept == null ||
          kept.whole != isWhole ||
          !kept.fits([library], reused, component.uriToSource, fingerprinter)) {
        final List<Reference> exports = List.of(library.additionalExports);
        library.additionalExports.clear();
        final List<_SourceEntry>? seen = written == null ? null : [];
        final Uint8List bytes;
        try {
          bytes = _serializeGroup(
            component,
            [library],
            whole: isWhole,
            seen: seen,
            fingerprinter: fingerprinter,
          );
        } finally {
          library.additionalExports.addAll(exports);
        }
        kept = _Kept(
          [library],
          seen,
          digest: _hex(sha256Of(bytes)),
          whole: isWhole,
        );
        serialized++;
      }
      written?.digests[library] = kept;
      digests[library] = kept.digest!;
    }
  });
  if (written != null) timing?.fact('digests', '$serialized/${own.length}');
  return digests;
}

/// Writes the module's library digests (see [Request.libraryDigests]): the
/// [digests] of its [own] libraries, and what each file [leftOut] is.
///
/// The digest of a library (see [_digestsOf]) changes when its outline
/// does: a signature, a constant, a const constructor, a directive. A part
/// file, a file the module leaves out and a file that is neither have a
/// line of text instead, and `.libraries` names each file with what it is,
/// after a first line with the number of name shards.
///
/// What each library exports by name is in the name shards instead
/// (`.names/<i>`, see [Request.nameShards]): a name added to a barrel's
/// library changes the shard of that name, not the barrel's digest. The
/// first line of each shard is the number of shards: with another number, a
/// name may be in another shard. Each extension the module exports is in
/// `.extensions`, with each library that exports it, which every dependant
/// reads: an extension applies to code that does not name it. Its first line
/// names the packages the module has sources of, for the dependant that has
/// one of the same package (see [Compiler._sharesSources]).
Future<void> _writeLibraryDigests(
  Request r,
  List<Library> own,
  Map<Library, String> digests,
  Map<Uri, _LeftOut> leftOut,
) async {
  final String root = r.libraryDigests!;
  final content = <String, String>{};
  final kind = <String, String>{};
  for (final Library library in own) {
    final String key = _canonicalKey(library.fileUri, r);
    content[key] = '${digests[library]}\n';
    kind[key] = 'library';
    for (final LibraryPart part in library.parts) {
      final String partKey = _canonicalKey(
        library.fileUri.resolve(part.partUri),
        r,
      );
      content[partKey] = 'part of $key\n';
      kind[partKey] = 'part';
    }
  }
  for (final (:file, source: _, :reason) in Compiler._filesLeftOut(leftOut)) {
    final String key = _canonicalKey(file, r);
    content.putIfAbsent(key, () => 'left out: $reason\n');
    kind.putIfAbsent(key, () => 'left out');
  }
  final keys = r.libraryDigestKeys.toSet().toList()..sort();
  final count = '$_shardsLine\t${r.nameShards}\n';
  final files = <String, Object>{
    for (final String key in keys) '$root/$key': content[key] ?? 'none\n',
    '$root/.libraries':
        '$count'
        '${keys.map((key) => '$key\t${kind[key] ?? 'none'}\n').join()}',
  };
  final shards = List.generate(r.nameShards, (_) => <String>{});
  final extensions = <String>{};
  for (final Library library in own) {
    final String exporter = _canonicalKey(library.fileUri, r);
    for (final ExportedName entry in exportedNames(library)) {
      shards[nameShard(entry.name, r.nameShards)].add(
        '${entry.name}\t${entry.kind}\t${entry.declaring}\t$exporter',
      );
    }
    for (final String extension in exportedExtensions(library)) {
      extensions.add('$extension\t$exporter');
    }
  }
  for (var i = 0; i < r.nameShards; i++) {
    files['$root/$_namesDir/$i'] = '$count${_lines(shards[i])}';
  }
  final packages = {for (final Uri uri in r.sources) ?packageOfUri('$uri')};
  files['$root/$_extensionsFile'] =
      '${[_packagesLine, ...packages.toList()..sort()].join('\t')}\n'
      '${_lines(extensions)}';
  await _writeFiles(files);
}

/// Whether the record of the environment or a fix-up's marker says what the
/// module of [r] gives its dependants: no library digests of it do.
bool _recordsExports(Request r) =>
    (r.envRecord != null || r.fixupOf != null) &&
    r.libraryDigests == null &&
    !r.entry;

/// What [_writeLibraryDigests] would write for the module, as few digests.
ModuleExports _exportsOf(
  Request r,
  List<Library> own,
  Map<Library, String> digests,
  Map<Uri, _LeftOut> leftOut,
) {
  final other = <String>{
    for (final _LeftOut library in leftOut.values)
      for (final Uri file in library.files)
        'left out\t${_canonicalKey(file, r)}\t${library.reason}',
    for (final Library library in own) ...[
      for (final ExportedName entry in exportedNames(library))
        '${entry.name}\t${entry.kind}\t${entry.declaring}\t'
            '${library.importUri}',
      for (final String extension in exportedExtensions(library))
        '$extension\t${library.importUri}',
    ],
  };
  return {
    for (final Library library in own)
      '${library.importUri}': digests[library]!,
    otherExports: _hex(sha256Of(utf8.encode(_lines(other)))),
  };
}

/// Puts the kernels [bytesOf] (one per entry of [kernels], in order) into
/// bundles of [size] consecutive kernels, `[output]/k<n>.bin` in
/// [files], and says in each entry of [kernels] where its kernel is: the
/// `bundle` file, the `offset` in it and the `length`. The entry's `dill`
/// stays the name the kernel would have as a file of its own, which is what
/// `kernel_link` and its base keys call it.
void _bundleKernels(
  List<Map<String, Object>> kernels,
  List<Uint8List> bytesOf,
  String output,
  Map<String, Object> files,
  int size,
) {
  final int step = max(size, 1);
  for (var first = 0; first < kernels.length; first += step) {
    final String name = 'k${first ~/ step}.bin';
    final int end = min(first + step, kernels.length);
    final bundle = BytesBuilder(copy: false);
    for (var i = first; i < end; i++) {
      kernels[i]
        ..['bundle'] = name
        ..['offset'] = bundle.length
        ..['length'] = bytesOf[i].length;
      bundle.add(bytesOf[i]);
    }
    files['$output/$name'] = bundle.takeBytes();
  }
}

/// Writes each of [files], a path to its text or its bytes, each directory
/// created once: a module writes one file per source, one per name shard,
/// and one kernel per group. The files are written one after another,
/// synchronously: creating a file is most of what writing a small one costs,
/// and synchronous writes do not wait on the event loop as `dart:io`'s
/// asynchronous ones do.
Future<void> _writeFiles(Map<String, Object> files) async {
  for (final String dir in {
    for (final String path in files.keys) File(path).parent.path,
  }) {
    Directory(dir).createSync(recursive: true);
  }
  for (final MapEntry(key: String path, value: Object content)
      in files.entries) {
    switch (content) {
      case final String text:
        File(path).writeAsStringSync(text);
      case final List<int> bytes:
        File(path).writeAsBytesSync(bytes);
    }
  }
}

/// The first line of `.libraries` and of each name shard: the number of name
/// shards.
const _shardsLine = '.shards';

/// Where a module's name shards are, below its digests.
const _namesDir = '.names';

/// The first line of a module's `.extensions`: the packages it has sources
/// of.
const _packagesLine = '.packages';

/// The extensions a module exports, below its digests.
const _extensionsFile = '.extensions';

String _lines(Set<String> lines) =>
    (lines.toList()..sort()).map((line) => '$line\n').join();

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Uint8List _unhex(String hex) => Uint8List.fromList([
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);

/// Collects, over the trees it visits, the library of the class of each
/// instance constant, nested ones included, and of every class in that
/// class's chain of super classes and mixins ([libraries]); and, as
/// [_NamedLibraries] does, the library of every node they refer to
/// ([named]).
class _ConstantClasses extends RecursiveVisitor {
  _ConstantClasses();

  /// What each of [parts] found, together; only the libraries [keep] keeps
  /// when it is given.
  _ConstantClasses.union(
    List<_ConstantClasses> parts, [
    bool Function(Library)? keep,
  ]) {
    for (final _ConstantClasses part in parts) {
      libraries.addAll(
        keep == null ? part.libraries : part.libraries.where(keep),
      );
      named.addAll(keep == null ? part.named : part.named.where(keep));
    }
  }

  final Set<Library> libraries = {};
  final Set<Library> named = {};
  final Set<Constant> _seen = Set.identity();

  @override
  void defaultMemberReference(Member node) => named.add(node.enclosingLibrary);

  @override
  void visitClassReference(Class node) => named.add(node.enclosingLibrary);

  @override
  void visitTypedefReference(Typedef node) => named.add(node.enclosingLibrary);

  @override
  void visitExtensionReference(Extension node) =>
      named.add(node.enclosingLibrary);

  @override
  void visitExtensionTypeDeclarationReference(ExtensionTypeDeclaration node) =>
      named.add(node.enclosingLibrary);

  @override
  void defaultConstantReference(Constant constant) {
    if (!_seen.add(constant)) return;
    if (constant is InstanceConstant) {
      for (Class? c = constant.classNode; c != null; c = c.superclass) {
        libraries.add(c.enclosingLibrary);
        if (c.mixedInClass case final Class mixin) {
          libraries.add(mixin.enclosingLibrary);
        }
        // The VM target's outline has the mixin application turned into a
        // class of its own, with the mixin last among its interfaces.
        if (c.isEliminatedMixin && c.implementedTypes.isNotEmpty) {
          libraries.add(c.implementedTypes.last.classNode.enclosingLibrary);
        }
      }
    }
    constant.visitChildren(this);
  }
}

/// Collects the library of every node the trees it visits refer to, the
/// classes and members of constants included. What a library re-exports it
/// does not refer to: the names it exports are in the name shards.
class _NamedLibraries extends RecursiveVisitor {
  final Set<Library> libraries = {};
  final Set<Constant> _seen = Set.identity();

  void collect(Library library) => library.visitChildren(this);

  @override
  void defaultMemberReference(Member node) =>
      libraries.add(node.enclosingLibrary);

  @override
  void visitClassReference(Class node) => libraries.add(node.enclosingLibrary);

  @override
  void visitTypedefReference(Typedef node) =>
      libraries.add(node.enclosingLibrary);

  @override
  void visitExtensionReference(Extension node) =>
      libraries.add(node.enclosingLibrary);

  @override
  void visitExtensionTypeDeclarationReference(ExtensionTypeDeclaration node) =>
      libraries.add(node.enclosingLibrary);

  @override
  void defaultConstantReference(Constant constant) {
    if (_seen.add(constant)) constant.visitChildren(this);
  }
}

/// Collects, by `<library import URI>|<declaration key>`, every top-level
/// declaration the trees it visits refer to (see [declarationKey]), the
/// classes of constants and their super classes included.
class _ReferencedDecls extends RecursiveVisitor {
  final Set<String> keys = {};
  final Set<Constant> _seen = Set.identity();

  void collect(Library library) => library.visitChildren(this);

  void _add(TreeNode node, Library library) {
    if (declarationKey(node) case final String key) {
      keys.add('${library.importUri}|$key');
    }
  }

  @override
  void defaultMemberReference(Member node) => _add(node, node.enclosingLibrary);

  @override
  void visitClassReference(Class node) => _add(node, node.enclosingLibrary);

  @override
  void visitTypedefReference(Typedef node) => _add(node, node.enclosingLibrary);

  @override
  void visitExtensionReference(Extension node) =>
      _add(node, node.enclosingLibrary);

  @override
  void visitExtensionTypeDeclarationReference(ExtensionTypeDeclaration node) =>
      _add(node, node.enclosingLibrary);

  @override
  void defaultConstantReference(Constant constant) {
    if (!_seen.add(constant)) return;
    if (constant is InstanceConstant) {
      for (Class? c = constant.classNode; c != null; c = c.superclass) {
        _add(c, c.enclosingLibrary);
        if (c.mixedInClass case final Class mixin) {
          _add(mixin, mixin.enclosingLibrary);
        }
        if (c.isEliminatedMixin && c.implementedTypes.isNotEmpty) {
          final Class mixin = c.implementedTypes.last.classNode;
          _add(mixin, mixin.enclosingLibrary);
        }
      }
    }
    constant.visitChildren(this);
  }
}

/// Keeps the front end's cache of loaded outlines at one outline per library.
///
/// Every outline the front end loads binds the shared references of its
/// libraries (one per class, member and library, by canonical name) to its
/// own nodes. An older outline of the same library that stays cached then has
/// nodes its own references no longer reach: a later request that reuses it
/// builds its dependency's classes from those nodes, while every reference,
/// such as a dependant's `extends`, reaches the newer outline's. That request
/// sees two copies of one class, and the front end fails on it (a
/// `super(...)` whose constructor belongs to neither copy's hierarchy: "Null
/// check operator used on a null value" in `visitInternalSuperInitializer`;
/// "No class info for ..." in the class hierarchy).
///
/// The front end means to evict the older outline when it loads one that
/// defines the same library, by the owner it records for each library
/// (`InitializedCompilerState.workerInputCacheLibs`). But when it evicts one,
/// it records no owner for the library it loaded
/// (`initializeIncrementalCompiler` in the SDK's
/// `pkg/front_end/lib/src/api_unstable/modular_incremental_compilation.dart`,
/// the same at 3.13.5 and on `main` in November 2026), so the next outline of
/// that library, loaded from a third URI, evicts nothing. A worker sees one
/// library under several URIs whenever a build has one module in two
/// configurations with the same target and environment (`bazel-out/k8-dbg`
/// and `bazel-out/k8-dbg-ST-<hash>`; a tool's module and the target's), and
/// Bazel hands such requests to one worker in any order.
///
/// So after every initialization: each cached outline that is not an input
/// of this request and defines a library an input defines is dropped (the
/// inputs own the references now), and the owner of every cached library is
/// recorded again from what stays.
void _keepOneOutlinePerLibrary(
  fe.InitializedCompilerState state,
  List<Uri> inputs,
) {
  final cache = state.workerInputCache!;
  final Set<Uri> current = inputs.toSet();
  final defined = <Uri>{
    for (final Uri uri in current)
      if (cache[uri] case final input?)
        for (final Library library in input.component.libraries)
          library.importUri,
  };
  cache.removeWhere(
    (Uri uri, input) =>
        !current.contains(uri) &&
        input.component.libraries.any(
          (Library library) => defined.contains(library.importUri),
        ),
  );
  state.workerInputCacheLibs!
    ..clear()
    ..addAll({
      for (final MapEntry(key: Uri uri, value: input) in cache.entries)
        for (final Library library in input.component.libraries)
          library.importUri: uri,
    });
}

/// The path of a multi-root [file] below its root: the key a module index
/// names a library by.
/// [path] with `/` between its segments, as Bazel writes an exec path on
/// every host: a library digest's key, and each path of one in `.libraries`
/// and in the unused-inputs list, is compared with a key made from a
/// library's URI (see [_key]) and with the path Bazel declared, never with
/// a host path.
String posixPath(String path) => path.replaceAll(r'\', '/');

String _key(Uri file, Request r) =>
    file.isScheme(r.scheme) ? file.path.substring(1) : '$file';

String _canonicalKey(Uri file, Request r) => _key(_collapseSlashes(file), r);

/// The strongly connected components of [own]'s import graph, each sorted,
/// every component after the components it reaches (Tarjan's algorithm).
/// [own] is sorted, and so are the successors, so the same libraries always
/// give the same components in the same order.
List<List<Library>> _stronglyConnected(List<Library> own) {
  final members = own.toSet();
  int byFile(Library a, Library b) => '${a.fileUri}'.compareTo('${b.fileUri}');
  final List<List<Library>> components = stronglyConnected(
    own,
    (Library library) => {
      for (final LibraryDependency dependency in library.dependencies)
        if (members.contains(dependency.targetLibrary))
          dependency.targetLibrary,
    }.toList()..sort(byFile),
  );
  for (final component in components) {
    component.sort(byFile);
  }
  return components;
}

/// The URIs of the conditional imports and exports in [source]: the default
/// and each configuration's, as written. Parsed by the SDK's own parser,
/// which skips every declaration body.
List<String> _conditionalUris(Uint8List source) {
  final listener = _ConditionalUris();
  try {
    TopLevelParser(
      listener,
      experimentalFeatures: const DefaultExperimentalFeatures(),
    ).parseUnit(scan(source).tokens);
  } catch (_) {
    // A source the parser cannot read fails its compile on its own.
    return const [];
  }
  return listener.uris;
}

class _ConditionalUris extends Listener with ImportEndListener {
  final List<String> uris = [];
  bool _inDirective = false;
  bool _inCondition = false;
  final List<String> _strings = [];
  final List<String> _conditional = [];

  @override
  void beginImport(Token importKeyword) => _begin();

  @override
  void beginExport(Token token) => _begin();

  void _begin() {
    _inDirective = true;
    _default = null;
    _strings.clear();
    _conditional.clear();
  }

  @override
  void beginConditionalUri(Token ifKeyword) {
    _inCondition = true;
    _strings.clear();
  }

  @override
  void endConditionalUri(Token ifKeyword, Token leftParen, Token? equalSign) {
    // The last string of a configuration is its URI; one before it is the
    // value the condition compares with.
    if (_strings.isNotEmpty) _conditional.add(_strings.last);
    _inCondition = false;
    _strings.clear();
  }

  /// The directive's first string: its default URI.
  String? _default;

  @override
  void beginLiteralString(Token token) {
    if (!_inDirective) return;
    final String value = unescapeString(token.lexeme, token, this);
    if (_inCondition) {
      _strings.add(value);
    } else {
      _default ??= value;
    }
  }

  @override
  void importEnded() => _end();

  @override
  void endExport(Token exportKeyword, Token semicolon) => _end();

  void _end() {
    if (_conditional.isNotEmpty) {
      uris.addAll([?_default, ..._conditional]);
    }
    _inDirective = false;
    _default = null;
    _strings.clear();
    _conditional.clear();
  }
}

/// The kernel `frontend_server --native-assets` appends to a JIT program for
/// the mapping in [path]: one library, `vm:ffi:native-assets`, whose pragma
/// carries the mapping the VM resolves `@Native` assets with. As the SDK's
/// `NativeAssetsSynthesizer` writes it, against a stand-in `pragma` class: the
/// reference is symbolic, so the kernel binds it to `dart:core`'s.
Uint8List _nativeAssetsKernel(String path) {
  final Object? yaml = loadYaml(File(path).readAsStringSync());
  final Object? version = yaml is Map ? yaml['format-version'] : null;
  final Object? assets = yaml is Map ? yaml['native-assets'] : null;
  if (version is! List || version.isEmpty || version.first != 1) {
    throw FormatException("$path: expected 'format-version: [1, ...]'.");
  }
  if (assets is! Map) {
    throw FormatException("$path: expected a 'native-assets' map.");
  }
  final dummy = Uri.parse('dummy');
  final dartCore = Uri.parse('dart:core');
  final pragma = Class(
    name: 'pragma',
    fileUri: dartCore,
    fields: [
      Field.immutable(Name('name'), fileUri: dummy),
      Field.immutable(Name('options'), fileUri: dummy),
    ],
  );
  Component(
    libraries: [
      Library(dartCore, fileUri: dummy, classes: [pragma]),
    ],
  );
  // The type arguments are a `List<DartType>` in the 3.13 kernel and a
  // `DartTypeList` (an extension type over that list) in the 3.14 one.
  Expression annotation(String name, Constant options) => ConstantExpression(
    InstanceConstant(pragma.reference, <DartType>[] as dynamic, {
      pragma.fields[0].fieldReference: StringConstant(name),
      pragma.fields[1].fieldReference: options,
    }),
  );
  final library = Library(
    Uri.parse('vm:ffi:native-assets'),
    name: 'vm:ffi:native-assets',
    fileUri: dummy,
    annotations: [
      annotation('vm:entry-point', NullConstant()),
      annotation('vm:ffi:native-assets', jsonToKernelConstant(assets)),
    ],
  );
  final sink = _Bytes();
  BinaryPrinter(sink).writeComponentFile(Component(libraries: [library]));
  return sink.builder.takeBytes();
}

/// As `makeStable` in the SDK's `compute_kernel.dart`, for the libraries of
/// [component] this request [compiled] from source: only they are written.
///
/// They are put in order of file among the slots they hold, so what is
/// written keeps the order a sort of the whole component gives it, and only
/// they are named. The other libraries, the platform's and each dependency
/// outline's, were named when they were read, and sorting and naming every
/// library of the closure cost each request time in proportion to the
/// closure, not to the module.
///
/// The members the front end adds (a `noSuchMethod` forwarder, say, or the
/// tear-offs of a typedef) are sorted too: it goes by the members of another
/// class, and lists those of a library it reuses in another order than those of
/// one it compiles.
///
/// So are the constructors a file's constants call: the front end lists
/// them as it evaluates the constants, and a constant that another library
/// reads is evaluated earlier when that library is compiled as well.
void _makeStable(
  Component component,
  List<Library> compiled,
  Uri Function(Uri) fileOf,
) {
  final Set<Library> mine = compiled.toSet();
  final List<Library> all = component.libraries;
  final List<int> slots = [
    for (final (int i, Library library) in all.indexed)
      if (mine.contains(library)) i,
  ];
  final List<Library> sorted = [for (final int i in slots) all[i]]
    ..sort((a, b) => '${a.fileUri}'.compareTo('${b.fileUri}'));
  for (final (int j, int i) in slots.indexed) {
    all[i] = sorted[j];
  }
  component.problemsAsJson?.sort();
  // Members are named in their order, and written in it too.
  for (final Library library in sorted) {
    _sortAdded(library.procedures);
    for (final Class declared in library.classes) {
      _sortAdded(declared.procedures, all: declared.isEliminatedMixin);
    }
  }
  // Every library is named before any export list is sorted: references
  // sort by name, and a barrel sorts before the files it exports.
  for (final Library library in sorted) {
    component.computeCanonicalNamesForLibrary(library);
  }
  for (final Library library in sorted) {
    library.additionalExports.sort();
    library.problemsAsJson?.sort();
    for (final Uri file in Compiler._filesOf(library, fileOf)) {
      final Source? source = component.uriToSource[file];
      if (source?.constantCoverageConstructors case final constructors?) {
        final List<Reference> inOrder = constructors.toList()..sort();
        source!.constantCoverageConstructors = inOrder.toSet();
      }
    }
  }
}

/// Puts those of [procedures] that the front end added in one order, in the
/// places they have among the declared ones. In a class that applies a mixin
/// that is [all]: the copies take the places of stubs, and those are in the
/// order in which the package first asked for the members.
void _sortAdded(List<Procedure> procedures, {bool all = false}) {
  final List<int> places = [
    for (final (int i, Procedure procedure) in procedures.indexed)
      if (all ||
          procedure.stubKind != ProcedureStubKind.Regular ||
          procedure.name.text.startsWith('_#'))
        i,
  ];
  if (places.length < 2) return;
  String key(Procedure procedure) => [
    procedure.name.text,
    procedure.name.library?.importUri ?? '',
    procedure.kind.index,
  ].join(' ');
  final List<Procedure> added = [for (final int i in places) procedures[i]]
    ..sort((a, b) => key(a).compareTo(key(b)));
  for (final (int i, int place) in places.indexed) {
    if (!identical(procedures[place], added[i])) procedures[place] = added[i];
  }
}

/// Serializes the libraries [filter] keeps. With [sources] the kernel
/// carries offsets and the source table; the text of the files in [textless]
/// is left out of it, which leaves their line starts.
///
/// Only the module's own files lose their text. A kernel also names files of
/// other libraries (a member copied from a mixin keeps its file), and their
/// entries are written as the library that owns them has them: the VM
/// refuses a program whose kernels disagree about one file, and a Flutter
/// link begins with the platform, which holds the SDK's text.
Uint8List _serialize(
  Component component,
  bool Function(Library) filter, {
  bool sources = true,
  Iterable<Uri> textless = const [],
}) {
  final sink = _Bytes();
  _withTextless(
    component,
    textless,
    () => BinaryPrinter(
      sink,
      libraryFilter: filter,
      includeSources: sources,
      includeOffsets: sources,
    ).writeComponentFile(component),
  );
  return sink.builder.takeBytes();
}

/// Runs [body] with the source of each file of [textless] in [component]
/// emptied of its text, its line starts kept, and restores them after.
void _withTextless(
  Component component,
  Iterable<Uri> textless,
  void Function() body,
) {
  final Map<Uri, Source> table = component.uriToSource;
  final saved = <Uri, Source>{};
  for (final Uri file in textless) {
    final Source? source = table[file];
    if (source == null) continue;
    saved[file] = source;
    table[file] = Source.emptySource(
      source.lineStarts,
      source.importUri,
      source.fileUri,
    )..constantCoverageConstructors = source.constantCoverageConstructors;
  }
  try {
    body();
  } finally {
    table.addAll(saved);
  }
}

/// [libraries], in the order [component] holds them, as one kernel with
/// offsets and sources, as [_serialize] writes them with a filter that keeps
/// only them.
///
/// The kernel is written from a component that holds only [libraries] and
/// shares [component]'s names, source table and metadata, so writing it
/// costs what they hold, not what the whole component holds. Each library's
/// parent is then that component: the caller sets it back, unless [whole]
/// is given.
///
/// With [whole] false it is written as the outline writes a library that
/// keeps neither offsets nor sources, and without the component's problems,
/// as a library's digest is: an outline library's own problems are already
/// gone. The libraries are the component's again after.
///
/// With [seen], each entry of the source table the kernel holds is added to
/// it (see [_Kept]).
Uint8List _serializeGroup(
  Component component,
  List<Library> libraries, {
  bool? whole,
  List<_SourceEntry>? seen,
  _SourceFingerprinter? fingerprinter,
}) {
  final sub = Component(
    nameRoot: component.root,
    libraries: libraries,
    uriToSource: component.uriToSource,
  )..problemsAsJson = whole == null ? component.problemsAsJson : null;
  // Metadata the front end attached to the component itself is written
  // with the component's own node.
  final moved = <MetadataRepository<dynamic>>[];
  for (final MetadataRepository<dynamic> repository
      in component.metadata.values) {
    sub.addMetadataRepository(repository);
    if (repository.mapping.containsKey(component)) {
      repository.mapping[sub] = repository.mapping[component];
      moved.add(repository);
    }
  }
  final sink = _Bytes();
  try {
    (seen == null
            ? BinaryPrinter(
                sink,
                includeSources: whole ?? true,
                includeOffsets: whole ?? true,
              )
            : _SeenPrinter(
                sink,
                seen,
                fingerprinter!,
                includeSources: whole ?? true,
                includeOffsets: whole ?? true,
              ))
        .writeComponentFile(sub);
  } finally {
    for (final MetadataRepository<dynamic> repository in moved) {
      repository.mapping.remove(sub);
    }
    if (whole != null) {
      for (final Library library in libraries) {
        library.parent = component;
      }
    }
  }
  return sink.builder.takeBytes();
}

/// A compact fingerprint of an entry of a kernel's source table, as the
/// kernel was written with it: digests of the [Source] fields and constant
/// coverage constructors, without pinning [Source] text or AST nodes.
typedef _SourceEntry = ({Uri uri, Uint8List? source, Uint8List? coverage});

/// Cached SHA-256 digest of a textless [Source] keyed by its `lineStarts`
/// object; outdated when `source` is non-empty, `importUri`/`fileUri` differ,
/// or `lineStarts` is replaced or mutated in place.
typedef _CachedLineDigest = ({Uri? importUri, Uri? fileUri, Uint8List digest});

final Expando<_CachedLineDigest> _emptySourceDigestCache = Expando();

/// Computes and caches compact digests for [Source] entries during one write
/// pass so [_Kept] retains hashes instead of raw [Source] buffers and AST
/// references.
class _SourceFingerprinter {
  final Map<Source, Uint8List> _sources = Map.identity();
  final Map<Source, Uint8List?> _coverages = Map.identity();

  /// Returns a SHA-256 digest of [s]'s URIs, line starts, and source bytes, or
  /// null when [s] is null.
  Uint8List? source(Source? s) {
    if (s == null) return null;
    final Uint8List? cached = _sources[s];
    if (cached != null) return cached;
    final List<int>? starts = s.lineStarts;
    final bool cacheable =
        s.source.isEmpty && starts != null && starts.isNotEmpty;
    if (cacheable) {
      final _CachedLineDigest? hit = _emptySourceDigestCache[starts];
      if (hit != null &&
          hit.importUri == s.importUri &&
          hit.fileUri == s.fileUri) {
        return _sources[s] = hit.digest;
      }
    }
    final b = BytesBuilder(copy: false);
    _addUri(b, s.importUri);
    _addUri(b, s.fileUri);
    if (starts == null || starts.isEmpty) {
      b.addByte(0);
    } else {
      b.addByte(1);
      final data = ByteData((starts.length + 1) * 8);
      data.setUint64(0, starts.length);
      for (var i = 0; i < starts.length; i++) {
        data.setInt64((i + 1) * 8, starts[i]);
      }
      b.add(data.buffer.asUint8List());
    }
    b.add(s.source);
    final Uint8List digest = sha256Of(b.takeBytes());
    if (cacheable) {
      _emptySourceDigestCache[starts] = (
        importUri: s.importUri,
        fileUri: s.fileUri,
        digest: digest,
      );
    }
    return _sources[s] = digest;
  }

  /// Returns a SHA-256 digest of [s]'s constant coverage constructors in
  /// order, or null when absent or empty.
  Uint8List? coverage(Source? s) {
    if (s == null) return null;
    if (_coverages.containsKey(s)) return _coverages[s];
    final Set<Reference>? refs = s.constantCoverageConstructors;
    if (refs == null || refs.isEmpty) return _coverages[s] = null;
    final b = BytesBuilder(copy: false);
    final header = ByteData(8)..setUint64(0, refs.length);
    b.add(header.buffer.asUint8List());
    for (final Reference ref in refs) {
      final CanonicalName? name = ref.canonicalName;
      if (name == null) {
        b.addByte(0);
        final id = ByteData(8)..setInt64(0, identityHashCode(ref));
        b.add(id.buffer.asUint8List());
      } else {
        b.addByte(1);
        final parts = <String>[];
        for (CanonicalName? cur = name; cur != null; cur = cur.parent) {
          parts.add(cur.name);
        }
        final count = ByteData(4)..setUint32(0, parts.length);
        b.add(count.buffer.asUint8List());
        for (var i = parts.length - 1; i >= 0; i--) {
          final List<int> bytes = utf8.encode(parts[i]);
          final len = ByteData(4)..setUint32(0, bytes.length);
          b.add(len.buffer.asUint8List());
          b.add(bytes);
        }
      }
    }
    return _coverages[s] = sha256Of(b.takeBytes());
  }
}

void _addUri(BytesBuilder b, Uri? uri) {
  if (uri == null) {
    b.addByte(0);
    return;
  }
  final List<int> bytes = utf8.encode(uri.toString());
  final len = ByteData(4)..setUint32(0, bytes.length);
  b.addByte(1);
  b.add(len.buffer.asUint8List());
  b.add(bytes);
}

bool _sameBytes(Uint8List? a, Uint8List? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// A [BinaryPrinter] that records each entry of the source table it writes.
class _SeenPrinter extends BinaryPrinter {
  _SeenPrinter(
    super.sink,
    this.seen,
    this.fingerprinter, {
    super.includeSources,
    super.includeOffsets,
  });

  final List<_SourceEntry> seen;
  final _SourceFingerprinter fingerprinter;

  @override
  void writeUriToSource(Map<Uri, Source> uriToSource) =>
      super.writeUriToSource(_SeenSources(uriToSource, seen, fingerprinter));
}

/// The source table, recording each entry looked up in it.
class _SeenSources extends MapView<Uri, Source> {
  _SeenSources(super.map, this.seen, this.fingerprinter);

  final List<_SourceEntry> seen;
  final _SourceFingerprinter fingerprinter;

  @override
  Source? operator [](Object? key) {
    final Source? source = super[key];
    seen.add((
      uri: key! as Uri,
      source: fingerprinter.source(source),
      coverage: fingerprinter.coverage(source),
    ));
    return source;
  }
}

/// What a kept module's last write wrote (see [Compiler._write]), for its
/// next write to write again what did not change.
class _Written {
  _Written(Component component)
    : problems = component.problemsAsJson?.toList(),
      metadata = [
        component.mainMethod?.reference,
        for (final MapEntry(
              key: String tag,
              value: MetadataRepository<dynamic> repository,
            )
            in component.metadata.entries) ...[
          tag,
          repository.mapping[component],
        ],
      ];

  /// The component's problems, which a module's kernels and its outline
  /// hold.
  final List<String>? problems;

  /// What every kernel holds of the component's own: its `main`, and its
  /// metadata's tags and the entries for the component itself.
  final List<Object?> metadata;

  /// The kernel of each group of the module, by its first library.
  final Map<Library, _Kept> groups = Map.identity();

  /// The digest of each library.
  final Map<Library, _Kept> digests = Map.identity();

  _Outline? outline;
}

/// A kernel of [libraries] a kept module's write made: its [bytes], or the
/// [digest] of a library's outline.
///
/// A later write of the module writes the same kernel again, and need not
/// serialize it, when the front end reused each of the libraries (the very
/// nodes, whose sources did not change: they hold what they held), each
/// library holds the problems it held, and each entry of the source table the
/// kernel holds is as it was. The caller checks what the kernel holds of the
/// component: its problems and metadata (see [_Written]).
class _Kept {
  _Kept(
    this.libraries,
    this.sources, {
    this.bytes,
    this.digest,
    this.whole = false,
  }) : problems = digest != null
           ? null
           : [
               for (final Library library in libraries)
                 library.problemsAsJson?.toList(),
             ];

  final List<Library> libraries;

  /// The problems of each library; null for a digest, which is of the
  /// library stripped of them.
  final List<List<String>?>? problems;

  /// The entries of the source table; null when the kernel is not kept.
  final List<_SourceEntry>? sources;
  final Uint8List? bytes;
  final String? digest;

  /// Whether the digest is of a library that keeps offsets and sources.
  final bool whole;

  /// Whether [now], the libraries of a kernel to write, write this one,
  /// with the source table [table].
  bool fits(
    List<Library> now,
    Set<Library> reused,
    Map<Uri, Source> table,
    _SourceFingerprinter fingerprinter,
  ) {
    final List<_SourceEntry>? sources = this.sources;
    final List<List<String>?>? problems = this.problems;
    if (sources == null || now.length != libraries.length) return false;
    for (final (int i, Library library) in now.indexed) {
      if (!identical(library, libraries[i]) ||
          !reused.contains(library) ||
          (problems != null &&
              !_sameObjects(library.problemsAsJson, problems[i]))) {
        return false;
      }
    }
    for (final _SourceEntry entry in sources) {
      final Source? source = table[entry.uri];
      if (!_sameBytes(fingerprinter.source(source), entry.source) ||
          !_sameBytes(fingerprinter.coverage(source), entry.coverage)) {
        return false;
      }
    }
    return true;
  }
}

/// A kept module's outline: its [bytes], and the [digests], kinds ([whole])
/// and [exports] of the libraries it was written from, as the component
/// orders them.
class _Outline {
  _Outline(
    List<Library> order,
    Map<Library, String> digests,
    Set<Library> whole,
    this.bytes,
  ) : digests = [for (final Library library in order) digests[library]!],
      whole = [for (final Library library in order) whole.contains(library)],
      exports = [
        for (final Library library in order) library.additionalExports.toList(),
      ];

  final List<String> digests;
  final List<bool> whole;
  final List<List<Reference>> exports;
  final Uint8List bytes;

  /// Whether the outline of the libraries [order] names, with [digests],
  /// of which [whole] keep offsets, is this one.
  ///
  /// A library's digest is of its outline by itself, without what it
  /// re-exports; the same digest, kind and exports in the same order write
  /// the same outline.
  bool fits(
    List<Library> order,
    Map<Library, String> digests,
    Set<Library> whole,
  ) {
    if (order.length != this.digests.length) return false;
    for (final (int i, Library library) in order.indexed) {
      if (digests[library] != this.digests[i] ||
          whole.contains(library) != this.whole[i] ||
          !_sameObjects(library.additionalExports, exports[i])) {
        return false;
      }
    }
    return true;
  }
}

/// Whether [a] and [b] hold the same objects in the same order; null holds
/// none.
bool _sameObjects(List<Object?>? a, List<Object?>? b) {
  if (identical(a, b)) return true;
  final List<Object?> x = a ?? const [];
  final List<Object?> y = b ?? const [];
  if (x.length != y.length) return false;
  for (var i = 0; i < x.length; i++) {
    if (!identical(x[i], y[i]) && x[i] != y[i]) return false;
  }
  return true;
}

class _Bytes implements Sink<List<int>> {
  final BytesBuilder builder = BytesBuilder(copy: false);
  @override
  void add(List<int> data) => builder.add(data);
  @override
  void close() {}
}

/// The megabytes of a `--<flag>=N` budget, or null for 0: no budget.
int? _megabytes(String arg) {
  final int megabytes = int.parse(arg.substring(arg.indexOf('=') + 1));
  return megabytes > 0 ? megabytes : null;
}

const _moduleBudgetVariable = 'RULES_DART_MODULE_BUDGET_MB';

/// The module budget `RULES_DART_MODULE_BUDGET_MB` sets, for measuring, or
/// null; a `--module-budget-mb` flag overrides it.
int? _moduleBudgetFromEnvironment() {
  final String? text = Platform.environment[_moduleBudgetVariable];
  if (text == null || text.isEmpty) return null;
  return int.tryParse(text) ??
      (throw FormatException(
        'RULES_DART_MODULE_BUDGET_MB is not a number of megabytes: $text',
      ));
}

Future<void> main(List<String> argv) async {
  // Compared with the times of files, never written to an output.
  // ignore: no_wall_clock_in_actions
  final started = DateTime.now();
  int? maxRssMb;
  int? evictOthersAboveMb;
  int? keptRssCapMb;
  int keepModuleMinSources = Compiler.defaultKeepModuleMinSources;
  int keepEditedMinSources = Compiler.defaultKeepEditedMinSources;
  var keepLargeFromFirst = false;
  Duration aloneAfter = ModuleEdits.defaultAloneAfter;
  int? moduleBudgetMb = _moduleBudgetFromEnvironment();
  int moduleKbPerSource = Compiler.defaultModuleKbPerSource;
  int bundleMinKernels = _defaultBundleMinKernels;
  int bundleKernels = _defaultBundleKernels;
  int groupFromBytes = Compiler.defaultGroupFromMb << 20;
  int groupBytes = Compiler.defaultGroupKb << 10;
  int freeOldStateFromBytes = Compiler.defaultFreeOldStateFromMb << 20;
  var persistent = false;
  var depEditSeed = false;
  var verifyDepEdit = false;
  var depEditRule = 'used';
  var depEditClosurePercent = 50;
  final rest = <String>[];
  final args = argv.toList();
  final bool timing = takeWorkerTiming(args);
  for (final String arg in args) {
    if (arg == '--persistent_worker') {
      persistent = true;
    } else if (arg == '--dep-edit-seed') {
      depEditSeed = true;
    } else if (arg == '--verify-dep-edit') {
      verifyDepEdit = true;
    } else if (arg.startsWith('--dep-edit-closure-percent=')) {
      depEditClosurePercent = int.parse(
        arg.substring('--dep-edit-closure-percent='.length),
      );
    } else if (arg.startsWith('--dep-edit-rule=')) {
      depEditRule = arg.substring('--dep-edit-rule='.length);
    } else if (arg.startsWith('--max-rss-mb=')) {
      maxRssMb = _megabytes(arg);
    } else if (arg.startsWith('--evict-others-above-mb=')) {
      // The last one wins: a `--worker_extra_flag` comes after the rules'.
      evictOthersAboveMb = _megabytes(arg);
    } else if (arg.startsWith('--kept-rss-cap-mb=')) {
      keptRssCapMb = int.parse(arg.substring(arg.indexOf('=') + 1));
    } else if (arg.startsWith('--keep-module-min-sources=')) {
      keepModuleMinSources = int.parse(arg.substring(arg.indexOf('=') + 1));
    } else if (arg.startsWith('--keep-edited-min-sources=')) {
      keepEditedMinSources = int.parse(arg.substring(arg.indexOf('=') + 1));
    } else if (arg == '--keep-large-from-first') {
      keepLargeFromFirst = true;
    } else if (arg.startsWith('--alone-after-ms-for-test=')) {
      aloneAfter = Duration(
        milliseconds: int.parse(arg.substring(arg.indexOf('=') + 1)),
      );
    } else if (arg.startsWith('--module-budget-mb=')) {
      moduleBudgetMb = int.parse(arg.substring(arg.indexOf('=') + 1));
    } else if (arg.startsWith('--group-from-mb=')) {
      groupFromBytes =
          (double.parse(arg.substring(arg.indexOf('=') + 1)) * (1 << 20))
              .ceil();
    } else if (arg.startsWith('--free-old-state-from-mb=')) {
      freeOldStateFromBytes =
          (double.parse(arg.substring(arg.indexOf('=') + 1)) * (1 << 20))
              .ceil();
    } else if (arg.startsWith('--group-kb=')) {
      groupBytes = int.parse(arg.substring(arg.indexOf('=') + 1)) << 10;
    } else if (arg.startsWith('--bundle-min-kernels=')) {
      bundleMinKernels = int.parse(arg.substring(arg.indexOf('=') + 1));
      if (bundleMinKernels < 0) {
        throw FormatException(
          '--bundle-min-kernels must be 0 or more '
          '(0 turns bundling off): $arg',
        );
      }
    } else if (arg.startsWith('--bundle-kernels=')) {
      bundleKernels = int.parse(arg.substring(arg.indexOf('=') + 1));
      if (bundleKernels <= 0) {
        throw FormatException(
          '--bundle-kernels must be a positive number of kernels per bundle '
          '(0 turns bundling off with --bundle-min-kernels=0): $arg',
        );
      }
    } else if (arg.startsWith('--module-kb-per-source=')) {
      moduleKbPerSource = int.parse(arg.substring(arg.indexOf('=') + 1));
      if (moduleKbPerSource <= 0) {
        throw FormatException(
          '--module-kb-per-source must be a positive number of kilobytes '
          '(a kept module costs at least that much per source): $arg',
        );
      }
    } else {
      rest.add(arg);
    }
  }
  // The rules give each limit once, and what a build sets comes after it.
  bool setsLower(String flag, int? megabytes) =>
      megabytes != null &&
      megabytes < Compiler.defaultKeptRssCapMb &&
      args.where((arg) => arg.startsWith('$flag=')).length > 1;
  keptRssCapMb ??=
      keepModuleMinSources > 0 ||
          setsLower('--max-rss-mb', maxRssMb) ||
          setsLower('--evict-others-above-mb', evictOthersAboveMb)
      ? 0
      : Compiler.defaultKeptRssCapMb;
  final compiler = Compiler(
    persistent: persistent,
    startFlags: args,
    maxRssMb: maxRssMb,
    evictOthersAboveMb: evictOthersAboveMb,
    keptRssCapMb: keptRssCapMb,
    timing: timing,
    depEditSeed: depEditSeed,
    verifyDepEdit: verifyDepEdit,
    depEditRule: depEditRule,
    depEditClosurePercent: depEditClosurePercent,
    keepModuleMinSources: keepModuleMinSources,
    keepEditedMinSources: keepEditedMinSources,
    keepLargeFromFirst: keepLargeFromFirst,
    aloneAfter: aloneAfter,
    moduleBudgetMb: moduleBudgetMb,
    moduleKbPerSource: moduleKbPerSource,
    bundleMinKernels: bundleMinKernels,
    bundleKernels: bundleKernels,
    groupFromBytes: groupFromBytes,
    groupBytes: groupBytes,
    freeOldStateFromBytes: freeOldStateFromBytes,
  );
  if (persistent) {
    await serveWorker(
      input: stdin,
      output: stdout,
      maxConcurrent: 1,
      onIdle: () {
        compactHeap(report: timing);
      },
      started: started,
      handle: (Uint8List frame, _, DateTime arrival) async {
        final request = WorkerRequest.read(frame);
        final log = StringBuffer();
        try {
          final int code = await compiler.compile(
            request.arguments,
            request.inputs,
            log,
            arrival: arrival,
          );
          return (exitCode: code, output: log.toString());
        } finally {
          // The kernel's shared placeholder nodes keep the last tree they
          // were put in as their parent, so a dropped state's tree stays
          // alive through them until they are reset.
          clearDummyTreeNodesParentPointer();
        }
      },
    );
    await stdout.flush();
    exit(0);
  }
  final log = StringBuffer();
  final int code = await compiler.compile(
    expandParamFiles(rest),
    const {},
    log,
  );
  if (code != 0) stderr.write(log);
  await stderr.flush();
  exit(code);
}

/// A dependency module's `.libraries`: what each source file is, by key,
/// and how many name shards the module wrote.
typedef _Listed = ({Map<String, String> kinds, int shards});

/// What a module used of a dependency module whose library digests are
/// inputs, or are recorded: the key of each library (null when not known),
/// those of them it only exports, and the shard of each name it looks up
/// (null when every shard counts).
typedef _Used = ({Set<String>? keys, Set<String> exported, Set<int>? shards});

/// How a request is compiled: on a state of the module's own when the worker
/// keeps the module ([auto]), or on the state every module of its target and
/// environment shares ([shared]).
enum _Mode { auto, shared }

/// A library module the worker keeps compiled, for its next request.
///
/// A worker compiles every module on the state of its target and
/// environment, which keeps the platform and the dependency outlines it
/// loaded but compiles every source of each request again: a one-line edit
/// recompiles the whole package. A module of at least
/// `--keep-module-min-sources` sources (the default is
/// [Compiler.defaultKeepModuleMinSources]), or of `--keep-edited-min-sources`
/// sources when it arrives alone (unconfirmed until the next request with the
/// same key) or is being edited (see [ModuleEdits]), is compiled on a state of
/// its own instead, and kept after the request: the next request for the module
/// compiles only the sources that changed (by the digests Bazel sends), the
/// libraries that import them, and, for an edit that leaves a library's
/// outline as it was, only that library's bodies. Every other library is the
/// one the last compile made, so the module, outline and digests it writes
/// are byte-identical to a compile from a fresh state.
///
/// The state is kept by [key]: every argument of the request but those that
/// list the module's own sources, the digests of the platform, the package
/// config and each dependency outline, and each dependency's index. When any
/// of those changes, the module starts over from a fresh state; so it does
/// when one of its sources is gone ([continuesWith]), when the previous request
/// failed or threw, and when the front end reused a library whose source changed.
///
/// A module that leaves libraries out compiles twice: all of it, and then
/// without them. The state is that of the second pass, and the next request
/// compiles without them at once. It starts over when one of them may be fit
/// now ([Compiler._leavesOutTheSame]), and when a library that was fit is not.
///
/// A new source is one that changed. No library the state has can depend on a
/// file that was not there, as one that names a missing file is an error or is
/// left out. What else a compile takes from the list of sources (the entry
/// points, the files it may read, the digests and name shards it writes, which
/// dependency may have a source of it) it reads from the request, never from the
/// state.
///
/// The compile that made a library also wrote into it, after its types were
/// inferred, and the next compile takes the library as it then is. This is all
/// that a compile writes there, with why it does not change what the libraries
/// compiled again become. Check it against the front end and the VM's target
/// (`package:vm/modular/target/vm.dart`) of a new SDK version.
///
/// - `--track-widget-creation` gives constructors, factories and widget
///   factories a parameter: hidden ([_ReusedAsWritten]).
/// - It gives a class that is tracked while its superclass is not an interface
///   and a field: such a module is not kept ([_addsCreationLocation]).
/// - Constants are evaluated: they have the same values. A default value is
///   copied, so it is shown as it was written ([_ReusedAsWritten]).
/// - A file lists the constructors its constants called, and a class the
///   members the front end added, in an order that depends on what else is
///   compiled: sorted ([_makeStable]).
/// - Mixins are copied into the classes that apply them: the class is then what
///   it is in a compile from scratch. What `dart:ffi` calls become, the fences
///   of `Finalizable` variables, and the lowering of `late` variables and casts
///   are not to be copied: a mixin's bodies are shown as they were before
///   ([_ReusedAsWritten]).
/// - An external instance member (`@Native`) becomes one with a body that calls
///   a static member added beside it: a module with one in a class that can be
///   mixed in is not kept ([_ReusedAsWritten.hasExternalInMixin]).
/// - The lowering of `for`-`in` loops, collection factories, tear-offs and the
///   numbers of closures: doing it once more changes nothing.
/// - What the target notes of calls is beside the tree: carried over
///   ([_carryMetadata]).
/// - `Endian.host` is set in the platform, by every compile.
/// - Deeply immutable classes are checked, not changed.
///
/// What this list lacks can fail no program that is right: an error counts only
/// when a compile of the whole module reports it too ([Compiler._compileWhole]).
///
/// The worker keeps several modules, beside its shared states, the least
/// recently used going first once their estimated cost passes
/// `--module-budget-mb` (see [ModuleLru]); each is a front-end state of its
/// own, so a request never sees another module's. Both `--evict-others-above-mb`
/// and `--max-rss-mb` drop idle kept modules when over budget; only
/// `--max-rss-mb` drops the module in use when nothing else remains.
class _ModuleState {
  _ModuleState(
    this.key,
    this.state,
    this.uris,
    this.sources,
    this.libraries,
    this.needed,
    this.metadata,
    this.written,
    this.uses,
    this.env, {
    this.stateKey = '',
    this.ownKey = '',
    this.leftOut = const {},
    this.stripped = const {},
    this.seeded = false,
    this.inputs = const {},
  });

  /// The digest of each dependency outline the compile read, by its URI: a
  /// seed looks at the outlines whose digest changed, and no others.
  final Map<Uri, List<int>> inputs;

  /// Whether the state was made from a seed (see [Compiler._seedModule]): the
  /// libraries it holds from kernels are entry points by their library, not
  /// by each source.
  final bool seeded;

  /// What the module's compile depends on but its own sources, and which they
  /// are.
  final String key;

  /// The [Request.stateKey] of the module's compiles.
  final String stateKey;

  /// [key] without the dependency outlines, with the list of sources (see
  /// [_ownKey]).
  final String ownKey;

  /// The URI of each of the module's sources.
  final Set<Uri> uris;

  /// What the module leaves out, which the state has no library of.
  final Map<Uri, _LeftOut> leftOut;

  /// The libraries reduced to their outline (see [Compiler._compileGroups]):
  /// their kernels are in [written] and cannot be written again.
  final Set<Library> stripped;

  final fe.InitializedCompilerState state;

  /// The digest of each input source, by its path with forward slashes.
  final Map<String, String> sources;

  /// The module's libraries the last compile wrote, by identity: a library
  /// the front end reuses is the very node.
  final Set<Library> libraries;

  /// The dependency outlines the module's compiles needed, as the
  /// unused-inputs list counts them.
  final Set<Uri?> needed;

  /// Whether the state can compile the module of the sources [uris], in the
  /// files [digests] names. It can with a source more, which is one that
  /// changed. It cannot with one less: the front end still has the library, and
  /// whoever imports it compiles. Nor, if [seeded], with another list, as its
  /// entry points are the libraries it had.
  bool continuesWith(Set<Uri> uris, Map<String, String> digests) =>
      uris.containsAll(this.uris) &&
      sources.keys.every(digests.containsKey) &&
      (!seeded || uris.length == this.uris.length);

  /// The metadata the last compile wrote its libraries with (see
  /// [_carryMetadata]).
  final Map<String, MetadataRepository<dynamic>> metadata;

  /// What the last compile wrote, which the next writes again where nothing
  /// changed (see [Compiler._write]).
  final _Written? written;

  /// What each library uses of the module's dependencies, as the last
  /// compile found it (see [_LibraryUses]).
  final Map<Library, _LibraryUses> uses;

  /// What the module's compiles read of the environment.
  final EnvReads env;
}

/// Why a module cannot be compiled in groups, or on what its groups left (see
/// [Compiler._compileGroups]).
class _NotInGroups implements Exception {
  const _NotInGroups(this.reason);

  final String reason;
}

/// What one library of a kept module uses of the module's dependencies:
/// what [Compiler._constantClasses] finds in it, and the names it looks up in scope
/// ([lookedUpNames]), once scanned. A library the front end reuses is the
/// very node, with the same sources, so its next compile finds the same.
class _LibraryUses {
  _ConstantClasses? classes;
  bool scanned = false;
  LookedUp? names;

  /// What its conditional imports and exports name, for as long as the front
  /// end reuses the library's node: a changed file gets a new one.
  List<String>? conditionalUris;
}

/// Adds to [component]'s metadata what [previous] holds for the nodes of
/// the [reused] libraries, of the [before] libraries the last compile wrote.
///
/// The front end's result carries the metadata of the libraries it compiled
/// (the VM target's call-site attributes, for one), made as it transformed
/// them; a library it reused is not transformed again, so what the last
/// compile attached to it is copied over, by node. The metadata of a library
/// that was compiled again is the new one, and nothing of a library that is
/// gone stays.
void _carryMetadata(
  Component component,
  Map<String, MetadataRepository<dynamic>> previous,
  Set<Library> before,
  Set<Library> reused,
) {
  final libraryOf = Map<TreeNode, Library?>.identity();
  Library? enclosing(TreeNode node) {
    final path = <TreeNode>[];
    TreeNode? at = node;
    Library? found;
    while (at != null) {
      if (libraryOf.containsKey(at)) {
        found = libraryOf[at];
        break;
      }
      if (at is Library) {
        found = at;
        break;
      }
      path.add(at);
      at = at.parent;
    }
    for (final TreeNode step in path) {
      libraryOf[step] = found;
    }
    return found;
  }

  // Whether [node] belongs to a library of the last compile that this one
  // did not reuse, or to none.
  bool stale(Node node) {
    if (node is! TreeNode || node is Component) return false;
    final Library? library = enclosing(node);
    return library == null ||
        (before.contains(library) && !reused.contains(library));
  }

  for (final MapEntry(key: String tag, value: MetadataRepository<dynamic> old)
      in previous.entries) {
    final MetadataRepository<dynamic> now = component.metadata[tag] ??= old;
    if (identical(now, old)) {
      // The same repository: it holds this compile's metadata too.
      old.mapping.removeWhere((Node node, _) => stale(node));
      continue;
    }
    final Map<Node, dynamic> into = now.mapping;
    for (final MapEntry<Node, dynamic> entry in old.mapping.entries) {
      if (entry.key case final TreeNode node
          when reused.contains(enclosing(node)) && !into.containsKey(node)) {
        into[node] = entry.value;
      }
    }
  }
}

/// [path] with forward slashes, as a key the same on every host.
String _posix(String path) => path.replaceAll(r'\', '/');

/// The arguments that say which the module's sources are, and what is written
/// of each. Each takes a value.
const _sourceListOptions = {
  '--source',
  '--input-source',
  '--own-source-file',
  '--library-digest',
  '--name-shards',
};

/// The key of a kept module (see [_ModuleState.key]).
String _moduleKey(
  Request r,
  Map<Uri, List<int>> inputDigests,
  List<String> indexes,
  List<int> packagesDigest,
) {
  final text = StringBuffer();
  void add(Object value) => text
    ..write(value)
    ..write('\u0000');
  // What a test says of the worker's memory is not an input of the compile.
  for (var i = 0; i < r.arguments.length; i++) {
    if (r.arguments[i] == '--drop-written-for-test') continue;
    if (r.arguments[i] == '--rss-mb-for-test' ||
        _sourceListOptions.contains(r.arguments[i])) {
      i++;
      continue;
    }
    add(_posix(r.arguments[i]));
  }
  add('state');
  add(r.stateKey);
  add('digests');
  final List<Uri> inputs = inputDigests.keys.toList()
    ..sort((a, b) => '$a'.compareTo('$b'));
  for (final Uri input in inputs) {
    add(input);
    add(_hex(inputDigests[input]!));
  }
  add('indexes');
  indexes.forEach(add);
  add('packages');
  add(_hex(packagesDigest));
  return _hex(sha256Of(utf8.encode('$text')));
}

/// The key of a kept module without what its dependencies are: the arguments,
/// the sources and their files, the state key, the platform and the package
/// config. The same [_moduleKey] and this one mean that only the dependency
/// outlines (and the indexes that name them) changed.
String _ownKey(Request r, List<int> platformDigest, List<int> packagesDigest) {
  final text = StringBuffer();
  void add(Object value) => text
    ..write(value)
    ..write('\u0000');
  for (var i = 0; i < r.arguments.length; i++) {
    if (r.arguments[i] == '--drop-written-for-test') continue;
    if (r.arguments[i] == '--rss-mb-for-test') {
      i++;
      continue;
    }
    add(_posix(r.arguments[i]));
  }
  add('sources');
  r.sources.forEach(add);
  add('files');
  r.inputSources.map(_posix).forEach(add);
  add('state');
  add(r.stateKey);
  add('platform');
  add(_hex(platformDigest));
  add('packages');
  add(_hex(packagesDigest));
  return _hex(sha256Of(utf8.encode('$text')));
}

/// What a compile that writes a closed outline (`--write-closure`) knows of
/// its dependency modules: where they are, which module defines each
/// library, and what each names.
class _ClosureRequest {
  _ClosureRequest(this.modules, this.moduleOf, this.refsOf, this.staticDirs);

  final InputModules modules;

  /// The directory of the module that defines each library, by import URI.
  final Map<String, String> moduleOf;

  /// The libraries each module's outline names, or null when it records none.
  final Map<String, Set<String>?> refsOf;

  /// The modules every dependant declares: no outline carries them.
  final Set<String> staticDirs;

  /// The modules this outline carries, once it is written: it holds a copy of
  /// their whole outline, so any change of one is a change of this module.
  Set<String> carried = const {};
}

/// The library of the node [reference] names, or null when it is bound to
/// none.
Library? _libraryOfReference(Reference reference) => switch (reference.node) {
  final Member node => node.enclosingLibrary,
  final Class node => node.enclosingLibrary,
  final Typedef node => node.enclosingLibrary,
  final Extension node => node.enclosingLibrary,
  final ExtensionTypeDeclaration node => node.enclosingLibrary,
  _ => null,
};

/// The import URI of each library of another module that [own] names, in
/// declarations, constants and re-exports (not in imports), or null when a
/// reference is bound to no node. [own] are stripped to their outline.
Set<String>? _namedOutside(List<Library> own) {
  final inside = {for (final Library library in own) library.importUri};
  final named = <Uri>{};
  for (final Library library in own) {
    final visitor = _NamedLibraries();
    try {
      visitor.collect(library);
    } on Object {
      return null;
    }
    for (final Library target in visitor.libraries) {
      named.add(target.importUri);
    }
    // An `export` the outline keeps binds to its target, which a module must
    // carry (see [_withoutImports]).
    for (final LibraryDependency dependency in library.dependencies) {
      if (dependency.isExport) named.add(dependency.targetLibrary.importUri);
    }
    for (final Reference export in library.additionalExports) {
      final Library? target = _libraryOfReference(export);
      if (target == null) return null;
      named.add(target.importUri);
    }
  }
  return {
    for (final Uri uri in named)
      if (!inside.contains(uri) && !uri.isScheme('dart')) '$uri',
  };
}

/// The directories of the modules [own]'s outline reaches: those that define
/// a library it names ([named]) and, transitively, what theirs name; all the
/// request's modules when that is unknown. [own] are stripped to their outline.
List<String> _reachedDirs(
  _ClosureRequest request,
  List<Library> own,
  Set<String>? named,
) {
  final inside = {for (final Library library in own) '${library.importUri}'};
  final List<String> all = [
    for (final String dir in request.modules.dirs)
      if (!request.staticDirs.contains(dir)) dir,
  ];
  return named == null
      ? all
      : reachedModules(
          named: named,
          moduleOf: request.moduleOf,
          refsOf: request.refsOf,
          all: all,
          ignored: (String library) =>
              inside.contains(library) ||
              library.startsWith('dart:') ||
              request.staticDirs.contains(request.moduleOf[library]),
        );
}

/// Writes the modules [own]'s outline reaches below [outline]`/closure`, and
/// returns the index entries that say so (see `module_closure.dart`). [own]
/// [bytes] is the outline written; [named] is [_namedOutside] of the module
/// and [dirs] the modules it reaches (see [_reachedDirs]).
Map<String, Object?> _writeClosure(
  _ClosureRequest request,
  Uint8List? bytes,
  String outline,
  Set<String>? named,
  List<String> dirs,
) {
  final ids = <String>[];
  for (final String dir in dirs) {
    final Map<String, dynamic>? index = readModuleIndex(dir);
    final Object? name = index?['outline'];
    if (index == null || name is! String) continue;
    final Uint8List dill = File('$dir/$name').readAsBytesSync();
    final String id = _hex(sha256Of(dill));
    ids.add(id);
    final target = Directory('$outline/$closureDir/$id')
      ..createSync(recursive: true);
    File('${target.path}/$name').writeAsBytesSync(dill);
    File('${target.path}/index.json').writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert({for (final MapEntry(:String key, :Object? value) in index.entries)
        if (key != 'closure') key: value, 'id': id})}\n',
    );
  }
  ids.sort();
  return {
    if (bytes != null) 'id': _hex(sha256Of(bytes)),
    'refs': ?(named == null ? null : (named.toList()..sort())),
    'closure': ids,
  };
}

/// Drops the imports of [library] that name a library neither in [own] nor
/// in a module of [carried] (the modules the outline carries; [moduleOf] says
/// which defines each library), and returns what puts them back.
///
/// The front end loads a library of a dependency outline only when a library
/// it has loaded reaches it by a dependency; a reference alone loads it after
/// the class hierarchy is built, and its classes have no info ("No class info
/// for ..."). So an import of a library of the module itself, or of a carried
/// module (it binds), stays, and so does every `export`. Any other import
/// goes: no module need carry its target, and the front end binds the target
/// of every import it keeps.
void Function() _withoutImports(
  Library library,
  Set<Library> own,
  Map<String, String> moduleOf,
  Set<String> carried,
) {
  final List<LibraryDependency> dependencies = List.of(library.dependencies);
  library.dependencies.removeWhere(
    (LibraryDependency d) =>
        !d.isExport &&
        !own.contains(d.targetLibrary) &&
        !carried.contains(moduleOf['${d.targetLibrary.importUri}']),
  );
  return () => library.dependencies
    ..clear()
    ..addAll(dependencies);
}

final _emptyFunctionTypeParameters = dummyFunctionNode.typeParameters;
final _emptyPositionalParameters = dummyFunctionNode.positionalParameters;
final _emptyNamedParameters = dummyFunctionNode.namedParameters;

void _initKernelDummies() {
  initKernelDummyTypeParameters();
  if (_emptyFunctionTypeParameters.isNotEmpty ||
      _emptyPositionalParameters.isNotEmpty ||
      _emptyNamedParameters.isNotEmpty) {
    throw StateError('Expected empty kernel dummy parameter lists at startup');
  }
}

/// Clears every mutable reference held by `package:kernel`'s static dummy
/// nodes (`dummies.dart`) so a dropped front-end state cannot stay alive through
/// a shared placeholder across requests or at idle.
void _clearKernelDummies() {
  clearDummyTreeNodesParentPointer();

  if (dummyComponent.root.children.isNotEmpty ||
      dummyComponent.root.referenceOrNull != null) {
    dummyComponent.root.unbindAll();
    for (final CanonicalName child in dummyComponent.root.children.toList()) {
      dummyComponent.root.removeChild(child.name);
    }
  }
  if (dummyComponent.libraries.isNotEmpty) dummyComponent.libraries.clear();
  if (dummyComponent.uriToSource.isNotEmpty) dummyComponent.uriToSource.clear();
  if (dummyComponent.metadata.isNotEmpty) dummyComponent.metadata.clear();
  dummyComponent.problemsAsJson = null;
  if (dummyComponent.mainMethodName != null) {
    dummyComponent.setMainMethodAndMode(null, true);
  }

  _resetNamedDummy(dummyLibrary);
  if (dummyLibrary.annotations.isNotEmpty) dummyLibrary.annotations.clear();
  if (dummyLibrary.dependencies.isNotEmpty) dummyLibrary.dependencies.clear();
  if (dummyLibrary.additionalExports.isNotEmpty) {
    dummyLibrary.additionalExports.clear();
  }
  if (dummyLibrary.parts.isNotEmpty) dummyLibrary.parts.clear();
  if (dummyLibrary.typedefs.isNotEmpty) dummyLibrary.typedefs.clear();
  if (dummyLibrary.classes.isNotEmpty) dummyLibrary.classes.clear();
  if (dummyLibrary.extensions.isNotEmpty) dummyLibrary.extensions.clear();
  if (dummyLibrary.extensionTypeDeclarations.isNotEmpty) {
    dummyLibrary.extensionTypeDeclarations.clear();
  }
  if (dummyLibrary.procedures.isNotEmpty) dummyLibrary.procedures.clear();
  if (dummyLibrary.fields.isNotEmpty) dummyLibrary.fields.clear();
  dummyLibrary.problemsAsJson = null;

  if (!identical(
    dummyLibraryDependency.importedLibraryReference,
    dummyLibrary.reference,
  )) {
    dummyLibraryDependency.importedLibraryReference = dummyLibrary.reference;
  }
  if (dummyLibraryDependency.annotations.isNotEmpty) {
    dummyLibraryDependency.annotations.clear();
  }
  if (dummyLibraryDependency.combinators.isNotEmpty) {
    dummyLibraryDependency.combinators.clear();
  }

  _resetNamedDummy(dummyClass);
  dummyClass.lazyBuilder = null;
  dummyClass.supertype = null;
  dummyClass.mixedInType = null;
  if (dummyClass.implementedTypes.isNotEmpty) {
    dummyClass.implementedTypes.clear();
  }
  resetClassTypeParameters(dummyClass);
  if (dummyClass.annotations.isNotEmpty) {
    dummyClass.annotations = const <Expression>[];
  }
  if (dummyClass.dirty) {
    if (dummyClass.constructors.isNotEmpty) dummyClass.constructors.clear();
    if (dummyClass.procedures.isNotEmpty) dummyClass.procedures.clear();
    if (dummyClass.fields.isNotEmpty) dummyClass.fields.clear();
  }

  _resetNamedDummy(dummyProcedure);
  if (!identical(dummyProcedure.function, dummyFunctionNode)) {
    dummyProcedure.function = dummyFunctionNode;
  }
  dummyProcedure.stubTargetReference = null;
  dummyProcedure.signatureType = null;
  if (dummyProcedure.annotations.isNotEmpty) {
    dummyProcedure.annotations = const <Expression>[];
  }

  _resetNamedDummy(dummyField);
  dummyField.getterReference.canonicalName?.unbind();
  dummyField.setterReference?.canonicalName?.unbind();
  dummyField.initializer = null;
  if (dummyField.annotations.isNotEmpty) {
    dummyField.annotations = const <Expression>[];
  }

  dummyMember.parent = null;
  _resetNamedDummy(dummyMember);
  if (dummyMember.annotations.isNotEmpty) {
    dummyMember.annotations = const <Expression>[];
  }
  final Member member = dummyMember;
  if (member is Field) {
    member.getterReference.canonicalName?.unbind();
    member.setterReference?.canonicalName?.unbind();
    member.initializer = null;
  }
  _resetNamedDummy(dummyConstructor);
  _resetNamedDummy(dummyExtension);
  dummyExtensionTypeDeclaration.parent = null;
  _resetNamedDummy(dummyExtensionTypeDeclaration);
  if (dummyExtensionTypeDeclaration.annotations.isNotEmpty) {
    dummyExtensionTypeDeclaration.annotations = const <Expression>[];
  }
  resetExtensionTypeParameters(dummyExtensionTypeDeclaration);
  _resetNamedDummy(dummyTypedef);

  dummyFunctionNode.lazyBuilder = null;
  dummyFunctionNode.body = null;
  dummyFunctionNode.emittedValueType = null;
  dummyFunctionNode.redirectingFactoryTarget = null;
  resetFunctionNodeScopes(dummyFunctionNode);
  dummyFunctionNode.returnType = const DynamicType();
  if (!identical(
    dummyFunctionNode.typeParameters,
    _emptyFunctionTypeParameters,
  )) {
    dummyFunctionNode.typeParameters = _emptyFunctionTypeParameters;
  }
  if (!identical(
    dummyFunctionNode.positionalParameters,
    _emptyPositionalParameters,
  )) {
    dummyFunctionNode.positionalParameters = _emptyPositionalParameters;
  }
  if (!identical(dummyFunctionNode.namedParameters, _emptyNamedParameters)) {
    dummyFunctionNode.namedParameters = _emptyNamedParameters;
  }

  dummyReference.canonicalName?.unbind();
  dummyReference.node = null;
}

void _resetNamedDummy(NamedNode node) {
  node.reference.canonicalName?.unbind();
  if (!identical(node.reference.node, node)) {
    node.reference.node = node;
  }
}

void _mutateDummyParameterListsForTest(Component component) {
  for (final Library library in component.libraries) {
    for (final Class cls in library.classes) {
      if (cls.typeParameters.isNotEmpty && dummyClass.typeParameters.isEmpty) {
        setDummyClassTypeParametersForTest(
          dummyClass,
          dummyExtensionTypeDeclaration,
          cls,
        );
      }
    }
    for (final Procedure proc in library.procedures) {
      final FunctionNode fn = proc.function;
      if (fn.typeParameters.isNotEmpty &&
          dummyFunctionNode.typeParameters.isEmpty) {
        dummyFunctionNode.typeParameters = fn.typeParameters;
      }
      if (fn.positionalParameters.isNotEmpty &&
          dummyFunctionNode.positionalParameters.isEmpty) {
        dummyFunctionNode.positionalParameters = fn.positionalParameters;
      }
      if (fn.namedParameters.isNotEmpty &&
          dummyFunctionNode.namedParameters.isEmpty) {
        dummyFunctionNode.namedParameters = fn.namedParameters;
      }
    }
    if (dummyClass.typeParameters.isNotEmpty &&
        dummyFunctionNode.typeParameters.isNotEmpty &&
        dummyFunctionNode.positionalParameters.isNotEmpty &&
        dummyFunctionNode.namedParameters.isNotEmpty) {
      return;
    }
  }
}

void _mutateDummiesForTest() {
  dummyStatement.parent = EmptyStatement();
  final lib = Library(
    Uri.parse('package:dummy_test/a.dart'),
    fileUri: dummyUri,
  );
  lib.bindCanonicalNames(dummyComponent.root);
  dummyProcedure.stubTargetReference = Reference()..node = lib;
  dummyClass.supertype = Supertype(
    Class(name: 'S', fileUri: dummyUri),
    dummySupertype.typeArguments,
  );
  dummyExtensionTypeDeclaration.parent = lib;
  dummyMember.parent = lib;
  dummyMember.annotations = <Expression>[NullLiteral()];
  dummyLibraryDependency.annotations.add(NullLiteral());
  dummyReference.node = lib;
}

String? _leakedDummyState() {
  if (dummyTreeNodes.any((TreeNode node) => node.parent != null)) {
    return 'dummyTreeNodes parent';
  }
  if (dummyComponent.root.children.isNotEmpty ||
      dummyComponent.root.referenceOrNull != null ||
      dummyComponent.libraries.isNotEmpty ||
      dummyComponent.uriToSource.isNotEmpty ||
      dummyComponent.metadata.isNotEmpty) {
    return 'dummyComponent';
  }
  if (dummyLibrary.reference.canonicalName != null ||
      dummyLibrary.classes.isNotEmpty ||
      dummyLibrary.procedures.isNotEmpty ||
      dummyLibrary.dependencies.isNotEmpty) {
    return 'dummyLibrary';
  }
  if (!identical(
        dummyLibraryDependency.importedLibraryReference,
        dummyLibrary.reference,
      ) ||
      dummyLibraryDependency.annotations.isNotEmpty ||
      dummyLibraryDependency.combinators.isNotEmpty) {
    return 'dummyLibraryDependency';
  }
  if (dummyClass.reference.canonicalName != null ||
      dummyClass.supertype != null ||
      dummyClass.mixedInType != null ||
      dummyClass.lazyBuilder != null ||
      dummyClass.implementedTypes.isNotEmpty ||
      dummyClass.typeParameters.isNotEmpty) {
    return 'dummyClass';
  }
  if (dummyFunctionNode.typeParameters.isNotEmpty ||
      dummyFunctionNode.positionalParameters.isNotEmpty ||
      dummyFunctionNode.namedParameters.isNotEmpty) {
    return 'dummyFunctionNode';
  }
  if (dummyExtensionTypeDeclaration.parent != null ||
      dummyExtensionTypeDeclaration.reference.canonicalName != null ||
      dummyExtensionTypeDeclaration.typeParameters.isNotEmpty) {
    return 'dummyExtensionTypeDeclaration';
  }
  if (dummyMember.parent != null ||
      dummyMember.reference.canonicalName != null ||
      dummyMember.annotations.isNotEmpty) {
    return 'dummyMember';
  }
  if (dummyProcedure.reference.canonicalName != null ||
      !identical(dummyProcedure.function, dummyFunctionNode) ||
      dummyProcedure.stubTargetReference != null ||
      dummyProcedure.signatureType != null) {
    return 'dummyProcedure';
  }
  if (dummyReference.canonicalName != null || dummyReference.node != null) {
    return 'dummyReference';
  }
  return null;
}
