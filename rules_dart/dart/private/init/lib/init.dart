/// Shared project initialization helpers for rules_dart and rules_flutter.
library;

export 'src/dart_init.dart'
    show
        CommandResult,
        CommandRunner,
        DartInitOptions,
        DartInitPlan,
        DartProjectLayout,
        buildDartInitPlan,
        inspectDartProject,
        rulesDartPrefixFor,
        runDartInit,
        runInit;
export 'src/defaults.dart';
export 'src/files.dart'
    show
        ExistingFileAddition,
        InitFilePlan,
        PlannedFileCreate,
        formatCreateDiff,
        printAddition,
        workspaceDisplayPath;
export 'src/options.dart'
    show
        AnalysisExcludeStatus,
        CommonInitOptions,
        InitUsageException,
        addCommonInitOptions,
        analysisOptionsIncludePackage,
        checkAnalysisExclude,
        hasBazelAnalysisExclude,
        hasLineContaining,
        parseCommonInitOptions,
        planAnalysisOptions,
        planBazelRc,
        planBazelVersion,
        planGitignore;
export 'src/pubspec.dart'
    show
        FlutterPluginInfo,
        PubspecDependency,
        PubspecInfo,
        knownFlutterPluginPlatforms,
        parsePubspecContent,
        parsePubspecFile,
        readFlutterMetadataProjectType,
        readLockPackageNames;
export 'src/starlark.dart'
    show
        balancedParenBody,
        commentText,
        escapeStarlarkString,
        exportsLockFile,
        extractUseRepos,
        hasFlutterRulesDirective,
        nonCommentLines,
        quoteDelimiter,
        sanitizeIdentifier,
        stripStarlarkComments;
export 'src/workspace.dart'
    show
        InitProjectException,
        findWorkspaceRoot,
        legacyWorkspaceFile,
        readBuildFile,
        readIfExists;
