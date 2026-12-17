import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'harness.dart';

void main() {
  group('envied and .env in persistent worker', () {
    late Workspace workspace;

    setUp(() {
      workspace = Workspace(
        const [],
        targetDeps: ['=envied'],
        inputPackages: const ['ENVIED'],
      );
      workspace.extraPkgArgs.add(
        'envied=${workspace.packageRootOf('ENVIED', 'envied.dart')}=3.0',
      );
      workspace.outputAssets['model'] = ['lib/env.g.dart'];
      workspace.write('model/pubspec.yaml', '''
name: model
environment:
  sdk: ^3.13.0
dependencies:
  envied: ^1.3.10
dev_dependencies:
  envied_generator: ^1.3.11
''');
      workspace.write('model/lib/env.dart', '''
import 'package:envied/envied.dart';

part 'env.g.dart';

@Envied(path: '.env')
abstract class Env {
  @EnviedField(varName: 'TOKEN')
  static const String token = _Env.token;
}
''');
    });

    tearDown(() => workspace.delete());

    test('reads .env and rebuilds when .env is edited in same worker', () async {
      workspace.write('model/.env', 'TOKEN=first_value\n');
      final worker = await workspace.startWorker();
      addTearDown(worker.close);

      final first = await worker.build();
      final freshFirst = workspace.buildWithoutWorker();
      expect(first.exitCode, 0, reason: first.log);
      expect(first.generated, contains("token = 'first_value'"));
      expect(first.generated, freshFirst.generated);

      workspace.write('model/.env', 'TOKEN=second_value\n');
      final second = await worker.build();
      final freshSecond = workspace.buildWithoutWorker();
      expect(second.exitCode, 0, reason: second.log);
      expect(second.generated, contains("token = 'second_value'"));
      expect(second.generated, freshSecond.generated);

      // Removing .env makes it absent on disk again, matching a fresh process.
      workspace.remove('model/.env');
      final third = await worker.build();
      final freshThird = workspace.buildWithoutWorker();
      expect(third.exitCode, 1);
      expect(third.exitCode, freshThird.exitCode);
    });
  });

  group('package on disk staging and worker state', () {
    late Workspace workspace;

    setUp(() {
      workspace = Workspace(
        const ['extra', 'disk_test_builders'],
        targetDeps: ['=extra', '=disk_test_builders'],
        runnerEnv: 'DISK_RUNNER',
        inputPackages: const [],
      );
      workspace.write('disk_test_builders/pubspec.yaml', '''
name: disk_test_builders
environment:
  sdk: ^3.13.0
''');
      workspace.write('disk_test_builders/lib/builders.dart', '');
      workspace.write('extra/pubspec.yaml', '''
name: extra
environment:
  sdk: ^3.13.0
''');
      workspace.write('extra/lib/extra.dart', 'int extraValue() => 1;\n');
      workspace.write('model/pubspec.yaml', '''
name: model
environment:
  sdk: ^3.13.0
dependencies:
  extra: any
dev_dependencies:
  disk_test_builders: any
''');
    });

    tearDown(() => workspace.delete());

    test('sets Directory.current, writes package_config.json, stages bin inputs, hides undeclared files', () async {
      workspace.outputAssets['model'] = ['lib/item.g.dart'];
      workspace
        ..write('model/.env', 'KEY=v1\n')
        ..write('model/lib/item.dart', 'const a = 1;\n')
        ..writeInBin('model/lib/from_rule.txt', 'generated_by_rule\n')
        ..writeUndeclared('model/secret.txt', 'should_not_be_staged\n');

      final worker = await workspace.startWorker();
      addTearDown(worker.close);

      final kept = await worker.build();
      final fresh = workspace.buildWithoutWorker();
      expect(kept.exitCode, 0, reason: kept.log);
      expect(fresh.exitCode, 0, reason: fresh.log);
      expect(kept.generated, contains('loadCwdEndsWith=true'));
      expect(kept.generated, contains('buildCwdSame=true'));
      expect(kept.generated, contains('hasDotEnvAtLoad=true'));
      expect(kept.generated, contains('hasPubspecAtLoad=true'));
      expect(kept.generated, contains('hasFromRuleAtLoad=true'));
      expect(kept.generated, contains('hasSecretAtLoad=false'));
      expect(kept.generated, contains('hasSecretInBuild=false'));
      expect(kept.generated, contains('hasPkgConfigAtLoad=true'));
      expect(kept.generated, contains('rootConfigMatchesCwd=true'));
      expect(
        kept.generated,
        contains(
          'extraConfigPath=${p.normalize('${workspace.root.path}/extra')}',
        ),
      );
      expect(kept.generated, contains('dotEnv=KEY=v1'));
      expect(kept.generated, contains('fromRule=generated_by_rule'));
      expect(kept.generated, fresh.generated);

      // Editing the bin-dir generated input triggers rebuild and updates staged disk copy.
      workspace.writeInBin('model/lib/from_rule.txt', 'generated_v2\n');
      final rebuilt = await worker.build();
      expect(rebuilt.exitCode, 0, reason: rebuilt.log);
      expect(rebuilt.generated, contains('fromRule=generated_v2'));
      expect(rebuilt.generated, workspace.buildWithoutWorker().generated);
    });

    test('mutating builder does not touch read-only source tree and restores cleanly on next request', () async {
      workspace.outputAssets['model'] = ['lib/trigger.g.dart'];
      workspace
        ..write('model/lib/model.json', '{"version":1}\n')
        ..write('model/lib/deletable.txt', 'keep_me\n')
        ..write('model/lib/trigger.dart', 'const t = 1;\n');

      final sourceModel = File('${workspace.root.path}/model/lib/model.json');
      if (!Platform.isWindows) {
        Process.runSync('chmod', ['0444', sourceModel.path]);
        addTearDown(() {
          if (sourceModel.existsSync()) {
            Process.runSync('chmod', ['0644', sourceModel.path]);
          }
        });
      }

      final worker = await workspace.startWorker();
      addTearDown(worker.close);

      final fresh1 = workspace.buildWithoutWorker();
      expect(fresh1.exitCode, 0, reason: fresh1.log);
      expect(fresh1.generated, contains('model={"version":1}'));
      expect(fresh1.generated, contains('deletable=keep_me'));
      expect(fresh1.generated, contains('leftoverBefore=false'));

      final kept1 = await worker.build();
      expect(kept1.exitCode, 0, reason: kept1.log);
      expect(kept1.generated, fresh1.generated);
      expect(sourceModel.readAsStringSync(), '{"version":1}\n');
      expect(
        File('${workspace.root.path}/model/lib/deletable.txt').existsSync(),
        isTrue,
      );

      // Same request twice in one worker matches a fresh process.
      final kept2 = await worker.build();
      expect(kept2.exitCode, 0, reason: kept2.log);
      expect(kept2.generated, fresh1.generated);

      // Next request forces builder re-run; staged disk inputs must be restored
      // and leftover files created on disk by the previous build removed.
      workspace.write('model/lib/trigger.dart', 'const t = 2;\n');
      final fresh3 = workspace.buildWithoutWorker();
      final kept3 = await worker.build();
      expect(kept3.exitCode, 0, reason: kept3.log);
      expect(kept3.generated, contains('model={"version":1}'));
      expect(kept3.generated, contains('deletable=keep_me'));
      expect(kept3.generated, contains('leftoverBefore=false'));
      expect(kept3.generated, contains('trigger=const t = 2;'));
      expect(kept3.generated, fresh3.generated);
      expect(sourceModel.readAsStringSync(), '{"version":1}\n');
    });

    test('drops kept state when a file is added or removed and builder buildExtensions change', () async {
      workspace.outputAssets['model'] = ['lib/alpha.spec.g.dart'];
      workspace.write('model/lib/alpha.spec', 'alpha_1\n');

      final worker = await workspace.startWorker();
      addTearDown(worker.close);

      final first = await worker.build();
      expect(first.exitCode, 0, reason: first.log);
      expect(first.generated, contains('// spec=alpha content=alpha_1'));
      expect(first.generated, workspace.buildWithoutWorker().generated);

      // Add lib/beta.spec (under lib/, so BuildSeries.filterChanges accepts it)
      // and ask for both outputs: dynamic_spec's buildExtensions changes.
      workspace.write('model/lib/beta.spec', 'beta_1\n');
      workspace.outputAssets['model'] = [
        'lib/alpha.spec.g.dart',
        'lib/beta.spec.g.dart',
      ];
      final added = await worker.build();
      final freshAdded = workspace.buildWithoutWorker();
      expect(added.exitCode, 0, reason: added.log);
      expect(added.generated, contains('// spec=beta content=beta_1'));
      expect(added.generated, freshAdded.generated);

      // Remove lib/beta.spec and go back to alpha only.
      workspace.remove('model/lib/beta.spec');
      workspace.outputAssets['model'] = ['lib/alpha.spec.g.dart'];
      final removed = await worker.build();
      expect(removed.exitCode, 0, reason: removed.log);
      expect(removed.generated, workspace.buildWithoutWorker().generated);
    });

    test('own_analysis seeds sdk summary for each package directory', () async {
      final own = Workspace(
        const ['extra', 'disk_test_builders'],
        targetDeps: ['=extra', '=disk_test_builders'],
        runnerEnv: 'DISK_RUNNER_OWN',
        inputPackages: const [],
      );
      addTearDown(own.delete);

      own
        ..write(
          'disk_test_builders/pubspec.yaml',
          'name: disk_test_builders\nenvironment:\n  sdk: ^3.13.0\n',
        )
        ..write('disk_test_builders/lib/builders.dart', '')
        ..write(
          'extra/pubspec.yaml',
          'name: extra\nenvironment:\n  sdk: ^3.13.0\n',
        )
        ..write('extra/lib/extra.dart', 'int e = 1;\n');
      for (final pkg in ['model', 'other']) {
        own.outputAssets[pkg] = ['lib/item.g.dart'];
        own
          ..write('$pkg/pubspec.yaml', '''
name: $pkg
environment:
  sdk: ^3.13.0
dependencies:
  extra: any
dev_dependencies:
  disk_test_builders: any
''')
          ..write('$pkg/.env', 'WHO=$pkg\n')
          ..write('$pkg/lib/item.dart', 'const x = 1;\n');
      }

      final worker = await own.startWorker();
      addTearDown(worker.close);

      final a = await worker.build('model');
      expect(a.exitCode, 0, reason: a.log);
      expect(a.generated, contains('hasSdkSum=true'));
      expect(a.generated, contains('dotEnv=WHO=model'));

      final b = await worker.build('other');
      expect(b.exitCode, 0, reason: b.log);
      expect(b.generated, contains('hasSdkSum=true'));
      expect(b.generated, contains('dotEnv=WHO=other'));

      // Trigger a state drop on 'model' (.env edit) so a fresh target dir is seeded too.
      own.write('model/.env', 'WHO=model_v2\n');
      final a2 = await worker.build('model');
      expect(a2.exitCode, 0, reason: a2.log);
      expect(a2.generated, contains('hasSdkSum=true'));
      expect(a2.generated, contains('dotEnv=WHO=model_v2'));
    });

    test('--emit-sdk-summary without --sdk fails loudly on quiet_vm', () {
      final out = File('${workspace.root.path}/bad.sum');
      final result = Process.runSync(workspace.runnerExecutable, [
        '--emit-sdk-summary',
        out.path,
      ], workingDirectory: workspace.root.path);
      expect(result.exitCode, isNot(0));
      expect('${result.stderr}', contains('lib/core/core.dart'));
      expect(out.existsSync(), isFalse);
    });
  });
}
