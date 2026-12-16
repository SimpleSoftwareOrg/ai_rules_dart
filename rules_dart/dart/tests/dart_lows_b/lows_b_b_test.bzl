"""Analysis tests for the `dart_js_binary` declared outputs.

`dart compile js` writes `<name>.js`, `<name>.js.map` and `<name>.js.deps`
next to the output. The map must be a declared output in the `source_map`
output group (as `dart_wasm_binary` does), unless `dart_compile_flags` carries
`--no-source-maps`; the `.deps` file carries absolute `file:` paths into the
exec root and the SDK, so it is never a declared output — the web compile
runner removes it before it exits.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//dart:defs.bzl", "dart_js_binary")

visibility(["//dart/..."])

def _actions_named(env, mnemonic):
    return [
        a
        for a in analysistest.target_actions(env)
        if a.mnemonic == mnemonic
    ]

def _js_map_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    stem = target.label.name + ".js"
    files = [f.basename for f in target[DefaultInfo].files.to_list()]
    asserts.true(env, stem in files, "%s is a declared output: %s" % (stem, files))

    groups = target[OutputGroupInfo]
    source_map = getattr(groups, "source_map", None)
    asserts.true(env, source_map != None, "js declares a source_map output group")
    asserts.equals(
        env,
        [stem + ".map"],
        [f.basename for f in source_map.to_list()],
        "the source_map group holds <name>.js.map",
    )

    web_dir = getattr(groups, "web_dir", None)
    asserts.true(env, web_dir != None, "js declares a web_dir output group")
    asserts.equals(
        env,
        [target.label.name + ".web"],
        [f.basename for f in web_dir.to_list()],
        "the web_dir group holds <name>.web",
    )

    compile_actions = _actions_named(env, "DartCompileWeb")
    asserts.equals(env, 1, len(compile_actions), "one web compile action")
    compile_outputs = [f.basename for f in compile_actions[0].outputs.to_list()]
    asserts.equals(env, [target.label.name + ".web"], compile_outputs, "compile writes web_dir")

    copy_actions = _actions_named(env, "DartCopyWebOutputs")
    asserts.equals(env, 1, len(copy_actions), "one web copy action")
    outputs = [f.basename for f in copy_actions[0].outputs.to_list()]
    asserts.true(env, stem + ".map" in outputs, "the map is an action output: %s" % outputs)
    asserts.false(
        env,
        any([n.endswith(".deps") for n in outputs]),
        "the .deps sidecar is never a declared output: %s" % outputs,
    )
    return analysistest.end(env)

def _js_no_map_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(
        env,
        getattr(target[OutputGroupInfo], "source_map", None) == None,
        "--no-source-maps declares no source_map group",
    )
    compile_actions = _actions_named(env, "DartCompileWeb")
    asserts.equals(env, 1, len(compile_actions), "one web compile action")
    asserts.equals(
        env,
        [target.label.name + ".web"],
        [f.basename for f in compile_actions[0].outputs.to_list()],
        "compile writes web_dir",
    )
    copy_actions = _actions_named(env, "DartCopyWebOutputs")
    asserts.equals(env, 1, len(copy_actions), "one web copy action")
    outputs = [f.basename for f in copy_actions[0].outputs.to_list()]
    asserts.false(
        env,
        any([n.endswith(".map") or n.endswith(".deps") for n in outputs]),
        "no map or deps among the action outputs: %s" % outputs,
    )
    return analysistest.end(env)

_js_map_test = analysistest.make(_js_map_test_impl)
_js_no_map_test = analysistest.make(_js_no_map_test_impl)

def lows_b_b_suite(name):
    """Declares the web output tests with and without `--no-source-maps`.

    Args:
      name: Name of the generated `test_suite`.
    """
    dart_js_binary(
        name = name + "_js",
        main = "main.dart",
        tags = ["manual"],
    )
    dart_js_binary(
        name = name + "_js_no_map",
        main = "main.dart",
        dart_compile_flags = ["--no-source-maps"],
        tags = ["manual"],
    )
    _js_map_test(
        name = name + "_js_map_test",
        target_under_test = ":" + name + "_js",
        size = "small",
    )
    _js_no_map_test(
        name = name + "_js_no_map_test",
        target_under_test = ":" + name + "_js_no_map",
        size = "small",
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_js_map_test",
            ":" + name + "_js_no_map_test",
        ],
    )
