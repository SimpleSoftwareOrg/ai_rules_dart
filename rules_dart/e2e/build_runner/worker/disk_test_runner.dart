import 'dart:async';
import 'dart:io';

import 'package:build/build.dart';
// ignore: implementation_imports
import 'package:build_runner/src/build_plan/builder_factories.dart';
import 'package:package_config/package_config.dart';
import 'package:path/path.dart' as p;
import 'package:rules_dart_build_runner/runner.dart';

const _buildYamls = <String, String>{
  'disk_test_builders': '''
builders:
  inspect:
    import: "package:disk_test_builders/builders.dart"
    builder_factories: ["inspectBuilder"]
    build_extensions: {"lib/item.dart": ["lib/item.g.dart"]}
    auto_apply: all_packages
    build_to: source
  mutate:
    import: "package:disk_test_builders/builders.dart"
    builder_factories: ["mutatingBuilder"]
    build_extensions: {"lib/trigger.dart": ["lib/trigger.g.dart"]}
    auto_apply: all_packages
    build_to: source
  dynamic_spec:
    import: "package:disk_test_builders/builders.dart"
    builder_factories: ["dynamicSpecBuilder"]
    build_extensions: {"\$lib\$": [".spec.g.dart"]}
    auto_apply: all_packages
    build_to: source
  planned_b:
    import: "package:disk_test_builders/builders.dart"
    builder_factories: ["plannedBBuilder"]
    build_extensions: {"lib/planned_b.dart": ["lib/planned_b.g.dart"]}
    runs_before: ["disk_test_builders:planned_a"]
    auto_apply: all_packages
    build_to: source
  planned_a:
    import: "package:disk_test_builders/builders.dart"
    builder_factories: ["plannedABuilder"]
    build_extensions: {"lib/planned_a.dart": ["lib/planned_a.g.dart"]}
    auto_apply: all_packages
    build_to: source
  direct_disk:
    import: "package:disk_test_builders/builders.dart"
    builder_factories: ["directDiskBuilder"]
    build_extensions: {"\$package\$": [".direct_unused"]}
    auto_apply: all_packages
    build_to: cache
    applies_builders: ["disk_test_builders:post_gen"]
post_process_builders:
  post_gen:
    import: "package:disk_test_builders/builders.dart"
    builder_factory: "postGenBuilder"
    input_extensions: [".note"]
    build_to: source
''',
};

Future<void> main(List<String> args) => runnerMain(
  args,
  BuilderFactories(
    {
      'disk_test_builders:inspect': [_inspectBuilder],
      'disk_test_builders:mutate': [_mutatingBuilder],
      'disk_test_builders:dynamic_spec': [_dynamicSpecBuilder],
      'disk_test_builders:planned_b': [_plannedBBuilder],
      'disk_test_builders:planned_a': [_plannedABuilder],
      'disk_test_builders:direct_disk': [_directDiskBuilder],
    },
    postProcessBuilderFactories: {
      'disk_test_builders:post_gen': _postGenBuilder,
    },
  ),
  _buildYamls,
);

Builder _inspectBuilder(BuilderOptions options) {
  final loadCwd = Directory.current.path;
  final hasDotEnvAtLoad = File('.env').existsSync();
  final hasPubspecAtLoad = File('pubspec.yaml').existsSync();
  final hasFromRuleAtLoad = File('lib/from_rule.txt').existsSync();
  final hasSecretAtLoad = File('secret.txt').existsSync();
  final hasPkgConfigAtLoad = File(p.join('.dart_tool', 'package_config.json'))
      .existsSync();
  return _InspectBuilder(
    loadCwd: loadCwd,
    hasDotEnvAtLoad: hasDotEnvAtLoad,
    hasPubspecAtLoad: hasPubspecAtLoad,
    hasFromRuleAtLoad: hasFromRuleAtLoad,
    hasSecretAtLoad: hasSecretAtLoad,
    hasPkgConfigAtLoad: hasPkgConfigAtLoad,
  );
}

class _InspectBuilder implements Builder {
  _InspectBuilder({
    required this.loadCwd,
    required this.hasDotEnvAtLoad,
    required this.hasPubspecAtLoad,
    required this.hasFromRuleAtLoad,
    required this.hasSecretAtLoad,
    required this.hasPkgConfigAtLoad,
  });

  final String loadCwd;
  final bool hasDotEnvAtLoad;
  final bool hasPubspecAtLoad;
  final bool hasFromRuleAtLoad;
  final bool hasSecretAtLoad;
  final bool hasPkgConfigAtLoad;

  @override
  Map<String, List<String>> get buildExtensions => const {
    'lib/item.dart': ['lib/item.g.dart'],
  };

  @override
  Future<void> build(BuildStep buildStep) async {
    final buildCwd = Directory.current.path;
    final pkgName = buildStep.inputId.package;
    final pkgConfigFile = File(p.join('.dart_tool', 'package_config.json'));
    final config = await loadPackageConfigUri(
      Uri.file(pkgConfigFile.absolute.path),
    );
    final rootPkg = config[pkgName];
    final extraPkg = config['extra'];
    final dotEnvText = File('.env').existsSync()
        ? File('.env').readAsStringSync().trim()
        : 'MISSING';
    final fromRuleText = File('lib/from_rule.txt').existsSync()
        ? File('lib/from_rule.txt').readAsStringSync().trim()
        : 'MISSING';
    final hasSdkSum = File(p.join('.dart_tool', 'build_resolvers', 'sdk.sum'))
        .existsSync();
    final hasSecretInBuild = File('secret.txt').existsSync();
    final itemSource = await buildStep.readAsString(buildStep.inputId);

    final out =
        '''
// loadCwdEndsWith=${loadCwd.endsWith(p.join('packages', pkgName))}
// buildCwdSame=${buildCwd == loadCwd}
// hasDotEnvAtLoad=$hasDotEnvAtLoad
// hasPubspecAtLoad=$hasPubspecAtLoad
// hasFromRuleAtLoad=$hasFromRuleAtLoad
// hasSecretAtLoad=$hasSecretAtLoad
// hasSecretInBuild=$hasSecretInBuild
// hasPkgConfigAtLoad=$hasPkgConfigAtLoad
// rootConfigMatchesCwd=${rootPkg != null && p.equals(p.fromUri(rootPkg.root), buildCwd)}
// extraConfigPath=${extraPkg == null ? 'null' : p.normalize(p.fromUri(extraPkg.root))}
// hasSdkSum=$hasSdkSum
// dotEnv=$dotEnvText
// fromRule=$fromRuleText
// itemHash=${itemSource.trim().hashCode}
''';
    await buildStep.writeAsString(AssetId(pkgName, 'lib/item.g.dart'), out);
  }
}

Builder _mutatingBuilder(BuilderOptions options) => _MutatingBuilder();

class _MutatingBuilder implements Builder {
  @override
  Map<String, List<String>> get buildExtensions => const {
    'lib/trigger.dart': ['lib/trigger.g.dart'],
  };

  @override
  Future<void> build(BuildStep buildStep) async {
    final modelFile = File('lib/model.json');
    final modelText = modelFile.existsSync()
        ? modelFile.readAsStringSync().trim()
        : 'MISSING';
    final deletableFile = File('lib/deletable.txt');
    final deletableText = deletableFile.existsSync()
        ? deletableFile.readAsStringSync().trim()
        : 'MISSING';
    final leftoverFile = File('lib/leftover.txt');
    final nestedLeftover = File(p.join('extra_dir', 'nested.txt'));
    final leftoverBefore =
        leftoverFile.existsSync() || nestedLeftover.existsSync();
    final triggerText = (await buildStep.readAsString(buildStep.inputId))
        .trim();

    // Mutate staged input, delete another input, and write extra disk files.
    modelFile.writeAsStringSync('{"mutated":true}\n');
    if (deletableFile.existsSync()) deletableFile.deleteSync();
    leftoverFile.writeAsStringSync('leftover\n');
    nestedLeftover
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('nested\n');

    await buildStep.writeAsString(
      AssetId(buildStep.inputId.package, 'lib/trigger.g.dart'),
      '''
// model=$modelText
// deletable=$deletableText
// leftoverBefore=$leftoverBefore
// trigger=$triggerText
''',
    );
  }
}

Builder _dynamicSpecBuilder(BuilderOptions options) {
  final libDir = Directory('lib');
  final specs = <String>[];
  if (libDir.existsSync()) {
    for (final entity in libDir.listSync(followLinks: false)) {
      if (entity is File && entity.path.endsWith('.spec')) {
        final name = p.basenameWithoutExtension(entity.path);
        specs.add('$name.spec.g.dart');
      }
    }
    specs.sort();
  }
  return _DynamicSpecBuilder(specs);
}

class _DynamicSpecBuilder implements Builder {
  _DynamicSpecBuilder(this.outputs);

  final List<String> outputs;

  @override
  Map<String, List<String>> get buildExtensions => {r'$lib$': outputs};

  @override
  Future<void> build(BuildStep buildStep) async {
    final pkg = buildStep.inputId.package;
    for (final outName in outputs) {
      final stem = outName.substring(0, outName.length - '.spec.g.dart'.length);
      final specFile = File(p.join('lib', '$stem.spec'));
      final text = specFile.existsSync()
          ? specFile.readAsStringSync().trim()
          : 'MISSING';
      await buildStep.writeAsString(
        AssetId(pkg, 'lib/$outName'),
        '// spec=$stem content=$text\n',
      );
    }
  }
}

Builder _plannedBBuilder(BuilderOptions options) => _PlannedBBuilder();

class _PlannedBBuilder implements Builder {
  @override
  Map<String, List<String>> get buildExtensions => const {
    'lib/planned_b.dart': ['lib/planned_b.g.dart'],
  };

  @override
  Future<void> build(BuildStep buildStep) async {
    File('.ran_planned_b').writeAsStringSync('yes\n');
    final source = await buildStep.readAsString(buildStep.inputId);
    await buildStep.writeAsString(
      AssetId(buildStep.inputId.package, 'lib/planned_b.g.dart'),
      '// b=${source.trim()}\n',
    );
  }
}

Builder _plannedABuilder(BuilderOptions options) => _PlannedABuilder();

class _PlannedABuilder implements Builder {
  @override
  Map<String, List<String>> get buildExtensions => const {
    'lib/planned_a.dart': ['lib/planned_a.g.dart'],
  };

  @override
  Future<void> build(BuildStep buildStep) async {
    final ranB = File('.ran_planned_b').existsSync();
    final source = await buildStep.readAsString(buildStep.inputId);
    await buildStep.writeAsString(
      AssetId(buildStep.inputId.package, 'lib/planned_a.g.dart'),
      '// ranB=$ranB\n// a=${source.trim()}\n',
    );
  }
}

Builder _directDiskBuilder(BuilderOptions options) => _DirectDiskBuilder();

class _DirectDiskBuilder implements Builder {
  @override
  Map<String, List<String>> get buildExtensions => const {
    r'$package$': ['.direct_unused'],
  };

  @override
  Future<void> build(BuildStep buildStep) async {
    final assetsYaml = File(p.join('lib', 'assets.yaml'));
    if (assetsYaml.existsSync()) {
      final spec = assetsYaml.readAsStringSync().trim();
      final outMain = File(p.join('lib', 'gen', 'assets.gen.dart'));
      outMain.parent.createSync(recursive: true);
      final symlinkPrefix = 'make_symlink=';
      final symlinkLine = spec
          .split('\n')
          .where((l) => l.startsWith(symlinkPrefix))
          .firstOrNull;
      if (symlinkLine != null) {
        final target = symlinkLine.substring(symlinkPrefix.length).trim();
        Link(outMain.path).createSync(target);
      } else {
        outMain.writeAsStringSync(
          '// direct_disk\n// spec=$spec\nconst String directDiskTag = \'direct_disk\';\n',
        );
        if (spec.contains('make_readonly=true')) {
          if (Platform.isWindows) {
            Process.runSync('attrib', ['+R', outMain.path]);
          } else {
            Process.runSync('chmod', ['0444', outMain.path]);
          }
        }
      }
      if (spec.contains('make_readonly_dir=true')) {
        final roDir = Directory(p.join('lib', 'gen', 'ro_dir'))
          ..createSync(recursive: true);
        final roFile = File(p.join(roDir.path, 'sub.gen.dart'))
          ..writeAsStringSync('// readonly_dir_disk\n');
        if (Platform.isWindows) {
          Process.runSync('attrib', ['+R', roFile.path]);
          Process.runSync('attrib', ['+R', roDir.path]);
        } else {
          Process.runSync('chmod', ['0444', roFile.path]);
          Process.runSync('chmod', ['0555', roDir.path]);
        }
      }
      final outNested = File(p.join('lib', 'gen', 'sub', 'nested.gen.dart'));
      outNested.parent.createSync(recursive: true);
      outNested.writeAsStringSync(
        '// nested_disk\n// spec=$spec\nconst String nestedDiskTag = \'nested_disk\';\n',
      );
      if (spec.contains('write_planned_a=true') &&
          !File(p.join('lib', 'planned_a.dart')).existsSync()) {
        File(p.join('lib', 'planned_a.g.dart'))
            .writeAsStringSync('// direct_disk_planned_a\n');
      }
    }
    final extraYaml = File(p.join('lib', 'extra_only.yaml'));
    if (extraYaml.existsSync()) {
      final extraOut = File(p.join('lib', 'gen', 'extra_unlisted.gen.dart'));
      extraOut.parent.createSync(recursive: true);
      extraOut.writeAsStringSync('// extra_unlisted\n');
    }
  }
}

PostProcessBuilder _postGenBuilder(BuilderOptions options) => _PostGenBuilder();

class _PostGenBuilder extends PostProcessBuilder {
  @override
  Iterable<String> get inputExtensions => const ['.note'];

  @override
  Future<void> build(PostProcessBuildStep buildStep) async {
    final text = (await buildStep.readInputAsString()).trim();
    await buildStep.writeAsString(
      buildStep.inputId.changeExtension('.post.txt'),
      '// post=$text\n',
    );
    if (text.contains('DELETE_INPUT')) {
      buildStep.deletePrimaryInput();
    }
    if (text.contains('DISK_SUB')) {
      final out = File(p.join('lib', 'sub', 'post_disk.txt'));
      out.parent.createSync(recursive: true);
      out.writeAsStringSync('// post_disk=$text\n');
    }
  }
}
