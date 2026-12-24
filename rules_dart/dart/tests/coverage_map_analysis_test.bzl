"""Analysis tests: a `dart_test` writes its coverage map only under `bazel coverage`.

With coverage off the test registers no coverage-map action and ships no map. With
coverage on, one action maps the test's whole source closure, and reads it lazily.
`coverage_map_of` builds a `dart_test` with coverage on and exposes its map, so an
execution test can compare the written JSON.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//dart/private:coverage_map.bzl", "COVERAGE_MAP_TOOLCHAINS", "write_coverage_map")
load("//dart/tests:pruned_inputs.bzl", "pruned_inputs_settings")

visibility(["//dart/..."])

_MAP_SUFFIX = ".coverage_map.json"
_UNUSED_SUFFIX = ".coverage_map.unused_inputs"
_IGNORES_SUFFIX = ".coverage_ignores.json"

def _map_outputs(target):
    """The coverage-map Files among the outputs of the actions of `target`."""
    return [
        f
        for action in target.actions
        for f in action.outputs.to_list()
        if f.basename.endswith((_MAP_SUFFIX, _UNUSED_SUFFIX, _IGNORES_SUFFIX))
    ]

def _coverage_off_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    mnemonics = [a.mnemonic for a in analysistest.target_actions(env)]
    asserts.false(env, "DartCoverageMap" in mnemonics, "a coverage-map action is registered: %s" % mnemonics)
    asserts.equals(env, [], _map_outputs(struct(actions = analysistest.target_actions(env))))
    runfiles = [f.short_path for f in target[DefaultInfo].default_runfiles.files.to_list()]
    asserts.equals(env, [], [p for p in runfiles if p.endswith((_MAP_SUFFIX, _UNUSED_SUFFIX, _IGNORES_SUFFIX))])
    for key in ["RULES_DART_COVERAGE_MAP", "RULES_DART_COVERAGE_IGNORES"]:
        asserts.false(
            env,
            key in target[RunEnvironmentInfo].environment,
            "the launcher is told of a coverage file: %s" % key,
        )
    return analysistest.end(env)

coverage_off_test = analysistest.make(
    _coverage_off_test_impl,
    doc = "A `dart_test` built without coverage has no coverage map.",
)

def _coverage_on_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "DartCoverageMap"]
    asserts.equals(env, 1, len(actions))
    if len(actions) != 1:
        return analysistest.end(env)
    inputs = [f.short_path for f in actions[0].inputs.to_list()]
    for want in ctx.attr.expected_inputs:
        asserts.true(env, want in inputs, "%s is not an input of the map action: %s" % (want, inputs))
    outputs = sorted([f.basename for f in actions[0].outputs.to_list()])
    ignores = ctx.attr.expected_output.replace(_MAP_SUFFIX, _IGNORES_SUFFIX)
    asserts.equals(env, sorted([ctx.attr.expected_output, ctx.attr.expected_unused_inputs, ignores]), outputs)
    runfiles = [f.basename for f in target[DefaultInfo].default_runfiles.files.to_list()]
    asserts.true(env, ignores in runfiles, "the ignored lines are not in the runfiles")
    asserts.true(env, target[RunEnvironmentInfo].environment["RULES_DART_COVERAGE_IGNORES"].endswith("/" + ignores))
    asserts.true(env, ctx.attr.expected_output in runfiles, "the map is not in the runfiles")
    asserts.false(env, ctx.attr.expected_unused_inputs in runfiles, "the unused_inputs list must not be in runfiles")

    # An edit of a library's source must not change the inputs of a test that does not reach it.
    for source in ctx.attr.expected_inputs:
        asserts.false(env, "/lib/" in source and source.split("/")[-1] in runfiles, "%s is in the runfiles" % source)
    return analysistest.end(env)

coverage_on_test = analysistest.make(
    _coverage_on_test_impl,
    config_settings = pruned_inputs_settings({
        "//command_line_option:collect_code_coverage": True,
    }),
    attrs = {
        "expected_inputs": attr.string_list(
            doc = "Short paths of every source of the closure.",
            mandatory = True,
        ),
        "expected_output": attr.string(
            doc = "Basename of the map the action writes.",
            mandatory = True,
        ),
        "expected_unused_inputs": attr.string(
            doc = "Basename of the unused_inputs_list the action writes.",
            mandatory = True,
        ),
    },
    doc = "A `dart_test` built with coverage maps every source of its closure in one action, and ships none of them.",
)

def _coverage_map_unused_inputs_wiring_test_impl(ctx):
    env = unittest.begin(ctx)
    runs = []
    added = []
    add_all_calls = []

    def _declare_file(name):
        return struct(basename = name, path = "out/" + name, short_path = name)

    def _args():
        return struct(
            use_param_file = lambda *_a, **_kw: None,
            set_param_file_format = lambda *_a, **_kw: None,
            add = lambda *a: added.append(a),
            add_all = lambda *a, **kw: add_all_calls.append((a, kw)),
        )

    copy_tool = _declare_file("copy_tree.aot")
    runtime = _declare_file("dartaotruntime")
    copy_tc = struct(
        dart = _declare_file("dart"),
        copy_tree = copy_tool,
        launch = struct(
            executable = runtime,
            prefix = [copy_tool],
            inputs = [copy_tool, runtime],
            sdk_inputs = depset(),
            runtime_files = depset(),
        ),
        runtime_files = depset(),
    )
    fake_ctx = struct(
        label = struct(name = "sample_test"),
        attr = struct(deps = []),
        actions = struct(
            declare_file = _declare_file,
            args = _args,
            run = lambda **kw: runs.append(kw),
        ),
        toolchains = {COVERAGE_MAP_TOOLCHAINS[0]: copy_tc},
    )
    own = [_declare_file("sample_test.dart")]
    out = write_coverage_map(fake_ctx, depset(), own, [])

    asserts.equals(env, "sample_test.coverage_map.json", out.basename)
    asserts.equals(env, 1, len(runs))
    run = runs[0]
    asserts.equals(env, "dartaotruntime", run["executable"].basename)
    asserts.true(env, run["unused_inputs_list"] != None, "DartCoverageMap must set unused_inputs_list")
    asserts.equals(env, "sample_test.coverage_map.unused_inputs", run["unused_inputs_list"].basename)
    asserts.equals(
        env,
        ["sample_test.coverage_map.json", "sample_test.coverage_map.unused_inputs"],
        [f.basename for f in run["outputs"]],
    )
    asserts.true(
        env,
        run["unused_inputs_list"] in run["outputs"],
        "unused_inputs_list must be declared in outputs",
    )
    asserts.true(
        env,
        ("--unused-inputs-out", "out/sample_test.coverage_map.unused_inputs") in [
            (added[i][0], added[i + 1][0])
            for i in range(len(added) - 1)
        ],
        "write_coverage_map must pass --unused-inputs-out <unused_inputs.path>",
    )
    expand_flags = [kw.get("expand_directories") for (_a, kw) in add_all_calls if "expand_directories" in kw]
    asserts.equals(
        env,
        [False, True, False, True],
        expand_flags,
        "dep_srcs and own_files each emit --dir (expand_directories=False) and --file (expand_directories=True)",
    )
    asserts.false(
        env,
        any([a[0] == "--scheme" for a in added]),
        "default scheme must not emit --scheme",
    )
    return unittest.end(env)

def _coverage_map_scheme_wiring_test_impl(ctx):
    env = unittest.begin(ctx)
    added = []

    def _declare_file(name):
        return struct(basename = name, path = "out/" + name, short_path = name)

    def _args():
        return struct(
            use_param_file = lambda *_a, **_kw: None,
            set_param_file_format = lambda *_a, **_kw: None,
            add = lambda *a: added.append(a),
            add_all = lambda *_a, **_kw: None,
        )

    copy_tool = _declare_file("copy_tree.aot")
    runtime = _declare_file("dartaotruntime")
    copy_tc = struct(
        dart = _declare_file("dart"),
        copy_tree = copy_tool,
        launch = struct(
            executable = runtime,
            prefix = [copy_tool],
            inputs = [copy_tool, runtime],
            sdk_inputs = depset(),
            runtime_files = depset(),
        ),
        runtime_files = depset(),
    )
    fake_ctx = struct(
        label = struct(name = "sample_test"),
        attr = struct(deps = []),
        actions = struct(
            declare_file = _declare_file,
            args = _args,
            run = lambda **_kw: None,
        ),
        toolchains = {COVERAGE_MAP_TOOLCHAINS[0]: copy_tc},
    )
    write_coverage_map(fake_ctx, depset(), [_declare_file("sample_test.dart")], [], scheme = "org-dartlang-app")
    asserts.true(
        env,
        ("--scheme", "org-dartlang-app") in added,
        "write_coverage_map with custom scheme must pass --scheme <scheme>, got %s" % added,
    )
    return unittest.end(env)

coverage_map_unused_inputs_wiring_test = unittest.make(_coverage_map_unused_inputs_wiring_test_impl)
coverage_map_scheme_wiring_test = unittest.make(_coverage_map_scheme_wiring_test_impl)

def _coverage_transition_impl(settings, attr):
    _ = settings, attr
    return {"//command_line_option:collect_code_coverage": True}

_coverage_transition = transition(
    implementation = _coverage_transition_impl,
    inputs = [],
    outputs = ["//command_line_option:collect_code_coverage"],
)

def _coverage_map_of_impl(ctx):
    runfiles = ctx.attr.test[0][DefaultInfo].default_runfiles.files.to_list()
    maps = [f for f in runfiles if f.basename.endswith((_MAP_SUFFIX, _IGNORES_SUFFIX))]
    if len(maps) != 2:
        fail("%s: expected one coverage map and its ignored lines in the runfiles of %s, got %s" % (ctx.label, ctx.attr.test[0].label, maps))
    return [DefaultInfo(files = depset(maps), runfiles = ctx.runfiles(files = maps))]

coverage_map_of = rule(
    implementation = _coverage_map_of_impl,
    doc = "The coverage map and the ignored lines of a `dart_test` built with coverage on.",
    attrs = {
        "test": attr.label(
            doc = "The `dart_test`.",
            mandatory = True,
            cfg = _coverage_transition,
        ),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
)

def _runfiles_symlink_impl(ctx):
    links = {"coverage_data/link.bin": ctx.file.target}
    runfiles = ctx.runfiles(root_symlinks = links) if ctx.attr.root else ctx.runfiles(symlinks = links)
    return [DefaultInfo(files = depset(), runfiles = runfiles)]

runfiles_symlink = rule(
    implementation = _runfiles_symlink_impl,
    doc = "A target whose file is in no `files`, only behind a runfiles symlink.",
    attrs = {
        "root": attr.bool(doc = "Whether the link is a root symlink."),
        "target": attr.label(
            doc = "The file.",
            allow_single_file = True,
            mandatory = True,
        ),
    },
)
