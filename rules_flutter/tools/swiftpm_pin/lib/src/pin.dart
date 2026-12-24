/// The pin: SwiftPM evaluates, the pin merges, one file is written.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:swiftpm_pin/src/app.dart';
import 'package:swiftpm_pin/src/check.dart';
import 'package:swiftpm_pin/src/merge.dart';
import 'package:swiftpm_pin/src/overlap.dart';
import 'package:swiftpm_pin/src/swift.dart';
import 'package:swiftpm_pin/src/util.dart';

/// What a pin run did, for its report.
class PinResult {
  /// The model's bytes and the counts of the run.
  PinResult(this.bytes, this.evaluated, this.cached);

  /// The model file's contents.
  final String bytes;

  /// Packages `dump-package` and `describe` ran for.
  final int evaluated;

  /// Packages the cache served.
  final int cached;
}

/// One pin of an app.
class Pin {
  /// A pin of [app] with [swift], caching in [cacheDir].
  Pin({
    required this.app,
    required this.swift,
    required this.cacheDir,
    required this.curl,
    required this.jobs,
    required this.hostInputs,
    required this.hostEnv,
    required this.log,
    this.extraProducts = const {},
    this.appleModelPath,
  });

  /// The app.
  final App app;

  /// The toolchain.
  final Swift swift;

  /// The cache: evaluated packages (by manifest and revision), archive digests and SwiftPM's scratch.
  final String cacheDir;

  /// The download program.
  final String curl;

  /// How many packages are evaluated at once.
  final int jobs;

  /// `host_inputs` files, as `<root>:<path>`.
  final List<String> hostInputs;

  /// The environment variable names the pin records as host inputs.
  final List<String> hostEnv;

  /// Extra products to resolve: from packages a plugin brings in, or from packages of the app's own
  /// Xcode project (its `Package.resolved`).
  final Map<String, List<String>> extraProducts;

  /// Where progress goes.
  final void Function(String) log;

  /// Adjacent `apple_model.json`, if present, for hybrid overlap detection.
  final String? appleModelPath;

  /// A digest of the declared host inputs, sorted: file hashes, variable names and values.
  Future<String> _hostKey() async {
    final parts = <String>[];
    for (final String entry in hostInputs.toSet().toList()..sort()) {
      final String? hash = fileSha(
        app.hostFile(entry, app.platformPlugins()),
      );
      parts.add('file:$entry=${hash ?? 'missing'}');
    }
    for (final String name in hostEnv.toSet().toList()..sort()) {
      final String? value = swift.environment[name];
      parts.add(
        'env:$name=${value == null ? 'unset' : sha256.convert(utf8.encode(value))}',
      );
    }
    return sha256.convert(utf8.encode(parts.join('\n'))).toString();
  }

  /// A package that depends on [plugins] (Flutter's generated package, when the app has one) and on
  /// [packages], the app's own of its `Package.resolved`. Returns its directory.
  ///
  /// The packages Xcode resolves for the app's own project are in no manifest SwiftPM can read, so
  /// this one stands for the project; the versions are those `Package.resolved` has.
  String _appPackage(
    String? plugins,
    Map<String, Map<String, Object?>> packages,
  ) {
    String literal(Object? value) =>
        jsonEncode('$value').replaceAll(r'$', r'\$');
    final dependencies = <String>[
      if (plugins != null) '.package(path: ${literal(plugins)})',
      for (final Map<String, Object?> pin in packages.values)
        if (pin['version'] == null)
          '.package(url: ${literal(pin['url'])}, revision: ${literal(pin['revision'])})'
        else
          '.package(url: ${literal(pin['url'])}, exact: ${literal(pin['version'])})',
    ];
    final dir = Directory(p.join(cacheDir, 'app_packages'))
      ..createSync(recursive: true);
    File(p.join(dir.path, 'Package.swift')).writeAsStringSync(
      '// swift-tools-version: 5.9\n'
      'import PackageDescription\n\n'
      'let package = Package(\n'
      '    name: "AppPackages",\n'
      '    dependencies: [\n'
      '${dependencies.map((d) => '        $d,\n').join()}'
      '    ]\n'
      ')\n',
    );
    return dir.path;
  }

  /// Pins and returns the model; writes nothing but the cache.
  Future<PinResult> run() async {
    final Map<String, List<String>> extra = normalizeExtraProducts(
      extraProducts,
    );
    // With SwiftPM off Flutter takes every plugin from CocoaPods, and only the app's own packages
    // are left for this model.
    final bool pluginsArePods =
        extra.isNotEmpty && app.swiftPackageManagerOff();
    final Map<String, String> pluginDirs = app.platformPlugins();
    final plugins = <String, String>{
      if (!pluginsArePods)
        for (final MapEntry<String, String> e in pluginDirs.entries)
          if (App.packageDirOf(e.value, e.key, platform: app.platform)
              case final String dir)
            e.key: dir,
    };
    if (plugins.isEmpty && extra.isEmpty) {
      if (app.platform == 'macos') {
        throw PinException(
          'no plugin of ${app.pluginsFile} has a Package.swift for macOS; there is nothing to pin',
        );
      }
      throw PinException(
        'no plugin of ${app.pluginsFile} has a Package.swift for iOS; there is nothing to pin '
        '(its plugins are pods: `bazel run //:apple_pin`)',
      );
    }
    final List<String> skipped = [
      for (final String name in pluginDirs.keys)
        if (!plugins.containsKey(name)) name,
    ]..sort();
    if (pluginsArePods) {
      log(
        'pubspec.yaml turns Swift Package Manager off: every plugin is a pod, and only the packages '
        'of `extra_products` are pinned',
      );
    } else if (skipped.isNotEmpty) {
      if (app.platform == 'macos') {
        log(
          'skipped macOS plugins without Package.swift: ${skipped.join(', ')}.',
        );
      } else {
        log(
          'skipped iOS plugins without Package.swift (CocoaPods-only): '
          '${skipped.join(', ')}. If they have pod dependencies, pin them with '
          'apple_model.pin(swiftpm_model = ...) and `bazel run //:apple_pin`',
        );
      }
    }
    final String generated = app.generatedPackage;
    if (plugins.isNotEmpty &&
        !File(p.join(generated, 'Package.swift')).existsSync()) {
      throw PinException(
        '$generated/Package.swift does not exist. Flutter writes it for the plugins that have a '
        'Package.swift: enable Swift Package Manager (`flutter config --enable-swift-package-manager`) '
        'and run `flutter pub get`',
      );
    }
    final String? resolvedHash = fileSha(app.resolved);
    if (resolvedHash == null && app.resolvedOverride != null) {
      throw PinException('${app.resolved} does not exist (--resolved)');
    }
    final String toolVersion = await swift.version();
    // Declared host inputs can change what a manifest evaluates to, so they are part of every
    // evaluation key: the digest of each file and each variable's name and value. A value is
    // hashed, never written anywhere.
    final String hostKey = await _hostKey();
    final evalDir = Directory(p.join(cacheDir, 'eval'))
      ..createSync(recursive: true);
    final String scratch = p.join(cacheDir, 'scratch');
    Directory(scratch).createSync(recursive: true);

    final Map<String, Map<String, Object?>> pins = resolvedHash == null
        ? const {}
        : _readResolved(app.resolved);

    /// The remote packages of the root package in [root], resolved with the app's Package.resolved
    /// when there is one.
    Future<Map<String, Map<String, Object?>>> resolve(String root) async {
      final String rootResolved = p.join(root, 'Package.resolved');
      if (resolvedHash != null) {
        if (fileSha(rootResolved) != resolvedHash) {
          File(app.resolved).copySync(rootResolved);
        }
      } else if (File(rootResolved).existsSync()) {
        File(rootResolved).deleteSync();
      }
      await swift.package(root, scratch, ['resolve']);
      final Object? tree = jsonDecode(
        await swift.package(root, scratch, [
          'show-dependencies',
          '--format',
          'json',
        ]),
      );
      final result = <String, Map<String, Object?>>{};
      _flatten(tree! as Map<String, Object?>, scratch, result, isRoot: true);
      return result;
    }

    var remote = <String, Map<String, Object?>>{};
    if (plugins.isNotEmpty) {
      log('resolving the packages of the plugins (swift package resolve)');
      remote = await resolve(generated);
    }
    final appPackages = <String, Map<String, Object?>>{
      for (final String id in extra.keys.map((id) => id.toLowerCase()))
        if (!remote.containsKey(id)) id: ?pins[id],
    };
    if (appPackages.isNotEmpty) {
      log(
        "resolving the app's own packages ${appPackages.keys.join(', ')} (swift package resolve)",
      );
      remote = await resolve(
        _appPackage(plugins.isEmpty ? null : generated, appPackages),
      );
    }
    if (remote.isNotEmpty && resolvedHash == null) {
      throw PinException(
        '${app.resolved} does not exist. Xcode writes it when it resolves the packages; open the '
        "app's workspace once, or run `xcodebuild -resolvePackageDependencies`, and commit it",
      );
    }

    var evaluatedCount = 0;
    var cachedCount = 0;
    final results = <String, Evaluated>{};
    final stopwatch = Stopwatch()..start();
    Future<void> eval(String identity, Map<String, Object?> node) async {
      final Map<String, Object?>? pinned = pins[identity];
      if (pinned == null) {
        throw PinException(
          'package $identity is in the dependency graph and not in ${p.relative(app.resolved, from: app.dir)}; '
          'resolve in Xcode again and commit Package.resolved',
        );
      }
      final url = '${pinned['url']}';
      if (url.startsWith('/') || url.startsWith('file:')) {
        throw PinException(
          'package $identity is pinned from the local location $url; the model records the URL '
          'Bazel fetches an archive from, and a local repository has none. Use a remote package',
        );
      }
      final dir = '${node['path']}';
      final revision = '${pinned['revision']}';
      final List<String> traits = [
        for (final Object? t in node['traits'] as List? ?? const [])
          if (t != 'default') '$t',
      ]..sort();
      final String manifests = [
        for (final String name in manifestFilesIn(dir))
          '$name=${fileSha(p.join(dir, name))}',
      ].join(',');
      final key = sha256
          .convert(
            utf8.encode(
              'v3|$toolVersion|$identity|$url|$revision|${traits.join(',')}|$manifests|$hostKey',
            ),
          )
          .toString();
      final cache = File(p.join(evalDir.path, '$key.json'));
      Map<String, Object?> record;
      if (cache.existsSync()) {
        record = jsonDecode(cache.readAsStringSync()) as Map<String, Object?>;
        cachedCount++;
      } else {
        final String own = p.join(scratch, 'packages', '$identity-$revision');
        Directory(own).createSync(recursive: true);
        final dump = jsonDecode(
          await swift.package(dir, own, ['dump-package']),
        ) as Map<String, Object?>;
        final describe = jsonDecode(
          await swift.package(dir, own, ['describe', '--type', 'json']),
        ) as Map<String, Object?>;
        final archive =
            '${url.endsWith('.git') ? url.substring(0, url.length - 4) : url}/archive/$revision.tar.gz';
        record = packageRecord(dump: dump, describe: describe, packageDir: dir);
        record['manifest'] = _chosenManifest(
          dir,
          '${describe['tools_version']}',
        );
        record['archive'] = archive;
        record['archive_sha256'] = await archiveSha256(
          curl,
          swift.environment,
          archive,
        );
        cache.writeAsStringSync(jsonEncode(record));
        evaluatedCount++;
      }
      results[identity] = Evaluated(
        identity: identity,
        url: '${pinned['url']}',
        version: '${node['version']}' == 'unspecified'
            ? '${pinned['version'] ?? ''}'
            : '${node['version']}',
        revision: revision,
        archive: '${record['archive']}',
        archiveSha256: '${record['archive_sha256']}',
        traits: traits,
        manifest: record['manifest'] as String?,
        record: record,
      );
    }

    await _pool(
      remote.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
      jobs,
      (e) => eval(e.key, e.value),
    );

    // The plugins: dump-package of the manifest, cached by its bytes.
    final wanted = <String, List<({String package, String product})>>{};
    final pluginPackageNames = <String>{};
    final ownPackages = <String, Map<String, Object?>>{};
    final manifests = <String, Object?>{};
    final roots = <String, Object?>{};
    final choices = <String, Object?>{
      for (final Evaluated e in results.values)
        if (e.manifest != null) e.identity: e.manifest,
    };
    // Each plugin's manifest is evaluated in the pool, as the packages are; the model is filled in
    // the plugins' order below, so the order the evaluations end in does not reach it.
    final List<String> pluginNames = plugins.keys.toList()..sort();
    final evaluated =
        <String, ({Map<String, Object?> dump, Map<String, Object?>? own})>{};
    Future<void> evalPlugin(String name) async {
      final String dir = plugins[name]!;
      final List<String> files = manifestFilesIn(dir);
      final key = sha256
          .convert(
            utf8.encode(
              'plugin|v4|$toolVersion|$name|${files.map((f) => '$f=${fileSha(p.join(dir, f))}').join(',')}|$hostKey',
            ),
          )
          .toString();
      final cache = File(p.join(evalDir.path, '$key.json'));
      Map<String, Object?> dump;
      Map<String, Object?>? own;
      if (cache.existsSync()) {
        final cached =
            jsonDecode(cache.readAsStringSync()) as Map<String, Object?>;
        dump = cached['dump']! as Map<String, Object?>;
        own = cached['own'] as Map<String, Object?>?;
        cachedCount++;
      } else {
        final String scratchDir = p.join(scratch, 'plugins', name);
        dump = jsonDecode(
          await swift.package(dir, scratchDir, ['dump-package']),
        ) as Map<String, Object?>;
        final describe = jsonDecode(
          await swift.package(dir, scratchDir, ['describe', '--type', 'json']),
        ) as Map<String, Object?>;
        final String manifestFile =
            _chosenManifest(dir, '${describe['tools_version']}') ??
            'Package.swift';
        final manifest = File(p.join(dir, manifestFile));
        final String manifestText = manifest.existsSync()
            ? manifest.readAsStringSync()
            : '';
        own = ownPackage(
          dump: dump,
          describe: describe,
          packageDir: dir,
          manifestText: manifestText,
        );
        cache.writeAsStringSync(jsonEncode({'dump': dump, 'own': own}));
        evaluatedCount++;
      }
      evaluated[name] = (dump: dump, own: own);
    }

    await _pool(pluginNames, jobs, evalPlugin);
    for (final name in pluginNames) {
      final String dir = plugins[name]!;
      final root = '$pubRootPrefix$name';
      roots[root] = p.relative(dir, from: pluginDirs[name]);
      for (final String file in manifestFilesIn(dir)) {
        manifests['$root/${p.join(roots[root]! as String, file)}'] = fileSha(
          p.join(dir, file),
        );
      }
      final ({Map<String, Object?> dump, Map<String, Object?>? own}) plugin =
          evaluated[name]!;
      wanted[name] = _pluginProducts(plugin.dump);
      pluginPackageNames.add('${plugin.dump['name']}'.toLowerCase());
      if (plugin.own case final Map<String, Object?> own) {
        ownPackages[name] = own;
      }
    }
    // A plugin may depend on another plugin's package by path (`firebase_messaging` on
    // `firebase_core`). That plugin is an app dependency of its own and its sources are built by its
    // own target, so its package is not one of the model's packages.
    for (final String name in wanted.keys.toList()) {
      wanted[name] = [
        for (final r in wanted[name]!)
          if (!pluginPackageNames.contains(r.package.toLowerCase())) r,
      ];
    }

    final Assembled assembled = assemble(
      results.values.toList(),
      wanted,
      ownPackages,
      {
        for (final MapEntry<String, String> e in app.lockedVersions().entries)
          if (plugins.containsKey(e.key)) e.key: e.value,
      },
      extra,
    );
    final hostFiles = <String, Object?>{};
    for (final String entry in hostInputs.toSet().toList()..sort()) {
      final String file = app.hostFile(entry, pluginDirs);
      final String? hash = fileSha(file);
      if (hash == null) {
        throw PinException('host input `$entry` ($file) does not exist');
      }
      hostFiles[entry] = hash;
    }
    final Map<String, List<String>> sdkAliases = sdkAliasesFor(
      assembled.packages.keys,
    );
    var overlapUnchecked = <String>[];
    if (appleModelPath != null && File(appleModelPath!).existsSync()) {
      final Object? decoded;
      try {
        decoded = jsonDecode(File(appleModelPath!).readAsStringSync());
      } on FormatException catch (e) {
        throw PinException('$appleModelPath is not JSON (${e.message})');
      }
      if (decoded is! Map<String, Object?>) {
        throw PinException('$appleModelPath is not a JSON object');
      }
      // A plugin that has a `Package.swift` now and a pod in the model of before: the pods are pinned
      // again after this pin, so its pods are no overlap.
      final Object? pods = decoded['pods'];
      final List<String> moved = [
        for (final name in pluginNames)
          if (pods is Map && pods.containsKey(name)) name,
      ];
      if (moved.isNotEmpty) {
        log(
          '${p.basename(appleModelPath!)} still has pods of ${moved.join(', ')}, which SwiftPM '
          'builds now. Pin the pods again next: `bazel run //:apple_pin`',
        );
      }
      final ({List<String> errors, List<String> unchecked}) overlaps =
          findOverlaps(
            packages: assembled.packages,
            sdkAliases: sdkAliases,
            appleModel: withoutPluginPods(decoded, moved),
            appleFile: p.basename(appleModelPath!),
          );
      if (overlaps.errors.isNotEmpty) {
        throw PinException(overlaps.errors.join('\n'));
      }
      overlapUnchecked = overlaps.unchecked;
      if (uncheckedOverlapWarning(
            overlapUnchecked,
            appleFile: p.basename(appleModelPath!),
          )
          case final String warning) {
        log(warning);
      }
    }

    final model = <String, Object?>{
      'schema': modelSchema,
      'toolchain': {'swift': toolVersion, 'manifest_choice': choices},
      'inputs': {
        'Package.resolved': resolvedHash ?? '',
        'manifests': manifests,
        'host_inputs': {
          'env': hostEnv.toSet().toList()..sort(),
          'files': hostFiles,
        },
      },
      'roots': roots,
      'packages': assembled.packages,
      'plugins': assembled.plugins,
      if (extra.isNotEmpty) 'extra_products': extra,
      'sdk_aliases': sdkAliases,
      'overlap_unchecked': overlapUnchecked,
    };
    final String text = canonicalJson(model);
    _requireNoHostPaths(text, [
      app.dir,
      cacheDir,
      ...pluginDirs.values,
    ]);
    log(
      'evaluated $evaluatedCount, from cache $cachedCount (${(stopwatch.elapsedMilliseconds / 1000).toStringAsFixed(1)}s)',
    );
    return PinResult(text, evaluatedCount, cachedCount);
  }
}

/// Fails when [text] holds a path of this machine: the model is built from named roots.
void _requireNoHostPaths(String text, List<String?> paths) {
  final Object? decoded = jsonDecode(text);
  final stack = <Object?>[decoded];
  while (stack.isNotEmpty) {
    final Object? node = stack.removeLast();
    if (node is String) {
      if (node.startsWith('/')) {
        throw PinException(
          'the model would hold the absolute path `$node`; this is a bug of the pin',
        );
      }
      for (final path in paths) {
        if (path != null && path.length > 1 && node.contains(path)) {
          throw PinException(
            'the model would hold the path `$path` of this machine in `$node`; this is a bug of the pin',
          );
        }
      }
    } else if (node is Map) {
      for (final MapEntry<Object?, Object?> e in node.entries) {
        stack.add(e.key);
        stack.add(e.value);
      }
    } else if (node is List) {
      stack.addAll(node);
    }
  }
}

Future<void> _pool<T>(
  List<T> items,
  int jobs,
  Future<void> Function(T) work,
) async {
  var next = 0;
  Object? failure;
  StackTrace? trace;
  Future<void> worker() async {
    while (failure == null && next < items.length) {
      final T item = items[next++];
      try {
        await work(item);
      } on Object catch (e, s) {
        failure ??= e;
        trace ??= s;
      }
    }
  }

  await Future.wait([
    for (var i = 0; i < jobs && i < items.length; i++) worker(),
  ]);
  if (failure != null) Error.throwWithStackTrace(failure!, trace!);
}

/// The remote packages of a `show-dependencies --format json` tree, by identity.
void _flatten(
  Map<String, Object?> node,
  String scratch,
  Map<String, Map<String, Object?>> into, {
  bool isRoot = false,
}) {
  final path = '${node['path']}';
  if (!isRoot && p.isWithin(p.join(scratch, 'checkouts'), path)) {
    into.putIfAbsent('${node['identity']}'.toLowerCase(), () => node);
  }
  for (final Object? child in node['dependencies'] as List? ?? const []) {
    if (child is Map<String, Object?>) _flatten(child, scratch, into);
  }
}

/// The pins of a `Package.resolved` (versions 2 and 3, and 1) by identity.
Map<String, Map<String, Object?>> _readResolved(String file) {
  final Object? decoded = jsonDecode(File(file).readAsStringSync());
  final result = <String, Map<String, Object?>>{};
  if (decoded is! Map) throw PinException('$file is not a JSON object');
  final Object? list =
      decoded['pins'] ??
      (decoded['object'] is Map ? (decoded['object'] as Map)['pins'] : null);
  if (list is! List) throw PinException('$file has no `pins`');
  for (final Object? pin in list) {
    if (pin is! Map) continue;
    final Object? state = pin['state'];
    final url = '${pin['location'] ?? pin['repositoryURL']}';
    final String identity = '${pin['identity'] ?? pin['package']}'
        .toLowerCase();
    result[identity] = {
      'url': url,
      'revision': state is Map ? state['revision'] : null,
      'version': state is Map ? state['version'] : null,
    };
  }
  return result;
}

/// The `Package@swift-X.swift` whose X is [toolsVersion] (`describe`'s `tools_version`), else `null`.
String? _chosenManifest(String dir, String toolsVersion) {
  String norm(String v) => v.endsWith('.0') ? v.substring(0, v.length - 2) : v;
  for (final String name in manifestFilesIn(dir)) {
    if (name == 'Package.swift') continue;
    final String v = name.substring(
      'Package@swift-'.length,
      name.length - '.swift'.length,
    );
    if (norm(v) == norm(toolsVersion)) return name;
  }
  return null;
}

/// The products a plugin's `dump-package` asks of other packages: `(package display name, product)`;
/// the package is empty for a `byName` dependency that is not one of the plugin's own targets.
List<({String package, String product})> _pluginProducts(
  Map<String, Object?> dump,
) {
  final own = <String>{
    for (final Object? t in dump['targets'] as List? ?? const [])
      if (t is Map) '${t['name']}',
  };
  final seen = <String>{};
  final result = <({String package, String product})>[];
  for (final Object? t in dump['targets'] as List? ?? const []) {
    if (t is! Map || t['type'] != 'regular') continue;
    for (final Object? dep in t['dependencies'] as List? ?? const []) {
      if (dep is! Map || dep.length != 1) continue;
      final body = dep.values.single as List<Object?>;
      (String, String)? ref;
      if (dep.keys.single == 'product') {
        // `FlutterFramework` is the local package Flutter generates for the engine; the rules supply
        // the engine themselves, so it is not a package of the model.
        if ('${body[1]}'.toLowerCase() == 'flutterframework') continue;
        ref = ('${body[1]}', '${body[0]}');
      } else if (dep.keys.single == 'byName' && !own.contains('${body[0]}')) {
        ref = ('', '${body[0]}');
      }
      if (ref != null && seen.add('${ref.$1}/${ref.$2}')) {
        result.add((package: ref.$1, product: ref.$2));
      }
    }
  }
  return result;
}
