import 'dart:io';

import 'package:perf/src/flow.dart';
import 'package:perf/src/flows/app61k.dart';
import 'package:perf/src/flows/catalogue.dart';
import 'package:perf/src/flows/common.dart';
import 'package:perf/src/profile.dart';
import 'package:test/test.dart';

void main() {
  final flows = {for (final f in app61kFlows()) f.id: f as BazelFlow};

  test('the flow ids, registered once in the catalogue', () {
    expect(flows.keys, [
      'app61k.big_body.rules',
      'app61k.models_api.rules',
      'app61k.models_member.rules',
      'app61k.models_name.rules',
      'app61k.feature_body.rules',
      'app61k.test_body.rules',
      'app61k.lint_body.rules',
      'app61k.lint_api.rules',
      'app61k.lint_dep_api.rules',
      'app61k.lint_feature_body.rules',
      'app61k.cold_body.rules',
      'app61k.clean_build.rules',
      'app61k.lint_all.rules',
      'app61k.test_all.rules',
      'app61k.test_lint_all.rules',
    ]);
    final ids = [for (final f in catalogue()) f.id];
    expect(ids.toSet(), hasLength(ids.length));
    expect(ids, containsAll(flows.keys));
  });

  test('every flow is on request only, so --flows=all leaves it out', () {
    for (final f in flows.values) {
      expect(f.tags, containsAll(['heavy', '61k', 'on_request']));
    }
  });

  test('the edited files exist in the plan and hold the anchor', () {
    final big = app61kPlan.pkg(bigName);
    expect(bigBody.file, startsWith('pkgs/core_big/lib/src/d'));
    // The body edit is of a file the barrel exports, so a rebuild has
    // something to compile; the API edit stays on the last file.
    final edited = lastExported(big);
    expect(bigBody.file, endsWith('/f$edited.dart'));
    expect(
      barrelSource(app61kProfile, big),
      contains("export '${mainPath(app61kProfile, edited)}';"),
    );
    expect(mainSource(app61kPlan, big, edited), contains(app61kAnchor));
    expect(bigApi.file, endsWith('/f${big.split.main - 1}.dart'));
    expect(modelApi.file, 'pkgs/api_models/lib/src/d0/f0.dart');
    expect(modelApi.to, contains('{n}'));
    expect(modelMember.file, 'pkgs/api_models/lib/src/d0/f5.dart');
    expect(modelMember.to, contains('{n}'));
    expect(callable(app61kPlan.pkg(modelsName)), isNot(contains(5)));
    expect(modelName.kind, EditKind.api);
    expect(featureBody.file, startsWith('features/feat'));
    expect(testBody.file, endsWith('/tests/t0_test.dart'));
    expect(testedFeature.tests, greaterThan(0));
    // The edited model file is one the importers call into.
    final importer = app61kPlan.modelImporters.first;
    expect(callable(app61kPlan.pkg(modelsName)), contains(0));
    expect(importer.deps, contains(modelsName));
    expect(
      mainSource(app61kPlan, app61kPlan.pkg(modelsName), 0),
      contains(modelApi.anchor),
    );
    expect(
      mainSource(app61kPlan, big, big.split.main - 1),
      contains(app61kAnchor),
    );
  });

  test('commands and targets', () {
    expect(flows['app61k.big_body.rules']!.command, ['build', '-c', 'dbg']);
    expect(flows['app61k.big_body.rules']!.targets, ['//app:app']);
    expect(flows['app61k.test_body.rules']!.command, ['test']);
    expect(
      flows['app61k.test_body.rules']!.targets.single,
      endsWith(':t0_test'),
    );
    for (final id in [
      'app61k.lint_body.rules',
      'app61k.lint_api.rules',
      'app61k.lint_dep_api.rules',
      'app61k.lint_feature_body.rules',
    ]) {
      expect(flows[id]!.command, ['build', ...analyzeOnly]);
    }
    expect(flows['app61k.lint_dep_api.rules']!.targets, ['//pkgs/core_big']);
    expect(app61kPlan.pkg(bigName).deps, contains(modelsName));
    expect(
      flows['app61k.lint_feature_body.rules']!.targets.single,
      '//${pkgDir(editedFeature)}',
    );
    expect(featureBody.file, startsWith(pkgDir(editedFeature)));
    expect(bigApi.file, lastFile(app61kPlan.pkg(bigName)));
    expect(flows['app61k.cold_body.rules']!.coldServer, isTrue);
    expect(flows['app61k.big_body.rules']!.coldServer, isFalse);

    final cleanBuild = flows['app61k.clean_build.rules']!;
    expect(cleanBuild.clean, isTrue);
    expect(cleanBuild.warmUp, isFalse);
    expect(cleanBuild.warm, isFalse);
    expect(cleanBuild.cleanArgs, ['--disk_cache=']);
    expect(cleanBuild.setUpSteps, [
      ['build', '--nobuild', '//app:app'],
    ]);
    expect(cleanBuild.command, ['build', '-c', 'dbg']);
    expect(cleanBuild.targets, ['//app:app']);

    expect(flows['app61k.lint_all.rules']!.command, ['build', ...analyzeOnly]);
    expect(flows['app61k.lint_all.rules']!.targets, ['//...']);
    expect(flows['app61k.test_all.rules']!.command, ['test']);
    expect(flows['app61k.test_all.rules']!.targets, ['//...']);
    expect(flows['app61k.test_lint_all.rules']!.command, [
      'test',
      ...analyzeOnly,
    ]);
    expect(flows['app61k.test_lint_all.rules']!.targets, ['//...']);
  });

  test('another rule archive spec makes another workspace', () async {
    final dir = Directory.systemTemp.createTempSync('app61kws');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/rules_dart/tools/perf/data/app61k.pubspec.lock')
      ..createSync(recursive: true)
      ..writeAsStringSync('packages:\n');
    const dart =
        'dart@0.43.0:sha256-1tbs4dP7uPW+xVcAqME/P5NRsZChLMjD96gUEQoGbSo=';
    const other =
        'dart@0.42.0:sha256-b9Kb3rgjVt+H98PUxNXh6Ij48Vs8DzwW3FNR3g3FKD0=';
    Future<String> make(String? spec) => app61kWorkspace(
      Ctx(
        repo: dir.path,
        scratch: '${dir.path}/scratch',
        bazel: const ['bazel'],
        stockEnv: const {},
        runs: 1,
        noisyLoad: 1000,
        options: {if (spec != null) 'rules_archives': spec},
      ),
      profile: const AppProfile.tiny(),
    );

    final first = await make(dart);
    expect(File('$first/MODULE.bazel').readAsStringSync(), contains('0.43.0'));
    // The same spec keeps the workspace: a marker file survives.
    File('$first/marker').writeAsStringSync('x');
    expect(await make(dart), first);
    expect(File('$first/marker').existsSync(), isTrue);
    // Another spec, in the same directory name, is made again.
    expect(await make(other), first);
    expect(File('$first/marker').existsSync(), isFalse);
    final module = File('$first/MODULE.bazel').readAsStringSync();
    expect(module, contains('rules_dart-v0.42.0'));
    expect(module, isNot(contains('0.43.0')));
  });

  group('memory gate', () {
    final flows = memGateFlows();
    final gate = {
      for (final f in flows)
        if (f is BazelFlow) f.id: f,
    };

    test('one workspace per config, three flows and an idle sample each', () {
      expect(
        [for (final f in flows) f.id],
        [
          for (final g in ['memgate', 'memgate_low_ram'])
            for (final c in ['lint_all', 'lint_body', 'models_api', 'idle'])
              '$g.$c.rules',
        ],
      );
      final ids = [for (final f in catalogue()) f.id];
      expect(ids, containsAll(flows.map((f) => f.id)));
      for (final f in flows) {
        expect(f.tags, containsAll(['memgate', 'on_request']));
        expect(f.corpus, 'gen-${memGateProfile.name}');
      }
      final idle = flows.whereType<IdleFlow>().toList();
      expect(idle.map((f) => f.id), [
        'memgate.idle.rules',
        'memgate_low_ram.idle.rules',
      ]);
      for (final f in idle) {
        expect(f.idle, const Duration(seconds: 120));
        expect(f.runs, 1);
      }
      expect(
        ids.indexOf('memgate.idle.rules'),
        ids.indexOf('memgate.models_api.rules') + 1,
      );
      expect(gate['memgate.lint_all.rules']!.warm, isFalse);
      expect(gate['memgate.lint_all.rules']!.warmUp, isTrue);
      expect(gate['memgate.lint_all.rules']!.targets, ['//...']);
      expect(gate['memgate.lint_body.rules']!.command, [
        'build',
        ...analyzeOnly,
      ]);
      expect(gate['memgate.models_api.rules']!.targets, ['//app:app']);
    });

    test('the scaled app keeps both big packages over the Big threshold', () {
      expect(memGatePlan.totalFiles, 12810);
      expect(memGatePlan.pkg(modelsName).files, greaterThan(2048));
      expect(memGatePlan.pkg(bigName).files, greaterThan(2048));
    });

    test('the edits are of the scaled app: exported files with the anchor', () {
      final big = memGatePlan.pkg(bigName);
      final body = gate['memgate.lint_body.rules']!.edits.single;
      final m = lastExported(big);
      expect(m, lessThan(big.split.main));
      expect(body.file, fileOf(big, m, memGateProfile));
      expect(mainSource(memGatePlan, big, m), contains(app61kAnchor));
      final api = gate['memgate_low_ram.models_api.rules']!.edits.single;
      expect(api.file, 'pkgs/api_models/lib/src/d0/f0.dart');
      expect(
        mainSource(memGatePlan, memGatePlan.pkg(modelsName), 0),
        contains(api.anchor),
      );
    });

    test('the runner-sized settings, and low_ram after consumer.bazelrc', () {
      final c = Ctx(
        repo: '/r',
        scratch: '/s',
        bazel: const ['bazel'],
        stockEnv: const {},
        runs: 1,
        noisyLoad: 1000,
      );
      expect(memGateRcLines(c, lowRam: false), memGateRc);
      expect(memGateRcLines(c, lowRam: true), [
        ...memGateRc,
        'import /r/rules_dart/dart/consumer_low_ram.bazelrc',
      ]);
      expect(memGateRc, contains('build --jobs=4'));
    });

    test('a variant is another directory, with its rc lines last', () async {
      final dir = Directory.systemTemp.createTempSync('memgatews');
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}/rules_dart/tools/perf/data/app61k.pubspec.lock')
        ..createSync(recursive: true)
        ..writeAsStringSync('packages:\n');
      final c = Ctx(
        repo: dir.path,
        scratch: '${dir.path}/scratch',
        bazel: const ['bazel'],
        stockEnv: const {},
        runs: 1,
        noisyLoad: 1000,
        bazelrcLines: const ['common --repository_cache=/c'],
      );
      const tiny = AppProfile.tiny();
      final plain = await app61kWorkspace(c, profile: tiny);
      final low = await app61kWorkspace(
        c,
        profile: tiny,
        variant: '-low_ram',
        rc: const ['build --jobs=4'],
      );
      expect(low, '$plain-low_ram');
      expect(
        File('$low/.bazelrc.user').readAsStringSync(),
        'common --repository_cache=/c\nbuild --jobs=4\n',
      );
      expect(
        File('$plain/.bazelrc.user').readAsStringSync(),
        'common --repository_cache=/c\n',
      );
    });
  });
}
