/// Shared IDE package-config and generated-source management for `rules_dart`
/// and `rules_flutter`.
library;

export 'src/build_events.dart' show BuildOutputs, normalizeLabel;
export 'src/options.dart' show IdeOptions, IdeUsageException, ideUsage;
export 'src/package_files.dart'
    show
        GeneratedSource,
        IdeState,
        LinkCreator,
        PackageConflict,
        PackageConflictKind,
        PackageRecord,
        collectGeneratedSources,
        dartKernelScheme,
        hubOfExecRoot,
        idePackageConfig,
        linkExternalPackages,
        linkGeneratedSources,
        mergePackageRecords,
        packageGraph,
        pubHubOf,
        pubspecDevDependencies,
        resolvePathPackageRoots,
        synthesizePackageDir,
        withPackages,
        workspacePath,
        writeIfChanged;
export 'src/pubspec.dart'
    show PubspecInfo, WorkspaceLayout, deriveLanguageVersion, parsePubspec;
export 'src/runner.dart'
    show
        IdePackageEnricher,
        applyIdeOutputs,
        dartIde,
        ideGeneratedGroup,
        idePackagesGroup,
        inferOutputBase,
        inferOutputBaseFromPaths,
        readAllPackageRecords,
        readPackageRecordsByRoot;
