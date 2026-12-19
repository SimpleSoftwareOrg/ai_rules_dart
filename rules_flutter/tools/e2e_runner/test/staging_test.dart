/// Unit tests for `package:e2e_runner/staging.dart`.
library;

import 'dart:io';

import 'package:e2e_runner/junit.dart';
import 'package:e2e_runner/spec.dart';
import 'package:e2e_runner/staging.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Entry point for staging unit tests.
void main() {
  _registerOverrideRewriteTests();
  _registerOverrideModuleFlagTests();
  _registerWorkspaceStageTests();
  _registerMutationTests();
}

void _registerOverrideRewriteTests() {
  group('rewriteEscapingPathOverrides', () {
    test('rewrites escaping relative overrides and leaves intra-workspace', () {
      const moduleSource = '''
module(name = "sample")

# Commented out override must stay untouched:
# local_path_override(module_name = "commented", path = "../..")

DOC = """
local_path_override(module_name = "in_doc", path = "../..")
"""

local_path_override(
    module_name = "ai_rules_flutter",
    path = "../..",
)

local_path_override(
    path = './nested_child',
    module_name = "intra_dot",
)

local_path_override(
    module_name = "intra_plain",
    path = "sub/pkg",
)

local_path_override(
    module_name = "already_abs",
    path = "/opt/fixed/path",
)
''';
      final String rewritten = rewriteEscapingPathOverrides(
        moduleSource,
        originalModuleDir: '/repo/e2e/hello_world',
        sourceWorkspaceDir: '/repo/e2e/hello_world',
      );
      expect(rewritten, contains('path = "/repo"'));
      expect(rewritten, contains("path = './nested_child'"));
      expect(rewritten, contains('path = "sub/pkg"'));
      expect(rewritten, contains('path = "/opt/fixed/path"'));
      expect(
        rewritten,
        contains(
          '# local_path_override(module_name = "commented", path = "../..")',
        ),
      );
      expect(
        rewritten,
        contains(
          'local_path_override(module_name = "in_doc", path = "../..")',
        ),
      );
    });

    test('handles nested child module escaping vs sibling intra-workspace', () {
      const childModule = '''
local_path_override(
    module_name = "ai_rules_flutter",
    path = "../../..",
)
local_path_override(
    module_name = "sibling_pkg",
    path = "../sibling",
)
''';
      final String rewritten = rewriteEscapingPathOverrides(
        childModule,
        originalModuleDir: '/repo/e2e/parent/child',
        sourceWorkspaceDir: '/repo/e2e/parent',
      );
      expect(rewritten, contains('path = "/repo"'));
      expect(rewritten, contains('path = "../sibling"'));
    });
  });
}

void _registerOverrideModuleFlagTests() {
  group('rewriteEscapingOverrideModuleFlags', () {
    test('makes an escaping relative path absolute from the workspace', () {
      final String ws = p.join(
        Directory.systemTemp.path,
        'repo',
        'e2e',
        'smoke',
      );
      final String sibling = p
          .normalize(p.join(ws, '..', '..', '..', 'rules_dart'))
          .replaceAll(r'\', '/');
      final String rewritten = rewriteEscapingOverrideModuleFlags(
        '# a comment\n'
        'common --override_module=ai_rules_dart=../../../rules_dart\n'
        'common --override_module=inner=./vendor/inner\n'
        'common --override_module=pct=%workspace%/../x\n'
        'common --override_module=abs=/opt/abs\n'
        'build --override_module=two=../../two --keep_going\n',
        sourceWorkspaceDir: ws,
      );
      final String two = p
          .normalize(p.join(ws, '..', '..', 'two'))
          .replaceAll(r'\', '/');
      expect(
        rewritten,
        contains('common --override_module=ai_rules_dart=$sibling\n'),
      );
      expect(rewritten, contains('--override_module=inner=./vendor/inner\n'));
      expect(rewritten, contains('--override_module=pct=%workspace%/../x\n'));
      expect(rewritten, contains('--override_module=abs=/opt/abs\n'));
      expect(
        rewritten,
        contains('build --override_module=two=$two --keep_going\n'),
      );
      expect(rewritten, startsWith('# a comment\n'));
    });

    test('stageWorkspace rewrites the staged rc files, not the source', () {
      final Directory root = Directory.systemTemp.createTempSync('stage_rc_');
      addTearDown(() => root.deleteSync(recursive: true));
      final srcWs = Directory(p.join(root.path, 'repo', 'e2e', 'smoke'))
        ..createSync(recursive: true);
      File(p.join(srcWs.path, 'MODULE.bazel')).writeAsStringSync('module()\n');
      const rc = 'common --override_module=ai_rules_dart=../../../rules_dart\n';
      File(p.join(srcWs.path, '.bazelrc.checkout')).writeAsStringSync(rc);
      File(p.join(srcWs.path, '.bazelrc')).writeAsStringSync(
        'try-import %workspace%/.bazelrc.checkout\n',
      );
      final String stagedWs = p.join(root.path, 'scratch', 'ws');

      stageWorkspace(sourceWorkspace: srcWs.path, stagedWorkspace: stagedWs);

      final String sibling = p
          .join(root.path, 'rules_dart')
          .replaceAll(r'\', '/');
      expect(
        File(p.join(stagedWs, '.bazelrc.checkout')).readAsStringSync(),
        'common --override_module=ai_rules_dart=$sibling\n',
      );
      expect(
        File(p.join(stagedWs, '.bazelrc')).readAsStringSync(),
        'try-import %workspace%/.bazelrc.checkout\n',
      );
      expect(
        File(p.join(srcWs.path, '.bazelrc.checkout')).readAsStringSync(),
        rc,
      );
    });
  });
}

void _registerWorkspaceStageTests() {
  group('stageWorkspace', () {
    test(
      'copies tree, skips bazel-*, preserves intra links, derefs external',
      () {
        final Directory root = Directory.systemTemp.createTempSync(
          'stage_test_',
        );
        addTearDown(() => root.deleteSync(recursive: true));

        final repoRoot = Directory(p.join(root.path, 'repo'))..createSync();
        final extTarget = File(p.join(root.path, 'external_secret.txt'))
          ..writeAsStringSync('from_runfiles');
        final srcWs = Directory(p.join(repoRoot.path, 'e2e', 'ws'))
          ..createSync(recursive: true);

        File(p.join(srcWs.path, 'MODULE.bazel.real')).writeAsStringSync('''
local_path_override(
    module_name = "ai_rules_flutter",
    path = "../..",
)
''');
        Link(p.join(srcWs.path, 'MODULE.bazel'))
            .createSync('MODULE.bazel.real');
        Directory(p.join(srcWs.path, 'shared')).createSync();
        File(p.join(srcWs.path, 'shared', 'a.txt')).writeAsStringSync('ok');
        Directory(p.join(srcWs.path, 'pkg')).createSync();
        Link(p.join(srcWs.path, 'pkg', 'linked')).createSync('../shared');
        Link(p.join(srcWs.path, 'ext.txt')).createSync(extTarget.path);
        Directory(p.join(srcWs.path, 'bazel-out')).createSync();
        File(p.join(srcWs.path, 'bazel-out', 'junk')).writeAsStringSync('skip');

        final String stagedWs = p.join(root.path, 'staged');
        stageWorkspace(
          sourceWorkspace: srcWs.path,
          stagedWorkspace: stagedWs,
        );

        expect(Directory(p.join(stagedWs, 'bazel-out')).existsSync(), isFalse);
        expect(
          FileSystemEntity.isLinkSync(p.join(stagedWs, 'pkg', 'linked')),
          isTrue,
        );
        expect(
          Link(p.join(stagedWs, 'pkg', 'linked')).targetSync(),
          '../shared',
        );
        expect(
          FileSystemEntity.isLinkSync(p.join(stagedWs, 'ext.txt')),
          isFalse,
        );
        expect(
          File(p.join(stagedWs, 'ext.txt')).readAsStringSync(),
          'from_runfiles',
        );
        final String stagedModule = File(
          p.join(stagedWs, 'MODULE.bazel'),
        ).readAsStringSync();
        expect(
          stagedModule,
          contains('path = "${repoRoot.path.replaceAll(r'\', '/')}"'),
        );
        expect(
          File(p.join(srcWs.path, 'MODULE.bazel.real')).readAsStringSync(),
          contains('path = "../.."'),
        );
      },
    );
  });
}

void _registerMutationTests() {
  group('applyWriteFiles and applyReplaceInFiles', () {
    test('writes files, expands WORKSPACE, and fails naming spec+command', () {
      final Directory dir = Directory.systemTemp.createTempSync('mutate_test_');
      addTearDown(() => dir.deleteSync(recursive: true));
      const SpecErrorContext ctx = (
        specPath: 'e2e/demo/e2e.yaml',
        commandName: 'mutate-step',
      );

      applyWriteFiles(
        const [WriteFileSpec(path: 'sub/hello.txt', content: 'root=__ROOT__')],
        stagedWorkspace: dir.path,
        context: ctx,
      );
      applyReplaceInFiles(
        const [
          ReplaceInFileSpec(
            path: 'sub/hello.txt',
            from: '__ROOT__',
            to: r'${WORKSPACE}',
          ),
        ],
        stagedWorkspace: dir.path,
        context: ctx,
      );
      expect(
        File(p.join(dir.path, 'sub', 'hello.txt')).readAsStringSync(),
        'root=${dir.path.replaceAll(r'\', '/')}',
      );

      expect(
        () => applyReplaceInFiles(
          const [
            ReplaceInFileSpec(path: 'does_not_exist.txt', from: 'a', to: 'b'),
          ],
          stagedWorkspace: dir.path,
          context: ctx,
        ),
        throwsA(
          isA<E2eRunnerException>()
              .having((e) => e.specPath, 'specPath', 'e2e/demo/e2e.yaml')
              .having((e) => e.commandName, 'commandName', 'mutate-step'),
        ),
      );

      expect(
        () => applyWriteFiles(
          const [WriteFileSpec(path: '../escape.txt', content: 'bad')],
          stagedWorkspace: dir.path,
          context: ctx,
        ),
        throwsA(
          isA<E2eRunnerException>()
              .having((e) => e.specPath, 'specPath', 'e2e/demo/e2e.yaml')
              .having((e) => e.commandName, 'commandName', 'mutate-step'),
        ),
      );
    });
  });

  group('syncTree', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('sync_tree_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    void write(String path, String text) {
      File(path)
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
    }

    test('makes the target equal and keeps unchanged files untouched', () {
      final String src = p.join(tmp.path, 'src');
      final String dst = p.join(tmp.path, 'dst');
      write('$src/same.txt', 'same');
      write('$src/changed.txt', 'new');
      write('$src/sub/added.txt', 'added');
      write('$src/sub.txt', 'a file where a folder was');
      Link('$src/link').createSync('same.txt');
      write('$dst/same.txt', 'same');
      write('$dst/changed.txt', 'old');
      write('$dst/gone.txt', 'gone');
      write('$dst/gone_dir/x.txt', 'x');
      Directory('$dst/sub.txt').createSync(recursive: true);
      Link('$dst/link').createSync('changed.txt');
      Link('$dst/bazel-out').createSync('/nowhere');
      final before = DateTime(2000);
      File('$dst/same.txt').setLastModifiedSync(before);

      syncTree(src, dst);

      expect(File('$dst/same.txt').lastModifiedSync(), before);
      expect(File('$dst/changed.txt').readAsStringSync(), 'new');
      expect(File('$dst/sub/added.txt').readAsStringSync(), 'added');
      expect(
        File('$dst/sub.txt').readAsStringSync(),
        'a file where a folder was',
      );
      expect(Link('$dst/link').targetSync(), 'same.txt');
      expect(File('$dst/gone.txt').existsSync(), isFalse);
      expect(Directory('$dst/gone_dir').existsSync(), isFalse);
      expect(Link('$dst/bazel-out').targetSync(), '/nowhere');
    });

    test('keeps bazel-* entries at the top only', () {
      final String src = p.join(tmp.path, 'src');
      final String dst = p.join(tmp.path, 'dst');
      write('$src/sub/a.txt', 'a');
      write('$dst/sub/bazel-stale.txt', 'stale');
      syncTree(src, dst);
      expect(File('$dst/sub/bazel-stale.txt').existsSync(), isFalse);
    });

    test('a file of the same size and date with other bytes is rewritten', () {
      final String src = p.join(tmp.path, 'src');
      final String dst = p.join(tmp.path, 'dst');
      write('$src/a', 'uvw');
      write('$dst/a', 'xyz');
      final before = DateTime(2000);
      File('$dst/a').setLastModifiedSync(before);
      File('$src/a').setLastModifiedSync(before);
      syncTree(src, dst);
      expect(File('$dst/a').readAsStringSync(), 'uvw');
    });

    test('a file whose mode differs is rewritten', () {
      if (Platform.isWindows) return;
      final String src = p.join(tmp.path, 'src');
      final String dst = p.join(tmp.path, 'dst');
      write('$src/run.sh', 'x');
      write('$dst/run.sh', 'x');
      Process.runSync('chmod', <String>['755', '$src/run.sh']);
      syncTree(src, dst);
      expect(
        File('$dst/run.sh').statSync().mode,
        File('$src/run.sh').statSync().mode,
      );
    });
  });

  group('clearTestLogs', () {
    test('an empty event log finds no earlier test.xml after it', () {
      final Directory tmp = Directory.systemTemp.createTempSync('clear_logs_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final String ob = p.join(tmp.path, 'ob');
      final String ws = p.join(tmp.path, 'ws');
      Directory(ws).createSync();
      final String out = p.join(ob, 'execroot', '_main', 'bazel-out');
      final String logs = p.join(out, 'darwin-fastbuild', 'testlogs', 't');
      File(p.join(logs, 'test.xml'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '<testsuites><testsuite><testcase name="old"/></testsuite></testsuites>',
        );
      File(p.join(logs, 'test.log')).writeAsStringSync('old log');
      File(p.join(out, 'darwin-fastbuild', 'bin', 'x'))
        ..createSync(recursive: true)
        ..writeAsStringSync('kept');
      List<String> found() => findWorkspaceFilesByName(
        fileName: 'test.xml',
        stagedWorkspace: ws,
        scratchOutputBase: ob,
      );
      expect(found(), hasLength(1));
      clearTestLogs(ob);
      expect(found(), isEmpty);
      expect(
        collectCommandTestLogs(
          bepJsonPath: null,
          stagedWorkspace: ws,
          scratchOutputBase: ob,
        ),
        isNot(contains('old log')),
      );
      expect(
        File(p.join(out, 'darwin-fastbuild', 'bin', 'x')).existsSync(),
        isTrue,
      );
      clearTestLogs(p.join(tmp.path, 'none'));
    });

    test('deletes read-only folders Bazel leaves', () {
      final Directory tmp = Directory.systemTemp.createTempSync('clear_ro_');
      addTearDown(() {
        Process.runSync('chmod', <String>['-R', 'u+rwx', tmp.path]);
        tmp.deleteSync(recursive: true);
      });
      final String logs = p.join(
        tmp.path,
        'ob',
        'execroot',
        '_main',
        'bazel-out',
        'darwin-fastbuild',
        'testlogs',
      );
      final String outputs = p.join(logs, 't', 'test.outputs');
      File(p.join(outputs, 'outputs.zip'))
        ..createSync(recursive: true)
        ..writeAsStringSync('zip');
      Process.runSync('chmod', <String>['0555', outputs]);
      clearTestLogs(p.join(tmp.path, 'ob'));
      expect(Directory(logs).existsSync(), isFalse);
    }, testOn: '!windows');
  });

  group('keptDirFor', () {
    test('one folder per workspace, under the root, named after its path', () {
      final String a = keptDirFor('/keep', '/repo/rules_flutter/e2e/a');
      expect(p.dirname(a), '/keep');
      expect(a, isNot(keptDirFor('/keep', '/repo/rules_flutter/e2e/b')));
      expect(a, keptDirFor('/keep', '/repo/rules_flutter/e2e/a'));
    });
  });
}
