"""Tests for `_write_kernel_manifest` via `flutter_kernel_compile_action`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//flutter:utils.bzl", "FLUTTER_KERNEL_COMPILE_ATTRS", "FLUTTER_KERNEL_COMPILE_TOOLCHAINS", "flutter_kernel_compile_tools")
load(
    "//flutter/private:flutter_compile.bzl",
    "flutter_kernel_compile_action",
    "flutter_kernel_dills",
    "flutter_kernel_options",
    "flutter_kernel_outputs",
    "flutter_kernel_sources",
    "write_kernel_manifest",
)
load("//flutter/private:flutter_defines_files.bzl", "app_deps_transition")
load("//flutter/private:flutter_kernel_target.bzl", "flutter_kernel_target")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _fake_file(path, is_source = True, is_directory = False):
    short_path = path
    if not is_source and path.startswith("bazel-out/k8-fastbuild/bin/"):
        short_path = path[len("bazel-out/k8-fastbuild/bin/"):]
    return struct(
        basename = path.rsplit("/", 1)[-1],
        dirname = path.rsplit("/", 1)[0] if "/" in path else "",
        is_directory = is_directory,
        is_source = is_source,
        path = path,
        short_path = short_path,
    )

def _expand_args_entry(v):
    return v.path if hasattr(v, "path") else v

def _make_fake_ctx(writes):
    def _new_args():
        state = {"format": None, "calls": [], "lines": []}

        def _set_format(fmt):
            state["format"] = fmt

        def _add(*a, **_kw):
            for v in a:
                state["lines"].append(_expand_args_entry(v))
            state["calls"].append(struct(op = "add", count = len(a), expand_directories = None))

        def _add_all(values, **kw):
            items = values.to_list() if type(values) == "depset" else list(values)
            for v in items:
                state["lines"].append(_expand_args_entry(v))
            state["calls"].append(struct(
                op = "add_all",
                count = len(items),
                expand_directories = kw.get("expand_directories", True),
            ))

        return struct(
            state = state,
            set_param_file_format = _set_format,
            use_param_file = lambda *_a, **_kw: None,
            add = _add,
            add_all = _add_all,
        )

    actions = struct(
        declare_file = lambda name, **_kw: _fake_file("bazel-out/k8-fastbuild/bin/pkg/" + name, is_source = False),
        write = lambda **kw: writes.append(kw),
        args = _new_args,
        run = lambda **_kw: None,
    )
    return struct(
        label = Label("//pkg:app"),
        bin_dir = struct(path = "bazel-out/k8-fastbuild/bin"),
        var = {"COMPILATION_MODE": "fastbuild"},
        actions = actions,
    )

def _fake_tools():
    return struct(
        dartaotruntime = _fake_file("sdk/bin/dartaotruntime"),
        kernel_filter_tool = _fake_file("tools/kernel_filter"),
        frontend_server = _fake_file("sdk/frontend_server.snapshot"),
        platform_dill = _fake_file("sdk/platform_strong.dill"),
    )

def _manifest_lines(write_kw):
    return write_kw["content"].state["lines"]

def _manifest_write_direct_with_nones_test_impl(ctx):
    """Covers _write_kernel_manifest directly, including None entries in compile_sources."""
    env = unittest.begin(ctx)
    writes = []
    fake_ctx = _make_fake_ctx(writes)

    main_file = _fake_file("pkg/lib/main.dart")
    src_a = _fake_file("pkg/lib/a.dart")
    src_dir = _fake_file("pkg/lib/dir.pkgsrcs", is_directory = True)
    pkg_cfg = _fake_file("bazel-out/k8-fastbuild/bin/pkg/app.package_config.json", is_source = False)
    platform_dill = _fake_file("sdk/platform_strong.dill")
    from_dill = _fake_file("bazel-out/k8-fastbuild/bin/pkg/base.dill", is_source = False)
    import_dill = _fake_file("bazel-out/k8-fastbuild/bin/pkg/dep.dill", is_source = False)
    native_assets = _fake_file("bazel-out/k8-fastbuild/bin/pkg/app.native_assets.json", is_source = False)
    output = _fake_file("bazel-out/k8-fastbuild/bin/pkg/app.dill", is_source = False)
    manifest = _fake_file("bazel-out/k8-fastbuild/bin/pkg/app.dill.flutter_inputs", is_source = False)

    write_kernel_manifest(
        ctx = fake_ctx,
        manifest = manifest,
        inputs = struct(
            compile_sources = [None, main_file, None, src_a, src_dir, None],
            main = main_file,
            package_config = pkg_cfg,
            platform_dill = platform_dill,
            from_dill = from_dill,
            import_dill = import_dill,
            native_assets_manifest = native_assets,
            output = output,
        ),
        mounted_roots = ["bazel-out/k8-fastbuild/bin", ".", "extra/root"],
    )

    asserts.equals(env, 1, len(writes), "expected one FileWrite for .flutter_inputs")
    args_obj = writes[0]["content"]
    asserts.equals(env, "multiline", args_obj.state["format"])
    file_add_alls = [c for c in args_obj.state["calls"] if c.op == "add_all" and c.expand_directories == False]
    asserts.equals(env, 3, len(file_add_alls), "compile_sources, allowed_reads, and entrypoint/output use expand_directories = False")

    expected = [
        "pkg/lib/main.dart",
        "pkg/lib/a.dart",
        "pkg/lib/dir.pkgsrcs",
        "# staged",
        "# allowed-reads",
        "bazel-out/k8-fastbuild/bin/pkg/app.package_config.json",
        "sdk/platform_strong.dill",
        "bazel-out/k8-fastbuild/bin/pkg/base.dill",
        "bazel-out/k8-fastbuild/bin/pkg/dep.dill",
        "bazel-out/k8-fastbuild/bin/pkg/app.native_assets.json",
        "# filesystem-roots",
        "bazel-out/k8-fastbuild/bin",
        ".",
        "extra/root",
        "# entrypoint",
        "pkg/lib/main.dart",
        "# output",
        "bazel-out/k8-fastbuild/bin/pkg/app.dill",
    ]
    asserts.equals(env, expected, _manifest_lines(writes[0]))
    return unittest.end(env)

def _manifest_full_fields_test_impl(ctx):
    """Covers compile_sources (with directory Files), allowed_reads, mounted_roots, entrypoint, output."""
    env = unittest.begin(ctx)
    writes = []
    fake_ctx = _make_fake_ctx(writes)

    main_file = _fake_file("pkg/lib/main.dart")
    src_a = _fake_file("pkg/lib/a.dart")
    src_dir = _fake_file("pkg/lib/dir.pkgsrcs", is_directory = True)
    gen_b = _fake_file("bazel-out/k8-fastbuild/bin/pkg/lib/gen.dart", is_source = False)
    pkg_cfg = _fake_file("bazel-out/k8-fastbuild/bin/pkg/app.package_config.json", is_source = False)
    import_dill = _fake_file("bazel-out/k8-fastbuild/bin/pkg/dep.dill", is_source = False)
    native_assets = _fake_file("bazel-out/k8-fastbuild/bin/pkg/app.native_assets.json", is_source = False)
    output = _fake_file("bazel-out/k8-fastbuild/bin/pkg/app.dill", is_source = False)

    flutter_kernel_compile_action(
        fake_ctx,
        _fake_tools(),
        flutter_kernel_sources(
            main = main_file,
            srcs = [src_a, src_dir, gen_b],
            package_config = pkg_cfg,
            filesystem_roots = ["extra/root"],
            native_assets_manifest = native_assets,
        ),
        flutter_kernel_outputs(output = output),
        flutter_kernel_options(),
        flutter_kernel_dills(import_dill = import_dill),
    )

    asserts.equals(env, 1, len(writes), "expected one FileWrite for .flutter_inputs")
    manifest_write = writes[0]
    asserts.equals(env, "app.dill.flutter_inputs", manifest_write["output"].basename)

    args_obj = manifest_write["content"]
    asserts.equals(env, "multiline", args_obj.state["format"])

    # Every File-bearing add_all must disable directory expansion so tree
    # artifacts emit their single directory path rather than expanding.
    file_add_alls = [c for c in args_obj.state["calls"] if c.op == "add_all" and c.expand_directories == False]
    asserts.equals(env, 3, len(file_add_alls), "compile_sources, allowed_reads, and entrypoint/output use expand_directories = False")

    expected = [
        "pkg/lib/main.dart",
        "pkg/lib/a.dart",
        "pkg/lib/dir.pkgsrcs",
        "bazel-out/k8-fastbuild/bin/pkg/lib/gen.dart",
        "# staged",
        "# allowed-reads",
        "bazel-out/k8-fastbuild/bin/pkg/app.package_config.json",
        "sdk/platform_strong.dill",
        "bazel-out/k8-fastbuild/bin/pkg/dep.dill",
        "bazel-out/k8-fastbuild/bin/pkg/app.native_assets.json",
        "# filesystem-roots",
        "bazel-out/k8-fastbuild/bin",
        ".",
        "extra/root",
        "# entrypoint",
        "pkg/lib/main.dart",
        "# output",
        "bazel-out/k8-fastbuild/bin/pkg/app.dill",
    ]
    asserts.equals(env, expected, _manifest_lines(manifest_write))
    return unittest.end(env)

def _manifest_from_dill_and_minimal_test_impl(ctx):
    """Covers from_dill (with None import_dill/native_assets_manifest and source-only mount)."""
    env = unittest.begin(ctx)
    writes = []
    fake_ctx = _make_fake_ctx(writes)

    main_file = _fake_file("pkg/lib/main.dart")
    pkg_cfg = _fake_file("bazel-out/k8-fastbuild/bin/pkg/app.package_config.json", is_source = False)
    from_dill = _fake_file("bazel-out/k8-fastbuild/bin/pkg/base.dill", is_source = False)
    output = _fake_file("bazel-out/k8-fastbuild/bin/pkg/app.dill", is_source = False)

    flutter_kernel_compile_action(
        fake_ctx,
        _fake_tools(),
        flutter_kernel_sources(
            main = main_file,
            srcs = [None, _fake_file("pkg/lib/ignored.dart")],
            package_config = pkg_cfg,
        ),
        flutter_kernel_outputs(output = output),
        flutter_kernel_options(),
        flutter_kernel_dills(from_dill = from_dill),
    )

    asserts.equals(env, 1, len(writes))
    expected = [
        "pkg/lib/main.dart",
        "# staged",
        "# allowed-reads",
        "bazel-out/k8-fastbuild/bin/pkg/app.package_config.json",
        "sdk/platform_strong.dill",
        "bazel-out/k8-fastbuild/bin/pkg/base.dill",
        "# filesystem-roots",
        ".",
        "# entrypoint",
        "pkg/lib/main.dart",
        "# output",
        "bazel-out/k8-fastbuild/bin/pkg/app.dill",
    ]
    asserts.equals(env, expected, _manifest_lines(writes[0]))
    return unittest.end(env)

def _manifest_real_subject_impl(ctx):
    tools = flutter_kernel_compile_tools(ctx)
    pkg_cfg = ctx.actions.declare_file(ctx.label.name + ".package_config.json")
    ctx.actions.write(pkg_cfg, '{"configVersion": 2, "packages": []}\n')
    gen_src = ctx.actions.declare_file(ctx.label.name + "_gen.dart")
    ctx.actions.write(gen_src, "const int genVal = 1;\n")
    native_assets = ctx.actions.declare_file(ctx.label.name + ".native_assets.json")
    ctx.actions.write(native_assets, '{"format-version": [1, 0, 0], "native-assets": {}}\n')
    output = ctx.actions.declare_file(ctx.label.name + ".dill")

    flutter_kernel_compile_action(
        ctx,
        tools,
        flutter_kernel_sources(
            main = ctx.file.main,
            srcs = [gen_src],
            package_config = pkg_cfg,
            native_assets_manifest = native_assets,
            filesystem_roots = ["flutter/tests"],
        ),
        flutter_kernel_outputs(output = output),
        flutter_kernel_options(),
        flutter_kernel_dills(import_dill = ctx.file.import_dill),
    )
    return [DefaultInfo(files = depset([output]))]

_manifest_real_subject = rule(
    implementation = _manifest_real_subject_impl,
    attrs = {
        "main": attr.label(allow_single_file = [".dart"], mandatory = True),
        "import_dill": attr.label(allow_single_file = True, mandatory = True),
    } | FLUTTER_KERNEL_COMPILE_ATTRS,
    toolchains = FLUTTER_KERNEL_COMPILE_TOOLCHAINS,
)

def _manifest_action_analysis_test_impl(ctx):
    """Inspects the real FileWrite action for .flutter_inputs produced by Bazel."""
    env = analysistest.begin(ctx)
    writes = [
        a
        for a in analysistest.target_actions(env)
        if a.mnemonic == "FileWrite" and a.outputs.to_list()[0].basename.endswith(".flutter_inputs")
    ]
    asserts.equals(env, 1, len(writes), "expected one .flutter_inputs FileWrite action")
    if writes:
        action = writes[0]

        # Bazel exposes Args-backed FileWrite lines via action.argv when
        # action.content is None.
        lines = action.content.splitlines() if action.content != None else action.argv
        asserts.true(env, len(lines) > 0, "expected non-empty .flutter_inputs lines")
        for marker in ["# staged", "# allowed-reads", "# filesystem-roots", "# entrypoint", "# output"]:
            asserts.true(env, marker in lines, "expected %s in %r" % (marker, lines))
        staged_idx = lines.index("# staged")
        allowed_idx = lines.index("# allowed-reads")
        roots_idx = lines.index("# filesystem-roots")
        entry_idx = lines.index("# entrypoint")
        out_idx = lines.index("# output")
        asserts.equals(env, staged_idx + 1, allowed_idx, "# staged section must be empty")
        asserts.true(
            env,
            staged_idx < allowed_idx and allowed_idx < roots_idx and roots_idx < entry_idx and entry_idx < out_idx,
            "manifest sections must appear in order: %r" % (lines,),
        )
        compile_srcs = lines[:staged_idx]
        allowed_reads = lines[allowed_idx + 1:roots_idx]
        mounted_roots = lines[roots_idx + 1:entry_idx]
        entrypoint = lines[entry_idx + 1:out_idx]
        outputs = lines[out_idx + 1:]

        asserts.true(
            env,
            any([line.endswith("compile_api_main.dart") for line in compile_srcs]),
            "expected main in compile_sources: %r" % (compile_srcs,),
        )
        asserts.true(
            env,
            any([line.endswith("_gen.dart") for line in compile_srcs]),
            "expected generated src in compile_sources: %r" % (compile_srcs,),
        )
        asserts.true(
            env,
            any([line.endswith("compile_api_import.dill") for line in allowed_reads]),
            "expected import_dill in allowed_reads: %r" % (allowed_reads,),
        )
        asserts.true(
            env,
            any([line.endswith(".native_assets.json") for line in allowed_reads]),
            "expected native_assets_manifest in allowed_reads: %r" % (allowed_reads,),
        )
        asserts.true(env, "." in mounted_roots, "expected exec root in %r" % (mounted_roots,))
        asserts.true(env, "flutter/tests" in mounted_roots, "expected custom filesystem root in %r" % (mounted_roots,))
        asserts.equals(env, 1, len(entrypoint), "expected single entrypoint line: %r" % (entrypoint,))
        asserts.true(env, entrypoint[0].endswith("compile_api_main.dart"), "entrypoint mismatch: %r" % (entrypoint,))
        asserts.equals(env, 1, len(outputs), "expected single output line: %r" % (outputs,))
        asserts.true(env, outputs[0].endswith(".dill"), "output mismatch: %r" % (outputs,))
    return analysistest.end(env)

_manifest_action_analysis_test = analysistest.make(_manifest_action_analysis_test_impl)

# The target's configuration and that of an app's dependencies differ in a release build. In a debug build they are one.
_RELEASE = {str(Label("//flutter:fastbuild_mode")): "release"}

_third_configuration = transition(
    implementation = lambda _settings, _attr: {"//command_line_option:compilation_mode": "dbg"},
    inputs = [],
    outputs = ["//command_line_option:compilation_mode"],
)

def _configurations_subject_impl(ctx):
    pkg_cfg = ctx.actions.declare_file(ctx.label.name + ".package_config.json")
    ctx.actions.write(pkg_cfg, '{"configVersion": 2, "packages": []}\n')
    output = ctx.actions.declare_file(ctx.label.name + ".dill")
    flutter_kernel_compile_action(
        ctx,
        flutter_kernel_compile_tools(ctx),
        flutter_kernel_sources(main = ctx.file.main, srcs = ctx.files.deps + ctx.files.third, package_config = pkg_cfg),
        flutter_kernel_outputs(output = output),
        flutter_kernel_options(),
        flutter_kernel_dills(),
    )
    return [DefaultInfo(files = depset([output]))]

_configurations_subject = rule(
    implementation = _configurations_subject_impl,
    attrs = {
        "main": attr.label(allow_single_file = [".dart"], mandatory = True),
        "deps": attr.label_list(allow_files = [".dart"], cfg = app_deps_transition),
        "third": attr.label_list(allow_files = [".dart"], cfg = _third_configuration),
    } | FLUTTER_KERNEL_COMPILE_ATTRS,
    toolchains = FLUTTER_KERNEL_COMPILE_TOOLCHAINS,
)

def _configurations_test_impl(ctx):
    """A generated file is found before any place where another build writes it."""
    env = analysistest.begin(ctx)
    actions = {a.mnemonic: a for a in analysistest.target_actions(env)}
    compile = actions["FlutterKernelCompile"]
    roots = [compile.argv[i + 1] for i, arg in enumerate(compile.argv) if arg == "--filesystem-root"]
    inputs = {f.path: True for f in compile.inputs.to_list()}
    asserts.equals(env, ctx.attr.configurations + 2, len(roots), "the symlinks, the configurations and the exec root: %s" % roots)
    for name in ["two_main.g.dart", "two_dep_a.g.dart", "two_dep_b.g.dart"] + ctx.attr.third:
        for root in roots:
            path = "%s/flutter/tests/%s" % (root, name)
            if path in inputs:
                break
            asserts.true(env, root.endswith(".dill.in"), "a file that another build left at %s hides the declared one" % path)

    writes = [
        a
        for a in analysistest.target_actions(env)
        if a.mnemonic == "FileWrite" and a.outputs.to_list()[0].basename.endswith(".flutter_inputs")
    ]
    lines = writes[0].content.splitlines() if writes[0].content != None else writes[0].argv
    link = "%s/flutter/tests/two_main.g.dart" % roots[0]
    links = [link] + ["%s/flutter/tests/%s" % (roots[0], name) for name in ctx.attr.third]
    asserts.equals(env, links, lines[lines.index("# staged") + 1:lines.index("# allowed-reads")], "the symlinks the compile may read")
    asserts.equals(env, link, lines[lines.index("# output") - 1], "the entrypoint's second spelling")
    return analysistest.end(env)

_configurations_test = analysistest.make(
    _configurations_test_impl,
    attrs = {"configurations": attr.int(mandatory = True), "third": attr.string_list()},
    config_settings = _RELEASE,
)

_exec_configuration_files = rule(
    implementation = lambda ctx: [DefaultInfo(files = depset(ctx.files.srcs))],
    doc = "Hands on `srcs` as a build tool gets them: generated files of another configuration.",
    attrs = {"srcs": attr.label_list(allow_files = [".dart"], cfg = "exec")},
)

def _one_path_twice_test_impl(ctx):
    """Two declared files at one path stop the analysis: the compile could read only one."""
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "conflicting generated inputs at ")
    asserts.expect_failure(env, "flutter/tests/two_main.g.dart: ")
    asserts.expect_failure(env, "one file built in two configurations, list it once, in the `srcs` of one target, or set the option for the whole program.")
    return analysistest.end(env)

_one_path_twice_test = analysistest.make(_one_path_twice_test_impl, expect_failure = True, config_settings = _RELEASE)
_one_path_twice_debug_test = analysistest.make(_one_path_twice_test_impl, expect_failure = True)
_unit_direct_nones_test = unittest.make(_manifest_write_direct_with_nones_test_impl)
_unit_full_test = unittest.make(_manifest_full_fields_test_impl)
_unit_from_dill_test = unittest.make(_manifest_from_dill_and_minimal_test_impl)

def kernel_manifest_test_suite(name):
    """Registers unit and analysis tests for `_write_kernel_manifest`.

    Args:
      name: Aggregating `test_suite` target name.
    """
    _manifest_real_subject(
        name = name + "_subject",
        import_dill = ":compile_api_import.dill",
        main = ":compile_api_main.dart",
        tags = ["manual"],
    )
    _manifest_action_analysis_test(
        name = name + "_analysis",
        size = "small",
        target_under_test = ":" + name + "_subject",
    )
    for file in ["two_main", "two_dep_a", "two_dep_b", "two_third"]:
        write_file(
            name = name + "_" + file,
            out = file + ".g.dart",
            content = ["void main() {}", ""],
            tags = ["manual"],
        )
    _configurations_subject(
        name = name + "_two_configurations_subject",
        main = "two_main.g.dart",
        tags = ["manual"],
        deps = ["two_dep_a.g.dart", "two_dep_b.g.dart"],
    )
    _configurations_test(
        name = name + "_two_configurations",
        size = "small",
        configurations = 2,
        target_under_test = ":" + name + "_two_configurations_subject",
    )
    _configurations_subject(
        name = name + "_three_configurations_subject",
        main = "two_main.g.dart",
        tags = ["manual"],
        third = ["two_third.g.dart"],
        deps = ["two_dep_a.g.dart", "two_dep_b.g.dart"],
    )
    _configurations_test(
        name = name + "_three_configurations",
        size = "small",
        configurations = 3,
        target_under_test = ":" + name + "_three_configurations_subject",
        third = ["two_third.g.dart"],
    )

    # `deps` have the most files, so their directory comes first: the path is in it and in another one, then in
    # the two others.
    for shape, deps, third in [
        ("first", ["two_main.g.dart", "two_dep_a.g.dart"], []),
        ("others", ["two_dep_a.g.dart", "two_dep_b.g.dart"], ["two_main.g.dart"]),
    ]:
        _configurations_subject(
            name = "%s_one_path_%s_subject" % (name, shape),
            main = "two_main.g.dart",
            tags = ["manual"],
            third = third,
            deps = deps,
        )
        _one_path_twice_test(
            name = "%s_one_path_%s" % (name, shape),
            size = "small",
            target_under_test = ":%s_one_path_%s_subject" % (name, shape),
        )

    # A debug build compiles modules, and refuses it too.
    _exec_configuration_files(
        name = name + "_one_path_exec",
        srcs = ["two_main.g.dart"],
        tags = ["manual"],
    )
    flutter_kernel_target(
        name = name + "_one_path_debug_subject",
        package_name = "one_path_debug",
        srcs = [":" + name + "_one_path_exec"],
        main = "two_main.g.dart",
        tags = ["manual"],
    )
    _one_path_twice_debug_test(
        name = name + "_one_path_debug",
        size = "small",
        target_under_test = ":" + name + "_one_path_debug_subject",
    )
    small_unittest_suite(
        name + "_unit",
        _unit_direct_nones_test,
        _unit_full_test,
        _unit_from_dill_test,
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_analysis",
            ":" + name + "_two_configurations",
            ":" + name + "_three_configurations",
            ":" + name + "_one_path_first",
            ":" + name + "_one_path_others",
            ":" + name + "_one_path_debug",
        ],
    )
