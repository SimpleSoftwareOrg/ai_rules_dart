"""Executable rule `flutter_macos_notarize` for Apple notarization and stapling."""

load("@rules_apple//apple:providers.bzl", "AppleBundleInfo")
load("@rules_dart//dart:utils.bzl", "runfiles_path")
load("//flutter:providers.bzl", "FlutterBundleInfo")
load("//flutter/private:build_mode.bzl", "BUILD_MODE_ATTR", "BuildModeInfo")
load("//flutter/private:debug_guard.bzl", "ship_refusal")
load("//flutter/private:flutter_bundle_info.bzl", "apple_flutter_bundle_aspect", "flutter_app_mode")

visibility(["//flutter/..."])

def _resolve_bundle_file(ctx):
    app = ctx.attr.app
    if AppleBundleInfo in app and app[AppleBundleInfo].archive != None:
        return app[AppleBundleInfo].archive
    if FlutterBundleInfo in app and app[FlutterBundleInfo].bundle != None:
        return app[FlutterBundleInfo].bundle
    for f in ctx.files.app:
        if f.extension == "zip" or f.basename.endswith(".app"):
            return f
    fail("%s: `app` (%s) provides no .zip archive or .app bundle." % (ctx.label, app.label))

def _flutter_macos_notarize_impl(ctx):
    bundle_file = _resolve_bundle_file(ctx)
    exe_name = ctx.label.name + (".exe" if ctx.executable._tool.basename.endswith(".exe") else "")
    executable = ctx.actions.declare_file(exe_name)
    ctx.actions.symlink(
        output = executable,
        target_file = ctx.executable._tool,
        is_executable = True,
    )

    runfiles = ctx.runfiles(files = [bundle_file]).merge(
        ctx.attr._tool[DefaultInfo].default_runfiles,
    )
    environment = {"MACOS_NOTARIZE_APP": runfiles_path(bundle_file, ctx.workspace_name)}
    refusal = ship_refusal(ctx.label, ctx.attr.app.label, flutter_app_mode(ctx.attr.app), ctx.attr._build_mode[BuildModeInfo])
    if refusal:
        environment["MACOS_NOTARIZE_REFUSAL"] = refusal
    return [
        DefaultInfo(executable = executable, runfiles = runfiles),
        RunEnvironmentInfo(environment = environment),
    ]

flutter_macos_notarize = rule(
    implementation = _flutter_macos_notarize_impl,
    executable = True,
    attrs = {
        "app": attr.label(
            mandatory = True,
            allow_files = [".zip"],
            aspects = [apple_flutter_bundle_aspect],
            doc = "The signed macOS app target to notarize (a `flutter_macos_app` or `macos_application`).",
        ),
        "_tool": attr.label(
            default = Label("//flutter/private/tools:macos_notarize"),
            executable = True,
            cfg = "exec",
            doc = "Host notarization and stapling launcher.",
        ),
    } | BUILD_MODE_ATTR,
    doc = """Notarizes and staples a signed macOS app bundle using `xcrun notarytool` and `xcrun stapler`.

Run via `bazel run` (never executed as a build action, because notarization
requires network access and an Apple Developer keychain profile):

```sh
bazel run -c opt //:notarize -- --keychain-profile my-profile --output dist/
```

Before uploading, verifies that the `.app` and all nested binaries carry the
Hardened Runtime flag, a non-adhoc signature, and a secure timestamp. Uses only
`--keychain-profile` (from `xcrun notarytool store-credentials`); no passwords,
Apple IDs, or API keys are accepted as attributes, flags, or action env vars.

A debug app is refused when the command runs: `bazel test //...` stays green.

Pass `--dry-run` to run all pre-upload `codesign` checks and print the exact
`ditto`, `notarytool`, and `stapler` commands without uploading.

See [macOS notarization and DMG guide](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/macos-notarization.md).""",
)
