"""Web modules compiled by the SDK's own `dartdevc`, and tests that run on them.

They stand in for the modules of the ruleset's compiler, so the page and the
server are tested with what the SDK's compiler writes.
"""

load("@rules_dart//dart:defs.bzl", "dart_web_test")
load("@rules_dart//dart:providers.bzl", "DartInfo")
load("@rules_dart//dart:utils.bzl", "collect_packages", "collect_transitive_srcs", "generate_package_config")
load("@rules_dart//dart/internal:web_modules.bzl", "web_modules_test")  # buildifier: disable=bzl-visibility

_StockModuleInfo = provider(
    doc = "A module of the stock compiler and the modules it needs.",
    fields = {
        "outlines": "depset[File]: The outline of this module and of every module below it.",
    },
)

_SCHEME = "org-dartlang-app"

def _stock_module_impl(ctx):
    sdk = ctx.toolchains["@rules_dart//dart:toolchain_type"].dart_sdk_info
    package_config = ctx.actions.declare_file(ctx.label.name + ".package_config.json")
    sources = collect_transitive_srcs(ctx.attr.deps)
    ctx.actions.write(
        package_config,
        generate_package_config(collect_packages(ctx.attr.deps), sources.to_list(), package_config),
    )
    uris = list(ctx.attr.uris)
    srcs = list(ctx.files.srcs)
    if ctx.file.main:
        main = ctx.file.main
        bootstrap = ctx.actions.declare_file(main.short_path + ".browser_test.dart")
        ctx.actions.write(bootstrap, """\
import 'package:test/src/bootstrap/browser.dart';

import '%s' as test;

void main() {
  internalBootstrapBrowserTest(() => test.main);
}
""" % main.basename)
        srcs += [main, bootstrap]
        uris += ["%s:///%s" % (_SCHEME, f.short_path) for f in [main, bootstrap]]

    module = ctx.actions.declare_directory(ctx.label.name + ".web.jsmod")
    outline = ctx.actions.declare_file(ctx.label.name + ".dill")
    outlines = depset(transitive = [m[_StockModuleInfo].outlines for m in ctx.attr.modules])
    args = ctx.actions.args()
    args.add("--sdk", sdk.dart.dirname + "/..")
    args.add("--packages", package_config)
    args.add("--name", ctx.label.name)
    args.add("--root", ".")
    args.add("--root", ctx.bin_dir.path)
    args.add_all(outlines, before_each = "--summary")
    args.add("--outline", outline)
    args.add_all([module], before_each = "--output", expand_directories = False)
    args.add_all(uris)
    ctx.actions.run(
        executable = ctx.executable._tool,
        arguments = [args],
        inputs = depset([package_config] + srcs, transitive = [sources, outlines, sdk.tool_files]),
        outputs = [module, outline],
        mnemonic = "StockWebModule",
    )
    return [
        DefaultInfo(files = depset([module])),
        _StockModuleInfo(outlines = depset([outline], transitive = [outlines])),
    ]

stock_module = rule(
    implementation = _stock_module_impl,
    attrs = {
        "deps": attr.label_list(
            doc = "The Dart libraries the sources import.",
            providers = [DartInfo],
        ),
        "main": attr.label(
            doc = "A test file. It and its browser bootstrap become part of the module.",
            allow_single_file = [".dart"],
        ),
        "modules": attr.label_list(
            doc = "The modules that hold the libraries this one only imports.",
            providers = [_StockModuleInfo],
        ),
        "srcs": attr.label_list(
            doc = "Further files of the test.",
            allow_files = [".dart"],
        ),
        "uris": attr.string_list(
            doc = "The libraries to compile.",
        ),
        "_tool": attr.label(
            default = "//fixture:stock_module",
            executable = True,
            cfg = "exec",
        ),
    },
    doc = "Compiles libraries, with every library they import that no other module holds, to a web module.",
    toolchains = ["@rules_dart//dart:toolchain_type"],
)

def both_ways_test(name, main, modules, deps, tags = []):
    """One suite as `<name>` (dart2js) and as `<name>_on_modules`.

    Args:
      name: The name of the dart2js test.
      main: The test file.
      modules: The modules of the libraries the test imports.
      deps: The Dart libraries the test imports.
      tags: The tags of both tests.
    """
    dart_web_test(
        name = name,
        size = "small",
        main = main,
        pubspec = "pubspec.yaml",
        tags = tags,
        deps = deps,
    )
    stock_module(
        name = name + "_module",
        testonly = True,
        main = main,
        modules = modules,
        deps = deps,
    )
    web_modules_test(
        name = name + "_on_modules",
        size = "small",
        entry = "%s:///%s.browser_test.dart" % (_SCHEME, main),
        main = main,
        modules = modules + [name + "_module"],
        pubspec = "pubspec.yaml",
        tags = tags,
        deps = deps,
    )
