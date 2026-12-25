/// The first measurement of the actions of `e2e/ios_spm_model`'s `//:app` (`-c dbg --ios_multi_cpus=sim_arm64`,
/// the app's configuration only), per mnemonic, from `actions_check shape --write=true`, measured with Xcode
/// 27.2. It is an upper bound: a count more than 5 % above it fails `actions_check shape`, a lower count passes
/// (the count depends on the Xcode: 26.6 has fewer `FileWrite` and `SwiftCompileModuleInterface`). Raise a
/// number in the commit that makes the build do more.
/// `e2e/ios_spm_model/actions_budget.txt` is a different, looser bound (an upper one for seven mnemonics).
/// `DartKernel` and the outline `Symlink`s include one fix-up per shared debug module: the app's version defines
/// (`FLUTTER_BUILD_NAME`/`NUMBER`) are part of its environment, so each module is checked against them. Most
/// are copies; `package:flutter`, whose `appBuildName` reads them, compiles again.
/// The module outlines are published by symlink actions now (#906): the 25 `DartOutlineStable` copies (8 shared
/// and 17 version fix-ups) moved into `Symlink` (24 + 25), not measured again.
/// `FlutterApplePlistValues` (1 action, #476) renders declared `Info.plist` variables before `FlutterPlistMerge`.
/// `FileWrite` 69 -> 81 (#1339): each module compile writes its closure (`<module>.closure`) to a file.
/// `DartKernelLink` 1 -> 4 (#1701): `sky_engine`, `vector_math` and `web` have 64 or more sources, so each
/// declares the part its tests share. An app build declares these links and does not run them.
/// Actions of the Dart toolchain repositories and targets (`DartQuietVm`,
/// `DartPatchSnapshot`, `ExecutableSymlink`) are left out by owner label in
/// `countShapeActions`.
library;

/// `Mnemonic count` lines.
const String shapeBudget = '''
Action 1
AppleRunnerObjcCheck 1
AssetCatalogCompile 1
BundleApp 1
CompileRootInfoPlist 1
CppArchive 21
CppCompile 9
CppModuleMap 38
CreateCombinedDossierZip 1
DartImportCheck 1
DartKernel 26
DartKernelLink 4
FileWrite 81
FlutterAppVersion 1
FlutterAppleBundleVersion 1
FlutterAppleInfoPlistVersion 1
FlutterApplePlistValues 1
FlutterAssets 1
FlutterIOSDebugAssets 1
FlutterIOSStubDylib 1
FlutterIpadAppIcon 1
FlutterPlistMerge 1
GenerateCodesigningDossier 1
Genrule 2
ImportedDynamicFrameworkProcessor 2
ObjcCompile 147
ObjcLink 1
ProcessAndSign 1
ProcessDEREntitlements 1
ProcessEntitlementsFiles 1
ProcessSimulatorEntitlementsFile 1
RepoMappingManifest 1
RunfilesTree 1
SolibSymlink 2
SourceSymlinkManifest 1
StoryboardCompile 2
StoryboardLink 2
SwiftCompile 4
SwiftCompileModuleInterface 22
SwiftDumpAST 4
SwiftPrecompileCModule 295
SwiftStdlibCopy 1
Symlink 49
SymlinkTree 1
TemplateExpand 2
TranslateBuildInfo 4
''';
