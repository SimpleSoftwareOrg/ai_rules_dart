"""Build hooks: a package's own `hook/build.dart`, run through the SDK's hook runner.

A package that ships `hook/build.dart` builds its native code when an app is
built. `dart build` and `flutter build` run that hook through
`package:hooks_runner`; so do these rules, as two actions of the library that
owns the package:

  * `DartHookCompile` compiles the hook to kernel with the exec SDK, the step
    the runner would otherwise repeat in every cold run. It depends only on
    the hook's Dart closure, so neither the target nor the C toolchain
    reaches it, and names every library by a stable URI, so it is the same
    on every machine.
  * `DartBuildHook` runs the hook through the runner (`hook_runner build`),
    offline, with no `HOME`, a `PATH` naming no tools (for an Apple target
    /usr/bin and /bin, where `xcrun` is), only the package's own files
    and its declared `hook_data`, and the C toolchain Bazel resolved for
    the target passed in the hook input. Its output is one directory: the
    runner's own result JSON (`assets.json`) and the files the hook produced.

An app's binary or test turns the directories of its closure into the
native-assets manifest the compiler embeds and the libraries it ships
(`hook_runner manifest`). A Dart edit in the app reaches none of these
actions; nor does a pubspec edit outside the package's own
`hooks.user_defines` slice.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@rules_cc//cc:find_cc_toolchain.bzl", "find_cc_toolchain", "use_cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("//dart/private:common.bzl", "STABLE_SCHEME", "find_sdk_kernel_tools", "stable_entry_path")

# rules_flutter loads this file. A package specification naming another
# repository (`@rules_flutter//flutter/...`) is refused by Bazel 9.0.0, the
# floor, so the file is public to the loader, as `dart/utils.bzl` is.
visibility("public")

def _hook_runner_default(hook_srcs):
    """Only a library whose build hook runs names the runner.

    The runner is a Dart program built from `dart_library` targets; naming it
    from every library would make each of those libraries depend on the
    runner, which depends on them. A library with a build hook lists the
    hook's files in `hook_srcs` (a label attribute that may be None cannot
    decide a computed default).
    """
    if hook_srcs:
        return Label("//dart/private/tools/hook_runner")
    return None

def _hook_cc_toolchain_default(hook_srcs):
    """Only a library whose build hook runs resolves a C toolchain."""
    if hook_srcs:
        return Label("//dart/private:hook_cc_toolchain")
    return None

def _hook_apple_minimum_os_default(hook_srcs):
    """Only a library whose build hook runs reads the app's lowest OS."""
    if hook_srcs:
        return Label("//dart/private:hook_apple_minimum_os")
    return None

def _hook_cc_toolchain_impl(ctx):
    cc_toolchain = find_cc_toolchain(ctx, mandatory = False)
    return [cc_toolchain] if cc_toolchain != None else []

# The target's C toolchain, or nothing when none is registered for it: a hook
# that compiles no C still runs there, and one that does fails in its own
# action, naming what it lacks.
hook_cc_toolchain = rule(
    implementation = _hook_cc_toolchain_impl,
    toolchains = use_cc_toolchain(mandatory = False),
    doc = "Forwards the target's `CcToolchainInfo` when one is resolved.",
)

BUILD_HOOK_FRAGMENTS = ["cpp"]

_APPLE_MINIMUM_OS_SETTING = str(Label("//dart/private:hook_apple_minimum_os"))
HOOK_LINKING_SETTING = str(Label("//dart/private:hook_linking"))
_MACOS_MINIMUM_OS_OPTION = "//command_line_option:macos_minimum_os"
_IOS_MINIMUM_OS_OPTION = "//command_line_option:ios_minimum_os"

def _apple_minimum_os_transition_impl(settings, _attr):
    values = [settings[_MACOS_MINIMUM_OS_OPTION], settings[_IOS_MINIMUM_OS_OPTION]]
    value = ",".join(["" if v == None else str(v) for v in values])
    return {_APPLE_MINIMUM_OS_SETTING: "" if value == "," else value}

# The lowest OS versions of the Apple app a library is built for. A build hook
# runs in the configuration of the package, which no attribute of the app
# reaches; rules_apple sets `--macos_minimum_os` / `--ios_minimum_os` for
# everything below an app (its `minimum_os_version`), and a Starlark rule can
# read native options only in a transition. This one copies them, as
# `<macos>,<ios>`, into the private setting the edge's target returns, so the
# hook action names them. Both unset (a plain Dart target, or a build without
# an Apple app) is the setting's default, which adds no configuration.
_apple_minimum_os_transition = transition(
    implementation = _apple_minimum_os_transition_impl,
    inputs = [_MACOS_MINIMUM_OS_OPTION, _IOS_MINIMUM_OS_OPTION],
    outputs = [_APPLE_MINIMUM_OS_SETTING],
)

_BUILD_HOOK_OWN_ATTRS = {
    "build_hook": attr.label(
        doc = "The package's `hook/build.dart`. Set by `pub.from_lock()` for every pub package that ships one; set it on a hand-written library whose package has a build hook. The hook runs when an app or test that depends on this library is built for a target, through the Dart SDK's own hook runner, and its code assets reach that app as in `dart build`.",
        allow_single_file = [".dart"],
    ),
    "hook_srcs": attr.label_list(
        doc = "The package's files outside `lib/` that its hooks read: the hooks themselves and their sources, C sources, headers, prebuilt files. Required with `build_hook` (at least the hook). Inputs of the hook actions only, never of runfiles.",
        allow_files = True,
    ),
    "hook_data": attr.label_list(
        doc = "Files outside the package that the build hook reads, such as a source file a user define names. `pub.from_lock(hook_data = ...)` sets it for pub packages.",
        allow_files = True,
    ),
    "hook_user_defines": attr.string(
        doc = "The package's `hooks.user_defines.<package>` from the workspace `pubspec.yaml`, as a JSON object, or empty. `pub.from_lock()` sets it from the pubspec next to the lock, so only an edit of this slice reruns the hook.",
    ),
    "hook_pubspec": attr.string(
        doc = "Exec-root-relative path of the `pubspec.yaml` the user defines come from. The hook resolves relative paths in them against its directory, as in a stock build.",
    ),
    "hook_network": attr.bool(
        doc = "Let this package's build hook use the network. Off by default: a hook that downloads at build time fails with a message naming the package. On Windows Bazel cannot keep an action offline: there an ordinary download fails the same way, but a program that ignores proxy settings still gets through. `pub.from_lock(hook_network = [...])` sets it.",
        default = False,
    ),
    "_hook_runner": attr.label(
        default = _hook_runner_default,
        cfg = "exec",
        executable = True,
    ),
    "_hook_android_api": attr.label(
        default = Label("//dart:hook_android_api"),
    ),
    "_hook_linking": attr.label(
        default = Label("//dart/private:hook_linking"),
    ),
    "_hook_cc_toolchain": attr.label(
        default = _hook_cc_toolchain_default,
    ),
    "_hook_apple_minimum_os": attr.label(
        doc = "The lowest macOS and iOS versions of the Apple app above this library (`--macos_minimum_os`, `--ios_minimum_os`), read through `_apple_minimum_os_transition`.",
        default = _hook_apple_minimum_os_default,
        cfg = _apple_minimum_os_transition,
    ),
}

# The target constraints a hook run reads (`hook_target`).
HOOK_TARGET_ATTRS = {
    "_hook_os_android": attr.label(default = "@platforms//os:android"),
    "_hook_os_ios": attr.label(default = "@platforms//os:ios"),
    "_hook_os_macos": attr.label(default = "@platforms//os:macos"),
    "_hook_os_linux": attr.label(default = "@platforms//os:linux"),
    "_hook_os_windows": attr.label(default = "@platforms//os:windows"),
    "_hook_cpu_arm64": attr.label(default = "@platforms//cpu:aarch64"),
    "_hook_cpu_x64": attr.label(default = "@platforms//cpu:x86_64"),
    "_hook_cpu_arm": attr.label(default = "@platforms//cpu:armv7"),
    "_hook_cpu_riscv64": attr.label(default = "@platforms//cpu:riscv64"),
    "_hook_cpu_x86_32": attr.label(default = "@platforms//cpu:x86_32"),
}

BUILD_HOOK_ATTRS = _BUILD_HOOK_OWN_ATTRS | HOOK_TARGET_ATTRS

# Toolchain/SDK attributes needed by `dart_link_hook_actions` (via
# `link_hook_runner_attr`) to pass target & Apple C-toolchain flags to link hooks.
LINK_HOOK_TOOLCHAIN_ATTRS = {
    "_hook_android_api": attr.label(
        default = Label("//dart:hook_android_api"),
    ),
    "_hook_cc_toolchain": attr.label(
        default = Label("//dart/private:hook_cc_toolchain"),
    ),
    "_hook_apple_minimum_os": attr.label(
        default = Label("//dart/private:hook_apple_minimum_os"),
        cfg = _apple_minimum_os_transition,
    ),
}

def _consumer_hook_runner_default(code_assets_from_deps):
    """An executable reads its closure's hook outputs only when it takes them.

    The rule set's own tools, the hook runner among them, set
    `code_assets_from_deps = False`, so none of them depends on the runner.
    """
    if code_assets_from_deps:
        return Label("//dart/private/tools/hook_runner")
    return None

# What a Dart executable or test needs to turn its closure's hook outputs into
# the native-assets manifest (`native_assets_manifest`).
NATIVE_ASSETS_CONSUMER_ATTRS = {
    "_hook_runner": attr.label(
        doc = "The hook runner, which writes the native-assets manifest from the hook outputs of the closure. Unset when `code_assets_from_deps = False`.",
        default = _consumer_hook_runner_default,
        cfg = "exec",
        executable = True,
    ),
}

# The same for a rule that is never a dependency of the hook runner.
NATIVE_ASSETS_APP_ATTRS = {
    "_hook_runner": attr.label(
        doc = "The hook runner, which writes the native-assets manifest from the hook outputs of the closure.",
        default = Label("//dart/private/tools/hook_runner"),
        cfg = "exec",
        executable = True,
    ),
}

# flutter_tools' values (`targetIOSVersion`, `targetMacOSVersion`), for a
# build with no Apple app above the library (`--macos_minimum_os` and
# `--ios_minimum_os` unset); the Android API level is the app's minSdk, a
# build setting.
_IOS_TARGET_VERSION = "15"
_MACOS_TARGET_VERSION = "13"

# The feature that turns a hook library built for a newer OS than the app's
# explicit minimum from an error into a warning (`--features=-...`, or
# `features = ["-..."]` on a hand-written `dart_library`).
_HOOK_MINIMUM_OS_FEATURE = "dart_hook_minimum_os_check"

def _apple_minimum_os(ctx, target_os):
    """The lowest OS version a hook builds an Apple library for.

    Args:
      ctx: A rule context with `BUILD_HOOK_ATTRS`.
      target_os: `macos` or `ios`.

    Returns:
      `struct(version, explicit)`: the app's `minimum_os_version`
      (`--macos_minimum_os`, `--ios_minimum_os`) as a dotted version, or
      flutter_tools' default when none is set; and whether one was set.
    """
    setting = getattr(ctx.attr, "_hook_apple_minimum_os", None)
    value = ""
    if setting:
        # An edge with a transition gives a list.
        target = setting[0] if type(setting) == "list" else setting
        value = target[BuildSettingInfo].value
    macos, _, ios = value.partition(",")
    version = ios if target_os == "ios" else macos
    if version:
        return struct(version = version, explicit = True)
    return struct(version = _IOS_TARGET_VERSION if target_os == "ios" else _MACOS_TARGET_VERSION, explicit = False)

def _add_minimum_os_args(ctx, args, target_os):
    minimum = _apple_minimum_os(ctx, target_os)
    args.add("--ios-version" if target_os == "ios" else "--macos-version", minimum.version)

    # A library a hook gives that needs a newer OS than the app's explicit
    # minimum would fail to load there, after the app shipped: the build
    # fails, naming the package, unless the feature is off. Against the
    # default minimum (no app said one) it only warns.
    fail = minimum.explicit and _HOOK_MINIMUM_OS_FEATURE not in ctx.disabled_features
    args.add("--minimum-os-check", "fail" if fail else "warn")

def _has(ctx, attr_name):
    return ctx.target_platform_has_constraint(getattr(ctx.attr, attr_name)[platform_common.ConstraintValueInfo])

def hook_target(ctx):
    """The hook's target OS and architecture, in `package:code_assets` names.

    Args:
      ctx: A rule context with `BUILD_HOOK_ATTRS`.

    Returns:
      `struct(os, arch)`, either empty when the platform names no OS or CPU
      the hook protocol knows.
    """
    os = ""
    for name in ("android", "ios", "macos", "linux", "windows"):
        if _has(ctx, "_hook_os_" + name):
            os = name
            break
    arch = ""
    for name, value in (("arm64", "arm64"), ("x64", "x64"), ("arm", "arm"), ("riscv64", "riscv64"), ("x86_32", "ia32")):
        if _has(ctx, "_hook_cpu_" + name):
            arch = value
            break
    return struct(os = os, arch = arch)

def _quote(flags):
    return " ".join(["'%s'" % f.replace("'", "'\\''") for f in flags])

def _wrapper(ctx, name, body):
    f = ctx.actions.declare_file("%s.hook_tools/%s" % (ctx.label.name, name))
    ctx.actions.write(f, "#!/bin/sh\n" + body, is_executable = True)
    return f

# What a hook's MSVC environment script leaves out of the toolchain's
# environment: the hook runner gives each hook its own temp directory.
_MSVC_PROMPT_SKIP = ("TEMP", "TMP")

def ndk_tools(cc):
    """The NDK's own tools, by the path of its compiler.

    Args:
      cc: The path of the C compiler of an Android toolchain.

    Returns:
      `struct(cc, ar, ld)`, with `.exe` names on Windows; None when `cc` is
      not a `clang`, as an NDK's compiler is on every host.
    """
    base, _, name = cc.rpartition("/")
    exe = ".exe" if name.endswith(".exe") else ""
    if not base or name != "clang" + exe:
        return None
    return struct(cc = cc, ar = base + "/llvm-ar" + exe, ld = base + "/ld.lld" + exe)

def is_msvc_toolchain(compiler, cc):
    """Whether a C toolchain is MSVC's or clang-cl, which need MSVC's environment.

    Args:
      compiler: The toolchain's `compiler` identifier (`msvc-cl` for Bazel's
        MSVC toolchain, `clang-cl`).
      cc: The path of its C compiler.

    Returns:
      True for `cl.exe` and `clang-cl.exe`, which `package:native_toolchain_c`
      recognises by that suffix.
    """
    return compiler in ("msvc-cl", "clang-cl") or cc.lower().endswith("cl.exe")

def msvc_developer_prompt(env):
    """The batch file a hook gets as its Developer Command Prompt on Windows.

    `package:code_assets` has no environment for the C compiler; on Windows
    it names a script (`c_compiler.windows.developer_command_prompt`) that
    `package:native_toolchain_c` runs once and whose changes to the
    environment it gives every compiler, linker and archiver call. This one
    sets the environment Bazel's toolchain gives its own actions (`INCLUDE`,
    `LIB`, `PATH`, from `cc_common.get_environment_variables`).

    Args:
      env: dict of the toolchain's environment for compiling and linking.

    Returns:
      The script's text, or None when [env] lacks `INCLUDE` or `LIB` (a
      toolchain without rules_cc's `msvc_env` features): then
      `native_toolchain_c` runs the `vcvars` script of the Visual Studio its
      `cl.exe` belongs to.
    """
    if "INCLUDE" not in env or "LIB" not in env:
        return None
    lines = ["@echo off"]
    for name in sorted(env):
        if name.upper() in _MSVC_PROMPT_SKIP:
            continue

        # `%` expands in a batch file; `set "NAME=value"` quotes the rest.
        lines.append('set "%s=%s"' % (name, env[name].replace("%", "%%")))
    return "\r\n".join(lines) + "\r\n"

# What Bazel needs in an action's environment to give it the developer
# directory and SDK of the configured Xcode (see `_toolchain_tools`).
_XCODE_ENV = ("XCODE_VERSION_OVERRIDE", "APPLE_SDK_VERSION_OVERRIDE", "APPLE_SDK_PLATFORM")

# The values of `_XCODE_ENV` the runner hands on to the hook.
_XCODE_PASSED_ENV = ("DEVELOPER_DIR", "SDKROOT")

# Apple: a linked library names itself (`LC_ID_DYLIB`, `otool -D`) by the path
# it was linked at unless told otherwise, and `native_toolchain_c` names none:
# the absolute path in the hook's sandbox then ships in the app, and two runs
# give two files (another UUID too). So a missing or absolute install name
# (`-install_name x`, `-Wl,-install_name,x`) becomes `@rpath/<file name>`,
# the file name of `-o`, as an app loads it from its `Frameworks`. Any other
# name the hook chose (`@loader_path/...`, `@rpath/x.framework/x`, another `@`
# or relative path) stays as it is: libraries of one hook may load each other
# by it, and it holds no path of the machine. Sets `name` for
# `_APPLE_INSTALL_NAME_FLAG`.
_APPLE_INSTALL_NAME = """\
lib=""
prev=""
for a in "$@"; do
  if [ "$prev" = "-o" ]; then lib="${a##*/}"; fi
  prev="$a"
done
given=""
skip=""
for a do
  shift
  if [ -n "$skip" ]; then skip=""; given="$a"; continue; fi
  case "$a" in
    -install_name | -dylib_install_name) skip=1; continue ;;
    -Wl,-install_name,*) given="${a#-Wl,-install_name,}"; continue ;;
    -Wl,-dylib_install_name,*) given="${a#-Wl,-dylib_install_name,}"; continue ;;
  esac
  set -- "$@" "$a"
done
case "$given" in
  "" | /*) lib="${lib:-${given##*/}}"; name="${lib:+@rpath/$lib}" ;;
  *) name="$given" ;;
esac
"""

_APPLE_INSTALL_NAME_FLAG = ' ${name:+"-Wl,-install_name,$name"}'

def _toolchain_tools(ctx, cc_toolchain, target):
    """The compiler, archiver and linker a hook gets in its input.

    `package:native_toolchain_c` recognises a tool by its file name (a
    compiler must end in `clang` or contain `-gcc`, an archiver end in `ar`, a
    linker in `ld`; on Windows `cl.exe`, `lib.exe` and `link.exe`), and
    computes an Android sysroot from the compiler's own directory. So the
    NDK's `clang` (`clang.exe`) is passed as it is, MSVC's tools (and clang-cl's) are passed
    as they are with a Developer Command Prompt script holding the
    toolchain's environment, and any other toolchain gets three generated
    tools with those names that run the toolchain's own tools with its flags.

    Args:
      ctx: The rule context.
      cc_toolchain: The resolved `CcToolchainInfo`.
      target: The `hook_target` struct.

    Returns:
      `struct(cc, ar, ld, files, developer_prompt, env)`: exec-root-relative
      (or, for MSVC, absolute) paths, the Files the action needs besides the
      toolchain's own, the Developer Command Prompt script or None, and the
      environment the hook action needs (an Apple toolchain's Xcode).
    """
    features = cc_common.configure_features(
        ctx = ctx,
        cc_toolchain = cc_toolchain,
        requested_features = ctx.features,
        unsupported_features = ctx.disabled_features,
    )
    cc = cc_common.get_tool_for_action(feature_configuration = features, action_name = "c-compile")
    ar = cc_common.get_tool_for_action(feature_configuration = features, action_name = "c++-link-static-library")
    ld = cc_common.get_tool_for_action(feature_configuration = features, action_name = "c++-link-dynamic-library")
    ndk = ndk_tools(cc) if target.os == "android" else None
    if ndk:
        return struct(cc = ndk.cc, ar = ndk.ar, ld = ndk.ld, files = [], developer_prompt = None, env = {})
    compile_variables = cc_common.create_compile_variables(
        feature_configuration = features,
        cc_toolchain = cc_toolchain,
    )
    link_variables = cc_common.create_link_variables(
        feature_configuration = features,
        cc_toolchain = cc_toolchain,
        is_linking_dynamic_library = True,
    )
    if is_msvc_toolchain(cc_toolchain.compiler, cc):
        env = {}
        for action, variables in (("c-compile", compile_variables), ("c++-link-dynamic-library", link_variables)):
            env.update(cc_common.get_environment_variables(
                feature_configuration = features,
                action_name = action,
                variables = variables,
            ))
        text = msvc_developer_prompt(env)
        if text == None:
            return struct(cc = cc, ar = ar, ld = ld, files = [], developer_prompt = None, env = {})
        prompt = ctx.actions.declare_file("%s.hook_tools/msvc_env.bat" % ctx.label.name)
        ctx.actions.write(prompt, text)
        return struct(cc = cc, ar = ar, ld = ld, files = [prompt], developer_prompt = prompt, env = {})
    compile_flags = cc_common.get_memory_inefficient_command_line(
        feature_configuration = features,
        action_name = "c-compile",
        variables = compile_variables,
    )
    link_flags = cc_common.get_memory_inefficient_command_line(
        feature_configuration = features,
        action_name = "c++-link-dynamic-library",
        variables = link_variables,
    )

    # An Apple toolchain's tools (apple_support's `wrapped_clang`) read their
    # SDK and Xcode from the environment the toolchain declares for its actions
    # (`APPLE_SDK_PLATFORM`, `XCODE_VERSION_OVERRIDE`, ...), which a hook's
    # clean environment lacks: the wrappers export it.
    apple = target.os in APPLE_HOOK_OSES
    exports = ""
    action_env = {}
    if apple:
        env = {}
        for action, variables in (("c-compile", compile_variables), ("c++-link-dynamic-library", link_variables)):
            env.update(cc_common.get_environment_variables(
                feature_configuration = features,
                action_name = action,
                variables = variables,
            ))
        exports = "".join(["export %s='%s'\n" % (k, v.replace("'", "'\\''")) for k, v in sorted(env.items())])

        # `wrapped_clang` stops with "DEVELOPER_DIR not set", then with
        # "SDKROOT not set". Bazel sets both for its own Apple actions: on a
        # Mac, an action whose environment names `XCODE_VERSION_OVERRIDE` gets
        # the developer directory of that Xcode (through `xcode-locator`), and
        # with `APPLE_SDK_PLATFORM` and `APPLE_SDK_VERSION_OVERRIDE` its SDK.
        # The hook action gets the same environment (`env` below), and the
        # runner hands those two values on to the hook (`--pass-env`), whose
        # environment is otherwise clean (`PATH=/usr/bin:/bin`). So a hook builds
        # with the Xcode Bazel is configured for (`--xcode_version`, the
        # `xcode_config`), not the one `xcode-select` names, and the version is
        # part of the action key, as the environment of every action is: a
        # cache never serves a library another Xcode built.
        #
        # A toolchain that declares no Xcode version (rules_cc's own on a Mac
        # with only the Command Line Tools) gets the selected developer
        # directory and its SDK for the platform (`MacOSX` -> `macosx`,
        # `iPhoneSimulator` -> `iphonesimulator`, the names `xcrun --sdk`
        # takes).
        action_env = {k: env[k] for k in _XCODE_ENV if k in env}
        sdk = env.get("APPLE_SDK_PLATFORM", "MacOSX").lower()
        if "XCODE_VERSION_OVERRIDE" in env:
            exports += """\
if [ -z "$DEVELOPER_DIR" ] || [ -z "$SDKROOT" ]; then
  echo "rules_dart: Bazel set no DEVELOPER_DIR or SDKROOT for Xcode $XCODE_VERSION_OVERRIDE ($APPLE_SDK_PLATFORM $APPLE_SDK_VERSION_OVERRIDE); a build hook builds only with the Xcode Bazel is configured for." >&2
  exit 1
fi
export DEVELOPER_DIR SDKROOT
"""
        else:
            exports += 'export DEVELOPER_DIR="${DEVELOPER_DIR:-$(/usr/bin/xcode-select -p)}"\n'
            exports += 'export SDKROOT="${SDKROOT:-$(/usr/bin/xcrun --sdk %s --show-sdk-path)}"\n' % sdk

    # apple_support's archiver is `libtool`, which does not take the arguments
    # of `ar` (`rc <library> <objects>`) every caller of an archiver passes.
    # /usr/bin/ar runs the `ar` of the Xcode in DEVELOPER_DIR.
    if apple and ar.endswith("libtool"):
        ar = "/usr/bin/ar"

    # Flags of the toolchain that name exec-root-relative paths, and the hook
    # runs in its package root, so each tool runs from the exec root; the
    # paths `native_toolchain_c` passes are absolute. Those a `./configure` or
    # `make` passes are not: an Apple toolchain whose flags name no such path
    # (apple_support's) runs where the hook called it.
    at_root = "cd \"$BAZEL_EXECROOT\" || exit 1\n"
    if apple and not [f for f in compile_flags + link_flags if "external/" in f or "bazel-out/" in f]:
        at_root = ""
        cc, ar, ld = [t if t.startswith("/") else "'\"$BAZEL_EXECROOT\"'/" + t for t in (cc, ar, ld)]
    clang = _wrapper(ctx, "clang", exports + at_root + """\
# native_toolchain_c probes `clang --version` and wants exit 0; some
# toolchains' drivers (zig cc) print the version and exit 1. When the driver
# fails and says why, say it on stderr: the probe's answer is its stdout.
if [ "$1" = "--version" ]; then
  err="$TMPDIR/clang_version.$$"
  '{cc}' --version 2>"$err"
  status=$?
  if [ "$status" -ne 0 ] && [ -s "$err" ]; then
    while IFS= read -r line || [ -n "$line" ]; do printf '%s\n' "$line" >&2; done <"$err"
  fi
  exit 0
fi
# Paths the hook passes are absolute and differ per sandbox: keep them out of
# the output, as the toolchain does for its own actions.
set -- -g0 -ffile-prefix-map="$BAZEL_EXECROOT"=. -ffile-prefix-map="$TMPDIR"=/tmp "$@"
for a in "$@"; do
  if [ "$a" = "-c" ] || [ "$a" = "-E" ] || [ "$a" = "-S" ]; then exec '{cc}' {cflags} "$@"; fi
done
# native_toolchain_c compiles and links a one-source library in one call.
# GNU ld ignores version-script names a library does not define; lld, which
# Bazel's toolchains link with, refuses them unless told otherwise.
{install_name}exec '{cc}' {cflags} {lflags} "$@"{undefined_version}{strip}{install_name_flag}
""".format(
        cc = cc,
        install_name = _APPLE_INSTALL_NAME if apple else "",
        install_name_flag = _APPLE_INSTALL_NAME_FLAG if apple else "",
        cflags = _quote(compile_flags),
        lflags = _quote(link_flags),
        # `-g0` keeps debug info out of the hook's own objects, but a
        # toolchain's own can carry it: zig links glibc stubs it compiled in
        # whichever sandbox filled its cache, with debug info naming that
        # sandbox, so two clean builds differed in those bytes. ELF linkers
        # (lld, GNU ld) drop it with `-S`.
        strip = " -Wl,-S" if target.os in ("linux", "android") else "",
        # Apple's linker has no such option.
        undefined_version = "" if apple else " -Wl,--undefined-version",
    ))
    ar_tool = _wrapper(ctx, "ar", exports + at_root + "exec '%s' \"$@\"\n" % ar)
    if apple:
        ld_tool = _wrapper(ctx, "ld", exports + at_root + _APPLE_INSTALL_NAME + """\
case " $* " in *" -shared "* | *" -dynamiclib "* | *" -dylib "*) ;; *) name="" ;; esac
exec '%s' "$@"%s
""" % (ld, _APPLE_INSTALL_NAME_FLAG))
    else:
        ld_tool = _wrapper(ctx, "ld", exports + at_root + "exec '%s' \"$@\"\n" % ld)
    return struct(cc = clang.path, ar = ar_tool.path, ld = ld_tool.path, files = [clang, ar_tool, ld_tool], developer_prompt = None, env = action_env)

def _record_arg(pkg):
    return "%s|%s|%s" % (pkg.package_name, pkg.lib_root, getattr(pkg, "language_version", ""))

def exec_sdk(ctx):
    """The exec tools toolchain's `DartSdkInfo`, which runs hooks and the runner.

    Args:
      ctx: A rule context with the exec tools toolchain.

    Returns:
      The `DartSdkInfo`; fails naming the target when none is registered.
    """
    toolchain = ctx.toolchains[Label("//dart:exec_tools_toolchain_type")]
    if toolchain == None:
        fail("%s: a package with a build hook needs the Dart exec tools toolchain (register `@dart_toolchains//:all`)." % ctx.label)
    return toolchain.dart_sdk_info

def runner_launch(ctx, sdk, runner = None):
    """`dartaotruntime` and the runner snapshot.

    The toolchain names `dartaotruntime` once (`kernel_module_files`), so no
    library searches the SDK's files for it.

    Args:
      ctx: The rule context, for messages and `_hook_runner`.
      sdk: The exec tools `DartSdkInfo`.
      runner: The runner snapshot File; defaults to `ctx.executable._hook_runner`.

    Returns:
      `struct(executable, tool)`: `dartaotruntime` and the snapshot it runs.
    """
    named = getattr(sdk, "kernel_module_files", None)
    runtime = named.dartaotruntime if named != None else None
    if runtime == None:
        fail("%s: the Dart SDK %s names no `dartaotruntime`, which runs the build hook runner." % (ctx.label, sdk.version))
    return struct(executable = runtime, tool = runner or ctx.executable._hook_runner)

def declare_hooks(ctx, own_srcs, own_resources):
    """Declares what a library's hooks produce, before its `DartInfo` exists.

    The package record names the build hook's output, and the hook actions
    read the closure's records, so the outputs are declared first and the
    actions registered after (`register_hook_actions`).

    Args:
      ctx: A rule context with `BUILD_HOOK_ATTRS` and a `link_hook` attribute.
      own_srcs: The package's own Dart sources.
      own_resources: The package's own non-Dart files under `lib/`.

    Returns:
      None for a library without hooks, else `struct(build_output,
      build_kernel, record)`: the build hook's output directory and kernel
      (None without a build hook), and the `DartPackageInfo.hooks` value. A
      link hook is compiled and run where an app links
      (`dart_link_hook_actions`).
    """
    link_hook = getattr(ctx.file, "link_hook", None)
    if not ctx.file.build_hook and not link_hook:
        return None
    if ctx.file.build_hook and not ctx.files.hook_srcs:
        fail("%s: `build_hook` needs `hook_srcs`: the package's files its hook reads, at least `hook/build.dart` itself." % ctx.label)
    user_defines = None
    if ctx.attr.hook_user_defines:
        user_defines = ctx.actions.declare_file(ctx.label.name + ".hook_user_defines.json")
        ctx.actions.write(user_defines, ctx.attr.hook_user_defines)
    hook_files = [f for f in (ctx.file.build_hook, link_hook) if f != None]
    own_dart_srcs = tuple([f for f in own_srcs if f.extension == "dart"])
    inputs = tuple(own_srcs + own_resources + hook_files + ctx.files.hook_srcs + ctx.files.hook_data)
    return struct(
        build_output = ctx.actions.declare_directory(ctx.label.name + ".hook") if ctx.file.build_hook else None,
        build_kernel = ctx.actions.declare_file(ctx.label.name + ".hook_build.dill") if ctx.file.build_hook else None,
        own_srcs = own_dart_srcs,
        record = struct(
            inputs = inputs,
            user_defines = user_defines,
            pubspec = ctx.attr.hook_pubspec,
            network = ctx.attr.hook_network,
        ),
    )

def _compile_hook(ctx, launch, sdk, records, dart_closure, script, kernel, package_name):
    # One `--record` per package of the closure: an app's closure overflows a
    # command line, so the arguments always go through a params file.
    #
    # The runner compiles with `gen_kernel` under the stable scheme, as every
    # other compile does (`gen_kernel_args`): the kernel then names each
    # library by its repository path, not by the sandbox it was built in, so
    # it is the same on every machine, output base and sandbox slot.
    tools = find_sdk_kernel_tools(sdk)
    unused_inputs = ctx.actions.declare_file(kernel.basename + ".unused_inputs", sibling = kernel)
    args = ctx.actions.args()
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")
    args.add("--dartaotruntime", tools.dartaotruntime)
    args.add("--gen-kernel", tools.gen_kernel_snapshot)
    args.add("--platform", tools.product_platform_dill)
    args.add("--scheme", STABLE_SCHEME)
    args.add("--bin-root", ctx.bin_dir.path)
    args.add_all(records, map_each = _record_arg, before_each = "--record")
    args.add("--script", STABLE_SCHEME + ":///" + stable_entry_path(ctx, script.path))
    args.add("--out", kernel)
    args.add("--unused-inputs-list", unused_inputs)
    args.add_all(dart_closure, before_each = "--input", expand_directories = False)
    ctx.actions.run(
        executable = launch.executable,
        arguments = [launch.tool.path, "compile", args],
        inputs = depset([launch.tool, script], transitive = [dart_closure, sdk.compile_files]),
        tools = [launch.executable],
        outputs = [kernel, unused_inputs],
        unused_inputs_list = unused_inputs,
        mnemonic = "DartHookCompile",
        progress_message = "Compiling %s of %s" % (script.short_path.rpartition("/")[2], package_name),
        toolchain = Label("//dart:exec_tools_toolchain_type"),
    )

def ios_sdk(ctx, target):
    """The iOS SDK a hook builds for: `iphoneos` (a device) or `iphonesimulator`.

    Read from the target's C toolchain, which knows which one it links for
    (`target_gnu_system_name`: apple_support's ends in `-simulator` for a
    simulator, `arm64-apple-ios15.0-simulator`); the CPU does not tell, as an
    arm64 Mac runs arm64 simulators. Without a C toolchain an x64 iOS target
    can only be a simulator, and anything else is taken for a device.

    Args:
      ctx: A rule context with `BUILD_HOOK_ATTRS`.
      target: The `hook_target` struct, for iOS.

    Returns:
      `iphonesimulator` or `iphoneos`, the names `package:code_assets` and
      `xcrun --sdk` take.
    """
    cc_target = getattr(ctx.attr, "_hook_cc_toolchain", None)
    if cc_target != None and cc_common.CcToolchainInfo in cc_target:
        system = cc_target[cc_common.CcToolchainInfo].target_gnu_system_name
        return "iphonesimulator" if system.endswith("-simulator") else "iphoneos"
    return "iphonesimulator" if target.arch == "x64" else "iphoneos"

def add_target_args(ctx, args, target):
    """Adds the target flags of a hook run (`--target-os`, the API levels).

    Args:
      ctx: A rule context with `HOOK_TARGET_ATTRS`.
      args: The `Args` of the run.
      target: The `hook_target` struct.
    """
    args.add("--target-os", target.os)
    args.add("--target-arch", target.arch)
    if target.os == "android":
        api_setting = getattr(ctx.attr, "_hook_android_api", None)
        args.add("--android-api", str(api_setting[BuildSettingInfo].value if api_setting != None else 24))
    elif target.os == "ios":
        args.add("--ios-sdk", ios_sdk(ctx, target))
        _add_minimum_os_args(ctx, args, "ios")
    elif target.os == "macos":
        _add_minimum_os_args(ctx, args, "macos")

def hook_c_toolchain_tools(ctx, target):
    """Resolves the C toolchain wrappers and inputs for a build or link hook.

    Args:
      ctx: A rule context with `cpp` fragment and `_hook_cc_toolchain`.
      target: The `hook_target` struct.

    Returns:
      Struct with `cc_tools` (or None), `tool_files`, `toolchain_files`, `env`.
    """
    if target == None or not target.os or not target.arch or not hasattr(ctx.fragments, "cpp"):
        return struct(cc_tools = None, tool_files = [], toolchain_files = [], env = {})
    cc_target = getattr(ctx.attr, "_hook_cc_toolchain", None)
    cc_toolchain = cc_target[cc_common.CcToolchainInfo] if cc_target != None and cc_common.CcToolchainInfo in cc_target else None
    if cc_toolchain == None:
        return struct(cc_tools = None, tool_files = [], toolchain_files = [], env = {})
    tools = _toolchain_tools(ctx, cc_toolchain, target)
    return struct(
        cc_tools = tools,
        tool_files = tools.files,
        toolchain_files = [cc_toolchain.all_files],
        env = tools.env,
    )

def _add_c_tools_args(args, target, resolved):
    if resolved.cc_tools != None:
        tools = resolved.cc_tools
        args.add("--cc", tools.cc)
        args.add("--ar", tools.ar)
        args.add("--ld", tools.ld)
        if tools.developer_prompt != None:
            args.add("--developer-prompt", tools.developer_prompt)
        if resolved.env:
            args.add_all(_XCODE_PASSED_ENV, before_each = "--pass-env")
    if target != None and target.os in APPLE_HOOK_OSES:
        # `native_toolchain_c` finds the Apple SDK with `xcrun` itself. /bin holds the other half of
        # macOS's POSIX tools (`sh`, `expr`, `chmod`): a `./configure` stops without it.
        args.add("--path", "/usr/bin:/bin")

def add_hook_common_args(args, sdk, package, record_hooks, records):
    """Adds what every hook run of a package names: the SDK, the package, its user defines.

    Args:
      args: The `Args` of the run.
      sdk: The exec tools `DartSdkInfo`, whose `dart` runs the hook.
      package: The package name.
      record_hooks: The package record's `hooks` struct.
      records: depset of the closure's package records, for the package config.
    """
    args.add("--dart", sdk.dart)
    args.add("--package", package)
    args.add_all(records, map_each = _record_arg, before_each = "--record")
    if record_hooks.user_defines != None:
        args.add("--user-defines", record_hooks.user_defines)
        args.add("--pubspec", record_hooks.pubspec or "pubspec.yaml")
    if record_hooks.network:
        args.add("--network")

def hook_execution_requirements(network):
    """No network for a hook run unless its package opted in.

    Args:
      network: Whether the package opted into the network (`hook_network`).

    Returns:
      The action's `execution_requirements`.
    """
    return {"requires-network": "1"} if network else {"block-network": "1"}

_PROXY_ENV = ("http_proxy", "https_proxy", "no_proxy", "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY")

def _hook_proxies(ctx, args, network):
    """The proxy settings a user gives Bazel's actions (`--action_env=https_proxy=...`).

    Only for a hook that may use the network. Any other hook's action stays as it is, key included.
    """
    env = ctx.configuration.default_shell_env if network else {}
    proxies = {name: env[name] for name in _PROXY_ENV if name in env}
    args.add_all(proxies.keys(), before_each = "--pass-env")
    return proxies

# The Apple `hook_target` OSes. Public (`@rules_dart//dart:utils.bzl`), and
# not the list of refused OSes: rules_flutter's `code_assets.bzl` before 1.0.0
# reads it as "an app for this OS embeds each library as a file, not a
# directory of them", which still holds for both.
APPLE_HOOK_OSES = ("macos", "ios")

def _refuse_hook(ctx, outputs, message):
    """Declares `outputs` as the outputs of an action that fails with `message`."""
    ctx.actions.run_shell(
        outputs = outputs,
        command = "echo \"$1\" >&2; exit 1",
        arguments = [message],
        mnemonic = "DartBuildHook",
        toolchain = None,
    )

def register_hook_actions(ctx, hooks, package, dep_infos):
    """Registers the build hook compile and run of one package.

    Args:
      ctx: A rule context with `BUILD_HOOK_ATTRS`, the
        exec tools toolchain and `BUILD_HOOK_FRAGMENTS`.
      hooks: What `declare_hooks` returned, or None.
      package: This package's `DartPackageInfo` record.
      dep_infos: The `DartInfo` of each dependency.
    """
    if hooks == None or hooks.build_output == None:
        return
    target = hook_target(ctx)
    sdk = exec_sdk(ctx)
    launch = runner_launch(ctx, sdk)
    records = depset([package], transitive = [info.transitive_packages for info in dep_infos])
    dart_closure = depset(
        [f for f in hooks.record.inputs if f.extension == "dart"],
        transitive = [info.transitive_srcs for info in dep_infos],
    )
    _compile_hook(ctx, launch, sdk, records, dart_closure, ctx.file.build_hook, hooks.build_kernel, package.package_name)

    out = hooks.build_output
    if not target.os or not target.arch:
        # No hook can build for this platform; a consumer that reaches the
        # package fails with this message when it asks for the output.
        _refuse_hook(ctx, [out], "%s: the build hook of package:%s cannot run for this target platform: the hook protocol knows no OS or CPU of it." % (ctx.label, package.package_name))
        return

    resolved = hook_c_toolchain_tools(ctx, target)
    args = ctx.actions.args()
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")
    add_hook_common_args(args, sdk, package.package_name, hooks.record, records)
    args.add("--hook-kernel", hooks.build_kernel)
    hook_linking = getattr(ctx.attr, "_hook_linking", None)
    if hook_linking != None and hook_linking[BuildSettingInfo].value:
        args.add("--linking")
    add_target_args(ctx, args, target)
    _add_c_tools_args(args, target, resolved)
    proxies = _hook_proxies(ctx, args, hooks.record.network)
    unused_inputs = ctx.actions.declare_file(out.basename + ".unused_inputs", sibling = out)
    args.add("--out", out.path)
    args.add("--unused-inputs-list", unused_inputs)
    args.add_all(getattr(hooks, "own_srcs", ()), before_each = "--input")

    ctx.actions.run(
        executable = launch.executable,
        arguments = [launch.tool.path, "build", args],
        inputs = depset(
            [launch.tool, hooks.build_kernel] + list(hooks.record.inputs) + resolved.tool_files +
            ([hooks.record.user_defines] if hooks.record.user_defines != None else []),
            transitive = [sdk.runtime_files] + resolved.toolchain_files,
        ),
        tools = [launch.executable],
        outputs = [out, unused_inputs],
        unused_inputs_list = unused_inputs,
        env = resolved.env | proxies,
        mnemonic = "DartBuildHook",
        progress_message = "Running the build hook of %s" % package.package_name,
        execution_requirements = hook_execution_requirements(hooks.record.network),
        toolchain = Label("//dart:exec_tools_toolchain_type"),
    )

def _asset_index(f):
    # A build hook's output directory, or a `dart_code_asset`'s index; not the
    # library the index names.
    if f.is_directory or f.basename.endswith(".assets.json"):
        return f.path
    return None

def _native_assets_manifest_action(
        ctx,
        assets,
        target,
        name,
        style = "relative",
        relative_to = None,
        relative_to_bundle = None,
        lib_dir = "",
        runfiles_prefix = "",
        bundle = True,
        bundle_path = None,
        format = "dart",
        bundle_hook_libraries_only = False,
        include_for_linking = False,
        check_pre_link_manifest = None):
    sdk = exec_sdk(ctx)
    launch = runner_launch(ctx, sdk)
    manifest = ctx.actions.declare_file(name + (".native_assets.json" if format == "flutter" else ".native_assets.yaml"))
    outputs = [manifest]
    direct_inputs = [launch.tool]
    args = ctx.actions.args()
    args.use_param_file("@%s")
    args.set_param_file_format("multiline")
    args.add("--target", target)
    args.add_all(assets, map_each = _asset_index, before_each = "--assets", expand_directories = False, uniquify = True)
    args.add("--manifest", manifest)
    args.add("--style", style)
    args.add("--format", format)
    if lib_dir:
        args.add("--lib-dir", lib_dir)
    if relative_to != None:
        args.add("--relative-to", relative_to)
    if runfiles_prefix:
        args.add("--runfiles-prefix", runfiles_prefix)
    if include_for_linking:
        args.add("--include-for-linking")
    if check_pre_link_manifest != None:
        args.add("--check-pre-link-manifest", check_pre_link_manifest)
        direct_inputs.append(check_pre_link_manifest)
    bundle_dir = None
    if bundle:
        bundle_dir = ctx.actions.declare_directory(bundle_path or name + ".native_assets")
        if relative_to == None and relative_to_bundle != None:
            args.add("--relative-to", bundle_dir.path + "/" + relative_to_bundle)
        args.add("--bundle", bundle_dir.path)
        if bundle_hook_libraries_only:
            args.add("--bundle-hook-libraries-only")
        outputs.append(bundle_dir)
    ctx.actions.run(
        executable = launch.executable,
        arguments = [launch.tool.path, "manifest", args],
        inputs = depset(direct_inputs, transitive = [assets]),
        tools = [launch.executable],
        outputs = outputs,
        mnemonic = "DartNativeAssets",
        progress_message = "Writing the native assets manifest of %{label}",
        toolchain = Label("//dart:exec_tools_toolchain_type"),
    )
    return struct(manifest = manifest, bundle = bundle_dir)

def flutter_native_assets_manifest(
        ctx,
        assets,
        target,
        name,
        style = "basename",
        bundle = True,
        bundle_hook_libraries_only = False,
        include_for_linking = False,
        check_pre_link_manifest = None):
    """Internal helper for `rules_flutter`: `native_assets_manifest` with link-hook support.

    Args:
      ctx: A rule context with `_hook_runner` and the exec tools toolchain.
      assets: depset of the closure's native-asset Files.
      target: The `<os>_<arch>` the app runs on.
      name: Prefix of the declared outputs.
      style: How the manifest names a bundled library (`basename` or `framework`).
      bundle: Whether to copy the libraries into `<name>.native_assets/`.
      bundle_hook_libraries_only: With `bundle`, copy only hook-built libraries.
      include_for_linking: Include unambiguous `encodedAssetsForLinking` code
        assets when writing a pre-link kernel manifest before link hooks run.
      check_pre_link_manifest: Optional pre-link JSON manifest File; fails the
        action if any final asset entry is missing from or differs from it.

    Returns:
      `struct(manifest, bundle)`.
    """
    return _native_assets_manifest_action(
        ctx,
        assets,
        target,
        name,
        style = style,
        bundle = bundle,
        format = "flutter",
        bundle_hook_libraries_only = bundle_hook_libraries_only,
        include_for_linking = include_for_linking,
        check_pre_link_manifest = check_pre_link_manifest,
    )

def native_assets_manifest(ctx, assets, target, name, style = "relative", relative_to = None, relative_to_bundle = None, lib_dir = "", runfiles_prefix = "", bundle = True, bundle_path = None, format = "dart", bundle_hook_libraries_only = False):
    """Writes an app's native-assets manifest and bundles its libraries.

    One action (`DartNativeAssets`) reads the code assets of every hook
    output and `dart_code_asset` in `assets` and writes the mapping the
    compiler embeds (`native_assets.yaml`, through `package:hooks_runner`'s
    own `KernelAssets`), and copies each bundled library into one directory.

    Args:
      ctx: A rule context with `_hook_runner` and the exec tools toolchain.
      assets: depset of the closure's native-asset Files
        (`DartInfo.transitive_native_assets`).
      target: The `<os>_<arch>` the app runs on.
      name: Prefix of the declared outputs.
      style: How the manifest names a bundled library: `relative` (to
        `relative_to`), `basename` (the loader finds it by name, as a Flutter
        app's are), `runfiles` (`runfiles_prefix` + its path in the bundle) or
        `framework` (an Apple framework).
      relative_to: Directory (exec path) a `relative` path starts from.
      relative_to_bundle: Subdirectory inside `bundle_dir` used as `relative_to`
        when `relative_to` is omitted and `bundle` is True.
      lib_dir: Subdirectory of the bundle the libraries go to.
      runfiles_prefix: Prefix of a `runfiles` path.
      bundle: Whether to copy the libraries (into `<name>.native_assets/`).
      bundle_path: Where to declare the bundle directory instead, relative
        to the package.
      format: `dart` (`native_assets.yaml`, as `dart build` writes it) or
        `flutter` (`native_assets.json`, compact JSON as the Flutter tool
        writes it: a Flutter app's bundle carries it as
        `NativeAssetsManifest.json`).
      bundle_hook_libraries_only: With `bundle`, copy only the libraries
        build hooks built; a `dart_code_asset`'s library, a File the caller
        embeds itself, is named in the manifest and left out of the bundle.
        Every bundled name is still checked for a clash (an iOS app embeds
        both kinds as frameworks, side by side).

    Returns:
      `struct(manifest, bundle)`: the manifest File and the bundle directory
      (None when `bundle` is false).
    """
    return _native_assets_manifest_action(
        ctx,
        assets,
        target,
        name,
        style = style,
        relative_to = relative_to,
        relative_to_bundle = relative_to_bundle,
        lib_dir = lib_dir,
        runfiles_prefix = runfiles_prefix,
        bundle = bundle,
        bundle_path = bundle_path,
        format = format,
        bundle_hook_libraries_only = bundle_hook_libraries_only,
    )

def run_link_hook(ctx, launch, sdk, package, records, dart_closure, build_outputs, recorded_uses, declared, name, target = None, c_tools = None):
    """Runs one package's link hook through the hook runner (`DartLinkHook`).

    Args:
      ctx: A rule context with the exec tools toolchain.
      launch: What `runner_launch` returns: the runtime and the runner snapshot.
      sdk: The exec tools `DartSdkInfo`.
      package: The package's `DartPackageInfo` record, with `link_hook` and
        `hooks`.
      records: depset of the closure's package records.
      dart_closure: depset of the closure's Dart sources, which the hook
        compiles against (`DartHookCompile`).
      build_outputs: depset of the closure's build hook output directories,
        whose assets for linking the hook receives.
      recorded_uses: The recorded-uses JSON File, or None.
      declared: List of `struct(name, file)`: the data assets the hook must
        emit, each copied to its declared File.
      name: Prefix of the declared outputs.
      target: Optional `hook_target(ctx)` struct enabling code-asset linking.
      c_tools: Optional pre-resolved `hook_c_toolchain_tools(ctx, target)`.

    Returns:
      The hook's output directory.
    """
    hooks = package.hooks
    out = ctx.actions.declare_directory("%s/%s.link" % (name, package.package_name))
    kernel = ctx.actions.declare_file("%s/%s.link.dill" % (name, package.package_name))
    _compile_hook(ctx, launch, sdk, records, dart_closure, package.link_hook, kernel, package.package_name)
    args = ctx.actions.args()
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")
    add_hook_common_args(args, sdk, package.package_name, hooks, records)
    args.add("--hook-kernel", kernel)
    if target != None and target.os and target.arch:
        add_target_args(ctx, args, target)
    resolved = c_tools if c_tools != None else hook_c_toolchain_tools(ctx, target)
    _add_c_tools_args(args, target, resolved)
    proxies = _hook_proxies(ctx, args, hooks.network)
    args.add_all(build_outputs, before_each = "--build-assets", expand_directories = False)
    if recorded_uses != None:
        args.add("--recorded-uses", recorded_uses)
    for asset in declared:
        args.add("--declare", "%s=%s" % (asset.name, asset.file.path))
    args.add("--out", out.path)
    ctx.actions.run(
        executable = launch.executable,
        arguments = [launch.tool.path, "link", args],
        inputs = depset(
            [launch.tool, kernel] + list(hooks.inputs) + resolved.tool_files +
            ([hooks.user_defines] if hooks.user_defines != None else []) +
            ([recorded_uses] if recorded_uses != None else []),
            transitive = [sdk.runtime_files, build_outputs] + resolved.toolchain_files,
        ),
        tools = [launch.executable],
        outputs = [out] + [asset.file for asset in declared],
        env = resolved.env | proxies,
        mnemonic = "DartLinkHook",
        progress_message = "Running the link hook of %s for %%{label}" % package.package_name,
        execution_requirements = hook_execution_requirements(hooks.network),
        toolchain = Label("//dart:exec_tools_toolchain_type"),
    )
    return out
