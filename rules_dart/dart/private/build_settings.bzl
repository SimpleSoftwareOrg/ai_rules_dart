"""The `//dart:extra_dart_defines` build setting and its plumbing.

A `defines` attribute pins environment declarations to one target. This flag is
the command-line channel for the same thing: a `.bazelrc` config group can point
an entire build at an environment without editing BUILD files, which is what
makes `--config=staging` reach a binary, its tests, and its probes alike.

Flag values are appended *after* a target's own `defines`, so the command line
wins on a key collision — every Dart compiler takes the last `-D` for a
repeated key.

Unlike rules_flutter's equivalent, no define keys are reserved here. That list
exists there because the Flutter build sets `dart.vm.product` and friends itself
from the compilation mode, and a user value would silently fight it. rules_dart
maps compilation mode to `--enable-asserts` and gen-snapshot options only and
sets no define of its own, so it has nothing to protect.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")

visibility(["//dart/..."])

def dart_define_error(define, what):
    """Returns an error string if `define` is not a usable `-D` entry.

    Args:
      define: A define string. Normally `KEY=VALUE`; a bare `KEY` is a key with
        no value, which the Dart compilers accept.
      what: Where the define came from, named in the message — a target label
        or the flag name.

    Returns:
      An error string, or None when the entry is usable.
    """
    if not define:
        return (("Empty Dart define in %s. Entries are `KEY` or `KEY=VALUE`; " +
                 "an empty one becomes a bare `-D`, which the compiler rejects.") %
                what)
    if define.startswith("="):
        return (("Dart define %r in %s has an empty key. " +
                 "Entries are `KEY` or `KEY=VALUE`.") % (define, what))
    return None

def validate_dart_defines(defines, what):
    """Fails on the first unusable define.

    Args:
      defines: List of define strings.
      what: Where they came from, named in any failure message.
    """
    for define in defines:
        err = dart_define_error(define, what)
        if err != None:
            fail(err)

def _dart_defines_flag_impl(ctx):
    validate_dart_defines(ctx.build_setting_value, "--%s" % ctx.label)
    return BuildSettingInfo(value = ctx.build_setting_value)

dart_defines_flag = rule(
    implementation = _dart_defines_flag_impl,
    # `repeatable` so each occurrence contributes one whole list element.
    # skylib's `string_list_flag` splits a value on commas, which would turn
    # `-DA=1,2` into two broken entries before the compiler ever sees it.
    build_setting = config.string_list(flag = True, repeatable = True),
    doc = "A repeatable list of Dart environment declarations (`KEY=VALUE`), " +
          "appended after a target's own `defines` so the command line wins " +
          "on a key collision.",
)

EXTRA_DART_DEFINES_ATTR = {
    "_extra_dart_defines": attr.label(
        doc = "The //dart:extra_dart_defines build setting, appended after the target's own `defines`.",
        default = Label("//dart:extra_dart_defines"),
    ),
}

def merge_dart_defines(ctx):
    """Merges a target's `defines` attr with the `extra_dart_defines` flag.

    The flag validates its own value in its rule implementation, so only the
    attr is validated here.

    Args:
      ctx: Rule context carrying `defines` and `_extra_dart_defines`.

    Returns:
      The merged list of define strings, flag values last.
    """
    validate_dart_defines(ctx.attr.defines, "the `defines` attribute of %s" % ctx.label)
    return list(ctx.attr.defines) + ctx.attr._extra_dart_defines[BuildSettingInfo].value

def vm_option_requests_service(option):
    """Whether a VM option asks the VM to open a service or debugger endpoint.

    Args:
      option: A VM option string, such as `--observe=8080`.

    Returns:
      True for `--observe`, `--enable-vm-service`, `--serve-devtools` and
      `--pause-isolates-*`; False otherwise.
    """
    normalized = option.replace("=", " ").replace("\t", " ")
    parts = [part for part in normalized.split(" ") if part]
    if not parts:
        return False
    name = parts[0]
    if len(parts) > 1 and parts[1].lower() == "false":
        return False
    if name in ("--observe", "--enable-vm-service", "--serve-devtools"):
        return True
    return name.startswith("--pause-isolates-")

VM_OPTIONS_SETTING = str(Label("//dart:vm_options"))

VM_OPTIONS_ATTR = {
    "_vm_options": attr.label(
        doc = "The //dart:vm_options build setting, appended after the target's own `vm_options`.",
        default = Label("//dart:vm_options"),
    ),
}

def _vm_options_reset_impl(_settings, _attr):
    return {VM_OPTIONS_SETTING: []}

# The incoming transition of a binary's internal launcher tool: the launcher
# runs in the target configuration with the target's platform, but it is a
# build tool, not the program whose run options the //dart:vm_options flag sets.
vm_options_reset = transition(
    implementation = _vm_options_reset_impl,
    inputs = [],
    outputs = [VM_OPTIONS_SETTING],
)

def merged_vm_options(ctx):
    """Merges a target's `vm_options` attribute with the `//dart:vm_options` flag.

    Args:
      ctx: Rule context carrying `vm_options` and `_vm_options`.

    Returns:
      The merged list of VM options, the flag's values after the attribute's.
    """
    options = list(ctx.attr.vm_options) + list(ctx.attr._vm_options[BuildSettingInfo].value)
    for option in options:
        if "\n" in option or "\r" in option:
            fail(("VM option %r in %s cannot contain a newline.") %
                 (option, ctx.label))
    return options

def _is_refusable_library(entry):
    """Whether `entry` is `dart:<name>` with `<name>` made of `[a-z_]+`."""
    if not entry.startswith("dart:"):
        return False
    name = entry[len("dart:"):]
    return len(name) > 0 and not [c for c in name.elems() if c != "_" and not ("a" <= c and c <= "z")]

def _refused_dart_libraries_flag_impl(ctx):
    """Fails on an entry that is not `dart:<name>`; otherwise exposes the list."""
    for entry in ctx.build_setting_value:
        if not _is_refusable_library(entry):
            fail(("Bad entry %r in --%s. Entries are `dart:<name>` with `<name>` " +
                  "made of lowercase letters and underscores, such as `dart:mirrors`.") %
                 (entry, ctx.label))
    return BuildSettingInfo(value = ctx.build_setting_value)

refused_dart_libraries_flag = rule(
    implementation = _refused_dart_libraries_flag_impl,
    # `repeatable` for the same reason as `dart_defines_flag`: one whole entry
    # per occurrence, never split on commas.
    build_setting = config.string_list(flag = True, repeatable = True),
    doc = "A repeatable list of `dart:` libraries (`dart:<name>`) that the " +
          "import check refuses in `import` and `export` directives.",
)

REFUSED_DART_LIBRARIES_ATTR = {
    "_refused_dart_libraries": attr.label(
        doc = "The //dart:refused_dart_libraries build setting, passed to the import check.",
        default = Label("//dart:refused_dart_libraries"),
    ),
}

def refused_library_args(ctx):
    """The `dart:` libraries the import check refuses.

    Args:
      ctx: Rule or aspect context carrying `_refused_dart_libraries`.

    Returns:
      The list of `dart:<name>` entries, empty by default.
    """
    return ctx.attr._refused_dart_libraries[BuildSettingInfo].value

def global_dart_defines(ctx):
    """The `//dart:extra_dart_defines` flag's values, shared by every module of a build.

    Args:
      ctx: A rule context carrying `_extra_dart_defines` (`EXTRA_DART_DEFINES_ATTR`).

    Returns:
      The list of `KEY` or `KEY=VALUE` strings.
    """
    if not hasattr(ctx.attr, "_extra_dart_defines"):
        return []
    return ctx.attr._extra_dart_defines[BuildSettingInfo].value

# An executable's own environment is configuration.
#
# A test, a kernel binary or a Flutter app with its own `defines` (a Flutter app
# also with a flavor and a defines file) sets these two private settings on its
# `deps` edge. Every module of its closure then compiles with that environment
# and the executable's entry compiles with the same one, so the executable stays
# modular; two executables with equal settings land in one configuration and
# share every module. Both rule sets use these settings, so a reset on an edge
# that leaves Dart (`native_defines_reset`) covers both. The global
# `extra_dart_defines` flags are never written: modules take them after these.
AUTO_BINARY_MODE_SETTING = str(Label("//dart:auto_binary_mode"))

LINK_MODULES_SETTING = str(Label("//dart:link_modules"))

WEB_TEST_COMPILER_SETTING = str(Label("//dart:web_test_compiler"))

def resolve_link_modules(link_modules, setting_value):
    """Whether a binary links per-library modules: its attribute and the build setting.

    Args:
      link_modules: A `dart_binary`'s `link_modules` attribute value.
      setting_value: What the `//dart:link_modules` build setting holds, or `True` when it is not read.

    Returns:
      True only when both are true: `--@rules_dart//dart:link_modules=false` turns the linked path off for every binary.
    """
    return link_modules and setting_value

def resolve_compile_mode(compile_mode, auto_binary_mode, compilation_mode):
    """Resolves a `dart_binary`'s `compile_mode`, which may be `auto`.

    Any mode but `auto` is its own answer. `auto` is `kernel` when the
    `//dart:auto_binary_mode` setting is `kernel` (its default) and the
    compilation mode is not `opt`, and `exe` otherwise, so a build with the
    setting at its default compiles an `auto` binary as a kernel one outside
    `opt`.

    Args:
      compile_mode: A `dart_binary`'s attribute value: a mode, or `auto` to resolve.
      auto_binary_mode: What the `//dart:auto_binary_mode` build setting holds, `exe` or `kernel`.
      compilation_mode: Bazel's `-c` value, `fastbuild`, `dbg` or `opt`.

    Returns:
      `exe`, `aot-snapshot`, `kernel` or `jit-snapshot`.
    """
    if compile_mode != "auto":
        return compile_mode
    return "kernel" if auto_binary_mode == "kernel" and compilation_mode != "opt" else "exe"

def auto_binary_setting_for_mode(compile_mode):
    """The computed default of a binary's `_auto_binary_mode`: the setting, only for `auto`.

    A label attribute on every binary would change the repo-mapping manifest
    action key of each one.

    Args:
      compile_mode: A `dart_binary`'s attribute value; only `auto` needs the setting.

    Returns:
      The setting's label, or `None`.
    """
    return Label("//dart:auto_binary_mode") if compile_mode == "auto" else None

def binary_link_modules(ctx):
    """Whether a `dart_binary` links per-library modules in its `exe`, `aot-snapshot` and `jit-snapshot` modes.

    Args:
      ctx: The `dart_binary` rule context (or an aspect context carrying the same two attributes).

    Returns:
      The `link_modules` attribute, unless `//dart:link_modules` is false.
    """
    setting = ctx.attr._link_modules_setting
    return resolve_link_modules(ctx.attr.link_modules, setting[BuildSettingInfo].value if setting else True)

def binary_compile_mode(ctx):
    """The resolved `compile_mode` of a `dart_binary` (see `resolve_compile_mode`).

    Args:
      ctx: The `dart_binary` rule context.

    Returns:
      The mode the binary compiles with.
    """
    setting = ctx.attr._auto_binary_mode
    return resolve_compile_mode(
        ctx.attr.compile_mode,
        setting[BuildSettingInfo].value if setting else "exe",
        ctx.var["COMPILATION_MODE"],
    )

EXECUTABLE_DEFINES_SETTING = str(Label("//dart/private:executable_dart_defines"))
EXECUTABLE_DEFINES_FILE_SETTING = str(Label("//dart/private:executable_dart_defines_file"))
_NO_DEFINES_FILE = str(Label("//dart/private:no_dart_defines_file"))

DartDefinesInfo = provider(
    doc = "A set of Dart environment declarations, written by an action as one `-DKEY=VALUE` line each.",
    fields = {
        "flagfile": "The File of `-DKEY=VALUE` lines, or None for no declarations.",
    },
)

def _no_dart_defines_impl(_ctx):
    return [DartDefinesInfo(flagfile = None)]

no_dart_defines = rule(
    implementation = _no_dart_defines_impl,
    doc = "No Dart environment declarations: the default of `//dart/private:executable_dart_defines_file`.",
)

def canonical_dart_defines(defines):
    """One entry per key, the last one written winning as with `-D`, sorted by key.

    Sorting makes the configuration independent of the order the defines were
    written in, so equal environments share every module.

    Args:
      defines: `KEY` or `KEY=VALUE` strings.

    Returns:
      The sorted list.
    """
    by_key = {}
    for d in defines:
        by_key[d.partition("=")[0]] = d
    return [by_key[k] for k in sorted(by_key.keys())]

def executable_defines_settings(defines = [], defines_file = None):
    """The settings an executable's `deps` edge writes.

    Args:
      defines: The executable's own `KEY=VALUE` defines (a Flutter app adds its
        flavor define); canonicalized here.
      defines_file: The Label of a target providing `DartDefinesInfo`, or None.

    Returns:
      A dict from setting label to value, for a transition to return. With no
      arguments it holds the defaults, which Bazel drops from the configuration.
    """
    return {
        EXECUTABLE_DEFINES_SETTING: canonical_dart_defines(defines),
        EXECUTABLE_DEFINES_FILE_SETTING: str(defines_file) if defines_file != None else _NO_DEFINES_FILE,
    }

def _native_defines_reset_impl(_settings, _attr):
    return executable_defines_settings()

# The transition on every edge that leaves Dart for native code (code assets,
# plugin libraries, native assets): back to the defaults, so native code is
# configured once whatever environment the Dart closure above it compiles with.
native_defines_reset = transition(
    implementation = _native_defines_reset_impl,
    inputs = [],
    outputs = [EXECUTABLE_DEFINES_SETTING, EXECUTABLE_DEFINES_FILE_SETTING],
)

def _read_env_impl(settings, attr):
    defines = settings[EXECUTABLE_DEFINES_SETTING]
    if defines and "*" not in attr.env_keys and str(settings[EXECUTABLE_DEFINES_FILE_SETTING]) == _NO_DEFINES_FILE:
        allowed = {k: True for k in attr.env_keys}
        defines = canonical_dart_defines([d for d in defines if d.partition("=")[0] in allowed])
    return {
        EXECUTABLE_DEFINES_SETTING: defines,
        EXECUTABLE_DEFINES_FILE_SETTING: settings[EXECUTABLE_DEFINES_FILE_SETTING],
    }

# The incoming transition of a library: out of the executable's environment it
# keeps the keys the library's closure reads, so a library that reads none of an
# executable's defines is the same configured target for every executable.
# `env_keys` must hold the keys of every library below it so a program reaches
# each library in one configuration whichever path leads there. A defines file's
# keys are unknown at analysis, so with one the configuration stays untrimmed.
read_env = transition(
    implementation = _read_env_impl,
    inputs = [EXECUTABLE_DEFINES_SETTING, EXECUTABLE_DEFINES_FILE_SETTING],
    outputs = [EXECUTABLE_DEFINES_SETTING, EXECUTABLE_DEFINES_FILE_SETTING],
)

READ_ENV_ATTRS = {
    "env_keys": attr.string_list(
        doc = "Experimental. Dart environment keys (`String.fromEnvironment`, `int.fromEnvironment`, `bool.fromEnvironment`, `bool.hasEnvironment`) that this library and its transitive dependencies read; `\"*\"` (the default) means unknown and keeps every executable define. Generated pub spokes populate this automatically from a static scan of `lib/**/*.dart` closed over their dependencies. When `\"*\"` is omitted, `read_env` trims executable `defines` to only keys listed here, compilation fails if the module reads any other key, and analysis fails if a dependency's `env_keys` (or its `\"*\"`) are not all listed here.",
        default = ["*"],
    ),
    "_allowlist_function_transition": attr.label(
        doc = "Function-transition allowlist.",
        default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
    ),
}

DartEnvKeysInfo = provider(
    doc = "The `env_keys` of a library: the Dart environment keys it and its dependencies read.",
    fields = {"keys": "Sorted list of the keys, or `[\"*\"]` when they are not known."},
)

def env_keys_info(ctx, deps):
    """Checks that `ctx.attr.env_keys` covers every key of `deps`, and returns this library's `DartEnvKeysInfo`.

    `read_env` hands a library's dependencies the defines it kept, so a key a
    dependency reads but the library does not list would arrive unset. A
    dependency without a `DartEnvKeysInfo` counts as `"*"`.

    Args:
      ctx: The rule context of a library with `READ_ENV_ATTRS`.
      deps: The library's Dart dependencies.

    Returns:
      The library's `DartEnvKeysInfo`.
    """
    own = ctx.attr.env_keys
    if "*" in own:
        return DartEnvKeysInfo(keys = ["*"])
    for dep in deps:
        keys = dep[DartEnvKeysInfo].keys if DartEnvKeysInfo in dep else ["*"]
        missing = [key for key in keys if key not in own]
        if "*" in missing:
            fail(("%s: env_keys = %s, but the keys of its dependency %s are unknown (env_keys = [\"*\"]): " +
                  "it could read a define that %s drops. Set env_keys = [\"*\"] on %s, " +
                  "or declare the env_keys of %s.") %
                 (ctx.label, json.encode(own), dep.label, ctx.label, ctx.label, dep.label))
        if missing:
            fail(("%s: env_keys = %s leaves out %s, which the env_keys of its dependency %s hold: " +
                  "that dependency would read them unset. Add them to the env_keys of %s, " +
                  "or narrow the env_keys of %s.") %
                 (ctx.label, json.encode(own), json.encode(missing), dep.label, ctx.label, dep.label))
    return DartEnvKeysInfo(keys = sorted(own))

def merge_env_keys(own_keys, dep_key_lists = []):
    """Returns the sorted union of `own_keys` and each list in `dep_key_lists`, or `["*"]` if any holds `"*"`.

    Args:
      own_keys: List of environment key strings (or `["*"]`) read by this package.
      dep_key_lists: List of `env_keys` lists from direct dependencies.

    Returns:
      `["*"]` if `"*"` appears in `own_keys` or any dependency list, otherwise
      the sorted deduplicated list of key strings.
    """
    merged = {}
    for key in own_keys:
        if key == "*":
            return ["*"]
        merged[key] = True
    for dep_keys in dep_key_lists:
        for key in dep_keys:
            if key == "*":
                return ["*"]
            merged[key] = True
    return sorted(merged.keys())

VM_PRODUCT_SETTING = str(Label("//dart/private:vm_product"))
_IS_EXEC = "//command_line_option:is exec configuration"
_TOOL_RESET_SETTINGS = [EXECUTABLE_DEFINES_SETTING, EXECUTABLE_DEFINES_FILE_SETTING, VM_PRODUCT_SETTING, WEB_TEST_COMPILER_SETTING]

def _tool_defaults():
    return executable_defines_settings() | {VM_PRODUCT_SETTING: True, WEB_TEST_COMPILER_SETTING: "dart2js"}

def _tool_reset_impl(_settings, _attr):
    return _tool_defaults()

# The incoming transition of a rule that builds a Dart tool and nothing else
# (`dart_module_compiler`, `dart_toolchain`): back to the defaults of every
# Dart setting a closure above it sets (an executable's defines, the
# `dart.vm.product` value a test's modules compile with, and the compiler of a
# browser test), so one SDK builds
# one tool, which Bazel runs as one worker pool, for every executable. The
# exec configuration keeps such settings, unless
# `--incompatible_exclude_starlark_flags_from_exec_config`: without the reset,
# each flavour and each test configuration built every tool once more.
tool_reset = transition(
    implementation = _tool_reset_impl,
    inputs = [],
    outputs = _TOOL_RESET_SETTINGS,
)

def _exec_tool_reset_impl(settings, _attr):
    if settings[_IS_EXEC]:
        return _tool_defaults()
    return {s: settings[s] for s in _TOOL_RESET_SETTINGS}

# The incoming transition of `dart_binary`: `tool_reset` in the exec
# configuration, where a binary is a build tool (the kernel linker, the
# import check, a code generator) that no closure's environment reaches.
# A binary in the target configuration keeps the settings it is built in.
exec_tool_reset = transition(
    implementation = _exec_tool_reset_impl,
    inputs = [_IS_EXEC] + _TOOL_RESET_SETTINGS,
    outputs = _TOOL_RESET_SETTINGS,
)

def _executable_defines_transition_impl(_settings, attr):
    return executable_defines_settings(getattr(attr, "defines", None) or [])

# The `deps` edge of `dart_test`, `dart_test_kernel` and a custom executable
# rule: the target's own `defines` become the environment of its closure.
# `dart_binary` applies its own variant, which does this only when the binary
# can link modules.
executable_defines_transition = transition(
    implementation = _executable_defines_transition_impl,
    inputs = [],
    outputs = [EXECUTABLE_DEFINES_SETTING, EXECUTABLE_DEFINES_FILE_SETTING],
)

# The last line of every message about a program that web modules cannot build.
WEB_MODULES_WAY_OUT = (
    "`compiler = \"dart2js\"` on the target compiles it as one program; " +
    "`--@rules_dart//dart:web_test_compiler=dart2js` does so for every browser test."
)

def resolve_web_test_compiler(compiler, setting_value, compilation_mode):
    """The compiler of a browser test.

    Args:
      compiler: A `dart_web_test`'s `compiler` attribute value.
      setting_value: What the `//dart:web_test_compiler` build setting holds.
      compilation_mode: The compilation mode of the test.

    Returns:
      "dart2js" or "dartdevc". What the target says wins. Else it is the
      setting, except under `-c opt`, which asks for the code that ships:
      `dartdevc` has no optimized form.
    """
    if compiler != "auto":
        return compiler
    return "dart2js" if compilation_mode == "opt" else setting_value

_COMPILATION_MODE = "//command_line_option:compilation_mode"

def _web_test_deps_transition_impl(settings, attr):
    unchanged = {s: settings[s] for s in _WEB_TEST_DEPS_SETTINGS}
    compiler = resolve_web_test_compiler(attr.compiler, settings[WEB_TEST_COMPILER_SETTING], settings[_COMPILATION_MODE])
    if compiler != "dartdevc":
        return unchanged
    return executable_defines_settings(attr.defines) | {WEB_TEST_COMPILER_SETTING: compiler}

_WEB_TEST_DEPS_SETTINGS = [EXECUTABLE_DEFINES_SETTING, EXECUTABLE_DEFINES_FILE_SETTING, WEB_TEST_COMPILER_SETTING]

# The `deps` edge of `dart_web_test`. On web modules the test's own `defines`
# become the environment of its closure, and the setting tells
# `dart_web_module_aspect` to compile. Under dart2js nothing changes, so the
# closure stays in the configuration of the test.
web_test_deps_transition = transition(
    implementation = _web_test_deps_transition_impl,
    inputs = [_COMPILATION_MODE] + _WEB_TEST_DEPS_SETTINGS,
    outputs = _WEB_TEST_DEPS_SETTINGS,
)

_VM_PRODUCT_SETTING = "//dart/private:vm_product"

# The configuration of a `dart_web_test`. A `dart_test_group` turns the setting
# off for its VM tests. It means nothing to a browser test, whose modules would
# be compiled once more for a group. On its own the test keeps its configuration.
web_test_transition = transition(
    implementation = lambda _settings, _attr: {_VM_PRODUCT_SETTING: True},
    inputs = [],
    outputs = [_VM_PRODUCT_SETTING],
)

WEB_TEST_COMPILER_ATTR = {
    "_web_test_compiler_setting": attr.label(
        doc = "The `//dart:web_test_compiler` setting.",
        default = Label("//dart:web_test_compiler"),
        providers = [BuildSettingInfo],
    ),
}

EXECUTABLE_DEFINES_ATTRS = {
    "_executable_dart_defines": attr.label(
        doc = "The private //dart/private:executable_dart_defines setting: the environment of the executable whose closure this is.",
        default = Label("//dart/private:executable_dart_defines"),
        providers = [BuildSettingInfo],
    ),
    "_executable_dart_defines_file": attr.label(
        doc = "The private //dart/private:executable_dart_defines_file setting: the defines file of the executable whose closure this is.",
        default = Label("//dart/private:executable_dart_defines_file"),
        providers = [DartDefinesInfo],
    ),
}

def executable_dart_defines(ctx):
    """The executable environment this configuration carries.

    Args:
      ctx: A rule or aspect context carrying `EXECUTABLE_DEFINES_ATTRS`.

    Returns:
      struct(defines, flagfile): the canonical defines and the defines File (or None).
    """
    if not hasattr(ctx.attr, "_executable_dart_defines"):
        return struct(defines = [], flagfile = None)
    return struct(
        defines = ctx.attr._executable_dart_defines[BuildSettingInfo].value,
        flagfile = ctx.attr._executable_dart_defines_file[DartDefinesInfo].flagfile,
    )

LIBRARY_VM_MODULES_ATTR = {
    "_library_vm_modules": attr.label(
        doc = "The //dart:library_vm_modules build setting controlling eager VM module providers on dart_library.",
        default = Label("//dart:library_vm_modules"),
        providers = [BuildSettingInfo],
    ),
}

def library_vm_modules_enabled(ctx):
    """Whether `dart_library` should eagerly attach its own VM module providers.

    Args:
      ctx: The `dart_library` rule context carrying `LIBRARY_VM_MODULES_ATTR`.

    Returns:
      True when `//dart:library_vm_modules` is enabled (the default), False otherwise.
    """
    return ctx.attr._library_vm_modules[BuildSettingInfo].value
