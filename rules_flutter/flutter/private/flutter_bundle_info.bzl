"""Helper and Apple adapter rule producing `FlutterBundleInfo`."""

load("@rules_apple//apple:providers.bzl", "AppleBundleInfo", "AppleBundleVersionInfo", "AppleDsymBundleInfo")
load("//flutter:providers.bzl", "FlutterApplicationInfo", "FlutterBundleInfo")
load("//flutter/private:build_mode.bzl", "BUILD_MODE_ATTR")
load("//flutter/private:common.bzl", "flutter_build_mode")

visibility(["//flutter/..."])

_AppleFlutterAppInfo = provider(
    doc = "Internal aspect carrier forwarding `FlutterApplicationInfo` and `AppleBundleVersionInfo` through `rules_apple` targets.",
    fields = {
        "application": "FlutterApplicationInfo or None",
        "version_file": "File or None",
    },
)

def make_flutter_bundle_info(
        *,
        platform,
        bundle,
        mode = None,
        executable_path = None,
        app_name = None,
        application_id = None,
        build_name = None,
        build_number = None,
        version_file = None,
        symbols = None,
        application = None):
    """Builds a `FlutterBundleInfo` provider from platform packaging values.

    Args:
      platform: Target platform string (`"android"`, `"ios"`, `"macos"`,
        `"linux"`, `"windows"`, `"web"`).
      bundle: Packaged `File` (directory tree artifact, archive, or binary).
      mode: Optional build mode override (`"debug"`, `"profile"`, `"release"`).
        Defaults to `application.mode` when `application` is provided, else
        `"release"`.
      executable_path: Path of the main executable inside `bundle`, or `None`.
      app_name: Application display/binary name, or `None`.
      application_id: Platform bundle/application id, or `None`.
      build_name: Explicit version name `str` when known at analysis time.
      build_number: Explicit build number `str` when known at analysis time.
      version_file: Version JSON `File` fallback when `application` is `None`.
      symbols: `depset[File]` of debug symbol artifacts, defaulting to
        `application.debug_info` (or an empty depset).
      application: Underlying `FlutterApplicationInfo`, or `None`.

    Returns:
      A `FlutterBundleInfo` provider instance.
    """
    resolved_mode = mode if mode else (application.mode if application else "release")
    fallback_version_file = application.version_file if application else version_file
    resolved_build_name = (
        (build_name or None) or
        ((application.build_name_override or None) if application else None) or
        fallback_version_file
    )
    resolved_build_number = (
        (build_number or None) or
        ((application.build_number_override or None) if application else None) or
        fallback_version_file
    )
    resolved_symbols = symbols if symbols != None else (application.debug_info if application else depset())
    return FlutterBundleInfo(
        platform = platform,
        mode = resolved_mode,
        bundle = bundle,
        executable_path = executable_path or None,
        app_name = app_name or None,
        application_id = application_id or None,
        build_name = resolved_build_name,
        build_number = resolved_build_number,
        symbols = resolved_symbols,
        application = application,
    )

def _iter_attr_targets(ctx, attr_name):
    value = getattr(ctx.rule.attr, attr_name, None)
    if value == None:
        return []
    val_type = type(value)
    if val_type == "list":
        return value
    if val_type == "dict":
        return value.keys()
    return [value]

def _apple_flutter_bundle_aspect_impl(target, ctx):
    app_info = target[FlutterApplicationInfo] if FlutterApplicationInfo in target else None
    version_file = target[AppleBundleVersionInfo].version_file if AppleBundleVersionInfo in target else None
    for attr_name in ("version", "deps", "additional_contents", "application", "framework_imports"):
        for dep in _iter_attr_targets(ctx, attr_name):
            if type(dep) != "Target" or _AppleFlutterAppInfo not in dep:
                continue
            carrier = dep[_AppleFlutterAppInfo]
            if app_info == None and carrier.application != None:
                app_info = carrier.application
            if version_file == None and carrier.version_file != None:
                version_file = carrier.version_file
        if app_info != None and version_file != None:
            break
    if app_info == None and version_file == None:
        return []
    return [_AppleFlutterAppInfo(application = app_info, version_file = version_file)]

apple_flutter_bundle_aspect = aspect(
    implementation = _apple_flutter_bundle_aspect_impl,
    attr_aspects = ["version", "deps", "additional_contents", "application", "framework_imports"],
)

def _apple_executable_path(apple):
    if not apple.executable_name:
        return None
    bundle_dir = "%s%s" % (apple.bundle_name, apple.bundle_extension)
    if apple.platform_type == "macos":
        return "%s/Contents/MacOS/%s" % (bundle_dir, apple.executable_name)
    if apple.platform_type == "ios":
        return "Payload/%s/%s" % (bundle_dir, apple.executable_name)
    return "%s/%s" % (bundle_dir, apple.executable_name)

def extract_flutter_bundle_info(ctx, app_target):
    """Returns `FlutterBundleInfo` for `app_target`, adapting `AppleBundleInfo` when needed.

    Args:
      ctx: Rule context (must declare `BUILD_MODE_ATTR` when adapting Apple bundles).
      app_target: A `Target` providing `FlutterBundleInfo` or `AppleBundleInfo`.

    Returns:
      A `FlutterBundleInfo` provider instance.
    """
    if FlutterBundleInfo in app_target:
        return app_target[FlutterBundleInfo]

    apple = app_target[AppleBundleInfo]
    carrier = app_target[_AppleFlutterAppInfo] if _AppleFlutterAppInfo in app_target else None
    app_info = carrier.application if carrier else None
    version_file = carrier.version_file if carrier else None

    symbol_sets = []
    if AppleDsymBundleInfo in app_target:
        symbol_sets.append(app_target[AppleDsymBundleInfo].transitive_dsyms)
    if app_info and app_info.debug_info:
        symbol_sets.append(app_info.debug_info)

    return make_flutter_bundle_info(
        platform = apple.platform_type,
        mode = app_info.mode if app_info else flutter_build_mode(ctx),
        bundle = apple.archive,
        executable_path = _apple_executable_path(apple),
        app_name = apple.bundle_name,
        application_id = apple.bundle_id,
        version_file = version_file,
        symbols = depset(transitive = symbol_sets),
        application = app_info,
    )

def flutter_app_mode(app_target):
    """The build mode of the Flutter app in `app_target`.

    Args:
      app_target: Any target, seen with `apple_flutter_bundle_aspect`.

    Returns:
      `"debug"`, `"profile"` or `"release"`, or `None` when the target shows no Flutter app.
    """
    if FlutterBundleInfo in app_target:
        return app_target[FlutterBundleInfo].mode
    if _AppleFlutterAppInfo in app_target and app_target[_AppleFlutterAppInfo].application:
        return app_target[_AppleFlutterAppInfo].application.mode
    return None

def _flutter_bundle_info_impl(ctx):
    info = extract_flutter_bundle_info(ctx, ctx.attr.app)
    return [
        DefaultInfo(files = depset([info.bundle])),
        info,
    ]

# rule_test_coverage: no-actions
flutter_bundle_info = rule(
    implementation = _flutter_bundle_info_impl,
    doc = """Experimental. Adapts an iOS or macOS `rules_apple` bundle (`flutter_ios_app`, \
`flutter_macos_app`, `ios_application`, `macos_application`) to provide \
`FlutterBundleInfo`.

Wraps no build rules of its own so `bazel run` on `ios_application` and \
`macos_application` stays untouched; also forwards an existing `FlutterBundleInfo` \
when given a Linux, Windows, Web, or Android bundle target.""",
    attrs = {
        "app": attr.label(
            doc = "Application target providing `AppleBundleInfo` or `FlutterBundleInfo`.",
            mandatory = True,
            providers = [[AppleBundleInfo], [FlutterBundleInfo]],
            aspects = [apple_flutter_bundle_aspect],
        ),
    } | BUILD_MODE_ATTR,
)
