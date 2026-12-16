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
