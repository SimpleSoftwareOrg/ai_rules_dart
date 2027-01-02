"""Distribution rule that copies packaged Flutter release outputs into one folder."""

load("@platforms//host:constraints.bzl", "HOST_CONSTRAINTS")
load("@rules_apple//apple:providers.bzl", "AppleBundleInfo")
load("@rules_dart//dart:utils.bzl", "runfiles_path")
load("//flutter:providers.bzl", "FlutterBundleInfo", "FlutterWebInfo")
load("//flutter/private:build_mode.bzl", "BUILD_MODE_ATTR", "BuildModeInfo")
load("//flutter/private:debug_guard.bzl", "ship_refusal", "unoptimized_wasm_refusal")
load(
    "//flutter/private:flutter_bundle_info.bzl",
    "apple_flutter_bundle_aspect",
    "extract_flutter_bundle_info",
)

visibility(["//flutter/..."])

_PLATFORM_TOKENS = {
    "android": "android",
    "darwin": "macos",
    "ios": "ios",
    "linux": "linux",
    "macos": "macos",
    "web": "web",
    "win": "windows",
    "win64": "windows",
    "windows": "windows",
}

_REQUIRED_HOST_OS = {
    "ios": "macos",
    "linux": "linux",
    "macos": "macos",
    "windows": "windows",
}

def host_os_from_constraints(host_constraints = HOST_CONSTRAINTS):
    """Returns the host OS name (`linux`, `macos`, `windows`, or None) from constraints.

    Args:
      host_constraints: Iterable of constraint value strings, defaulting to
        `HOST_CONSTRAINTS` (`@platforms//host:constraints.bzl`).

    Returns:
      The host OS name string, or `None` when unknown.
    """
    if "@platforms//os:linux" in host_constraints:
        return "linux"
    if "@platforms//os:macos" in host_constraints or "@platforms//os:osx" in host_constraints:
        return "macos"
    if "@platforms//os:windows" in host_constraints:
        return "windows"
    return None

def platform_for_dist_key(key):
    """Infers the target platform name from a `flutter_dist.outputs` key.

    Args:
      key: Distribution key such as `"linux"`, `"ios"`, or `"android-prod"`.

    Returns:
      Normalized platform string (`"android"`, `"ios"`, `"linux"`, `"macos"`,
      `"web"`, `"windows"`), or `None` when generic/unrecognized.
    """
    head = key.split("-")[0].split("_")[0].lower()
    return _PLATFORM_TOKENS.get(head)

def filter_dist_outputs(outputs, host_constraints = HOST_CONSTRAINTS):
    """Partitions `outputs` into host-buildable entries and skipped notices.

    Args:
      outputs: Dict mapping output keys to target labels.
      host_constraints: Constraint list representing the execution host.

    Returns:
      A struct with `included` (dict[str, label]) and `skipped` (list[str]).
    """
    host_os = host_os_from_constraints(host_constraints)
    included = {}
    skipped = []
    for key in sorted(outputs.keys()):
        target = outputs[key]
        platform = platform_for_dist_key(key)
        required = _REQUIRED_HOST_OS.get(platform)
        if required != None and required != host_os:
            skipped.append(
                "'%s' (%s: requires %s host, current host is %s)" %
                (key, str(target), required, host_os or "unknown"),
            )
        else:
            included[key] = target
    return struct(included = included, skipped = skipped)

def _version_entry(value, workspace_name):
    if value == None:
        return None, None
    if type(value) == "File":
        return None, runfiles_path(value, workspace_name)
    return value, None

def _refusal(ctx, target, info):
    """Why `target` must not be shipped, or `""`."""
    if info.platform == "android":
        # The variant of an Android app names its mode, so a debug one was asked for.
        return ""

    # The provider is public: a rule of a user may make one without this newer field.
    if FlutterWebInfo in target and getattr(target[FlutterWebInfo], "unoptimized_wasm", False):
        return unoptimized_wasm_refusal(ctx.label, target.label)
    return ship_refusal(
        ctx.label,
        target.label,
        info.mode,
        ctx.attr._build_mode[BuildModeInfo],
        only_unasked = True,
    )

def _flutter_dist_impl(ctx):
    tool = ctx.attr._tool
    is_windows = ctx.target_platform_has_constraint(
        ctx.attr._windows_constraint[platform_common.ConstraintValueInfo],
    )
    executable = ctx.actions.declare_file(
        ctx.label.name + (".exe" if is_windows else ""),
    )
    ctx.actions.symlink(
        output = executable,
        target_file = tool[DefaultInfo].files_to_run.executable,
        is_executable = True,
    )

    workspace_name = ctx.workspace_name
    runfile_items = []
    seen_files = {}

    def _add_runfile(f):
        if f != None and f not in seen_files:
            seen_files[f] = True
            runfile_items.append(f)

    artifacts = []
    for key, target in zip(ctx.attr.output_keys, ctx.attr.output_targets):
        info = extract_flutter_bundle_info(ctx, target)
        _add_runfile(info.bundle)

        build_name, version_file_name = _version_entry(info.build_name, workspace_name)
        build_number, version_file_num = _version_entry(info.build_number, workspace_name)
        version_file_path = version_file_name or version_file_num
        if type(info.build_name) == "File":
            _add_runfile(info.build_name)
        if type(info.build_number) == "File":
            _add_runfile(info.build_number)

        artifacts.append({
            "key": key,
            "platform": info.platform,
            "mode": info.mode,
            "refusal": _refusal(ctx, target, info),
            "bundle": runfiles_path(info.bundle, workspace_name),
            "is_directory": info.bundle.is_directory,
            "build_name": build_name,
            "build_number": build_number,
            "version_file": version_file_path,
        })

    symbol_paths = []
    if ctx.attr.symbols != None:
        # lint-allow: depset-flatten user-supplied symbols target passed to dist
        for sym_file in ctx.files.symbols:
            _add_runfile(sym_file)
            symbol_paths.append(runfiles_path(sym_file, workspace_name))

    config_file = ctx.actions.declare_file(ctx.label.name + "_dist_config.json")
    _add_runfile(config_file)
    ctx.actions.write(
        output = config_file,
        content = json.encode({
            "app_name": ctx.attr.app_name,
            "artifacts": artifacts,
            "symbols": symbol_paths,
            "skipped": ctx.attr.skipped,
        }) + "\n",
    )

    runfiles = ctx.runfiles(files = runfile_items)
    runfiles = runfiles.merge(tool[DefaultInfo].default_runfiles)

    return [
        DefaultInfo(executable = executable, runfiles = runfiles),
        RunEnvironmentInfo(environment = {
            "FLUTTER_DIST_CONFIG": runfiles_path(config_file, workspace_name),
        }),
    ]

_flutter_dist_rule = rule(
    implementation = _flutter_dist_impl,
    executable = True,
    attrs = {
        "app_name": attr.string(
            doc = "Application name prefix used for copied distribution outputs.",
            mandatory = True,
        ),
        "output_keys": attr.string_list(
            doc = "Distribution keys aligned with `output_targets`.",
        ),
        "output_targets": attr.label_list(
            doc = "Host-compatible bundle targets providing `FlutterBundleInfo` or `AppleBundleInfo`.",
            providers = [[FlutterBundleInfo], [AppleBundleInfo]],
            aspects = [apple_flutter_bundle_aspect],
        ),
        "skipped": attr.string_list(
            doc = "Outputs filtered out by the macro because the current host OS cannot build them.",
        ),
        "symbols": attr.label(
            doc = "Optional symbols target (archive or symbol files) copied alongside the bundles.",
            allow_files = True,
        ),
        "_tool": attr.label(
            doc = "Executable `flutter_dist` binary that copies outputs and writes manifests.",
            default = Label("//flutter/private/tools:flutter_dist"),
            executable = True,
            cfg = "exec",
        ),
        "_windows_constraint": attr.label(
            doc = "Windows platform constraint selecting the `.exe` launcher output.",
            default = "@platforms//os:windows",
        ),
    } | BUILD_MODE_ATTR,
    doc = "Internal executable rule backing `flutter_dist`.",
)

_INTERNAL_DIST_KWARGS = ("output_keys", "output_targets", "skipped")

def flutter_dist_error(name, kwargs):
    """Returns an error message if `kwargs` sets hidden `flutter_dist` attrs, else `None`.

    Args:
        name: Name of the `flutter_dist` target being validated.
        kwargs: Dict of keyword arguments passed to `flutter_dist`.

    Returns:
        An error message string if a reserved attribute was set, or `None`.
    """
    for reserved in _INTERNAL_DIST_KWARGS:
        if reserved in kwargs:
            return "flutter_dist(%r): `%s` is internal and cannot be set" % (name, reserved)
    return None

def flutter_dist(name, app_name = None, outputs = {}, symbols = None, **kwargs):
    """Collects packaged Flutter build outputs and symbols into one folder with stable names.

    Run with:

        bazel run -c opt //:dist -- --out dist

    Each output is copied to `<out>/<app>-<key>-<mode>-<version>_<number>.<ext>`
    (with `+` replaced by `_`). Directory outputs (such as Linux, Windows, or
    Web bundles) are copied as writable folders with symlinks resolved and
    executable bits preserved. Writes `manifest.json` and `SHA256SUMS`.

    A debug output that nobody asked for (no `-c`, see `//flutter:fastbuild_mode`) is refused when `dist` runs; with
    `-c dbg` it is copied, with `debug` in its name.

    Targets whose platform cannot be built on the current host (decided from
    `HOST_CONSTRAINTS` rather than `select()`) are omitted from the build graph
    and logged when `dist` runs. Pass `--add key=path` on the command line to
    include externally signed outputs (such as a signed Android `.aab`).

    Args:
        name: Name of the runnable `flutter_dist` target.
        app_name: Application name prefix in copied filenames. Defaults to `name`.
        outputs: Dict mapping output keys (such as `"android"`, `"ios"`,
            `"linux"`, `"android-prod"`) to bundle targets (`flutter_linux_app`,
            `flutter_windows_app`, `flutter_web_app`, `flutter_android_app` /
            APK / AAB / AAR, `flutter_ios_app`, `flutter_macos_app`, or
            `flutter_bundle_info`).
        symbols: Optional symbols target (e.g. a symbols `.zip` or symbol
            filegroup) to copy alongside the application bundles.
        **kwargs: Additional common attributes forwarded to the underlying rule
            (such as `tags`, `visibility`, `testonly`).
    """
    if type(outputs) != "dict":
        fail("flutter_dist(%r): `outputs` must be a dict mapping keys to target labels" % name)

    err = flutter_dist_error(name, kwargs)
    if err != None:
        fail(err)

    filtered = filter_dist_outputs(outputs, HOST_CONSTRAINTS)
    keys = sorted(filtered.included.keys())
    targets = [filtered.included[k] for k in keys]

    # `output_keys`, `output_targets`, and `skipped` are internal attributes set
    # by the macro. Naming them next to a copy of `kwargs` keeps them out of
    # the public API (`docs/public_api_test.py` excludes such keywords).
    rule_kwargs = {k: v for k, v in kwargs.items()}
    _flutter_dist_rule(
        name = name,
        app_name = app_name or name,
        output_keys = keys,
        output_targets = targets,
        symbols = symbols,
        skipped = filtered.skipped,
        **rule_kwargs
    )
