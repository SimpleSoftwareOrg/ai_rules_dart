/// Local initialization helpers used by the Flutter project initializer.
library;

export 'defaults.dart';
export 'files.dart'
    show
        ExistingFileAddition,
        InitFilePlan,
        PlannedFileCreate,
        formatCreateDiff,
        printAddition,
        workspaceDisplayPath;
export 'planning.dart'
    show
        planAnalysisOptions,
        planBazelIgnore,
        planBazelRc,
        planBazelVersion,
        planGitignore;
export 'pubspec.dart'
    show
        FlutterPluginInfo,
        PubspecDependency,
        PubspecInfo,
        parsePubspecContent,
        parsePubspecFile,
        readFlutterMetadataProjectType;
export 'starlark.dart'
    show
        balancedParenBody,
        escapeStarlarkString,
        exportsLockFile,
        extractUseRepos,
        hasFlutterRulesDirective,
        sanitizeIdentifier,
        stripStarlarkComments;
export 'workspace.dart'
    show
        InitProjectException,
        findWorkspaceRoot,
        legacyWorkspaceFile,
        readBuildFile,
        readIfExists;
