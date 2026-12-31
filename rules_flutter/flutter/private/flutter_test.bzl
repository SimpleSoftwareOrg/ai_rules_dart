"""Flutter test runner rule.

Compiles a Flutter test entry point to a kernel `.dill` and runs it under
`flutter_tester`, the headless Flutter engine. Tests interact with the test
runner via the same `package:test_api/backend.dart` `RemoteListener`
protocol that `flutter test` uses, so widget tests that initialize
`TestWidgetsFlutterBinding` (every `testWidgets`, every golden, the live
binding) work.

Wire-up:
  1. Bazel writes a per-target bootstrap `<name>_bootstrap.dart` that imports
     the user's test as `test`, then calls `RemoteListener.start(() => test.main)`
     and pipes the resulting StreamChannel over a WebSocket to the runner. When
     the suite carries `package:flutter_test`, the same callback installs the
     golden-file comparator, exactly where `flutter test` installs its own —
     see `flutter/private/goldens/comparator.dart`.
  2. The user's test + bootstrap are compiled together to a kernel `.dill` via
     the standard frontend_server (debug platform dill, `--enable-asserts`).
  3. The runner binary spawns `flutter_tester` with the dill, hosts a localhost
     WebSocket harness, drives the `package:test` MultiChannel protocol, and
     reports per-test pass/fail.

Coverage: when `bazel coverage` sets `COVERAGE_OUTPUT_FILE`, the runner
launches `flutter_tester` with the VM service enabled and collects source
reports via JSON-RPC, writing LCOV.

Usage:
    flutter_test(
        name = "widget_test",
        main = "test/widget_test.dart",
        deps = [
            "@deps//:flutter",
            "@deps//:flutter_test",
            "//:my_app_lib",
        ],
    )

The user's `deps` must transitively expose `package:flutter_test` (and
therefore `package:test_api`) so the generated bootstrap compiles.

Golden files: `matchesGoldenFile('goldens/x.png')` reads
`<dir of the test's main>/goldens/x.png` out of runfiles, so every golden has
to be a declared input — list them in `data`. Regenerate with
`bazel run //<pkg>:<target> -- --update-goldens`, which writes back to the
source tree; the same flag under `bazel test` is refused, because a test action
cannot write there.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@flutter_pub_hubs//:hubs.bzl", "PUB_HUBS")
load("@rules_dart//dart:providers.bzl", "DartInfo")
load(
    "@rules_dart//dart:utils.bzl",
    "collect_transitive_srcs",
    "dart_info_no_package",
    "derive_lib_root",
)

# buildifier: disable=bzl-visibility
load(
    "@rules_dart//dart/internal:utils.bzl",
    "COVERAGE_MAP_TOOLCHAINS",
    "MODULAR_KERNEL_ATTRS",
    "MODULAR_KERNEL_TOOLCHAINS",
    "dart_analyzable_info_with_package",
    "dart_package_identity",
    "entry_point_library",
    "write_coverage_files",
    "write_generated_list",
)
load(
    "//flutter/private:app_entrypoint.bzl",
    "APP_SCHEME",
    "app_main_location",
    "synthesize_app_package",
)
load("//flutter/private:code_assets.bzl", "FLUTTER_CODE_ASSETS_ATTRS", "flutter_code_assets")
load(
    "//flutter/private:common.bzl",
    "COPY_TO_DIRECTORY_TOOLCHAINS",
    "FLUTTER_APPLICATION_ATTRS",
    "FLUTTER_DEPS_DOC",
    "LIBRARY_TAGS_TOOL_ATTR",
    "PLATFORM_CONSTRAINT_ATTRS",
    "check_hook_errors",
    "declare_flutter_assets_dir",
    "extract_library_tags_action",
)
load(
    "//flutter/private:flutter_bundle.bzl",
    "BUNDLE_ATTRS",
    "FlutterPubPackagesInfo",
    "app_version",
    "app_version_outputs",
    "flutter_bundle",
    "hub_packages_of_deps",
)
load("//flutter/private:flutter_defines_files.bzl", "apart_modules_transition", "defines_transition", "test_modules_transition")
load(
    "//flutter/private:flutter_kernel_module.bzl",
    "FlutterKernelModuleInfo",
    "compile_flutter_modular_test_kernel",
    "flutter_app_kernel_module_aspect",
    "flutter_closure_packages",
    "flutter_kernel_module_aspect",
    "flutter_module_tools",
    "module_deps_of",
)
load(
    "//flutter/private:flutter_test_common.bzl",
    _FlutterTestSuiteInfo = "FlutterTestSuiteInfo",
    _can_bootstrap = "can_bootstrap",
    _find_test_config = "find_test_config",
    _flutter_test_bootstrap_action = "flutter_test_bootstrap_action",
    _flutter_test_runner = "flutter_test_runner",
    _make_bootstrap_content = "make_bootstrap_content",
    _make_test_artifacts = "make_test_artifacts",
    _make_test_selection = "make_test_selection",
)
load(
    "//flutter/private:layering_check.bzl",
    "LAYERING_CHECK_ASPECT",
    "LAYERING_CHECK_ATTRS",
    "LAYERING_CHECK_TOOLCHAINS",
    "layering_check",
)
load("//flutter/private:validation.bzl", "validate_dart_defines")

visibility(["//flutter/..."])

# Re-exported from `//flutter/private:flutter_test_common.bzl`, which holds the
# bootstrap implementation both test rules share. Kept under this name so
# existing loads of `make_bootstrap_content` from this module keep working.
make_bootstrap_content = _make_bootstrap_content

def _flutter_test_sdk_info(ctx):
    flutter_toolchain = ctx.toolchains["@rules_flutter//flutter:toolchain_type"]
    flutter_sdk_info = flutter_toolchain.flutter_sdk_info

    if not flutter_sdk_info.flutter_tester:
        fail(
            "flutter_test requires the active Flutter toolchain to provide a " +
            "flutter_tester binary; the resolved toolchain has none. This is " +
            "typically the case for cross-compile-only configurations — " +
            "build the test target with the host platform.",
        )
    return flutter_sdk_info

def _check_flutter_test_deps(ctx, closure):
    if not _can_bootstrap(ctx.attr.deps, closure.names):
        fail((
            "flutter_test target {name} must depend on package:flutter_test " +
            "(or at minimum package:test_api). Add `@<hub>//:flutter_test` " +
            "to deps so the generated bootstrap can import RemoteListener."
        ).format(name = ctx.label.name))

    # Same contract as `flutter_application`: a package whose build hook
    # cannot run (a member of a merged pub dependency cycle) would leave the
    # manifest below quietly one entry short.
    hook_err = check_hook_errors(ctx.label, ctx.attr.deps, closure.raw)
    if hook_err != None:
        fail(hook_err)

def _project_dir(ctx):
    # The test's project directory as a `short_path` (`""` at the workspace
    # root, `../<repo>/...` in another repository): the `pubspec`'s directory,
    # or the package's without one. `flutter_tester` runs there, as under
    # `flutter test`.
    if ctx.file.pubspec:
        return ctx.file.pubspec.short_path.rpartition("/")[0]
    if ctx.label.workspace_name:
        return "/".join(["..", ctx.label.workspace_name] + ([ctx.label.package] if ctx.label.package else []))
    return ctx.label.package

def _flutter_test_native_assets(ctx):
    # The closure's code assets, as for `flutter_application`; the test runs
    # out of runfiles, so the manifest names each library by its path there,
    # relative to the project directory the tester runs in.
    return flutter_code_assets(ctx, runfiles = True, runfiles_cwd = _project_dir(ctx))

def _flutter_test_sources(ctx, closure):
    # Per-target bootstrap. Imports the user's test via its `package:` URI when
    # `main` sits under `<lib_root>/lib/` (the URI of the library in `deps` that
    # lists it, when one does) and via `org-dartlang-app:///<stable_path>`
    # otherwise. Written by the shared helper, which also stages the golden
    # comparator next to it (a symlink) exactly when the suite carries
    # `package:flutter_test`.
    lib_root = derive_lib_root(ctx.label.workspace_root, ctx.label.package)
    bootstrap = ctx.actions.declare_file(ctx.label.name + "_bootstrap.dart")
    entry_point = entry_point_library(ctx.file.main, module_deps_of(ctx))
    test_import = entry_point.uri if entry_point != None else app_main_location(ctx.attr.package_name, lib_root, ctx.file.main).uri

    # The project's `flutter_test_config.dart` nearest the test, which
    # `flutter test` wraps every test of the directory in.
    project_dir = ctx.file.pubspec.dirname if ctx.file.pubspec else "/".join([p for p in (ctx.label.workspace_root, ctx.label.package) if p])
    test_config = _find_test_config(ctx.file.main, ctx.files.srcs, project_dir)
    staged_comparator = _flutter_test_bootstrap_action(
        ctx,
        test_import,
        bootstrap,
        names = closure.names,
        test_config_uri = app_main_location(ctx.attr.package_name, lib_root, test_config).uri if test_config else None,
    )

    packages = closure.packages

    # Register the test's own package (when declared) so `package:<self>/foo`
    # imports inside test sources resolve across the multi-root `org-dartlang-app:///`
    # scheme without copying sources.
    packages = synthesize_app_package(
        ctx.label,
        packages,
        ctx.attr.package_name,
        lib_root,
        ctx.attr.language_version,
    )
    return struct(
        lib_root = lib_root,
        bootstrap = bootstrap,
        staged_comparator = staged_comparator,
        packages = packages,
        closure = closure,
        test_import = test_import,
        main_in_library = entry_point != None,
        test_config = test_config,
    )

def _flutter_test_kernel(ctx, flutter_sdk_info, sources, native_assets):
    # The test's kernel is its entry module linked with its closure's modules, compiled against the
    # debug platform dill with assertions kept (`AssertStatement` / `AssertInitializer` preserved in
    # `.flutter.kmod` / `.flutter_entry.kmod`, run under `flutter_tester --enable-checked-mode`).
    # A shape the modules cannot take fails at analysis; the code assets ride the entry module.
    kernel_dill = ctx.actions.declare_file(ctx.label.name + ".dill")
    own_files = [ctx.file.main] + [f for f in ctx.files.srcs if f != ctx.file.main]
    modular_tools = flutter_module_tools(ctx, flutter_sdk_info, own_files, sources.packages, closure = sources.closure)

    # `FLUTTER_BUILD_NAME` and `FLUTTER_BUILD_NUMBER`, as `flutter test` passes them on 3.47 and later:
    # the test's `build_name` and `build_number`, else its pubspec's `version` (not the flags, which
    # `flutter test` does not take either). Only the entry module reads them; the closure's modules
    # stay the ones every test and app shares.
    version_defines = app_version_outputs(ctx, flutter_sdk_info, app_version(ctx), defines = True).defines
    base_dill, part, whole_kernel_dill = compile_flutter_modular_test_kernel(
        ctx,
        flutter_sdk_info,
        modular_tools,
        sources.bootstrap,
        sources.staged_comparator,
        sources.lib_root,
        sources.packages,
        kernel_dill,
        native_assets = native_assets.manifest if native_assets.any else None,
        version_defines = version_defines,
    )
    return struct(
        kernel_dill = kernel_dill,
        whole_kernel_dill = whole_kernel_dill,
        base_dill = base_dill,
        part = part,
        version_defines = version_defines,
    )

_NO_TEST_ASSETS = Label("//flutter/private:no_test_assets")

def _shared_test_assets(ctx, native_assets):
    # The shared `flutter_assets/` tree to run with instead of bundling one,
    # or None to bundle the test's own. Tests with code assets always bundle
    # their own so `NativeAssetsManifest.json` lands in `flutter_assets/`.
    if native_assets.any:
        return None
    if ctx.attr.test_assets != None:
        if ctx.attr.test_assets.label == _NO_TEST_ASSETS:
            return None

        # lint-allow: depset-flatten test_assets names one flutter_test_assets target whose DefaultInfo is a single tree artifact
        files = ctx.attr.test_assets[DefaultInfo].files.to_list()
        if len(files) != 1:
            fail("%s: `test_assets` must name one `flutter_test_assets` target." % ctx.label)
        return files[0]

    # The tree `//flutter:test_assets` names, for a test with nothing of its
    # own to bundle; None when the flag is unset or the test has something.
    # lint-allow: depset-flatten the flag names one flutter_test_assets target whose DefaultInfo is a single tree artifact
    files = ctx.attr._test_assets[DefaultInfo].files.to_list()
    if not files:
        return None
    if (ctx.file.pubspec or ctx.files.pubspec_srcs or ctx.attr.asset_transformers or
        ctx.attr.build_name or ctx.attr.build_number):
        return None
    if len(files) != 1:
        fail("%s: //flutter:test_assets must name one `flutter_test_assets` target." % ctx.label)
    return files[0]

def _flutter_test_assets(ctx, flutter_sdk_info, native_assets):
    shared = _shared_test_assets(ctx, native_assets)
    if shared:
        return shared

    # The test's `flutter_assets/`, as `flutter test` builds it: what the
    # pubspec names, for flutter_tester (its shaders compiled for it, SkSL for
    # Skia and Vulkan for Impeller). A debug bundle never reads the kernel. The
    # code assets' manifest goes beside it, where flutter_tester looks for it,
    # on a line whose tester does (`test_bundle_native_assets_manifest`).
    flutter_assets = declare_flutter_assets_dir(ctx)
    explicit_pub_packages = bool(ctx.attr.pub_packages) and not ctx.attr.pub_packages_defaulted
    include_hub_packages = bool(
        ctx.file.pubspec or
        explicit_pub_packages or
        ctx.attr._test_bundle_hub_packages[BuildSettingInfo].value,
    )
    flutter_bundle(
        ctx,
        flutter_sdk_info,
        flutter_assets,
        target_platform = "tester",
        mode = "debug",
        native_assets_manifest = native_assets.manifest if native_assets.any and flutter_sdk_info.line.test_bundle_native_assets_manifest else None,
        # The framework's shaders, compiled once for every test (#370).
        framework_shaders = ctx.file._tester_shaders,
        include_hub_packages = include_hub_packages,
    )
    return flutter_assets

def test_coverage_libraries(package_name, lib_root, main, srcs):
    """The library URI prefixes a coverage run is scoped to: the test's own code.

    The package prefix first (when there is a `package_name`), then `main`,
    then `srcs` in the given order, each named as the compile path names it
    (`app_main_location`). The bootstrap, the golden comparator and every
    other generated file are not here. No duplicates, no blank entries.

    Args:
        package_name: The test's Dart package name, or `""`.
        lib_root: The test's library root, from `derive_lib_root`.
        main: The test's `main` File.
        srcs: The test's `srcs` Files.

    Returns:
        A list of URI strings.
    """
    libraries = ["package:%s/" % package_name] if package_name else []
    for f in [main] + list(srcs):
        uri = app_main_location(package_name, lib_root, f).uri
        if uri not in libraries:
            libraries.append(uri)
    return libraries

def _test_snapshot_dir(ctx):
    """The core framework snapshot directory from `module_deps_of(ctx)`, or None when disabled/Windows/absent."""
    if not ctx.attr._test_snapshot[BuildSettingInfo].value:
        return None
    if ctx.target_platform_has_constraint(ctx.attr._windows_constraint[platform_common.ConstraintValueInfo]):
        return None
    for d in module_deps_of(ctx):
        if FlutterKernelModuleInfo in d:
            snap = getattr(d[FlutterKernelModuleInfo], "test_snapshot", None)
            if snap != None:
                return snap
    return None

def _dart_test_yaml_json(ctx):
    """Converts the project's `dart_test.yaml` to JSON in a build action, or None without one."""
    yaml = ctx.file.dart_test_yaml_file
    if not yaml:
        return None
    output = ctx.actions.declare_file(ctx.label.name + ".dart_test.yaml.json")
    ctx.actions.run_shell(
        command = '"$1" --batch "$2" > "$3"',
        arguments = [ctx.file._yaml2json.path, yaml.path, output.path],
        inputs = [yaml],
        tools = [ctx.file._yaml2json],
        outputs = [output],
        mnemonic = "DartTestYamlToJson",
        progress_message = "Converting dart_test.yaml for %s" % ctx.label,
        toolchain = None,
    )
    return output

def _flutter_test_run(ctx, artifacts, native_assets, sources):
    # The entrypoint's own `@Tags`, extracted at build time (see
    # `extract_library_tags_action`): the runner injects them as the root
    # group's metadata, so they inherit down to every test in the suite.
    library_tags = extract_library_tags_action(ctx, ctx.file.main)
    dart_test_yaml = _dart_test_yaml_json(ctx)

    # Under `bazel coverage`, build the URI-to-exec-path map and collect the
    # `// coverage:ignore-*` lines of the sources the test's kernel holds, so
    # that the runner emits workspace `SF:` paths, obeys
    # `--instrumentation_filter` / `--instrument_test_targets` and leaves out the
    # ignored lines. The sources stay out of the runfiles: an edit of one would
    # run every test of the package again.
    # Zero coverage actions are registered when coverage is disabled.
    coverage = None
    coverage_generated = None
    if ctx.configuration.coverage_enabled:
        own_files = [ctx.file.main] + [f for f in ctx.files.srcs if f != ctx.file.main]
        coverage = write_coverage_files(
            ctx,
            module_deps_of(ctx),
            collect_transitive_srcs(module_deps_of(ctx)),
            own_files,
            [p for p in sources.packages if p.package_name],
            [artifacts.kernel_dill] +
            ([artifacts.part] if artifacts.part != None else []) +
            ([artifacts.base_dill] if artifacts.base_dill != None else []),
            scheme = APP_SCHEME,
        )
        coverage_generated = write_generated_list(ctx, own_files, module_deps_of(ctx))

    # The test run itself: the executable symlink, the `FLUTTER_TEST_*` env and
    # the runfiles, all from the implementation `flutter_prebuilt_test`
    # shares — one runner contract, no copy of it.
    runner = _flutter_test_runner(
        ctx = ctx,
        artifacts = _make_test_artifacts(
            dill = artifacts.kernel_dill,
            base_dill = None if artifacts.snapshot_dir != None else artifacts.base_dill,
            part = artifacts.part,
            snapshot_dir = artifacts.snapshot_dir,
            assets_dir = artifacts.flutter_assets,
            library_tags = library_tags,
            coverage_map = coverage.map if coverage != None else None,
            coverage_ignores = coverage.ignores if coverage != None else None,
            coverage_generated = coverage_generated,
            dart_test_yaml = dart_test_yaml,
            dart_test_yaml_mode = ctx.attr.dart_test_yaml,
        ),
        selection = _make_test_selection(
            test_path = ctx.file.main.short_path,
            enable_impeller = ctx.attr.enable_impeller,
            include_tags = ctx.attr.include_tags,
            exclude_tags = ctx.attr.exclude_tags,
            coverage_libraries = test_coverage_libraries(
                ctx.attr.package_name,
                derive_lib_root(ctx.label.workspace_root, ctx.label.package),
                ctx.file.main,
                ctx.files.srcs,
            ),
            project_dir = _project_dir(ctx),
        ),
        user_env = ctx.attr.env,
        data = ctx.attr.data,
        # The code assets' bundle directory ships here, at the
        # runfiles-relative path the manifest names; the `pubspec` makes the
        # project directory the tester runs in exist in runfiles.
        # (`artifacts.flutter_assets` is already in runfiles via `flutter_test_runner`.)
        extra_files = native_assets.bundled + ([ctx.file.pubspec] if ctx.file.pubspec else []),
    )
    return struct(
        executable = runner.executable,
        runfiles = runner.runfiles,
        env = runner.env,
        library_tags = library_tags,
        dart_test_yaml = dart_test_yaml,
    )

def _flutter_test_providers(ctx, sources, artifacts, runner, native_assets):
    instrumented_files_info = coverage_common.instrumented_files_info(
        ctx,
        source_attributes = ["srcs", "main"],
        dependency_attributes = ["deps"],
        extensions = ["dart"],
    )

    generated_dart_srcs = [
        f
        for f in ctx.files.srcs
        if f.extension == "dart" and not f.is_source
    ]

    # The same version the compile path above states. Analysis reading a
    # different one than the compiler is the divergence this attr exists to
    # close, reappearing one layer down.
    package = dart_package_identity(
        package_name = ctx.attr.package_name,
        lib_root = sources.lib_root,
        language_version = ctx.attr.language_version,
    )

    return [
        DefaultInfo(
            executable = runner.executable,
            files = depset([runner.executable] + generated_dart_srcs),
            runfiles = runner.runfiles,
        ),
        _FlutterTestSuiteInfo(
            test_import = sources.test_import,
            main_in_library = sources.main_in_library,
            main_file = ctx.file.main,
            srcs = depset(transitive = [s[DefaultInfo].files for s in ctx.attr.srcs]),
            test_config_file = sources.test_config,
            dep_infos = tuple([
                dep[FlutterKernelModuleInfo]
                for dep in module_deps_of(ctx)
                if FlutterKernelModuleInfo in dep
            ]),
            transitive_packages = depset(transitive = [
                dep[DartInfo].transitive_packages
                for dep in module_deps_of(ctx)
                if DartInfo in dep
            ]),
            language_version = ctx.attr.language_version,
            has_flutter_test = sources.staged_comparator != None,
            snapshot_dir = artifacts.snapshot_dir,
            flutter_assets = artifacts.flutter_assets,
            pubspec = ctx.file.pubspec,
            pubspec_srcs = depset(transitive = [s[DefaultInfo].files for s in ctx.attr.pubspec_srcs]),
            asset_transformers = tuple(sorted([(str(k.label), v) for k, v in ctx.attr.asset_transformers.items()])),
            build_name = ctx.attr.build_name,
            build_number = ctx.attr.build_number,
            version_defines = artifacts.version_defines,
            project_dir = _project_dir(ctx),
            enable_impeller = ctx.attr.enable_impeller,
            defines = tuple(ctx.attr.defines),
            track_widget_creation = ctx.attr.tracked,
            env = ctx.attr.env,
            env_inherit = tuple(getattr(ctx.attr, "env_inherit", [])),
            include_tags = tuple(ctx.attr.include_tags),
            exclude_tags = tuple(ctx.attr.exclude_tags),
            dart_test_yaml = ctx.attr.dart_test_yaml,
            dart_test_yaml_file = ctx.file.dart_test_yaml_file,
            dart_test_yaml_json = runner.dart_test_yaml,
            library_tags = runner.library_tags,
            has_code_assets = native_assets.any,
            args = tuple(getattr(ctx.attr, "args", [])),
            shard_count = getattr(ctx.attr, "shard_count", 1),
            data_runfiles = ctx.runfiles(
                files = [ctx.file.pubspec] if ctx.file.pubspec else [],
                transitive_files = depset(transitive = [d[DefaultInfo].files for d in ctx.attr.data]),
            ).merge_all([d[DefaultInfo].default_runfiles for d in ctx.attr.data]),
            package_name = ctx.attr.package_name,
            lib_root = sources.lib_root,
        ),
        runner.env,
        instrumented_files_info,
        # What lets rules_dart's analysis check a `flutter_test`. The test's
        # `main` belongs to no package's `lib/`, so no
        # `DartInfo` can name it and it reaches the analyzer only through here.
        # Deliberately not offered as a `DartInfo`: `deps` requires one, and a
        # test is not a dependency.
        #
        # Built by `dart_analyzable_info_with_package` rather than
        # `dart_analyzable_info`, because a `flutter_test` is not package-less
        # the way a `dart_test` is: it declares `package_name`, and its `srcs`
        # are that package's `lib/`. The compile path already says so —
        # `synthesize_app_package` registers the same root record so
        # `package:<self>/…` imports resolve — and the package-less closure the
        # other constructor nests instead reports every such import as
        # `uri_does_not_exist`, blaming a line that is correct.
        #
        # Hence the source split: `srcs` is the `main` outside any `lib/`, and
        # `package_srcs` the `lib/` files reachable as `package:<self>/…`.
        #
        # `lib_root` comes from `derive_lib_root`, the same call the compile
        # path above now passes to `synthesize_app_package`. The two used to
        # disagree — synthesis hardcoded `""` — which is how a sub-package
        # target could analyze clean and compile against the *workspace
        # root's* `lib/`. One derivation, so they cannot drift again.
        #
        # `_sky_engine` joins the analyzer's closure and nothing else.
        # Compilation gets `dart:ui` from the patched SDK the toolchain
        # supplies; the analyzer resolves it only by following the
        # package_config to `package:sky_engine`'s `lib/_embedder.yaml`, so
        # analysis genuinely needs an entry compilation does not.
        dart_analyzable_info_with_package(
            label = ctx.label,
            package = package,
            deps = ctx.attr.deps + [ctx.attr._sky_engine],
            srcs = [ctx.file.main],
            package_srcs = ctx.files.srcs,
        ),
        # The test's own build products, for `flutter_prebuilt_test` to run
        # without compiling: `test_kernel` is always a whole test `.dill`
        # (linked without any shared part; when the test itself uses a part, a
        # second link action produces it only when this group is requested),
        # `test_base_kernel` the base dill it links against at run time
        # (empty when the kernel was compiled whole-program),
        # `test_part` always empty (kept so `flutter_prebuilt_test(part = [...])`
        # targets keep working), `test_assets` its `flutter_assets/` tree, and
        # `test_library_tags` the entrypoint's `@Tags` as a `{"tags": [...]}`
        # JSON file, for `flutter_prebuilt_test`'s `library_tags`. A `filegroup`
        # with `output_group` on one of these feeds the matching
        # `flutter_prebuilt_test` attr.
        OutputGroupInfo(
            test_kernel = depset([artifacts.whole_kernel_dill]),
            test_base_kernel = depset([artifacts.base_dill]) if artifacts.base_dill != None else depset(),
            test_part = depset(),
            test_assets = depset([artifacts.flutter_assets]),
            test_library_tags = depset([runner.library_tags]),
            # The strict-layering check on `main`, `srcs` and every first-party
            # library below: building the test runs it. The generated
            # bootstrap is not checked.
            _validation = layering_check(ctx, package),
        ),
    ]

def _flutter_test_impl(ctx):
    validate_dart_defines(ctx.attr.defines, "the `defines` attribute of %s" % ctx.label)
    flutter_sdk_info = _flutter_test_sdk_info(ctx)
    closure = flutter_closure_packages(module_deps_of(ctx))
    _check_flutter_test_deps(ctx, closure)

    native_assets = _flutter_test_native_assets(ctx)
    sources = _flutter_test_sources(ctx, closure)
    kernel = _flutter_test_kernel(ctx, flutter_sdk_info, sources, native_assets)
    artifacts = struct(
        kernel_dill = kernel.kernel_dill,
        whole_kernel_dill = kernel.whole_kernel_dill,
        base_dill = kernel.base_dill,
        part = kernel.part,
        version_defines = kernel.version_defines,
        snapshot_dir = _test_snapshot_dir(ctx),
        flutter_assets = _flutter_test_assets(ctx, flutter_sdk_info, native_assets),
    )
    runner = _flutter_test_run(ctx, artifacts, native_assets, sources)
    return _flutter_test_providers(ctx, sources, artifacts, runner, native_assets)

# flutter_test takes the compilation attrs plus the asset-bundle attrs: the
# pubspec says what the test's flutter_assets/ tree holds (Material widgets
# need `shaders/ink_sparkle.frag` and MaterialIcons), passed to
# flutter_tester via `--flutter-assets-dir`. Platform-runner-specific
# attrs (engines, plugin libs) are intentionally omitted — flutter_tester
# is a self-contained host engine.
def _hub_packages_of_deps_only(deps):
    return hub_packages_of_deps(PUB_HUBS, deps)

_TEST_ATTRS = {
    k: v
    for k, v in FLUTTER_APPLICATION_ATTRS.items()
    if k in (
        "main",
        "srcs",
        "deps",
        "defines",
        "language_version",
        "_extra_dart_defines",
        "package_name",
        "track_widget_creation",
    )
} | BUNDLE_ATTRS

# Drop `_hub_packages`: `_flutter_test_initializer` gates the hub on
# `//flutter:test_bundle_hub_packages` for pubspec-less tests so the hub is not
# a dependency when the flag is off. For `deps = select(...)` without a single
# enclosing lock hub, the macro declares `_flutter_test_hub_packages` instead.
_TEST_ATTRS.pop("_hub_packages")
_TEST_ATTRS["deps"] = attr.label_list(
    doc = FLUTTER_DEPS_DOC,
    providers = [DartInfo],
    aspects = [LAYERING_CHECK_ASPECT],
    cfg = defines_transition,
)
_TEST_ATTRS["track_widget_creation"] = attr.bool(
    doc = "Compile the test and its modules with `--track-widget-creation`, as stock `flutter test` does. " +
          "The test then shares its compiled modules with debug `flutter_application` targets (unless it sets " +
          "`defines`), and widget error messages name where each widget was created. A test that sets neither " +
          "True nor False follows `--@rules_flutter//flutter:test_track_widget_creation`, which is on by " +
          "default. Not configurable: a `select()` here fails when the test is declared.",
    default = False,
)
_TEST_ATTRS["tracked"] = attr.bool(
    doc = "Whether the test tracks widget creation: `track_widget_creation`, or what the flag says where it is " +
          "unset. Set by the rule; leave it unset.",
)
_TEST_ATTRS["tracks_modules"] = attr.bool(
    doc = "The parameter of the module aspect of `module_deps`, whose modules always track. Leave it unset.",
    default = True,
)
_TEST_ATTRS["module_deps_apart"] = attr.bool(
    doc = "Whether `module_deps` names a `flutter_test_deps` target in place of `deps`. Set by the rule; leave it unset.",
)
_TEST_ATTRS["module_deps"] = attr.label_list(
    doc = "Set to `deps` by the rule when the test tracks widget creation; leave it unset. The edge a tracked " +
          "test's modules compile on: a debug application's, so it shares every module with it.",
    aspects = [flutter_app_kernel_module_aspect],
    cfg = test_modules_transition,
)
_TEST_ATTRS["untracked_module_deps"] = attr.label_list(
    doc = "Set to `deps` by the rule when the test does not track widget creation; leave it unset. The edge the " +
          "modules of such a test compile on.",
    aspects = [flutter_kernel_module_aspect],
    # The test's own `defines` are the configuration of its modules, so every module compiles with them and the
    # test stays modular.
    cfg = defines_transition,
)

# Standard `data` attr — files made available at test runtime via runfiles.
# Tests resolve them through `package:runfiles` / `Runfiles.create()`.
# Used for fixtures, golden images, and (importantly) FFI shared libraries the test loads via `dart:ffi`.
# Without this, a test that calls into a `cc_library`-produced dylib
# fails at `DynamicLibrary.open` with "file not found", and the
# failure surfaces silently from worker isolates as a hung
# `_opened.future` on the main isolate.
#
# Goldens in particular are *only* reachable through here. The comparator reads
# them from the test's directory in runfiles, so a PNG that exists in the source
# tree but is not a declared input fails as "non-existent file" rather than
# being read behind Bazel's back — which is what keeps a cached pass honest.
# The `flutter_test` macro adds the files under the project's `test/` by
# default; a golden elsewhere is named here.
_TEST_ATTRS["data"] = attr.label_list(
    allow_files = True,
    doc = "Runtime data deps. Available in test runfiles. Use for " +
          "fixtures, goldens, and FFI dylibs. Golden PNGs must be listed " +
          "here or the comparator cannot see them.",
)

# Standard `env` attr — extra variables for the test process.
#
# Values are used **literally**: there is no `$(location)` or Make-variable
# expansion, so a path here has to be one the test itself can resolve (through
# runfiles, or relative to its working directory). Half-expanding would be
# worse than not expanding, because the unexpanded form still looks like a
# path.
#
# The `FLUTTER_TEST_*` keys the runner reads are its start-up contract;
# supplying one in `env` is rejected in the implementation rather than
# silently honoured or silently dropped. Tag selection is the exception with
# its own channel: a `--test_env=FLUTTER_TEST_TAGS=...` (or
# `FLUTTER_TEST_EXCLUDE_TAGS`) value at run time overrides the attribute.
_TEST_ATTRS["test_assets"] = attr.label(
    doc = "A `flutter_test_assets` target whose `flutter_assets/` tree the test runs " +
          "with instead of bundling its own. In a project's package (`PROJECTS`), " +
          "tests with the project's `pubspec.yaml`, matching `pubspec_srcs` and no " +
          "`asset_transformers`, `build_name`, `build_number` or code assets share " +
          "one per-package target automatically; set `test_assets = False` in the " +
          "macro to keep a test's own per-test bundle.",
)

_TEST_ATTRS["_test_assets"] = attr.label(
    doc = "The shared `flutter_assets/` tree (`//flutter:test_assets`), used by a test " +
          "with nothing of its own to bundle.",
    default = Label("//flutter:test_assets"),
)

_TEST_ATTRS["_test_bundle_hub_packages"] = attr.label(
    doc = "The //flutter:test_bundle_hub_packages build setting: whether a " +
          "pubspec-less `flutter_test` without an explicit `pub_packages` " +
          "still bundles every regular dependency of its hub.",
    default = Label("//flutter:test_bundle_hub_packages"),
    providers = [BuildSettingInfo],
)

_TEST_ATTRS["hub_packages_default"] = attr.label(
    doc = "The project's `packages:main` target (or helper target for " +
          "`deps = select(...)` without an enclosing lock hub), passed by the " +
          "macro for tests without a plain `pub_packages` (pubspec-less tests, " +
          "or `pubspec` tests with `deps = select(...)`). Kept in target " +
          "config so `deps = select(...)` resolves against the test's own " +
          "configuration. For `pubspec == None` and `pub_packages == None`, " +
          "plain hub targets move to `pub_packages` wrapped in `select()`; " +
          "for `pubspec != None` and `type(pub_packages) == \"select\"`, plain " +
          "hub targets stay here. Leave it unset.",
    providers = [DartInfo],
)

_TEST_ATTRS["pub_packages_defaulted"] = attr.bool(
    doc = "Whether the macro defaulted `pub_packages` for a `select()` " +
          "`pubspec`, so a branch that resolves to `None` respects " +
          "`//flutter:test_bundle_hub_packages`. Set by the macro; leave it unset.",
    default = False,
)

_TEST_ATTRS["_tester_shaders"] = attr.label(
    doc = "A `flutter_assets/` tree of nothing for `flutter_tester`: the framework's " +
          "shaders, compiled once for every test that bundles its own tree.",
    default = Label("//flutter/private:tester_shaders"),
    allow_single_file = True,
)

_TEST_ATTRS["_test_snapshot"] = attr.label(
    doc = "The //flutter:test_snapshot build setting: run from a core framework " +
          "snapshot on Linux and macOS instead of concatenating base_dill.",
    default = Label("//flutter:test_snapshot"),
    providers = [BuildSettingInfo],
)

_TEST_ATTRS["_embed_test_sources"] = attr.label(
    doc = "The //flutter:embed_test_sources build setting: whether a test's " +
          "kernel holds the source text of its dependencies.",
    default = Label("//flutter:embed_test_sources"),
    providers = [BuildSettingInfo],
)

_TEST_ATTRS["_flutter_test_part"] = attr.label(
    doc = "The //flutter:flutter_test_part build setting: whether `flutter_test` " +
          "splits the shared part of its largest direct (or else inherited) " +
          "dependency out of each test's linked kernel.",
    default = Label("//flutter:flutter_test_part"),
    providers = [BuildSettingInfo],
)

_TEST_ATTRS["_branch_coverage"] = attr.label(
    doc = "The //flutter:branch_coverage build setting: collect branch coverage " +
          "in bazel coverage runs.",
    default = Label("//flutter:branch_coverage"),
    providers = [BuildSettingInfo],
)

_TEST_ATTRS["dart_test_yaml"] = attr.string(
    default = "report",
    values = ["report", "apply"],
    doc = "How the test uses the project's `dart_test.yaml` (taken from the " +
          "`pubspec`'s directory when that is in the test's Bazel package): " +
          "`\"report\"` (the default) leaves results " +
          "unchanged and prints the tests its `skip` and `retry` would change; " +
          "`\"apply\"` uses its `skip`, `timeout`, `retry` and `add_tags` keys " +
          "at the top level and under `tags:`.",
)
_TEST_ATTRS["dart_test_yaml_file"] = attr.label(
    allow_single_file = [".yaml"],
    doc = "The project's `dart_test.yaml`, which the `flutter_test` macro sets to " +
          "the file in the `pubspec`'s directory when that is in the test's Bazel " +
          "package (the package's directory without one); unset when the project " +
          "has none. Rarely set directly: name another YAML file to use instead.",
)
_TEST_ATTRS["_yaml2json"] = attr.label(
    default = Label("@rules_dart//dart/pub/private:yaml2json_bin"),
    allow_single_file = True,
    cfg = "exec",
    doc = "The pinned `yaml2json` binary that converts `dart_test.yaml` to JSON.",
)
_TEST_ATTRS["enable_impeller"] = attr.bool(
    doc = "Render with Impeller in flutter_tester, as `flutter test " +
          "--enable-impeller` does, instead of software Skia. A test that " +
          "draws an Impeller-only shader, or a golden meant to match an " +
          "Impeller device, needs it.",
    default = False,
)

_TEST_ATTRS["env"] = attr.string_dict(
    doc = "Extra environment variables for the test process. Values are " +
          "literal — no Make-variable or $(location) expansion. The " +
          "FLUTTER_TEST_* keys the runner reads cannot be set here; " +
          "override tag selection at run time with " +
          "--test_env=FLUTTER_TEST_TAGS=... instead.",
)

# Tag selection, as `flutter test --tags` / `--exclude-tags` resolve it.
# Named `include_tags` / `exclude_tags` rather than `tags` because Bazel's
# own `tags` attribute means something else. A `--test_env=FLUTTER_TEST_TAGS=...`
# (or `FLUTTER_TEST_EXCLUDE_TAGS`) value at run time overrides the attribute.
#
# Library-level `@Tags` on the entrypoint need no attribute: they are extracted
# at build time and always honoured (see `extract_library_tags_action`).
_TEST_ATTRS["include_tags"] = attr.string_list(
    doc = "Run only tests matching every one of these `package:test` tag " +
          "selectors (library, group or test level), as `flutter test " +
          "--tags` intersects them. Each entry is a boolean selector " +
          "(`a && b`, `a || b`, `!a`, parentheses); several entries, or " +
          "comma-separated values in one entry, all have to match. A test " +
          "matching an `exclude_tags` selector never runs. An attribute " +
          "selection that matches no test fails the target, so a tag name " +
          "nobody carries is a typo, not an empty pass.",
)
_TEST_ATTRS["exclude_tags"] = attr.string_list(
    doc = "Skip tests matching any of these `package:test` tag selectors " +
          "(library, group or test level), as `flutter test " +
          "--exclude-tags` unions them. Wins over `include_tags`.",
)
_TEST_ATTRS.update(PLATFORM_CONSTRAINT_ATTRS)
_TEST_ATTRS.update(FLUTTER_CODE_ASSETS_ATTRS)
_TEST_ATTRS.update(MODULAR_KERNEL_ATTRS)
_TEST_ATTRS.update(LAYERING_CHECK_ATTRS)
_TEST_ATTRS["_library_tags_tool"] = LIBRARY_TAGS_TOOL_ATTR
_TEST_ATTRS["_tool"] = attr.label(
    doc = "The test runner binary that hosts the `package:test` protocol " +
          "and drives `flutter_tester`, built for the exec configuration.",
    default = Label("@rules_flutter_tools//:flutter_test_runner"),
    cfg = "exec",
)

# The golden-file comparator the generated bootstrap installs. Implicit rather
# than something each target lists, because needing it is a property of running
# Flutter tests at all, not a choice any BUILD file makes — and because the
# alternative to installing one is Flutter's `TrivialComparator`, which reports
# every golden assertion as passing without comparing anything.
_TEST_ATTRS["_golden_comparator_src"] = attr.label(
    doc = "Golden-file comparator staged into the generated bootstrap. " +
          "Compiled into the test only when its deps expose package:flutter_test.",
    default = Label("//flutter/private/goldens:comparator.dart"),
    allow_single_file = [".dart"],
)

# Analysis-only. `package:sky_engine`'s `lib/_embedder.yaml` is the whole of how
# the analyzer resolves `dart:ui`; without it every Flutter import in a widget
# test fails to resolve. It is an implicit attr rather than something each
# `flutter_test` lists, because needing it is a property of analyzing Flutter
# Dart, not a choice any BUILD file makes — and it reaches only
# `dart_analyzable_info`, so no compile action's inputs change.
_TEST_ATTRS["_sky_engine"] = attr.label(
    doc = "The `package:sky_engine` sources the analyzer needs to resolve " +
          "`dart:ui` in a widget test; compilation does not use them.",
    default = Label("@flutter_sky_engine//:sky_engine"),
    providers = [DartInfo],
)

def track_widget_creation_problem(value):
    """The error for a `track_widget_creation` value the initializer cannot read, or None.

    The initializer runs before configuration, so it sees a `select()` as such and not the value it resolves
    to. It must decide there whether the test's modules compile on `module_deps`, so only a plain bool is
    accepted; anything else would build the entry module tracked and its modules untracked, with no error.

    Args:
      value: The `track_widget_creation` value the target was declared with; None when unset.

    Returns:
      The error text, or None when the value is a plain bool or unset.
    """
    if value == None or type(value) == "bool":
        return None
    return ("`track_widget_creation` takes True or False, not a %s: the test decides when it is declared whether its " +
            "modules compile tracked, so a configured value would build a test that is tracked only in part. Use " +
            "two flutter_test targets instead.") % type(value)

def _flutter_test_deps_impl(_ctx):
    return []

flutter_test_deps = rule(
    implementation = _flutter_test_deps_impl,
    attrs = {"deps": attr.label_list(doc = "The `deps` of the test.", cfg = apart_modules_transition)},
    doc = "The `deps` of one `flutter_test`, where they hold a `select()`: a `select()` takes no other one inside, but " +
          "it takes this target. The module aspects see through it.",
)

def _flutter_test_hub_packages_impl(ctx):
    hub = ctx.attr._hub_packages
    if hub == None:
        return [dart_info_no_package()]
    providers = [hub[DartInfo]]
    if FlutterPubPackagesInfo in hub:
        providers.append(hub[FlutterPubPackagesInfo])
    return providers

flutter_test_hub_packages = rule(
    implementation = _flutter_test_hub_packages_impl,
    attrs = {
        # No `defines_transition`: this helper only reads `PUB_HUBS` from `deps`
        # labels (with `defines` set, `deps` is analyzed once more here).
        "deps": attr.label_list(doc = "The `deps` of the test.", providers = [DartInfo]),
        "_hub_packages": attr.label(
            doc = "The `packages:main` of the hub of the first dependency from one.",
            default = _hub_packages_of_deps_only,
            providers = [DartInfo],
            cfg = "exec",
        ),
    },
    doc = "Internal helper forwarding the `packages:main` target of a " +
          "`flutter_test`'s `select()` `deps` when no enclosing lock hub applies.",
)

def _flutter_test_initializer(
        name = None,
        deps = None,
        module_deps = None,
        track_widget_creation = None,
        pubspec = None,
        pub_packages = None,
        hub_packages_default = None,
        pub_packages_defaulted = False,
        **_kwargs):
    problem = track_widget_creation_problem(track_widget_creation)
    if problem:
        fail("flutter_test %s: %s" % (name, problem))

    hub_flag = Label("//flutter/private/settings:test_bundle_hub_packages_on")
    out = {}
    fallback = hub_packages_default
    if fallback == None and type(deps) == "list":
        fallback = hub_packages_of_deps(PUB_HUBS, deps)
    is_helper = fallback != None and str(fallback).endswith(".hub_packages")
    if pubspec == None and pub_packages == None and fallback != None:
        if is_helper:
            out["hub_packages_default"] = select({hub_flag: fallback, "//conditions:default": None})
        else:
            out["pub_packages"] = select({hub_flag: fallback, "//conditions:default": None})
            if hub_packages_default != None:
                out["hub_packages_default"] = None
    elif pubspec == None and type(pub_packages) == "select" and fallback != None:
        out["hub_packages_default"] = select({hub_flag: fallback, "//conditions:default": None})
    elif pubspec != None and pub_packages == None and fallback != None:
        if is_helper:
            out["hub_packages_default"] = fallback
        else:
            out["pub_packages"] = fallback
            if hub_packages_default != None:
                out["hub_packages_default"] = None
        if type(pubspec) == "select" and not pub_packages_defaulted:
            out["pub_packages_defaulted"] = True
    elif pubspec != None and type(pub_packages) == "select" and fallback != None:
        out["hub_packages_default"] = fallback

    # A tracked test compiles its modules on `module_deps`, `deps` on the edge of `test_modules_transition`; an
    # untracked one on `untracked_module_deps`, configured as `deps`. The other edge stays empty, so that only one
    # of the two module aspects visits the closure.
    if track_widget_creation != None:
        out.update({
            "module_deps": deps if track_widget_creation else None,
            "tracked": track_widget_creation,
            "untracked_module_deps": None if track_widget_creation else deps,
        })
        return out
    edge = module_deps or deps or []
    flag = Label("//flutter/private/settings:tests_track_widget_creation")
    out.update({
        "module_deps": select({flag: edge, "//conditions:default": []}),
        "module_deps_apart": bool(module_deps),
        "tracked": select({flag: True, "//conditions:default": False}),
        "untracked_module_deps": select({flag: [], "//conditions:default": edge}),
    })
    return out

flutter_test = rule(
    implementation = _flutter_test_impl,
    initializer = _flutter_test_initializer,
    attrs = _TEST_ATTRS,
    test = True,
    toolchains = [
        "@rules_flutter//flutter:toolchain_type",
    ] + COPY_TO_DIRECTORY_TOOLCHAINS + [
        t
        for t in COVERAGE_MAP_TOOLCHAINS
        if t not in COPY_TO_DIRECTORY_TOOLCHAINS and t not in MODULAR_KERNEL_TOOLCHAINS
    ] + [
        t
        for t in LAYERING_CHECK_TOOLCHAINS
        if t not in MODULAR_KERNEL_TOOLCHAINS
    ] + MODULAR_KERNEL_TOOLCHAINS,
    doc = "Compiles a Flutter widget test, then runs it under flutter_tester " +
          "via the package:test_api RemoteListener protocol.",
)
