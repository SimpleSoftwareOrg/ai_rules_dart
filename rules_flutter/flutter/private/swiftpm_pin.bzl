"""The pin step of the SwiftPM model as a runnable target."""

load("@rules_dart//dart:utils.bzl", "runfiles_path")

def _flutter_swiftpm_pin_impl(ctx):
    executable = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.symlink(output = executable, target_file = ctx.executable._tool, is_executable = True)
    return [
        DefaultInfo(
            executable = executable,
            runfiles = ctx.runfiles(files = [ctx.file._cli_info]).merge(ctx.attr._tool[DefaultInfo].default_runfiles),
        ),
        RunEnvironmentInfo(environment = {
            "SWIFTPM_PIN_CLI_INFO": runfiles_path(ctx.file._cli_info, ctx.workspace_name),
        }),
    ]

_flutter_swiftpm_pin = rule(
    implementation = _flutter_swiftpm_pin_impl,
    executable = True,
    attrs = {
        "_cli_info": attr.label(default = Label("@flutter_cli_sdk//:cli_info.json"), allow_single_file = True),
        "_tool": attr.label(default = Label("//tools/swiftpm_pin"), executable = True, cfg = "target"),
    },
    doc = "Runs the SwiftPM pin tool; see `flutter_swiftpm_pin`.",
)

def flutter_swiftpm_pin(name = "swiftpm_pin", out = "swiftpm_model.json", host_inputs = [], host_env = [], resolved = None, platform = "ios", extra_products = {}, **kwargs):
    """`bazel run //:swiftpm_pin`: SwiftPM evaluates the app's packages, once.

    Call it in the BUILD file beside the app's `pubspec.yaml`. Running it resolves and evaluates the
    Swift packages of the plugins that have a `Package.swift` for `platform` (`ios` or `macos`:
    `swift package resolve`, `dump-package`, `describe`, `show-dependencies`), merges what they
    report, and writes `out`: every package the plugins reach with its source, targets, settings,
    dependencies and resources, with no absolute path. Check that file in, with the app's
    `Package.resolved`. Needs a Swift toolchain (macOS). An app without the file builds as before;
    `swift_package_*` is not touched.

    Packages are evaluated in parallel and the result is cached by manifest and revision: pinning
    again evaluates nothing, and after one package changed, only that one.

    `bazel run //:swiftpm_pin -- --check` fails, naming the first stale file, when a plugin's
    `Package.swift`, `Package.resolved`, a `host_inputs` file or `extra_products` changed; when `swift`
    is on the host, it also compares `toolchain.swift` with `swift --version` (warning by default,
    failing with `--swift-version-check=error`, skipping with `--swift-version-check=off`). See
    docs/swiftpm-model.md.

    A manifest that reads the host (environment, files outside its package) gives a result that
    depends on it. The pin cannot discover that: declare the files in `host_inputs` and the variable
    names in `host_env`. A manifest that reads the host without a declaration is not detected.

    Args:
      name: target name; `swiftpm_pin` is what messages name.
      out: the model file, relative to this package. Defaults to `"swiftpm_model.json"` for
        `platform = "ios"` and `"swiftpm_model_macos.json"` for `platform = "macos"`.
      host_inputs: files a manifest reads outside its package, `"app:<path>"` (relative to the app) or
        `"flutter_pub:<plugin>:<path>"`; hashed into the model and by `--check`.
      host_env: names of the environment variables a manifest reads; recorded in the model.
      resolved: the app's `Package.resolved`, relative to this package; by default the one Xcode writes
        under `<platform>/Runner.xcworkspace`.
      platform: Apple platform to pin (`"ios"` default, or `"macos"`).
      extra_products: extra SwiftPM products to resolve, as `{<package identity>: [<product>, ...]}`: from
        packages that a plugin brings in, or from packages of the app's own Xcode project, which its
        `Package.resolved` lists. Each product becomes `@<hub>//spm/<identity>:<product>`.
      **kwargs: common attributes (`tags`, `visibility`).
    """
    if platform not in ("ios", "macos"):
        fail("flutter_swiftpm_pin: platform must be 'ios' or 'macos', got %r." % platform)
    if type(extra_products) != "dict":
        fail("flutter_swiftpm_pin(name = %r): extra_products must be a dict mapping package identity to list of product names." % name)
    model_out = "swiftpm_model_macos.json" if (platform == "macos" and out == "swiftpm_model.json") else out
    package = native.package_name()
    args = [
        "--app",
        package or ".",
        "--out",
        model_out,
        "--platform",
        platform,
        "--target",
        "//%s:%s" % (package, name),
    ]
    for entry in host_inputs:
        args += ["--host-input", entry]
    for variable in host_env:
        args += ["--host-env", variable]
    if resolved:
        args += ["--resolved", resolved]
    for identity in sorted(extra_products.keys()):
        if type(identity) != "string" or not identity or ":" in identity:
            fail("flutter_swiftpm_pin(name = %r): extra_products key %r must be a non-empty SwiftPM package identity without ':'." % (name, identity))
        products = extra_products[identity]
        if type(products) != "list":
            fail("flutter_swiftpm_pin(name = %r): extra_products[%r] must be a list of product names." % (name, identity))
        for product in sorted(products):
            if type(product) != "string" or not product:
                fail("flutter_swiftpm_pin(name = %r): extra_products[%r] product %r must be a non-empty string." % (name, identity, product))
            args += ["--extra-product", "%s:%s" % (identity, product)]
    _flutter_swiftpm_pin(name = name, args = args, **kwargs)
