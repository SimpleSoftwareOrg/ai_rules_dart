"""Tests of the reload compiler in the Dart toolchain.

The toolchain carries it only when `//dart:reload_compiler` is on, and only for
an SDK version whose line has a patch. Without the flag the toolchain does not
depend on it at all, so nothing of it is fetched or built. What it compiles is
tested by `reload_compiler_stock_test.dart`.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:build_test.bzl", "build_test")
load("//dart/private:module_compiler_versions.bzl", "MODULE_COMPILER_SOURCES")
load("//dart/private:reload_compiler_program.bzl", "NEWEST_RELOAD_COMPILER_VERSION", "reload_compiler_program")
load(
    "//dart/private:reload_compiler_versions.bzl",
    "RELOAD_COMPILER_LINES",
    "RELOAD_COMPILER_SDK_PACKAGES",
    "RELOAD_COMPILER_VERSIONS",
    "reload_compiler_line",
    "reload_compiler_sources_label",
)
load("//dart/private:versions.bzl", "TOOL_VERSIONS")

visibility(["//dart/..."])

# The SDK version the reload compiler is tested with. While no listed version has
# one it is None, and only the tests that need none are declared.
_TEST_VERSION = NEWEST_RELOAD_COMPILER_VERSION

# The newest SDK version without a reload compiler. Once every listed line has
# one, a version that no line has takes its place in the unit test alone.
_UNPATCHED_VERSION = ([v for v in TOOL_VERSIONS if v not in RELOAD_COMPILER_VERSIONS] + ["0.0.0"])[0]

_FLAG = str(Label("//dart:reload_compiler"))

_ReloadCompilerProbeInfo = provider(
    doc = "What the exec tools toolchain says of the reload compiler.",
    fields = {
        "compiler": "File or None: `DartSdkInfo.reload_compiler`.",
        "version": "str: `DartSdkInfo.version`.",
    },
)

def _probe_impl(ctx):
    sdk = ctx.toolchains["//dart:exec_tools_toolchain_type"].dart_sdk_info
    return [_ReloadCompilerProbeInfo(compiler = sdk.reload_compiler, version = sdk.version)]

_probe = rule(
    implementation = _probe_impl,
    doc = "Reads the reload compiler of the exec tools toolchain, as a rule that hands it to a tool does.",
    toolchains = ["//dart:exec_tools_toolchain_type"],
)

def _field_test_impl(ctx):
    env = analysistest.begin(ctx)
    found = analysistest.target_under_test(env)[_ReloadCompilerProbeInfo]
    asserts.equals(env, ctx.attr.version, found.version, "the SDK of the test")
    asserts.equals(env, ctx.attr.present, found.compiler != None, "whether Dart %s has a reload compiler here" % found.version)
    if found.compiler != None:
        asserts.equals(env, "reload_compiler.aot", found.compiler.basename)
    return analysistest.end(env)

def _field_test(version, flag):
    return analysistest.make(
        _field_test_impl,
        attrs = {
            "present": attr.bool(),
            "version": attr.string(default = version),
        },
        config_settings = {
            _FLAG: flag,
            "//command_line_option:extra_toolchains": [str(Label("@dart_toolchains//sdk/%s:all" % version))],
        },
    )

_asked_test = _field_test(_TEST_VERSION or _UNPATCHED_VERSION, True)
_not_asked_test = _field_test(_TEST_VERSION or _UNPATCHED_VERSION, False)
_unpatched_line_test = _field_test(_UNPATCHED_VERSION, True)

def _actions_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = {a.mnemonic: a for a in analysistest.target_actions(env)}
    kernel = actions["DartReloadCompilerKernel"]
    patch = actions.get("DartReloadCompilerPatch")
    asserts.equals(env, ctx.attr.patched, patch != None, "the sources are patched")
    if patch != None:
        names = [f.basename for f in patch.inputs.to_list()]
        for name in ["front_end.patch", "vm.patch", "narrow_reload.dart"]:
            asserts.true(env, name in names, "%s is an input of the patch action" % name)
        roots = [a for a in kernel.argv if a.startswith("--filesystem-root=")]
        overlay = patch.outputs.to_list()[0]
        asserts.equals(env, "--filesystem-root=" + overlay.path, roots[0], "the patched files are looked for first")
    revision = MODULE_COMPILER_SOURCES[_TEST_VERSION].revision
    asserts.true(env, "-Dsdk_hash=" + revision[:10] in kernel.argv, "it is built with the SDK's own hash")
    return analysistest.end(env)

_actions_test = analysistest.make(
    _actions_test_impl,
    attrs = {"patched": attr.bool()},
)

def _versions_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, None, reload_compiler_sources_label("9.9.9"), "an unlisted version has none")
    asserts.equals(env, None, reload_compiler_sources_label(_UNPATCHED_VERSION), "a line without a patch has none")
    for line, row in RELOAD_COMPILER_LINES.items():
        asserts.equals(env, row, reload_compiler_line(line + ".0-1.0.dev"))
        asserts.equals(env, None, reload_compiler_sources_label(line + ".99"), "a version whose sources are not pinned has none")
    for version in RELOAD_COMPILER_VERSIONS:
        asserts.true(env, reload_compiler_sources_label(version) != None, "%s has a sources label" % version)
        known = MODULE_COMPILER_SOURCES[version].language_versions | reload_compiler_line(version).language_versions
        for package in RELOAD_COMPILER_SDK_PACKAGES:
            asserts.true(env, package in known, "%s states the language version of %s" % (version, package))
    return unittest.end(env)

_versions_test = unittest.make(_versions_test_impl)

def reload_compiler_test_suite(name):
    """Tests of the reload compiler's place in the toolchain, and the compilers of the behaviour test.

    Declares `<name>_stock` and `<name>_patched`, the frontend server of
    `_TEST_VERSION` built without and with the patches.

    Args:
      name: Name of the generated `test_suite`.
    """
    tests = ["unit"]
    for kind in ["patched", "stock"]:
        reload_compiler_program(
            name = "%s_%s" % (name, kind),
            patched = kind == "patched",
        )
        if _TEST_VERSION:
            _actions_test(
                name = "%s_%s_actions" % (name, kind),
                size = "small",
                patched = kind == "patched",
                target_under_test = ":%s_%s_snapshot" % (name, kind),
            )
            tests.append(kind + "_actions")

    # The patches of a line have to fit every version of it. Only the version
    # above is compiled.
    applied = []
    for version in RELOAD_COMPILER_VERSIONS:
        reload_compiler_program(
            name = "%s_%s" % (name, version),
            version = version,
        )
        native.filegroup(
            name = "%s_%s_sources" % (name, version),
            testonly = True,
            srcs = [":%s_%s_snapshot" % (name, version)],
            output_group = "patched_sources",
            tags = ["manual"],
        )
        applied.append(":%s_%s_sources" % (name, version))
    if applied:
        build_test(
            name = name + "_applies",
            size = "small",
            targets = applied,
        )
        tests.append("applies")
    _probe(
        name = name + "_probe",
        tags = ["manual"],
    )
    fields = {}
    if _TEST_VERSION:
        fields["asked"] = (_asked_test, True)
        fields["not_asked"] = (_not_asked_test, False)
    if _UNPATCHED_VERSION in TOOL_VERSIONS:
        fields["unpatched_line"] = (_unpatched_line_test, False)
    for kind, (test, present) in fields.items():
        test(
            name = "%s_%s" % (name, kind),
            size = "small",
            present = present,
            target_under_test = ":" + name + "_probe",
        )
        tests.append(kind)
    unittest.suite(name + "_unit", _versions_test)
    native.test_suite(
        name = name,
        tests = [":%s_%s" % (name, kind) for kind in tests],
    )
