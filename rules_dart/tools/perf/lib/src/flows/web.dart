/// The web edit and test flows: a debug and a release web app over the
/// generated Flutter graph, and `dart_web_test` targets over a generated Dart
/// graph. The rows are read for their instructions (`extra.instructions`),
/// which cover the Bazel server and everything it starts, headless Chrome
/// included.
library;

import 'dart:io';

import '../flow.dart';
import '../generate.dart';
import '../workspace.dart';
import 'common.dart';

/// The 500-library Flutter graph (about 125,000 lines) the web app flows
/// build: the tier of the iOS simulator flows.
final webAppGraph = GraphSpec(
  libraries: 500,
  methods: GraphSpec.methodsFor(125000, 500),
  flutter: true,
);

/// The same size in plain Dart, with `package:test`: what the web tests
/// compile (`dart_web_test` takes no Flutter libraries).
final webTestGraph = GraphSpec(
  libraries: 500,
  methods: GraphSpec.methodsFor(125000, 500),
  packageTest: true,
);

/// The `web/` directory the generated app is built with.
const webTemplate = 'rules_flutter/e2e/web_example/web';

/// The pinned pub lock of the generated app.
const webAppLock = 'rules_flutter/e2e/web_example/pubspec.lock';

/// The pinned pub lock of the generated tests (`package:test`, `package:web`).
const webTestLock = 'rules_dart/e2e/web_test/pubspec.lock';

/// No disk and no remote cache: a result taken from a cache is not compiled,
/// and writing into one is work of its own.
const webNoCache = ['--disk_cache=', '--remote_cache='];

const _leafBody = EditSpec(
  '$leafDir/lib/x.dart',
  EditKind.body,
  anchor: bodyAnchor,
);
const _leafApi = EditSpec('$leafDir/lib/x.dart', EditKind.api);
const _appBody = EditSpec(
  'app/lib/main.dart',
  EditKind.body,
  anchor: 'void main() {',
);

/// The generated Flutter app with a `flutter_web_app` (`//app:web`). Made
/// once under `<scratch>/gen/<name>-web`.
Future<String> webAppWorkspace(Ctx c, GraphSpec s) async {
  final dir = '${c.scratch}/gen/${s.name}-web';
  final stamp = File('$dir/.bench-generated');
  if (!stamp.existsSync()) {
    rmrf(dir);
    writeBazelGraph(s, dir, c.repo, lock: '${c.repo}/$webAppLock');
    overlayWebAppFiles(dir, '${c.repo}/$webTemplate');
    stamp.writeAsStringSync(s.name);
  }
  writeBazelrcUser(dir, c.repo, c.bazelrcLines, flutter: true);
  return dir;
}

/// Adds to the generated app at [dir] what a web build of it needs: the
/// `web/` directory [web], a `pubspec.yaml` and a `flutter_web_app` with the
/// dependencies of the `flutter_application`.
void overlayWebAppFiles(String dir, String web) {
  final build = File('$dir/app/BUILD.bazel');
  final text = build.readAsStringSync();
  final deps = RegExp(r'    deps = \[\n(?:.*\n)*?    \],\n').firstMatch(text);
  if (deps == null) {
    throw StateError('${build.path} has no `deps`: the generator changed');
  }
  build.writeAsStringSync(
    'load("@rules_flutter//flutter:web.bzl", "flutter_web_app")\n'
    '$text\n'
    'flutter_web_app(\n'
    '    name = "web",\n'
    '    package_name = "app",\n'
    '${deps.group(0)}'
    ')\n',
  );
  copyTree(web, '$dir/app/web');
  File('$dir/app/pubspec.yaml').writeAsStringSync(
    'name: app\n'
    'version: 1.0.0+1\n'
    'environment:\n'
    '  sdk: ^3.12.0\n'
    'dependencies:\n'
    '  flutter:\n'
    '    sdk: flutter\n',
  );
}

/// The generated Dart graph whose tests are `dart_web_test` targets
/// (`//tests:t0_test` ... `//tests:t19_test`, one per top library, each of
/// which reaches the edited leaf). Made once under
/// `<scratch>/gen/<name>-webtest`.
Future<String> webTestWorkspace(Ctx c, GraphSpec s) async {
  final dir = '${c.scratch}/gen/${s.name}-webtest';
  final stamp = File('$dir/.bench-generated');
  if (!stamp.existsSync()) {
    rmrf(dir);
    writeBazelGraph(s, dir, c.repo, lock: '${c.repo}/$webTestLock');
    overlayWebTests(dir);
    stamp.writeAsStringSync(s.name);
  }
  writeBazelrcUser(dir, c.repo, c.bazelrcLines, flutter: false);
  return dir;
}

/// Makes the generated `tests/BUILD.bazel` of [dir] run in Chrome.
void overlayWebTests(String dir) {
  final build = File('$dir/tests/BUILD.bazel');
  final text = build.readAsStringSync();
  if (!text.contains('dart_test(')) {
    throw StateError('${build.path} has no `dart_test`: the generator changed');
  }
  build.writeAsStringSync(
    text
        .replaceFirst('"dart_test")', '"dart_web_test")')
        .replaceAll('dart_test(\n', 'dart_web_test(\n'),
  );
}

BazelFlow _webFlow(
  String name, {
  required String flow,
  required String state,
  required WorkspaceFn workspace,
  required GraphSpec graph,
  required List<String> command,
  required List<String> targets,
  List<EditSpec> edits = const [],
  bool clean = false,
  bool warm = false,
  Future<void> Function(Ctx c, String workspace, int run)? extraPrepare,
}) => BazelFlow(
  id: 'web.graph.$name.rules',
  tool: 'rules_flutter',
  corpus: 'gen-${graph.name}-web',
  flow: flow,
  state: state,
  tags: const {'webgraph', 'on_request'},
  workspace: workspace,
  command: [...command, ...webNoCache],
  targets: targets,
  edits: edits,
  clean: clean,
  warm: warm,
  extraPrepare: extraPrepare,
);

/// The web rows, each `on_request` and selected by `--flows=tag:webgraph`.
List<Flow> webFlows() {
  Future<String> app(Ctx c) => webAppWorkspace(c, webAppGraph);
  Future<String> tests(Ctx c) => webTestWorkspace(c, webTestGraph);
  const debug = ['build', '-c', 'dbg'];
  const release = ['build', '-c', 'opt'];
  BazelFlow appFlow(
    String name,
    List<String> command,
    String state, [
    EditSpec? edit,
  ]) => _webFlow(
    name,
    flow: command[2] == 'dbg' ? 'web_debug' : 'web_release',
    state: state,
    workspace: app,
    graph: webAppGraph,
    command: command,
    targets: const ['//app:web'],
    edits: [if (edit != null) edit],
    clean: edit == null,
    warm: edit != null,
  );
  return [
    appFlow('debug_clean', debug, 'clean'),
    appFlow('debug_body', debug, 'edit_body', _leafBody),
    appFlow('debug_api', debug, 'edit_api', _leafApi),
    appFlow('debug_app', debug, 'edit_body_app', _appBody),
    _webFlow(
      'test_one',
      flow: 'web_test',
      state: 'clean',
      workspace: tests,
      graph: webTestGraph,
      command: const ['test'],
      targets: const ['//tests:t0_test'],
      clean: true,
    ),
    _webFlow(
      'tests20_compile',
      flow: 'web_test_compile',
      state: 'edit_body',
      workspace: tests,
      graph: webTestGraph,
      command: const ['build'],
      targets: const ['//tests:all'],
      edits: const [_leafBody],
      warm: true,
    ),
    // The tests are built, untimed, after the edit: the timed command only
    // runs them.
    _webFlow(
      'tests20_run',
      flow: 'web_test_run',
      state: 'edit_body',
      workspace: tests,
      graph: webTestGraph,
      command: const ['test'],
      targets: const ['//tests:all'],
      edits: const [_leafBody],
      extraPrepare: (c, ws, run) => c
          .bazelIn(ws, 'web.graph.tests20_run.rules')
          .must(['build', ...webNoCache, '//tests:all']),
    ),
    appFlow('release_clean', release, 'clean'),
    appFlow('release_body', release, 'edit_body', _leafBody),
  ];
}
