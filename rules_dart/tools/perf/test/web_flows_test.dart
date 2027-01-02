import 'dart:io';

import 'package:perf/bench.dart';
import 'package:perf/src/flows/catalogue.dart';
import 'package:perf/src/flows/common.dart';
import 'package:perf/src/flows/web.dart';
import 'package:perf/src/generate.dart';
import 'package:test/test.dart';

void main() {
  final flows = {for (final f in webFlows()) f.id: f as BazelFlow};

  test('the web rows, in the order they are read', () {
    expect(flows.keys, [
      for (final n in [
        'debug_clean',
        'debug_body',
        'debug_api',
        'debug_app',
        'test_one',
        'tests20_compile',
        'tests20_run',
        'release_clean',
        'release_body',
      ])
        'web.graph.$n.rules',
    ]);
  });

  test('the catalogue registers them, and `all` leaves them out', () {
    final all = catalogue();
    expect(
      selectFlows(all, 'tag:webgraph').map((f) => f.id),
      unorderedEquals(flows.keys),
    );
    expect(
      selectFlows(all, 'all').map((f) => f.id),
      isNot(contains('web.graph.debug_body.rules')),
    );
  });

  test('no row reads from or writes to a cache of results', () {
    for (final f in flows.values) {
      expect(f.command, containsAll(webNoCache), reason: f.id);
    }
  });

  test('a clean row cleans, an edit row edits', () {
    for (final f in flows.values) {
      expect(f.clean, f.state == 'clean', reason: f.id);
      expect(f.edits, f.state == 'clean' ? isEmpty : hasLength(1));
    }
    expect(flows['web.graph.debug_api.rules']!.edits.single.kind, EditKind.api);
    expect(
      flows['web.graph.debug_app.rules']!.edits.single.file,
      'app/lib/main.dart',
    );
    expect(flows['web.graph.release_body.rules']!.command.take(3), [
      'build',
      '-c',
      'opt',
    ]);
  });

  group('the overlays', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('web_flows'));
    tearDown(() => tmp.deleteSync(recursive: true));

    const small = GraphSpec(libraries: 40, flutter: true);

    test('the app gets a web target with the dependencies of the app', () {
      final dir = '${tmp.path}/ws';
      File('${tmp.path}/lock').writeAsStringSync('');
      writeBazelGraph(small, dir, '/repo', lock: '${tmp.path}/lock');
      Directory('${tmp.path}/web').createSync();
      File('${tmp.path}/web/index.html').writeAsStringSync('<html></html>');
      overlayWebAppFiles(dir, '${tmp.path}/web');
      final build = File('$dir/app/BUILD.bazel').readAsStringSync();
      final web = build.substring(build.indexOf('flutter_web_app(\n'));
      expect(web, contains('"@deps//:flutter",'));
      expect(web, contains('"//l1/p1_19",'));
      expect(File('$dir/app/web/index.html').existsSync(), isTrue);
      expect(File('$dir/app/pubspec.yaml').existsSync(), isTrue);
    });

    test('the tests become browser tests', () {
      final dir = '${tmp.path}/ws';
      File('${tmp.path}/lock').writeAsStringSync('');
      writeBazelGraph(
        const GraphSpec(libraries: 40, packageTest: true),
        dir,
        '/repo',
        lock: '${tmp.path}/lock',
      );
      overlayWebTests(dir);
      final build = File('$dir/tests/BUILD.bazel').readAsStringSync();
      expect(build, contains('"dart_web_test")'));
      expect('dart_web_test(\n'.allMatches(build), hasLength(20));
      expect(RegExp(r'(?<!web_)dart_test\(').hasMatch(build), isFalse);
    });
  });
}
