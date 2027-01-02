"""Tests of what compiles a `dart_web_test`: its `compiler` and the setting."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//dart:defs.bzl", "dart_web_test")
load("//dart:providers.bzl", "DartInfo", "DartTestRunnerInfo")
load("//dart/private:build_settings.bzl", "resolve_web_test_compiler")
load("//dart/private:chrome_headless_shell_repo.bzl", "CHROME_HEADLESS_SHELL_COMPATIBLE")
load("//dart/private:dart_web_module.bzl", "DartWebModuleInfo")
load("//dart/private:web_modules.bzl", "DartWebModuleSdkInfo", "web_module_sdk_parts", "write_web_modules_spec")

visibility(["//dart/tests/..."])

_FIXTURE = "//dart/tests/web_module_fixture"
_SETTING = str(Label("//dart:web_test_compiler"))
_MODE = "//command_line_option:compilation_mode"

def _runner_impl(ctx):
    return [ctx.attr.library[DartInfo], DefaultInfo(), DartTestRunnerInfo(runner = ctx.file.main, sdk_version = "")]

fake_test_package = rule(
    implementation = _runner_impl,
    doc = "A `package:test` without its real runner: these tests only read the analysis.",
    attrs = {
        "library": attr.label(providers = [DartInfo]),
        "main": attr.label(allow_single_file = True),
    },
)

_ClosureInfo = provider(
    doc = "What the probe saw of a browser test.",
    fields = {
        "own_bin_dir": "str: the output folder of the test.",
        "deps_bin_dir": "str: the output folder of its first dependency.",
        "deps_modules": "bool: whether the dependency has a web module.",
    },
)

def _probe_impl(target, ctx):
    deps = getattr(ctx.rule.attr, "deps", [])
    return [_ClosureInfo(
        own_bin_dir = ctx.bin_dir.path,
        deps_bin_dir = deps[0][_ClosureInfo].own_bin_dir if deps else "",
        deps_modules = bool(deps) and DartWebModuleInfo in deps[0],
    )] if DartInfo in target or deps else []

_probe = aspect(
    implementation = _probe_impl,
    attr_aspects = ["deps"],
)

def _compiler_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    compiles = [a.mnemonic for a in analysistest.target_actions(env) if a.mnemonic in ("DartCompileWeb", "DartKernel")]
    closure = target[_ClosureInfo]
    variables = target[RunEnvironmentInfo].environment
    modules = ctx.attr.want == "dartdevc"
    asserts.equals(env, ["DartKernel" if modules else "DartCompileWeb"], compiles, "one compile: the entry's module, or the whole program")
    asserts.equals(env, modules, "RULES_DART_TEST_WEB_MODULES" in variables)
    asserts.equals(env, not modules, "RULES_DART_TEST_PRECOMPILED" in variables)
    asserts.equals(env, modules or ctx.attr.setting_on, closure.deps_modules, "modules are declared only where a test wants them")
    if not modules:
        asserts.equals(env, closure.own_bin_dir, closure.deps_bin_dir, "under dart2js the closure stays in the test's configuration")
    return analysistest.end(env)

_WANT = {
    "setting_on": attr.bool(),
    "want": attr.string(values = ["dart2js", "dartdevc"]),
}

_default_test = analysistest.make(_compiler_impl, attrs = _WANT, extra_target_under_test_aspects = [_probe])
_setting_test = analysistest.make(
    _compiler_impl,
    attrs = _WANT,
    config_settings = {_SETTING: "dartdevc"},
    extra_target_under_test_aspects = [_probe],
)
_opt_test = analysistest.make(
    _compiler_impl,
    attrs = _WANT,
    config_settings = {
        _MODE: "opt",
        _SETTING: "dartdevc",
    },
    extra_target_under_test_aspects = [_probe],
)

def _same_configuration_impl(ctx):
    env = analysistest.begin(ctx)
    closure = analysistest.target_under_test(env)[_ClosureInfo]
    asserts.equals(env, closure.own_bin_dir, closure.deps_bin_dir, "a build on web modules configures its libraries once")
    return analysistest.end(env)

_same_configuration_test = analysistest.make(
    _same_configuration_impl,
    config_settings = {_SETTING: "dartdevc"},
    extra_target_under_test_aspects = [_probe],
)

def _refused_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "compiles as web modules, and cannot")
    asserts.expect_failure(env, "web_module_fixture:opaque")
    asserts.expect_failure(env, "`compiler = \"dart2js\"` on the target")
    asserts.expect_failure(env, "--@rules_dart//dart:web_test_compiler=dart2js")
    return analysistest.end(env)

_refused_test = analysistest.make(_refused_impl, expect_failure = True)

def _old_sdk_impl(ctx):
    _, missing = web_module_sdk_parts(struct(
        dart = struct(path = "sdk/bin/dart"),
        tool_files = depset([struct(path = "sdk/" + path) for path in [
            "bin/dartaotruntime",
            "lib/_internal/ddc_platform.dill",
            "lib/dev_compiler/web/dart_stack_trace_mapper.js",
        ]]),
        version = "0.0.0",
    ))
    write_web_modules_spec(ctx, "a:a", depset(), DartWebModuleSdkInfo(
        module_loader = None,
        dart_sdk = None,
        dart_sdk_map = None,
        stack_trace_mapper = None,
        missing = missing,
    ))

_old_sdk = rule(
    implementation = _old_sdk_impl,
    doc = "A program of web modules on a Dart SDK without all the files of dartdevc.",
)

def _old_sdk_refused_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "the Dart SDK 0.0.0 has no bin/snapshots/dartdevc_aot.dart.snapshot and no lib/dev_compiler/ddc/ddc_module_loader.js: web modules cannot run with it")
    asserts.expect_failure(env, "`compiler = \"dart2js\"` on the target")
    return analysistest.end(env)

_old_sdk_refused_test = analysistest.make(_old_sdk_refused_impl, expect_failure = True)

def _spec_impl(ctx):
    env = unittest.begin(ctx)
    lines = []

    def _add_all(items, map_each, **_kw):
        for item in items.to_list():
            line = map_each(item)
            lines.extend(line if type(line) == "list" else [line])

    fake_ctx = struct(
        label = Label("//a:a"),
        actions = struct(
            declare_file = lambda name: struct(short_path = name),
            args = lambda: struct(
                set_param_file_format = lambda *_a: None,
                add = lambda line: lines.append(line),
                add_all = _add_all,
            ),
            write = lambda **_kw: None,
        ),
    )
    sdk = DartWebModuleSdkInfo(
        module_loader = struct(short_path = "loader"),
        dart_sdk = struct(short_path = "sdk"),
        dart_sdk_map = struct(short_path = "map"),
        stack_trace_mapper = struct(short_path = "mapper"),
        missing = None,
    )
    module, shared = struct(short_path = "a.flavour/b"), struct(short_path = "b")
    plain = write_web_modules_spec(fake_ctx, "a:a", depset([module]), sdk)
    asserts.equals(env, "module=a.flavour/b", lines[-1])
    asserts.false(env, shared in plain.files.to_list())
    noted = write_web_modules_spec(fake_ctx, "a:a", depset([module]), sdk, shared_modules = struct(
        pairs = depset([struct(module = module, shared_module = shared)]),
        files = depset([shared]),
    ))
    asserts.equals(env, ["module=a.flavour/b", "noted=a.flavour/b", "shared=b"], lines[-3:])
    asserts.true(env, shared in noted.files.to_list(), "the shared module is in the runfiles")
    return unittest.end(env)

_spec_test = unittest.make(_spec_impl)

def _resolve_impl(ctx):
    env = unittest.begin(ctx)
    for compiler, setting, mode, want in [
        ("auto", "dart2js", "fastbuild", "dart2js"),
        ("auto", "dartdevc", "fastbuild", "dartdevc"),
        ("auto", "dartdevc", "dbg", "dartdevc"),
        ("auto", "dartdevc", "opt", "dart2js"),
        ("dartdevc", "dart2js", "opt", "dartdevc"),
        ("dart2js", "dartdevc", "fastbuild", "dart2js"),
    ]:
        asserts.equals(env, want, resolve_web_test_compiler(compiler, setting, mode), "%s, %s, %s" % (compiler, setting, mode))
    return unittest.end(env)

_resolve_test = unittest.make(_resolve_impl)

def web_test_compiler_test_suite(name):
    """Declares the tests of a browser test's compiler.

    Args:
      name: Name of the suite, and prefix of its targets.
    """
    fake_test_package(
        name = name + "_package",
        testonly = True,
        library = _FIXTURE + "/test_package",
        main = _FIXTURE + ":main.dart",
        tags = ["manual"],
    )
    programs = {
        "auto": ("auto", "/greeter"),
        "dart2js": ("dart2js", "/greeter"),
        "dartdevc": ("dartdevc", "/greeter"),
        "opaque": ("dartdevc", ":opaque"),
    }
    for program, (compiler, library) in programs.items():
        dart_web_test(
            name = "%s_%s" % (name, program),
            compiler = compiler,
            defines = ["greeting=hello"] if program != "auto" else [],
            main = _FIXTURE + ":main.dart",
            tags = ["manual"],
            deps = [
                _FIXTURE + library,
                ":" + name + "_package",
            ],
        )

    # test name: (rule, program, compiler it has to take, whether the setting is on)
    cases = {
        "default": (_default_test, "auto", "dart2js", False),
        "default_attribute": (_default_test, "dartdevc", "dartdevc", False),
        "default_dart2js": (_default_test, "dart2js", "dart2js", False),
        "opt": (_opt_test, "auto", "dart2js", True),
        "opt_attribute": (_opt_test, "dartdevc", "dartdevc", True),
        "setting": (_setting_test, "auto", "dartdevc", True),
        "setting_attribute": (_setting_test, "dart2js", "dart2js", True),
    }
    for case, (test, program, want, setting_on) in cases.items():
        test(
            name = "%s_%s_test" % (name, case),
            setting_on = setting_on,
            target_compatible_with = CHROME_HEADLESS_SHELL_COMPATIBLE,
            target_under_test = ":%s_%s" % (name, program),
            want = want,
        )
    _same_configuration_test(
        name = name + "_same_configuration_test",
        target_compatible_with = CHROME_HEADLESS_SHELL_COMPATIBLE,
        target_under_test = ":" + name + "_auto",
    )
    _refused_test(
        name = name + "_refused_test",
        target_compatible_with = CHROME_HEADLESS_SHELL_COMPATIBLE,
        target_under_test = ":" + name + "_opaque",
    )
    _old_sdk(
        name = name + "_old_sdk",
        tags = ["manual"],
    )
    _old_sdk_refused_test(
        name = name + "_old_sdk_test",
        target_under_test = ":" + name + "_old_sdk",
    )
    _resolve_test(name = name + "_resolve_test")
    _spec_test(name = name + "_spec_test")
    native.test_suite(
        name = name,
        tests = [":%s_%s_test" % (name, case) for case in cases] + [
            ":" + name + "_old_sdk_test",
            ":" + name + "_refused_test",
            ":" + name + "_resolve_test",
            ":" + name + "_spec_test",
            ":" + name + "_same_configuration_test",
        ],
    )
