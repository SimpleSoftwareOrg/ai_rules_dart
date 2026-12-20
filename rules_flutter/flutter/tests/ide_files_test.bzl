"""Analysis tests for `@rules_flutter//flutter:ide.bzl%flutter_ide_files`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//flutter:defs.bzl", "flutter_application", "flutter_library", "flutter_test")
load("//flutter:ide.bzl", "flutter_ide_files")

visibility(["//flutter/tests/..."])

_IdeGroupsInfo = provider(
    doc = "Forwards `dart_ide_packages` and `dart_ide_generated` outputs of `flutter_ide_files`.",
    fields = {
        "generated": "list[File]",
        "packages": "list[File]",
    },
)

def _aspect_probe_impl(ctx):
    groups = ctx.attr.dep[OutputGroupInfo]
    return [
        _IdeGroupsInfo(
            packages = getattr(groups, "dart_ide_packages", depset()).to_list(),
            generated = getattr(groups, "dart_ide_generated", depset()).to_list(),
        ),
    ]

_aspect_probe = rule(
    implementation = _aspect_probe_impl,
    attrs = {
        "dep": attr.label(
            aspects = [flutter_ide_files],
            mandatory = True,
        ),
    },
    doc = "Attaches `flutter_ide_files` to `dep` for analysis testing.",
)

def _assert_no_compile_actions(env, files):
    action_owners = {a.outputs.to_list()[0].path: a for a in analysistest.target_actions(env) if a.outputs}
    for f in files:
        action = action_owners.get(f.path)
        if action != None:
            asserts.true(
                env,
                action.mnemonic not in ("DartKernel", "FlutterKernel", "DartKernelLink", "DartAotSnapshot"),
                "IDE group output %s must not trigger compile action (%s)" % (f.path, action.mnemonic),
            )

def _library_ide_groups_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[_IdeGroupsInfo]
    pkg_names = [f.basename for f in info.packages]
    gen_names = [f.basename for f in info.generated]
    asserts.true(
        env,
        any([n.endswith(".dart_ide_target.json") for n in pkg_names]),
        "expected .dart_ide_target.json in dart_ide_packages, got %s" % pkg_names,
    )
    asserts.true(
        env,
        any([n.endswith(".dart_ide_packages.jsonl") for n in pkg_names]),
        "expected .dart_ide_packages.jsonl in dart_ide_packages, got %s" % pkg_names,
    )
    asserts.true(
        env,
        any([n.endswith(".dart_ide_generated.json") for n in gen_names]),
        "expected .dart_ide_generated.json in dart_ide_generated, got %s" % gen_names,
    )
    asserts.true(
        env,
        any([n == "ide_gen.dart" for n in gen_names]),
        "expected generated ide_gen.dart in dart_ide_generated, got %s" % gen_names,
    )
    _assert_no_compile_actions(env, info.packages + info.generated)
    return analysistest.end(env)

def _test_target_ide_groups_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[_IdeGroupsInfo]
    pkg_names = [f.basename for f in info.packages]
    asserts.true(
        env,
        any([n.endswith(".dart_ide_target.json") for n in pkg_names]),
        "expected .dart_ide_target.json on flutter_test, got %s" % pkg_names,
    )
    _assert_no_compile_actions(env, info.packages + info.generated)
    return analysistest.end(env)

def _app_ide_groups_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[_IdeGroupsInfo]
    pkg_names = [f.basename for f in info.packages]
    asserts.true(
        env,
        any([n.endswith(".dart_ide_target.json") for n in pkg_names]),
        "expected .dart_ide_target.json on flutter_application, got %s" % pkg_names,
    )
    asserts.true(
        env,
        any([n.endswith(".dart_ide_generated.json") for n in [f.basename for f in info.generated]]),
        "expected transitive generated manifest through flutter_application",
    )
    _assert_no_compile_actions(env, info.packages + info.generated)
    return analysistest.end(env)

_library_ide_groups_test = analysistest.make(_library_ide_groups_test_impl)
_test_target_ide_groups_test = analysistest.make(_test_target_ide_groups_test_impl)
_app_ide_groups_test = analysistest.make(_app_ide_groups_test_impl)

def ide_files_test_suite(name):
    """Defines analysis tests for `@rules_flutter//flutter:ide.bzl%flutter_ide_files`.

    Args:
      name: Name prefix for the generated analysis test targets.
    """
    write_file(
        name = name + "_gen_src",
        out = "lib/" + name + "_gen/ide_gen.dart",
        content = ["const String ideGeneratedMarker = 'ok';", ""],
        tags = ["manual"],
    )

    write_file(
        name = name + "_lib_src",
        out = "lib/" + name + "_main.dart",
        content = ["void helloIde() {}", ""],
        tags = ["manual"],
    )

    write_file(
        name = name + "_app_src",
        out = "lib/" + name + "_app_main.dart",
        content = ["void main() {}", ""],
        tags = ["manual"],
    )

    write_file(
        name = name + "_test_src",
        out = "test/" + name + "_widget_test.dart",
        content = [
            "void main() {}",
            "",
        ],
        tags = ["manual"],
    )

    flutter_library(
        name = name + "_lib",
        package_name = name + "_pkg",
        srcs = [
            ":" + name + "_gen_src",
            ":" + name + "_lib_src",
        ],
        tags = ["manual"],
    )

    flutter_test(
        name = name + "_widget_test",
        package_name = name + "_pkg",
        main = ":" + name + "_test_src",
        tags = ["manual"],
        deps = [
            ":" + name + "_lib",
            "//flutter/tests/flutter_test_analyze_fixture/fake_test_api",
        ],
    )

    flutter_application(
        name = name + "_app",
        package_name = name + "_pkg",
        main = ":" + name + "_app_src",
        tags = ["manual"],
        deps = [
            ":" + name + "_lib",
        ],
    )

    _aspect_probe(
        name = name + "_lib_probe",
        dep = ":" + name + "_lib",
        tags = ["manual"],
    )
    _aspect_probe(
        name = name + "_test_probe",
        dep = ":" + name + "_widget_test",
        tags = ["manual"],
        testonly = True,
    )
    _aspect_probe(
        name = name + "_app_probe",
        dep = ":" + name + "_app",
        tags = ["manual"],
    )

    _library_ide_groups_test(
        name = name + "_library_test",
        size = "small",
        target_under_test = ":" + name + "_lib_probe",
    )
    _test_target_ide_groups_test(
        name = name + "_test_target_test",
        size = "small",
        target_under_test = ":" + name + "_test_probe",
    )
    _app_ide_groups_test(
        name = name + "_app_target_test",
        size = "small",
        target_under_test = ":" + name + "_app_probe",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_library_test",
            ":" + name + "_test_target_test",
            ":" + name + "_app_target_test",
        ],
    )
