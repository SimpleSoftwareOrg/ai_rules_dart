import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'hook_unused_inputs.dart';

final p.Context _posix = p.Context(
  style: p.Style.posix,
  current: '/exec/_main',
);
final p.Context _windows = p.Context(
  style: p.Style.windows,
  current: r'C:\exec\_main',
);

void main() {
  group('parseDepfile', () {
    test('returns empty for empty or whitespace-only depfiles', () {
      expect(parseDepfile(''), isEmpty);
      expect(parseDepfile('   \n\t\r\n'), isEmpty);
    });

    test('returns empty when no target separator is present', () {
      expect(parseDepfile('/exec/a.dart /exec/b.dart'), isEmpty);
    });

    test('returns empty when target has zero prerequisites', () {
      expect(parseDepfile('out.dill:'), isEmpty);
      expect(parseDepfile('out.dill:   \n'), isEmpty);
      expect(parseDepfile('out.dill:\\\n'), isEmpty);
    });

    test('parses simple Unix depfile with multiple deps', () {
      expect(
        parseDepfile(
          '/exec/_main/out.dill: /exec/_main/pkg.json '
          '/exec/_main/hook/build.dart /exec/_main/lib/flag.dart\n',
        ),
        [
          '/exec/_main/pkg.json',
          '/exec/_main/hook/build.dart',
          '/exec/_main/lib/flag.dart',
        ],
      );
    });

    test('handles backslash line continuations on LF and CRLF', () {
      expect(
        parseDepfile(
          'out.dill: \\\n'
          '  /exec/a.dart \\\r\n'
          '  /exec/b.dart\\\n'
          '  /exec/c.dart\n',
        ),
        ['/exec/a.dart', '/exec/b.dart', '/exec/c.dart'],
      );
    });

    test('handles trailing continuations without crashing', () {
      expect(parseDepfile(r'out.dill: /exec/a.dart \'), ['/exec/a.dart']);
      expect(parseDepfile('out.dill: /exec/a.dart \\\n'), ['/exec/a.dart']);
      expect(parseDepfile('out.dill: /exec/a.dart \\\r\n'), ['/exec/a.dart']);
    });

    test('unescapes spaces and backslashes', () {
      expect(
        parseDepfile(
          r'out\ dir/hook.dill: /exec/my\ dir/a\ file.dart '
          r'/exec/sub\\dir/b.dart',
        ),
        ['/exec/my dir/a file.dart', r'/exec/sub\dir/b.dart'],
      );
    });

    test('parses multiple targets and multiple rules', () {
      expect(
        parseDepfile(
          'a.dill b.dill: /exec/a.dart \\\n'
          '  /exec/shared.dart\n'
          'c.dill: /exec/c.dart\n',
        ),
        ['/exec/a.dart', '/exec/shared.dart', '/exec/c.dart'],
      );
    });

    test('parses Windows paths (double-escaped as gen_kernel writes)', () {
      expect(
        parseDepfile(
          r'C:\\exec\\_main\\hook.dill: C:\\exec\\_main\\pkg.json '
          r'C:\\exec\\_main\\my\ dir\\build.dart '
          r'C:\\exec\\_main\\\ leading\ space.dart',
        ),
        [
          r'C:\exec\_main\pkg.json',
          r'C:\exec\_main\my dir\build.dart',
          r'C:\exec\_main\ leading space.dart',
        ],
      );
    });

    test('parses single-backslash Windows paths and ignores drive colons', () {
      expect(
        parseDepfile(
          r'C:\exec\_main\hook.dill: C:\exec\_main\hook\build.dart '
          r'C:\exec\_main\lib\helper.dart',
        ),
        [r'C:\exec\_main\hook\build.dart', r'C:\exec\_main\lib\helper.dart'],
      );
    });

    test('ignores scheme colons in targets or dependencies', () {
      expect(
        parseDepfile(
          'org-dartlang-root:///out.dill: '
          'org-dartlang-root:///pkg/hook/build.dart\n',
        ),
        ['org-dartlang-root:///pkg/hook/build.dart'],
      );
    });
  });

  group('unusedCompileInputs', () {
    test('returns empty when depfile reads are empty', () {
      expect(
        unusedCompileInputs(
          candidateInputs: const [
            'native_add/hook/build.dart',
            'native_add/lib/native_add.dart',
          ],
          depfileReads: const [],
          execRoot: '/exec/_main',
          context: _posix,
        ),
        isEmpty,
      );
    });

    test('returns only candidate inputs not present in depfile reads', () {
      expect(
        unusedCompileInputs(
          candidateInputs: const [
            'native_add/hook/build.dart',
            'native_add/lib/native_add.dart',
            'native_add/lib/src/flag.dart',
            'bazel-out/k8-fastbuild/bin/native_add/lib/gen.dart',
            'external/+pub+pub_deps__meta/lib/meta.dart',
          ],
          depfileReads: const [
            '/exec/_main/hook.dill.work/package_config.json',
            '/exec/_main/native_add/hook/build.dart',
            '/exec/_main/native_add/lib/src/flag.dart',
          ],
          execRoot: '/exec/_main',
          context: _posix,
        ),
        [
          'native_add/lib/native_add.dart',
          'bazel-out/k8-fastbuild/bin/native_add/lib/gen.dart',
          'external/+pub+pub_deps__meta/lib/meta.dart',
        ],
      );
    });

    test('matches generated files and resolved symlinked execRoot', () {
      expect(
        unusedCompileInputs(
          candidateInputs: const [
            'pkg/hook/build.dart',
            'bazel-out/k8-fastbuild/bin/pkg/lib/gen.dart',
            'pkg/lib/unused.dart',
          ],
          depfileReads: const [
            '/private/exec/_main/pkg/hook/build.dart',
            '/private/exec/_main/bazel-out/k8-fastbuild/bin/pkg/lib/gen.dart',
          ],
          execRoot: '/exec/_main',
          resolvedExecRoot: '/private/exec/_main',
          context: _posix,
        ),
        ['pkg/lib/unused.dart'],
      );
    });

    test('normalizes Windows separators and drive-letter case', () {
      expect(
        unusedCompileInputs(
          candidateInputs: const [
            'native_add/hook/build.dart',
            'native_add/lib/native_add.dart',
          ],
          depfileReads: const [r'c:\exec\_main\native_add\hook\build.dart'],
          execRoot: r'C:\exec\_main',
          context: _windows,
        ),
        ['native_add/lib/native_add.dart'],
      );
    });

    test('matches file:// depfile URIs against execroot inputs', () {
      expect(
        unusedCompileInputs(
          candidateInputs: const [
            'native_add/hook/build.dart',
            'native_add/lib/native_add.dart',
            'native_add/lib/unused.dart',
          ],
          depfileReads: [
            Uri.file('/exec/_main/native_add/hook/build.dart').toString(),
            Uri.file('/exec/_main/native_add/lib/native_add.dart').toString(),
          ],
          execRoot: '/exec/_main',
          context: _posix,
        ),
        ['native_add/lib/unused.dart'],
      );
      expect(
        unusedCompileInputs(
          candidateInputs: const [
            'native_add/hook/build.dart',
            'native_add/lib/native_add.dart',
          ],
          depfileReads: const [
            'file:///c:/exec/_main/native_add/hook/build.dart',
          ],
          execRoot: r'C:\exec\_main',
          context: _windows,
        ),
        ['native_add/lib/native_add.dart'],
      );
    });

    test('strips <scheme>:/// depfile URIs and matches binRoot outputs', () {
      expect(
        unusedCompileInputs(
          candidateInputs: const [
            'native_add/hook/build.dart',
            'native_add/lib/src/flag.dart',
            'bazel-out/k8-fastbuild/bin/native_add/lib/gen.dart',
            'native_add/lib/unused.dart',
          ],
          depfileReads: const [
            'org-dartlang-root:///native_add/hook/build.dart',
            'org-dartlang-root:///native_add/lib/src/flag.dart',
            'org-dartlang-root:///native_add/lib/gen.dart',
          ],
          execRoot: '/exec/_main',
          scheme: 'org-dartlang-root',
          binRoot: 'bazel-out/k8-fastbuild/bin',
          context: _posix,
        ),
        ['native_add/lib/unused.dart'],
      );
      expect(
        unusedCompileInputs(
          candidateInputs: const [
            'native_add/hook/build.dart',
            'native_add/lib/unused.dart',
          ],
          depfileReads: const [
            'org-dartlang-root:///native_add/hook/build.dart',
          ],
          execRoot: r'C:\exec\_main',
          scheme: 'org-dartlang-root',
          context: _windows,
        ),
        ['native_add/lib/unused.dart'],
      );
    });

    test('keeps TreeArtifact directory inputs when a read file lies inside them', () {
      const dirs = {
        '/exec/_main/bazel-out/k8-fastbuild/bin/gen_pkg/lib',
        '/exec/_main/bazel-out/k8-fastbuild/bin/gen_pkg/lib_extra',
        '/exec/_main/bazel-out/k8-fastbuild/bin/unused_pkg/lib',
      };
      expect(
        unusedCompileInputs(
          candidateInputs: const [
            'native_add/hook/build.dart',
            'bazel-out/k8-fastbuild/bin/gen_pkg/lib',
            // Same prefix as `gen_pkg/lib` to verify segment-boundary matching.
            'bazel-out/k8-fastbuild/bin/gen_pkg/lib_extra',
            'bazel-out/k8-fastbuild/bin/unused_pkg/lib',
          ],
          depfileReads: const [
            'org-dartlang-root:///native_add/hook/build.dart',
            'org-dartlang-root:///gen_pkg/lib/generated.dart',
          ],
          execRoot: '/exec/_main',
          scheme: 'org-dartlang-root',
          binRoot: 'bazel-out/k8-fastbuild/bin',
          isDirectory: dirs.contains,
          context: _posix,
        ),
        [
          'bazel-out/k8-fastbuild/bin/gen_pkg/lib_extra',
          'bazel-out/k8-fastbuild/bin/unused_pkg/lib',
        ],
      );
      expect(
        unusedCompileInputs(
          candidateInputs: const [
            'bazel-out/k8-fastbuild/bin/gen_pkg/lib',
            'bazel-out/k8-fastbuild/bin/unused_pkg/lib',
          ],
          depfileReads: const [
            '/private/exec/_main/bazel-out/k8-fastbuild/bin/gen_pkg/lib/generated.dart',
          ],
          execRoot: '/exec/_main',
          resolvedExecRoot: '/private/exec/_main',
          isDirectory: dirs.contains,
          context: _posix,
        ),
        ['bazel-out/k8-fastbuild/bin/unused_pkg/lib'],
      );
    });
  });

  group('unusedBuildHookInputs', () {
    test('returns empty when hook declared zero dependencies', () {
      expect(
        unusedBuildHookInputs(
          ownDartInputs: const ['native_add/lib/native_add.dart'],
          declaredDependencies: const [],
          execRoot: '/exec/_main',
          context: _posix,
        ),
        isEmpty,
      );
    });

    test('lists own Dart files not in declaredDependencies', () {
      expect(
        unusedBuildHookInputs(
          ownDartInputs: const [
            'native_add/lib/native_add.dart',
            'native_add/lib/src/flag.dart',
          ],
          declaredDependencies: [
            Uri.file('/exec/_main/native_add/src/native_add.c'),
            Uri.file('/exec/_main/native_add/lib/src/flag.dart'),
          ],
          execRoot: '/exec/_main',
          context: _posix,
        ),
        ['native_add/lib/native_add.dart'],
      );
    });

    test('keeps files inside a declared directory dependency', () {
      expect(
        unusedBuildHookInputs(
          ownDartInputs: const [
            'native_add/lib/native_add.dart',
            'native_add/lib/src/flag.dart',
          ],
          declaredDependencies: [Uri.directory('/exec/_main/native_add/lib/')],
          execRoot: '/exec/_main',
          context: _posix,
        ),
        isEmpty,
      );
    });

    test('keeps files inside extensionless directory dependencies using isDirectory', () {
      expect(
        unusedBuildHookInputs(
          ownDartInputs: const [
            'native_add/lib/native_add.dart',
            'native_add/lib/src/flag.dart',
            'native_add/hook/unused.dart',
          ],
          declaredDependencies: [
            // Uri.file omits the trailing slash; isDirectory classifies it.
            Uri.file('/exec/_main/native_add/lib'),
          ],
          execRoot: '/exec/_main',
          isDirectory: (path) => path == '/exec/_main/native_add/lib',
          context: _posix,
        ),
        ['native_add/hook/unused.dart'],
      );
      expect(
        unusedBuildHookInputs(
          ownDartInputs: const [
            'native_add/lib/native_add.dart',
            'native_add/lib/src/flag.dart',
            'native_add/tool/other.dart',
          ],
          declaredDependencies: [Uri.parse('lib')],
          execRoot: '/exec/_main',
          packageRoot: '/exec/_main/native_add',
          isDirectory: (path) => path == '/exec/_main/native_add/lib',
          context: _posix,
        ),
        ['native_add/tool/other.dart'],
      );
      expect(
        unusedBuildHookInputs(
          ownDartInputs: const [
            'native_add/lib/native_add.dart',
            'native_add/lib/src/flag.dart',
          ],
          declaredDependencies: [
            Uri.file(r'C:\exec\_main\native_add\lib', windows: true),
          ],
          execRoot: r'C:\exec\_main',
          isDirectory: (path) => path == r'C:\exec\_main\native_add\lib',
          context: _windows,
        ),
        isEmpty,
      );
    });

    test(
      'matches symlink-resolved dependency URIs against execroot inputs',
      () {
        final symlinks = <String, String>{
          '/exec/_main/native_add/lib/src/flag.dart':
              '/repo/native_add/lib/src/flag.dart',
        };
        expect(
          unusedBuildHookInputs(
            ownDartInputs: const [
              'native_add/lib/native_add.dart',
              'native_add/lib/src/flag.dart',
            ],
            declaredDependencies: [
              Uri.file('/repo/native_add/lib/src/flag.dart'),
            ],
            execRoot: '/exec/_main',
            resolveSymlinks: (path) => symlinks[path],
            context: _posix,
          ),
          ['native_add/lib/native_add.dart'],
        );
      },
    );

    test(
      'matches relative dependency URIs against packageRoot or execRoot',
      () {
        expect(
          unusedBuildHookInputs(
            ownDartInputs: const [
              'native_add/lib/native_add.dart',
              'native_add/lib/src/flag.dart',
            ],
            declaredDependencies: [Uri.parse('lib/src/flag.dart')],
            execRoot: '/exec/_main',
            packageRoot: '/exec/_main/native_add',
            context: _posix,
          ),
          ['native_add/lib/native_add.dart'],
        );
      },
    );

    test('normalizes Windows paths and drive-letter case', () {
      expect(
        unusedBuildHookInputs(
          ownDartInputs: const [
            'native_add/lib/native_add.dart',
            'native_add/lib/src/flag.dart',
          ],
          declaredDependencies: [
            Uri.file(
              r'c:\exec\_main\native_add\lib\src\flag.dart',
              windows: true,
            ),
          ],
          execRoot: r'C:\exec\_main',
          context: _windows,
        ),
        ['native_add/lib/native_add.dart'],
      );
    });
  });
}
