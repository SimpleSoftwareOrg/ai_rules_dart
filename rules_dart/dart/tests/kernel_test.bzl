"""Unit tests for the pure decisions of modular kernel compilation.

`dart/private/dart_kernel.bzl` decides, without building anything, the URI each
source is compiled under, the package config a module names its packages with,
and whether an executable may compile modularly at all. Each of those is a
function of plain values, so each is tested here by calling it. The actions that
use them are exercised by the rules' own test targets.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//dart:defs.bzl", "dart_binary", "dart_test")
load("//dart:providers.bzl", "DartKernelInfo")
load(
    "//dart/internal:utils.bzl",
    "BIG_MODULE_MIN_SOURCES",
    "KEEP_MODULE_MIN_SOURCES",
    "STABLE_SCHEME",
    "dart_kernel_module_aspect",
    "dart_test_kernel",
    "dart_test_runner_binary",
    "declare_library_digests",
    "duplicated_source",
    "duplicated_source_message",
    "duplicated_source_owners",
    "entry_source_uri",
    "entry_sources",
    "first_per_package",
    "generate_stable_package_config",
    "has_cross_pkg_cycle",
    "kernel_compile_settings",
    "kernel_keep_args",
    "kernel_link_action",
    "kernel_mnemonic",
    "kernel_module_action",
    "kernel_module_inputs",
    "kernel_module_options",
    "kernel_module_outputs",
    "kernel_package_config",
    "kernel_packages_consistent",
    "kernel_worker_flags",
    "kernel_worker_vm_flags",
    "library_source_uri",
    "modular_executable_kernel",
    "modular_executable_tools",
    "multi_root_uri",
    "package_of_source",
    "stable_entry_path",
    "stable_path",
)
load(
    "//dart/private:closure_facts.bzl",
    "name_key",
    "root_key",
)
load(
    "//dart/private:dart_analyzer_summary.bzl",
    "BIG_ANALYSIS_MIN_SOURCES",
    "analysis_mnemonic",
)
load("//dart/private:dart_import_check.bzl", "dart_import_check_aspect")
load(
    "//dart/private:dart_kernel.bzl",
    "EXEC_TOOLS_TOOLCHAIN",
    "add_library_digest_args",
    "add_module_source_args",
    "clean_entry_needs_scan",
    "closure_config",
    "dart_test_module_aspect",
    "find_kernel_module_tools",
    "kernel_link_supports_part_ref",
    "lib_kernel_sources",
    "library_module_source",
    "package_of_indexed_source",
    "package_prefix_index",
    "publish_outline",
    "write_closure_file",
)
load("//dart/private:dart_test_runner.bzl", "dart_test_runner_main")
load(
    "//dart/private:kernel_library_state.bzl",
    "DartTestModuleInfo",
    "lib_kernel_closures",
    "library_module_inputs",
)
load("//dart/private:kernel_params.bzl", "kernel_link_options")
load("//dart/private:prebuilt_tools.bzl", "PREBUILT_TOOL_ABI", "PrebuiltToolAbiInfo")
load("//dart/private:worker_requirements.bzl", "worker_requirements")
load(":pruned_inputs.bzl", "pruned_inputs_settings")
load(":small_suite.bzl", "small_unittest_suite")

visibility(["//dart/..."])

def _pkg(package_name, lib_root, language_version = ""):
    """A stand-in for `DartPackageInfo`, carrying the fields these functions read."""
    return struct(
        package_name = package_name,
        lib_root = lib_root,
        language_version = language_version,
    )

def _kernel_mnemonic_test_impl(ctx):
    env = unittest.begin(ctx)
    n = BIG_MODULE_MIN_SOURCES
    srcs = lambda k: [struct(uri = "package:p/%d.dart" % i, file = None) for i in range(k)]
    asserts.equals(env, "DartKernel", kernel_mnemonic(srcs(n - 1)), "one source under the threshold is a small module")
    asserts.equals(env, "DartKernelBig", kernel_mnemonic(srcs(n)), "the threshold itself is a big module")
    asserts.equals(env, "DartKernelBig", kernel_mnemonic(srcs(n + 1)))
    asserts.equals(env, "DartKernel", kernel_mnemonic([]))
    asserts.equals(env, "DartKernel", kernel_mnemonic([struct(uri = "package:p/", file = None, dir = "d")]), "a source directory is one source: a pub package stays in the small pool")
    asserts.equals(env, ["--keep-module-min-sources=%d" % KEEP_MODULE_MIN_SOURCES], kernel_keep_args("DartKernelBig"), "the worker flag comes from the same constant")
    asserts.equals(env, ["--keep-module-min-sources=0"], kernel_keep_args("DartKernel"), "small modules keep no state in the small pool")
    vm_flags = kernel_worker_vm_flags()
    asserts.false(env, any([a.startswith("--old_gen_heap_size") for a in vm_flags]), "kernel workers have no old-generation heap cap")
    asserts.false(env, any([a.startswith("--new_gen_semi_max_size") for a in vm_flags]), "kernel workers use the VM default young generation")
    asserts.equals(env, ["--dontneed_on_sweep"], vm_flags, "kernel workers return swept holes")
    asserts.equals(
        env,
        ["--evict-others-above-mb=1024", "--max-rss-mb=1536", "--keep-module-min-sources=0"],
        kernel_worker_flags("DartKernel"),
    )
    asserts.equals(
        env,
        ["--evict-others-above-mb=2048", "--max-rss-mb=3072", "--keep-module-min-sources=%d" % KEEP_MODULE_MIN_SOURCES],
        kernel_worker_flags("DartKernelBig"),
    )
    return unittest.end(env)

_kernel_mnemonic_test = unittest.make(_kernel_mnemonic_test_impl)

def _analysis_mnemonic_test_impl(ctx):
    env = unittest.begin(ctx)
    n = BIG_ANALYSIS_MIN_SOURCES
    asserts.equals(env, BIG_MODULE_MIN_SOURCES, n, "analysis and kernels call the same packages big")
    for base in ["DartAnalyze", "DartAnalyzerSummary"]:
        asserts.equals(env, base, analysis_mnemonic(base, n - 1))
        asserts.equals(env, base + "Big", analysis_mnemonic(base, n))
        asserts.equals(env, base, analysis_mnemonic(base, 0))
    asserts.equals(
        env,
        "DartAnalyze",
        worker_requirements("DartAnalyzerSummary").get("worker-key-mnemonic"),
        "small summary actions share the DartAnalyze worker pool",
    )
    asserts.equals(
        env,
        "1",
        worker_requirements("DartAnalyzerSummary").get("supports-path-mapping"),
        "DartAnalyzerSummary declares supports-path-mapping",
    )
    for separate in ["DartAnalyzerSummaryBig", "DartAnalyze", "DartAnalyzeBig"]:
        asserts.false(
            env,
            "worker-key-mnemonic" in worker_requirements(separate),
            separate + " keeps its own separate worker pool",
        )
        asserts.equals(
            env,
            "1",
            worker_requirements(separate).get("supports-path-mapping"),
            separate + " declares supports-path-mapping",
        )
    return unittest.end(env)

_analysis_mnemonic_test = unittest.make(_analysis_mnemonic_test_impl)

def _root_path_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "pkg/a", stable_path("pkg/a"), "a main-repo path is unchanged")
    asserts.equals(env, "external/repo", stable_path("../repo"), "an external repo maps under external/")
    asserts.equals(env, "external/repo/sub", stable_path("../repo/sub"), "an external sub-package maps under external/")
    asserts.equals(env, "", stable_path(""), "the root package stays empty")
    return unittest.end(env)

def _multi_root_uri_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        "org-dartlang-root:///pkg/a",
        multi_root_uri("pkg/a"),
        "a main-repo package root",
    )
    asserts.equals(
        env,
        "org-dartlang-root:///",
        multi_root_uri(""),
        "the root package is the bare scheme root",
    )
    asserts.equals(
        env,
        "org-dartlang-root:///external/repo",
        multi_root_uri("../repo"),
        "an external package root",
    )
    asserts.equals(
        env,
        "org-dartlang-root:///external/repo/sub",
        multi_root_uri("../repo/sub"),
        "an external sub-package root",
    )
    return unittest.end(env)

def _multi_root_uri_custom_scheme_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "org-dartlang-root", STABLE_SCHEME)
    asserts.equals(
        env,
        "org-dartlang-app:///pkg/a",
        multi_root_uri("pkg/a", scheme = "org-dartlang-app"),
        "a main-repo package root under a custom scheme",
    )
    asserts.equals(
        env,
        "org-dartlang-app:///",
        multi_root_uri("", scheme = "org-dartlang-app"),
        "the root package under a custom scheme",
    )
    asserts.equals(
        env,
        "org-dartlang-app:///external/repo/sub",
        multi_root_uri("../repo/sub", scheme = "org-dartlang-app"),
        "an external sub-package root under a custom scheme",
    )
    return unittest.end(env)

def _entry_source_uri_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        "org-dartlang-root:///pkg/test/x_test.dart",
        entry_source_uri("pkg/test/x_test.dart"),
        "a test in the main repo",
    )
    asserts.equals(
        env,
        "org-dartlang-root:///pkg/x.vm_test.dart",
        entry_source_uri("pkg/x.vm_test.dart"),
        "a generated bootstrap, which sits beside the test in the output tree",
    )
    asserts.equals(
        env,
        "org-dartlang-root:///external/repo/test/x_test.dart",
        entry_source_uri("../repo/test/x_test.dart"),
        "a test from an external repo",
    )
    return unittest.end(env)

def _entry_source_uri_custom_scheme_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        "org-dartlang-app:///pkg/test/x_test.dart",
        entry_source_uri("pkg/test/x_test.dart", scheme = "org-dartlang-app"),
        "a test in the main repo under a custom scheme",
    )
    asserts.equals(
        env,
        "org-dartlang-app:///external/repo/test/x_test.dart",
        entry_source_uri("../repo/test/x_test.dart", scheme = "org-dartlang-app"),
        "an external test under a custom scheme",
    )
    fake_file = struct(short_path = "../repo/test/x_test.dart", path = "external/repo/test/x_test.dart")
    fake_ctx = struct(bin_dir = struct(path = "bazel-out/k8-fastbuild/bin"))
    asserts.equals(
        env,
        "pkg/x.vm_test.dart",
        stable_entry_path(fake_ctx, "bazel-out/k8-fastbuild/bin/pkg/x.vm_test.dart"),
        "stable_entry_path strips bin_dir prefix",
    )
    entries = entry_sources([fake_file], scheme = "org-dartlang-app")
    asserts.equals(env, 1, len(entries))
    asserts.equals(env, "org-dartlang-app:///external/repo/test/x_test.dart", entries[0].uri)
    asserts.equals(env, fake_file, entries[0].file)
    return unittest.end(env)

def _library_source_uri_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        "package:a/src/x.dart",
        library_source_uri("a", "pkg/a", "pkg/a/lib/src/x.dart"),
        "a file under a package's lib/ is named by its package: path",
    )
    asserts.equals(
        env,
        "package:a/x.dart",
        library_source_uri("a", "", "lib/x.dart"),
        "the root package strips lib/ alone",
    )
    asserts.equals(
        env,
        "package:a/x.dart",
        library_source_uri("a", "../repo", "../repo/lib/x.dart"),
        "an external package strips its lib_root and lib/",
    )
    return unittest.end(env)

def _package_config_test_impl(ctx):
    env = unittest.begin(ctx)
    config = kernel_package_config([
        _pkg("a", "pkg/a", "3.9"),
        _pkg("root", ""),
        _pkg("ext", "../repo/sub"),
    ])
    expected = (
        "{\n" +
        '  "configVersion": 2,\n' +
        '  "packages": [\n' +
        '    {"name": "a", "rootUri": "org-dartlang-root:///pkg/a", "packageUri": "lib/", "languageVersion": "3.9"},\n' +
        '    {"name": "root", "rootUri": "org-dartlang-root:///", "packageUri": "lib/"},\n' +
        '    {"name": "ext", "rootUri": "org-dartlang-root:///external/repo/sub", "packageUri": "lib/"}\n' +
        "  ]\n" +
        "}\n"
    )
    asserts.equals(env, expected, config, "one entry per package, with its multi-root rootUri")
    return unittest.end(env)

def _package_config_custom_scheme_test_impl(ctx):
    env = unittest.begin(ctx)
    pkgs = [
        _pkg("a", "pkg/a", "3.9"),
        _pkg("root", ""),
        _pkg("ext", "../repo/sub"),
    ]
    config = kernel_package_config(pkgs, scheme = "org-dartlang-app")
    expected = (
        "{\n" +
        '  "configVersion": 2,\n' +
        '  "packages": [\n' +
        '    {"name": "a", "rootUri": "org-dartlang-app:///pkg/a", "packageUri": "lib/", "languageVersion": "3.9"},\n' +
        '    {"name": "root", "rootUri": "org-dartlang-app:///", "packageUri": "lib/"},\n' +
        '    {"name": "ext", "rootUri": "org-dartlang-app:///external/repo/sub", "packageUri": "lib/"}\n' +
        "  ]\n" +
        "}\n"
    )
    asserts.equals(env, expected, config, "kernel_package_config uses the custom scheme")

    stable_cfg = generate_stable_package_config(
        pkgs,
        [],
        roots = {"a": "pkg/a", "ext": "external/repo/sub"},
        scheme = "org-dartlang-app",
    )
    asserts.equals(env, expected, stable_cfg, "generate_stable_package_config uses the custom scheme")
    return unittest.end(env)

def _packages_consistent_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.true(
        env,
        kernel_packages_consistent([_pkg("a", "pkg/a"), _pkg("a", "pkg/a"), _pkg("b", "pkg/b")]),
        "a name repeated at one root is one package",
    )
    asserts.false(
        env,
        kernel_packages_consistent([_pkg("a", "pkg/a"), _pkg("a", "other/a")]),
        "a name at two roots cannot be one rootUri",
    )
    asserts.false(
        env,
        kernel_packages_consistent([_pkg("a", ""), _pkg("b", "")]),
        "two root packages would share the bare scheme root",
    )
    asserts.true(
        env,
        kernel_packages_consistent([_pkg("a", ""), _pkg("b", "pkg/b")]),
        "one root package beside others is fine",
    )
    return unittest.end(env)

def _first_per_package_test_impl(ctx):
    env = unittest.begin(ctx)
    kept = first_per_package([_pkg("a", "pkg/a", "3.9"), _pkg("b", "pkg/b"), _pkg("a", "pkg/a", "")])
    asserts.equals(env, ["a", "b"], [p.package_name for p in kept], "one record per name, in order")
    asserts.equals(env, "3.9", kept[0].language_version, "the first record wins")
    return unittest.end(env)

def _duplicated_source_message_test_impl(ctx):
    env = unittest.begin(ctx)
    own = duplicated_source_owners(
        ["app/lib/main.dart"],
        [("//app:lib", "app/lib/main.dart"), ("//app:lib", "app/lib/b.dart")],
        [],
    )
    asserts.equals(env, struct(path = "app/lib/main.dart", own = True, owners = ["//app:lib"]), own)
    message = duplicated_source_message(own, "//app:app")
    for want in [
        "source app/lib/main.dart is listed by two targets, //app:app and //app:lib",
        "Remove it from the library's `srcs` (for example `glob([\"lib/**/*.dart\"], exclude = [\"lib/main.dart\"])`)",
        "or give //app:app only `main`",
    ]:
        asserts.true(env, want in message, "%r in %r" % (want, message))
    two = duplicated_source_owners([], [("//x:one", "s.dart"), ("//x:two", "s.dart")], [])
    asserts.equals(env, struct(path = "s.dart", own = False, owners = ["//x:one", "//x:two"]), two)
    message = duplicated_source_message(two, "//x:bin")
    for want in [
        "source s.dart is listed by two libraries, //x:one and //x:two, and neither depends on the other",
        "Remove it from the `srcs` of one of them, or make one depend on the other",
    ]:
        asserts.true(env, want in message, "%r in %r" % (want, message))
    return unittest.end(env)

def _duplicated_source_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        None,
        duplicated_source([], [], []),
        "nothing to repeat",
    )
    asserts.equals(
        env,
        None,
        duplicated_source(["t.dart"], [("//x:a", "a.dart"), ("//x:b", "b.dart")], []),
        "distinct sources",
    )
    asserts.equals(
        env,
        "a.dart",
        duplicated_source(["a.dart"], [("//x:a", "a.dart")], []),
        "the executable's own source is also a library's",
    )
    asserts.equals(
        env,
        None,
        duplicated_source([], [("//x:a", "a.dart"), ("//x:a", "a.dart")], []),
        "one library reached by two paths is one library",
    )
    asserts.equals(
        env,
        None,
        duplicated_source(
            [],
            [("//x:base", "s.dart"), ("//x:top", "s.dart")],
            [("//x:top", "//x:base")],
        ),
        "a library and a dependency that both list the source",
    )
    asserts.equals(
        env,
        None,
        duplicated_source(
            [],
            [("//x:a", "s.dart"), ("//x:b", "s.dart"), ("//x:c", "s.dart")],
            [("//x:b", "//x:a"), ("//x:c", "//x:b")],
        ),
        "a chain of libraries, each depending on the last",
    )
    asserts.equals(
        env,
        "s.dart",
        duplicated_source(
            [],
            [("//x:a", "s.dart"), ("//x:b", "s.dart")],
            [],
        ),
        "two libraries with no dependency between them",
    )
    asserts.equals(
        env,
        "s.dart",
        duplicated_source(
            [],
            [("//x:left", "s.dart"), ("//x:right", "s.dart"), ("//x:base", "b.dart")],
            [("//x:left", "//x:base"), ("//x:right", "//x:base")],
        ),
        "two siblings that share a dependency are still unrelated",
    )
    asserts.equals(
        env,
        None,
        duplicated_source(
            [],
            [("//x:a", "s.dart"), ("//x:b", "s.dart"), ("//x:c", "other.dart")],
            [("//x:b", "//x:a"), ("//x:c", "//x:a")],
        ),
        "a source shared by a dependent and its dependency alone",
    )
    return unittest.end(env)

def _modular_tools_off_test_impl(ctx):
    env = unittest.begin(ctx)
    tools = modular_executable_tools(
        struct(attr = struct()),
        [],
        None,
        kernel_mode = False,
        resolved_assets = [],
        own_defines = [],
        compile_flags = [],
    )
    asserts.equals(env, None, tools, "a non-kernel compile takes the whole-program path")
    return unittest.end(env)

def _dummy_dart_source_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".dart")
    ctx.actions.write(output = out, content = "void main() {}\n")
    return [DefaultInfo(files = depset([out]))]

_dummy_dart_source = rule(
    implementation = _dummy_dart_source_impl,
)

def _modular_kernel_binary_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    actions = analysistest.target_actions(env)

    kernel_actions = [a for a in actions if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(kernel_actions), "modular kernel binary registers one DartKernel entry action")
    kernel_out_basenames = [f.basename for f in kernel_actions[0].outputs.to_list()]
    asserts.true(
        env,
        target.label.name + ".entry.kmod" in kernel_out_basenames,
        "DartKernel action produces <name>.entry.kmod",
    )
    asserts.true(
        env,
        "-Ddart.vm.product=true" in kernel_actions[0].argv,
        "modular DartKernel entry action passes -Ddart.vm.product=true",
    )
    asserts.true(
        env,
        "org-dartlang-root" in kernel_actions[0].argv,
        "modular DartKernel entry action uses org-dartlang-root scheme",
    )
    mod_argv = kernel_actions[0].argv
    mod_roots = [mod_argv[i + 1] for i in range(len(mod_argv) - 1) if mod_argv[i] == "--multi-root"]
    asserts.equals(env, 2, len(mod_roots), "modular DartKernel entry action passes two --multi-root flags")
    asserts.equals(env, ".", mod_roots[0], "modular DartKernel entry action passes '.' before bin_dir")
    asserts.true(env, mod_roots[1].endswith("/bin"), "modular DartKernel entry action passes bin_dir second")

    link_actions = [a for a in actions if a.mnemonic == "DartKernelLink"]
    asserts.equals(env, 1, len(link_actions), "modular kernel binary registers one DartKernelLink action")
    link_out_basenames = [f.basename for f in link_actions[0].outputs.to_list()]
    asserts.true(
        env,
        target.label.name + ".dill" in link_out_basenames,
        "DartKernelLink action produces <name>.dill",
    )

    compile_actions = [a for a in actions if a.mnemonic == "DartCompile"]
    asserts.equals(env, 0, len(compile_actions), "modular kernel binary registers no whole-program DartCompile action")
    return analysistest.end(env) + [
        OutputGroupInfo(
            _validation = target[DefaultInfo].files,
            dart_analyze = target[DefaultInfo].files,
        ),
    ]

_modular_kernel_binary_test = analysistest.make(_modular_kernel_binary_test_impl)

def _non_modular_kernel_binary_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    actions = analysistest.target_actions(env)

    link_actions = [a for a in actions if a.mnemonic == "DartKernelLink"]
    asserts.equals(env, 0, len(link_actions), "modular_kernel = False binary registers no DartKernelLink action")
    kernel_actions = [a for a in actions if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(kernel_actions), "modular_kernel = False binary runs one whole-program DartKernel action")
    kernel_out_basenames = [f.basename for f in kernel_actions[0].outputs.to_list()]
    asserts.equals(
        env,
        [target.label.name + ".dill"],
        kernel_out_basenames,
        "whole-program DartKernel produces <name>.dill directly without .entry.kmod",
    )
    asserts.true(
        env,
        "-Ddart.vm.product=true" in kernel_actions[0].argv,
        "whole-program DartKernel action passes -Ddart.vm.product=true",
    )
    asserts.true(
        env,
        "org-dartlang-root" in kernel_actions[0].argv,
        "whole-program DartKernel action uses org-dartlang-root scheme",
    )
    whole_argv = kernel_actions[0].argv
    fs_roots = [whole_argv[i + 1] for i in range(len(whole_argv) - 1) if whole_argv[i] == "--filesystem-root"]
    asserts.equals(env, 2, len(fs_roots), "whole-program DartKernel action passes two --filesystem-root flags")
    asserts.equals(env, ".", fs_roots[0], "whole-program DartKernel action passes '.' before bin_dir")
    asserts.true(env, fs_roots[1].endswith("/bin"), "whole-program DartKernel action passes bin_dir second")
    return analysistest.end(env)

_non_modular_kernel_binary_test = analysistest.make(_non_modular_kernel_binary_test_impl)

def _unseeded_base_kmods_fixture_impl(ctx):
    dartaotruntime = ctx.actions.declare_file(ctx.label.name + "_dartaotruntime")
    module_compiler = ctx.actions.declare_file(ctx.label.name + "_module_compiler.aot")
    platform_dill = ctx.actions.declare_file(ctx.label.name + "_vm_platform_strong.dill")
    src_file = ctx.actions.declare_file(ctx.label.name + "_main_test.dart")
    base_dill = ctx.actions.declare_file(ctx.label.name + ".base.dill")
    base_keys = ctx.actions.declare_file(ctx.label.name + ".base.keys")
    for f in [dartaotruntime, module_compiler, platform_dill, src_file, base_dill, base_keys]:
        ctx.actions.write(output = f, content = "")

    base_kmod = ctx.actions.declare_directory(ctx.label.name + "_matcher.kmod")
    crypto_kmod = ctx.actions.declare_directory(ctx.label.name + "_crypto.kmod")
    shelf_kmod = ctx.actions.declare_directory(ctx.label.name + "_shelf.kmod")
    base_koutline = ctx.actions.declare_directory(ctx.label.name + "_matcher.koutline")
    crypto_koutline = ctx.actions.declare_directory(ctx.label.name + "_crypto.koutline")
    shelf_koutline = ctx.actions.declare_directory(ctx.label.name + "_shelf.koutline")
    for d in [base_kmod, crypto_kmod, shelf_kmod, base_koutline, crypto_koutline, shelf_koutline]:
        ctx.actions.run_shell(outputs = [d], command = "mkdir -p " + d.path, toolchain = None)

    all_kmods = depset([base_kmod, crypto_kmod, shelf_kmod], order = "postorder")
    all_koutlines = depset([base_koutline, crypto_koutline, shelf_koutline], order = "postorder")

    # dep_a did not use crypto (crypto_kmod and shelf_kmod both in unseeded_base_kmods)
    dep_a = DartKernelInfo(
        kmod = base_kmod,
        koutline = base_koutline,
        transitive_kmods = all_kmods,
        transitive_koutlines = all_koutlines,
        modular = True,
        closure_excluded = depset(),
        cross_pkg_srcs = depset(),
        owned = depset(),
        edges = depset(),
        base_dill = base_dill,
        base_keys = base_keys,
        base_kmods = depset([base_kmod]),
        unseeded_base_kmods = depset([crypto_kmod, shelf_kmod]),
    )

    # dep_b used crypto (so crypto_kmod was removed from dep_b.unseeded_base_kmods)
    dep_b = DartKernelInfo(
        kmod = crypto_kmod,
        koutline = crypto_koutline,
        transitive_kmods = all_kmods,
        transitive_koutlines = all_koutlines,
        modular = True,
        closure_excluded = depset(),
        cross_pkg_srcs = depset(),
        owned = depset(),
        edges = depset(),
        base_dill = base_dill,
        base_keys = base_keys,
        base_kmods = depset([base_kmod]),
        unseeded_base_kmods = depset([shelf_kmod]),
    )

    tools = struct(
        dartaotruntime = dartaotruntime,
        module_compiler = module_compiler,
        platform_dill = platform_dill,
        version = "3.11.0",
    )
    out_dill = ctx.actions.declare_file(ctx.label.name + ".dill")
    modular_executable_kernel(
        ctx = ctx,
        tools = tools,
        sources = [struct(uri = "org-dartlang-root:///pkg/test/main_test.dart", file = src_file)],
        packages = [_pkg("pkg", "pkg", "3.9")],
        dep_kernels = [dep_a, dep_b],
        output = out_dill,
        compile = kernel_compile_settings(),
        link = kernel_link_options(use_base_dill = True),
    )
    return [DefaultInfo(files = depset([out_dill]))]

_unseeded_base_kmods_fixture = rule(
    implementation = _unseeded_base_kmods_fixture_impl,
    attrs = {
        "_extra_dart_defines": attr.label(
            default = Label("//dart:extra_dart_defines"),
        ),
        "_kernel_link": attr.label(
            default = Label("//dart:kernel_link"),
            executable = True,
            cfg = "exec",
        ),
    },
)

def _unseeded_base_kmods_intersection_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    link_actions = [a for a in actions if a.mnemonic == "DartKernelLink"]
    asserts.equals(env, 1, len(link_actions), "registers one DartKernelLink action")
    link_input_basenames = [f.basename for f in link_actions[0].inputs.to_list()]
    asserts.true(
        env,
        any([b.endswith("_crypto.kmod") for b in link_input_basenames]),
        "crypto.kmod used by second base_dill helper is retained in DartKernelLink inputs",
    )
    asserts.true(
        env,
        any([b.endswith("_shelf.kmod") for b in link_input_basenames]),
        "shelf.kmod not seeded into base_dill is retained in DartKernelLink inputs",
    )
    asserts.false(
        env,
        any([b.endswith("_matcher.kmod") for b in link_input_basenames]),
        "matcher.kmod in base_kmods is pruned from DartKernelLink inputs",
    )
    return analysistest.end(env)

_unseeded_base_kmods_intersection_test = analysistest.make(
    _unseeded_base_kmods_intersection_test_impl,
)

def _user_test_runner_embeds_sources_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    kernel_actions = [a for a in actions if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(kernel_actions), "user binary named test_runner runs one DartKernel action")
    asserts.false(
        env,
        "--no-embed-sources" in kernel_actions[0].argv,
        "user dart_binary named test_runner retains embedded sources",
    )
    return analysistest.end(env)

_user_test_runner_embeds_sources_test = analysistest.make(
    _user_test_runner_embeds_sources_test_impl,
)

def _generated_test_runner_omits_sources_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    kernel_actions = [a for a in actions if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(kernel_actions), "generated test runner binary runs one DartKernel action")
    asserts.true(
        env,
        "--no-embed-sources" in kernel_actions[0].argv,
        "dart_binary with dart_test_runner_main passes --no-embed-sources",
    )
    return analysistest.end(env)

_generated_test_runner_omits_sources_test = analysistest.make(
    _generated_test_runner_omits_sources_test_impl,
)

def _has_cross_pkg_cycle_test_impl(ctx):
    env = unittest.begin(ctx)
    pkgs = [
        _pkg("a", "pkg/a"),
        _pkg("b", "pkg/b"),
        _pkg("leaf", "pkg/leaf"),
    ]
    asserts.equals(
        env,
        "a",
        package_of_source("pkg/a/lib/src/x.dart", pkgs),
        "package_of_source matches package lib/ prefix",
    )
    asserts.equals(
        env,
        None,
        package_of_source("other/lib/x.dart", pkgs),
        "package_of_source returns None when no package matches",
    )
    asserts.false(
        env,
        has_cross_pkg_cycle(
            "a",
            [_pkg("b", "pkg/b"), _pkg("leaf", "pkg/leaf")],
            owned = [
                ("//pkg/a:a", "pkg/a/lib/a.dart"),
                ("//pkg/b:b", "pkg/b/lib/b.dart"),
                ("//pkg/leaf:leaf", "pkg/leaf/lib/leaf.dart"),
            ],
            edges = [
                ("//pkg/a:a", "//pkg/b:b"),
                ("//pkg/b:b", "//pkg/leaf:leaf"),
            ],
            packages = pkgs,
        ),
        "a linear chain of distinct packages has no cross-package cycle",
    )
    asserts.true(
        env,
        has_cross_pkg_cycle(
            "a",
            [_pkg("a", "pkg/a"), _pkg("b", "pkg/b")],
            owned = [
                ("//pkg/a:a_base", "pkg/a/lib/a_base.dart"),
                ("//pkg/b:b", "pkg/b/lib/b.dart"),
                ("//pkg/a:a_top", "pkg/a/lib/a_top.dart"),
            ],
            edges = [
                ("//pkg/b:b", "//pkg/a:a_base"),
                ("//pkg/a:a_top", "//pkg/b:b"),
                ("//pkg/a:a_top", "//pkg/a:a_base"),
            ],
            packages = pkgs,
        ),
        "a package split across a_base <- b <- a_top has a cross-package cycle",
    )
    asserts.true(
        env,
        has_cross_pkg_cycle(
            "c",
            [_pkg("a", "pkg/a"), _pkg("c", "pkg/c")],
            owned = [
                ("//pkg/a:sib1", "pkg/a/lib/s1.dart"),
                ("//pkg/a:sib2", "pkg/a/lib/s2.dart"),
                ("//pkg/c:c", "pkg/c/lib/c.dart"),
            ],
            edges = [
                ("//pkg/c:c", "//pkg/a:sib1"),
                ("//pkg/c:c", "//pkg/a:sib2"),
            ],
            packages = [_pkg("a", "pkg/a"), _pkg("c", "pkg/c")],
        ),
        "two sibling targets sharing one package name in the closure trigger cross-package handling",
    )
    asserts.true(
        env,
        has_cross_pkg_cycle(
            "b",
            [_pkg("a", "pkg/a")],
            non_standalone = True,
        ),
        "a target with no-dart-analyze (non_standalone) triggers cross-package handling",
    )
    asserts.false(
        env,
        has_cross_pkg_cycle(
            "a",
            [_pkg("a", "pkg/a")],
            owned = [("//pkg/a:a", "pkg/a/lib/a.dart")],
            edges = [],
            packages = [_pkg("a", "pkg/a")],
            is_executable = True,
        ),
        "an executable in package a depending on a single library in package a is not a cycle",
    )
    asserts.true(
        env,
        has_cross_pkg_cycle(
            "a",
            [_pkg("a", "pkg/a"), _pkg("b", "pkg/b")],
            owned = [
                ("//pkg/a:a_base", "pkg/a/lib/a_base.dart"),
                ("//pkg/b:b", "pkg/b/lib/b.dart"),
            ],
            edges = [("//pkg/b:b", "//pkg/a:a_base")],
            packages = pkgs,
            is_executable = True,
        ),
        "an executable with own_package a whose dependency b depends on a_base closes a cycle",
    )
    return unittest.end(env)

def _cross_pkg_cycle_inputs_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    kernel_actions = [a for a in actions if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(kernel_actions), "registers one DartKernel entry action")
    entry_action = kernel_actions[0]
    input_short_paths = [f.short_path for f in entry_action.inputs.to_list()]
    asserts.true(
        env,
        "dart/tests/cross_pkg_cycle_fixture/pkg_a/lib/a_base.dart" in input_short_paths,
        "a_base.dart is a declared input of the entry module action",
    )
    asserts.true(
        env,
        "dart/tests/cross_pkg_cycle_fixture/pkg_b/lib/b.dart" in input_short_paths,
        "b.dart is a declared input of the entry module action",
    )
    asserts.true(
        env,
        "dart/tests/cross_pkg_cycle_fixture/pkg_a/lib/a_top.dart" in input_short_paths,
        "a_top.dart is a declared input of the entry module action",
    )
    asserts.false(
        env,
        "dart/tests/cross_pkg_cycle_fixture/pkg_leaf/lib/leaf.dart" in input_short_paths,
        "non-cyclic leaf.dart is not an input of the entry module action",
    )
    asserts.true(
        env,
        "--input-source" in entry_action.argv,
        "--input-source is passed to kernel_module for cross_pkg_srcs",
    )
    return analysistest.end(env)

_cross_pkg_cycle_inputs_test = analysistest.make(
    _cross_pkg_cycle_inputs_test_impl,
    config_settings = pruned_inputs_settings(),
)

def _part_sources_inputs_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[DartKernelInfo]
    asserts.true(env, info.modular, "part_lib builds a modular kernel")
    asserts.true(env, info.kmod != None, "part_lib declares a .kmod directory")
    cross_short_paths = [f.short_path for f in info.cross_pkg_srcs.to_list()]
    asserts.true(
        env,
        "dart/tests/part_sources_fixture/same_pkg/lib/parent.dart" in cross_short_paths,
        "parent.dart from dependency target in the same package is in part_lib's cross_pkg_srcs",
    )
    asserts.true(
        env,
        "dart/tests/part_sources_fixture/same_pkg/lib/uri_part.dart" in cross_short_paths,
        "uri_part.dart is in part_lib's cross_pkg_srcs",
    )
    return analysistest.end(env)

_part_sources_inputs_test = analysistest.make(
    _part_sources_inputs_test_impl,
    extra_target_under_test_aspects = [dart_kernel_module_aspect],
)

def _assert_remote_executable_reqs(env, action_kwargs, mnemonic):
    """Asserts a captured action's `execution_requirements` allow remote execution."""
    reqs = action_kwargs.get("execution_requirements") or {}
    for key in ["no-remote-exec", "local", "no-sandbox"]:
        asserts.false(
            env,
            key in reqs,
            "%s must not carry %s: %s" % (mnemonic, key, reqs),
        )

def _worker_execution_requirements_test_impl(ctx):
    env = unittest.begin(ctx)
    runs = []

    def _declare_file(name, sibling = None):  # buildifier: disable=unused-variable (the real one places the file beside `sibling`)
        return struct(basename = name, path = "out/" + name, short_path = name)

    def _args():
        return struct(
            use_param_file = lambda *_a, **_kw: None,
            set_param_file_format = lambda *_a, **_kw: None,
            add = lambda *_a, **_kw: None,
            add_all = lambda *_a, **_kw: None,
            add_joined = lambda *_a, **_kw: None,
        )

    fake_actions = struct(
        declare_file = _declare_file,
        write = lambda **_kw: None,
        args = _args,
        run = lambda **kw: runs.append(kw),
    )
    fake_ctx = struct(
        label = struct(name = "manual_target", package = "flutter/tests/foo"),
        attr = struct(tags = ["manual"], _kernel_link = None),
        rule = struct(attr = struct(tags = ["manual"])),
        bin_dir = struct(path = "bazel-out/k8-fastbuild/bin"),
        executable = struct(
            _kernel_link = _declare_file("kernel_link.dill"),
        ),
        toolchains = {},
        actions = fake_actions,
    )
    fake_tools = struct(
        dartaotruntime = _declare_file("dartaotruntime"),
        module_compiler = _declare_file("module_compiler.aot"),
        platform_dill = _declare_file("vm_platform_strong.dill"),
        version = "3.11.0",
    )
    kmod = _declare_file("manual_target.kmod")
    kernel_module_action(
        ctx = fake_ctx,
        tools = fake_tools,
        inputs = kernel_module_inputs(
            sources = [struct(uri = "package:a/a.dart", file = _declare_file("a.dart"))],
            packages = [_pkg("a", "pkg/a", "3.9")],
            dep_kmods = depset(),
        ),
        outputs = kernel_module_outputs(output = kmod),
        options = kernel_module_options(
            defines = [],
            droppable = False,
        ),
        compile = kernel_compile_settings(),
    )
    kernel_module_action(
        ctx = fake_ctx,
        tools = fake_tools,
        inputs = kernel_module_inputs(
            sources = [
                struct(uri = "package:a/f_%d.dart" % i, file = _declare_file("f_%d.dart" % i))
                for i in range(BIG_MODULE_MIN_SOURCES)
            ],
            packages = [_pkg("a", "pkg/a", "3.9")],
            dep_kmods = depset(),
        ),
        outputs = kernel_module_outputs(output = _declare_file("big_target.kmod")),
        options = kernel_module_options(
            defines = [],
            droppable = False,
        ),
        compile = kernel_compile_settings(),
    )
    kernel_link_action(
        ctx = fake_ctx,
        dep_kmods = depset(),
        entry = kmod,
        output = _declare_file("manual_target.dill"),
    )
    asserts.equals(env, 3, len(runs), "registers DartKernel, DartKernelBig, and DartKernelLink actions")
    expected_reqs = {
        "supports-workers": "1",
        "requires-worker-protocol": "proto",
        "supports-path-mapping": "1",
    }
    asserts.equals(
        env,
        # Not multiplexed: the front end compiles one module at a time.
        expected_reqs,
        runs[0]["execution_requirements"],
        "DartKernel sets worker and path-mapping execution_requirements even for manual target in flutter/tests",
    )
    asserts.equals(env, "DartKernelBig", runs[1]["mnemonic"], "big module uses DartKernelBig mnemonic")
    asserts.equals(
        env,
        expected_reqs,
        runs[1]["execution_requirements"],
        "DartKernelBig sets worker and path-mapping execution_requirements",
    )
    expected_link_reqs = dict(expected_reqs, **{"supports-multiplex-workers": "1"})
    asserts.equals(
        env,
        expected_link_reqs,
        runs[2]["execution_requirements"],
        "DartKernelLink sets multiplex worker and path-mapping execution_requirements even for manual target in flutter/tests",
    )
    _assert_remote_executable_reqs(env, runs[0], "DartKernel")
    _assert_remote_executable_reqs(env, runs[1], "DartKernelLink")

    # A part's keys hold paths and its output is a relative link: whoever writes or reads one needs the real folders.
    rooted = lambda name, root: struct(basename = name, path = root + "/" + name, short_path = name, root = struct(path = root), is_directory = False)
    for part_root in ["bazel-out/k8-fastbuild/bin", "bazel-out/k8-opt/bin"]:
        kernel_link_action(
            ctx = fake_ctx,
            dep_kmods = depset(),
            entry = kmod,
            output = rooted("t.dill", "bazel-out/k8-fastbuild/bin"),
            part = struct(dill = rooted("lib.part.dill", part_root), keys = rooted("lib.part.keys", part_root), src_count = 64),
            part_output = rooted("t.part", "bazel-out/k8-fastbuild/bin"),
        )
        asserts.false(env, "supports-path-mapping" in runs[-1]["execution_requirements"], "path mapping with a part in " + part_root)
        kernel_link_action(
            ctx = fake_ctx,
            dep_kmods = depset(),
            entry = kmod,
            output = rooted("t.dill", "bazel-out/k8-fastbuild/bin"),
            part = struct(dill = rooted("lib.part.dill", part_root), keys = rooted("lib.part.keys", part_root), src_count = 64),
            part_ref_output = rooted("t.part_ref", "bazel-out/k8-fastbuild/bin"),
        )
        asserts.false(env, "supports-path-mapping" in runs[-1]["execution_requirements"], "path mapping with a part_ref in " + part_root)
        asserts.false(
            env,
            any([f.basename == "lib.part.dill" for f in runs[-1]["inputs"].to_list()]),
            "part_ref_output link must not declare part.dill as a link input",
        )
        asserts.true(
            env,
            any([f.basename == "lib.part.keys" for f in runs[-1]["inputs"].to_list()]),
            "part_ref_output link must declare part.keys as a link input",
        )
    kernel_link_action(
        ctx = fake_ctx,
        dep_kmods = depset(),
        output = rooted("lib.part.dill", "bazel-out/k8-fastbuild/bin"),
        part_of = kmod,
        part_keys_out = rooted("lib.part.keys", "bazel-out/k8-fastbuild/bin"),
    )
    asserts.false(env, "supports-path-mapping" in runs[-1]["execution_requirements"], "path mapping where a part is written")
    return unittest.end(env)

def _kernel_link_label_abi_test_impl(ctx):
    """`kernel_link_action` omits `--label=` for prebuilt tools older than `PREBUILT_TOOL_ABI["kernel_link"]`."""
    env = unittest.begin(ctx)

    def _run_with(link_tool):
        added = []

        def _declare_file(name, sibling = None):  # buildifier: disable=unused-variable
            return struct(basename = name, path = "out/" + name, short_path = name)

        def _add_all(items, **_kw):
            added.extend(items.to_list() if type(items) == "depset" else list(items))

        fake_ctx = struct(
            label = "//app:app",
            attr = struct(_kernel_link = link_tool),
            executable = struct(_kernel_link = _declare_file("kernel_link.aot")),
            toolchains = {},
            actions = struct(
                declare_file = _declare_file,
                args = lambda: struct(
                    use_param_file = lambda *_a, **_kw: None,
                    set_param_file_format = lambda *_a, **_kw: None,
                    add = lambda *a, **_kw: added.extend(a),
                    add_all = _add_all,
                    add_joined = lambda *_a, **_kw: None,
                ),
                run = lambda **_kw: None,
            ),
        )
        kernel_link_action(
            ctx = fake_ctx,
            dep_kmods = depset(),
            entry = _declare_file("app.entry.kmod"),
            output = _declare_file("app.dill"),
        )
        return [a for a in added if type(a) == "string" and a.startswith("--label")]

    asserts.equals(
        env,
        [],
        _run_with({PrebuiltToolAbiInfo: PrebuiltToolAbiInfo(abi = 0)}),
        "ABI 0 prebuilt kernel_link (e.g. rules_flutter 1.16.0) must not receive --label=",
    )
    asserts.equals(
        env,
        ["--label=//app:app"],
        _run_with({PrebuiltToolAbiInfo: PrebuiltToolAbiInfo(abi = 1)}),
        "ABI 1 prebuilt kernel_link (e.g. rules_flutter 1.17.0) must still receive --label=",
    )
    asserts.equals(
        env,
        ["--label=//app:app"],
        _run_with({PrebuiltToolAbiInfo: PrebuiltToolAbiInfo(abi = PREBUILT_TOOL_ABI["kernel_link"])}),
        "current-ABI prebuilt kernel_link must receive --label=",
    )
    asserts.equals(
        env,
        ["--label=//app:app"],
        _run_with({}),
        "source-built kernel_link (no PrebuiltToolAbiInfo) must receive --label=",
    )
    asserts.false(
        env,
        kernel_link_supports_part_ref(struct(attr = struct(_kernel_link = {PrebuiltToolAbiInfo: PrebuiltToolAbiInfo(abi = 0)}))),
        "ABI 0 prebuilt kernel_link does not support --part-ref-output",
    )
    asserts.false(
        env,
        kernel_link_supports_part_ref(struct(attr = struct(_kernel_link = {PrebuiltToolAbiInfo: PrebuiltToolAbiInfo(abi = 1)}))),
        "ABI 1 prebuilt kernel_link does not support --part-ref-output",
    )
    asserts.true(
        env,
        kernel_link_supports_part_ref(struct(attr = struct(_kernel_link = {PrebuiltToolAbiInfo: PrebuiltToolAbiInfo(abi = 2)}))),
        "ABI 2 prebuilt kernel_link supports --part-ref-output",
    )
    asserts.true(
        env,
        kernel_link_supports_part_ref(struct(attr = struct(_kernel_link = {}))),
        "source-built kernel_link supports --part-ref-output",
    )
    return unittest.end(env)

_kernel_link_label_abi_test = unittest.make(_kernel_link_label_abi_test_impl)

def _outline_publish_execution_requirements_test_impl(ctx):
    env = unittest.begin(ctx)
    symlinks, spawns = [], []
    fake_ctx = struct(
        actions = struct(
            symlink = lambda **kw: symlinks.append(kw),
            run = lambda **kw: spawns.append(kw),
            run_shell = lambda **kw: spawns.append(kw),
        ),
    )
    raw = struct(path = "out/lib.koutline.raw", short_path = "pkg/lib.koutline.raw")
    published = struct(path = "out/lib.koutline", short_path = "pkg/lib.koutline")
    publish_outline(fake_ctx, raw, published)

    # A symlink Bazel makes itself: no spawn, so no shell and nothing for a sandbox to run.
    asserts.equals(env, [], spawns, "publish_outline registers no spawn action")
    asserts.equals(env, 1, len(symlinks), "publish_outline registers one symlink action")
    if symlinks:
        asserts.equals(env, published, symlinks[0]["output"], "the published outline is the symlink")
        asserts.equals(env, raw, symlinks[0]["target_file"], "it points at the raw outline")
        _assert_remote_executable_reqs(env, symlinks[0], "Symlink")
        asserts.equals(env, ["output", "progress_message", "target_file"], sorted(symlinks[0].keys()), "and carries no execution requirements")
    return unittest.end(env)

def _module_execution_requirements_test_impl(ctx):
    """Neither `kernel_module_action`, `publish_outline`, nor `kernel_link_action` sets `no-remote-exec`, `local`, or `no-sandbox`."""
    env = unittest.begin(ctx)
    for tags in [[], ["manual"]]:
        runs = []
        symlinks = []
        shells = []

        def _declare_file(name, sibling = None):  # buildifier: disable=unused-variable (the real one places the file beside `sibling`)
            return struct(basename = name, path = "out/" + name, short_path = name)

        def _args():
            return struct(
                use_param_file = lambda *_a, **_kw: None,
                set_param_file_format = lambda *_a, **_kw: None,
                add = lambda *_a, **_kw: None,
                add_all = lambda *_a, **_kw: None,
            )

        fake_actions = struct(
            declare_file = _declare_file,
            write = lambda **_kw: None,
            args = _args,
            symlink = lambda **kw: symlinks.append(kw),
            run = lambda **kw: runs.append(kw),
            run_shell = lambda **kw: shells.append(kw),
        )
        fake_ctx = struct(
            label = struct(name = "mod_target", package = "dart/tests/foo"),
            attr = struct(tags = tags, _kernel_link = None),
            rule = struct(attr = struct(tags = tags)),
            bin_dir = struct(path = "bazel-out/k8-fastbuild/bin"),
            executable = struct(
                _kernel_link = _declare_file("kernel_link.dill"),
            ),
            toolchains = {},
            actions = fake_actions,
        )
        fake_tools = struct(
            dartaotruntime = _declare_file("dartaotruntime"),
            module_compiler = _declare_file("module_compiler.aot"),
            platform_dill = _declare_file("vm_platform_strong.dill"),
            version = "3.11.0",
        )
        kmod = _declare_file("mod_target.kmod")
        koutline_raw = _declare_file("mod_target.koutline.raw")
        koutline = _declare_file("mod_target.koutline")
        kernel_module_action(
            ctx = fake_ctx,
            tools = fake_tools,
            inputs = kernel_module_inputs(
                sources = [struct(uri = "package:a/a.dart", file = _declare_file("a.dart"))],
                packages = [_pkg("a", "pkg/a", "3.9")],
                dep_kmods = depset(),
            ),
            outputs = kernel_module_outputs(output = kmod, koutline = koutline_raw),
            options = kernel_module_options(
                defines = [],
                droppable = False,
            ),
            compile = kernel_compile_settings(),
        )
        publish_outline(fake_ctx, koutline_raw, koutline)
        kernel_link_action(
            ctx = fake_ctx,
            dep_kmods = depset(),
            entry = kmod,
            output = _declare_file("mod_target.dill"),
        )
        asserts.equals(env, 2, len(runs), "registers DartKernel and DartKernelLink actions")
        asserts.equals(env, [], shells, "publish_outline registers no shell action")
        asserts.equals(env, 1, len(symlinks), "registers one publish_outline symlink action")
        for r in runs:
            _assert_remote_executable_reqs(env, r, r.get("mnemonic"))
        for s in symlinks:
            _assert_remote_executable_reqs(env, s, "Symlink")
            asserts.equals(env, ["output", "progress_message", "target_file"], sorted(s.keys()), "publish_outline symlink carries no execution_requirements")
    return unittest.end(env)

def _unused_inputs_wiring_test_impl(ctx):
    env = unittest.begin(ctx)
    runs = []
    added = []

    def _declare_file(name, sibling = None):  # buildifier: disable=unused-variable (the real one places the file beside `sibling`)
        return struct(basename = name, path = "out/" + name, short_path = name)

    def _add_all(*a, **kw):
        if "before_each" in kw:
            values = a[0].to_list() if type(a[0]) == "depset" else list(a[0])
            if values:
                added.append((kw["before_each"], values))

    def _args():
        return struct(
            use_param_file = lambda *_a, **_kw: None,
            set_param_file_format = lambda *_a, **_kw: None,
            add = lambda *_a: added.append(_a),
            add_all = _add_all,
        )

    fake_actions = struct(
        declare_file = _declare_file,
        write = lambda **_kw: None,
        args = _args,
        run = lambda **kw: runs.append(kw),
    )
    fake_ctx = struct(
        label = struct(name = "manual_target", package = "flutter/tests/foo"),
        attr = struct(tags = ["manual"], _kernel_link = None),
        rule = struct(attr = struct(tags = ["manual"])),
        bin_dir = struct(path = "bazel-out/k8-fastbuild/bin"),
        executable = struct(
            _kernel_link = _declare_file("kernel_link.dill"),
        ),
        toolchains = {},
        actions = fake_actions,
    )
    fake_tools = struct(
        dartaotruntime = _declare_file("dartaotruntime"),
        module_compiler = _declare_file("module_compiler.aot"),
        platform_dill = _declare_file("vm_platform_strong.dill"),
        version = "3.11.0",
    )

    def _compile(unused_inputs = False):
        kernel_module_action(
            ctx = fake_ctx,
            tools = fake_tools,
            inputs = kernel_module_inputs(
                sources = [struct(uri = "package:a/a.dart", file = _declare_file("a.dart"))],
                packages = [_pkg("a", "pkg/a", "3.9")],
                dep_kmods = depset(),
            ),
            outputs = kernel_module_outputs(
                output = _declare_file("manual_target.kmod"),
                unused_inputs = unused_inputs,
            ),
            options = kernel_module_options(
                defines = [],
                droppable = False,
            ),
            compile = kernel_compile_settings(),
        )

    _compile(unused_inputs = True)
    asserts.equals(env, 1, len(runs), "registers one DartKernel action")
    asserts.true(
        env,
        runs[0]["unused_inputs_list"] != None,
        "unused_inputs = True passes unused_inputs_list to the action",
    )
    asserts.equals(
        env,
        "manual_target.kmod.unused_inputs",
        runs[0]["unused_inputs_list"].basename,
        "the list file sits next to the module output",
    )
    flags = [a[0] for a in added]
    asserts.true(
        env,
        "--unused-inputs-list" in flags,
        "unused_inputs = True forwards --unused-inputs-list to kernel_module",
    )
    asserts.true(
        env,
        "--own-source-file" in flags,
        "unused_inputs = True reports own sources for the used-input check",
    )

    # list_closure = True writes <output>.closure when unused_inputs = True, and keeps own records in argv.
    def _isolated_args():
        items = []

        def _add_all_isolated(*a, **kw):
            if "before_each" in kw:
                values = a[0].to_list() if type(a[0]) == "depset" else list(a[0])
                if values:
                    items.append((kw["before_each"], values))

        return struct(
            items = items,
            use_param_file = lambda *_a, **_kw: None,
            set_param_file_format = lambda *_a, **_kw: None,
            add = lambda *_a: items.append(_a),
            add_all = _add_all_isolated,
        )

    writes = []
    fake_actions_with_write = struct(
        declare_file = _declare_file,
        write = lambda output = None, content = None, **_kw: writes.append((output, content)),
        args = _isolated_args,
        run = lambda **kw: runs.append(kw),
    )
    fake_ctx_with_write = struct(
        label = fake_ctx.label,
        attr = fake_ctx.attr,
        rule = fake_ctx.rule,
        bin_dir = fake_ctx.bin_dir,
        executable = fake_ctx.executable,
        toolchains = fake_ctx.toolchains,
        actions = fake_actions_with_write,
    )
    for unused in [True, False]:
        writes.clear()
        runs.clear()
        kernel_module_action(
            ctx = fake_ctx_with_write,
            tools = fake_tools,
            inputs = kernel_module_inputs(
                sources = [struct(uri = "package:a/a.dart", file = _declare_file("a.dart"))],
                packages = ([_pkg("a", "pkg/a", "3.9")], depset([_pkg("b", "pkg/b", "")])),
                dep_kmods = depset([_declare_file("b.koutline")]),
                list_closure = True,
            ),
            outputs = kernel_module_outputs(
                output = _declare_file("manual_target.kmod"),
                unused_inputs = unused,
            ),
            options = kernel_module_options(defines = [], droppable = False),
            compile = kernel_compile_settings(),
        )
        closure_writes = [w for w in writes if w[0].basename.endswith(".closure")]
        flags = [a[0] for a in runs[0]["arguments"][1].items]
        if unused:
            asserts.equals(env, 1, len(closure_writes), "list_closure + unused_inputs writes .closure file")
            asserts.equals(env, "manual_target.kmod.closure", closure_writes[0][0].basename)
            asserts.true(env, "--closure-file" in flags, "--closure-file is passed when list_closure + unused_inputs")
            asserts.false(env, "--input-kmod" in flags, "--input-kmod moves out of argv into .closure")
            asserts.true(env, closure_writes[0][0] in runs[0]["inputs"].to_list(), ".closure is a direct input")
            closure_flags = [a[0] for a in closure_writes[0][1].items]
            asserts.true(env, "--record" in closure_flags, "closure file holds transitive --record")
            asserts.true(env, "--input-kmod" in closure_flags, "closure file holds --input-kmod")
        else:
            asserts.equals(env, 0, len(closure_writes), "without unused_inputs, no .closure file is written")
            asserts.false(env, "--closure-file" in flags, "without unused_inputs, --closure-file is omitted")
            asserts.true(env, "--input-kmod" in flags, "without unused_inputs, --input-kmod stays in argv")

    runs.clear()
    added.clear()
    _compile()
    asserts.equals(env, 1, len(runs), "registers one DartKernel action by default")
    asserts.true(
        env,
        runs[0]["unused_inputs_list"] == None,
        "the default registers the historical action with no list",
    )
    flags = [a[0] for a in added]
    asserts.true(
        env,
        "--unused-inputs-list" not in flags,
        "the default passes no --unused-inputs-list to kernel_module",
    )
    asserts.true(
        env,
        "--embed-sources" not in flags,
        "the default passes no --embed-sources to kernel_module",
    )
    return unittest.end(env)

def _embed_sources_wiring_test_impl(ctx):
    env = unittest.begin(ctx)
    added = []

    def _declare_file(name, sibling = None):  # buildifier: disable=unused-variable (the real one places the file beside `sibling`)
        return struct(basename = name, path = "out/" + name, short_path = name)

    def _args():
        return struct(
            use_param_file = lambda *_a, **_kw: None,
            set_param_file_format = lambda *_a, **_kw: None,
            add = lambda *_a: added.append(_a),
            add_all = lambda *_a, **_kw: None,
        )

    fake_ctx = struct(
        label = struct(name = "manual_target", package = "flutter/tests/foo"),
        attr = struct(tags = ["manual"], _kernel_link = None),
        rule = struct(attr = struct(tags = ["manual"])),
        bin_dir = struct(path = "bazel-out/k8-fastbuild/bin"),
        executable = struct(_kernel_link = _declare_file("kernel_link.dill")),
        toolchains = {},
        actions = struct(
            declare_file = _declare_file,
            write = lambda **_kw: None,
            args = _args,
            run = lambda **_kw: None,
        ),
    )
    fake_tools = struct(
        dartaotruntime = _declare_file("dartaotruntime"),
        module_compiler = _declare_file("module_compiler.aot"),
        platform_dill = _declare_file("vm_platform_strong.dill"),
        version = "3.11.0",
    )
    kernel_module_action(
        ctx = fake_ctx,
        tools = fake_tools,
        inputs = kernel_module_inputs(
            sources = [struct(uri = "package:a/a.dart", file = _declare_file("a.dart"))],
            packages = [_pkg("a", "pkg/a", "3.9")],
            dep_kmods = depset(),
        ),
        outputs = kernel_module_outputs(output = _declare_file("manual_target.kmod")),
        options = kernel_module_options(defines = [], droppable = False),
        compile = kernel_compile_settings(embed_sources = True),
    )
    flags = [a[0] for a in added]
    asserts.true(
        env,
        "--embed-sources" in flags,
        "embed_sources = True forwards --embed-sources to kernel_module",
    )
    return unittest.end(env)

def _closure_file_fallback_test_impl(ctx):
    env = unittest.begin(ctx)

    def _run_case(closure_file_supported, closure_defines_supported, short_names = True):
        writes = []
        runs = []

        def _declare_file(name, sibling = None):  # buildifier: disable=unused-variable
            return struct(basename = name, path = "out/" + name, short_path = name)

        def _args():
            items = []
            return struct(
                items = items,
                use_param_file = lambda *_a, **_kw: None,
                set_param_file_format = lambda *_a, **_kw: None,
                add = lambda *a: items.append(a),
                add_all = lambda *a, **kw: items.append((a, kw)),
            )

        fake_ctx = struct(
            label = struct(name = "lib", package = "dart/tests/foo"),
            attr = struct(tags = ["manual"], _kernel_link = None),
            rule = struct(attr = struct(tags = ["manual"])),
            bin_dir = struct(path = "bazel-out/k8-fastbuild/bin"),
            executable = struct(_kernel_link = _declare_file("kernel_link.dill")),
            toolchains = {},
            actions = struct(
                declare_file = _declare_file,
                write = lambda *a, **kw: writes.append((a, kw)),
                args = _args,
                run = lambda **kw: runs.append(kw),
            ),
        )
        fake_tools = struct(
            dartaotruntime = _declare_file("dartaotruntime"),
            module_compiler = _declare_file("module_compiler.aot"),
            platform_dill = _declare_file("vm_platform_strong.dill"),
            version = "3.11.0",
            closure_file = closure_file_supported,
            closure_defines = closure_defines_supported,
        )
        own = _pkg("own", "pkg/own", "3.9")
        trans = _pkg("trans", "pkg/trans", "3.9")
        dep_kmod = _declare_file("dep.kmod")
        kernel_module_action(
            ctx = fake_ctx,
            tools = fake_tools,
            inputs = kernel_module_inputs(
                sources = [struct(uri = "package:own/own.dart", file = _declare_file("own.dart"))],
                packages = (depset([own]), depset([trans])),
                dep_kmods = depset([dep_kmod]),
                list_closure = True,
                short_names = short_names,
            ),
            outputs = kernel_module_outputs(
                output = _declare_file("lib.kmod"),
                unused_inputs = True,
            ),
            options = kernel_module_options(defines = ["FOO=bar"], droppable = False),
            compile = kernel_compile_settings(),
        )
        return runs[0]["arguments"][1].items, writes, runs

    def _define_lists(items):
        return [
            v
            for entry in items
            if len(entry) == 2 and type(entry[1]) == "dict" and entry[1].get("format_each") == "-D%s" and entry[0][0]
            for v in entry[0][0]
        ]

    added_off, writes_off, runs_off = _run_case(False, False)
    flags_off = [a[0] for a in added_off if type(a[0]) == "string"]
    all_before_each_off = [a[1].get("before_each") for a in added_off if len(a) == 2 and type(a[1]) == "dict"]
    asserts.false(env, "--closure-file" in flags_off, "closure_file = False omits --closure-file")
    asserts.true(env, "--input-kmod" in all_before_each_off, "closure_file = False keeps --input-kmod inline")
    asserts.equals(env, ["FOO=bar"], _define_lists(added_off), "closure_file = False keeps -D defines inline")
    asserts.equals(env, 0, len(writes_off), "closure_file = False writes no .closure file")
    asserts.true(env, runs_off[0]["unused_inputs_list"] != None, "closure_file = False keeps unused_inputs_list")

    added_abi1, writes_abi1, runs_abi1 = _run_case(True, False)
    flags_abi1 = [a[0] for a in added_abi1 if type(a[0]) == "string"]
    all_before_each_abi1 = [a[1].get("before_each") for a in added_abi1 if len(a) == 2 and type(a[1]) == "dict"]
    closure_before_each_abi1 = [a[1].get("before_each") for a in writes_abi1[0][0][1].items if len(a) == 2 and type(a[1]) == "dict"]
    asserts.true(env, "--closure-file" in flags_abi1, "closure_file = True passes --closure-file")
    asserts.false(env, "--input-kmod" in all_before_each_abi1, "closure_file = True moves --input-kmod out of args")
    asserts.equals(env, ["FOO=bar"], _define_lists(added_abi1), "closure_defines = False keeps -D defines inline")
    asserts.equals(env, 1, len(writes_abi1), "closure_file = True writes one .closure file")
    asserts.true(env, "--input-kmod" in closure_before_each_abi1, ".closure file contains --input-kmod")
    asserts.equals(env, [], _define_lists(writes_abi1[0][0][1].items), "closure_defines = False keeps -D defines out of .closure")
    asserts.true(env, runs_abi1[0]["unused_inputs_list"] != None, "closure_file = True keeps unused_inputs_list")

    added_on, writes_on, runs_on = _run_case(True, True)
    flags_on = [a[0] for a in added_on if type(a[0]) == "string"]
    all_before_each_on = [a[1].get("before_each") for a in added_on if len(a) == 2 and type(a[1]) == "dict"]
    closure_before_each = [a[1].get("before_each") for a in writes_on[0][0][1].items if len(a) == 2 and type(a[1]) == "dict"]
    asserts.true(env, "--closure-file" in flags_on, "closure_file = True passes --closure-file")
    asserts.false(env, "--input-kmod" in all_before_each_on, "closure_file = True moves --input-kmod out of args")
    asserts.equals(env, [], _define_lists(added_on), "closure_defines = True moves -D defines out of args")
    asserts.equals(env, 1, len(writes_on), "closure_file = True writes one .closure file")
    asserts.true(env, "--input-kmod" in closure_before_each, ".closure file contains --input-kmod")
    asserts.true(env, "--closure-root" in all_before_each_on, "closure_relative = True passes --closure-root")
    asserts.equals(env, ["FOO=bar"], _define_lists(writes_on[0][0][1].items), ".closure file contains -D defines")
    asserts.true(env, runs_on[0]["unused_inputs_list"] != None, "closure_file = True keeps unused_inputs_list")
    asserts.true(env, [a[1] for a in writes_on[0][0][1].items if len(a) == 2 and type(a[1]) == "dict" and a[1].get("before_each") == "--input-kmod"][0].get("map_each") != None, "short names by default")
    asserts.true(env, "supports-path-mapping" in runs_on[0]["execution_requirements"], "short names let Bazel map paths")

    added_whole, writes_whole, runs_whole = _run_case(True, True, short_names = False)
    asserts.equals(env, None, [a[1] for a in writes_whole[0][0][1].items if len(a) == 2 and type(a[1]) == "dict" and a[1].get("before_each") == "--input-kmod"][0].get("map_each"), "short_names = False writes whole paths")
    asserts.false(env, "--closure-root" in [a[1].get("before_each") for a in added_whole if len(a) == 2 and type(a[1]) == "dict"], "whole paths need no root")
    asserts.false(env, "supports-path-mapping" in runs_whole[0]["execution_requirements"], "Bazel maps no path inside the closure file")

    rel_writes = []
    rel_ctx = struct(
        actions = struct(
            declare_file = lambda name, sibling = None: struct(basename = name, path = "bazel-out/k8-fastbuild/bin/" + name, short_path = name),
            args = lambda: struct(
                items = [],
                set_param_file_format = lambda *_a, **_kw: None,
                add_all = lambda *a, **kw: rel_writes.append((a, kw)),
            ),
            write = lambda *_a, **_kw: None,
        ),
    )
    rel_out = struct(basename = "lib.kmod", path = "bazel-out/k8-fastbuild/bin/pkg/lib.kmod", root = struct(path = "bazel-out/k8-fastbuild/bin"))
    rel_dep = struct(basename = "dep.koutline", path = "bazel-out/k8-fastbuild/bin/pkg/dep.koutline", root = struct(path = "bazel-out/k8-fastbuild/bin"))
    rel_st_dep = struct(basename = "st.koutline", path = "bazel-out/k8-fastbuild-ST-123/bin/pkg/st.koutline", root = struct(path = "bazel-out/k8-fastbuild-ST-123/bin"))
    write_closure_file(rel_ctx, rel_out, depset([rel_dep]), relative = True)
    mapped = rel_writes[0][1]["map_each"](rel_dep)
    asserts.equals(env, "=|bin|pkg/dep.koutline", mapped, "write_closure_file(..., relative = True) strips config to =|bin|<rel>")
    asserts.equals(env, "=-ST-123|bin|pkg/st.koutline", rel_writes[0][1]["map_each"](rel_st_dep), "preserves -ST- transition suffix")
    return unittest.end(env)

_closure_file_fallback_test = unittest.make(_closure_file_fallback_test_impl)

def _closure_config_test_impl(ctx):
    env = unittest.begin(ctx)
    plain = "bazel-out/k8-fastbuild/bin"
    of = lambda config: struct(closure_config = config, koutline = None)
    outline = lambda root: struct(koutline = struct(root = struct(path = root)))
    for want, deps, own, why in [
        ("k8-fastbuild", [], plain, "a library over nothing"),
        ("k8-fastbuild", [of("k8-fastbuild"), of("k8-fastbuild")], plain, "one mode"),
        ("k8-fastbuild", [outline("bazel-out/k8-fastbuild-ST-12/bin")], plain, "the short name keeps `-ST-12`"),
        ("", [of("k8-fastbuild"), of("k8-opt")], plain, "a direct dependency in another mode"),
        ("", [of("")], plain, "another mode deeper down"),
        ("", [outline("bazel-out/k8-opt/bin")], plain, "a provider that does not say, in another mode"),
        ("k8-opt", [of("k8-opt")], None, "a facade has the one of its dependencies"),
        ("", [of("k8-opt"), of("k8-fastbuild")], None, "a facade over two modes"),
        (None, [struct(koutline = None)], None, "a facade over nothing"),
    ]:
        asserts.equals(env, want, closure_config(deps, own), why)

    # A rule set of somebody else may build the provider without the field.
    foreign = lambda root: DartKernelInfo(modular = True, koutline = struct(root = struct(path = root)))
    asserts.equals(env, "k8-fastbuild", closure_config([foreign(plain)], plain), "a foreign provider in one mode")
    asserts.equals(env, "", closure_config([foreign("bazel-out/k8-opt/bin")], plain), "a foreign provider in another mode")
    asserts.equals(env, "k8-fastbuild", closure_config([DartKernelInfo(modular = False)], plain), "a foreign provider without a module")
    return unittest.end(env)

_closure_config_test = unittest.make(_closure_config_test_impl)

def _entry_unused_inputs_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    actions = analysistest.target_actions(env)

    kernel_actions = [a for a in actions if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(kernel_actions), "modular kernel binary registers one DartKernel entry action")
    kernel_out_basenames = [f.basename for f in kernel_actions[0].outputs.to_list()]
    asserts.true(
        env,
        target.label.name + ".entry.kmod.unused_inputs" in kernel_out_basenames,
        "DartKernel entry action declares the unused-inputs list",
    )
    asserts.true(
        env,
        "--closure-file" in kernel_actions[0].argv,
        "DartKernel clean-closure entry passes --closure-file",
    )
    asserts.false(
        env,
        "--input-kmod" in kernel_actions[0].argv,
        "DartKernel clean-closure entry moves --input-kmod out of argv",
    )
    asserts.true(
        env,
        target.label.name + ".entry.kmod.closure" in [f.basename for f in kernel_actions[0].inputs.to_list()],
        "DartKernel entry declares .entry.kmod.closure as an input",
    )
    asserts.true(
        env,
        "--input-library-digests" in kernel_actions[0].argv,
        "DartKernel entry reads the library digests of its dependencies",
    )
    return analysistest.end(env)

# Isolated: the module action's unused-inputs list names its .closure file
# when it reads no environment key, so once a build in the same server has run
# the action, Bazel prunes that file from its inputs.
_entry_unused_inputs_test = analysistest.make(
    _entry_unused_inputs_test_impl,
    config_settings = pruned_inputs_settings(),
)

def _library_unused_inputs_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    actions = analysistest.target_actions(env)

    kernel_actions = [a for a in actions if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(kernel_actions), "dart_library registers one DartKernel module action")
    kernel_out_basenames = [f.basename for f in kernel_actions[0].outputs.to_list()]
    asserts.true(
        env,
        target.label.name + ".kmod.unused_inputs" in kernel_out_basenames,
        "DartKernel module action declares the unused-inputs list",
    )
    asserts.true(
        env,
        "--closure-file" in kernel_actions[0].argv,
        "DartKernel library action passes --closure-file",
    )
    asserts.false(
        env,
        "--input-kmod" in kernel_actions[0].argv,
        "DartKernel library action moves --input-kmod out of argv",
    )
    asserts.true(
        env,
        target.label.name + ".kmod.closure" in [f.basename for f in kernel_actions[0].inputs.to_list()],
        "DartKernel library action declares .kmod.closure as an input",
    )
    return analysistest.end(env)

# Isolated: the module action's unused-inputs list names its .closure file
# when it reads no environment key, so once a build in the same server has run
# the action, Bazel prunes that file from its inputs.
_library_unused_inputs_test = analysistest.make(
    _library_unused_inputs_test_impl,
    config_settings = pruned_inputs_settings(),
)

def _library_digests_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)

    kernel_actions = [a for a in actions if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(kernel_actions), "dart_library registers one DartKernel module action")
    action = kernel_actions[0]
    argv = action.argv
    outputs = [f.short_path for f in action.outputs.to_list()]
    pkg = "dart/tests/part_sources_fixture/same_pkg"

    # The module writes one digest per source, keyed by the source's path,
    # the list of them, its exported extensions, and its exported names in
    # 1 shard for a module of fewer than 16 sources (2 here).
    for out in [".libraries", ".extensions", ".names/0", pkg + "/lib/named_part.dart", pkg + "/lib/uri_part.dart"]:
        asserts.true(env, pkg + "/part_lib.klib/" + out in outputs, "the module action declares part_lib.klib/" + out)
    asserts.false(env, pkg + "/part_lib.klib/.names/1" in outputs, "1 name shard for <16 sources, no more")
    asserts.true(env, "--output-library-digests" in argv, "the module action writes its library digests")
    at = argv.index("--name-shards") if "--name-shards" in argv else -1
    asserts.true(env, at >= 0 and argv[at + 1] == "1", "the module action names how many name shards it writes")
    keys = [argv[i + 1] for i in range(len(argv) - 1) if argv[i] == "--library-digest"]
    asserts.equals(env, [pkg + "/lib/named_part.dart", pkg + "/lib/uri_part.dart"], keys, "one key per source")

    # It reads those of its direct dependency, named by that dependency's
    # outline, so the unused-inputs list can name each one it did not use.
    at = argv.index("--input-library-digests") if "--input-library-digests" in argv else -1
    asserts.true(env, at >= 0, "the module action reads its dependency's library digests")
    if at >= 0:
        asserts.true(env, argv[at + 1].endswith(pkg + "/parent_lib.koutline"), "the digests follow the outline they digest")
        asserts.true(env, argv[at + 2].endswith(pkg + "/parent_lib.klib"), "then the directory they sit in")
    inputs = [f.short_path for f in action.inputs.to_list()]
    for dep in [".libraries", ".extensions", ".names/0", pkg + "/lib/parent.dart"]:
        asserts.true(env, pkg + "/parent_lib.klib/" + dep in inputs, "the module action reads parent_lib.klib/" + dep)
    asserts.false(env, pkg + "/parent_lib.klib/.names/1" in inputs, "parent_lib has 1 source, so only 1 name shard")
    return analysistest.end(env)

# Isolated: the module action's unused-inputs list names the parent's digests
# when the module needs none of the parent, and once a build in the same
# server has run the action, Bazel prunes them from its inputs.
_library_digests_test = analysistest.make(
    _library_digests_test_impl,
    config_settings = pruned_inputs_settings(),
)

def _no_library_digests_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, None, target[DartKernelInfo].library_digests, "feature off passes library_digests = None")
    kernel_actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(kernel_actions), "dart_library registers one DartKernel module action")
    action = kernel_actions[0]
    outputs = [f.short_path for f in action.outputs.to_list()]
    asserts.false(env, any([".klib/" in p for p in outputs]), "no .klib outputs when feature is disabled: %s" % outputs)
    argv = action.argv
    asserts.false(env, "--output-library-digests" in argv, "no --output-library-digests when feature is disabled")
    asserts.false(env, "--name-shards" in argv, "no --name-shards when feature is disabled")
    asserts.false(env, "--library-digest" in argv, "no --library-digest when feature is disabled")
    return analysistest.end(env)

_no_library_digests_test = analysistest.make(
    _no_library_digests_test_impl,
    config_settings = pruned_inputs_settings(),
)

def _no_library_digests_dependant_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(env, target[DartKernelInfo].library_digests != None, "dependant keeps its own library digests")
    kernel_actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(kernel_actions), "dart_library registers one DartKernel module action")
    action = kernel_actions[0]
    argv = action.argv
    pkg = "dart/tests/part_sources_fixture/same_pkg"
    outputs = [f.short_path for f in action.outputs.to_list()]
    asserts.true(env, pkg + "/no_digests_part_lib.klib/.libraries" in outputs, "dependant writes its own library digests")
    asserts.true(env, "--output-library-digests" in argv, "dependant writes its own library digests")
    asserts.false(env, "--input-library-digests" in argv, "no --input-library-digests for a dependency without digests")
    inputs = [f.short_path for f in action.inputs.to_list()]
    asserts.false(env, any([pkg + "/no_digests_parent_lib.klib/" in p for p in inputs]), "no digest inputs for parent without digests")
    asserts.true(
        env,
        pkg + "/no_digests_parent_lib.koutline" in inputs or any([p.startswith(pkg + "/no_digests_parent_lib.koutline/") for p in inputs]),
        "dependant still reads parent outline",
    )
    return analysistest.end(env)

_no_library_digests_dependant_test = analysistest.make(
    _no_library_digests_dependant_test_impl,
    config_settings = pruned_inputs_settings(),
)

def _request_argv(actions, action):
    """The request of a module compile: its `argv`, followed by the lines of its `--closure-file`, which the worker reads in place."""
    argv = action.argv
    if "--closure-file" not in argv:
        return argv
    path = argv[argv.index("--closure-file") + 1]
    for a in actions:
        if a.content != None and [f for f in a.outputs.to_list() if f.path == path]:
            return argv + a.content.split("\n")
    fail("no action writes %s" % path)

def _outline_publish_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    pkg = "dart/tests/part_sources_fixture/same_pkg"

    # The compile writes the outline to a private directory...
    kernel_actions = [a for a in actions if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(kernel_actions), "dart_library registers one DartKernel module action")
    argv = _request_argv(actions, kernel_actions[0])
    at = argv.index("--output-outline") if "--output-outline" in argv else -1
    asserts.true(env, at >= 0 and argv[at + 1].endswith(pkg + "/part_lib.koutline.raw"), "the compile writes the outline to <name>.koutline.raw")

    # ...and one symlink action publishes it, from the raw directory alone.
    published = [a for a in actions if [f for f in a.outputs.to_list() if f.short_path == pkg + "/part_lib.koutline"]]
    asserts.equals(env, 1, len(published), "dart_library registers one action that writes the published outline")
    if published:
        ins = [f.short_path for f in published[0].inputs.to_list()]
        outs = [f.short_path for f in published[0].outputs.to_list()]
        asserts.equals(env, "Symlink", published[0].mnemonic, "the published outline is a symlink action")
        asserts.equals(env, [pkg + "/part_lib.koutline.raw"], ins, "the symlink points at the raw outline alone")
        asserts.equals(env, [pkg + "/part_lib.koutline"], outs, "the symlink writes the published outline")
        asserts.equals(env, None, published[0].argv, "Bazel makes the symlink itself: no spawn, no shell")
    asserts.equals(env, [], [a for a in actions if a.mnemonic == "DartOutlineStable"], "no outline copy spawn is left")

    # The published directory is what the module's own digests pair with and
    # what dependants declare: nothing names a raw outline of a dependency.
    at = argv.index("--input-library-digests") if "--input-library-digests" in argv else -1
    asserts.true(env, at >= 0 and argv[at + 1].endswith(pkg + "/parent_lib.koutline"), "the dependency's digests pair with its published outline")
    kmods = [argv[i + 1] for i in range(len(argv) - 1) if argv[i] == "--input-kmod"]
    asserts.true(env, len(kmods) > 0, "the module compiles against its dependencies' outlines")
    for k in kmods:
        asserts.true(env, k.endswith(".koutline"), "--input-kmod names a published outline: " + k)
    declared = [f.short_path for f in kernel_actions[0].inputs.to_list()]
    asserts.true(env, pkg + "/parent_lib.koutline" in declared or any([p.startswith(pkg + "/parent_lib.koutline/") for p in declared]), "the dependency's published outline is declared")
    asserts.false(env, any([".koutline.raw" in p for p in declared]), "no raw outline is a declared input of a dependent")
    return analysistest.end(env)

_outline_publish_test = analysistest.make(_outline_publish_test_impl)

def _external_outline_direct_test_impl(ctx):
    """An external-repository library writes its published outline directly without `publish_outline`."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    kernel_actions = [a for a in actions if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(kernel_actions), "external dart_library registers one DartKernel module action")
    if kernel_actions:
        argv = kernel_actions[0].argv
        at = argv.index("--output-outline") if "--output-outline" in argv else -1
        asserts.true(env, at >= 0 and argv[at + 1].endswith("/args.koutline"), "external compile writes outline directly to <name>.koutline: %s" % argv)
        asserts.false(env, any([f.basename.endswith(".koutline.raw") for f in kernel_actions[0].outputs.to_list()]), "external compile declares no .koutline.raw")
        asserts.false(env, any([".klib/" in f.short_path for f in kernel_actions[0].outputs.to_list()]), "locked pub package declares no .klib outputs")
    symlinks = [a for a in actions if a.mnemonic == "Symlink"]
    asserts.equals(env, [], symlinks, "external dart_library registers no Symlink outline action")
    copies = [a for a in actions if a.mnemonic == "DartOutlineStable"]
    asserts.equals(env, [], copies, "external dart_library registers no DartOutlineStable copy action")
    info = analysistest.target_under_test(env)[DartKernelInfo]
    asserts.true(env, info.koutline != None and info.koutline.basename == "args.koutline", "DartKernelInfo.koutline names the published outline")
    asserts.equals(env, None, info.library_digests, "locked pub package passes library_digests = None")
    return analysistest.end(env)

_external_outline_direct_test = analysistest.make(_external_outline_direct_test_impl)

def _closed_outline_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    kernel_actions = [a for a in actions if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(kernel_actions), "dart_library registers one DartKernel module action")
    argv = _request_argv(actions, kernel_actions[0])
    pkg = "dart/tests/closed_outline_fixture"
    kmods = [argv[i + 1] for i in range(len(argv) - 1) if argv[i] == "--input-kmod"]
    declared = [f.short_path for f in kernel_actions[0].inputs.to_list()]
    closed = ctx.attr.closed
    asserts.equals(env, closed, "--write-closure" in argv, "the compile writes a closed outline exactly when the flag is on")
    asserts.true(env, [k for k in kmods if k.endswith(pkg + "/mid.koutline")], "the module compiles against its direct dependency's outline")
    asserts.equals(env, not closed, bool([k for k in kmods if k.endswith(pkg + "/base.koutline")]), "the transitive outline is an argument only without closed outlines")
    asserts.equals(env, not closed, pkg + "/base.koutline" in declared, "the transitive outline is declared only without closed outlines")
    asserts.true(env, pkg + "/mid.koutline" in declared, "the direct dependency's outline is declared")
    return analysistest.end(env)

_closed_outline_test = analysistest.make(
    _closed_outline_test_impl,
    attrs = {"closed": attr.bool()},
    config_settings = pruned_inputs_settings({str(Label("//dart:closed_outlines")): True}),
)

_open_outline_test = analysistest.make(
    _closed_outline_test_impl,
    attrs = {"closed": attr.bool()},
    config_settings = pruned_inputs_settings(),
)

def _assert_vm_product(env, action, expected, what):
    """Asserts `action` passes `-Ddart.vm.product=<expected>` and not its opposite."""
    want = "-Ddart.vm.product=" + ("true" if expected else "false")
    other = "-Ddart.vm.product=" + ("false" if expected else "true")
    asserts.true(env, want in action.argv, what + " passes " + want)
    asserts.false(env, other in action.argv, what + " does not pass " + other)

def _platform_arg(action):
    """Returns the `--platform` values of a whole-program `DartKernel` action."""
    argv = action.argv
    return [argv[i + 1] for i in range(len(argv) - 1) if argv[i] == "--platform"]

def _test_modular_product_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    kernel_actions = [a for a in actions if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(kernel_actions), "modular dart_test registers one DartKernel entry action")
    _assert_vm_product(env, kernel_actions[0], False, "dart_test modular entry action")
    asserts.false(env, "--embed-sources" in kernel_actions[0].argv, "dart_test entry omits --embed-sources")
    return analysistest.end(env)

_test_modular_product_test = analysistest.make(
    _test_modular_product_test_impl,
    config_settings = pruned_inputs_settings(),
)

# `//dart:test_module_aspect` on: the test's closure stays in the binaries' configuration.
_TEST_MODULE_ASPECT_ON = {str(Label("//dart:test_module_aspect")): True}

def _dep_module_paths(actions):
    """The dependency `.koutline` inputs of the entry module and the `.kmod` inputs of the link."""
    kernel_actions = [a for a in actions if a.mnemonic == "DartKernel"]
    link_actions = [a for a in actions if a.mnemonic == "DartKernelLink"]
    outlines = [f.path for a in kernel_actions for f in a.inputs.to_list() if f.path.endswith(".koutline")]
    kmods = [f.path for a in link_actions for f in a.inputs.to_list() if f.path.endswith(".kmod") and not f.path.endswith(".entry.kmod")]
    return struct(kernels = kernel_actions, links = link_actions, outlines = outlines, kmods = kmods)

def _links_test_modules_impl(ctx):
    env = analysistest.begin(ctx)
    found = _dep_module_paths(analysistest.target_actions(env))
    asserts.equals(env, 1, len(found.kernels), "registers one DartKernel entry action")
    asserts.equals(env, 1, len(found.links), "registers one DartKernelLink action")
    asserts.true(env, found.outlines != [] and found.kmods != [], "entry reads outlines and link reads kmods: %s %s" % (found.outlines, found.kmods))
    for path in found.outlines + found.kmods:
        asserts.equals(env, ctx.attr.expect_test_vm, "/_test_vm/" in path, "test modules (_test_vm/) expected %s: %s" % (ctx.attr.expect_test_vm, path))
    if ctx.attr.expect_product_false and found.kernels:
        _assert_vm_product(env, found.kernels[0], False, "entry action")
    return analysistest.end(env)

_LINKS_TEST_MODULES_ATTRS = {"expect_test_vm": attr.bool(mandatory = True), "expect_product_false": attr.bool()}

_links_test_modules_test = analysistest.make(
    _links_test_modules_impl,
    attrs = _LINKS_TEST_MODULES_ATTRS,
    config_settings = pruned_inputs_settings(_TEST_MODULE_ASPECT_ON),
)

_links_test_modules_off_test = analysistest.make(
    _links_test_modules_impl,
    attrs = _LINKS_TEST_MODULES_ATTRS,
    config_settings = pruned_inputs_settings(),
)

_ClosureActionsInfo = provider(
    doc = "Kernel and import-check actions collected across a target's dependency closure.",
    fields = {
        "import_checks": "depset of DartImportCheck stamp paths.",
        "kernels": "depset of structs describing library DartKernel actions.",
    },
)

def _collect_closure_actions(target, ctx):
    deps = list(getattr(ctx.rule.attr, "deps", []))
    lib = getattr(ctx.rule.attr, "library", None)
    if lib != None:
        deps.append(lib)
    import_checks = []
    kernels = []
    if DartKernelInfo in target and target[DartKernelInfo].kmod != None:
        for a in target.actions:
            if a.mnemonic == "DartImportCheck":
                import_checks.extend([f.path for f in a.outputs.to_list()])
            elif a.mnemonic == "DartKernel":
                kmods = [f.path for f in a.outputs.to_list() if f.path.endswith(".kmod")]
                kernels.append(struct(
                    label = str(target.label),
                    is_test_vm = any(["/_test_vm/" in p for p in kmods]),
                    has_test_module_info = DartTestModuleInfo in target,
                    product_true = "-Ddart.vm.product=true" in a.argv,
                    product_false = "-Ddart.vm.product=false" in a.argv,
                ))
    return [_ClosureActionsInfo(
        import_checks = depset(import_checks, transitive = [d[_ClosureActionsInfo].import_checks for d in deps if _ClosureActionsInfo in d]),
        kernels = depset(kernels, transitive = [d[_ClosureActionsInfo].kernels for d in deps if _ClosureActionsInfo in d]),
    )]

_binary_closure_aspect = aspect(
    implementation = _collect_closure_actions,
    attr_aspects = ["deps", "library"],
    requires = [dart_import_check_aspect],
)

_test_closure_aspect = aspect(
    implementation = _collect_closure_actions,
    attr_aspects = ["deps", "library"],
    requires = [dart_test_module_aspect, dart_import_check_aspect],
)

_PairActionsInfo = provider(
    doc = "Collected closure actions for a test and a binary sharing a library.",
    fields = {"test": "struct", "binary": "struct"},
)

def _pair_actions_impl(ctx):
    return [_PairActionsInfo(
        test = struct(
            import_checks = sorted(ctx.attr.test[_ClosureActionsInfo].import_checks.to_list()),
            kernels = ctx.attr.test[_ClosureActionsInfo].kernels.to_list(),
        ),
        binary = struct(
            import_checks = sorted(ctx.attr.binary[_ClosureActionsInfo].import_checks.to_list()),
            kernels = ctx.attr.binary[_ClosureActionsInfo].kernels.to_list(),
        ),
    )]

_pair_actions = rule(
    implementation = _pair_actions_impl,
    attrs = {
        "test": attr.label(aspects = [_test_closure_aspect], mandatory = True),
        "binary": attr.label(aspects = [_binary_closure_aspect], mandatory = True),
    },
)

def _shared_config_test_impl(ctx):
    env = analysistest.begin(ctx)
    pair = analysistest.target_under_test(env)[_PairActionsInfo]
    asserts.true(env, pair.test.import_checks != [], "closure has DartImportCheck outputs")
    if not ctx.attr.shared:
        asserts.false(env, pair.binary.import_checks == pair.test.import_checks, "off: the test checks its closure in a configuration of its own")
        asserts.false(env, any([k.is_test_vm or k.has_test_module_info for k in pair.test.kernels]), "off: no _test_vm/ module, no DartTestModuleInfo")
        return analysistest.end(env)
    asserts.equals(env, pair.binary.import_checks, pair.test.import_checks, "dart_test and dart_binary check the same library configuration")
    asserts.false(env, any([k.is_test_vm or k.has_test_module_info for k in pair.binary.kernels]), "the binary's closure registers no test module")
    own = [k for k in pair.binary.kernels if not k.is_test_vm]
    asserts.true(env, len(own) == 3 and all([k.product_true for k in own]), "the binary's libraries compile with dart.vm.product=true: %s" % own)
    test_vm = [k for k in pair.test.kernels if k.is_test_vm]
    asserts.equals(env, 3, len(test_vm), "one _test_vm/ module per library of the test: %s" % test_vm)
    for k in test_vm:
        asserts.true(env, k.has_test_module_info, "%s provides DartTestModuleInfo" % k.label)
        asserts.true(env, k.product_false and not k.product_true, "%s test module compiles with dart.vm.product=false" % k.label)
    return analysistest.end(env)

_shared_config_test = analysistest.make(
    _shared_config_test_impl,
    attrs = {"shared": attr.bool(default = True)},
    config_settings = pruned_inputs_settings(_TEST_MODULE_ASPECT_ON),
)

_unshared_config_test = analysistest.make(
    _shared_config_test_impl,
    attrs = {"shared": attr.bool(default = False)},
    config_settings = pruned_inputs_settings(),
)

def _binary_whole_program_product_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    kernel_actions = [a for a in actions if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(kernel_actions), "whole-program kernel binary registers one DartKernel action")
    _assert_vm_product(env, kernel_actions[0], True, "kernel binary whole-program action")
    platforms = _platform_arg(kernel_actions[0])
    asserts.true(env, len(platforms) == 1 and "product" in platforms[0], "kernel binary whole-program action uses the product platform dill")
    return analysistest.end(env)

_binary_whole_program_product_test = analysistest.make(_binary_whole_program_product_test_impl)

def _library_product_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    kernel_actions = [a for a in actions if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(kernel_actions), "dart_library registers one DartKernel module action")
    _assert_vm_product(env, kernel_actions[0], ctx.attr.expect_product, "dart_library module action")
    asserts.false(env, "--embed-sources" in kernel_actions[0].argv, "dart_library module omits --embed-sources")
    return analysistest.end(env)

_library_product_attrs = {"expect_product": attr.bool()}

# The module of a library in a `dart_test` closure: `dart_test` sets the flag.
_library_in_test_product_test = analysistest.make(
    _library_product_test_impl,
    attrs = _library_product_attrs,
    config_settings = pruned_inputs_settings({str(Label("//dart/private:vm_product")): False}),
)

# The module of a library in a kernel binary closure: the flag's default.
_library_in_binary_product_test = analysistest.make(
    _library_product_test_impl,
    attrs = _library_product_attrs,
    config_settings = pruned_inputs_settings(),
)

_root_path_test = unittest.make(_root_path_test_impl)
_multi_root_uri_test = unittest.make(_multi_root_uri_test_impl)
_multi_root_uri_custom_scheme_test = unittest.make(_multi_root_uri_custom_scheme_test_impl)
_entry_source_uri_test = unittest.make(_entry_source_uri_test_impl)
_entry_source_uri_custom_scheme_test = unittest.make(_entry_source_uri_custom_scheme_test_impl)
_library_source_uri_test = unittest.make(_library_source_uri_test_impl)
_package_config_test = unittest.make(_package_config_test_impl)
_package_config_custom_scheme_test = unittest.make(_package_config_custom_scheme_test_impl)
_packages_consistent_test = unittest.make(_packages_consistent_test_impl)
_first_per_package_test = unittest.make(_first_per_package_test_impl)

def _package_prefix_index_test_impl(ctx):
    env = unittest.begin(ctx)
    package_sets = {
        "distinct packages": [_pkg("a", "pkg/a"), _pkg("b", "pkg/b"), _pkg("leaf", "pkg/leaf")],
        "the root package": [_pkg("root", ""), _pkg("a", "pkg/a")],
        "a package nested in another's lib/": [_pkg("outer", "pkg/a"), _pkg("inner", "pkg/a/lib/inner")],
        "the nested package listed first": [_pkg("inner", "pkg/a/lib/inner"), _pkg("outer", "pkg/a")],
        "two names at one root": [_pkg("first", "pkg/a"), _pkg("second", "pkg/a")],
        "no packages": [],
    }
    paths = [
        "pkg/a/lib/a.dart",
        "pkg/a/lib/src/deep/x.dart",
        "pkg/a/lib/inner/lib/i.dart",
        "pkg/a/lib/inner/x.dart",
        "pkg/a/test/a_test.dart",
        "pkg/b/lib/b.dart",
        "lib/main.dart",
        "lib/src/lib/x.dart",
        "other/lib/x.dart",
        "pkg/ab/lib/x.dart",
        "x.dart",
    ]
    for reason, pkgs in package_sets.items():
        index = package_prefix_index(pkgs)
        for path in paths:
            asserts.equals(
                env,
                package_of_source(path, pkgs),
                package_of_indexed_source(path, index),
                "%s: %s resolves as package_of_source does" % (reason, path),
            )
    return unittest.end(env)

def _duplicated_source_lazy_edges_test_impl(ctx):
    env = unittest.begin(ctx)
    calls = []

    def edges():
        calls.append(True)
        return [("//x:top", "//x:base")]

    asserts.equals(
        env,
        None,
        duplicated_source(["t.dart"], [("//x:a", "a.dart"), ("//x:b", "b.dart"), ("//x:a", "a.dart")], edges),
        "distinct sources",
    )
    asserts.equals(env, 0, len(calls), "the edges are not read when every source has one owner")
    asserts.equals(
        env,
        None,
        duplicated_source([], [("//x:base", "s.dart"), ("//x:top", "s.dart")], edges),
        "a library and a dependency that both list the source",
    )
    asserts.equals(env, 1, len(calls), "the edges are read when a source has two owners")
    asserts.equals(
        env,
        "s.dart",
        duplicated_source([], [("//x:one", "s.dart"), ("//x:two", "s.dart")], depset([("//x:top", "//x:base")])),
        "two unrelated owners, with the edges as a depset",
    )
    return unittest.end(env)

def _split_without_direct_edge_test_impl(ctx):
    env = unittest.begin(ctx)

    # `a_base <- b <- a_top` with no edge from a_top to a_base. Every library
    # here reports `DartKernelCycleInfo.has_cross = False` (no package repeats
    # across any direct edge), yet the executable's scan sees package a split.
    asserts.true(
        env,
        has_cross_pkg_cycle(
            "",
            [_pkg("a", "pkg/a"), _pkg("b", "pkg/b")],
            owned = [
                ("//pkg/a:a_base", "pkg/a/lib/a_base.dart"),
                ("//pkg/b:b", "pkg/b/lib/b.dart"),
                ("//pkg/a:a_top", "pkg/a/lib/a_top.dart"),
            ],
            edges = [
                ("//pkg/b:b", "//pkg/a:a_base"),
                ("//pkg/a:a_top", "//pkg/b:b"),
            ],
            packages = [_pkg("a", "pkg/a"), _pkg("b", "pkg/b")],
            is_executable = True,
        ),
        "a package split with no direct edge between its parts is found by the scan",
    )
    own_a = dict(
        owned = [
            ("//pkg/a:a", "pkg/a/lib/a.dart"),
            ("//pkg/b:b", "pkg/b/lib/b.dart"),
            ("//pkg/c:c", "pkg/c/lib/c.dart"),
        ],
        packages = [_pkg("a", "pkg/a"), _pkg("b", "pkg/b"), _pkg("c", "pkg/c")],
        is_executable = True,
    )
    asserts.true(
        env,
        has_cross_pkg_cycle(
            "a",
            [_pkg("a", "pkg/a"), _pkg("b", "pkg/b"), _pkg("c", "pkg/c")],
            edges = [("//pkg/c:c", "//pkg/b:b"), ("//pkg/b:b", "//pkg/a:a")],
            **own_a
        ),
        "an executable of package a whose closure reaches a's library through another package",
    )
    asserts.false(
        env,
        has_cross_pkg_cycle(
            "a",
            [_pkg("a", "pkg/a"), _pkg("b", "pkg/b"), _pkg("c", "pkg/c")],
            edges = [("//pkg/c:c", "//pkg/b:b"), ("//pkg/a:a", "//pkg/b:b")],
            **own_a
        ),
        "an executable of package a whose library only depends on the others",
    )
    return unittest.end(env)

def _toolchain_kernel_files_fixture_impl(ctx):
    info = ctx.toolchains[EXEC_TOOLS_TOOLCHAIN].dart_sdk_info
    named = find_kernel_module_tools(info)

    # The same `DartSdkInfo` without the named fields: the search fallback.
    searched = find_kernel_module_tools(struct(
        dart = info.dart,
        compile_files = info.compile_files,
        runtime_files = info.runtime_files,
        version = info.version,
        module_compiler = info.module_compiler,
    ))
    if getattr(info, "kernel_module_files", None) == None:
        fail("the toolchain carries no kernel_module_files")
    if named == None or named != searched:
        fail("kernel_module_files disagree with the search: %s vs %s" % (named, searched))
    return [DefaultInfo()]

_toolchain_kernel_files_fixture = rule(
    implementation = _toolchain_kernel_files_fixture_impl,
    toolchains = [EXEC_TOOLS_TOOLCHAIN],
)

def _toolchain_kernel_files_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.true(env, analysistest.target_under_test(env) != None, "the toolchain's named files match the search")
    return analysistest.end(env)

def _clean_entry_skips_scan_test_impl(ctx):
    env = analysistest.begin(ctx)
    kernel_actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(kernel_actions), "registers one DartKernel entry action")
    input_short_paths = [f.short_path for f in kernel_actions[0].inputs.to_list()]
    for path in ctx.attr.forbidden_inputs:
        asserts.false(
            env,
            path in input_short_paths,
            "clean entry with own files outside lib/ must not pull %s into entry inputs" % path,
        )
    for path in ctx.attr.expected_inputs:
        asserts.true(
            env,
            path in input_short_paths,
            "entry with own file inside a closure package's lib/ must include %s in entry inputs" % path,
        )
    return analysistest.end(env)

_clean_entry_skips_scan_test = analysistest.make(
    _clean_entry_skips_scan_test_impl,
    attrs = {
        "expected_inputs": attr.string_list(),
        "forbidden_inputs": attr.string_list(),
    },
    config_settings = pruned_inputs_settings(),
)

def _clean_entry_needs_scan_unit_test_impl(ctx):
    env = unittest.begin(ctx)
    keys = [
        name_key("base"),
        root_key("pkg/base"),
        name_key("top"),
        root_key("pkg/top"),
    ]
    entry = lambda p: struct(uri = "org-dartlang-root:///" + p, file = struct(short_path = p))
    asserts.false(env, clean_entry_needs_scan([], keys), "empty entry needs no scan")
    asserts.false(env, clean_entry_needs_scan([entry("pkg/top/test/a_test.dart")], keys), "one file outside lib/")
    asserts.false(
        env,
        clean_entry_needs_scan([
            entry("pkg/top/a.vm_test.dart"),
            entry("pkg/top/test/a_test.dart"),
            entry("pkg/top/test/helper.dart"),
        ], keys),
        "bootstrap, main, and test helpers outside lib/ need no scan",
    )
    asserts.false(
        env,
        clean_entry_needs_scan([
            entry("pkg/other/lib/x.dart"),
            entry("pkg/top/libx/y.dart"),
            entry("pkg/toplib/z.dart"),
        ], keys),
        "files in an unindexed package's lib/ or lookalike directory need no scan",
    )
    asserts.true(
        env,
        clean_entry_needs_scan([
            entry("pkg/top/a.vm_test.dart"),
            entry("pkg/base/lib/extra.dart"),
        ], keys),
        "an own file inside a dependency package's lib/ triggers the scan",
    )
    asserts.true(
        env,
        clean_entry_needs_scan([
            entry("pkg/top/lib/helper.dart"),
            entry("pkg/top/test/a_test.dart"),
        ], keys),
        "an own file inside the direct package's lib/ triggers the scan",
    )
    return unittest.end(env)

_clean_entry_needs_scan_unit_test = unittest.make(_clean_entry_needs_scan_unit_test_impl)
_toolchain_kernel_files_test = analysistest.make(_toolchain_kernel_files_test_impl)

_package_prefix_index_test = unittest.make(_package_prefix_index_test_impl)
_duplicated_source_lazy_edges_test = unittest.make(_duplicated_source_lazy_edges_test_impl)
_split_without_direct_edge_test = unittest.make(_split_without_direct_edge_test_impl)
_duplicated_source_test = unittest.make(_duplicated_source_test_impl)
_duplicated_source_message_test = unittest.make(_duplicated_source_message_test_impl)
_modular_tools_off_test = unittest.make(_modular_tools_off_test_impl)
_has_cross_pkg_cycle_test = unittest.make(_has_cross_pkg_cycle_test_impl)

def _name_shards_test_impl(ctx):
    env = unittest.begin(ctx)

    def _declare_file(name, sibling = None):  # buildifier: disable=unused-variable
        return struct(basename = name.split("/")[-1], path = "out/" + name, short_path = name, dirname = "out/" + name.rsplit("/", 1)[0])

    fake_ctx = struct(actions = struct(declare_file = _declare_file))
    koutline = _declare_file("mod.koutline")

    def _srcs(n):
        return [
            struct(is_directory = False, path = "pkg/lib/f%d.dart" % i, root = struct(path = ""))
            for i in range(n)
        ]

    asserts.equals(env, None, declare_library_digests(fake_ctx, "mod", koutline, []), "0 sources declare no digests")

    for n, expected in [
        (1, 1),
        (15, 1),
        (16, 16),
        (17, 32),
        (4096, 4096),
        (5000, 4096),
    ]:
        digests = declare_library_digests(fake_ctx, "mod", koutline, _srcs(n))
        asserts.true(env, digests != None, "%d sources declare digests" % n)
        asserts.equals(env, expected, digests.shards, "%d sources -> %d name shards" % (n, expected))

        # .libraries + .extensions + expected shards + n source digests
        asserts.equals(env, 2 + expected + n, len(digests.files), "%d sources -> expected file count" % n)
        short_paths = [f.short_path for f in digests.files]
        asserts.true(env, "mod.klib/.names/0" in short_paths, "shard 0 declared for %d sources" % n)
        asserts.true(env, ("mod.klib/.names/%d" % (expected - 1)) in short_paths, "last shard declared for %d sources" % n)
        asserts.false(env, ("mod.klib/.names/%d" % expected) in short_paths, "no extra shard declared for %d sources" % n)

    return unittest.end(env)

_name_shards_test = unittest.make(_name_shards_test_impl)

def _add_library_digest_args_dir_test_impl(ctx):
    env = unittest.begin(ctx)
    recorded = []

    def _add(*values):
        for v in values:
            recorded.append(str(v))

    def _add_all(items, before_each = None, map_each = None, expand_directories = True):
        _ = expand_directories
        for item in items:
            if before_each != None:
                recorded.append(before_each)
            recorded.append(map_each(item) if map_each != None else (item if type(item) == "string" else item.path))

    fake_args = struct(add = _add, add_all = _add_all)
    klib_dir = struct(path = "out/mod.klib", is_directory = True)
    dep_outline = struct(path = "out/dep.koutline")
    dep_klib = struct(path = "out/dep.klib", is_directory = True)
    add_library_digest_args(
        fake_args,
        [struct(koutline = dep_outline, dir = dep_klib, files = [dep_klib])],
        struct(dir = klib_dir, files = [klib_dir], shards = 1, keys = ["pkg/lib/a.dart"]),
    )
    asserts.equals(
        env,
        [
            "--input-library-digests",
            "out/dep.koutline",
            "out/dep.klib",
            "--output-library-digests",
            "out/mod.klib",
            "--name-shards",
            "1",
            "--library-digest",
            "pkg/lib/a.dart",
        ],
        recorded,
    )
    return unittest.end(env)

_add_library_digest_args_dir_test = unittest.make(_add_library_digest_args_dir_test_impl)
_unused_inputs_wiring_test = unittest.make(_unused_inputs_wiring_test_impl)
_embed_sources_wiring_test = unittest.make(_embed_sources_wiring_test_impl)
_worker_execution_requirements_test = unittest.make(_worker_execution_requirements_test_impl)
_outline_publish_execution_requirements_test = unittest.make(_outline_publish_execution_requirements_test_impl)
_module_execution_requirements_test = unittest.make(_module_execution_requirements_test_impl)

def _library_module_inputs_test_impl(ctx):
    env = unittest.begin(ctx)

    # Empty prefix tuple in Bazel Starlark: startswith(()) is always False.
    asserts.false(env, "".startswith(()), "empty string startswith(()) is False")
    asserts.false(env, "lib/a.dart".startswith(()), "non-empty string startswith(()) is False")

    file_struct = lambda short_path, is_directory = False: struct(
        short_path = short_path,
        path = short_path,
        is_directory = is_directory,
        extension = "dart" if short_path.endswith(".dart") else "",
    )

    # 0 own_records: empty srcs is modular, non-empty srcs is opaque.
    no_pkg = struct(package_name = "", lib_root = "", owned_packages = [])
    res_empty = library_module_inputs(struct(srcs = []), struct(srcs = []), no_pkg)
    asserts.false(env, res_empty.opaque, "0 own_records with empty srcs is not opaque")
    asserts.equals(env, None, res_empty.own_record)
    res_unowned = library_module_inputs(
        struct(srcs = [True]),
        struct(srcs = [file_struct("lib/a.dart")]),
        no_pkg,
    )
    asserts.true(env, res_unowned.opaque, "0 own_records with srcs is opaque")
    asserts.true(env, "no Dart package" in res_unowned.opaque_reason, "reports missing package")

    # 1 own_record: inside lib/ vs outside lib/.
    one_rec = _pkg("a", "pkg/a")
    one_pkg = struct(package_name = "a", lib_root = "pkg/a", owned_packages = [one_rec])
    res_one_ok = library_module_inputs(
        struct(srcs = [True]),
        struct(srcs = [file_struct("pkg/a/lib/a.dart"), file_struct("pkg/a/lib/src/b.dart")]),
        one_pkg,
    )
    asserts.false(env, res_one_ok.opaque, "1 own_record with srcs under lib/ is not opaque")
    asserts.equals(env, one_rec, res_one_ok.own_record)

    for bad_path in ["pkg/a/test/a_test.dart", "pkg/a/lib_extra/a.dart", "pkg/a", "other/lib/a.dart"]:
        res_one_bad = library_module_inputs(
            struct(srcs = [True]),
            struct(srcs = [file_struct("pkg/a/lib/a.dart"), file_struct(bad_path)]),
            one_pkg,
        )
        asserts.true(env, res_one_bad.opaque, "1 own_record rejects %s outside lib/" % bad_path)
        asserts.true(env, bad_path in res_one_bad.opaque_reason, "names offending path %s" % bad_path)

    # Root package (empty lib_root).
    root_rec = _pkg("root", "")
    root_pkg = struct(package_name = "root", lib_root = "", owned_packages = [root_rec])
    asserts.false(
        env,
        library_module_inputs(struct(srcs = [True]), struct(srcs = [file_struct("lib/main.dart")]), root_pkg).opaque,
        "root package accepts lib/main.dart",
    )
    asserts.true(
        env,
        library_module_inputs(struct(srcs = [True]), struct(srcs = [file_struct("bin/main.dart")]), root_pkg).opaque,
        "root package rejects bin/main.dart",
    )

    # Multiple own_records (merged library).
    multi_recs = [_pkg("a", "pkg/a"), _pkg("b", "pkg/b")]
    multi_pkg = struct(package_name = "", lib_root = "", owned_packages = multi_recs)
    res_multi_ok = library_module_inputs(
        struct(srcs = [True]),
        struct(srcs = [file_struct("pkg/a/lib/a.dart"), file_struct("pkg/b/lib/b.dart")]),
        multi_pkg,
    )
    asserts.false(env, res_multi_ok.opaque, "multi own_records accepts files under any member's lib/")
    asserts.equals(env, None, res_multi_ok.own_record)

    res_multi_bad = library_module_inputs(
        struct(srcs = [True]),
        struct(srcs = [file_struct("pkg/a/lib/a.dart"), file_struct("pkg/c/lib/c.dart")]),
        multi_pkg,
    )
    asserts.true(env, res_multi_bad.opaque, "multi own_records rejects file outside all members' lib/")
    asserts.true(env, "pkg/c/lib/c.dart" in res_multi_bad.opaque_reason)

    # srcs_dir with one directory File.
    res_dir = library_module_inputs(
        struct(srcs_dir = True),
        struct(srcs_dir = [file_struct("pkg/a", is_directory = True)]),
        one_pkg,
    )
    asserts.false(env, res_dir.opaque, "srcs_dir with one directory is not opaque")
    return unittest.end(env)

def _lib_kernel_sources_parity_test_impl(ctx):
    env = unittest.begin(ctx)
    file_struct = lambda short_path, is_directory = False: struct(
        short_path = short_path,
        path = "bazel-out/bin/" + short_path if is_directory else short_path,
        is_directory = is_directory,
    )
    cases = [
        ("a", "pkg/a", [
            file_struct("pkg/a/lib/a.dart"),
            file_struct("pkg/a/lib/src/deep.dart"),
            file_struct("pkg/a/test/a_test.dart"),
            file_struct("other/lib/x.dart"),
            file_struct("x.dart"),
            file_struct("pkg/a", is_directory = True),
        ]),
        ("root", "", [
            file_struct("lib/root.dart"),
            file_struct("bin/tool.dart"),
            file_struct("a"),
            file_struct("root", is_directory = True),
        ]),
        ("ext", "../repo", [
            file_struct("../repo/lib/ext.dart"),
            file_struct("../repo/test/t.dart"),
            file_struct("../repo", is_directory = True),
        ]),
    ]
    for package_name, lib_root, files in cases:
        rec = _pkg(package_name, lib_root)
        got = lib_kernel_sources(package_name, lib_root, files, [rec], [rec])
        expected = [library_module_source(package_name, lib_root, f) for f in files]
        asserts.equals(env, expected, got, "parity with library_module_source for %s (%s)" % (package_name, lib_root))

    # Multi-package fallback keeps _owned_source_uri.
    recs = [_pkg("a", "pkg/a"), _pkg("b", "pkg/b")]
    fa = file_struct("pkg/a/lib/a.dart")
    fb = file_struct("pkg/b/lib/b.dart")
    asserts.equals(
        env,
        [struct(uri = "package:a/a.dart", file = fa), struct(uri = "package:b/b.dart", file = fb)],
        lib_kernel_sources("", "", [fa, fb], recs, recs),
        "multi-package library resolves each file by owning member",
    )
    return unittest.end(env)

def _add_module_source_args_test_impl(ctx):
    env = unittest.begin(ctx)

    def _run(sources, own_files):
        argv = []

        def _add(*a, **_kw):
            argv.extend(a)

        def _add_all(items, **kw):
            seq = items.to_list() if type(items) == "depset" else list(items)
            before = kw.get("before_each")
            map_each = kw.get("map_each")
            for item in seq:
                val = map_each(item) if map_each != None else item
                if before != None:
                    argv.append(before)
                argv.append(val)

        args = struct(add = _add, add_all = _add_all)
        add_module_source_args(args, sources, own_files)
        return argv

    fa = struct(path = "pkg/a/lib/a.dart")
    fb = struct(path = "pkg/a/lib/b.dart")
    plain_with_none = [
        struct(uri = "package:a/a.dart", file = fa),
        struct(uri = "package:a/main.dart", file = None),
        struct(uri = "package:a/b.dart", file = fb),
    ]
    asserts.equals(
        env,
        [
            "--source",
            "package:a/a.dart",
            "--source",
            "package:a/main.dart",
            "--source",
            "package:a/b.dart",
            "--input-source",
            fa,
            "--input-source",
            fb,
            "--own-source-file",
            fa,
            "--own-source-file",
            fb,
        ],
        _run(plain_with_none, own_files = True),
        "own_files = True batches --source, --input-source, --own-source-file and skips file = None",
    )
    asserts.equals(
        env,
        [
            "--source",
            "package:a/a.dart",
            "--source",
            "package:a/main.dart",
            "--source",
            "package:a/b.dart",
            "--input-source",
            fa,
            "--input-source",
            fb,
        ],
        _run(plain_with_none, own_files = False),
        "own_files = False omits --own-source-file",
    )
    asserts.equals(
        env,
        ["--source", "package:a/main.dart"],
        _run([struct(uri = "package:a/main.dart", file = None)], own_files = True),
        "only file = None emits --source alone",
    )
    asserts.equals(
        env,
        [
            "--source-dir",
            "package:ext/",
            "external/ext/lib",
            "--source-dir",
            "package:gen/",
            "bazel-out/k8-fastbuild/bin/gen/lib",
            "--source",
            "package:a/a.dart",
            "--input-source",
            fa,
            "--own-source-file",
            fa,
        ],
        _run(
            [
                struct(uri = "package:a/a.dart", file = fa),
                struct(uri = "package:ext/", file = None, dir = "external/ext/lib"),
                struct(uri = "package:gen/", file = struct(path = "bazel-out/k8-fastbuild/bin/gen"), dir = "bazel-out/k8-fastbuild/bin/gen/lib"),
            ],
            own_files = True,
        ),
        "source directories emit --source-dir pairs alongside batched plain sources",
    )
    return unittest.end(env)

def _lib_kernel_closures_test_impl(ctx):
    env = unittest.begin(ctx)
    label_a = Label("//pkg/a:a")
    label_b = Label("//pkg/b:b")
    fake_ctx = struct(label = label_a)
    dep = struct(label = label_b)
    dep_kernel = struct(
        transitive_kmods = depset(["b.kmod"]),
        transitive_koutlines = depset(["b.koutline"]),
        outline_inputs = depset(["b.koutline"]),
        static_outlines = depset(["ext.koutline"]),
        closure_excluded = depset(["b.excluded"]),
        owned = depset([(str(label_b), "pkg/b/lib/b.dart")]),
        edges = depset([(str(label_b), "//pkg/c:c")]),
    )
    own_srcs = [struct(short_path = "pkg/a/lib/a.dart"), struct(short_path = "pkg/a/lib/a2.dart")]
    closures = lib_kernel_closures(fake_ctx, [dep], [dep_kernel], own_srcs)
    asserts.equals(
        env,
        sorted([
            (str(label_a), "pkg/a/lib/a.dart"),
            (str(label_a), "pkg/a/lib/a2.dart"),
            (str(label_b), "pkg/b/lib/b.dart"),
        ]),
        sorted(closures.owned.to_list()),
        "owned records ctx.label per source plus transitive",
    )
    asserts.equals(
        env,
        sorted([
            (str(label_a), str(label_b)),
            (str(label_b), "//pkg/c:c"),
        ]),
        sorted(closures.edges.to_list()),
        "edges records (ctx.label, dep.label) plus transitive",
    )
    return unittest.end(env)

_library_module_inputs_test = unittest.make(_library_module_inputs_test_impl)
_lib_kernel_sources_parity_test = unittest.make(_lib_kernel_sources_parity_test_impl)
_add_module_source_args_test = unittest.make(_add_module_source_args_test_impl)
_lib_kernel_closures_test = unittest.make(_lib_kernel_closures_test_impl)

def kernel_test_suite(name):
    """Declares the modular kernel unit tests as one suite.

    Args:
      name: Name of the generated `test_suite`.
    """
    _dummy_dart_source(
        name = name + "_binary_main",
        tags = ["manual"],
    )
    _dummy_dart_source(
        name = name + "_binary_helper",
        tags = ["manual"],
    )
    dart_binary(
        name = name + "_two_src_clean_binary",
        compile_mode = "kernel",
        main = ":" + name + "_binary_main",
        srcs = [":" + name + "_binary_helper"],
        deps = ["//dart/tests/modular_chain_fixture/chain_top:chain_top"],
        tags = ["manual"],
    )
    _clean_entry_skips_scan_test(
        name = name + "_two_src_clean_binary_skips_scan_test",
        target_under_test = ":" + name + "_two_src_clean_binary",
        forbidden_inputs = [
            "dart/tests/modular_chain_fixture/chain_leaf/lib/leaf.dart",
            "dart/tests/modular_chain_fixture/chain_mid/lib/mid.dart",
            "dart/tests/modular_chain_fixture/chain_top/lib/top.dart",
        ],
        size = "small",
    )
    dart_test(
        name = name + "_runner_clean_test_fixture",
        main = ":" + name + "_binary_main",
        deps = [
            "//dart/tests/modular_chain_fixture/chain_top:chain_top",
            "@ext_pub_deps//:test",
        ],
        tags = ["manual"],
    )
    _clean_entry_skips_scan_test(
        name = name + "_runner_clean_test_skips_scan_test",
        target_under_test = ":" + name + "_runner_clean_test_fixture",
        forbidden_inputs = [
            "dart/tests/modular_chain_fixture/chain_leaf/lib/leaf.dart",
            "dart/tests/modular_chain_fixture/chain_mid/lib/mid.dart",
            "dart/tests/modular_chain_fixture/chain_top/lib/top.dart",
        ],
        size = "small",
    )
    _clean_entry_skips_scan_test(
        name = name + "_stated_own_in_lib_runs_scan_test",
        target_under_test = "//dart/tests/exec_package_fixture:member_with_lib_src_test",
        expected_inputs = [
            "dart/tests/exec_package_fixture/lib/exec_pkg.dart",
            "dart/tests/exec_package_fixture/mid/lib/mid.dart",
        ],
        size = "small",
    )
    _clean_entry_skips_scan_test(
        name = name + "_stated_runner_clean_skips_scan_test",
        target_under_test = "//dart/tests/exec_package_fixture:member_runner_mid_test",
        forbidden_inputs = [
            "dart/tests/exec_package_fixture/lib/exec_pkg.dart",
            "dart/tests/exec_package_fixture/mid/lib/mid.dart",
        ],
        size = "small",
    )
    dart_binary(
        name = name + "_modular_binary_fixture",
        compile_mode = "kernel",
        main = ":" + name + "_binary_main",
        deps = ["//dart/tests/shape_fixture:shape_fixture_lib"],
        tags = ["manual"],
    )
    _modular_kernel_binary_test(
        name = name + "_modular_binary_test",
        target_under_test = ":" + name + "_modular_binary_fixture",
        size = "small",
    )
    dart_binary(
        name = name + "_non_modular_binary_fixture",
        compile_mode = "kernel",
        modular_kernel = False,
        main = ":" + name + "_binary_main",
        deps = ["//dart/tests/shape_fixture:shape_fixture_lib"],
        tags = ["manual"],
    )
    _non_modular_kernel_binary_test(
        name = name + "_non_modular_binary_test",
        target_under_test = ":" + name + "_non_modular_binary_fixture",
        size = "small",
    )
    dart_binary(
        name = "test_runner",
        compile_mode = "kernel",
        modular_kernel = False,
        main = ":" + name + "_binary_main",
        deps = ["//dart/tests/shape_fixture:shape_fixture_lib"],
        tags = ["manual"],
    )
    _user_test_runner_embeds_sources_test(
        name = name + "_user_test_runner_embeds_sources_test",
        target_under_test = ":test_runner",
        size = "small",
    )
    dart_test_runner_main(
        name = name + "_generated_runner_main",
        tags = ["manual"],
    )
    dart_binary(
        name = name + "_generated_runner_binary",
        compile_mode = "kernel",
        modular_kernel = False,
        main = ":" + name + "_generated_runner_main",
        deps = ["//dart/tests/shape_fixture:shape_fixture_lib"],
        tags = ["manual"],
    )
    _generated_test_runner_omits_sources_test(
        name = name + "_generated_test_runner_omits_sources_test",
        target_under_test = ":" + name + "_generated_runner_binary",
        size = "small",
    )
    dart_test(
        name = name + "_dart_test_fixture",
        main = ":" + name + "_binary_main",
        deps = ["//dart/tests/shape_fixture:shape_fixture_lib"],
        tags = ["manual"],
    )
    _test_modular_product_test(
        name = name + "_test_modular_product_test",
        target_under_test = ":" + name + "_dart_test_fixture",
        size = "small",
    )
    _binary_whole_program_product_test(
        name = name + "_binary_whole_program_product_test",
        target_under_test = ":" + name + "_non_modular_binary_fixture",
        size = "small",
    )
    _library_in_test_product_test(
        name = name + "_library_in_test_product_test",
        target_under_test = "//dart/tests/shape_fixture:shape_fixture_lib",
        expect_product = False,
        size = "small",
    )
    _library_in_binary_product_test(
        name = name + "_library_in_binary_product_test",
        target_under_test = "//dart/tests/shape_fixture:shape_fixture_lib",
        expect_product = True,
        size = "small",
    )
    _links_test_modules_test(
        name = name + "_test_links_test_modules_test",
        target_under_test = ":" + name + "_dart_test_fixture",
        expect_test_vm = True,
        expect_product_false = True,
        size = "small",
    )
    _links_test_modules_off_test(
        name = name + "_test_links_own_modules_test",
        target_under_test = ":" + name + "_dart_test_fixture",
        expect_test_vm = False,
        expect_product_false = True,
        size = "small",
    )
    dart_test_runner_binary(
        name = name + "_runner_binary_fixture",
        compile_mode = "kernel",
        main = ":" + name + "_binary_main",
        deps = ["//dart/tests/shape_fixture:shape_fixture_lib"],
        tags = ["manual"],
    )
    _links_test_modules_test(
        name = name + "_runner_binary_links_test_modules_test",
        target_under_test = ":" + name + "_runner_binary_fixture",
        expect_test_vm = True,
        size = "small",
    )
    _links_test_modules_off_test(
        name = name + "_runner_binary_off_links_own_modules_test",
        target_under_test = ":" + name + "_runner_binary_fixture",
        expect_test_vm = False,
        size = "small",
    )
    _links_test_modules_test(
        name = name + "_binary_links_product_modules_test",
        target_under_test = ":" + name + "_modular_binary_fixture",
        expect_test_vm = False,
        size = "small",
    )
    dart_test_kernel(
        name = name + "_test_kernel_fixture",
        main = ":" + name + "_binary_main",
        deps = ["//dart/tests/shape_fixture:shape_fixture_lib"],
        tags = ["manual"],
    )
    _links_test_modules_test(
        name = name + "_test_kernel_links_test_modules_test",
        target_under_test = ":" + name + "_test_kernel_fixture",
        expect_test_vm = True,
        expect_product_false = True,
        size = "small",
    )
    dart_test(
        name = name + "_chain_test_fixture",
        main = ":" + name + "_binary_main",
        deps = ["//dart/tests/modular_chain_fixture/chain_top:chain_top"],
        tags = ["manual"],
    )
    _pair_actions(
        name = name + "_pair_actions_fixture",
        test = ":" + name + "_chain_test_fixture",
        binary = ":" + name + "_two_src_clean_binary",
        testonly = True,
        tags = ["manual"],
    )
    _shared_config_test(
        name = name + "_shared_config_test",
        target_under_test = ":" + name + "_pair_actions_fixture",
        size = "small",
    )
    _unshared_config_test(
        name = name + "_unshared_config_test",
        target_under_test = ":" + name + "_pair_actions_fixture",
        size = "small",
    )
    dart_binary(
        name = "kernel_module",
        compile_mode = "kernel",
        main = ":" + name + "_binary_main",
        deps = ["//dart/tests/shape_fixture:shape_fixture_lib"],
        tags = ["manual"],
    )
    _modular_kernel_binary_test(
        name = name + "_user_kernel_module_modular_test",
        target_under_test = ":kernel_module",
        size = "small",
    )
    dart_binary(
        name = "kernel_link",
        compile_mode = "kernel",
        main = ":" + name + "_binary_main",
        deps = ["//dart/tests/shape_fixture:shape_fixture_lib"],
        tags = ["manual"],
    )
    _modular_kernel_binary_test(
        name = name + "_user_kernel_link_modular_test",
        target_under_test = ":kernel_link",
        size = "small",
    )
    _unseeded_base_kmods_fixture(
        name = name + "_unseeded_base_kmods_fixture",
        tags = ["manual"],
    )
    _unseeded_base_kmods_intersection_test(
        name = name + "_unseeded_base_kmods_intersection_test",
        target_under_test = ":" + name + "_unseeded_base_kmods_fixture",
        size = "small",
    )
    _toolchain_kernel_files_fixture(
        name = name + "_toolchain_kernel_files_fixture",
        tags = ["manual"],
    )
    _toolchain_kernel_files_test(
        name = name + "_toolchain_kernel_files_test",
        target_under_test = ":" + name + "_toolchain_kernel_files_fixture",
        size = "small",
    )
    _cross_pkg_cycle_inputs_test(
        name = name + "_cross_pkg_cycle_inputs_test",
        target_under_test = "//dart/tests/cross_pkg_cycle_fixture:app_modular",
        size = "small",
    )
    _entry_unused_inputs_test(
        name = name + "_entry_unused_inputs_test",
        target_under_test = ":" + name + "_modular_binary_fixture",
        size = "small",
    )
    _library_unused_inputs_test(
        name = name + "_library_unused_inputs_test",
        target_under_test = "//dart/tests/shape_fixture:shape_fixture_lib",
        size = "small",
    )
    _library_digests_test(
        name = name + "_library_digests_test",
        target_under_test = "//dart/tests/part_sources_fixture/same_pkg:part_lib",
        size = "small",
    )
    _no_library_digests_test(
        name = name + "_no_library_digests_test",
        target_under_test = "//dart/tests/part_sources_fixture/same_pkg:no_digests_parent_lib",
        size = "small",
    )
    _no_library_digests_dependant_test(
        name = name + "_no_library_digests_dependant_test",
        target_under_test = "//dart/tests/part_sources_fixture/same_pkg:no_digests_part_lib",
        size = "small",
    )
    _outline_publish_test(
        name = name + "_outline_publish_test",
        target_under_test = "//dart/tests/part_sources_fixture/same_pkg:part_lib",
        size = "small",
    )
    _external_outline_direct_test(
        name = name + "_external_outline_direct_test",
        target_under_test = "@ext_pub_deps//:args",
        size = "small",
    )
    _closed_outline_test(
        name = name + "_closed_outline_test",
        target_under_test = "//dart/tests/closed_outline_fixture:top",
        closed = True,
        size = "small",
    )
    _open_outline_test(
        name = name + "_open_outline_test",
        target_under_test = "//dart/tests/closed_outline_fixture:top",
        closed = False,
        size = "small",
    )
    _part_sources_inputs_test(
        name = name + "_part_sources_inputs_test",
        target_under_test = "//dart/tests/part_sources_fixture/same_pkg:part_lib",
        size = "small",
    )
    small_unittest_suite(
        name + "_unit",
        _root_path_test,
        _kernel_mnemonic_test,
        _analysis_mnemonic_test,
        _multi_root_uri_test,
        _multi_root_uri_custom_scheme_test,
        _entry_source_uri_test,
        _entry_source_uri_custom_scheme_test,
        _library_source_uri_test,
        _package_config_test,
        _package_config_custom_scheme_test,
        _packages_consistent_test,
        _first_per_package_test,
        _duplicated_source_test,
        _duplicated_source_message_test,
        _duplicated_source_lazy_edges_test,
        _package_prefix_index_test,
        _split_without_direct_edge_test,
        _modular_tools_off_test,
        _has_cross_pkg_cycle_test,
        _name_shards_test,
        _add_library_digest_args_dir_test,
        _unused_inputs_wiring_test,
        _embed_sources_wiring_test,
        _closure_config_test,
        _closure_file_fallback_test,
        _worker_execution_requirements_test,
        _clean_entry_needs_scan_unit_test,
        _kernel_link_label_abi_test,
        _outline_publish_execution_requirements_test,
        _module_execution_requirements_test,
        _library_module_inputs_test,
        _lib_kernel_sources_parity_test,
        _add_module_source_args_test,
        _lib_kernel_closures_test,
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_modular_binary_test",
            ":" + name + "_non_modular_binary_test",
            ":" + name + "_library_in_binary_product_test",
            ":" + name + "_library_in_test_product_test",
            ":" + name + "_binary_whole_program_product_test",
            ":" + name + "_test_modular_product_test",
            ":" + name + "_test_links_test_modules_test",
            ":" + name + "_test_links_own_modules_test",
            ":" + name + "_runner_binary_links_test_modules_test",
            ":" + name + "_runner_binary_off_links_own_modules_test",
            ":" + name + "_binary_links_product_modules_test",
            ":" + name + "_test_kernel_links_test_modules_test",
            ":" + name + "_shared_config_test",
            ":" + name + "_unshared_config_test",
            ":" + name + "_user_test_runner_embeds_sources_test",
            ":" + name + "_generated_test_runner_omits_sources_test",
            ":" + name + "_user_kernel_module_modular_test",
            ":" + name + "_user_kernel_link_modular_test",
            ":" + name + "_unseeded_base_kmods_intersection_test",
            ":" + name + "_cross_pkg_cycle_inputs_test",
            ":" + name + "_toolchain_kernel_files_test",
            ":" + name + "_entry_unused_inputs_test",
            ":" + name + "_library_unused_inputs_test",
            ":" + name + "_library_digests_test",
            ":" + name + "_no_library_digests_test",
            ":" + name + "_no_library_digests_dependant_test",
            ":" + name + "_outline_publish_test",
            ":" + name + "_external_outline_direct_test",
            ":" + name + "_closed_outline_test",
            ":" + name + "_open_outline_test",
            ":" + name + "_part_sources_inputs_test",
            ":" + name + "_two_src_clean_binary_skips_scan_test",
            ":" + name + "_runner_clean_test_skips_scan_test",
            ":" + name + "_stated_own_in_lib_runs_scan_test",
            ":" + name + "_stated_runner_clean_skips_scan_test",
            "//dart/tests/cross_pkg_cycle_fixture:cross_pkg_cycle_test",
            "//dart/tests/legacy_mixin_fixture:legacy_mixin_test",
            "//dart/tests/defines_fixture:test_defines_test",
            "//dart/tests/defines_fixture:modular_comma_defines_test",
            "//dart/tests/part_sources_fixture:part_sources_test",
        ],
    )
