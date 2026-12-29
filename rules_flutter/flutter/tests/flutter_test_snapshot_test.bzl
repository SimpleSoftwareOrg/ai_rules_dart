"""Unit and analysis tests for `flutter_test` framework snapshots (#793)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:defs.bzl", "flutter_test")
load(
    "//flutter/private:flutter_kernel_module.bzl",
    "FlutterKernelModuleInfo",
    "TEST_SNAPSHOT_FILES",
    "flutter_app_kernel_module_aspect",
    "flutter_kernel_module_aspect",
    "flutter_test_snapshot_command",
)
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_ActionsInfo = provider(
    doc = "Actions collected across a target and its `deps` closure.",
    fields = ["actions"],
)

def _inspect_impl(target, ctx):
    actions = list(target.actions)
    for dep in getattr(ctx.rule.attr, "deps", []):
        if _ActionsInfo in dep:
            actions += dep[_ActionsInfo].actions
    return [_ActionsInfo(actions = actions)]

_untracked_inspect_aspect = aspect(
    implementation = _inspect_impl,
    attr_aspects = ["deps"],
    requires = [flutter_kernel_module_aspect],
    doc = "Collects `flutter_kernel_module_aspect` actions on untracked `flutter_test` closures.",
)

_tracked_module_inspect_aspect = aspect(
    implementation = _inspect_impl,
    attr_aspects = ["deps"],
    requires = [flutter_app_kernel_module_aspect],
    doc = "Collects `flutter_app_kernel_module_aspect` actions on a module target.",
)

_ONE_CORE_RUN = "the action is one gen_snapshot core run: no app-jit step, no --compile_all (#1356, #1358)"

def _snapshot_command_two_files_test_impl(ctx):
    env = unittest.begin(ctx)
    cmd = flutter_test_snapshot_command("two_files")
    asserts.false(env, "app-jit" in cmd or "--compile_all" in cmd, _ONE_CORE_RUN)
    asserts.equals(
        env,
        "\n".join([
            "set -eu",
            'out="$4"',
            'work="$out/_work"',
            'mkdir -p "$work"',
            'cat "$2" "$3" > "$work/all.dill"',
            '"$1" --deterministic --snapshot_kind=core --enable_mirrors=false --enable_asserts ' +
            '--snapshot_data="$out/vm_snapshot_data.bin" --snapshot_text="$out/vm_snapshot_instructions.bin" "$work/all.dill"',
            'rm -rf "$work"',
        ]),
        cmd,
        "two_files (Flutter 3.47 and later): the whole script; 3.47/3.50 gen_snapshot rejects the four-file flags",
    )
    asserts.equals(
        env,
        ("vm_snapshot_data.bin", "vm_snapshot_instructions.bin"),
        TEST_SNAPSHOT_FILES["two_files"],
        "two_files writes the core snapshot's two files, which the runner passes for the isolate flags too",
    )
    return unittest.end(env)

_snapshot_command_two_files_test = unittest.make(_snapshot_command_two_files_test_impl)

def _snapshot_command_four_files_test_impl(ctx):
    env = unittest.begin(ctx)
    cmd = flutter_test_snapshot_command("four_files")
    asserts.false(env, "app-jit" in cmd or "--compile_all" in cmd, _ONE_CORE_RUN)
    asserts.equals(
        env,
        "\n".join([
            "set -eu",
            'out="$4"',
            'work="$out/_work"',
            'mkdir -p "$work"',
            'cat "$2" "$3" > "$work/all.dill"',
            '"$1" --deterministic --snapshot_kind=core --enable_mirrors=false --enable_asserts ' +
            '--vm_snapshot_data="$out/vm_snapshot_data.bin" --vm_snapshot_instructions="$out/vm_snapshot_instructions.bin" ' +
            '--isolate_snapshot_data="$out/isolate_snapshot_data.bin" --isolate_snapshot_instructions="$out/isolate_snapshot_instructions.bin" "$work/all.dill"',
            'rm -rf "$work"',
        ]),
        cmd,
        "four_files (Flutter 3.44): the whole script, the isolate files written straight to the output; 3.44 gen_snapshot rejects --snapshot_data",
    )
    asserts.equals(
        env,
        (
            "vm_snapshot_data.bin",
            "vm_snapshot_instructions.bin",
            "isolate_snapshot_data.bin",
            "isolate_snapshot_instructions.bin",
        ),
        TEST_SNAPSHOT_FILES["four_files"],
        "snapshot output file names match flutter_test_runner's splitCoreSnapshot",
    )
    return unittest.end(env)

_snapshot_command_four_files_test = unittest.make(_snapshot_command_four_files_test_impl)

def _snapshot_command_core_kind_test_impl(ctx):
    env = unittest.begin(ctx)
    for form in TEST_SNAPSHOT_FILES:
        asserts.equals(
            env,
            flutter_test_snapshot_command(form),
            flutter_test_snapshot_command(form, "core"),
            "%s: `core` is the script without a kind" % form,
        )
    return unittest.end(env)

_snapshot_command_core_kind_test = unittest.make(_snapshot_command_core_kind_test_impl)

def _compiled_two_files_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        "\n".join([
            "set -eu",
            'out="$4"',
            'work="$out/_work"',
            'mkdir -p "$work"',
            'cat "$2" "$3" > "$work/all.dill"',
            '"$1" --deterministic --snapshot_kind=core --enable_mirrors=false --enable_asserts ' +
            '--snapshot_data="$out/vm_snapshot_data.bin" --snapshot_text="$out/vm_snapshot_instructions.bin" "$work/all.dill"',
            '"$1" --deterministic --snapshot_kind=app-jit --enable_mirrors=false --enable_asserts --compile_all ' +
            '--load_vm_snapshot_data="$out/vm_snapshot_data.bin" --load_vm_snapshot_instructions="$out/vm_snapshot_instructions.bin" ' +
            '--load_isolate_snapshot_data="$out/vm_snapshot_data.bin" --load_isolate_snapshot_instructions="$out/vm_snapshot_instructions.bin" ' +
            '--snapshot_data="$out/isolate_snapshot_data.bin" --snapshot_text="$out/isolate_snapshot_instructions.bin" "$work/all.dill"',
            'rm -rf "$work"',
        ]),
        flutter_test_snapshot_command("two_files", "compiled"),
        "compiled, two_files: the core run, then app-jit with --compile_all into the isolate files the runner picks up",
    )
    return unittest.end(env)

_compiled_two_files_test = unittest.make(_compiled_two_files_test_impl)

def _compiled_four_files_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        "\n".join([
            "set -eu",
            'out="$4"',
            'work="$out/_work"',
            'mkdir -p "$work"',
            'cat "$2" "$3" > "$work/all.dill"',
            '"$1" --deterministic --snapshot_kind=core --enable_mirrors=false --enable_asserts ' +
            '--vm_snapshot_data="$out/vm_snapshot_data.bin" --vm_snapshot_instructions="$out/vm_snapshot_instructions.bin" ' +
            '--isolate_snapshot_data="$work/core_isolate_data.bin" --isolate_snapshot_instructions="$work/core_isolate_instructions.bin" "$work/all.dill"',
            '"$1" --deterministic --snapshot_kind=app-jit --enable_mirrors=false --enable_asserts --compile_all ' +
            '--load_vm_snapshot_data="$out/vm_snapshot_data.bin" --load_vm_snapshot_instructions="$out/vm_snapshot_instructions.bin" ' +
            '--load_isolate_snapshot_data="$work/core_isolate_data.bin" --load_isolate_snapshot_instructions="$work/core_isolate_instructions.bin" ' +
            '--isolate_snapshot_data="$out/isolate_snapshot_data.bin" --isolate_snapshot_instructions="$out/isolate_snapshot_instructions.bin" "$work/all.dill"',
            'rm -rf "$work"',
        ]),
        flutter_test_snapshot_command("four_files", "compiled"),
        "compiled, four_files (Flutter 3.44): the core run's isolate snapshot feeds app-jit, which writes the runner's",
    )
    return unittest.end(env)

_compiled_four_files_test = unittest.make(_compiled_four_files_test_impl)

def _assert_snapshot_state(ctx, expect_snapshot, expect_tracked = False, check_aspect_actions = True, kind = "compiled"):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    snapshot_actions = [a for a in target[_ActionsInfo].actions if a.mnemonic == "FlutterTestSnapshot"] if check_aspect_actions else []
    runfiles = [f.basename for f in target[DefaultInfo].default_runfiles.files.to_list()]
    run_env = target[RunEnvironmentInfo].environment
    base_group = [f.basename for f in target[OutputGroupInfo].test_base_kernel.to_list()]

    asserts.true(
        env,
        any([name.endswith(".flutter_base.dill") for name in base_group]),
        "test_base_kernel output group always keeps base dill for prebuilt tests: %s" % base_group,
    )

    if expect_snapshot:
        if check_aspect_actions:
            asserts.equals(env, 1, len(snapshot_actions), "expected one FlutterTestSnapshot action, got %d" % len(snapshot_actions))
            scripts = [flutter_test_snapshot_command(form, kind) for form in TEST_SNAPSHOT_FILES]
            for action in snapshot_actions:
                asserts.true(
                    env,
                    len([a for a in action.argv if a in scripts]) == 1,
                    "expected the %s script in one of the pinned forms: %s" % (kind, action.argv),
                )
                asserts.equals(
                    env,
                    kind == "compiled",
                    any(["--compile_all" in a for a in action.argv]),
                    "--compile_all runs for `compiled` alone: %s" % action.argv,
                )
        suffix = (".app_debug.tracked" if expect_tracked else "fake_flutter_test_sdk") + (".compiled" if kind == "compiled" else "") + ".flutter_base_snapshot"
        asserts.true(
            env,
            any([name.endswith(suffix) for name in runfiles]),
            "runfiles must stage %s directory: %s" % (suffix, runfiles),
        )
        asserts.false(
            env,
            any([name.endswith(".flutter_base.dill") for name in runfiles]),
            "runfiles must omit .flutter_base.dill when snapshotted: %s" % runfiles,
        )
        asserts.true(env, "FLUTTER_TEST_SNAPSHOT" in run_env, "FLUTTER_TEST_SNAPSHOT must be set: %s" % run_env)
        asserts.false(env, "FLUTTER_TEST_BASE_DILL" in run_env, "FLUTTER_TEST_BASE_DILL must be omitted: %s" % run_env)
    else:
        if check_aspect_actions:
            asserts.equals(env, [], snapshot_actions, "must not register FlutterTestSnapshot when disabled or on Windows")
        asserts.false(
            env,
            any([name.endswith(".flutter_base_snapshot") for name in runfiles]),
            "runfiles must omit .flutter_base_snapshot when disabled or on Windows: %s" % runfiles,
        )
        asserts.true(
            env,
            any([name.endswith(".flutter_base.dill") for name in runfiles]),
            "runfiles must stage .flutter_base.dill when snapshotting is disabled or on Windows: %s" % runfiles,
        )
        asserts.true(env, "FLUTTER_TEST_BASE_DILL" in run_env, "FLUTTER_TEST_BASE_DILL must be set: %s" % run_env)
        asserts.false(env, "FLUTTER_TEST_SNAPSHOT" in run_env, "FLUTTER_TEST_SNAPSHOT must be omitted: %s" % run_env)

    return analysistest.end(env)

def _snapshot_enabled_impl(ctx):
    return _assert_snapshot_state(ctx, expect_snapshot = True)

def _snapshot_tracked_enabled_impl(ctx):
    return _assert_snapshot_state(ctx, expect_snapshot = True, expect_tracked = True, check_aspect_actions = False)

def _snapshot_core_impl(ctx):
    return _assert_snapshot_state(ctx, expect_snapshot = True, kind = "core")

def _snapshot_disabled_impl(ctx):
    return _assert_snapshot_state(ctx, expect_snapshot = False)

def _snapshot_tracked_disabled_impl(ctx):
    return _assert_snapshot_state(ctx, expect_snapshot = False, check_aspect_actions = False)

def _windows_module_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    snapshot_actions = [a for a in target[_ActionsInfo].actions if a.mnemonic == "FlutterTestSnapshot"]
    asserts.equals(env, [], snapshot_actions, "must not register FlutterTestSnapshot when module target platform is Windows")
    asserts.equals(
        env,
        None,
        getattr(target[FlutterKernelModuleInfo], "test_snapshot", None),
        "FlutterKernelModuleInfo.test_snapshot must be None on Windows",
    )
    return analysistest.end(env)

def _base_link_texts(target):
    """How many source text files the link of the framework base reads."""
    links = [a for a in target[_ActionsInfo].actions if a.mnemonic == "DartKernelLink"]
    return len([f for a in links for f in a.inputs.to_list() if f.basename.endswith(".texts")])

def _tracked_module_sources_impl(ctx):
    env = analysistest.begin(ctx)
    texts = _base_link_texts(analysistest.target_under_test(env))
    asserts.true(env, texts > 0, "//flutter:embed_test_sources puts the source text into the framework base")
    return analysistest.end(env)

def _tracked_module_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, 0, _base_link_texts(target), "the framework base holds no source text")
    snapshot_actions = [a for a in target[_ActionsInfo].actions if a.mnemonic == "FlutterTestSnapshot"]
    asserts.equals(env, 1, len(snapshot_actions), "expected one FlutterTestSnapshot action on tracked module")
    snap = getattr(target[FlutterKernelModuleInfo], "test_snapshot", None)
    asserts.true(env, snap != None, "FlutterKernelModuleInfo.test_snapshot must be set on tracked module")
    asserts.true(
        env,
        snap.basename.endswith(".app_debug.tracked.compiled.flutter_base_snapshot"),
        "tracked snapshot directory must use .app_debug.tracked stem: %s" % snap.basename,
    )
    return analysistest.end(env)

def _make_snapshot_test(impl, config_settings, aspect = _untracked_inspect_aspect, tracked = False):
    return analysistest.make(
        impl,
        attrs = {"tracks_modules": attr.bool(default = True)} if tracked else {},
        config_settings = config_settings,
        extra_target_under_test_aspects = [aspect] if aspect != None else [],
    )

_linux_default_test = _make_snapshot_test(
    _snapshot_enabled_impl,
    {
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:linux_x64"))],
    },
)

_macos_default_test = _make_snapshot_test(
    _snapshot_core_impl,
    {
        "//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64")),
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
    },
)

_windows_module_test = _make_snapshot_test(
    _windows_module_impl,
    {
        "//command_line_option:platforms": str(Label("//flutter/platforms:windows_x64")),
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:windows_x64"))],
    },
)

_windows_compiled_module_test = _make_snapshot_test(
    _windows_module_impl,
    {
        "//command_line_option:platforms": str(Label("//flutter/platforms:windows_x64")),
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:windows_x64"))],
        str(Label("//flutter:test_snapshot_kind")): "compiled",
    },
)

_flag_disabled_test = _make_snapshot_test(
    _snapshot_disabled_impl,
    {
        str(Label("//flutter:test_snapshot")): False,
    },
)

_linux_coverage_test = _make_snapshot_test(
    _snapshot_core_impl,
    {
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:linux_x64"))],
        "//command_line_option:collect_code_coverage": True,
    },
)

_linux_compiled_coverage_test = _make_snapshot_test(
    _snapshot_enabled_impl,
    {
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:linux_x64"))],
        "//command_line_option:collect_code_coverage": True,
        str(Label("//flutter:test_snapshot_kind")): "compiled",
    },
)

_linux_core_test = _make_snapshot_test(
    _snapshot_core_impl,
    {
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:linux_x64"))],
        str(Label("//flutter:test_snapshot_kind")): "core",
    },
)

_macos_coverage_test = _make_snapshot_test(
    _snapshot_core_impl,
    {
        "//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64")),
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:collect_code_coverage": True,
    },
)

_macos_compiled_coverage_test = _make_snapshot_test(
    _snapshot_core_impl,
    {
        "//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64")),
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:collect_code_coverage": True,
        str(Label("//flutter:test_snapshot_kind")): "compiled",
    },
)

_macos_core_test = _make_snapshot_test(
    _snapshot_core_impl,
    {
        "//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64")),
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        str(Label("//flutter:test_snapshot_kind")): "core",
    },
)

_linux_low_memory_test = _make_snapshot_test(
    _snapshot_core_impl,
    {
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:linux_x64"))],
        "//command_line_option:features": ["low_memory_tests"],
    },
)

_linux_compiled_low_memory_test = _make_snapshot_test(
    _snapshot_enabled_impl,
    {
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:linux_x64"))],
        "//command_line_option:features": ["low_memory_tests"],
        str(Label("//flutter:test_snapshot_kind")): "compiled",
    },
)

_macos_low_memory_test = _make_snapshot_test(
    _snapshot_core_impl,
    {
        "//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64")),
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:features": ["low_memory_tests"],
    },
)

_compiled_flag_disabled_test = _make_snapshot_test(
    _snapshot_disabled_impl,
    {
        str(Label("//flutter:test_snapshot")): False,
        str(Label("//flutter:test_snapshot_kind")): "compiled",
    },
)

_linux_tracked_test = _make_snapshot_test(
    _snapshot_tracked_enabled_impl,
    {
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:linux_x64"))],
    },
    aspect = None,
)

_tracked_flag_disabled_test = _make_snapshot_test(
    _snapshot_tracked_disabled_impl,
    {
        str(Label("//flutter:test_snapshot")): False,
    },
    aspect = None,
)

_tracked_module_test = _make_snapshot_test(
    _tracked_module_impl,
    {
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:linux_x64"))],
        str(Label("//flutter/private/settings:debug_modules")): True,
    },
    aspect = _tracked_module_inspect_aspect,
    tracked = True,
)

_tracked_module_sources_test = _make_snapshot_test(
    _tracked_module_sources_impl,
    {
        str(Label("//flutter:embed_test_sources")): True,
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:linux_x64"))],
        str(Label("//flutter/private/settings:debug_modules")): True,
    },
    aspect = _tracked_module_inspect_aspect,
    tracked = True,
)

def flutter_test_snapshot_test_suite(name):
    """Declares unit and analysis tests for `flutter_test` framework snapshots.

    Args:
      name: The test_suite target name.
    """
    flutter_test(
        name = "_snapshot_fixture_test",
        package_name = "snapshot_fixture",
        main = "lib/language_version_main.dart",
        tags = ["manual"],
        track_widget_creation = False,
        deps = ["//flutter/tests/modular_api_sdk_fixture:fake_flutter_test_sdk"],
    )
    flutter_test(
        name = "_snapshot_tracked_fixture_test",
        package_name = "snapshot_tracked_fixture",
        main = "lib/language_version_main.dart",
        tags = ["manual"],
        track_widget_creation = True,
        deps = ["//flutter/tests/modular_api_sdk_fixture:fake_flutter_test_sdk"],
    )

    unit_suite = name + "_unit"
    small_unittest_suite(
        unit_suite,
        _snapshot_command_two_files_test,
        _snapshot_command_four_files_test,
        _snapshot_command_core_kind_test,
        _compiled_two_files_test,
        _compiled_four_files_test,
    )

    _linux_default_test(
        name = name + "_linux_default",
        size = "small",
        target_under_test = ":_snapshot_fixture_test",
    )
    _macos_default_test(
        name = name + "_macos_default",
        size = "small",
        target_under_test = ":_snapshot_fixture_test",
    )
    _linux_low_memory_test(
        name = name + "_linux_low_memory",
        size = "small",
        target_under_test = ":_snapshot_fixture_test",
    )
    _linux_compiled_low_memory_test(
        name = name + "_linux_compiled_low_memory",
        size = "small",
        target_under_test = ":_snapshot_fixture_test",
    )
    _macos_low_memory_test(
        name = name + "_macos_low_memory",
        size = "small",
        target_under_test = ":_snapshot_fixture_test",
    )
    _windows_module_test(
        name = name + "_windows_module",
        size = "small",
        target_under_test = "//flutter/tests/modular_api_sdk_fixture:fake_flutter_test_sdk",
    )
    _windows_compiled_module_test(
        name = name + "_windows_compiled_module",
        size = "small",
        target_under_test = "//flutter/tests/modular_api_sdk_fixture:fake_flutter_test_sdk",
    )
    _flag_disabled_test(
        name = name + "_flag_disabled",
        size = "small",
        target_under_test = ":_snapshot_fixture_test",
    )
    _linux_coverage_test(
        name = name + "_linux_coverage",
        size = "small",
        target_under_test = ":_snapshot_fixture_test",
    )
    _linux_compiled_coverage_test(
        name = name + "_linux_compiled_coverage",
        size = "small",
        target_under_test = ":_snapshot_fixture_test",
    )
    _linux_core_test(
        name = name + "_linux_core",
        size = "small",
        target_under_test = ":_snapshot_fixture_test",
    )
    _macos_coverage_test(
        name = name + "_macos_coverage",
        size = "small",
        target_under_test = ":_snapshot_fixture_test",
    )
    _macos_compiled_coverage_test(
        name = name + "_macos_compiled_coverage",
        size = "small",
        target_under_test = ":_snapshot_fixture_test",
    )
    _macos_core_test(
        name = name + "_macos_core",
        size = "small",
        target_under_test = ":_snapshot_fixture_test",
    )
    _compiled_flag_disabled_test(
        name = name + "_compiled_flag_disabled",
        size = "small",
        target_under_test = ":_snapshot_fixture_test",
    )
    _linux_tracked_test(
        name = name + "_linux_tracked",
        size = "small",
        target_under_test = ":_snapshot_tracked_fixture_test",
    )
    _tracked_flag_disabled_test(
        name = name + "_tracked_flag_disabled",
        size = "small",
        target_under_test = ":_snapshot_tracked_fixture_test",
    )
    _tracked_module_test(
        name = name + "_tracked_module",
        size = "small",
        target_under_test = "//flutter/tests/modular_api_sdk_fixture:fake_flutter_test_sdk",
    )
    _tracked_module_sources_test(
        name = name + "_tracked_module_sources",
        size = "small",
        target_under_test = "//flutter/tests/modular_api_sdk_fixture:fake_flutter_test_sdk",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + unit_suite,
            ":" + name + "_linux_default",
            ":" + name + "_macos_default",
            ":" + name + "_linux_low_memory",
            ":" + name + "_linux_compiled_low_memory",
            ":" + name + "_macos_low_memory",
            ":" + name + "_windows_module",
            ":" + name + "_windows_compiled_module",
            ":" + name + "_flag_disabled",
            ":" + name + "_linux_coverage",
            ":" + name + "_linux_compiled_coverage",
            ":" + name + "_linux_core",
            ":" + name + "_macos_coverage",
            ":" + name + "_macos_compiled_coverage",
            ":" + name + "_macos_core",
            ":" + name + "_compiled_flag_disabled",
            ":" + name + "_linux_tracked",
            ":" + name + "_tracked_flag_disabled",
            ":" + name + "_tracked_module",
            ":" + name + "_tracked_module_sources",
        ],
    )
