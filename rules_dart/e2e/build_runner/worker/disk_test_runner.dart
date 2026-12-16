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
''',
};

Future<void> main(List<String> args) => runnerMain(
  args,
  BuilderFactories({
    'disk_test_builders:inspect': [_inspectBuilder],
    'disk_test_builders:mutate': [_mutatingBuilder],
    'disk_test_builders:dynamic_spec': [_dynamicSpecBuilder],
  }),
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
