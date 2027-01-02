"""`web_modules_test`: a browser test whose web modules are compiled elsewhere.

`dart_web_test` compiles its suite itself. This rule only runs one: it is what
the tests of the page and the server use, with modules compiled by the SDK's own
`dartdevc`.
"""

load("//dart/private:common.bzl", "collect_packages", "runfiles_path")
load("//dart/private:dart_web_test.bzl", "DART_WEB_TEST_RUN_ATTRS", "web_test_providers")
load("//dart/private:web_modules.bzl", "DartWebModuleSdkInfo", "write_web_modules_spec")

visibility(["//dart/..."])

def _web_modules_test_impl(ctx):
    program = write_web_modules_spec(
        ctx,
        entry = ctx.attr.entry,
        modules = depset(transitive = [m[DefaultInfo].files for m in ctx.attr.modules], order = "postorder"),
        sdk = ctx.attr.sdk[DartWebModuleSdkInfo],
    )
    return web_test_providers(
        ctx,
        collect_packages(ctx.attr.deps),
        program_env = {"RULES_DART_TEST_WEB_MODULES": runfiles_path(program.spec, ctx.workspace_name)},
        program_files = depset([program.spec], transitive = [program.files]),
    )

web_modules_test = rule(
    implementation = _web_modules_test_impl,
    attrs = DART_WEB_TEST_RUN_ATTRS | {
        "entry": attr.string(
            doc = "The URI of the library that starts the suite under `package:test`'s browser bootstrap.",
            mandatory = True,
        ),
        "modules": attr.label_list(
            doc = "The web module directories of the program, dependencies first.",
            mandatory = True,
        ),
        "sdk": attr.label(
            doc = "The SDK files the page loads before the modules.",
            default = Label("//dart/internal:web_module_sdk"),
            providers = [DartWebModuleSdkInfo],
        ),
    },
    test = True,
    toolchains = ["//dart:toolchain_type"],
    doc = "Runs a `package:test` suite that is already compiled to web modules in the pinned headless Chrome.",
)
