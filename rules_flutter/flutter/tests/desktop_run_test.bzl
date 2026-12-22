"""Analysis tests for desktop `bazel run` launcher generation."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//flutter/private:desktop_launcher.bzl", "DESKTOP_LAUNCHER_ATTRS", "create_desktop_launcher")

visibility(["//flutter/tests/..."])

def _mock_desktop_bundle_impl(ctx):
    app_name = ctx.attr.app_name or ctx.label.name
    bundle_dir = ctx.actions.declare_directory(ctx.label.name + "/" + app_name)
    ctx.actions.run_shell(
        outputs = [bundle_dir],
        command = "mkdir -p \"$1\"",
        arguments = [bundle_dir.path],
        toolchain = None,
    )
    launcher_info = create_desktop_launcher(
        ctx,
        bundle_dir,
        app_name,
        ctx.attr.target_os,
        exec_is_windows = ctx.attr.exec_is_windows,
    )
    return [DefaultInfo(
        files = depset([bundle_dir]),
        executable = launcher_info.executable,
        runfiles = launcher_info.runfiles,
    )]

_mock_desktop_bundle = rule(
    implementation = _mock_desktop_bundle_impl,
    executable = True,
    attrs = dict(
        {
            "app_name": attr.string(),
            "exec_is_windows": attr.bool(mandatory = True),
            "target_os": attr.string(mandatory = True),
        },
        **DESKTOP_LAUNCHER_ATTRS
    ),
)

def _launcher_provider_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    expected_bundle = "%s/%s/%s" % (
        target.label.package,
        target.label.name,
        ctx.attr.expected_app_name,
    )
    files = target[DefaultInfo].files.to_list()
    asserts.equals(env, [expected_bundle], [f.short_path for f in files])

    executable = target[DefaultInfo].files_to_run.executable
    asserts.true(env, executable != None, "expected DefaultInfo.files_to_run.executable")
    if executable != None:
        asserts.equals(
            env,
            target.label.name + ctx.attr.expected_suffix,
            executable.basename,
        )

    expected_launcher = "%s/%s%s" % (
        target.label.package,
        target.label.name,
        ctx.attr.expected_suffix,
    )
    runfiles = target[DefaultInfo].default_runfiles.files.to_list()
    asserts.equals(
        env,
        sorted([expected_bundle, expected_launcher]),
        sorted([f.short_path for f in runfiles]),
    )

    return analysistest.end(env)

_launcher_provider_test = analysistest.make(
    _launcher_provider_test_impl,
    attrs = {
        "expected_app_name": attr.string(mandatory = True),
        "expected_suffix": attr.string(mandatory = True),
    },
)

def _sdk_launcher_test_impl(ctx):
    env = analysistest.begin(ctx)
    executable = analysistest.target_under_test(env)[DefaultInfo].files_to_run.executable
    asserts.equals(env, "dart.bat", executable.basename)
    contents = [
        a.content
        for a in analysistest.target_actions(env)
        if executable in a.outputs.to_list()
    ]
    asserts.equals(env, 1, len(contents), "expected one launcher action")
    asserts.equals(env, contents[0].count("\n"), contents[0].count("\r\n"), "every line of the .bat ends with CRLF")
    for want in [
        '"%RUNFILES_MANIFEST_FILE%"',
        '"%SELF%.runfiles_manifest"',
        '"%SELF%.runfiles\\MANIFEST"',
        '"%SELF%.runfiles"',
        "goto :missing",
        "exit /b %ERRORLEVEL%",
    ]:
        asserts.true(env, want in contents[0], "the .bat lacks: " + want)
    return analysistest.end(env)

_sdk_launcher_test = analysistest.make(
    _sdk_launcher_test_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label("//flutter/platforms:windows_x64")),
    },
)

def _define_case(name, target_os, exec_is_windows, app_name):
    fixture = name + "_fixture"
    _mock_desktop_bundle(
        name = fixture,
        app_name = app_name,
        target_os = target_os,
        exec_is_windows = exec_is_windows,
        tags = ["manual"],
    )
    _launcher_provider_test(
        name = name,
        size = "small",
        target_under_test = ":" + fixture,
        expected_app_name = app_name,
        expected_suffix = ".bat" if exec_is_windows else ".sh",
    )

def desktop_run_test_suite(name):
    """Declares analysis tests covering `.sh` and `.bat` desktop launchers.

    Args:
        name: The test suite name.
    """
    cases = [
        ("linux_on_posix", "linux", False, "My Desktop App"),
        ("linux_on_windows", "linux", True, "My Desktop App"),
        ("windows_on_posix", "windows", False, "Windows App"),
        ("windows_on_windows", "windows", True, "Windows App"),
    ]
    test_names = []
    for suffix, target_os, exec_is_windows, app_name in cases:
        test_name = "%s_%s" % (name, suffix)
        _define_case(test_name, target_os, exec_is_windows, app_name)
        test_names.append(":" + test_name)

    _sdk_launcher_test(
        name = name + "_sdk_launcher",
        size = "small",
        target_under_test = "//dart",
    )
    test_names.append(":" + name + "_sdk_launcher")

    native.test_suite(
        name = name,
        tests = test_names,
    )
