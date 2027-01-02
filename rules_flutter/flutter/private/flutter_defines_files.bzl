"""Dart environment defines of Flutter targets: defines files, `dart_defines`, and defines as configuration.

A debug build compiles Dart as kernel modules. So that a target with its own
environment (its `defines`, its flavor, its `dart_defines` file) stays modular,
that environment is configuration: the edge its modules compile on (`deps`; an
application's `module_deps`) writes it into the private rules_dart settings
`executable_dart_defines` and `executable_dart_defines_file`, every module of
the closure compiles with it, and the target's entry module compiles with the
same one. Two targets with equal settings share every module. The global
`//flutter:extra_dart_defines` flag is never written; modules take it after the
target's own environment, as the whole-program compile does.

The environment cannot leave the modules' configuration: a library's constants
read it (`package:flutter`'s `appFlavor` reads the flavor), and the front end
evaluates them where the library compiles, so two flavours' `flutter` modules
differ. An application keeps it off everything else: its `deps` edge, which
carries native code, plugins, assets and the layering check, has no
environment, so every flavour shares that graph.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")

# buildifier: disable=bzl-visibility
load(
    "@rules_dart//dart/internal:utils.bzl",
    "DartDefinesInfo",
    "EXECUTABLE_DEFINES_FILE_SETTING",
    "EXECUTABLE_DEFINES_SETTING",
    "HOOK_LINKING_SETTING",
    "canonical_dart_defines",
    "executable_dart_defines",
    "executable_defines_settings",
)
load("//flutter/private:build_mode.bzl", "IOS_MULTI_CPUS", "IOS_MULTI_CPUS_REPLACED", "build_mode", "ios_multi_cpus_of_tests")
load("//flutter/private:validation.bzl", "merge_dart_defines_with_flavor", "validate_dart_defines")

visibility(["//flutter/..."])

DEFINES_FILES_DOC = (
    "Files of Dart environment defines in `.json` or `.env` format. " +
    "A `.json` file must define a top-level JSON object whose values are " +
    "strings, numbers, or booleans. A `.env` file defines one `KEY=VALUE` " +
    "per line. Defines are parsed in an action and emitted as a flagfile, " +
    "so the file content never reaches the compiler command line. " +
    "Precedence (lowest to highest): `defines_files` in list order, then " +
    "`defines`, then `//flutter:extra_dart_defines`. Keys defined in " +
    "`defines` or `extra_dart_defines` override matching keys from these " +
    "files."
)

DEFINES_FILES_ATTR = attr.label_list(
    allow_files = [".json", ".env"],
    doc = DEFINES_FILES_DOC,
)

DEFINE_FLAGFILES_DOC = (
    "Files of Dart environment defines, one already-spelled " +
    "`-Dname=value` argument per line. Each file is passed to the " +
    "kernel compile as `@<file>` and declared as an action input, so " +
    "its values stay out of the action command line and `bazel " +
    "aquery` while a change to its content changes the action key. " +
    "Unset, every action is unchanged."
)

DEFINE_FLAGFILES_ATTR = attr.label_list(
    doc = DEFINE_FLAGFILES_DOC,
    allow_files = True,
)

DEFINES_FILES_TOOL_ATTR = attr.label(
    doc = "Tool that parses defines_files and generates a kernel flagfile.",
    default = Label("@rules_flutter_tools//:defines_files"),
    executable = True,
    cfg = "exec",
)

DEFAULT_FLAVOR_ATTR = attr.string(
    default = "",
    doc = "The `default-flavor` of the application's `pubspec.yaml`. It applies " +
          "only when `flavor` is unset, and then the application behaves exactly " +
          "as if `flavor` were this value; an explicit `flavor` always wins. The " +
          "`flutter_application` macro sets it from the " +
          "pubspec in a project of a `flutter.pub` lock whose `pubspec` is the " +
          "package's own, and fail on another value; `\"\"` written out there " +
          "builds without a flavor.",
)

# The defines-file attributes of a rule that compiles whole-program only (the
# Android integration-test app). `flutter_application` takes `dart_defines`
# instead; its macro turns `defines_files` and `define_flagfiles` into one.
DEFINES_FILES_APPLICATION_ATTRS = {
    "defines_files": DEFINES_FILES_ATTR,
    "define_flagfiles": DEFINE_FLAGFILES_ATTR,
    "_defines_files_tool": DEFINES_FILES_TOOL_ATTR,
    "default_flavor": DEFAULT_FLAVOR_ATTR,
}

DART_DEFINES_DOC = (
    "A `dart_defines` target: Dart environment defines from files and values, " +
    "parsed once per configuration. Precedence (lowest to highest): its " +
    "defines, then `defines`, then the flavor, then " +
    "`//flutter:extra_dart_defines`. In a debug build every dependency module " +
    "compiles with it, so applications naming the same target (with equal " +
    "`defines` and flavor) share their modules. `flutter_application`'s " +
    "`defines_files` and `define_flagfiles` arguments are a spelling of it."
)

EXTRA_DART_DEFINES_ATTR = {
    "_extra_dart_defines": attr.label(
        doc = "The //flutter:extra_dart_defines build setting, appended after the target's own `defines`.",
        default = Label("//flutter:extra_dart_defines"),
    ),
}

def effective_flavor(ctx):
    """The flavor an application builds with: `flavor`, else `default_flavor`.

    A web bundle has `default_flavor` only (`flutter build web` takes no
    `--flavor`, but builds the pubspec's `default-flavor`).

    Args:
        ctx: Rule context; either attribute may be undeclared.

    Returns:
        The flavor string (`""` when neither is set), or None when the rule
        declares no `flavor` attribute and its `default_flavor` (if any) is
        empty: such a rule's defines are not checked against a flavor.
    """
    if not hasattr(ctx.attr, "flavor"):
        return getattr(ctx.attr, "default_flavor", "") or None
    default_flavor = ctx.attr.default_flavor if hasattr(ctx.attr, "default_flavor") else ""
    return ctx.attr.flavor or default_flavor

def merge_dart_defines(ctx):
    """Merge a target's `defines` attr with the extra_dart_defines flag and flavor.

    Flag values come after attr values, so on a duplicated key the command
    line wins (the compilers take the last -D). The flag validates its own
    value in its rule impl; only the attr is validated here.

    Args:
        ctx: Rule context with `defines` and `_extra_dart_defines` attrs.

    Returns:
        The merged list of KEY=VALUE define strings.
    """
    return merge_dart_defines_with_flavor(
        ctx.label,
        ctx.attr.defines,
        ctx.attr._extra_dart_defines[BuildSettingInfo].value,
        effective_flavor(ctx),
    )

def collect_define_flagfiles(ctx, user_defines):
    """Collects user define_flagfiles and prepends a generated flagfile if defines_files is set.

    Args:
        ctx: The rule context.
        user_defines: List of user defines (KEY=VALUE strings) to exclude from
            the generated flagfile when overridden by higher-precedence defines.

    Returns:
        List of File objects representing the define flagfiles to pass to the kernel compile.
    """
    user_flagfiles = getattr(ctx.files, "define_flagfiles", [])
    if not hasattr(ctx.files, "defines_files"):
        return user_flagfiles
    defines_files = ctx.files.defines_files
    if not defines_files:
        return user_flagfiles

    output = ctx.actions.declare_file(ctx.label.name + "_defines_files.defines")
    args = ctx.actions.args()
    args.add("--output", output)
    for define in user_defines:
        args.add("--exclude-define", define)
    args.add_all(defines_files)

    ctx.actions.run(
        executable = ctx.executable._defines_files_tool,
        arguments = [args],
        inputs = defines_files,
        outputs = [output],
        mnemonic = "FlutterDefinesFiles",
        progress_message = "Generating Dart defines flagfile %s" % output.short_path,
        toolchain = None,
    )
    return [output] + user_flagfiles

def _dart_defines_impl(ctx):
    validate_dart_defines(ctx.attr.values, "the `values` attribute of %s" % ctx.label)
    output = ctx.actions.declare_file(ctx.label.name + ".dart_defines")
    if not ctx.files.srcs and not ctx.files.flagfiles:
        ctx.actions.write(output, "".join(["-D%s\n" % v for v in ctx.attr.values]))
        return [DefaultInfo(files = depset([output])), DartDefinesInfo(flagfile = output)]
    args = ctx.actions.args()
    args.add("--output", output)
    args.add_all(ctx.files.flagfiles, before_each = "--flagfile")
    args.add_all(ctx.attr.values, before_each = "--define")
    args.add_all(ctx.files.srcs)
    ctx.actions.run(
        executable = ctx.executable._tool,
        arguments = [args],
        inputs = ctx.files.srcs + ctx.files.flagfiles,
        outputs = [output],
        mnemonic = "FlutterDartDefines",
        progress_message = "Collecting Dart defines %{label}",
        toolchain = None,
    )
    return [DefaultInfo(files = depset([output])), DartDefinesInfo(flagfile = output)]

dart_defines = rule(
    implementation = _dart_defines_impl,
    attrs = {
        "srcs": attr.label_list(
            allow_files = [".json", ".env"],
            doc = "Files of Dart environment defines in `.json` or `.env` format. A `.json` file defines a " +
                  "top-level JSON object whose values are strings, numbers, or booleans; a `.env` file defines " +
                  "one `KEY=VALUE` per line. A key may appear in only one of `srcs` and `flagfiles`.",
        ),
        "flagfiles": attr.label_list(
            allow_files = True,
            doc = "Files of already-spelled `-DKEY=VALUE` lines, one per line.",
        ),
        "values": attr.string_list(
            doc = "`KEY=VALUE` defines, applied after `srcs` and `flagfiles`, so a key here wins.",
        ),
        "_tool": DEFINES_FILES_TOOL_ATTR,
    },
    doc = "Dart environment defines from files and values, written as one `-DKEY=VALUE` line each. Name it " +
          "in `flutter_application.dart_defines`; applications naming the same target share their debug modules.",
)

# Defines as configuration.

# lint-allow: flutter-build-mode read by `_is_debug` alone
_MODE = "//command_line_option:compilation_mode"
_FASTBUILD_MODE = str(Label("//flutter:fastbuild_mode"))
_DEBUG_MODULES = str(Label("//flutter/private/settings:debug_modules"))
_SETTINGS = [EXECUTABLE_DEFINES_SETTING, EXECUTABLE_DEFINES_FILE_SETTING]

def _is_debug(settings):
    return build_mode(str(settings[_MODE]), fastbuild_mode = settings[_FASTBUILD_MODE]) == "debug"

def own_dart_env(defines, flavor):
    """A target's own environment as its `deps` configuration carries it.

    Args:
        defines: The target's `defines`.
        flavor: The effective flavor, `""` when none.

    Returns:
        The defines, then the flavor define, one per key (the last one written
        wins, as with `-D`), sorted by key.
    """
    env = list(defines)
    if flavor:
        env.append("FLUTTER_APP_FLAVOR=" + flavor)
    return canonical_dart_defines(env)

def _attr_flavor(attr):
    return getattr(attr, "flavor", "") or getattr(attr, "default_flavor", "")

def _target_settings(attr):
    dart_defines = getattr(attr, "dart_defines", None)
    return executable_defines_settings(own_dart_env(attr.defines, _attr_flavor(attr)), dart_defines)

def _debug_defines_impl(settings, attr):
    if _is_debug(settings):
        return _target_settings(attr)
    return executable_defines_settings()

# `flutter_kernel_target`: modular in a debug build.
debug_defines_transition = transition(
    implementation = _debug_defines_impl,
    inputs = [_MODE, _FASTBUILD_MODE],
    outputs = _SETTINGS,
)

def _debug_modules_impl(settings, attr):
    return _debug_defines_impl(settings, attr) | {_DEBUG_MODULES: _is_debug(settings)}

# The Linux `flutter_integration_test`: modular in a debug build. Its `deps` carry the module aspect of an
# application, which compiles modules wherever `debug_modules` is on.
debug_modules_transition = transition(
    implementation = _debug_modules_impl,
    inputs = [_MODE, _FASTBUILD_MODE],
    outputs = _SETTINGS + [_DEBUG_MODULES],
)

# The Apple platforms whose debug modules are one: the Dart graph of an iOS, an iOS simulator and a macOS app
# compiles to the same kernel bytes (the kernel names no OS or CPU, the `flutter` target has the same `dart:`
# libraries on each, and every platform's plugin implementations are in the graph on each).
_PLATFORMS = "//command_line_option:platforms"
_DYNAMIC_MODE = "//command_line_option:dynamic_mode"
_APPLE_PLATFORM_OPTIONS = {
    "//command_line_option:cpu": None,
    "//command_line_option:apple_platform_type": "macos",
    "//command_line_option:apple_split_cpu": "",
    "//command_line_option:ios_minimum_os": None,
    "//command_line_option:macos_minimum_os": None,
    "//command_line_option:minimum_os_version": None,
}

# What no debug module reads and an edge above may have set: `dart_test` turns `vm_product` off for its own modules,
# and an app with a pinned model turns `plugins_from_model` on.
_PLUGINS_FROM_MODEL = str(Label("//flutter/private/settings:plugins_from_model"))
_UNREAD_BY_MODULES = {
    str(Label("@rules_dart//dart/private:vm_product")): True,
    _PLUGINS_FROM_MODEL: False,
}

_HOST_PLATFORM = "//command_line_option:host_platform"
_HOST_CPU = "//command_line_option:host_cpu"

# The Android ABIs' platforms: a debug kernel names no ABI either, so the three ABIs of a split APK share every module.
_ANDROID_PLATFORMS = [Label("//flutter/platforms:" + n) for n in ("android_arm", "android_arm64", "android_x64")]

def _is_apple_platform(settings):
    platforms = settings[_PLATFORMS]
    if len(platforms) != 1:
        return False
    p = platforms[0]
    return p.repo_name.startswith("apple_support") and p.package == "platforms" and p.name.startswith(("ios", "macos"))

def _is_android_platform(settings):
    platforms = settings[_PLATFORMS]
    if len(platforms) != 1:
        return False
    return platforms[0] in _ANDROID_PLATFORMS

def _platform_unchanged(settings):
    return {_PLATFORMS: settings[_PLATFORMS], _DYNAMIC_MODE: settings[_DYNAMIC_MODE]} | {k: settings[k] for k in _APPLE_PLATFORM_OPTIONS}

def _module_platform(settings):
    """The platform options of the module graph: the host platform for every Apple and Android platform, else unchanged."""
    if _is_android_platform(settings):
        # `flutter_android_bundle` pins `dynamic_mode = "off"` for native libs; reset it so modules share with host desktop builds.
        return _platform_unchanged(settings) | {_PLATFORMS: [settings[_HOST_PLATFORM]], _DYNAMIC_MODE: "default"}
    if not _is_apple_platform(settings):
        return _platform_unchanged(settings)
    neutral = {_PLATFORMS: [settings[_HOST_PLATFORM]], _DYNAMIC_MODE: settings[_DYNAMIC_MODE]} | _APPLE_PLATFORM_OPTIONS
    neutral["//command_line_option:cpu"] = settings[_HOST_CPU]
    return neutral

_SHARE = str(Label("//flutter:share_flavour_modules"))
_SHARE_PLATFORM = str(Label("//flutter:share_platform_modules"))

# The one mode debug modules compile in, for applications and tests, whatever `-c` the command line has: that of a
# plain `bazel test`, so that there a test's closure is configured once and the app takes the test's modules. It cannot
# follow the command line: an application that a rule of ours builds with `-c dbg` (an Android variant, the simulator
# app) would have to carry the command line's `-c` down to this edge, and its native code would be built again at every
# change of it. A module's bytes do not depend on the mode, its output path does. Where a `select()` of a library names
# it, the library compiles for another branch than its assets and native code: `check_module_branches` warns of it.
# A profile or release application compiles no module, and turns `debug_modules` off on both of its edges.
_MODULE_CONFIGURATION = _UNREAD_BY_MODULES | {_MODE: "fastbuild", _DEBUG_MODULES: True}

# The edges do not empty `ios_multi_cpus` in every build. Bazel names an output folder by the options that differ from
# the command line's: with `--ios_multi_cpus=arm64`, for a device, the modules would have a folder that no plain
# `bazel test` has. Only what the simulator app's rule set goes.
_IOS_CPUS = [IOS_MULTI_CPUS, IOS_MULTI_CPUS_REPLACED]

_APP_MODULE_OPTIONS = _SETTINGS + [_PLATFORMS, _DYNAMIC_MODE, _DEBUG_MODULES, HOOK_LINKING_SETTING, _MODE] + _IOS_CPUS + _APPLE_PLATFORM_OPTIONS.keys() + _UNREAD_BY_MODULES.keys()

def _no_modules(settings):
    return {_DEBUG_MODULES: _is_debug(settings), HOOK_LINKING_SETTING: not _is_debug(settings)}

def _app_modules_impl(settings, attr):
    own = _platform_unchanged(settings) | {k: settings[k] for k in [_MODE] + _IOS_CPUS}
    if not _is_debug(settings):
        return executable_defines_settings() | own | {k: settings[k] for k in _UNREAD_BY_MODULES} | _no_modules(settings)
    base = executable_defines_settings() if settings[_SHARE] else _target_settings(attr)
    if settings[_SHARE_PLATFORM]:
        own = _module_platform(settings) | ios_multi_cpus_of_tests(settings)
        return base | own | _MODULE_CONFIGURATION | {HOOK_LINKING_SETTING: False}
    return base | _MODULE_CONFIGURATION | own | {HOOK_LINKING_SETTING: False}

# `flutter_application.module_deps`: the edge its debug modules compile on. In a debug build the modules compile
# without the app's defines, flavor and `dart_defines`, so every flavour and `flutter_test` shares them, and the app
# fixes each up for its own (`flavour_module_kernels`); with
# `//flutter:share_flavour_modules` false they are the configuration of the closure, and every module compiles with
# them. An Apple app's platform is replaced by the host platform, so the iOS, iOS simulator and macOS apps share
# every module; an Android app's platform likewise, and its `dynamic_mode = "off"` is reset to `"default"`, so the
# split APKs' three ABIs share modules with each other and with host desktop builds. The edge analyses the plugins'
# native libraries for the host, as a test's `deps` do, and builds none of them: on a Mac a macOS side that cannot be
# built must therefore not fail its analysis (`flutter_apple_plugin_refused`, `macos_without_xcode`). In profile and
# release no module compiles, and the edge keeps the configuration of `deps`. With `//flutter:share_platform_modules`
# false an app's modules keep its own platform and mode: what a `select()` on them needs, which
# `check_module_branches` warns of otherwise.
app_modules_transition = transition(
    implementation = _app_modules_impl,
    inputs = [_FASTBUILD_MODE, _PLATFORMS, _DYNAMIC_MODE, _HOST_PLATFORM, _HOST_CPU, _SHARE, _SHARE_PLATFORM, _MODE] + _IOS_CPUS + _APPLE_PLATFORM_OPTIONS.keys() + _UNREAD_BY_MODULES.keys(),
    outputs = _APP_MODULE_OPTIONS,
)

# What a debug web application compiles with (`flutter_web_bundle.debug_compiler`, `//flutter:web_debug_compiler`).
WEB_DEBUG_COMPILERS = ["auto", "same", "dartdevc"]
_WEB_DEBUG_COMPILER = str(Label("//flutter:web_debug_compiler"))
WEB_DEBUG_COMPILER_ATTR = attr.label(
    doc = "The //flutter:web_debug_compiler build setting: what a debug web application with `debug_compiler = \"auto\"` compiles with.",
    default = Label("//flutter:web_debug_compiler"),
    providers = [BuildSettingInfo],
)

def web_debug_compiler(attribute, setting):
    """What a web application's debug build compiles with.

    Args:
        attribute: The application's `debug_compiler`.
        setting: The value of `//flutter:web_debug_compiler`.

    Returns:
        `"same"` (the compiler that its `compiler` names) or `"dartdevc"` (a module per library).
    """
    return setting if attribute == "auto" else attribute

def _web_modules_impl(settings, attr):
    compiler = web_debug_compiler(getattr(attr, "debug_compiler", "dartdevc"), settings[_WEB_DEBUG_COMPILER])
    unchanged = {k: settings[k] for k in _WEB_MODULE_OPTIONS}
    if compiler != "dartdevc":
        return {} if compiler == settings[_WEB_DEBUG_COMPILER] else unchanged | {_WEB_DEBUG_COMPILER: compiler}
    if _is_debug(settings) and not getattr(attr, "profile", False):
        return _app_modules_impl(settings, attr) | {_WEB_DEBUG_COMPILER: compiler}
    return unchanged | {_DEBUG_MODULES: False}

_WEB_MODULE_OPTIONS = _APP_MODULE_OPTIONS + [_WEB_DEBUG_COMPILER]

# `flutter_web_bundle.module_deps`: the edge its debug modules compile on, as an application's do. What the target
# compiles with becomes the setting below it, which is all the modules' aspect reads: a target that says `dartdevc`
# and one that follows the setting then have one set of modules in one build, not two that write the same files. A
# target that compiles none keeps the configuration of `deps`, so that its closure is analysed once. A rule without
# the two attributes, `flutter_web_test`, has modules alone.
web_modules_transition = transition(
    implementation = _web_modules_impl,
    inputs = [_FASTBUILD_MODE, _HOST_PLATFORM, _HOST_CPU, _SHARE, _SHARE_PLATFORM] + _WEB_MODULE_OPTIONS,
    outputs = _WEB_MODULE_OPTIONS,
)

def _test_modules_impl(settings, attr):
    own = _target_settings(attr)
    if getattr(attr, "module_deps_apart", False):
        return own | {k: settings[k] for k in _TEST_MODULE_OPTIONS}
    return own | _module_platform(settings) | _MODULE_CONFIGURATION

def _apart_modules_impl(settings, _attr):
    if not settings[_TESTS_TRACK]:
        return {}
    return _module_platform(settings) | _MODULE_CONFIGURATION

_TESTS_TRACK = str(Label("//flutter:test_track_widget_creation"))
_TEST_MODULE_OPTIONS = [_MODE, _PLATFORMS, _DYNAMIC_MODE, _DEBUG_MODULES] + _APPLE_PLATFORM_OPTIONS.keys() + _UNREAD_BY_MODULES.keys()
_TEST_MODULE_INPUTS = [_PLATFORMS, _DYNAMIC_MODE, _HOST_PLATFORM, _HOST_CPU] + _APPLE_PLATFORM_OPTIONS.keys()

# `flutter_test.module_deps`, set only on a tracked test: the configuration of a debug application's modules, with
# the test's own `defines`, so the test's modules are the application's.
test_modules_transition = transition(
    implementation = _test_modules_impl,
    inputs = _TEST_MODULE_INPUTS + [_MODE, _DEBUG_MODULES] + _UNREAD_BY_MODULES.keys(),
    outputs = _SETTINGS + _TEST_MODULE_OPTIONS,
)

# `flutter_test_deps.deps`, where a test that says nothing of `track_widget_creation` has a `select()` in its `deps`.
# That `select()` follows the test, as it does in every other test: so the edge from the test to this target
# (`test_modules_transition` with `module_deps_apart`) sets the `defines` alone, and this one the rest.
apart_modules_transition = transition(
    implementation = _apart_modules_impl,
    inputs = _TEST_MODULE_INPUTS + [_TESTS_TRACK],
    outputs = _TEST_MODULE_OPTIONS,
)

SHARE_FLAVOUR_MODULES_ATTRS = {
    "_share_flavour_modules": attr.label(
        doc = "The //flutter:share_flavour_modules build setting: whether `module_deps` compiles without the app's environment.",
        default = Label("//flutter:share_flavour_modules"),
        providers = [BuildSettingInfo],
    ),
}

def fixes_up_flavour(ctx):
    """Whether an application fixes its shared debug modules up for its environment (`flavour_module_kernels`).

    Its `module_deps` compile without its defines, flavor and `dart_defines` (`app_modules_transition`); an
    application that has any fixes the modules up, one with none uses them as they are.

    Args:
        ctx: The rule context.

    Returns:
        A bool.
    """
    if not hasattr(ctx.attr, "module_deps") or not hasattr(ctx.attr, "_share_flavour_modules"):
        return False
    if not ctx.attr._share_flavour_modules[BuildSettingInfo].value:
        return False
    dart_defines = getattr(ctx.attr, "dart_defines", None)
    if type(dart_defines) == "list":
        dart_defines = dart_defines[0] if dart_defines else None
    return bool(own_dart_env(ctx.attr.defines, effective_flavor(ctx) or "")) or dart_defines != None

def _no_defines_impl(settings, _attr):
    return executable_defines_settings() | _no_modules(settings)

# `flutter_application.deps`: everything but the debug modules (native code, plugins, assets, the layering
# check), which reads no Dart environment, so every flavour of an app shares it.
app_deps_transition = transition(
    implementation = _no_defines_impl,
    inputs = [_MODE, _FASTBUILD_MODE],
    outputs = _SETTINGS + [HOOK_LINKING_SETTING, _DEBUG_MODULES],
)

def _defines_impl(_settings, attr):
    return _target_settings(attr)

# `flutter_test` and custom modular kernels: always modular.
defines_transition = transition(
    implementation = _defines_impl,
    inputs = [],
    outputs = _SETTINGS,
)

def entry_dart_env(ctx):
    """The environment a target's entry module compiles with: what its `deps` were configured with.

    Mirrors the `deps` transitions: the target's own environment, then the
    global `//flutter:extra_dart_defines`, and the `dart_defines` file.

    Args:
        ctx: The rule context (`defines` and `_extra_dart_defines`, optionally
            `flavor`, `default_flavor` and `dart_defines`).

    Returns:
        struct(defines, flagfile).
    """
    flavor = effective_flavor(ctx) or ""
    dart_defines = getattr(ctx.attr, "dart_defines", None)
    if type(dart_defines) == "list":
        dart_defines = dart_defines[0] if dart_defines else None
    return struct(
        defines = own_dart_env(ctx.attr.defines, flavor) + _global_extra_defines(ctx),
        flagfile = dart_defines[DartDefinesInfo].flagfile if dart_defines != None else None,
    )

def module_dart_env(ctx):
    """The environment a dependency module compiles with, from its configuration.

    Args:
        ctx: The aspect context (`EXECUTABLE_DEFINES_ATTRS` and `_extra_dart_defines`).

    Returns:
        struct(defines, flagfile).
    """
    own = executable_dart_defines(ctx)
    return struct(defines = own.defines + _global_extra_defines(ctx), flagfile = own.flagfile)

def sdk_dart_defines(flutter_sdk_info):
    """The defines every Flutter compile carries from its SDK, as `flutter build` adds them.

    `FlutterSdkInfo.version_defines`: the SDK's version, channel, repository,
    framework and engine revisions and Dart version, which `FlutterVersion`
    reads. They are the same for every target of a toolchain, so they split no
    module sharing, and `defines` may not set them (`validate_dart_defines`).
    They come after the target's own environment.

    Args:
        flutter_sdk_info: The `FlutterSdkInfo`, or None.

    Returns:
        A list of `KEY=VALUE` strings.
    """
    return list(getattr(flutter_sdk_info, "version_defines", None) or []) if flutter_sdk_info != None else []

def _global_extra_defines(ctx):
    if getattr(ctx.attr, "_extra_dart_defines", None) == None:
        return []
    return ctx.attr._extra_dart_defines[BuildSettingInfo].value
