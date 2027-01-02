"""Analysis tests for `@rules_flutter//flutter:ide.bzl%flutter_ide_files`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//flutter:defs.bzl", "flutter_application", "flutter_library", "flutter_test")
load("//flutter:ide.bzl", "flutter_ide_files")

visibility(["//flutter/tests/..."])

_IDE_ACTION_ATTRS = ["deps", "members", "application", "srcs", "main"]

# Kernel, AOT, compile, snapshot, and app-bundle mnemonics collected from
# `mnemonic =` under `rules_dart/dart/private` and
# `rules_flutter/flutter/private`. `DartAotSnapshot` and `FlutterKernel` are
# not currently emitted by the rules but are retained from the original check.
_COMPILE_MNEMONICS = {
    "DartAotSnapshot": True,
    "DartBinaryBundle": True,
    "DartCompile": True,
    "DartCompileWeb": True,
    "DartCopyWebOutputs": True,
    "DartJitSnapshot": True,
    "DartKernel": True,
    "DartKernelBig": True,
    "DartKernelLink": True,
    "DartModuleCompilerKernel": True,
    "DartModuleCompilerSnapshot": True,
    "DartTestRunnerSnapshot": True,
    "FlutterAndroidAar": True,
    "FlutterAndroidDebugAssets": True,
    "FlutterAotElf": True,
    "FlutterAotMacho": True,
    "FlutterAotMapping": True,
    "FlutterAssets": True,
    "FlutterAssetsToolKernel": True,
    "FlutterAssetsToolSnapshot": True,
    "FlutterDart2JS": True,
    "FlutterDart2JSCFE": True,
    "FlutterDart2Wasm": True,
    "FlutterDriveKernel": True,
    "FlutterIOSAppDsym": True,
    "FlutterIOSAppStrip": True,
    "FlutterIOSCopyAssets": True,
    "FlutterIOSDebugAssets": True,
    "FlutterIOSHookFrameworks": True,
    "FlutterIOSNativeAssetDsym": True,
    "FlutterIOSNativeAssetFramework": True,
    "FlutterIOSPackageDsym": True,
    "FlutterIOSRetagDylib": True,
    "FlutterIOSStubDylib": True,
    "FlutterIOSXcframeworkAssets": True,
    "FlutterIOSXcframeworkFat": True,
    "FlutterIOSXcframeworkPatch": True,
    "FlutterKernel": True,
    "FlutterKernelCompile": True,
    "FlutterLinuxBundle": True,
    "FlutterMacOSFramework": True,
    "FlutterMacOSNativeLibs": True,
    "FlutterMacOSPrivacyManifests": True,
    "FlutterMacOSRetagDylib": True,
    "FlutterMacOSStubDylib": True,
    "FlutterSeedKernel": True,
    "FlutterTestSnapshot": True,
    "FlutterToolKernel": True,
    "FlutterWasmOpt": True,
    "FlutterWebBundle": True,
    "FlutterWebNativeModules": True,
    "FlutterWindowsBundle": True,
    "RdfApk": True,
    "RdfBundle": True,
    "RdfCmake": True,
    "RdfDex": True,
    "RdfDexMerge": True,
    "RdfGradleAar": True,
    "RdfL8": True,
    "RdfR8": True,
}

_IdeActionsInfo = provider(
    doc = "Collects `flutter_ide_files` output groups and actions across IDE and source edges.",
    fields = {
        "actions": "depset[Action]: Actions from the target, `flutter_ide_files`, and transitive IDE/source edges.",
        "generated": "depset[File]: `dart_ide_generated` outputs from `flutter_ide_files`.",
        "packages": "depset[File]: `dart_ide_packages` outputs from `flutter_ide_files`.",
    },
)

def _ide_actions_aspect_impl(target, ctx):
    groups = target[OutputGroupInfo] if OutputGroupInfo in target else None
    packages = getattr(groups, "dart_ide_packages", depset()) if groups != None else depset()
    generated = getattr(groups, "dart_ide_generated", depset()) if groups != None else depset()
    transitive = []
    for attr_name in _IDE_ACTION_ATTRS:
        val = getattr(ctx.rule.attr, attr_name, None)
        if val == None:
            continue
        deps = val if type(val) == "list" else [val]
        for dep in deps:
            if type(dep) == "Target" and _IdeActionsInfo in dep:
                transitive.append(dep[_IdeActionsInfo].actions)
    return [
        _IdeActionsInfo(
            actions = depset(target.actions, transitive = transitive),
            packages = packages,
            generated = generated,
        ),
    ]

_ide_actions_aspect = aspect(
    implementation = _ide_actions_aspect_impl,
    attr_aspects = _IDE_ACTION_ATTRS,
    requires = [flutter_ide_files],
    doc = "Collects actions of the target, `flutter_ide_files`, and transitive IDE/source edges.",
)

_IdeGroupsInfo = provider(
    doc = "Forwards `dart_ide_packages` and `dart_ide_generated` outputs of `flutter_ide_files` and reachable actions.",
    fields = {
        "actions": "depset[Action]",
        "generated": "list[File]",
        "packages": "list[File]",
    },
)

def _aspect_probe_impl(ctx):
    info = ctx.attr.dep[_IdeActionsInfo]
    return [
        _IdeGroupsInfo(
            packages = info.packages.to_list(),
            generated = info.generated.to_list(),
            actions = info.actions,
        ),
    ]

_aspect_probe = rule(
    implementation = _aspect_probe_impl,
    attrs = {
        "dep": attr.label(
            aspects = [_ide_actions_aspect],
            mandatory = True,
        ),
    },
    doc = "Attaches `_ide_actions_aspect` (requiring `flutter_ide_files`) to `dep` for analysis testing.",
)

def _planted_direct_dart_impl(ctx):
    out = ctx.actions.declare_file("lib/" + ctx.label.name + ".dart")
    ctx.actions.run_shell(
        outputs = [out],
        command = "echo 'void plantedDirect() {}' > " + out.path,
        mnemonic = "DartKernel",
        toolchain = None,
    )
    return [DefaultInfo(files = depset([out]))]

_planted_direct_dart = rule(
    implementation = _planted_direct_dart_impl,
    doc = "Test fixture emitting a `.dart` file directly from a `DartKernel` action.",
)

def _planted_transitive_dart_impl(ctx):
    kernel = ctx.actions.declare_file(ctx.label.name + ".dill")
    ctx.actions.run_shell(
        outputs = [kernel],
        command = "echo '' > " + kernel.path,
        mnemonic = "DartKernel",
        toolchain = None,
    )
    out = ctx.actions.declare_file("lib/" + ctx.label.name + ".dart")
    ctx.actions.run_shell(
        inputs = [kernel],
        outputs = [out],
        command = "echo 'void plantedTransitive() {}' > " + out.path,
        mnemonic = "CopyIdeGenerated",
        toolchain = None,
    )
    return [DefaultInfo(files = depset([out]))]

_planted_transitive_dart = rule(
    implementation = _planted_transitive_dart_impl,
    doc = "Test fixture emitting a `.dart` file whose input comes from a `DartKernel` action.",
)

def _find_ide_compile_violations(files, actions):
    action_owners = {}
    for action in actions:
        for out in action.outputs.to_list():
            action_owners[out.path] = action

    violations = []
    visited = {}
    frontier = [(f, f) for f in files]
    for _ in range(len(actions) + 1):
        if not frontier:
            break
        next_frontier = []
        for root, current in frontier:
            if current.path in visited:
                continue
            visited[current.path] = True
            if current.is_source:
                continue
            action = action_owners.get(current.path)
            if action == None:
                violations.append(
                    "missing producing action for IDE output/input %s (reached from %s, owner %s)" %
                    (current.path, root.path, current.owner),
                )
                continue
            if action.mnemonic in _COMPILE_MNEMONICS:
                violations.append(
                    "IDE output %s reaches compile action %s via %s" %
                    (root.path, action.mnemonic, current.path),
                )
            for inp in action.inputs.to_list():
                if inp.path not in visited:
                    next_frontier.append((root, inp))
        frontier = next_frontier
    return violations

def _assert_no_compile_actions(env, files, actions):
    asserts.true(env, len(files) > 0, "expected at least one IDE group output")
    violations = _find_ide_compile_violations(files, actions)
    asserts.equals(
        env,
        [],
        violations,
        "IDE group outputs must not trigger compile actions: %s" % violations,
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
    _assert_no_compile_actions(env, info.packages + info.generated, info.actions.to_list())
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
    _assert_no_compile_actions(env, info.packages + info.generated, info.actions.to_list())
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
    _assert_no_compile_actions(env, info.packages + info.generated, info.actions.to_list())
    return analysistest.end(env)

def _planted_compile_detected_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[_IdeGroupsInfo]
    gen_names = [f.basename for f in info.generated]
    asserts.true(
        env,
        any([n.endswith("_planted_direct.dart") for n in gen_names]),
        "expected planted direct output in dart_ide_generated, got %s" % gen_names,
    )
    asserts.true(
        env,
        any([n.endswith("_planted_transitive.dart") for n in gen_names]),
        "expected planted transitive output in dart_ide_generated, got %s" % gen_names,
    )
    violations = _find_ide_compile_violations(info.packages + info.generated, info.actions.to_list())
    asserts.equals(
        env,
        2,
        len(violations),
        "expected direct and transitive planted compile violations, got %s" % violations,
    )
    asserts.true(
        env,
        any(["_planted_direct.dart" in v and "DartKernel" in v for v in violations]),
        "expected direct DartKernel violation, got %s" % violations,
    )
    asserts.true(
        env,
        any(["_planted_transitive.dart" in v and "DartKernel" in v and ".dill" in v for v in violations]),
        "expected transitive DartKernel violation through .dill input, got %s" % violations,
    )
    return analysistest.end(env)

_library_ide_groups_test = analysistest.make(_library_ide_groups_test_impl)
_test_target_ide_groups_test = analysistest.make(_test_target_ide_groups_test_impl)
_app_ide_groups_test = analysistest.make(_app_ide_groups_test_impl)
_planted_compile_detected_test = analysistest.make(_planted_compile_detected_test_impl)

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

    _planted_direct_dart(
        name = name + "_planted_direct",
        tags = ["manual"],
    )
    _planted_transitive_dart(
        name = name + "_planted_transitive",
        tags = ["manual"],
    )
    flutter_library(
        name = name + "_planted_lib",
        package_name = name + "_planted_pkg",
        srcs = [
            ":" + name + "_planted_direct",
            ":" + name + "_planted_transitive",
        ],
        tags = ["manual"],
    )
    _aspect_probe(
        name = name + "_planted_probe",
        dep = ":" + name + "_planted_lib",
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
    _planted_compile_detected_test(
        name = name + "_planted_compile_test",
        size = "small",
        target_under_test = ":" + name + "_planted_probe",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_library_test",
            ":" + name + "_test_target_test",
            ":" + name + "_app_target_test",
            ":" + name + "_planted_compile_test",
        ],
    )
