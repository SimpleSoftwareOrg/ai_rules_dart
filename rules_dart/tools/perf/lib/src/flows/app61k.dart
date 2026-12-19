/// The 61k-file tier: a generated Flutter app shaped like the audited one
/// (see `profile.dart` and the perf tier doc), with the edit flows a
/// developer of that app runs. One clean build is long and large, so every
/// flow is `on_request` and a scratch can be kept (`--reuse-scratch`).
library;

import 'dart:io';

import '../flow.dart';
import '../profile.dart';
import 'common.dart';

/// The profile of the tier.
const app61kProfile = AppProfile();

/// The plan of the tier.
final app61kPlan = planApp(app61kProfile);

/// The anchor of a body edit in every generated file.
const app61kAnchor = '  int body(int x) {';

/// Makes (once per profile and rule archives) the workspace of the tier under
/// the scratch directory; [profile] is for tests, which use a small one, and
/// for the memory gate's scaled app. [variant] names another directory of the
/// same profile (another output base, so a clean build stays clean), and [rc]
/// adds lines to its `.bazelrc.user` after `--bazelrc-line`'s.
Future<String> app61kWorkspace(
  Ctx c, {
  AppProfile profile = app61kProfile,
  String variant = '',
  List<String> rc = const [],
}) async {
  // `--option=rules_archives=dart@0.43.0:sha256-...,flutter@0.48.0:sha256-...`
  // makes a workspace of the released rules, with their prebuilt tools.
  final spec = c.options['rules_archives'];
  final archives = spec == null
      ? <String, RuleArchive>{}
      : parseRuleArchives(spec);
  final dir =
      '${c.scratch}/gen/${profile.name}$variant${archives.isEmpty ? '' : '-release'}';
  final stamp = File('$dir/.bench-generated');
  // The stamp names the archives too: another spec makes another workspace.
  final want = '${profile.name}\n${spec ?? ''}';
  if (!stamp.existsSync() || stamp.readAsStringSync() != want) {
    rmrf(dir);
    writeApp(
      profile == app61kProfile ? app61kPlan : planApp(profile),
      dir,
      c.repo,
      lock: '${c.repo}/rules_dart/tools/perf/data/app61k.pubspec.lock',
      archives: archives,
    );
    stamp.writeAsStringSync(want);
  }
  File('$dir/.bazelrc.user')
      .writeAsStringSync('${[...c.bazelrcLines, ...rc].join('\n')}\n');
  return dir;
}

/// The path of the last hand-written file of [pkg], in the workspace.
String lastFile(PkgPlan pkg) =>
    '${pkgDir(pkg)}/lib/${mainPath(app61kProfile, pkg.split.main - 1)}';

/// The path of hand-written file [m] of [pkg] of [profile], in the workspace.
String fileOf(PkgPlan pkg, int m, [AppProfile profile = app61kProfile]) =>
    '${pkgDir(pkg)}/lib/${mainPath(profile, m)}';

/// The first feature module that has a test.
PkgPlan get testedFeature => app61kPlan.packages.firstWhere(
  (p) => p.kind == PkgKind.feature && p.tests > 0,
);

/// The last hand-written file of [pkg] that its barrel exports, so that the
/// package's libraries reach it (no library imports [lastFile]).
int lastExported(PkgPlan pkg) {
  for (var m = pkg.split.main - 1; m >= 0; m--) {
    if (exported(pkg, m)) return m;
  }
  throw StateError('${pkg.name} exports no file');
}

/// A body edit in the big package of [plan], of a file its barrel exports:
/// an edit of a file nothing reaches would leave nothing to rebuild.
EditSpec bigBodyIn(AppPlan plan) => EditSpec(
  fileOf(plan.pkg(bigName), lastExported(plan.pkg(bigName)), plan.profile),
  EditKind.body,
  anchor: app61kAnchor,
);

/// [bigBodyIn] the tier's app.
final bigBody = bigBodyIn(app61kPlan);

/// An API edit of the big package's last file: a public function appended,
/// so the big package's summary changes.
final bigApi = EditSpec(lastFile(app61kPlan.pkg(bigName)), EditKind.api);

/// The first feature module, whose body [featureBody] edits.
PkgPlan get editedFeature =>
    app61kPlan.packages.firstWhere((p) => p.kind == PkgKind.feature);

/// An API edit of a model the importers of [plan] call: a member added to
/// its class, under a name that changes with every run.
EditSpec modelApiIn(AppPlan plan) => EditSpec(
  fileOf(plan.pkg(modelsName), 0, plan.profile),
  EditKind.replace,
  anchor: '  final int v;',
  to: '  final int v;\n\n  /// Bench API edit.\n  int benchApi{n}() => v + {n};',
);

/// [modelApiIn] the tier's app.
final modelApi = modelApiIn(app61kPlan);

/// An API edit of a model no importer calls: a member added to a class whose
/// functions the importers do not use.
final modelMember = EditSpec(
  fileOf(app61kPlan.pkg(modelsName), 5),
  EditKind.replace,
  anchor: '  final int v;',
  to: '  final int v;\n\n  /// Bench member edit.\n  int benchMember{n}() => v + {n};',
);

/// A name added to the barrel: a public function appended to a file it
/// exports.
final modelName = EditSpec(fileOf(app61kPlan.pkg(modelsName), 5), EditKind.api);

/// A body edit in the last file of the first feature module (an app edit).
final featureBody = EditSpec(
  lastFile(app61kPlan.packages.firstWhere((p) => p.kind == PkgKind.feature)),
  EditKind.body,
  anchor: app61kAnchor,
);

/// A body edit in a widget test.
final testBody = EditSpec(
  '${testsDir(testedFeature)}/t0_test.dart',
  EditKind.body,
  anchor: 'void main() {',
);

/// The analyze aspect without the format check, which these flows do not
/// time.
const analyzeOnly = [
  '--aspects=@rules_dart//dart:analyze.bzl%dart_analyze',
  '--output_groups=+dart_analyze',
];

BazelFlow _flow(
  String id,
  String flow,
  String state,
  List<EditSpec> edits, {
  List<String> command = const ['build', '-c', 'dbg'],
  List<String> targets = const ['//app:app'],
  bool cold = false,
  bool? warm,
  bool clean = false,
  List<String> cleanArgs = const [],
  bool warmUp = true,
  List<List<String>> setUpSteps = const [],
  AppProfile profile = app61kProfile,
  Set<String> tags = const {'heavy', '61k', 'on_request'},
  Future<String> Function(Ctx) workspace = app61kWorkspace,
}) => BazelFlow(
  id: id,
  tool: 'rules_flutter',
  corpus: 'gen-${profile.name}',
  flow: flow,
  state: state,
  tags: tags,
  warm: warm ?? (!cold && !clean),
  coldServer: cold,
  clean: clean,
  cleanArgs: cleanArgs,
  warmUp: warmUp,
  setUpSteps: setUpSteps,
  workspace: workspace,
  command: command,
  targets: targets,
  edits: edits,
);

/// The flows of the tier, `app61k.<edit>.rules`:
/// `big_body` (a body edit of an exported file of the 20k-file package, then
/// the app),
/// `models_api` (a member added to a model the 56 importers call),
/// `models_member` (a member added to a model no importer calls),
/// `models_name` (a name added to the barrel), `feature_body` (a body edit in
/// a feature module, then the app), `test_body` (a widget test edited and run
/// alone), `lint_body` (the same big-package edit with the analyze aspect),
/// `lint_api`, `lint_dep_api`, `lint_feature_body`, `cold_body` (the server
/// restarted before the big-package edit), `clean_build` (clean build of
/// `//app:app` with no disk cache), `lint_all` (whole-repo `dart_analyze`
/// over `//...`), `test_all` (whole-repo `bazel test //...`), and
/// `test_lint_all` (whole-repo `bazel test //...` with `dart_analyze`).
List<Flow> app61kFlows() => [
  _flow('app61k.big_body.rules', 'app_edit', 'edit_body', [bigBody]),
  _flow('app61k.models_api.rules', 'app_edit', 'edit_api', [modelApi]),
  _flow('app61k.models_member.rules', 'app_edit', 'edit_api', [modelMember]),
  _flow('app61k.models_name.rules', 'app_edit', 'edit_api', [modelName]),
  _flow('app61k.feature_body.rules', 'app_edit', 'edit_body', [featureBody]),
  _flow(
    'app61k.test_body.rules',
    'test_after_edit',
    'edit_body',
    [testBody],
    command: const ['test'],
    targets: ['//${testsDir(testedFeature)}:t0_test'],
  ),
  _flow(
    'app61k.lint_body.rules',
    'lint_after_edit',
    'edit_body',
    [bigBody],
    command: const ['build', ...analyzeOnly],
    targets: const ['//pkgs/core_big'],
  ),
  _flow(
    'app61k.lint_api.rules',
    'lint_after_edit',
    'edit_api',
    [bigApi],
    command: const ['build', ...analyzeOnly],
    targets: const ['//pkgs/core_big'],
  ),
  _flow(
    'app61k.lint_dep_api.rules',
    'lint_after_edit',
    'edit_api',
    [modelApi],
    command: const ['build', ...analyzeOnly],
    targets: const ['//pkgs/core_big'],
  ),
  _flow(
    'app61k.lint_feature_body.rules',
    'lint_after_edit',
    'edit_body',
    [featureBody],
    command: const ['build', ...analyzeOnly],
    targets: ['//${pkgDir(editedFeature)}'],
  ),
  _flow('app61k.cold_body.rules', 'cold_server_edit', 'edit_body', [
    bigBody,
  ], cold: true),
  _flow(
    'app61k.clean_build.rules',
    'clean_build',
    'clean',
    const [],
    clean: true,
    cleanArgs: const ['--disk_cache='],
    warmUp: false,
    setUpSteps: const [
      ['build', '--nobuild', '//app:app'],
    ],
  ),
  _flow(
    'app61k.lint_all.rules',
    'lint_all',
    'warm',
    const [],
    command: const ['build', ...analyzeOnly],
    targets: const ['//...'],
    warm: false,
  ),
  _flow(
    'app61k.test_all.rules',
    'test_all',
    'warm',
    const [],
    command: const ['test'],
    targets: const ['//...'],
    warm: false,
  ),
  _flow(
    'app61k.test_lint_all.rules',
    'test_lint_all',
    'warm',
    const [],
    command: const ['test', ...analyzeOnly],
    targets: const ['//...'],
    warm: false,
  ),
];

/// The scale of the memory gate's app (#1285): 12,810 files, with
/// `api_models` and `core_big` above the 2,048-file `Big` threshold, so every
/// worker pool of the 61k app runs; it fits a 16 GB hosted runner.
const memGateScale = 0.21;

/// The profile of the memory gate's app.
final memGateProfile = app61kProfile.scaled(memGateScale);

/// The plan of the memory gate's app.
final memGatePlan = planApp(memGateProfile);

/// How long the memory gate leaves each config's server and workers idle
/// before its idle sample: the 120 s idle figure of the RAM epic (#1298).
const memGateIdle = Duration(seconds: 120);

/// The `.bazelrc.user` lines of every memory gate workspace: the hosted
/// runner's 4 CPUs and 16 GB, so a bigger machine sizes the server's heap,
/// its collector and the number of concurrent actions the same way.
const memGateRc = [
  'startup --host_jvm_args=-XX:MaxRAM=16g',
  'startup --host_jvm_args=-XX:ActiveProcessorCount=4',
  'build --jobs=4',
  'build --local_resources=cpu=4',
];

/// The `.bazelrc.user` lines the memory gate adds in [c]'s workspaces:
/// [memGateRc], then with [lowRam] `consumer_low_ram.bazelrc` (after the
/// `consumer.bazelrc` the workspace's `.bazelrc` imports, as its header asks).
List<String> memGateRcLines(Ctx c, {required bool lowRam}) => [
  ...memGateRc,
  if (lowRam) 'import ${c.repo}/rules_dart/dart/consumer_low_ram.bazelrc',
];

/// The flows of the nightly memory gate, `memgate.<case>.rules` with
/// `consumer.bazelrc` and `memgate_low_ram.<case>.rules` with
/// `consumer_low_ram.bazelrc` imported after it, each in its own workspace
/// and output base: `lint_all` (the whole-repo analyze aspect; its set-up is
/// the clean build from a new server, its runs the same command again),
/// `lint_body` (a body edit of `core_big`, then its analyze check) and
/// `models_api` (an API edit of the barrel package every importer uses, then
/// the app) and `idle` (one sample after [memGateIdle] with the server and
/// workers of the flows before it alive). The figures are checked against
/// `data/memgate.budgets.json`.
List<Flow> memGateFlows() => [
  for (final lowRam in [false, true])
    ...() {
      final group = lowRam ? 'memgate_low_ram' : 'memgate';
      Future<String> workspace(Ctx c) => app61kWorkspace(
        c,
        profile: memGateProfile,
        variant: lowRam ? '-low_ram' : '',
        rc: memGateRcLines(c, lowRam: lowRam),
      );
      BazelFlow gate(
        String name,
        String flow,
        String state,
        List<EditSpec> edits, {
        List<String> command = const ['build', '-c', 'dbg'],
        List<String> targets = const ['//app:app'],
        bool? warm,
      }) => _flow(
        '$group.$name.rules',
        flow,
        state,
        edits,
        command: command,
        targets: targets,
        warm: warm,
        profile: memGateProfile,
        tags: const {'heavy', 'memgate', 'on_request'},
        workspace: workspace,
      );
      return [
        gate(
          'lint_all',
          'lint_all',
          'warm',
          const [],
          command: const ['build', ...analyzeOnly],
          targets: const ['//...'],
          warm: false,
        ),
        gate(
          'lint_body',
          'lint_after_edit',
          'edit_body',
          [bigBodyIn(memGatePlan)],
          command: const ['build', ...analyzeOnly],
          targets: const ['//pkgs/core_big'],
        ),
        gate('models_api', 'app_edit', 'edit_api', [modelApiIn(memGatePlan)]),
        IdleFlow(
          id: '$group.idle.rules',
          tool: 'rules_flutter',
          corpus: 'gen-${memGateProfile.name}',
          tags: const {'heavy', 'memgate', 'on_request'},
          workspace: workspace,
          idle: memGateIdle,
        ),
      ];
    }(),
];
