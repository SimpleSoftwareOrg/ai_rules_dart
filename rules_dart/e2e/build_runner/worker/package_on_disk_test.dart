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

    test('reads .env again after it was saved while a build runs', () async {
      workspace.write('model/.env', 'TOKEN=first_value\n');
      final worker = await workspace.startWorker();
      addTearDown(worker.close);
      expect((await worker.build()).log, contains('state kept'));

      // Bazel looks at the file, it is saved, the worker reads it, and it is
      // put back.
      workspace.write('model/.env', 'TOKEN=second_value\n');
      final sent = worker.digests();
      workspace.write('model/.env', 'TOKEN=late_value\n');
      final during = await worker.build('model', sent);
      expect(during.generated, contains("token = 'late_value'"));
      expect(during.log, isNot(contains('state kept')));
      workspace.write('model/.env', 'TOKEN=second_value\n');

      final File source = File('${workspace.root.path}/model/lib/env.dart');
      source.writeAsStringSync('// Edited.\n', mode: FileMode.append);
      final after = await worker.build();
      final fresh = workspace.buildWithoutWorker();
      expect(after.exitCode, 0, reason: after.log);
      expect(after.generated, contains("token = 'second_value'"));
      expect(after.generated, fresh.generated);
      expect(after.log, contains('state kept'));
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

    test('mutating or deleting declared input on disk fails action naming modified files without touching read-only source tree', () async {
      workspace.outputAssets['model'] = ['lib/trigger.g.dart'];
      workspace
        ..write('model/lib/model.json', '{"version":1}\n')
        ..write('model/lib/deletable.txt', 'keep_me\n')
        ..write('model/lib/trigger.dart', 'const t = 1;\n');

      final sourceModel = File('${workspace.root.path}/model/lib/model.json');
      if (Platform.isWindows) {
        Process.runSync('attrib', ['+R', sourceModel.path]);
        addTearDown(() {
          if (sourceModel.existsSync()) {
            Process.runSync('attrib', ['-R', sourceModel.path]);
          }
        });
      } else {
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
      expect(fresh1.exitCode, 1);
      expect(fresh1.log, contains('modified declared input(s)'));
      expect(fresh1.log, contains('`lib/model.json`'));
      expect(fresh1.log, contains('`lib/deletable.txt`'));
      expect(sourceModel.readAsStringSync(), '{"version":1}\n');
      expect(
        File('${workspace.root.path}/model/lib/deletable.txt').existsSync(),
        isTrue,
      );

      final kept1 = await worker.build();
      expect(kept1.exitCode, 1);
      expect(kept1.log, contains('modified declared input(s)'));
      expect(kept1.log, contains('`lib/model.json`'));
      expect(kept1.log, contains('`lib/deletable.txt`'));
      expect(sourceModel.readAsStringSync(), '{"version":1}\n');
      expect(
        File('${workspace.root.path}/model/lib/deletable.txt').existsSync(),
        isTrue,
      );

      // A subsequent clean request in the same worker succeeds from a clean
      // staged directory.
      workspace.remove('model/lib/trigger.dart');
      workspace.write('model/lib/item.dart', 'const ok = 1;\n');
      workspace.outputAssets['model'] = ['lib/item.g.dart'];
      final clean = await worker.build();
      expect(clean.exitCode, 0, reason: clean.log);
      expect(clean.generated, workspace.buildWithoutWorker().generated);
    });

    test('normal outs keep using BuildFilters while direct disk outs run unfiltered', () async {
      workspace.outputAssets['model'] = ['lib/planned_a.g.dart'];
      workspace
        ..write('model/lib/planned_a.dart', 'const a = 1;\n')
        ..write('model/lib/planned_b.dart', 'const b = 1;\n')
        ..write('model/lib/assets.yaml', 'icon=app.png\n');

      final worker = await workspace.startWorker();
      addTearDown(worker.close);

      final filtered1 = await worker.build();
      expect(filtered1.exitCode, 0, reason: filtered1.log);
      expect(filtered1.generated, contains('// ranB=false'));
      expect(filtered1.generated, contains('// a=const a = 1;'));
      expect(filtered1.generated, workspace.buildWithoutWorker().generated);

      // Kept worker incremental rebuild still uses BuildFilters.
      workspace.write('model/lib/planned_a.dart', 'const a = 2;\n');
      final filtered2 = await worker.build();
      expect(filtered2.exitCode, 0, reason: filtered2.log);
      expect(filtered2.generated, contains('// ranB=false'));
      expect(filtered2.generated, contains('// a=const a = 2;'));
      expect(filtered2.generated, workspace.buildWithoutWorker().generated);

      // Adding a direct-disk output disables BuildFilters so all phases run.
      workspace.outputAssets['model'] = [
        'lib/planned_a.g.dart',
        'lib/gen/assets.gen.dart',
      ];
      final unfiltered = await worker.build();
      expect(unfiltered.exitCode, 0, reason: unfiltered.log);
      expect(unfiltered.generated, contains('// ranB=true'));
      expect(unfiltered.generated, contains('// spec=icon=app.png'));
      expect(unfiltered.generated, workspace.buildWithoutWorker().generated);
    });

    test('removing planned input switches output from planned to unfiltered disk output in kept worker', () async {
      workspace.outputAssets['model'] = ['lib/planned_a.g.dart'];
      workspace
        ..write('model/lib/planned_a.dart', 'const a = 1;\n')
        ..write('model/lib/assets.yaml', 'write_planned_a=true\n');

      final worker = await workspace.startWorker();
      addTearDown(worker.close);

      final planned = await worker.build();
      expect(planned.exitCode, 0, reason: planned.log);
      expect(planned.generated, contains('// ranB=false'));

      // Remove planned_a.dart: lib/planned_a.g.dart is no longer a planned
      // output of planned_a, so direct_disk must run unfiltered to write it.
      workspace.remove('model/lib/planned_a.dart');
      final disk = await worker.build();
      expect(disk.exitCode, 0, reason: disk.log);
      expect(disk.generated, contains('// direct_disk_planned_a'));
      expect(disk.generated, workspace.buildWithoutWorker().generated);
    });

    test('collects direct disk outputs including subdirs and read-only files without leaking worker state', () async {
      workspace.outputAssets['model'] = [
        'lib/gen/assets.gen.dart',
        'lib/gen/sub/nested.gen.dart',
      ];
      workspace
        ..write('model/lib/assets.yaml', 'k=v1\nmake_readonly=true\n')
        ..write('model/lib/unrelated.dart', 'int u = 1;\n');

      final worker = await workspace.startWorker();
      addTearDown(worker.close);

      final first = await worker.build();
      final freshFirst = workspace.buildWithoutWorker();
      expect(first.exitCode, 0, reason: first.log);
      expect(first.generated, contains('// spec=k=v1'));
      expect(first.generated, contains('// nested_disk'));
      expect(first.generated, freshFirst.generated);

      // Unrelated edit in a file the disk builder does not read succeeds cleanly.
      workspace.write('model/lib/unrelated.dart', 'int u = 2;\n');
      final second = await worker.build();
      expect(second.exitCode, 0, reason: second.log);
      expect(second.generated, freshFirst.generated);

      // When the builder no longer writes the disk files, the next request in
      // the same worker must fail instead of picking up stale leftover files.
      workspace.remove('model/lib/assets.yaml');
      final third = await worker.build();
      final freshThird = workspace.buildWithoutWorker();
      expect(third.exitCode, 1);
      expect(third.exitCode, freshThird.exitCode);
      expect(third.log, contains('No builder wrote `lib/gen/assets.gen.dart`'));
    });

    test('missing output error omits misleading message and lists extra disk files', () async {
      workspace.outputAssets['model'] = ['lib/nonexistent.gen.dart'];
      workspace.write('model/lib/extra_only.yaml', 'x=1\n');

      final worker = await workspace.startWorker();
      addTearDown(worker.close);

      final answer = await worker.build();
      expect(answer.exitCode, 1);
      expect(
        answer.log,
        contains(
          'No builder wrote `lib/nonexistent.gen.dart` of package model.',
        ),
      );
      expect(
        answer.log,
        isNot(contains('build_runner build` writes no file there either')),
      );
      expect(answer.log, contains('Extra file(s) written directly to disk'));
      expect(answer.log, contains('lib/gen/extra_unlisted.gen.dart'));
    });

    test('post-process builder outputs, deletePrimaryInput, and disk subdirs work without leaking', () async {
      workspace.outputAssets['model'] = [
        'lib/hello.post.txt',
        'lib/sub/post_disk.txt',
      ];
      workspace.write(
        'model/lib/hello.note',
        'hello\nDELETE_INPUT\nDISK_SUB\n',
      );

      final worker = await workspace.startWorker();
      addTearDown(worker.close);

      final first = await worker.build();
      final freshFirst = workspace.buildWithoutWorker();
      expect(first.exitCode, 0, reason: first.log);
      expect(first.generated, contains('// post=hello'));
      expect(first.generated, contains('// post_disk=hello'));
      expect(first.generated, freshFirst.generated);
      expect(
        File('${workspace.root.path}/model/lib/hello.note').existsSync(),
        isTrue,
      );

      // Removing input makes the next worker build fail cleanly.
      workspace.remove('model/lib/hello.note');
      final second = await worker.build();
      expect(second.exitCode, 1);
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

    test(
      'refuses builder-created symlinks when collecting disk outputs',
      () async {
        final secretOutside = File(
          p.join(workspace.root.path, 'outside_secret.txt'),
        )..writeAsStringSync('TOP_SECRET_VALUE\n');
        workspace.outputAssets['model'] = ['lib/gen/assets.gen.dart'];
        workspace.write(
          'model/lib/assets.yaml',
          'make_symlink=${secretOutside.path}\n',
        );

        final worker = await workspace.startWorker();
        addTearDown(worker.close);

        final answer = await worker.build();
        expect(answer.exitCode, 1);
        expect(
          answer.log,
          contains('No builder wrote `lib/gen/assets.gen.dart`'),
        );
        expect(answer.generated, isNot(contains('TOP_SECRET_VALUE')));
      },
    );

    test(
      'cleans 0555/0444 read-only disk output directories across worker builds',
      () async {
        workspace.outputAssets['model'] = [
          'lib/gen/assets.gen.dart',
          'lib/gen/ro_dir/sub.gen.dart',
        ];
        workspace.write('model/lib/assets.yaml', 'make_readonly_dir=true\n');

        final worker = await workspace.startWorker();
        addTearDown(worker.close);

        final first = await worker.build();
        expect(first.exitCode, 0, reason: first.log);
        expect(first.generated, contains('// readonly_dir_disk'));

        // Removing assets.yaml forces the worker to clean up the 0555/0444
        // directory inside the staged root before running again.
        workspace.remove('model/lib/assets.yaml');
        final second = await worker.build();
        expect(second.exitCode, 1);
        expect(
          second.log,
          contains('No builder wrote `lib/gen/assets.gen.dart`'),
        );
      },
    );
  });
}
