import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:analyzer/dart/analysis/analysis_context.dart';
import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/diagnostic/diagnostic.dart' show Severity;
import 'package:analyzer/file_system/file_system.dart' as fs;
import 'package:analyzer/file_system/memory_file_system.dart';
import 'package:analyzer/file_system/overlay_file_system.dart';
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:analyzer/source/source.dart';
import 'package:analyzer/src/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/src/dart/analysis/driver.dart';
import 'package:analyzer/src/source/package_map_resolver.dart'
    show PackageMapUriResolver;
import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'analysis_baseline.dart' show AnalysisBaseline, BaselineException;
import 'analysis_cache.dart' show AnalysisCache, AnalyzeShortDir;
import 'analysis_model.dart' show AnalysisFinding, AnalyzerArgs;
import 'analyzer_summary.dart'
    show
        BoundedResourceProvider,
        SummaryByteCache,
        SummaryCachingResourceProvider,
        SymlinkResolutionCache,
        buildSummaryPackageConfig,
        closureUnusedLines,
        disposeContextCollection,
        disposedContextCollectionsCount,
        expandClosureFiles,
        inferSummarizeRoot,
        isPartFile,
        layOutSummary,
        onContextCollectionDisposed,
        onResolveDirectoryLinks,
        packageRootUri,
        reanchorThroughSymlink,
        remapRequestPaths,
        reportAnalyzeFindings,
        resolveProjectSource,
        runCachedRequest,
        runSingleRequest,
        summaryIdentityKey,
        timingSubject;
import 'analyzer_summary_lints.dart' show registerAllLintRules;
import 'analyzer_summary_test_support.dart'
    show
        defineDisposeTearDownTests,
        defineSummaryByteCacheTests,
        defineSummaryDigestTests,
        defineSummaryTripleQuotedImportGuardTest,
        defineSummaryUnusedInputsTests;

void main() {
  group('packageRootUri', () {
    final windows = p.Context(
      style: p.Style.windows,
      current: r'D:\a\_temp\ob\execroot\_main',
    );

    test('on Windows, a slash root against a backslash config directory', () {
      // What the action passes: Bazel's `/` for the root, the platform's `\`
      // for the directory of `--packages` once it is normalized.
      final String configDir = windows.dirname(
        windows.normalize('bazel-out/x64/bin/lib/t.sstg/t.package_config.json'),
      );
      expect(
        packageRootUri(
          'bazel-out/x64/bin/lib/t.sstg/r.summary_root/_deps/dio',
          configDir,
          context: windows,
        ),
        'r.summary_root/_deps/dio',
      );
      expect(
        packageRootUri(
          'bazel-out/x64/bin/lib/t.sstg/r.summary_root',
          configDir,
          context: windows,
        ),
        'r.summary_root',
      );
    });

    test('a root above the config directory climbs with `..` and `/`', () {
      expect(
        packageRootUri(
          'bazel-out/x64/bin/lib',
          r'bazel-out\x64\bin\lib\s',
          context: windows,
        ),
        '..',
      );
      expect(packageRootUri('.', r'bazel-out\x64', context: windows), '../..');
    });

    test('on Windows, a root no relative path reaches is a file URI', () {
      // Another drive: `relative` can only return the root absolute.
      expect(
        packageRootUri(r'D:\a\_temp\pkg', r'C:\Users\x\cfg', context: windows),
        'file:///D:/a/_temp/pkg',
      );
    });

    test('on this platform it is the posix relative path', () {
      expect(packageRootUri('/a/b/c', '/a/b'), 'c');
      expect(packageRootUri('/a', '/a/b'), '..');
    });
  });

  late Directory tempDir;

  setUp(() {
    tempDir = Directory(
      Directory.systemTemp
          .createTempSync('analyzer_summary_test_')
          .resolveSymbolicLinksSync(),
    );
  });

  tearDown(() {
    tempDir.deleteSync(recursive: true);
  });

  group('expandClosureFiles', () {
    test('round trips closure file arguments', () {
      final closure = File('${tempDir.path}/a.closure')
        ..writeAsStringSync(
          '--summary\n'
          '/deps/a.sum\n'
          '--package-record\n'
          'dep\tpkg/dep\t3.11\n',
        );
      final List<String> args = [
        'summarize',
        '--closure-file',
        closure.path,
        '--out',
        'out.sum',
      ];
      expect(expandClosureFiles(args), [
        ...args,
        '--summary',
        '/deps/a.sum',
        '--package-record',
        'dep\tpkg/dep\t3.11',
      ]);
    });

    test('leaves arguments unchanged for an empty closure', () {
      final closure = File('${tempDir.path}/empty.closure')
        ..writeAsStringSync('');
      final List<String> args = ['analyze', '--closure-file', closure.path];
      expect(expandClosureFiles(args), args);
    });

    test('resolves generated paths under a mapped closure root', () {
      final closure = File('${tempDir.path}/mapped.closure')
        ..writeAsStringSync(
          '--summary\n'
          'bazel-out/k8-fastbuild/bin/dep.sum\n',
        );
      final List<String> args = [
        'analyze',
        '--closure-file',
        closure.path,
        '--closure-root',
        'bazel-out/bin',
      ];
      expect(expandClosureFiles(args), [
        ...args,
        '--summary',
        'bazel-out/bin/dep.sum',
      ]);
    });

    test('keeps generated paths under an unmapped closure root', () {
      final closure = File('${tempDir.path}/unmapped.closure')
        ..writeAsStringSync(
          '--summary\n'
          'bazel-out/k8-fastbuild-ST-abc/bin/dep.sum\n',
        );
      final List<String> args = [
        'analyze',
        '--closure-file',
        closure.path,
        '--closure-root',
        'bazel-out/k8-fastbuild/bin',
      ];
      expect(expandClosureFiles(args), [
        ...args,
        '--summary',
        'bazel-out/k8-fastbuild-ST-abc/bin/dep.sum',
      ]);
    });

    test('throws for a missing closure file', () {
      expect(
        () => expandClosureFiles([
          'analyze',
          '--closure-file',
          '${tempDir.path}/missing.closure',
        ]),
        throwsA(isA<FileSystemException>()),
      );
    });
  });

  group('closureUnusedLines', () {
    test('names closure and layout closure files', () {
      final args = AnalyzerArgs.parse([
        '--closure-file',
        'a.analyze.closure',
        '--layout-closure',
        'a.closure.layout',
      ]);
      expect(closureUnusedLines(args), 'a.analyze.closure\na.closure.layout\n');
    });

    test('names none when a dependency is laid out as source', () {
      final args = AnalyzerArgs.parse([
        '--closure-file',
        'a.summary.closure',
        '--dep-source',
        'src/lib/dep.dart',
      ]);
      expect(closureUnusedLines(args), '');
      expect(
        closureUnusedLines(
          AnalyzerArgs.parse([
            '--closure-file',
            'a.summary.closure',
            '--dep-dir',
            'src/lib/dep',
          ]),
        ),
        '',
      );
    });
  });

  group('BoundedResourceProvider', () {
    test('stops upward folder walks at primaryRoot and blocks ancestor probes without statting disk', () {
      final ancestor1 = Directory(p.join(tempDir.path, 'ancestor1'))
        ..createSync();
      final ancestor2 = Directory(p.join(ancestor1.path, 'ancestor2'))
        ..createSync();
      final project = Directory(p.join(ancestor2.path, 'project'))
        ..createSync();
      final srcDir = Directory(p.join(project.path, 'src', 'lib'))
        ..createSync(recursive: true);

      // Plant poison config/workspace files in ancestor directories.
      final poisonOptions = File(
        p.join(ancestor2.path, 'analysis_options.yaml'),
      )..writeAsStringSync('analyzer:\n  exclude:\n    - "**"\n');
      final poisonPubspec = File(p.join(ancestor1.path, 'pubspec.yaml'))
        ..writeAsStringSync('name: poison_pkg\n');
      final poisonWorkspace = File(p.join(ancestor1.path, 'WORKSPACE'))
        ..writeAsStringSync('');
      final poisonBuildGn = File(p.join(ancestor2.path, 'BUILD.gn'))
        ..writeAsStringSync('');
      final poisonDartTool = Directory(p.join(ancestor2.path, '.dart_tool'))
        ..createSync();
      final poisonPkgConfig = File(
        p.join(poisonDartTool.path, 'package_config.json'),
      )..writeAsStringSync('{"configVersion": 2, "packages": []}');

      final projectOptions = File(p.join(project.path, 'analysis_options.yaml'))
        ..writeAsStringSync('linter:\n  rules: []\n');
      final srcFile = File(p.join(srcDir.path, 'a.dart'))
        ..writeAsStringSync('int x = 1;\n');

      final recorder = RecordingResourceProvider(
        PhysicalResourceProvider.INSTANCE,
      );
      final bounded = BoundedResourceProvider(
        recorder,
        primaryRoot: project.path,
        boundaryRoots: {project.path},
        allowedFiles: {srcFile.path, projectOptions.path},
        blockAnalysisOptions: false,
      );

      // Walking upward from srcFile via `.parent` / `isRoot` must stop at `project`.
      final visitedFolders = <String>[];
      fs.Folder current = bounded.getFile(srcFile.path).parent;
      while (true) {
        visitedFolders.add(p.normalize(p.absolute(current.path)));
        if (current.isRoot) break;
        current = current.parent;
      }
      expect(visitedFolders, [
        p.normalize(p.absolute(srcDir.path)),
        p.normalize(p.absolute(p.join(project.path, 'src'))),
        p.normalize(p.absolute(project.path)),
      ]);
      expect(
        visitedFolders,
        isNot(contains(p.normalize(p.absolute(ancestor2.path)))),
      );
      expect(
        visitedFolders,
        isNot(contains(p.normalize(p.absolute(ancestor1.path)))),
      );

      // Directly probing poison ancestor files returns false in memory and
      // never reaches the underlying recording provider.
      recorder.checkedPaths.clear();
      expect(bounded.getFile(poisonOptions.path).exists, isFalse);
      expect(bounded.getFile(poisonPubspec.path).exists, isFalse);
      expect(bounded.getFile(poisonWorkspace.path).exists, isFalse);
      expect(bounded.getFile(poisonBuildGn.path).exists, isFalse);
      expect(bounded.getFile(poisonPkgConfig.path).exists, isFalse);
      expect(bounded.getFolder(poisonDartTool.path).exists, isFalse);
      expect(
        recorder.checkedPaths,
        isEmpty,
        reason: 'blocked ancestor paths must not trigger physical stat calls',
      );

      // Staged project's own analysis_options.yaml is allowed in analyze mode.
      expect(bounded.getFile(projectOptions.path).exists, isTrue);

      // In summarize mode (`blockAnalysisOptions: true`), even an
      // analysis_options.yaml or pubspec.yaml inside primaryRoot is blocked.
      final projectPubspec = File(p.join(project.path, 'pubspec.yaml'))
        ..writeAsStringSync('name: project_pkg\n');
      final unlistedFile = File(p.join(srcDir.path, 'unlisted.dart'))
        ..writeAsStringSync('int unlisted = 2;\n');
      final summarizeBounded = BoundedResourceProvider(
        recorder,
        primaryRoot: project.path,
        boundaryRoots: {project.path},
        allowedFiles: {srcFile.path},
        restrictedRoot: srcDir.path,
        allowedUnderRestrictedRoot: {srcFile.path},
        blockAnalysisOptions: true,
      );
      recorder.checkedPaths.clear();
      expect(summarizeBounded.getFile(projectOptions.path).exists, isFalse);
      expect(summarizeBounded.getFile(projectPubspec.path).exists, isFalse);
      expect(summarizeBounded.getFile(unlistedFile.path).exists, isFalse);
      expect(recorder.checkedPaths, isEmpty);
      expect(summarizeBounded.getFile(srcFile.path).exists, isTrue);
      final List<String> childrenPaths = [
        for (final c in summarizeBounded.getFolder(srcDir.path).getChildren())
          p.normalize(p.absolute(c.path)),
      ];
      expect(childrenPaths, [p.normalize(p.absolute(srcFile.path))]);
    });

    test('canonicalizes slash-separated relative paths under p.windows so PackageMapUriResolver matches nested lib/ sources', () {
      final winCtx = p.Context(
        style: p.Style.windows,
        current: r'D:\_bazel\execroot\_main',
      );
      final memory = MemoryResourceProvider(context: winCtx);

      // Reproduce the three Windows nested-lib failure shapes:
      // 1. //dart/tests/analyze_aspect_fixture/nested:nested -> lib/loud/loud.dart
      // 2. e2e/dart_test_pkg //:sib_b -> lib/sib/b.dart
      // 3. e2e/ext_exemplar //go_router/_go_router_stub:go_router_stub -> lib/src/route_data.dart
      final cases = <({String pkg, String stageRel, String libSubpath})>[
        (
          pkg: 'nested',
          stageRel: 'bazel-out/x64_windows-fastbuild/bin/dart/tests/analyze_aspect_fixture/nested/_nested.analyze',
          libSubpath: 'loud/loud.dart',
        ),
        (
          pkg: 'dart_test_pkg',
          stageRel: 'bazel-out/x64_windows-fastbuild/bin/_sib_b.analyze',
          libSubpath: 'sib/b.dart',
        ),
        (
          pkg: 'go_router_stub',
          stageRel: 'bazel-out/x64_windows-fastbuild/bin/go_router/_go_router_stub/_go_router_stub.analyze',
          libSubpath: 'src/route_data.dart',
        ),
      ];

      for (final c in cases) {
        final String projectDir = winCtx.normalize(winCtx.absolute(c.stageRel));
        final srcArg = '${c.stageRel}/src/lib/${c.libSubpath}';
        final String resolvedSource = resolveProjectSource(
          projectDir,
          srcArg,
          pathContext: winCtx,
        );
        final String resolvedRelSource = resolveProjectSource(
          projectDir,
          'src/lib/${c.libSubpath}',
          pathContext: winCtx,
        );
        expect(resolvedRelSource, resolvedSource);
        expect(
          resolvedSource,
          isNot(contains('/')),
          reason: 'resolved Windows source path must use only backslashes',
        );

        memory.newFile(resolvedSource, 'class C {}\n');

        final String libDir = winCtx.join(projectDir, 'src', 'lib');
        final String summarizeRoot = inferSummarizeRoot(
          [resolvedSource],
          ['package:${c.pkg}/${c.libSubpath}'],
          pathContext: winCtx,
        );
        expect(summarizeRoot, libDir);

        final bounded = BoundedResourceProvider(
          memory,
          primaryRoot: projectDir,
          boundaryRoots: {projectDir},
          allowedFiles: {resolvedSource},
          restrictedRoot: libDir,
          allowedUnderRestrictedRoot: {resolvedSource},
          blockAnalysisOptions: false,
        );

        final fs.Folder libFolder = bounded.getFolder(libDir);
        // PackageMapUriResolver joins URI segments with '/' and passes the
        // slash-separated subpath (e.g. 'loud/loud.dart') to getFile().
        final fs.File viaGetFile = libFolder.getFile(c.libSubpath);
        final fs.Resource viaGetChild = libFolder.getChild(c.libSubpath);
        final String parentRel = c.libSubpath.split('/').first;
        final fs.Folder viaGetFolder = libFolder.getFolder(
          '$parentRel/nested_dir',
        );

        expect(viaGetFile.path, resolvedSource);
        expect(viaGetFile.exists, isTrue);
        expect(viaGetChild.path, resolvedSource);
        expect(viaGetFolder.path, isNot(contains('/')));

        final resolver = PackageMapUriResolver(bounded, {c.pkg: libFolder});
        final Uri pkgUri = Uri.parse('package:${c.pkg}/${c.libSubpath}');
        final Source? resolvedUriSource = resolver.resolveAbsolute(pkgUri);
        expect(resolvedUriSource, isNotNull);
        expect(
          resolvedUriSource!.fullName,
          resolvedSource,
          reason: 'PackageMapUriResolver source fullName must match resolvedSource so driver.getErrors does not return NotPathOfUriResult',
        );
        expect(
          resolver.pathToUri(resolvedSource),
          pkgUri,
          reason: 'pathToUri round-trip must recover the package: URI',
        );
      }
    });

    test('blocks restricted-root boundary and prefix edge cases even when listed in allowedFiles across POSIX and Windows contexts', () {
      final posixCtx = p.Context(style: p.Style.posix, current: '/work/proj');
      final posixMem = MemoryResourceProvider(context: posixCtx);
      posixMem.newFile('/tmp/restrict/secret.sum', 'secret');
      posixMem.newFile('/tmp/restrict/allowed.dart', 'int a = 1;');
      posixMem.newFile('/tmp/restricted/dep.sum', 'ok');
      posixMem.newFile('/tmp/restrict_2/dep.sum', 'ok2');

      final posixBounded = BoundedResourceProvider(
        posixMem,
        primaryRoot: '/work/proj',
        boundaryRoots: {'/work/proj'},
        allowedFiles: {
          '/tmp/restrict/secret.sum',
          '/tmp/restrict/allowed.dart',
          '/tmp/restricted/dep.sum',
          '/tmp/restrict_2/dep.sum',
        },
        restrictedRoot: '/tmp/restrict',
        allowedUnderRestrictedRoot: {'/tmp/restrict/allowed.dart'},
      );

      expect(posixBounded.isBlockedPath('/tmp/restrict/secret.sum'), isTrue);
      expect(posixBounded.getFile('/tmp/restrict/secret.sum').exists, isFalse);
      expect(
        () =>
            posixBounded.getFile('/tmp/restrict/secret.sum').readAsBytesSync(),
        throwsA(isA<fs.FileSystemException>()),
      );
      expect(posixBounded.isBlockedPath('/tmp/restrict/allowed.dart'), isFalse);
      expect(posixBounded.getFile('/tmp/restrict/allowed.dart').exists, isTrue);
      expect(posixBounded.isBlockedPath('/tmp/restricted/dep.sum'), isFalse);
      expect(posixBounded.getFile('/tmp/restricted/dep.sum').exists, isTrue);
      expect(posixBounded.isBlockedPath('/tmp/restrict_2/dep.sum'), isFalse);
      expect(posixBounded.getFile('/tmp/restrict_2/dep.sum').exists, isTrue);

      // Root `'/'` as a restricted root blocks everything outside allowedUnderRestrictedRoot.
      final rootMem = MemoryResourceProvider(context: posixCtx);
      rootMem.newFile('/secret.sum', 'secret');
      rootMem.newFile('/allowed.dart', 'int ok = 1;');
      final rootBounded = BoundedResourceProvider(
        rootMem,
        primaryRoot: '/work/proj',
        boundaryRoots: {'/work/proj'},
        allowedFiles: {'/secret.sum', '/allowed.dart'},
        restrictedRoot: '/',
        allowedUnderRestrictedRoot: {'/allowed.dart'},
      );
      expect(rootBounded.isBlockedPath('/secret.sum'), isTrue);
      expect(rootBounded.isBlockedPath('/allowed.dart'), isFalse);

      // Windows context preserves case-insensitive isWithin and backslash boundaries.
      final winCtx = p.Context(
        style: p.Style.windows,
        current: r'D:\work\proj',
      );
      final winMem = MemoryResourceProvider(context: winCtx);
      winMem.newFile(r'C:\restrict\secret.sum', 'secret');
      winMem.newFile(r'C:\restrict\allowed.dart', 'int a = 1;');
      winMem.newFile(r'C:\restricted\dep.sum', 'ok');

      final winBounded = BoundedResourceProvider(
        winMem,
        primaryRoot: r'D:\work\proj',
        boundaryRoots: {r'D:\work\proj'},
        allowedFiles: {
          r'C:\restrict\secret.sum',
          r'c:\restrict\case.sum',
          r'C:\restrict\allowed.dart',
          r'C:\restricted\dep.sum',
        },
        restrictedRoot: r'C:\restrict',
        allowedUnderRestrictedRoot: {r'C:\restrict\allowed.dart'},
      );

      expect(winBounded.isBlockedPath(r'C:\restrict\secret.sum'), isTrue);
      expect(winBounded.isBlockedPath(r'c:\restrict\case.sum'), isTrue);
      expect(winBounded.getFile(r'C:\restrict\secret.sum').exists, isFalse);
      expect(
        () => winBounded.getFile(r'C:\restrict\secret.sum').readAsBytesSync(),
        throwsA(isA<fs.FileSystemException>()),
      );
      expect(winBounded.isBlockedPath(r'C:\restrict\allowed.dart'), isFalse);
      expect(winBounded.isBlockedPath(r'C:\restricted\dep.sum'), isFalse);
      expect(winBounded.getFile(r'C:\restricted\dep.sum').exists, isTrue);
    });

    test('pre-reading summaries does not bypass restrictedRoot when a summary path sits under src/', () async {
      final Directory sdkDir = File(Platform.resolvedExecutable).parent.parent;
      final String caseDir = Directory(
        p.join(tempDir.path, 'restricted_summary_case'),
      ).path;
      Directory(caseDir).createSync(recursive: true);

      final sdkSummary = File(p.join(caseDir, 'sdk.sum'));
      expect(
        await runSingleRequest(
          ['sdk', '--sdk', sdkDir.path, '--out', sdkSummary.path],
          outSink: StringBuffer(),
          errSink: StringBuffer(),
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
      );

      final depDir = Directory(p.join(caseDir, 'dep'))..createSync();
      final depSrc = File(p.join(depDir.path, 'lib', 'dep.dart'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('int depVal() => 1;\n');
      final depPkg =
          File(p.join(depDir.path, '.dart_tool', 'package_config.json'))
            ..parent.createSync(recursive: true)
            ..writeAsStringSync(
              jsonEncode({
                'configVersion': 2,
                'packages': [
                  {
                    'name': 'dep',
                    'rootUri': p.toUri(depDir.path).toString(),
                    'packageUri': 'lib/',
                    'languageVersion': '3.0',
                  },
                ],
              }),
            );
      final depSummary = File(p.join(caseDir, 'dep.sum'));
      expect(
        await runSingleRequest(
          [
            'summarize',
            '--sdk',
            sdkDir.path,
            '--sdk-summary',
            sdkSummary.path,
            '--packages',
            depPkg.path,
            '--source',
            depSrc.path,
            '--uri',
            'package:dep/dep.dart',
            '--out',
            depSummary.path,
          ],
          outSink: StringBuffer(),
          errSink: StringBuffer(),
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
      );

      final projDir = Directory(p.join(caseDir, 'proj'))..createSync();
      final appSrc = File(p.join(projDir.path, 'lib', 'app.dart'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          "import 'package:dep/dep.dart';\nint f() => depVal();\n",
        );
      final projPkg =
          File(p.join(projDir.path, '.dart_tool', 'package_config.json'))
            ..parent.createSync(recursive: true)
            ..writeAsStringSync(
              jsonEncode({
                'configVersion': 2,
                'packages': [
                  {
                    'name': 'proj',
                    'rootUri': p.toUri(projDir.path).toString(),
                    'packageUri': 'lib/',
                    'languageVersion': '3.0',
                  },
                ],
              }),
            );

      // In `summarize`, `inferSummarizeRoot` returns `<proj>/lib`, so
      // `restrictedRoot` is `<proj>/lib/lib` and `allowedUnderRestrictedRoot`
      // contains only `--source`/`--dep-source`. A `--summary` under
      // `<proj>/lib/lib/` must still be blocked even though `allowedFiles`
      // includes `--summary` paths.
      final secretSummary =
          File(p.join(projDir.path, 'lib', 'lib', 'secret.sum'))
            ..parent.createSync(recursive: true)
            ..writeAsBytesSync(depSummary.readAsBytesSync());
      await expectLater(
        () => runSingleRequest(
          [
            'summarize',
            '--sdk',
            sdkDir.path,
            '--sdk-summary',
            sdkSummary.path,
            '--packages',
            projPkg.path,
            '--summary',
            secretSummary.path,
            '--source',
            appSrc.path,
            '--uri',
            'package:proj/app.dart',
            '--out',
            p.join(caseDir, 'blocked.sum'),
          ],
          outSink: StringBuffer(),
          errSink: StringBuffer(),
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        throwsA(isA<fs.FileSystemException>()),
      );

      // A summary under `<proj>/lib/lib_extra/` (sibling prefix of
      // `restrictedRoot`) is NOT under `restrictedRoot` and succeeds.
      final siblingSummary =
          File(p.join(projDir.path, 'lib', 'lib_extra', 'dep.sum'))
            ..parent.createSync(recursive: true)
            ..writeAsBytesSync(depSummary.readAsBytesSync());
      final out = StringBuffer();
      final err = StringBuffer();
      final int ok = await runSingleRequest(
        [
          'summarize',
          '--sdk',
          sdkDir.path,
          '--sdk-summary',
          sdkSummary.path,
          '--packages',
          projPkg.path,
          '--summary',
          siblingSummary.path,
          '--source',
          appSrc.path,
          '--uri',
          'package:proj/app.dart',
          '--out',
          p.join(caseDir, 'ok.sum'),
        ],
        outSink: out,
        errSink: err,
        resourceProvider: PhysicalResourceProvider.INSTANCE,
      );
      expect(ok, 0, reason: '$out\n$err');
    });
  });

  defineSummaryByteCacheTests(() => tempDir);
  defineSummaryDigestTests(() => tempDir);
  defineSummaryUnusedInputsTests(() => tempDir);

  group('AnalysisContextCollectionImpl disposal and worker cache eviction', () {
    test('drives several summarize and analyze requests through the same worker cache instance, exercising eviction and context disposal', () async {
      final Directory sdkDir = File(Platform.resolvedExecutable).parent.parent;
      final sdkSummary = File(p.join(tempDir.path, 'sdk.sum'));
      final outSink = StringBuffer();
      final errSink = StringBuffer();

      expect(
        await runSingleRequest(
          ['sdk', '--sdk', sdkDir.path, '--out', sdkSummary.path],
          outSink: outSink,
          errSink: errSink,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
        reason: errSink.toString(),
      );

      final int sdkSumBytes = sdkSummary.lengthSync();
      final disposedRoots = <List<String>>[];
      final void Function(AnalysisContextCollection)? prevHook =
          onContextCollectionDisposed;
      final int beforeCount = disposedContextCollectionsCount;
      onContextCollectionDisposed = (collection) {
        disposedRoots.add([
          for (final ctx in collection.contexts) ctx.contextRoot.root.path,
        ]);
      };
      try {
        // Summarize three packages (pkg_0, pkg_1, pkg_2), then analyze pkg_app
        // against all three summaries through the same SummaryByteCache and
        // SummaryCachingResourceProvider instance.
        final pkgDirs = <Directory>[];
        final sumFiles = <File>[];
        for (var i = 0; i < 3; i++) {
          final pkgDir = Directory(p.join(tempDir.path, 'pkg_$i'))
            ..createSync(recursive: true);
          pkgDirs.add(pkgDir);
          final src = File(p.join(pkgDir.path, 'lib', 'p$i.dart'))
            ..parent.createSync(recursive: true)
            ..writeAsStringSync('class P$i {\n  final int value$i = $i;\n}\n');
          final pkgConfig = File(p.join(pkgDir.path, 'package_config.json'))
            ..writeAsStringSync(
              jsonEncode({
                'configVersion': 2,
                'packages': [
                  {
                    'name': 'pkg_$i',
                    'rootUri': p.toUri(pkgDir.path).toString(),
                    'packageUri': 'lib/',
                    'languageVersion': '3.0',
                  },
                ],
              }),
            );
          final sumFile = File(p.join(tempDir.path, 'pkg_$i.sum'));
          sumFiles.add(sumFile);

          expect(
            await runSingleRequest(
              [
                'summarize',
                '--sdk',
                sdkDir.path,
                '--sdk-summary',
                sdkSummary.path,
                '--packages',
                pkgConfig.path,
                '--source',
                src.path,
                '--uri',
                'package:pkg_$i/p$i.dart',
                '--out',
                sumFile.path,
              ],
              outSink: outSink,
              errSink: errSink,
              resourceProvider: PhysicalResourceProvider.INSTANCE,
            ),
            0,
            reason: errSink.toString(),
          );
          await pumpEventQueue();
        }
        expect(disposedContextCollectionsCount, beforeCount + 3);

        // Size the shared worker cache so it fits sdk.sum plus at most ONE
        // package summary at a time, forcing LRU eviction as requests read
        // pkg_0.sum, pkg_1.sum, and pkg_2.sum.
        final int maxPkgSumBytes = [for (final f in sumFiles) f.lengthSync()]
            .reduce((a, b) => a > b ? a : b);
        final int minPkgSumBytes = [for (final f in sumFiles) f.lengthSync()]
            .reduce((a, b) => a < b ? a : b);
        final int cacheBudget =
            sdkSumBytes + maxPkgSumBytes + (minPkgSumBytes ~/ 2);
        final workerCache = SummaryByteCache(maxCacheBytes: cacheBudget);
        final workerProvider = SummaryCachingResourceProvider(
          PhysicalResourceProvider.INSTANCE,
          workerCache,
        );

        // Drive two sequential analyze requests through the same workerProvider.
        for (var reqIdx = 0; reqIdx < 2; reqIdx++) {
          final appDir = Directory(p.join(tempDir.path, 'pkg_app_$reqIdx'))
            ..createSync(recursive: true);
          final srcApp = File(p.join(appDir.path, 'lib', 'app.dart'))
            ..parent.createSync(recursive: true)
            ..writeAsStringSync(
              "import 'package:pkg_0/p0.dart';\n"
              "import 'package:pkg_1/p1.dart';\n"
              "import 'package:pkg_2/p2.dart';\n"
              'int sumAll(P0 a, P1 b, P2 c) => a.value0 + b.value1 + c.value2;\n',
            );
          File(p.join(appDir.path, '.dart_tool', 'package_config.json'))
            ..parent.createSync(recursive: true)
            ..writeAsStringSync(
              jsonEncode({
                'configVersion': 2,
                'packages': [
                  for (var i = 0; i < 3; i++)
                    {
                      'name': 'pkg_$i',
                      'rootUri': p.toUri(pkgDirs[i].path).toString(),
                      'packageUri': 'lib/',
                      'languageVersion': '3.0',
                    },
                  {
                    'name': 'pkg_app_$reqIdx',
                    'rootUri': p.toUri(appDir.path).toString(),
                    'packageUri': 'lib/',
                    'languageVersion': '3.0',
                  },
                ],
              }),
            );

          workerCache.beginRequest({
            sdkSummary.path: Uint8List.fromList([10]),
            for (var i = 0; i < 3; i++)
              sumFiles[i].path: Uint8List.fromList([20 + i]),
          });
          expect(
            await runSingleRequest(
              [
                'analyze',
                '--sdk',
                sdkDir.path,
                '--sdk-summary',
                sdkSummary.path,
                for (final sum in sumFiles) ...['--summary', sum.path],
                '--project',
                appDir.path,
                '--source',
                srcApp.path,
                '--stamp',
                p.join(tempDir.path, 'pkg_app_$reqIdx.analyzed'),
              ],
              outSink: outSink,
              errSink: errSink,
              resourceProvider: workerProvider,
            ),
            0,
            reason: '${outSink.toString()}\n${errSink.toString()}',
          );
          await pumpEventQueue();
          expect(
            workerCache.totalBytes,
            lessThanOrEqualTo(cacheBudget),
            reason: 'SummaryByteCache must stay within maxCacheBytes after eviction',
          );
          // 4 summaries were read (sdk.sum + 3 pkg summaries), but budget only
          // fits at most 2 of them at once.
          expect(workerCache.entryCount, lessThanOrEqualTo(2));
        }

        expect(disposedContextCollectionsCount, beforeCount + 5);
        expect(disposedRoots.length, 5);
      } finally {
        onContextCollectionDisposed = prevHook;
      }
    });

    defineDisposeTearDownTests();

    test('disposeContextCollection accepts any AnalysisContextCollection and announces its release', () async {
      final collection = _DisposeTrackingCollection();
      final released = <AnalysisContextCollection>[];
      final void Function(AnalysisContextCollection)? prevHook =
          onContextCollectionDisposed;
      final int beforeCount = disposedContextCollectionsCount;
      onContextCollectionDisposed = released.add;
      try {
        await disposeContextCollection(collection);
        expect(collection.disposed, isTrue);
        expect(released, [same(collection)]);
        expect(disposedContextCollectionsCount, beforeCount + 1);
      } finally {
        onContextCollectionDisposed = prevHook;
      }
    });

    test('handles symlinked staging roots for nested lib/ sources and fails closed with result type on NotPathOfUriResult', () async {
      final Directory sdkDir = File(Platform.resolvedExecutable).parent.parent;
      final realBase = Directory(p.join(tempDir.path, 'real_execroot'))
        ..createSync(recursive: true);
      final symlinkBase = Link(p.join(tempDir.path, 'symlink_execroot'))
        ..createSync(realBase.path);

      final sdkSummary = File(p.join(symlinkBase.path, 'sdk.sum'));
      final outSink = StringBuffer();
      final errSink = StringBuffer();

      expect(
        await runSingleRequest(
          ['sdk', '--sdk', sdkDir.path, '--out', sdkSummary.path],
          outSink: outSink,
          errSink: errSink,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
        reason: errSink.toString(),
      );

      // Build a staged nested package through the symlinked execroot path.
      final realLibFile = File(
        p.join(realBase.path, 'workspace', 'lib', 'loud', 'loud.dart'),
      )..parent.createSync(recursive: true);
      realLibFile.writeAsStringSync('int loudValue() => 42;\n');

      final stageAnalyze = Directory(
        p.join(symlinkBase.path, 'bazel-out', '_nested.analyze'),
      );
      final stagedLibFile = Link(
        p.join(stageAnalyze.path, 'src', 'lib', 'loud', 'loud.dart'),
      )..parent.createSync(recursive: true);
      stagedLibFile.createSync(realLibFile.path);

      File(p.join(stageAnalyze.path, '.dart_tool', 'package_config.json'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({
            'configVersion': 2,
            'packages': [
              {
                'name': 'nested',
                'rootUri': '../src',
                'packageUri': 'lib/',
                'languageVersion': '3.0',
              },
            ],
          }),
        );

      final nestedSummary = File(p.join(symlinkBase.path, 'nested.sum'));
      expect(
        await runSingleRequest(
          [
            'summarize',
            '--sdk',
            sdkDir.path,
            '--sdk-summary',
            sdkSummary.path,
            '--packages',
            p.join(stageAnalyze.path, '.dart_tool', 'package_config.json'),
            '--source',
            stagedLibFile.path,
            '--uri',
            'package:nested/loud/loud.dart',
            '--out',
            nestedSummary.path,
          ],
          outSink: outSink,
          errSink: errSink,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
        reason: errSink.toString(),
      );

      // Analyze the staged nested package cleanly through the symlinked root.
      final cleanStamp = File(p.join(symlinkBase.path, 'nested.analyzed'));
      outSink.clear();
      errSink.clear();
      expect(
        await runSingleRequest(
          [
            'analyze',
            '--sdk',
            sdkDir.path,
            '--sdk-summary',
            sdkSummary.path,
            '--project',
            stageAnalyze.path,
            '--source',
            stagedLibFile.path,
            '--stamp',
            cleanStamp.path,
          ],
          outSink: outSink,
          errSink: errSink,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
        reason: '${outSink.toString()}\n${errSink.toString()}',
      );
      expect(cleanStamp.existsSync(), isTrue);

      // Now pass nested.sum as an input `--summary` while ALSO analyzing the
      // same package's `src/lib/loud/loud.dart`: InSummaryUriResolver claims
      // `package:nested/loud/loud.dart`, causing `driver.getErrors` to return
      // `NotPathOfUriResult`. Verify `analyze` fails closed and includes the
      // result runtimeType in the error message.
      final failStamp = File(p.join(symlinkBase.path, 'nested_fail.analyzed'));
      outSink.clear();
      errSink.clear();
      expect(
        await runSingleRequest(
          [
            'analyze',
            '--sdk',
            sdkDir.path,
            '--sdk-summary',
            sdkSummary.path,
            '--summary',
            nestedSummary.path,
            '--project',
            stageAnalyze.path,
            '--source',
            stagedLibFile.path,
            '--stamp',
            failStamp.path,
          ],
          outSink: outSink,
          errSink: errSink,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        1,
      );
      expect(failStamp.existsSync(), isFalse);
      expect(errSink.toString(), contains('analyzer_summary: cannot analyze '));
      expect(errSink.toString(), contains('(NotPathOfUriResult)'));

      // Verify a staged test/executable project without `src/lib/` on disk
      // resolves relative `../lib/...` imports and exports against the
      // dependency summary (`nested.sum`), and still reports `uri_does_not_exist`
      // for a nonexistent relative `../lib/...` target.
      final stageTestAnalyze = Directory(
        p.join(symlinkBase.path, 'bazel-out', '_nested_test.analyze'),
      );
      File(p.join(stageTestAnalyze.path, '.dart_tool', 'package_config.json'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({
            'configVersion': 2,
            'packages': [
              {
                'name': 'nested',
                'rootUri': '../src',
                'packageUri': 'lib/',
                'languageVersion': '3.0',
              },
            ],
          }),
        );
      final stagedTestFile = File(
        p.join(stageTestAnalyze.path, 'src', 'test', 'loud_test.dart'),
      )..parent.createSync(recursive: true);
      stagedTestFile.writeAsStringSync('''
import '../lib/loud/loud.dart';
export '../lib/loud/loud.dart';

int checkLoud() => loudValue();
''');
      final relImportStamp = File(
        p.join(symlinkBase.path, 'nested_rel_import.analyzed'),
      );
      outSink.clear();
      errSink.clear();
      expect(
        await runSingleRequest(
          [
            'analyze',
            '--sdk',
            sdkDir.path,
            '--sdk-summary',
            sdkSummary.path,
            '--summary',
            nestedSummary.path,
            '--project',
            stageTestAnalyze.path,
            '--source',
            stagedTestFile.path,
            '--stamp',
            relImportStamp.path,
          ],
          outSink: outSink,
          errSink: errSink,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
        reason: '${outSink.toString()}\n${errSink.toString()}',
      );
      expect(relImportStamp.existsSync(), isTrue);

      // A relative import into `../lib/` for a file absent from the summary
      // must still fail with `uri_does_not_exist`.
      stagedTestFile.writeAsStringSync("import '../lib/loud/missing.dart';\n");
      final missingRelStamp = File(
        p.join(symlinkBase.path, 'nested_missing_rel.analyzed'),
      );
      outSink.clear();
      errSink.clear();
      expect(
        await runSingleRequest(
          [
            'analyze',
            '--sdk',
            sdkDir.path,
            '--sdk-summary',
            sdkSummary.path,
            '--summary',
            nestedSummary.path,
            '--project',
            stageTestAnalyze.path,
            '--source',
            stagedTestFile.path,
            '--stamp',
            missingRelStamp.path,
          ],
          outSink: outSink,
          errSink: errSink,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        1,
      );
      expect(missingRelStamp.existsSync(), isFalse);
      expect(outSink.toString(), contains('uri_does_not_exist'));
    });

    defineSummaryTripleQuotedImportGuardTest(() => tempDir);
  });

  _defineSummaryBaselineVerdictTests();
  _defineFatalSeverityTests(() => tempDir);
  _defineProjectLintTests(() => tempDir);
  _defineSummaryPackageConfigTests(() => tempDir);
  _defineSymlinkCacheTests(() => tempDir);
  _defineSummaryIdentityTests();
}

void _defineSummaryIdentityTests() {
  String hex(Uint8List bytes) {
    final buffer = StringBuffer();
    for (final b in bytes) {
      buffer.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  String referenceKey({
    required String cwd,
    required List<String> rawArgs,
    required Map<String, Uint8List> digests,
    required Set<String> sources,
  }) {
    final others = <String>[
      for (final MapEntry<String, Uint8List> e in digests.entries)
        if (!sources.contains(e.key)) '${e.key}\t${hex(e.value)}',
    ]..sort();
    return sha256
        .convert(utf8.encode([cwd, ...rawArgs, '', ...others].join('\u0000')))
        .toString();
  }

  Map<String, Uint8List> reversed(Map<String, Uint8List> digests) =>
      Map.fromEntries(digests.entries.toList().reversed);

  group('summaryIdentityKey', () {
    test('matches from-scratch identity across request sequences', () {
      const cwd = '/work/project';
      const source = '/work/project/lib/a.dart';
      const a = '/work/project/bazel-out/a.sum';
      const b = '/work/project/bazel-out/b.sum';
      const c = '/work/project/bazel-out/c.sum';
      const d = '/work/project/bazel-out/d.sum';
      final digests = <String, Uint8List>{
        source: Uint8List.fromList([1]),
        a: Uint8List.fromList([2, 3]),
        b: Uint8List.fromList([4, 5]),
        c: Uint8List.fromList([6, 7]),
      };
      final changedB = <String, Uint8List>{
        ...digests,
        b: Uint8List.fromList([9, 9]),
      };
      final addedD = <String, Uint8List>{
        ...changedB,
        d: Uint8List.fromList([10, 11]),
      };
      final removedA = <String, Uint8List>{
        for (final MapEntry<String, Uint8List> e in addedD.entries)
          if (e.key != a) e.key: e.value,
      };
      final args = [
        'summarize',
        '--summary',
        a,
        '--summary',
        b,
        '--summary',
        c,
      ];
      final requests =
          <
            ({
              List<String> rawArgs,
              Map<String, Uint8List> digests,
              Set<String> sources,
            })
          >[
            (rawArgs: args, digests: digests, sources: {source}),
            (rawArgs: args, digests: digests, sources: {source}),
            (
              rawArgs: [
                'summarize',
                '--summary',
                c,
                '--summary',
                b,
                '--summary',
                a,
              ],
              digests: reversed(digests),
              sources: {source},
            ),
            (rawArgs: args, digests: changedB, sources: {source}),
            (
              rawArgs: [...args, '--summary', d],
              digests: addedD,
              sources: {source},
            ),
            (
              rawArgs: [
                'summarize',
                '--summary',
                b,
                '--summary',
                c,
                '--summary',
                d,
              ],
              digests: removedA,
              sources: {source},
            ),
            (
              rawArgs: ['summarize', '--summary', b, '--summary', d],
              digests: removedA,
              sources: {source, c},
            ),
            (
              rawArgs: const [],
              digests: reversed(addedD),
              sources: {source, b},
            ),
          ];
      for (final request in requests) {
        final String actual = summaryIdentityKey(
          cwd: cwd,
          rawArgs: request.rawArgs,
          digests: request.digests,
          sources: request.sources,
        );
        final String expected = referenceKey(
          cwd: cwd,
          rawArgs: request.rawArgs,
          digests: request.digests,
          sources: request.sources,
        );
        expect(actual, expected);
      }
    });
  });
}

void _defineSymlinkCacheTests(Directory Function() currentTemp) {
  // Reference uncached implementation matching the original algorithm.
  String? uncachedReanchor(String rootDir, String targetPath) {
    final String resolvedRoot;
    try {
      resolvedRoot = p.normalize(Directory(rootDir).resolveSymbolicLinksSync());
    } on FileSystemException {
      return null;
    }
    if (p.equals(resolvedRoot, targetPath)) {
      return rootDir;
    }
    if (p.isWithin(resolvedRoot, targetPath)) {
      return p.normalize(
        p.join(rootDir, p.relative(targetPath, from: resolvedRoot)),
      );
    }
    String cur = p.dirname(targetPath);
    while (true) {
      try {
        final String resolvedCur = p.normalize(
          Directory(cur).resolveSymbolicLinksSync(),
        );
        if (p.equals(resolvedCur, resolvedRoot)) {
          return p.normalize(
            p.join(rootDir, p.relative(targetPath, from: cur)),
          );
        }
      } on FileSystemException {
        // Keep walking up until an existing ancestor is found or root is reached.
      }
      final String parent = p.dirname(cur);
      if (parent == cur) break;
      cur = parent;
    }
    return null;
  }

  group('reanchorThroughSymlink and per-request symlink cache', () {
    test('matches uncached behavior across symlinked roots, external packages, missing leaves, broken symlinks, and chains/loops', () {
      final base = Directory(p.join(currentTemp().path, 'reanchor_equiv'))
        ..createSync(recursive: true);
      final realProj = Directory(p.join(base.path, 'real_proj'))..createSync();
      final nestedDir = Directory(p.join(realProj.path, 'lib', 'sub'))
        ..createSync(recursive: true);
      final existingFile = File(p.join(nestedDir.path, 'a.dart'))
        ..writeAsStringSync('int a = 1;\n');

      // Symlinked project root and nested alias links.
      final linkRoot = Link(p.join(base.path, 'link_root'))
        ..createSync(realProj.path);
      final aliasRoot = Link(p.join(base.path, 'alias_root'))
        ..createSync(realProj.path);
      final nestedAlias = Link(p.join(base.path, 'deep', 'nested', 'alias'))
        ..parent.createSync(recursive: true)
        ..createSync(realProj.path);

      // Symlink-within-symlink chain (`chain1 -> chain2 -> realProj`) and
      // inner self-link (`realProj/inner -> realProj`) testing nearest match.
      final chain2 = Link(p.join(base.path, 'chain2'))
        ..createSync(realProj.path);
      final chain1 = Link(p.join(base.path, 'chain1'))..createSync(chain2.path);
      Link(p.join(realProj.path, 'inner')).createSync(realProj.path);

      // Symlinked external package directory (not pointing to realProj).
      final realExt = Directory(p.join(base.path, 'real_ext', 'pkg', 'lib'))
        ..createSync(recursive: true);
      File(p.join(realExt.path, 'ext.dart')).writeAsStringSync('int e = 2;\n');
      final linkExt = Link(p.join(base.path, 'link_ext'))
        ..createSync(p.join(base.path, 'real_ext'));

      // Broken symlink and cyclic symlink loop.
      final brokenLink = Link(p.join(base.path, 'broken'))
        ..createSync(p.join(base.path, 'does_not_exist_target'));
      final loopA = Link(p.join(base.path, 'loop_a'));
      final loopB = Link(p.join(base.path, 'loop_b'));
      loopA.createSync(loopB.path);
      loopB.createSync(loopA.path);

      final cache = SymlinkResolutionCache();
      final roots = <String>[
        p.normalize(realProj.path),
        p.normalize(linkRoot.path),
        p.normalize(brokenLink.path),
      ];
      final targets = <String>[
        p.normalize(realProj.path),
        p.normalize(existingFile.path),
        p.normalize(aliasRoot.path),
        p.normalize(p.join(aliasRoot.path, 'lib', 'sub', 'a.dart')),
        p.normalize(p.join(aliasRoot.path, 'lib', 'sub', 'missing.dart')),
        p.normalize(
          p.join(aliasRoot.path, 'missing_dir', 'deep', 'missing.dart'),
        ),
        p.normalize(p.join(nestedAlias.path, 'lib', 'sub', 'a.dart')),
        p.normalize(p.join(chain1.path, 'lib', 'sub', 'a.dart')),
        p.normalize(p.join(chain1.path, 'inner', 'lib', 'sub', 'a.dart')),
        p.normalize(p.join(linkExt.path, 'pkg', 'lib', 'ext.dart')),
        p.normalize(p.join(realExt.path, 'ext.dart')),
        p.normalize(p.join(brokenLink.path, 'sub', 'leaf.dart')),
        p.normalize(p.join(loopA.path, 'sub', 'leaf.dart')),
        '/',
      ];

      for (final root in roots) {
        for (final target in targets) {
          final String? expected = uncachedReanchor(root, target);
          final String? actual = reanchorThroughSymlink(
            root,
            target,
            cache: cache,
          );
          expect(actual, expected, reason: 'root=$root target=$target');
        }
      }

      // Spot-check key expected outputs explicitly.
      expect(
        reanchorThroughSymlink(
          p.normalize(linkRoot.path),
          p.normalize(existingFile.path),
          cache: cache,
        ),
        p.normalize(p.join(linkRoot.path, 'lib', 'sub', 'a.dart')),
      );
      expect(
        reanchorThroughSymlink(
          p.normalize(realProj.path),
          p.normalize(p.join(chain1.path, 'inner', 'lib', 'sub', 'a.dart')),
          cache: cache,
        ),
        p.normalize(p.join(realProj.path, 'lib', 'sub', 'a.dart')),
      );
      expect(
        reanchorThroughSymlink(
          p.normalize(realProj.path),
          p.normalize(p.join(brokenLink.path, 'sub', 'leaf.dart')),
          cache: cache,
        ),
        isNull,
      );
      expect(
        reanchorThroughSymlink(
          p.normalize(realProj.path),
          p.normalize(p.join(loopA.path, 'sub', 'leaf.dart')),
          cache: cache,
        ),
        isNull,
      );
      expect(
        reanchorThroughSymlink(
          p.normalize(realProj.path),
          p.normalize(p.join(linkExt.path, 'pkg', 'lib', 'ext.dart')),
          cache: cache,
        ),
        isNull,
      );
    });

    test(
      'handles Windows separators and case-insensitive ancestor matching',
      () {
        final winCtx = p.Context(
          style: p.Style.windows,
          current: r'D:\execroot\_main',
        );
        final resolvedMap = <String, String?>{
          r'D:\LinkRoot': r'D:\RealRoot',
          r'D:\AliasRoot': r'd:\realroot',
          r'D:\AliasRoot\lib': r'd:\realroot\lib',
          r'D:\Broken\sub': null,
          r'D:\Broken': null,
          r'D:\': r'D:\',
        };
        final resolveCalls = <String, int>{};
        final cache = SymlinkResolutionCache(
          pathContext: winCtx,
          resolveDir: (String dir) {
            resolveCalls[dir] = (resolveCalls[dir] ?? 0) + 1;
            return resolvedMap[dir];
          },
        );

        expect(
          cache.reanchor(
            r'D:\LinkRoot',
            r'D:\AliasRoot\lib\missing_dir\missing.dart',
          ),
          r'D:\LinkRoot\lib\missing_dir\missing.dart',
        );
        expect(
          cache.reanchor(
            r'D:\LinkRoot',
            r'D:\AliasRoot\lib\other_dir\other.dart',
          ),
          r'D:\LinkRoot\lib\other_dir\other.dart',
        );
        expect(
          cache.reanchor(r'D:\LinkRoot', r'D:\Broken\sub\file.dart'),
          isNull,
        );
        expect(resolveCalls[r'D:\LinkRoot'], 1);
        expect(resolveCalls[r'D:\AliasRoot'], 1);
        expect(resolveCalls[r'D:\AliasRoot\lib'], 1);
        expect(resolveCalls[r'D:\Broken'], 1);
      },
    );

    test(
      'deduplicates directory link resolutions within BoundedResourceProvider',
      () {
        final base = Directory(p.join(currentTemp().path, 'dedup_bounded'))
          ..createSync(recursive: true);
        final realProj = Directory(p.join(base.path, 'real_proj'))
          ..createSync();
        final aliasProj = Link(p.join(base.path, 'alias_proj'))
          ..createSync(realProj.path);
        final extDir = Directory(p.join(base.path, 'ext_pkgs', 'pkg_a', 'lib'))
          ..createSync(recursive: true);
        final bounded = BoundedResourceProvider(
          PhysicalResourceProvider.INSTANCE,
          primaryRoot: realProj.path,
          boundaryRoots: {realProj.path},
        );
        final calls = <String, int>{};
        final void Function(String)? prevHook = onResolveDirectoryLinks;
        onResolveDirectoryLinks = (String dir) {
          calls[dir] = (calls[dir] ?? 0) + 1;
        };
        try {
          for (var i = 0; i < 10; i++) {
            final String aliasedFile = p.join(
              aliasProj.path,
              'lib',
              'f$i.dart',
            );
            expect(
              bounded.getFile(aliasedFile).path,
              p.normalize(p.join(realProj.path, 'lib', 'f$i.dart')),
            );
            // Second lookup of the exact same path and an external path in extDir.
            expect(
              bounded.getFile(aliasedFile).path,
              p.normalize(p.join(realProj.path, 'lib', 'f$i.dart')),
            );
            final String extFile = p.join(extDir.path, 'e$i.dart');
            expect(bounded.getFile(extFile).path, p.normalize(extFile));
          }
          expect(calls[p.normalize(realProj.path)], 1);
          expect(calls[p.normalize(extDir.path)], 1);
        } finally {
          onResolveDirectoryLinks = prevHook;
        }
      },
    );

    test('deduplicates within summarize/analyze requests, preserves outputs, and resets across requests when symlinks change', () async {
      final Directory sdkDir = File(Platform.resolvedExecutable).parent.parent;
      final base = Directory(p.join(currentTemp().path, 'req_lifecycle'))
        ..createSync(recursive: true);
      final sdkSummary = File(p.join(base.path, 'sdk.sum'));
      final outSink = StringBuffer();
      final errSink = StringBuffer();
      expect(
        await runSingleRequest(
          ['sdk', '--sdk', sdkDir.path, '--out', sdkSummary.path],
          outSink: outSink,
          errSink: errSink,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
        reason: '$errSink',
      );

      // Two projects behind a mutable symlink `active_proj` so we can
      // repoint `active_proj` between requests.
      final projA = Directory(p.join(base.path, 'proj_a'))..createSync();
      File(p.join(projA.path, '.dart_tool', 'package_config.json'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({
            'configVersion': 2,
            'packages': [
              {
                'name': 'demo',
                'rootUri': '../src',
                'packageUri': 'lib/',
                'languageVersion': '3.0',
              },
            ],
          }),
        );
      final srcA1 = File(p.join(projA.path, 'src', 'lib', 'a1.dart'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('int fromA() => 1;\n');
      File(p.join(projA.path, 'src', 'lib', 'a2.dart')).writeAsStringSync(
        "import 'package:demo/a1.dart';\n"
        'int useA() => fromA();\n',
      );

      final projB = Directory(p.join(base.path, 'proj_b'))..createSync();
      File(p.join(projB.path, '.dart_tool', 'package_config.json'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({
            'configVersion': 2,
            'packages': [
              {
                'name': 'demo',
                'rootUri': '../src',
                'packageUri': 'lib/',
                'languageVersion': '3.0',
              },
            ],
          }),
        );
      File(p.join(projB.path, 'src', 'lib', 'a1.dart'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('int fromB() => 2;\n');
      File(p.join(projB.path, 'src', 'lib', 'a2.dart')).writeAsStringSync(
        "import 'package:demo/a1.dart';\n"
        // Undefined function `fromA` in projB -> analyzer error!
        'int useB() => fromA();\n',
      );

      final activeLink = Link(p.join(base.path, 'active_proj'))
        ..createSync(projA.path);
      final String viaActiveA1 = p.join(
        activeLink.path,
        'src',
        'lib',
        'a1.dart',
      );
      final String viaActiveA2 = p.join(
        activeLink.path,
        'src',
        'lib',
        'a2.dart',
      );

      final calls = <String, int>{};
      final void Function(String)? prevHook = onResolveDirectoryLinks;
      onResolveDirectoryLinks = (String dir) {
        calls[dir] = (calls[dir] ?? 0) + 1;
      };
      try {
        // Request 1: summarize via symlinked project root.
        final sumA = File(p.join(base.path, 'a.sum'));
        outSink.clear();
        errSink.clear();
        expect(
          await runSingleRequest(
            [
              'summarize',
              '--sdk',
              sdkDir.path,
              '--sdk-summary',
              sdkSummary.path,
              '--packages',
              p.join(projA.path, '.dart_tool', 'package_config.json'),
              '--source',
              viaActiveA1,
              '--uri',
              'package:demo/a1.dart',
              '--source',
              viaActiveA2,
              '--uri',
              'package:demo/a2.dart',
              '--out',
              sumA.path,
            ],
            outSink: outSink,
            errSink: errSink,
            resourceProvider: PhysicalResourceProvider.INSTANCE,
          ),
          0,
          reason: '$outSink\n$errSink',
        );
        expect(sumA.existsSync(), isTrue);
        // Every directory resolved during Request 1 was resolved at most once.
        for (final MapEntry<String, int> entry in calls.entries) {
          expect(entry.value, 1, reason: 'duplicate resolve for ${entry.key}');
        }

        // Request 2: analyze projA via activeLink (projA -> passes).
        calls.clear();
        final stampA = File(p.join(base.path, 'a.analyzed'));
        outSink.clear();
        errSink.clear();
        expect(
          await runSingleRequest(
            [
              'analyze',
              '--sdk',
              sdkDir.path,
              '--sdk-summary',
              sdkSummary.path,
              '--project',
              projA.path,
              '--source',
              viaActiveA1,
              '--source',
              viaActiveA2,
              '--stamp',
              stampA.path,
            ],
            outSink: outSink,
            errSink: errSink,
            resourceProvider: PhysicalResourceProvider.INSTANCE,
          ),
          0,
          reason: '$outSink\n$errSink',
        );
        expect(stampA.existsSync(), isTrue);
        for (final MapEntry<String, int> entry in calls.entries) {
          expect(entry.value, 1, reason: 'duplicate resolve for ${entry.key}');
        }

        // Repoint `active_proj` from projA to projB between requests.
        activeLink.updateSync(projB.path);

        // Request 3: analyze projB via the exact same `active_proj` symlink
        // spelling. Must NOT reuse Request 2's cached symlink resolution!
        calls.clear();
        final stampB = File(p.join(base.path, 'b.analyzed'));
        outSink.clear();
        errSink.clear();
        expect(
          await runSingleRequest(
            [
              'analyze',
              '--sdk',
              sdkDir.path,
              '--sdk-summary',
              sdkSummary.path,
              '--project',
              projB.path,
              '--source',
              viaActiveA1,
              '--source',
              viaActiveA2,
              '--stamp',
              stampB.path,
            ],
            outSink: outSink,
            errSink: errSink,
            resourceProvider: PhysicalResourceProvider.INSTANCE,
          ),
          1,
          reason: 'repointed symlink to projB must report undefined_function',
        );
        expect(stampB.existsSync(), isFalse);
        expect(outSink.toString(), contains('undefined_function'));
        expect(
          calls[p.normalize(projB.path)],
          1,
          reason: 'new request must resolve projB root fresh',
        );

        // Ensure direct resolveProjectSource outside runSingleRequest also
        // sees the updated symlink target without leaking stale state.
        expect(
          resolveProjectSource(projB.path, viaActiveA1),
          p.normalize(p.join(projB.path, 'src', 'lib', 'a1.dart')),
        );
        expect(
          resolveProjectSource(projA.path, viaActiveA1),
          isNot(p.normalize(srcA1.path)),
        );
      } finally {
        onResolveDirectoryLinks = prevHook;
      }
    });

    test('clears BoundedResourceProvider and kept AnalysisSession caches across requests', () async {
      final base = Directory(p.join(currentTemp().path, 'session_reset'))
        ..createSync(recursive: true);
      final projA = Directory(p.join(base.path, 'proj_a'))..createSync();
      final projB = Directory(p.join(base.path, 'proj_b'))..createSync();
      final alias = Link(p.join(base.path, 'alias'))..createSync(projA.path);

      // When a SymlinkResolutionCache is cleared (as runSingleRequest does
      // between requests), BoundedResourceProvider invalidates its own
      // resolved-path cache as well.
      final symlinkCache = SymlinkResolutionCache();
      final bounded = BoundedResourceProvider(
        PhysicalResourceProvider.INSTANCE,
        primaryRoot: projB.path,
        boundaryRoots: {projB.path},
        symlinkCache: symlinkCache,
      );
      final String probed = p.join(alias.path, 'src', 'lib', 'a.dart');
      expect(bounded.getFile(probed).path, p.normalize(probed));
      alias.updateSync(projB.path);
      // Without clearing, the same request's cache keeps the first answer.
      expect(bounded.getFile(probed).path, p.normalize(probed));
      symlinkCache.clear();
      expect(
        bounded.getFile(probed).path,
        p.normalize(p.join(projB.path, 'src', 'lib', 'a.dart')),
      );

      // Also drive a real kept AnalysisSession across two requests.
      final Directory sdkDir = File(Platform.resolvedExecutable).parent.parent;
      final sdkSummary = File(p.join(base.path, 'sdk.sum'));
      final err = StringBuffer();
      expect(
        await runSingleRequest(
          ['sdk', '--sdk', sdkDir.path, '--out', sdkSummary.path],
          outSink: err,
          errSink: err,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
        reason: '$err',
      );

      final srcA = File(p.join(base.path, 'in', 'a.dart'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('int f() => 1;\n');
      final opts = File(p.join(base.path, 'in', 'analysis_options.yaml'))
        ..writeAsStringSync('linter:\n  rules: []\n');
      final manifest = File(p.join(base.path, 'out', 'app.layout'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          'name\tapp\n'
          'sdk\t${Platform.version.split(' ').first}\n'
          'named\t0\n'
          'pkg\tapp\tpkg/app\t3.0\t\n'
          'file\t${srcA.path}\tpkg/app/lib/a.dart\t\t0\n'
          'file\t${opts.path}\tanalysis_options.yaml\t\t0\n'
          'own\t${srcA.path}\tpkg/app/lib/a.dart\n'
          'options\t${opts.path}\tanalysis_options.yaml\n',
        );
      final String project = p.join(base.path, 'out', 'app.stage', 'app.proj');
      final stamp = File(p.join(base.path, 'out', 'app.analyzed'));
      final cache = AnalysisCache(
        maxBytes: 256 << 20,
        sessionMinFiles: 1,
        storeMinInputs: 0,
      );

      Map<String, Uint8List> readDigests() => {
        for (final String path in [
          sdkSummary.path,
          srcA.path,
          opts.path,
          manifest.path,
        ])
          p.normalize(path): Uint8List.fromList(
            sha256.convert(File(path).readAsBytesSync()).bytes,
          ),
      };

      final args = <String>[
        'analyze',
        '--sdk',
        sdkDir.path,
        '--layout',
        manifest.path,
        '--project',
        project,
        '--stamp',
        stamp.path,
        '--sdk-summary',
        sdkSummary.path,
        '--source',
        'src/pkg/app/lib/a.dart',
      ];

      final out1 = StringBuffer();
      expect(
        await runCachedRequest(
          args,
          outSink: out1,
          errSink: out1,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
          analysisCache: cache,
          inputDigests: readDigests(),
        ),
        0,
        reason: '$out1',
      );

      srcA.writeAsStringSync('int f() => badCall();\n');
      final out2 = StringBuffer();
      expect(
        await runCachedRequest(
          args,
          outSink: out2,
          errSink: out2,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
          analysisCache: cache,
          inputDigests: readDigests(),
        ),
        1,
      );
      expect(out2.toString(), contains('undefined_function'));
      await cache.clear();
    });

    test('sessionless analyze lays out under short directory, removes layout, and maps POSIX and Windows paths', () async {
      // Pure path mapping handles both native Windows `\` and guard `/`.
      expect(
        remapRequestPaths(
          r'error at C:\tmp\rules_dart_analyze\s.0\app.proj\src\a.dart '
          'and C:/tmp/rules_dart_analyze/s.0/app.proj/src/b.dart',
          from: r'C:\tmp\rules_dart_analyze\s.0',
          to: r'D:\b\execroot\_main\bazel-out\x64\bin\deep\app.stage',
        ),
        r'error at D:\b\execroot\_main\bazel-out\x64\bin\deep\app.stage\app.proj\src\a.dart '
        'and D:/b/execroot/_main/bazel-out/x64/bin/deep/app.stage/app.proj/src/b.dart',
      );
      expect(
        remapRequestPaths(
          'error at /tmp/rda_123/app.proj/src/a.dart',
          from: '/tmp/rda_123',
          to: '/execroot/_main/bazel-out/k8-fastbuild/bin/deep/app.stage',
        ),
        'error at /execroot/_main/bazel-out/k8-fastbuild/bin/deep/app.stage/app.proj/src/a.dart',
      );

      final Directory sdkDir = File(Platform.resolvedExecutable).parent.parent;
      final base = Directory(p.join(currentTemp().path, 'short_sessionless'))
        ..createSync(recursive: true);
      final sdkSummary = File(p.join(base.path, 'sdk.sum'));
      final err = StringBuffer();
      expect(
        await runSingleRequest(
          ['sdk', '--sdk', sdkDir.path, '--out', sdkSummary.path],
          outSink: err,
          errSink: err,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
        reason: '$err',
      );

      final srcA = File(p.join(base.path, 'in', 'a.dart'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync("import 'file:///etc/hosts';\nint f() => 1;\n");
      final opts = File(p.join(base.path, 'in', 'analysis_options.yaml'))
        ..writeAsStringSync('linter:\n  rules: []\n');
      final manifest = File(p.join(base.path, 'out', 'app.layout'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          'name\tapp\n'
          'sdk\t${Platform.version.split(' ').first}\n'
          'named\t0\n'
          'pkg\tapp\tpkg/app\t3.0\t\n'
          'file\t${srcA.path}\tpkg/app/lib/a.dart\t\t0\n'
          'file\t${opts.path}\tanalysis_options.yaml\t\t0\n'
          'own\t${srcA.path}\tpkg/app/lib/a.dart\n'
          'options\t${opts.path}\tanalysis_options.yaml\n',
        );
      final String deepStage = p.join(
        base.path,
        'very',
        'deep',
        'stage',
        'dir',
      );
      final String deepProject = p.join(deepStage, 'app.proj');
      final stamp = File(p.join(base.path, 'out', 'app.analyzed'));

      final shortTmp = Directory(p.join(base.path, 'short_tmp'))..createSync();
      final shortDir = AnalyzeShortDir(tempDir: shortTmp.path);
      final outSink = StringBuffer();
      final errSink = StringBuffer();
      final int code = await runSingleRequest(
        [
          'analyze',
          '--sdk',
          sdkDir.path,
          '--layout',
          manifest.path,
          '--project',
          deepProject,
          '--stamp',
          stamp.path,
          '--sdk-summary',
          sdkSummary.path,
          '--source',
          'src/pkg/app/lib/a.dart',
        ],
        outSink: outSink,
        errSink: errSink,
        resourceProvider: PhysicalResourceProvider.INSTANCE,
        shortDir: shortDir,
      );
      expect(code, 1);
      expect(Directory(deepStage).existsSync(), isFalse);
      expect(
        errSink.toString().replaceAll(r'\', '/'),
        contains(deepProject.replaceAll(r'\', '/')),
      );
      expect(
        errSink.toString().replaceAll(r'\', '/'),
        isNot(contains(shortTmp.path.replaceAll(r'\', '/'))),
      );
      final String analyzeRoot = p.join(shortTmp.path, 'rules_dart_analyze');
      final List<FileSystemEntity> slots = Directory(analyzeRoot).listSync();
      expect(slots, hasLength(1));
      expect(
        Directory(slots.single.path)
            .listSync()
            .map((e) => p.basename(e.path))
            .toList(),
        ['.lock'],
      );
      await shortDir.close();
      expect(Directory(analyzeRoot).listSync(), isEmpty);
    });

    test('re-anchors allowedFiles traversing a symlink into primaryRoot so restrictedRoot and isBoundaryFolder still apply', () {
      final base = Directory(p.join(currentTemp().path, 'allowed_symlink'))
        ..createSync(recursive: true);
      final realProj = Directory(p.join(base.path, 'real_proj'))..createSync();
      final srcDir = Directory(p.join(realProj.path, 'src'))..createSync();
      final allowedFile = File(p.join(srcDir.path, 'allowed.dart'))
        ..writeAsStringSync('int a = 1;\n');
      File(p.join(srcDir.path, 'unlisted.dart'))
          .writeAsStringSync('int u = 2;\n');
      final aliasProj = Link(p.join(base.path, 'alias_proj'))
        ..createSync(realProj.path);

      final String unlistedViaAlias = p.join(
        aliasProj.path,
        'src',
        'unlisted.dart',
      );
      final String allowedViaAlias = p.join(
        aliasProj.path,
        'src',
        'allowed.dart',
      );

      final bounded = BoundedResourceProvider(
        PhysicalResourceProvider.INSTANCE,
        primaryRoot: realProj.path,
        boundaryRoots: {realProj.path},
        allowedFiles: {unlistedViaAlias, allowedViaAlias},
        restrictedRoot: srcDir.path,
        allowedUnderRestrictedRoot: {allowedFile.path},
      );

      // Unlisted file under restrictedRoot reached via symlink must still be
      // re-anchored to primaryRoot and blocked even when listed in allowedFiles.
      final fs.File unlistedRes = bounded.getFile(unlistedViaAlias);
      expect(
        unlistedRes.path,
        p.normalize(p.join(srcDir.path, 'unlisted.dart')),
      );
      expect(unlistedRes.exists, isFalse);

      // Allowed file reached via symlink must also re-anchor to primaryRoot
      // and stop upward `.parent` / `isRoot` walks at `realProj` (not `base`).
      final fs.File allowedRes = bounded.getFile(allowedViaAlias);
      expect(allowedRes.path, p.normalize(allowedFile.path));
      expect(allowedRes.exists, isTrue);

      final visited = <String>[];
      fs.Folder current = allowedRes.parent;
      while (true) {
        visited.add(p.normalize(current.path));
        if (current.isRoot) break;
        current = current.parent;
      }
      expect(visited, [p.normalize(srcDir.path), p.normalize(realProj.path)]);
    });

    test(
      'directFiles skips symlink re-anchoring and tracks cwd outside requests',
      () {
        final base = Directory(p.join(currentTemp().path, 'direct_files'))
          ..createSync(recursive: true);
        final realProj = Directory(p.join(base.path, 'real_proj'))
          ..createSync();
        final depSum = File(p.join(realProj.path, 'dep.sum'))
          ..writeAsBytesSync([1, 2, 3]);
        final aliasProj = Link(p.join(base.path, 'alias_proj'))
          ..createSync(realProj.path);
        final String viaAlias = p.join(aliasProj.path, 'dep.sum');

        // Without directFiles, `viaAlias` re-anchors to `realProj/dep.sum`.
        // With `viaAlias` in `directFiles`, `_resolveToPrimaryRoot` returns
        // the normalized path directly without walking ancestor symlinks.
        final symlinkCache = SymlinkResolutionCache();
        final bounded = BoundedResourceProvider(
          PhysicalResourceProvider.INSTANCE,
          primaryRoot: realProj.path,
          directFiles: {viaAlias},
          symlinkCache: symlinkCache,
        );
        final fs.File res = bounded.getFile(viaAlias);
        expect(res.path, p.normalize(viaAlias));
        expect(res.exists, isTrue);

        // Outside `runSingleRequest`, changing `Directory.current` updates
        // `_norm` for relative `directFiles` and `primaryRoot` immediately.
        final Directory prevCwd = Directory.current;
        Directory.current = realProj;
        try {
          final relBounded = BoundedResourceProvider(
            PhysicalResourceProvider.INSTANCE,
            primaryRoot: '.',
            directFiles: {'dep.sum'},
          );
          expect(relBounded.getFile('dep.sum').path, p.normalize(depSum.path));
        } finally {
          Directory.current = prevCwd;
        }
      },
    );
  });
}

AnalysisBaseline _parseSummaryBaseline(String json) =>
    AnalysisBaseline.parse(json, source: 'baseline.json');

AnalysisFinding _summaryFinding(
  String path,
  String code, {
  Severity level = Severity.info,
  int line = 1,
}) => AnalysisFinding(
  level: level,
  path: path,
  code: code,
  line: line,
  column: 3,
  text: '${level.name.padLeft(7)} - $path:$line:3 - msg - $code',
);

/// What one summary verdict run printed, returned and stamped.
typedef _Verdict = ({int code, String output, bool stamped, String stampText});

_Verdict _runSummaryVerdict(
  List<AnalysisFinding> findings,
  AnalysisBaseline? baseline, {
  bool fatalInfos = true,
  bool fatalWarnings = true,
}) {
  final Directory dir = Directory.systemTemp.createTempSync(
    'summary_baseline_test_',
  );
  try {
    final stamp = File('${dir.path}/stamp.txt');
    final out = StringBuffer();
    final int exitCode = reportAnalyzeFindings(
      stamp: stamp.path,
      findings: findings,
      fatalInfos: fatalInfos,
      fatalWarnings: fatalWarnings,
      baseline: baseline,
      outSink: out,
    );
    return (
      code: exitCode,
      output: out.toString(),
      stamped: stamp.existsSync(),
      stampText: stamp.existsSync() ? stamp.readAsStringSync() : '',
    );
  } finally {
    dir.deleteSync(recursive: true);
  }
}

/// Recording wrapper around [PhysicalResourceProvider.INSTANCE] to verify that
/// blocked ancestor probes never reach the underlying filesystem.
final class RecordingResourceProvider implements fs.ResourceProvider {
  RecordingResourceProvider(this._delegate, {p.Context? pathContext})
    : _pathContext = pathContext;

  final fs.ResourceProvider _delegate;
  final p.Context? _pathContext;
  final List<String> checkedPaths = <String>[];

  void _record(String rawPath) {
    checkedPaths.add(pathContext.normalize(pathContext.absolute(rawPath)));
  }

  @override
  p.Context get pathContext => _pathContext ?? _delegate.pathContext;

  @override
  fs.File getFile(String path) => _RecordingFile(this, _delegate.getFile(path));

  @override
  fs.Folder getFolder(String path) =>
      _RecordingFolder(this, _delegate.getFolder(path));

  @override
  fs.Resource getResource(String path) => switch (_delegate.getResource(path)) {
    final fs.File f => _RecordingFile(this, f),
    final fs.Folder d => _RecordingFolder(this, d),
    final fs.Resource other => other,
  };

  @override
  Never noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

final class _RecordingFolder implements fs.Folder {
  const _RecordingFolder(this._provider, this._delegate);

  final RecordingResourceProvider _provider;
  final fs.Folder _delegate;

  @override
  String get path => _delegate.path;

  @override
  bool get isRoot => _delegate.isRoot;

  @override
  fs.Folder get parent => _RecordingFolder(_provider, _delegate.parent);

  @override
  bool get exists {
    _provider._record(_delegate.path);
    return _delegate.exists;
  }

  @override
  List<fs.Resource> getChildren() => _delegate.getChildren();

  @override
  Never noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

final class _RecordingFile implements fs.File {
  const _RecordingFile(this._provider, this._delegate);

  final RecordingResourceProvider _provider;
  final fs.File _delegate;

  @override
  String get path => _delegate.path;

  @override
  fs.Folder get parent => _RecordingFolder(_provider, _delegate.parent);

  @override
  bool get exists {
    _provider._record(_delegate.path);
    return _delegate.exists;
  }

  @override
  Never noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

/// A test-local collection that records its disposal.
final class _DisposeTrackingCollection implements AnalysisContextCollection {
  bool disposed = false;

  @override
  List<AnalysisContext> get contexts => const [];

  @override
  AnalysisContext contextFor(String path) =>
      throw UnsupportedError('contextFor is not used');

  @override
  Future<void> dispose() {
    disposed = true;
    return Future<void>.value();
  }
}

void _defineFatalSeverityTests(Directory Function() currentTemp) {
  group('fatal_infos and fatal_warnings', () {
    test('AnalyzerArgs parses --fatal-infos / --no-fatal-infos and --no-fatal-warnings', () {
      final def = AnalyzerArgs.parse(['--stamp', 's']);
      expect(def.flag('fatal-infos'), isFalse);
      expect(def.flag('no-fatal-warnings'), isFalse);

      final noInfos = AnalyzerArgs.parse([
        '--no-fatal-infos',
        '--fatal-warnings',
      ]);
      expect(noInfos.flag('fatal-infos'), isFalse);
      expect(noInfos.flag('no-fatal-warnings'), isFalse);

      final noWarnings = AnalyzerArgs.parse([
        '--fatal-infos',
        '--no-fatal-infos',
        '--no-fatal-warnings',
      ]);
      expect(noWarnings.flag('fatal-infos'), isFalse);
      expect(noWarnings.flag('no-fatal-warnings'), isTrue);
    });

    test('reportAnalyzeFindings gates pass/fail by severity and writes non-failing findings to stamp', () {
      final AnalysisFinding info = _summaryFinding('lib/a.dart', 'avoid_print');
      final AnalysisFinding warning = _summaryFinding(
        'lib/a.dart',
        'dead_code',
        level: Severity.warning,
      );
      final AnalysisFinding error = _summaryFinding(
        'lib/a.dart',
        'undefined_identifier',
        level: Severity.error,
      );

      // Default (fatalInfos: true, fatalWarnings: true): all fail.
      expect(_runSummaryVerdict([info], null).code, 1);
      expect(_runSummaryVerdict([warning], null).code, 1);
      expect(_runSummaryVerdict([error], null).code, 1);

      // fatalInfos: false, fatalWarnings: true: info passes and writes to stamp; warning & error fail.
      final _Verdict infoOnlyPass = _runSummaryVerdict(
        [info],
        null,
        fatalInfos: false,
      );
      expect(infoOnlyPass.code, 0);
      expect(infoOnlyPass.stamped, isTrue);
      expect(infoOnlyPass.output, contains('avoid_print'));
      expect(infoOnlyPass.stampText, startsWith('analyzed\n'));
      expect(infoOnlyPass.stampText, contains('avoid_print'));

      expect(
        _runSummaryVerdict([info, warning], null, fatalInfos: false).code,
        1,
      );
      expect(_runSummaryVerdict([error], null, fatalInfos: false).code, 1);

      // fatalInfos: false, fatalWarnings: false: info & warning pass and write to stamp; error fails.
      final _Verdict warnPass = _runSummaryVerdict(
        [warning, info],
        null,
        fatalInfos: false,
        fatalWarnings: false,
      );
      expect(warnPass.code, 0);
      expect(warnPass.stamped, isTrue);
      expect(warnPass.stampText, contains('dead_code'));
      expect(warnPass.stampText, contains('avoid_print'));

      expect(
        _runSummaryVerdict(
          [warning, info, error],
          null,
          fatalInfos: false,
          fatalWarnings: false,
        ).code,
        1,
      );

      // Baseline still counts all diagnostics regardless of fatalInfos/fatalWarnings.
      final AnalysisBaseline baseline = _parseSummaryBaseline(
        '{"lib/a.dart":{"avoid_print":1,"dead_code":0}}',
      );
      final _Verdict baselineFail = _runSummaryVerdict(
        [warning, info],
        baseline,
        fatalInfos: false,
        fatalWarnings: false,
      );
      expect(baselineFail.code, 1);
      expect(baselineFail.stamped, isFalse);
      expect(
        baselineFail.output,
        contains('baseline: lib/a.dart dead_code: observed 1, ceiling 0'),
      );
    });

    test('end-to-end analyze honors overridden severities and writes non-failing report', () async {
      final Directory sdkDir = File(Platform.resolvedExecutable).parent.parent;
      final base = Directory(p.join(currentTemp().path, 'fatal_sev'))
        ..createSync(recursive: true);
      final sdkSummary = File(p.join(base.path, 'sdk.sum'));
      final errSink = StringBuffer();
      expect(
        await runSingleRequest(
          ['sdk', '--sdk', sdkDir.path, '--out', sdkSummary.path],
          outSink: StringBuffer(),
          errSink: errSink,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
        reason: errSink.toString(),
      );

      final proj = Directory(p.join(base.path, 'proj'))
        ..createSync(recursive: true);
      File(p.join(proj.path, 'pubspec.yaml'))
          .writeAsStringSync('name: app\nenvironment:\n  sdk: ^3.13.0\n');
      Directory(p.join(proj.path, '.dart_tool')).createSync(recursive: true);
      File(p.join(proj.path, '.dart_tool', 'package_config.json'))
          .writeAsStringSync(
            jsonEncode({
              'configVersion': 2,
              'packages': [
                {
                  'name': 'app',
                  'rootUri': '../src',
                  'packageUri': 'lib/',
                  'languageVersion': '3.13',
                },
              ],
            }),
          );
      File(p.join(proj.path, 'src', 'analysis_options.yaml'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          'analyzer:\n'
          '  errors:\n'
          '    avoid_print: warning\n'
          '    dead_code: info\n'
          'linter:\n'
          '  rules:\n'
          '    - avoid_print\n',
        );
      final srcFile = File(p.join(proj.path, 'src', 'lib', 'main.dart'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('int f() {\n  return 1;\n  return 2;\n}\n');

      Future<({int code, String out, File stamp})> runAnalyze(
        String name,
        List<String> extraFlags,
      ) async {
        final stamp = File(p.join(base.path, '$name.analyzed'));
        final out = StringBuffer();
        final err = StringBuffer();
        final int code = await runSingleRequest(
          [
            'analyze',
            '--sdk',
            sdkDir.path,
            '--sdk-summary',
            sdkSummary.path,
            '--project',
            proj.path,
            '--stamp',
            stamp.path,
            ...extraFlags,
            '--source',
            srcFile.path,
          ],
          outSink: out,
          errSink: err,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        );
        return (code: code, out: '$out$err', stamp: stamp);
      }

      // dead_code demoted to info: fails with --fatal-infos, passes with --no-fatal-infos.
      final ({int code, String out, File stamp}) rFatalInfo = await runAnalyze(
        'demoted_fatal',
        ['--fatal-infos'],
      );
      expect(rFatalInfo.code, 1);
      expect(rFatalInfo.stamp.existsSync(), isFalse);

      final ({int code, String out, File stamp}) rNoFatalInfo =
          await runAnalyze('demoted_pass', ['--no-fatal-infos']);
      expect(rNoFatalInfo.code, 0, reason: rNoFatalInfo.out);
      expect(rNoFatalInfo.out, contains('info - lib/main.dart'));
      expect(rNoFatalInfo.stamp.readAsStringSync(), contains('dead_code'));

      // avoid_print promoted to warning: fails under --no-fatal-infos, passes under --no-fatal-warnings.
      srcFile.writeAsStringSync("void f() {\n  print('hi');\n}\n");
      final ({int code, String out, File stamp}) rPromotedFail =
          await runAnalyze('promoted_fail', ['--no-fatal-infos']);
      expect(rPromotedFail.code, 1);
      expect(rPromotedFail.out, contains('warning - lib/main.dart'));
      expect(rPromotedFail.stamp.existsSync(), isFalse);

      final ({int code, String out, File stamp}) rPromotedPass =
          await runAnalyze('promoted_pass', [
            '--no-fatal-infos',
            '--no-fatal-warnings',
          ]);
      expect(rPromotedPass.code, 0, reason: rPromotedPass.out);
      expect(rPromotedPass.out, contains('warning - lib/main.dart'));
      expect(rPromotedPass.stamp.readAsStringSync(), contains('avoid_print'));

      // avoid_print promoted to error: always fails even with --no-fatal-warnings.
      File(p.join(proj.path, 'src', 'analysis_options.yaml')).writeAsStringSync(
        'analyzer:\n'
        '  errors:\n'
        '    avoid_print: error\n'
        'linter:\n'
        '  rules:\n'
        '    - avoid_print\n',
      );
      final ({int code, String out, File stamp}) rPromotedError =
          await runAnalyze('promoted_error', [
            '--no-fatal-infos',
            '--no-fatal-warnings',
          ]);
      expect(rPromotedError.code, 1);
      expect(rPromotedError.out, contains('error - lib/main.dart'));
    });
  });
}

void _defineSummaryBaselineVerdictTests() {
  group('analysis baseline verdict', () {
    _defineSummaryCeilingTest();
    _defineSummaryUnkeyedAndErrorTests();
    _defineSummaryMalformedBaselineTests(_parseSummaryBaseline);
  });
}

void _defineSummaryCeilingTest() {
  test('passes a group at its ceiling and fails one above it', () {
    final AnalysisBaseline baseline = _parseSummaryBaseline(
      '{"lib/a.dart":{"AVOID_PRINT":2}}',
    );

    final _Verdict atCeiling = _runSummaryVerdict([
      _summaryFinding('lib/a.dart', 'avoid_print', line: 1),
      _summaryFinding('lib/a.dart', 'avoid_print', line: 2),
    ], baseline);
    expect(atCeiling.code, 0);
    expect(atCeiling.stamped, isTrue);
    expect(atCeiling.output, contains('baselined (2/2)'));

    final _Verdict above = _runSummaryVerdict([
      _summaryFinding('lib/a.dart', 'avoid_print', line: 1),
      _summaryFinding('lib/a.dart', 'avoid_print', line: 2),
      _summaryFinding('lib/a.dart', 'avoid_print', line: 3),
    ], baseline);
    expect(above.code, isNonZero);
    expect(above.stamped, isFalse);
    expect(
      above.output,
      contains('baseline: lib/a.dart avoid_print: observed 3, ceiling 2'),
    );
  });
}

void _defineSummaryUnkeyedAndErrorTests() {
  test(
    'an unkeyed code fails and an entry for another file does not apply',
    () {
      final AnalysisBaseline baseline = _parseSummaryBaseline(
        '{"lib/a.dart":{"avoid_print":1}}',
      );

      final _Verdict unkeyedCode = _runSummaryVerdict([
        _summaryFinding('lib/a.dart', 'unused_import'),
      ], baseline);
      expect(unkeyedCode.code, isNonZero);
      expect(unkeyedCode.stamped, isFalse);
      expect(unkeyedCode.output, contains('observed 1, ceiling 0'));

      final _Verdict otherFile = _runSummaryVerdict([
        _summaryFinding('lib/b.dart', 'avoid_print'),
      ], baseline);
      expect(otherFile.code, isNonZero);
      expect(otherFile.stamped, isFalse);
      expect(
        otherFile.output,
        contains('baseline: lib/b.dart avoid_print: observed 1, ceiling 0'),
      );
      expect(baseline.sliceFor(['lib/b.dart']), isEmpty);
    },
  );

  test('exempts a keyed error-level diagnostic but never an unkeyed one', () {
    final AnalysisBaseline baseline = _parseSummaryBaseline(
      '{"lib/a.dart":{"undefined_identifier":1,"avoid_print":2},'
      '"pkg/analysis_options.yaml":{"parse_error":1}}',
    );

    final _Verdict keyedErrors = _runSummaryVerdict([
      _summaryFinding(
        'lib/a.dart',
        'undefined_identifier',
        level: Severity.error,
      ),
      _summaryFinding(
        'pkg/analysis_options.yaml',
        'parse_error',
        level: Severity.error,
      ),
    ], baseline);
    expect(keyedErrors.code, 0);
    expect(keyedErrors.stamped, isTrue);
    expect(keyedErrors.output, contains('baselined (1/1)'));

    final _Verdict unkeyedError = _runSummaryVerdict([
      _summaryFinding(
        'lib/a.dart',
        'uri_does_not_exist',
        level: Severity.error,
      ),
    ], baseline);
    expect(unkeyedError.code, isNonZero);
    expect(unkeyedError.stamped, isFalse);
    expect(unkeyedError.output, contains('observed 1, ceiling 0'));
  });
}

void _defineSummaryMalformedBaselineTests(
  AnalysisBaseline Function(String) parse,
) {
  test('names the baseline file and offending entry on malformed inputs', () {
    void expectRejected(String json, String entry) {
      expect(
        () => parse(json),
        throwsA(
          isA<BaselineException>().having(
            (e) => e.message,
            'message',
            allOf(contains('baseline.json'), contains(entry)),
          ),
        ),
        reason: json,
      );
    }

    expectRejected('{"lib/a.dart":', 'lib/a.dart');
    expectRejected('{"lib/a.dart":{"avoid_print":01}}', 'avoid_print');
    expectRejected('[]', '<root>');
    expectRejected('{"lib/a.dart":[]}', 'lib/a.dart');
    expectRejected('{"lib/a.dart":{"avoid_print":-1}}', 'avoid_print');
    expectRejected('{"lib/a.dart":{"avoid_print":1.5}}', 'avoid_print');
    expectRejected('{"lib/a.dart":{"avoid_print":"2"}}', 'avoid_print');
    expectRejected('{"/tmp/a.dart":{"avoid_print":1}}', '/tmp/a.dart');
    expectRejected('{"C:/tmp/a.dart":{"avoid_print":1}}', 'C:/tmp/a.dart');
    expectRejected('{"lib/../a.dart":{"avoid_print":1}}', 'lib/../a.dart');
    expectRejected(r'{"lib\\a.dart":{"avoid_print":1}}', r'lib\a.dart');
    expectRejected('{"lib/a.dart":{},"lib/a.dart":{}}', 'lib/a.dart');
    expectRejected(
      '{"lib/a.dart":{"avoid_print":1,"AVOID_PRINT":2}}',
      'AVOID_PRINT',
    );
  });
}

/// Stages a project enabling the wave-1 project rules with one violating
/// source each, and checks `analyzer_summary` reports all four hosted rules.
void _defineProjectLintTests(Directory Function() currentTemp) {
  group('project lint rules', () {
    test(
      'reports the hosted wave-1 rules enabled in analysis_options.yaml',
      () async {
        registerAllLintRules();
        final Directory sdkDir = File(Platform.resolvedExecutable)
            .parent
            .parent;
        final base = Directory(p.join(currentTemp().path, 'project_lints'))
          ..createSync(recursive: true);
        final sdkSummary = File(p.join(base.path, 'sdk.sum'));
        final outSink = StringBuffer();
        final errSink = StringBuffer();
        expect(
          await runSingleRequest(
            ['sdk', '--sdk', sdkDir.path, '--out', sdkSummary.path],
            outSink: outSink,
            errSink: errSink,
            resourceProvider: PhysicalResourceProvider.INSTANCE,
          ),
          0,
          reason: errSink.toString(),
        );

        final project = Directory(p.join(base.path, 'proj'))
          ..createSync(recursive: true);
        File(p.join(project.path, 'src', 'analysis_options.yaml'))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(
            'linter:\n'
            '  rules:\n'
            '    no_home_env_reads: true\n'
            '    no_stdout_in_worker: true\n'
            '    no_wall_clock_in_actions: true\n'
            '    process_requires_environment: true\n',
          );
        File(p.join(project.path, '.dart_tool', 'package_config.json'))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(
            jsonEncode({
              'configVersion': 2,
              'packages': [
                {
                  'name': 'proj',
                  'rootUri': '../src',
                  'packageUri': 'lib/',
                  'languageVersion': '3.0',
                },
              ],
            }),
          );
        final staged = <String>[
          for (final entry in {
            'lib/tool_worker.dart': 'void run() {\n  print(1);\n}\n',
            'lib/proc.dart':
                "import 'dart:io';\n"
                'void run() {\n'
                "  Process.run('ls', []);\n"
                '}\n',
            'lib/clock.dart':
                'int stamp() {\n  DateTime.now();\n  return 0;\n}\n',
            'lib/env.dart':
                "import 'dart:io';\n"
                "String home() => Platform.environment['HOME'] ?? '';\n",
          }.entries)
            (File(p.join(project.path, 'src', entry.key))
                  ..parent.createSync(recursive: true)
                  ..writeAsStringSync(entry.value))
                .path,
        ];
        final stamp = File(p.join(base.path, 'project_lints.analyzed'));
        outSink.clear();
        errSink.clear();
        final int exitCode = await runSingleRequest(
          [
            'analyze',
            '--sdk',
            sdkDir.path,
            '--sdk-summary',
            sdkSummary.path,
            '--project',
            project.path,
            '--stamp',
            stamp.path,
            '--fatal-infos',
            for (final source in staged) ...['--source', source],
          ],
          outSink: outSink,
          errSink: errSink,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        );
        expect(exitCode, 1, reason: '$outSink\n$errSink');
        expect(stamp.existsSync(), isFalse);
        final out = outSink.toString();
        expect(out, contains('no_home_env_reads'));
        expect(out, contains('no_stdout_in_worker'));
        expect(out, contains('no_wall_clock_in_actions'));
        expect(out, contains('process_requires_environment'));
      },
    );
  });
}

void _defineSummaryPackageConfigTests(Directory Function() currentTemp) {
  Map<String, Object?> parseConfig(String json) =>
      jsonDecode(json) as Map<String, Object?>;

  List<Map<String, Object?>> packagesOf(Map<String, Object?> config) => [
    for (final Object? entry in config['packages']! as List<Object?>)
      entry! as Map<String, Object?>,
  ];

  group('layOutSummary package_config', () {
    test(
      'omits summarized packages and keeps own and staged _deps packages',
      () {
        final base = Directory(p.join(currentTemp().path, 'layout_omit'))
          ..createSync(recursive: true);
        final appSrc = File(p.join(base.path, 'in', 'app', 'lib', 'app.dart'))
          ..createSync(recursive: true)
          ..writeAsStringSync('int app() => 1;\n');
        final rawDepSrc =
            File(p.join(base.path, 'in', 'raw_dep', 'lib', 'raw.dart'))
              ..createSync(recursive: true)
              ..writeAsStringSync('int raw() => 2;\n');
        final dirDep = Directory(p.join(base.path, 'in', 'dir_dep'))
          ..createSync(recursive: true);
        File(p.join(dirDep.path, 'lib', 'd.dart'))
          ..createSync(recursive: true)
          ..writeAsStringSync('int dirVal() => 3;\n');

        final String stage = p.join(base.path, 'stage');
        final String summaryRoot = p.join(stage, 'r.summary_root');
        final String packagesPath = p.join(stage, 'app.package_config.json');

        final args = AnalyzerArgs.parse([
          '--stage-dir',
          stage,
          '--summary-root',
          summaryRoot,
          '--packages',
          packagesPath,
          '--source',
          p.join(summaryRoot, 'lib', 'app.dart'),
          '--stage-from',
          appSrc.path,
          '--dep-source',
          p.join(summaryRoot, '_deps', 'raw_dep', 'lib', 'raw.dart'),
          '--dep-from',
          rawDepSrc.path,
          '--dep-dir',
          p.join(summaryRoot, '_deps', 'dir_dep'),
          '--dep-dir-from',
          dirDep.path,
          '--own-root',
          'app\t$summaryRoot',
          '--package-record',
          'app\tpkgs/app\t3.13',
          '--package-record',
          'raw_dep\tpkgs/raw_dep\t3.12',
          '--package-record',
          'dir.dep\tpkgs/dir.dep\t',
          '--package-record',
          'sum_ws\tpkgs/sum_ws\t3.13',
          '--package-record',
          'sum_pub\t../pub_deps/sum_pub\t3.0',
          '--package-record',
          'sum_root\t\t3.0',
          '--package-record',
          'empty_dep\tpkgs/empty_dep\t',
        ]);

        expect(layOutSummary(args, stage), isNull);
        final List<Map<String, Object?>> packages = packagesOf(
          parseConfig(File(packagesPath).readAsStringSync()),
        );
        expect(packages, [
          {
            'name': 'app',
            'rootUri': 'r.summary_root',
            'packageUri': 'lib/',
            'languageVersion': '3.13',
          },
          {
            'name': 'raw_dep',
            'rootUri': 'r.summary_root/_deps/raw_dep',
            'packageUri': 'lib/',
            'languageVersion': '3.12',
          },
          {
            'name': 'dir.dep',
            'rootUri': 'r.summary_root/_deps/dir_dep',
            'packageUri': 'lib/',
          },
        ]);
      },
    );

    test('handles multi-package own roots, empty own roots, empty deps, and own/dep name overlap', () {
      final base = Directory(p.join(currentTemp().path, 'layout_multi'))
        ..createSync(recursive: true);
      final String stage = p.join(base.path, 'stage');
      final String summaryRoot = p.join(stage, 'r.summary_root');
      final String packagesPath = p.join(
        stage,
        'nested',
        'multi.package_config.json',
      );

      final ({String? configJson, String? error}) multi =
          buildSummaryPackageConfig(
            AnalyzerArgs.parse([
              '--summary-root',
              summaryRoot,
              '--packages',
              packagesPath,
              '--dep-source',
              p.join(summaryRoot, '_deps', 'own_a', 'lib', 'ignored.dart'),
              '--own-root',
              'own_a\t$summaryRoot/_own/own_a',
              '--own-root',
              'own_b\t$summaryRoot/_own/own_b',
              '--own-root',
              'own_empty_root\t',
              '--own-root',
              'own_empty_sub\t',
              '--package-record',
              'own_a\tpkgs/a\t3.13',
              '--package-record',
              'own_b\t\t',
              '--package-record',
              'own_empty_root\t\t3.14',
              '--package-record',
              'own_empty_sub\tpkgs/sub\t3.14',
              '--package-record',
              'summarized\tpkgs/summarized\t3.13',
            ]),
          );
      expect(multi.error, isNull);
      expect(packagesOf(parseConfig(multi.configJson!)), [
        {
          'name': 'own_a',
          'rootUri': '../r.summary_root/_own/own_a',
          'packageUri': 'lib/',
          'languageVersion': '3.13',
        },
        {
          'name': 'own_b',
          'rootUri': '../r.summary_root/_own/own_b',
          'packageUri': 'lib/',
        },
        {
          'name': 'own_empty_root',
          'rootUri': packageRootUri('.', p.dirname(packagesPath)),
          'packageUri': 'lib/',
          'languageVersion': '3.14',
        },
      ]);

      final ({String? configJson, String? error}) ownOnly =
          buildSummaryPackageConfig(
            AnalyzerArgs.parse([
              '--summary-root',
              summaryRoot,
              '--packages',
              p.join(stage, 'solo.package_config.json'),
              '--own-root',
              'solo\t$summaryRoot',
              '--package-record',
              'solo\t\t3.13',
            ]),
          );
      expect(ownOnly.error, isNull);
      expect(packagesOf(parseConfig(ownOnly.configJson!)), [
        {
          'name': 'solo',
          'rootUri': 'r.summary_root',
          'packageUri': 'lib/',
          'languageVersion': '3.13',
        },
      ]);

      final ({String? configJson, String? error}) noRecords =
          buildSummaryPackageConfig(AnalyzerArgs.parse(const []));
      expect(noRecords.error, isNull);
      expect(noRecords.configJson, isNull);
    });

    test(
      'handles Windows slash and backslash paths for _deps and nested configs',
      () {
        final windows = p.Context(
          style: p.Style.windows,
          current: r'D:\a\_temp\ob\execroot\_main',
        );
        final ({String? configJson, String? error}) built =
            buildSummaryPackageConfig(
              AnalyzerArgs.parse([
                '--summary-root',
                'bazel-out/x64/bin/lib/t.sstg/r.summary_root',
                '--packages',
                windows.normalize(
                  'bazel-out/x64/bin/lib/t.sstg/nested/t.package_config.json',
                ),
                '--dep-source',
                'bazel-out/x64/bin/lib/t.sstg/r.summary_root/_deps/uncovered/lib/u.dart',
                '--own-root',
                'app\tbazel-out/x64/bin/lib/t.sstg/r.summary_root',
                '--package-record',
                'app\tlib\t3.13',
                '--package-record',
                'uncovered\tpkgs/uncovered\t3.12',
                '--package-record',
                'summarized_pub\t../pub_deps/summarized_pub\t3.0',
              ]),
              context: windows,
            );
        expect(built.error, isNull);
        expect(packagesOf(parseConfig(built.configJson!)), [
          {
            'name': 'app',
            'rootUri': '../r.summary_root',
            'packageUri': 'lib/',
            'languageVersion': '3.13',
          },
          {
            'name': 'uncovered',
            'rootUri': '../r.summary_root/_deps/uncovered',
            'packageUri': 'lib/',
            'languageVersion': '3.12',
          },
        ]);
      },
    );

    test('summarize produces byte-identical .sum without summarized config entries, '
        'fallback _deps still resolves, and depend_on_referenced_packages checks pubspec', () async {
      registerAllLintRules();
      final Directory sdkDir = File(Platform.resolvedExecutable).parent.parent;
      final base = Directory(p.join(currentTemp().path, 'e2e_summary_cfg'))
        ..createSync(recursive: true);
      final sdkSummary = File(p.join(base.path, 'sdk.sum'));
      final outSink = StringBuffer();
      final errSink = StringBuffer();
      expect(
        await runSingleRequest(
          ['sdk', '--sdk', sdkDir.path, '--out', sdkSummary.path],
          outSink: outSink,
          errSink: errSink,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
        reason: errSink.toString(),
      );

      final wsSrc = File(p.join(base.path, 'in', 'ws_dep', 'lib', 'ws.dart'))
        ..createSync(recursive: true)
        ..writeAsStringSync('int wsValue() => 10;\n');
      final pubSrc = File(p.join(base.path, 'in', 'pub_dep', 'lib', 'pub.dart'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'class PubThing {\n  const PubThing(this.v);\n  final int v;\n}\n',
        );
      final rawSrc = File(p.join(base.path, 'in', 'raw_dep', 'lib', 'raw.dart'))
        ..createSync(recursive: true)
        ..writeAsStringSync('int rawValue() => 5;\n');
      final appSrc = File(p.join(base.path, 'in', 'app', 'lib', 'app.dart'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          "import 'package:ws_dep/ws.dart';\n"
          "import 'package:pub_dep/pub.dart';\n"
          "import 'package:raw_dep/raw.dart';\n"
          "export 'package:pub_dep/pub.dart' show PubThing;\n"
          'int total() => wsValue() + rawValue() + const PubThing(7).v;\n',
        );

      Future<Uint8List> summarizeStagedDep(
        String name,
        File src,
        String fileName,
      ) async {
        final String stage = p.join(base.path, '${name}_stage');
        final String sumOut = p.join(base.path, '$name.sum');
        errSink.clear();
        final int code = await runSingleRequest(
          [
            'summarize',
            '--sdk',
            sdkDir.path,
            '--sdk-summary',
            sdkSummary.path,
            '--stage-dir',
            stage,
            '--summary-root',
            stage,
            '--packages',
            p.join(stage, '$name.package_config.json'),
            '--out',
            sumOut,
            '--source',
            p.join(stage, 'lib', fileName),
            '--stage-from',
            src.path,
            '--uri',
            'package:$name/$fileName',
            '--own-root',
            '$name\t$stage',
            '--package-record',
            '$name\tpkgs/$name\t3.13',
          ],
          outSink: outSink,
          errSink: errSink,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        );
        expect(code, 0, reason: errSink.toString());
        return File(sumOut).readAsBytesSync();
      }

      await summarizeStagedDep('ws_dep', wsSrc, 'ws.dart');
      await summarizeStagedDep('pub_dep', pubSrc, 'pub.dart');
      final String wsSum = p.join(base.path, 'ws_dep.sum');
      final String pubSum = p.join(base.path, 'pub_dep.sum');

      // Staged summarize: `ws_dep` and `pub_dep` come from summaries and are
      // omitted from `app.package_config.json`; `raw_dep` has `--dep-source`
      // and stays in `_deps/raw_dep`.
      final String appStage = p.join(base.path, 'app_stage');
      final String appSumPath = p.join(base.path, 'app.sum');
      errSink.clear();
      expect(
        await runSingleRequest(
          [
            'summarize',
            '--sdk',
            sdkDir.path,
            '--sdk-summary',
            sdkSummary.path,
            '--stage-dir',
            appStage,
            '--summary-root',
            appStage,
            '--packages',
            p.join(appStage, 'app.package_config.json'),
            '--out',
            appSumPath,
            '--source',
            p.join(appStage, 'lib', 'app.dart'),
            '--stage-from',
            appSrc.path,
            '--uri',
            'package:app/app.dart',
            '--dep-source',
            p.join(appStage, '_deps', 'raw_dep', 'lib', 'raw.dart'),
            '--dep-from',
            rawSrc.path,
            '--own-root',
            'app\t$appStage',
            '--package-record',
            'app\tpkgs/app\t3.13',
            '--package-record',
            'ws_dep\tpkgs/ws_dep\t3.13',
            '--package-record',
            'pub_dep\t../pub_deps/pub_dep\t3.0',
            '--package-record',
            'raw_dep\tpkgs/raw_dep\t3.13',
            '--summary',
            wsSum,
            '--summary',
            pubSum,
          ],
          outSink: outSink,
          errSink: errSink,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
        reason: errSink.toString(),
      );
      final Uint8List prunedSumBytes = File(appSumPath).readAsBytesSync();

      // Compare against a pre-staged summarize request whose package_config
      // explicitly lists `ws_dep` and `pub_dep` alongside `app` and `raw_dep`.
      final refDir = Directory(p.join(base.path, 'app_ref'))
        ..createSync(recursive: true);
      File(p.join(refDir.path, 'lib', 'app.dart'))
        ..createSync(recursive: true)
        ..writeAsStringSync(appSrc.readAsStringSync());
      File(p.join(refDir.path, '_deps', 'raw_dep', 'lib', 'raw.dart'))
        ..createSync(recursive: true)
        ..writeAsStringSync(rawSrc.readAsStringSync());
      final refConfig = File(p.join(refDir.path, 'app.package_config.json'))
        ..writeAsStringSync(
          jsonEncode({
            'configVersion': 2,
            'packages': [
              {
                'name': 'app',
                'rootUri': '.',
                'packageUri': 'lib/',
                'languageVersion': '3.13',
              },
              {
                'name': 'ws_dep',
                'rootUri': '_deps/ws_dep',
                'packageUri': 'lib/',
                'languageVersion': '3.13',
              },
              {
                'name': 'pub_dep',
                'rootUri': '_deps/pub_dep',
                'packageUri': 'lib/',
                'languageVersion': '3.0',
              },
              {
                'name': 'raw_dep',
                'rootUri': '_deps/raw_dep',
                'packageUri': 'lib/',
                'languageVersion': '3.13',
              },
            ],
          }),
        );
      final String refSumPath = p.join(base.path, 'app_ref.sum');
      errSink.clear();
      expect(
        await runSingleRequest(
          [
            'summarize',
            '--sdk',
            sdkDir.path,
            '--sdk-summary',
            sdkSummary.path,
            '--packages',
            refConfig.path,
            '--out',
            refSumPath,
            '--source',
            p.join(refDir.path, 'lib', 'app.dart'),
            '--uri',
            'package:app/app.dart',
            '--dep-source',
            p.join(refDir.path, '_deps', 'raw_dep', 'lib', 'raw.dart'),
            '--summary',
            wsSum,
            '--summary',
            pubSum,
          ],
          outSink: outSink,
          errSink: errSink,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
        reason: errSink.toString(),
      );
      expect(prunedSumBytes, File(refSumPath).readAsBytesSync());

      // Fallback mode (no dependency summaries: all dependencies staged via
      // `--dep-source` under `_deps/`) keeps every staged dependency in the
      // config and produces an identical `.sum`.
      final String fallbackStage = p.join(base.path, 'app_fallback');
      final String fallbackSumPath = p.join(base.path, 'app_fallback.sum');
      errSink.clear();
      expect(
        await runSingleRequest(
          [
            'summarize',
            '--sdk',
            sdkDir.path,
            '--sdk-summary',
            sdkSummary.path,
            '--stage-dir',
            fallbackStage,
            '--summary-root',
            fallbackStage,
            '--packages',
            p.join(fallbackStage, 'app.package_config.json'),
            '--out',
            fallbackSumPath,
            '--source',
            p.join(fallbackStage, 'lib', 'app.dart'),
            '--stage-from',
            appSrc.path,
            '--uri',
            'package:app/app.dart',
            '--dep-source',
            p.join(fallbackStage, '_deps', 'ws_dep', 'lib', 'ws.dart'),
            '--dep-from',
            wsSrc.path,
            '--dep-source',
            p.join(fallbackStage, '_deps', 'pub_dep', 'lib', 'pub.dart'),
            '--dep-from',
            pubSrc.path,
            '--dep-source',
            p.join(fallbackStage, '_deps', 'raw_dep', 'lib', 'raw.dart'),
            '--dep-from',
            rawSrc.path,
            '--own-root',
            'app\t$fallbackStage',
            '--package-record',
            'app\tpkgs/app\t3.13',
            '--package-record',
            'ws_dep\tpkgs/ws_dep\t3.13',
            '--package-record',
            'pub_dep\t../pub_deps/pub_dep\t3.0',
            '--package-record',
            'raw_dep\tpkgs/raw_dep\t3.13',
          ],
          outSink: outSink,
          errSink: errSink,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
        reason: errSink.toString(),
      );
      expect(File(fallbackSumPath).readAsBytesSync(), prunedSumBytes);

      // Diagnostic analysis with `depend_on_referenced_packages` enabled:
      // package_config names ONLY `consumer` (omitting `ws_dep` and
      // `pub_dep`), while `pubspec.yaml` declares `ws_dep` and `pub_dep`.
      final proj = Directory(p.join(base.path, 'analyze_proj'))
        ..createSync(recursive: true);
      File(p.join(proj.path, 'src', 'analysis_options.yaml'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'linter:\n'
          '  rules:\n'
          '    depend_on_referenced_packages: true\n',
        );
      File(p.join(proj.path, 'src', 'pubspec.yaml'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'name: consumer\n'
          'environment:\n'
          '  sdk: "^3.13.0"\n'
          'dependencies:\n'
          '  ws_dep: any\n'
          '  pub_dep: any\n',
        );
      File(p.join(proj.path, '.dart_tool', 'package_config.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({
            'configVersion': 2,
            'packages': [
              {
                'name': 'consumer',
                'rootUri': '../src',
                'packageUri': 'lib/',
                'languageVersion': '3.13',
              },
            ],
          }),
        );
      final consumerFile = File(p.join(proj.path, 'src', 'lib', 'main.dart'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          "import 'package:ws_dep/ws.dart';\n"
          "import 'package:pub_dep/pub.dart';\n"
          'int run() => wsValue() + const PubThing(2).v;\n',
        );
      final stamp = File(p.join(base.path, 'consumer.analyzed'));
      outSink.clear();
      errSink.clear();
      expect(
        await runSingleRequest(
          [
            'analyze',
            '--sdk',
            sdkDir.path,
            '--sdk-summary',
            sdkSummary.path,
            '--project',
            proj.path,
            '--stamp',
            stamp.path,
            '--fatal-infos',
            '--summary',
            wsSum,
            '--summary',
            pubSum,
            '--source',
            consumerFile.path,
          ],
          outSink: outSink,
          errSink: errSink,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
        reason: '$outSink\n$errSink',
      );
      expect(stamp.existsSync(), isTrue);

      // An import of an undeclared package still triggers both
      // `depend_on_referenced_packages` and `uri_does_not_exist`.
      consumerFile.writeAsStringSync(
        "import 'package:ws_dep/ws.dart';\n"
        "import 'package:undeclared_pkg/missing.dart';\n"
        'int run() => wsValue();\n',
      );
      stamp.deleteSync();
      outSink.clear();
      errSink.clear();
      expect(
        await runSingleRequest(
          [
            'analyze',
            '--sdk',
            sdkDir.path,
            '--sdk-summary',
            sdkSummary.path,
            '--project',
            proj.path,
            '--stamp',
            stamp.path,
            '--fatal-infos',
            '--summary',
            wsSum,
            '--summary',
            pubSum,
            '--source',
            consumerFile.path,
          ],
          outSink: outSink,
          errSink: errSink,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        1,
      );
      expect(stamp.existsSync(), isFalse);
      final diagOut = outSink.toString();
      expect(diagOut, contains('depend_on_referenced_packages'));
      expect(diagOut, contains('uri_does_not_exist'));
    });

    test('SummaryByteCache endRequest clears input digests and clear empties cache', () {
      final Directory tmp = Directory.systemTemp.createTempSync(
        'summary_byte_cache_end_',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));
      final sumFile = File(p.join(tmp.path, 'dep.sum'))
        ..writeAsBytesSync([1, 2, 3]);
      final cache = SummaryByteCache(maxCacheBytes: 1024);
      final provider = SummaryCachingResourceProvider(
        PhysicalResourceProvider.INSTANCE,
        cache,
      );
      cache.beginRequest({
        sumFile.path: Uint8List.fromList([7]),
      });
      expect(provider.getFile(sumFile.path).readAsBytesSync(), [1, 2, 3]);
      cache.endRequest();

      sumFile.writeAsBytesSync([4, 5, 6]);
      // With _currentInputDigests cleared, reading without matching digest
      // refreshes from disk instead of hitting stale cached digest.
      expect(provider.getFile(sumFile.path).readAsBytesSync(), [4, 5, 6]);
      expect(cache.entryCount, 1);
      cache.clear();
      expect(cache.totalBytes, 0);
      expect(cache.entryCount, 0);
    });
  });

  group('timingSubject', () {
    test('picks --out, else --stamp, handling = and trailing flags', () {
      expect(
        timingSubject([
          '--mode',
          'summarize',
          '--out',
          'bazel-out/k8/bin/a.sum',
        ]),
        'bazel-out/k8/bin/a.sum',
      );
      expect(
        timingSubject(['--out=bazel-out/k8/bin/sdk.sum']),
        'bazel-out/k8/bin/sdk.sum',
      );
      expect(
        timingSubject([
          '--mode',
          'analyze',
          '--stamp',
          'bazel-out/k8/bin/a.analyzed',
        ]),
        'bazel-out/k8/bin/a.analyzed',
      );
      expect(
        timingSubject(['--stamp=bazel-out/k8/bin/b.analyzed']),
        'bazel-out/k8/bin/b.analyzed',
      );
      expect(
        timingSubject(['--stamp', 'a.analyzed', '--out', 'a.sum']),
        'a.sum',
      );
      expect(timingSubject(['--out']), '?');
      expect(timingSubject(['--stamp']), '?');
      expect(timingSubject(['--out=', '--stamp=']), '?');
      expect(timingSubject(['--mode', 'analyze']), '?');
    });
  });

  group('isPartFile and part handling in summarize', () {
    test('classifies libraries, URI parts, named parts, nested parts, and syntax errors from driver fsState without disk reads', () async {
      final String sdkPath = p.normalize(
        p.absolute(File(Platform.resolvedExecutable).parent.parent.path),
      );
      final Directory tmp = Directory.systemTemp.createTempSync(
        'is_part_file_test_',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));
      final String sdkSummaryPath = p.join(tmp.path, 'sdk.sum');
      expect(
        await runSingleRequest(
          ['sdk', '--sdk', sdkPath, '--out', sdkSummaryPath],
          outSink: StringBuffer(),
          errSink: StringBuffer(),
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
      );

      final overlay = OverlayResourceProvider(
        PhysicalResourceProvider.INSTANCE,
      );
      final String proj = p.join(tmp.path, 'overlay_pkg');
      final String pkgConfigPath = p.join(
        proj,
        '.dart_tool',
        'package_config.json',
      );
      overlay.setOverlay(
        pkgConfigPath,
        content: jsonEncode({
          'configVersion': 2,
          'packages': [
            {
              'name': 'pkg',
              'rootUri': p.toUri(proj).toString(),
              'packageUri': 'lib/',
              'languageVersion': '3.6',
            },
          ],
        }),
        modificationStamp: 1,
      );
      final String libUri = p.join(proj, 'lib', 'uri_lib.dart');
      final String uriPart = p.join(proj, 'lib', 'uri_part.dart');
      final String nestedPart = p.join(proj, 'lib', 'nested_part.dart');
      final String namedLib = p.join(proj, 'lib', 'named_lib.dart');
      final String namedPart = p.join(proj, 'lib', 'named_part.dart');
      final String brokenPart = p.join(proj, 'lib', 'broken_part.dart');
      final String brokenLib = p.join(proj, 'lib', 'broken_lib.dart');
      final String malformedPartOf = p.join(
        proj,
        'lib',
        'malformed_part_of.dart',
      );

      overlay
        ..setOverlay(
          libUri,
          content: "part 'uri_part.dart';\nint fromLib() => 1;\n",
          modificationStamp: 1,
        )
        ..setOverlay(
          uriPart,
          content: "part of 'uri_lib.dart';\npart 'nested_part.dart';\nint fromUriPart() => 2;\n",
          modificationStamp: 1,
        )
        ..setOverlay(
          nestedPart,
          content: "part of 'uri_part.dart';\nint fromNestedPart() => 3;\n",
          modificationStamp: 1,
        )
        ..setOverlay(
          namedLib,
          content: "library pkg.named;\npart 'named_part.dart';\nint fromNamed() => 4;\n",
          modificationStamp: 1,
        )
        ..setOverlay(
          namedPart,
          content: 'part of pkg.named;\nint fromNamedPart() => 5;\n',
          modificationStamp: 1,
        )
        ..setOverlay(
          brokenPart,
          content: "part of 'uri_lib.dart';\nclass {\n",
          modificationStamp: 1,
        )
        ..setOverlay(brokenLib, content: 'class {\n', modificationStamp: 1)
        ..setOverlay(
          malformedPartOf,
          content: 'part of ;\nint x() => 6;\n',
          modificationStamp: 1,
        );

      final collection = AnalysisContextCollectionImpl(
        resourceProvider: overlay,
        includedPaths: [libUri],
        sdkPath: sdkPath,
        sdkSummaryPath: sdkSummaryPath,
        packageConfigFile: pkgConfigPath,
      );
      try {
        final AnalysisDriver driver = collection.contexts.single.driver;
        expect(isPartFile(driver, libUri), isFalse);
        expect(isPartFile(driver, uriPart), isTrue);
        expect(isPartFile(driver, nestedPart), isTrue);
        expect(isPartFile(driver, namedLib), isFalse);
        expect(isPartFile(driver, namedPart), isTrue);
        expect(isPartFile(driver, brokenPart), isTrue);
        expect(isPartFile(driver, brokenLib), isFalse);
        expect(isPartFile(driver, malformedPartOf), isTrue);
      } finally {
        await disposeContextCollection(collection);
      }
    });

    test('summarizes libraries with URI parts, named parts, and nested parts and analyzes consumers cleanly', () async {
      final Directory caseDir = Directory.systemTemp.createTempSync(
        'summarize_parts_e2e_',
      );
      addTearDown(() => caseDir.deleteSync(recursive: true));
      final Directory sdkDir = File(Platform.resolvedExecutable).parent.parent;
      final sdkSummary = File(p.join(caseDir.path, 'sdk.sum'));
      expect(
        await runSingleRequest(
          ['sdk', '--sdk', sdkDir.path, '--out', sdkSummary.path],
          outSink: StringBuffer(),
          errSink: StringBuffer(),
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
      );

      final pkgDir = Directory(p.join(caseDir.path, 'parts_pkg'))..createSync();
      File(p.join(pkgDir.path, 'pubspec.yaml'))
          .writeAsStringSync('name: parts_pkg\nenvironment:\n  sdk: ^3.6.0\n');
      final uriLib = File(p.join(pkgDir.path, 'lib', 'uri_lib.dart'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          "part 'uri_part.dart';\nint uriLibVal() => uriPartVal() + 1;\n",
        );
      final uriPart = File(p.join(pkgDir.path, 'lib', 'uri_part.dart'))
        ..writeAsStringSync(
          "part of 'uri_lib.dart';\n"
          "part 'nested_part.dart';\n"
          'int uriPartVal() => nestedPartVal() + 1;\n',
        );
      final nestedPart = File(p.join(pkgDir.path, 'lib', 'nested_part.dart'))
        ..writeAsStringSync(
          "part of 'uri_part.dart';\nint nestedPartVal() => 1;\n",
        );
      final namedLib = File(p.join(pkgDir.path, 'lib', 'named_lib.dart'))
        ..writeAsStringSync(
          'library parts_pkg.named;\n'
          "part 'named_part.dart';\n"
          'int namedLibVal() => namedPartVal() + 1;\n',
        );
      final namedPart = File(p.join(pkgDir.path, 'lib', 'named_part.dart'))
        ..writeAsStringSync(
          'part of parts_pkg.named;\nint namedPartVal() => 10;\n',
        );
      final pkgConfig =
          File(p.join(pkgDir.path, '.dart_tool', 'package_config.json'))
            ..parent.createSync(recursive: true)
            ..writeAsStringSync(
              jsonEncode({
                'configVersion': 2,
                'packages': [
                  {
                    'name': 'parts_pkg',
                    'rootUri': p.toUri(pkgDir.path).toString(),
                    'packageUri': 'lib/',
                    'languageVersion': '3.6',
                  },
                ],
              }),
            );

      final sumA = File(p.join(caseDir.path, 'parts_a.sum'));
      final sumB = File(p.join(caseDir.path, 'parts_b.sum'));
      List<String> summarizeArgs(String outPath) => [
        'summarize',
        '--sdk',
        sdkDir.path,
        '--sdk-summary',
        sdkSummary.path,
        '--packages',
        pkgConfig.path,
        '--source',
        uriLib.path,
        '--uri',
        'package:parts_pkg/uri_lib.dart',
        '--source',
        uriPart.path,
        '--uri',
        'package:parts_pkg/uri_part.dart',
        '--source',
        nestedPart.path,
        '--uri',
        'package:parts_pkg/nested_part.dart',
        '--source',
        namedLib.path,
        '--uri',
        'package:parts_pkg/named_lib.dart',
        '--source',
        namedPart.path,
        '--uri',
        'package:parts_pkg/named_part.dart',
        '--out',
        outPath,
      ];

      final errA = StringBuffer();
      expect(
        await runSingleRequest(
          summarizeArgs(sumA.path),
          outSink: StringBuffer(),
          errSink: errA,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
        reason: errA.toString(),
      );
      expect(
        await runSingleRequest(
          summarizeArgs(sumB.path),
          outSink: StringBuffer(),
          errSink: StringBuffer(),
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
      );
      expect(sumA.readAsBytesSync(), equals(sumB.readAsBytesSync()));

      final consumerDir = Directory(p.join(caseDir.path, 'consumer'))
        ..createSync();
      final consumerSrc = File(p.join(consumerDir.path, 'lib', 'use.dart'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          "import 'package:parts_pkg/uri_lib.dart';\n"
          "import 'package:parts_pkg/named_lib.dart';\n"
          'int total() => uriLibVal() + namedLibVal();\n',
        );
      File(p.join(consumerDir.path, '.dart_tool', 'package_config.json'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({
            'configVersion': 2,
            'packages': [
              {
                'name': 'consumer',
                'rootUri': p.toUri(consumerDir.path).toString(),
                'packageUri': 'lib/',
                'languageVersion': '3.6',
              },
            ],
          }),
        );
      final stamp = File(p.join(caseDir.path, 'consumer.stamp'));
      final outAnalyze = StringBuffer();
      final errAnalyze = StringBuffer();
      expect(
        await runSingleRequest(
          [
            'analyze',
            '--sdk',
            sdkDir.path,
            '--sdk-summary',
            sdkSummary.path,
            '--project',
            consumerDir.path,
            '--stamp',
            stamp.path,
            '--summary',
            sumA.path,
            '--source',
            consumerSrc.path,
          ],
          outSink: outAnalyze,
          errSink: errAnalyze,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
        ),
        0,
        reason: '$outAnalyze\n$errAnalyze',
      );
    });
  });
}
