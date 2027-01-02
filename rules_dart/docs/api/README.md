# `rules_dart` API reference

Generated from `starlark_doc_extract` metadata. [Back to rules_dart README](../../README.md).

Regenerate with `bazel run //docs:render_api_docs` inside `rules_dart/`.

## Files

| File | Summary |
| --- | --- |
| [`@rules_dart//dart/pub/plan:defs.bzl`](pub_plan_defs.md) | A test that a shipped pub plan plans exactly the hosted entries of its lock. |
| [`@rules_dart//dart/pub:defs.bzl`](pub_defs.md) | Pub.dev package management and lockfile verification. |
| [`@rules_dart//dart/pub:extensions.bzl`](pub_extensions.md) | Module extension for declaring pub.dev package dependencies. |
| [`@rules_dart//dart:analyze.bzl`](analyze.md) | The `dart_analyze` aspect: `dart analyze` and `dart format` for every Dart target a test run names. |
| [`@rules_dart//dart:defs.bzl`](defs.md) | Rules for building, testing, and analyzing Dart code. |
| [`@rules_dart//dart:extensions.bzl`](extensions.md) | Extensions for bzlmod. |
| [`@rules_dart//dart:ide.bzl`](ide.md) | Public aspect for IDE package config and generated Dart file discovery. |
| [`@rules_dart//dart:providers.bzl`](providers.md) | Providers for Dart rules. |
| [`@rules_dart//dart:repositories.bzl`](repositories.md) | Declare runtime dependencies |
| [`@rules_dart//dart:toolchain.bzl`](toolchain.md) | This module implements the Dart SDK toolchain rule. |
| [`@rules_dart//dart:utils.bzl`](utils.md) | Public utility functions for Dart rules. |

## Runnable targets

| Target | Purpose | Example |
| --- | --- | --- |
| `@rules_dart//dart` | Runs the Dart CLI from the registered Dart SDK toolchain. | `bazel run @rules_dart//dart -- --version` |
| `@rules_dart//dart/pub/plan:plan` | Writes and checks the precomputed pub plan shipped with a lock file. | `bazel run @rules_dart//dart/pub/plan -- write --lock pubspec.lock --out pub_plan.json` |

## Flags

| Flag | Kind | Default | Status |
| --- | --- | --- | --- |
| `@rules_dart//dart:analysis_config` | `label_flag` | `"//dart/private:empty_analysis_config"` | stable |
| `@rules_dart//dart:analyzer_fix_outputs` | `bool_flag` | `True` | stable |
| `@rules_dart//dart:analyzer_split_summaries` | `bool_flag` | `False` | experimental |
| `@rules_dart//dart:analyzer_summaries` | `bool_flag` | `True` | experimental |
| `@rules_dart//dart:analyzer_summary_tool` | `label_flag` | `"@rules_dart_tools//:analyzer_summary"` | experimental |
| `@rules_dart//dart:auto_binary_mode` | `string_flag` | `"kernel"` | stable |
| `@rules_dart//dart:build_runner_dep_outlines` | `bool_flag` | `False` | experimental |
| `@rules_dart//dart:closed_outlines` | `bool_flag` | `False` | experimental |
| `@rules_dart//dart:dart_test_part` | `bool_flag` | `True` | stable |
| `@rules_dart//dart:extra_dart_defines` | `dart_defines_flag` | `[]` | stable |
| `@rules_dart//dart:fix_codes` | `repeatable_string_flag` | `[]` | stable |
| `@rules_dart//dart:hook_android_api` | `int_flag` | `24` | stable |
| `@rules_dart//dart:jit_snapshot_fallback` | `bool_flag` | `False` | stable |
| `@rules_dart//dart:jit_snapshot_lock_timeout` | `int_flag` | `300` | stable |
| `@rules_dart//dart:library_vm_modules` | `bool_flag` | `True` | stable |
| `@rules_dart//dart:link_modules` | `bool_flag` | `True` | stable |
| `@rules_dart//dart:refused_dart_libraries` | `refused_dart_libraries_flag` | `[]` | stable |
| `@rules_dart//dart:reload_compiler` | `bool_flag` | `False` | experimental |
| `@rules_dart//dart:shared_test_part` | `bool_flag` | `False` | experimental |
| `@rules_dart//dart:test_runner_snapshot` | `bool_flag` | `True` | stable |
| `@rules_dart//dart:test_suite_host` | `bool_flag` | `True` | stable |
| `@rules_dart//dart:vm_options` | `repeatable_string_flag` | `[]` | stable |
| `@rules_dart//dart:web_test_compiler` | `string_flag` | `"dart2js"` | experimental |

## Symbols

| Symbol | Kind | File | Summary |
| --- | --- | --- | --- |
| [`DartAnalysisOptionsInfo`](providers.md#dartanalysisoptionsinfo) | provider | `@rules_dart//dart:providers.bzl` | An `analysis_options.yaml` together with the packages its `include:` directives resolve against. |
| [`DartAnalyzableInfo`](providers.md#dartanalyzableinfo) | provider | `@rules_dart//dart:providers.bzl` | An executable target's analyzable closure: everything the `dart_analyze` aspect and `dart_fix` need to stage a project around its entrypoint. |
| [`DartCodeAssetInfo`](providers.md#dartcodeassetinfo) | provider | `@rules_dart//dart:providers.bzl` | A native code asset (a Bazel-built dynamic library) bound to the Dart `@Native`/`@DefaultAsset` asset id the owning package uses. |
| [`DartCompileInfo`](providers.md#dartcompileinfo) | provider | `@rules_dart//dart:providers.bzl` | Information about a compiled Dart output. |
| [`DartDataAssetInfo`](providers.md#dartdataassetinfo) | provider | `@rules_dart//dart:providers.bzl` | Data assets: files a Dart program reads at run time by asset id, the counterpart of `DartCodeAssetInfo` for data rather than native code. |
| [`DartDefinesInfo`](utils.md#dartdefinesinfo) | provider | `@rules_dart//dart:utils.bzl` | A set of Dart environment declarations, written by an action as one `-DKEY=VALUE` line each. |
| [`DartImportCheckInfo`](providers.md#dartimportcheckinfo) | provider | `@rules_dart//dart:providers.bzl` | The strict-layering check results of a target and every library below it. |
| [`DartInfo`](providers.md#dartinfo) | provider | `@rules_dart//dart:providers.bzl` | Information about a Dart library's sources and transitive dependencies. |
| [`DartKernelInfo`](providers.md#dartkernelinfo) | provider | `@rules_dart//dart:providers.bzl` | A library's module, and the modules its closure links against. |
| [`DartPackageConfigInfo`](providers.md#dartpackageconfiginfo) | provider | `@rules_dart//dart:providers.bzl` | A generated `package_config.json` file that maps `package:` URIs to source locations. |
| [`DartPackageInfo`](providers.md#dartpackageinfo) | provider | `@rules_dart//dart:providers.bzl` | Record of a single Dart package in the build graph, carried in depsets within DartInfo. |
| [`DartPackageMetadataInfo`](providers.md#dartpackagemetadatainfo) | provider | `@rules_dart//dart:providers.bzl` | The two facts a Dart package states about itself: its name and the language version its sources are written against. |
| [`DartRecordedUsesInfo`](providers.md#dartrecordedusesinfo) | provider | `@rules_dart//dart:providers.bzl` | The uses of `@RecordUse` definitions the compiler recorded while building an executable: which annotated classes were instantiated with which constant fields, which annotated static methods were called with which constant arguments. |
| [`DartSdkInfo`](toolchain.md#dartsdkinfo) | provider | `@rules_dart//dart:toolchain.bzl` | Information about the Dart SDK provided by the toolchain. |
| [`DartTestRunnerInfo`](providers.md#darttestrunnerinfo) | provider | `@rules_dart//dart:providers.bzl` | The `package:test` runner built from a `package:test` library. |
| [`DartTestRunnerSnapshotInfo`](providers.md#darttestrunnersnapshotinfo) | provider | `@rules_dart//dart:providers.bzl` | The app-JIT snapshot of a `package:test` runner, or `None` where it cannot be built. |
| [`add_library_digest_args`](utils.md#add_library_digest_args) | function | `@rules_dart//dart:utils.bzl` | Adds a module compile's library-digest flags to its request. |
| [`add_module_source_args`](utils.md#add_module_source_args) | function | `@rules_dart//dart:utils.bzl` | Adds a module's sources to its compile request. |
| [`add_package_records`](utils.md#add_package_records) | function | `@rules_dart//dart:utils.bzl` | Adds a module's package records to its worker request. |
| [`build_runner_sdk_summary`](defs.md#build_runner_sdk_summary) | rule | `@rules_dart//dart:defs.bzl` | The SDK summary `build_runner`'s analyzer reads, made once with the runner's own analyzer. |
| [`canonical_dart_defines`](utils.md#canonical_dart_defines) | function | `@rules_dart//dart:utils.bzl` | One entry per key, the last one written winning as with `-D`, sorted by key. |
| [`collect_native_assets`](utils.md#collect_native_assets) | function | `@rules_dart//dart:utils.bzl` | Merges `DartInfo.transitive_native_assets` across deps. |
| [`collect_packages`](utils.md#collect_packages) | function | `@rules_dart//dart:utils.bzl` | Collect unique DartPackageInfo providers from transitive deps. |
| [`collect_transitive_resources`](utils.md#collect_transitive_resources) | function | `@rules_dart//dart:utils.bzl` | Collect all transitive `resources` files from DartInfo deps. |
| [`collect_transitive_srcs`](utils.md#collect_transitive_srcs) | function | `@rules_dart//dart:utils.bzl` | Collect all transitive source files from DartInfo deps. |
| [`colocate_entrypoint`](utils.md#colocate_entrypoint) | function | `@rules_dart//dart:utils.bzl` | Assembles an entrypoint `main` with its own generated sibling sources. |
| [`colocate_packages`](utils.md#colocate_packages) | function | `@rules_dart//dart:utils.bzl` | Assembles each package's split source/generated files into one directory. |
| [`dart`](extensions.md#dart) | module extension | `@rules_dart//dart:extensions.bzl` | Installs a Dart SDK toolchain. |
| [`dart_analysis_config`](defs.md#dart_analysis_config) | rule | `@rules_dart//dart:defs.bzl` | Lists a repository's analysis options for the `dart_analyze` aspect, `dart_fix` and `dart_format`. |
| [`dart_analysis_options`](defs.md#dart_analysis_options) | rule | `@rules_dart//dart:defs.bzl` | An `analysis_options.yaml` bundled with the packages its `include:` directives resolve against. |
| [`dart_analysis_test`](defs.md#dart_analysis_test) | test rule | `@rules_dart//dart:defs.bzl` | Runs the `dart_analyze` aspect's checks on targets `bazel test //...` cannot reach. |
| [`dart_analyzable_info`](utils.md#dart_analyzable_info) | function | `@rules_dart//dart:utils.bzl` | Builds a `DartAnalyzableInfo` for an executable target. |
| [`dart_analyzable_info_with_package`](utils.md#dart_analyzable_info_with_package) | function | `@rules_dart//dart:utils.bzl` | Builds a `DartAnalyzableInfo` for an executable that contributes a package. |
| [`dart_analyze`](analyze.md#dart_analyze) | aspect | `@rules_dart//dart:analyze.bzl` | Runs `dart analyze` and `dart format` on a Dart target's own files; see `@rules_dart//dart:analyze.bzl`. |
| [`dart_binary`](defs.md#dart_binary) | macro | `@rules_dart//dart:defs.bzl` | The `dart_binary` rule, a member of its project's package by default. |
| [`dart_binary_bundle`](defs.md#dart_binary_bundle) | rule | `@rules_dart//dart:defs.bzl` | Assembles a standalone directory containing `bin/<exe>` and `lib/<libraries>` for a `dart_binary`. |
| [`dart_build_runner`](defs.md#dart_build_runner) | macro | `@rules_dart//dart:defs.bzl` | Builds a Dart package's generated files with the builders in the lock. |
| [`dart_code_asset`](defs.md#dart_code_asset) | rule | `@rules_dart//dart:defs.bzl` | Binds a native dynamic library — a Bazel-built `cc_shared_library` or a pinned prebuilt file — to a Dart code-asset id, for a `dart_library`'s `code_assets` (or a `dart_test`/`dart_binary`'s). |
| [`dart_cross_repositories`](repositories.md#dart_cross_repositories) | repository rule | `@rules_dart//dart:repositories.bzl` | Fetch the cross-compilation SDK artifacts (gen_snapshot and dartaotruntime) for a given version, host platform, and target platform |
| [`dart_fix`](defs.md#dart_fix) | executable rule | `@rules_dart//dart:defs.bzl` | Applies `dart fix` to a Dart target's own sources, under the options `@rules_dart//dart:analysis_config` names. |
| [`dart_format`](defs.md#dart_format) | executable rule | `@rules_dart//dart:defs.bzl` | Formats Dart files in the workspace under `bazel run`, each with the settings of the nearest `analysis_options.yaml` that `@rules_dart//dart:analysis_config` lists — the ones the `dart_analyze` aspect's format check applies. |
| [`dart_ide_files`](ide.md#dart_ide_files) | aspect | `@rules_dart//dart:ide.bzl` | Collects Dart package roots and generated Dart files for IDE configuration. |
| [`dart_info`](utils.md#dart_info) | function | `@rules_dart//dart:utils.bzl` | Builds a `DartInfo` for a library, merging its dependencies' closures. |
| [`dart_info_multi`](utils.md#dart_info_multi) | function | `@rules_dart//dart:utils.bzl` | Builds a `DartInfo` for a library that owns several packages at once. |
| [`dart_info_no_package`](utils.md#dart_info_no_package) | function | `@rules_dart//dart:utils.bzl` | Builds a `DartInfo` for a target that contributes no Dart package. |
| [`dart_js_binary`](defs.md#dart_js_binary) | rule | `@rules_dart//dart:defs.bzl` | Compiles a Dart web application to JavaScript via `dart compile js`. |
| [`dart_kernel_module_aspect`](utils.md#dart_kernel_module_aspect) | aspect | `@rules_dart//dart:utils.bzl` | Compiles each `dart_library` in a modular executable's or test's closure to a `.kmod` directory. |
| [`dart_library`](defs.md#dart_library) | macro | `@rules_dart//dart:defs.bzl` | The `dart_library` rule, with its project's language version by default. |
| [`dart_link_hook`](defs.md#dart_link_hook) | rule (experimental) | `@rules_dart//dart:defs.bzl` | Runs the `hook/link.dart` of each package in `deps` over an executable's recorded uses and collects the data assets they emit. |
| [`dart_link_hook_actions`](utils.md#dart_link_hook_actions) | function | `@rules_dart//dart:utils.bzl` | Registers the link-hook actions for a closure; what `dart_link_hook` runs. |
| [`dart_module_compiler_sources`](repositories.md#dart_module_compiler_sources) | repository rule (experimental) | `@rules_dart//dart:repositories.bzl` | Fetches the source closure the module compiler of one Dart SDK version is built from, from a row its caller gives. |
| [`dart_package_identity`](utils.md#dart_package_identity) | function | `@rules_dart//dart:utils.bzl` | The package a target contributes to the build. |
| [`dart_package_member`](defs.md#dart_package_member) | rule | `@rules_dart//dart:defs.bzl` | Declares one member package of a multi-package `dart_library`. |
| [`dart_package_metadata`](defs.md#dart_package_metadata) | rule | `@rules_dart//dart:defs.bzl` | Declares a Dart package's name and language version once, for every rule that builds part of it. |
| [`dart_register_toolchains`](repositories.md#dart_register_toolchains) | macro | `@rules_dart//dart:repositories.bzl` | Convenience macro for setting up Dart SDK repositories. |
| [`dart_repositories`](repositories.md#dart_repositories) | repository rule | `@rules_dart//dart:repositories.bzl` | Fetch the Dart SDK for a given version and platform |
| [`dart_source_set`](defs.md#dart_source_set) | rule | `@rules_dart//dart:defs.bzl` | Assembles Dart sources (hand-written + generated) into one tree-artifact directory. |
| [`dart_test`](defs.md#dart_test) | macro | `@rules_dart//dart:defs.bzl` | The `dart_test` rule, run as `dart test` runs it by default. |
| [`dart_test_group`](defs.md#dart_test_group) | macro (experimental) | `@rules_dart//dart:defs.bzl` | Runs the files of several `dart_test` targets in one `package:test` process. |
| [`dart_test_kernel`](utils.md#dart_test_kernel) | rule | `@rules_dart//dart:utils.bzl` | Compiles a test to the kernel that `dart_test` runs under the `package:test` runner, without a runner of its own. |
| [`dart_test_package`](utils.md#dart_test_package) | rule | `@rules_dart//dart:utils.bzl` | `package:test` as a dependency, carrying the runner built from it. |
| [`dart_test_runner_binary`](utils.md#dart_test_runner_binary) | executable rule | `@rules_dart//dart:utils.bzl` | A `package:test` runner: `dart_binary` (same attributes). |
| [`dart_test_runner_main`](utils.md#dart_test_runner_main) | rule | `@rules_dart//dart:utils.bzl` | Writes the entrypoint the `package:test` runner is compiled from. |
| [`dart_test_runner_snapshot`](utils.md#dart_test_runner_snapshot) | rule | `@rules_dart//dart:utils.bzl` | Runs one training test under the `package:test` runner and keeps the app-JIT snapshot that run writes. |
| [`dart_toolchain`](toolchain.md#dart_toolchain) | rule | `@rules_dart//dart:toolchain.bzl` | Defines a Dart SDK toolchain. |
| [`dart_wasm_binary`](defs.md#dart_wasm_binary) | rule | `@rules_dart//dart:defs.bzl` | Compiles a Dart web application to WebAssembly via `dart compile wasm`. |
| [`dart_web_test`](defs.md#dart_web_test) | test rule | `@rules_dart//dart:defs.bzl` | Compiles a `package:test` suite to JavaScript and runs it in the pinned headless Chrome, so tests using `package:web` or `dart:js_interop` run without a browser on the machine. |
| [`declare_dart_sdk_toolchains`](toolchain.md#declare_dart_sdk_toolchains) | function | `@rules_dart//dart:toolchain.bzl` | Declares SDK filegroups and `dart_toolchain` targets over an extracted Dart SDK. |
| [`declare_hooks`](utils.md#declare_hooks) | function | `@rules_dart//dart:utils.bzl` | Declares what a library's hooks produce, before its `DartInfo` exists. |
| [`declare_library_digests`](utils.md#declare_library_digests) | function | `@rules_dart//dart:utils.bzl` | Declares the library digests a module compile writes beside its outline. |
| [`dep_kernels_or_none`](utils.md#dep_kernels_or_none) | function | `@rules_dart//dart:utils.bzl` | The `DartKernelInfo` of each dependency, or None if any lacks one. |
| [`dep_library_digests`](utils.md#dep_library_digests) | function | `@rules_dart//dart:utils.bzl` | The `DartKernelInfo.library_digests` of each of `dep_kernels` that has them. |
| [`derive_lib_root`](utils.md#derive_lib_root) | function | `@rules_dart//dart:utils.bzl` | Derive the library root path (short_path-based, without /lib suffix). |
| [`derive_package_name`](utils.md#derive_package_name) | function | `@rules_dart//dart:utils.bzl` | Derive the Dart package name from rule attributes and label. |
| [`duplicated_source`](utils.md#duplicated_source) | function | `@rules_dart//dart:utils.bzl` | The source a modular executable cannot compile, or None. |
| [`duplicated_source_message`](utils.md#duplicated_source_message) | function | `@rules_dart//dart:utils.bzl` | What a user reads when one source belongs to two targets: which, and what to change. |
| [`duplicated_source_owners`](utils.md#duplicated_source_owners) | function | `@rules_dart//dart:utils.bzl` | The source a modular executable cannot compile, and the targets that list it, or None. |
| [`entry_point_library`](utils.md#entry_point_library) | function | `@rules_dart//dart:utils.bzl` | The library in `deps` that lists `main` among its own sources, or None. |
| [`entry_source_uri`](utils.md#entry_source_uri) | function | `@rules_dart//dart:utils.bzl` | The URI an entry module's source is compiled under. |
| [`entry_sources`](utils.md#entry_sources) | function | `@rules_dart//dart:utils.bzl` | Pairs each entry file with the URI it is compiled under. |
| [`entry_sources_from_library`](utils.md#entry_sources_from_library) | function | `@rules_dart//dart:utils.bzl` | An entry module's sources once `main` comes from a library: no file of it. |
| [`executable_dart_defines`](utils.md#executable_dart_defines) | function | `@rules_dart//dart:utils.bzl` | The executable environment this configuration carries. |
| [`executable_defines_settings`](utils.md#executable_defines_settings) | function | `@rules_dart//dart:utils.bzl` | The settings an executable's `deps` edge writes. |
| [`find_kernel_module_tools`](utils.md#find_kernel_module_tools) | function | `@rules_dart//dart:utils.bzl` | Locates the files a module compile runs from, in an SDK. |
| [`first_per_package`](utils.md#first_per_package) | function | `@rules_dart//dart:utils.bzl` | Keeps the first record for each package name, in order. |
| [`generate_package_config`](utils.md#generate_package_config) | function | `@rules_dart//dart:utils.bzl` | Generate package_config.json content using short_path-based lib_root. |
| [`generate_package_config_content`](utils.md#generate_package_config_content) | function | `@rules_dart//dart:utils.bzl` | Generate package_config.json content string (prefix-based). |
| [`generate_stable_package_config`](utils.md#generate_stable_package_config) | function | `@rules_dart//dart:utils.bzl` | Generates a package_config.json whose roots are stable scheme URIs. |
| [`global_dart_defines`](utils.md#global_dart_defines) | function | `@rules_dart//dart:utils.bzl` | The `//dart:extra_dart_defines` flag's values, shared by every module of a build. |
| [`has_cross_pkg_cycle`](utils.md#has_cross_pkg_cycle) | function | `@rules_dart//dart:utils.bzl` | Whether a library or executable participates in a cross-target package split or cycle. |
| [`hook_errors`](utils.md#hook_errors) | function | `@rules_dart//dart:utils.bzl` | The error for a closure holding a package whose build hook cannot run. |
| [`hook_target`](utils.md#hook_target) | function | `@rules_dart//dart:utils.bzl` | The hook's target OS and architecture, in `package:code_assets` names. |
| [`kernel_compile_settings`](utils.md#kernel_compile_settings) | function | `@rules_dart//dart:utils.bzl` | The frontend settings every kernel compile of a build shares. |
| [`kernel_keep_args`](utils.md#kernel_keep_args) | function | `@rules_dart//dart:utils.bzl` | The worker's startup flag for the keep threshold of a module action. |
| [`kernel_link_action`](utils.md#kernel_link_action) | function | `@rules_dart//dart:utils.bzl` | Links an executable's or base module's kernel from reachable module kernels. |
| [`kernel_mnemonic`](utils.md#kernel_mnemonic) | function | `@rules_dart//dart:utils.bzl` | The mnemonic of a module of `sources`: `DartKernelBig` for a package of thousands of files. |
| [`kernel_module_action`](utils.md#kernel_module_action) | function | `@rules_dart//dart:utils.bzl` | Compiles one module with the SDK's module compiler. |
| [`kernel_module_inputs`](utils.md#kernel_module_inputs) | function | `@rules_dart//dart:utils.bzl` | What a module compile reads: its own sources and its closure. |
| [`kernel_module_options`](utils.md#kernel_module_options) | function | `@rules_dart//dart:utils.bzl` | How a module compile treats its sources. |
| [`kernel_module_outputs`](utils.md#kernel_module_outputs) | function | `@rules_dart//dart:utils.bzl` | What a module compile produces. |
| [`kernel_package_config`](utils.md#kernel_package_config) | function | `@rules_dart//dart:utils.bzl` | The package config a module or an entry compiles against. |
| [`kernel_packages_consistent`](utils.md#kernel_packages_consistent) | function | `@rules_dart//dart:utils.bzl` | Whether a closure's package records fit one multi-root URI per name. |
| [`kernel_tools_for`](utils.md#kernel_tools_for) | function | `@rules_dart//dart:utils.bzl` | The exec SDK's kernel tools for a rule, or None when modular compile cannot run. |
| [`kernel_uri`](utils.md#kernel_uri) | function | `@rules_dart//dart:utils.bzl` | Builds the `KERNEL_FILESYSTEM_SCHEME` URI of an exec-root-relative path. |
| [`library_kernel_info`](utils.md#library_kernel_info) | function | `@rules_dart//dart:utils.bzl` | The `DartKernelInfo` a `dart_library` provides. |
| [`library_kernel_options`](utils.md#library_kernel_options) | function | `@rules_dart//dart:utils.bzl` | How `library_kernel_info()` reaches the module's dependencies. |
| [`library_kernel_sources`](utils.md#library_kernel_sources) | function | `@rules_dart//dart:utils.bzl` | The library whose module `library_kernel_info()` compiles. |
| [`library_module_source`](utils.md#library_module_source) | function | `@rules_dart//dart:utils.bzl` | One source of a single-package library's module, as `kernel_module_inputs` takes it. |
| [`library_source_uri`](utils.md#library_source_uri) | function | `@rules_dart//dart:utils.bzl` | The `package:` URI of a library's own source. |
| [`link_hook_runner_attr`](utils.md#link_hook_runner_attr) | function | `@rules_dart//dart:utils.bzl` | The private attributes a rule calling `dart_link_hook_actions` declares. |
| [`modular_executable_kernel`](utils.md#modular_executable_kernel) | function | `@rules_dart//dart:utils.bzl` | Compiles an executable's entry module, then links it to `output`. |
| [`modular_executable_tools`](utils.md#modular_executable_tools) | function | `@rules_dart//dart:utils.bzl` | The tools an executable compiles its entry module with, or None when it compiles from sources. |
| [`module_compiler_sources`](toolchain.md#module_compiler_sources) | rule | `@rules_dart//dart:toolchain.bzl` | The source closure the module compiler of one Dart SDK version is built from. |
| [`multi_root_uri`](utils.md#multi_root_uri) | function | `@rules_dart//dart:utils.bzl` | The multi-root URI for a path, or for a package root. |
| [`native_assets_manifest`](utils.md#native_assets_manifest) | function | `@rules_dart//dart:utils.bzl` | Writes an app's native-assets manifest and bundles its libraries. |
| [`no_kernel_module`](utils.md#no_kernel_module) | function | `@rules_dart//dart:utils.bzl` | The `DartKernelInfo` of a library that compiles no module and is not modular. |
| [`owned_package_records`](utils.md#owned_package_records) | function | `@rules_dart//dart:utils.bzl` | Returns every `DartPackageInfo` record the `DartInfo` itself owns. |
| [`package_of_source`](utils.md#package_of_source) | function | `@rules_dart//dart:utils.bzl` | The `package_name` of the deepest `DartPackageInfo` whose `lib/` contains `short_path`, or None. |
| [`parse_data_asset_ids`](utils.md#parse_data_asset_ids) | function | `@rules_dart//dart:utils.bzl` | Splits declared data asset ids into package and name. |
| [`parse_semver`](pub_defs.md#parse_semver) | function | `@rules_dart//dart/pub:defs.bzl` | Parses a semver string into a comparable tuple. |
| [`pinned_download`](utils.md#pinned_download) | macro | `@rules_dart//dart:utils.bzl` | Fetches a file only when `sha256` pins it, like `ctx.download`. |
| [`pinned_download_and_extract`](utils.md#pinned_download_and_extract) | macro | `@rules_dart//dart:utils.bzl` | Fetches and extracts an archive only when `sha256` pins it. |
| [`plan_scope_sccs`](pub_extensions.md#plan_scope_sccs) | function | `@rules_dart//dart/pub:extensions.bzl` | Plans the merges of one lock scope from its packages' dependency names. |
| [`pub`](pub_extensions.md#pub) | module extension | `@rules_dart//dart/pub:extensions.bzl` | Declares pub.dev package dependencies for download and use as dart_library targets. |
| [`pub_lock_test`](pub_defs.md#pub_lock_test) | test rule | `@rules_dart//dart/pub:defs.bzl` | Checks offline that `pubspec.yaml` and `pubspec.lock` agree, as the Bazel form of `dart pub get --enforce-lockfile`. |
| [`pub_package`](pub_defs.md#pub_package) | repository rule | `@rules_dart//dart/pub:defs.bzl` | Downloads a pub.dev package and generates a dart_library BUILD target. |
| [`pub_plan_test`](pub_plan_defs.md#pub_plan_test) | macro | `@rules_dart//dart/pub/plan:defs.bzl` | Checks each plan against its lock (`bazel run @rules_dart//dart/pub/plan -- check`). |
| [`register_hook_actions`](utils.md#register_hook_actions) | function | `@rules_dart//dart:utils.bzl` | Registers the build hook compile and run of one package. |
| [`resolve_pub_packages`](pub_extensions.md#resolve_pub_packages) | function | `@rules_dart//dart/pub:extensions.bzl` | Validates and resolves `pub.package` and `pub.from_lock` declarations. |
| [`runfiles_path`](utils.md#runfiles_path) | function | `@rules_dart//dart:utils.bzl` | Convert a File to its runfiles-relative path. |
| [`scc_member_entries`](pub_extensions.md#scc_member_entries) | function | `@rules_dart//dart/pub:extensions.bzl` | Builds the merged repository's member entries for `members_json`. |
| [`semver_gt`](pub_defs.md#semver_gt) | function | `@rules_dart//dart/pub:defs.bzl` | Compares two semver strings. |
| [`shared_source_scan_needed`](utils.md#shared_source_scan_needed) | function | `@rules_dart//dart:utils.bzl` | Whether a program has to expand its closure's sources to find one that two targets list. |
| [`stable_entry_path`](utils.md#stable_entry_path) | function | `@rules_dart//dart:utils.bzl` | Returns the stable path of an entrypoint given by its exec path. |
| [`stable_path`](utils.md#stable_path) | function | `@rules_dart//dart:utils.bzl` | Returns the path a stable URI names, for a `short_path` or an exec path. |
| [`touch_scanner_runtime_label`](pub_extensions.md#touch_scanner_runtime_label) | function | `@rules_dart//dart/pub:extensions.bzl` | Resolves the scanner runtime label so cold and warm lockfiles stay byte-identical. |
