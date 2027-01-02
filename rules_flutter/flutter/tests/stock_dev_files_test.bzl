"""Analysis tests: the `flutter_dev_files` aspect's groups for `flutter_dev`.

- `flutter_stock_dev` holds the application's package config, its `dart_defines` file, its version and
  the JSON that names them with the defines the application compiled with, in every mode, and nothing
  else of the application (no kernel), so a web session builds no kernel;
- `flutter_stock_dev_seed` holds a debug application's kernel, which `flutter_dev` starts the
  stock compiler from, and the JSON names it with its widget tracking; a release application has
  none;
- `flutter_stock_dev_generated` holds a generated Dart source the application lists in `srcs`,
  and a generated `main`, with the JSON that maps it to its generator, and no source file;
- `flutter_stock_dev_reload_compiler` holds the JSON about the reload compiler of the toolchain, and
  the compiler when the Dart SDK has one (a `rules_dart` without the field has none);
- the group the old dev tool reads still holds the application's whole `DefaultInfo`;
- through the iOS app wrappers (`flutter_ios_application`, `flutter_ios_model_application`), which
  pass the application's provider on, the groups hold the one record of the application, in every
  mode: a wrapper has no `defines` of its own (reading them failed the analysis of every iOS app),
  and a second record would make `flutter_dev` refuse the app.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//flutter:defs.bzl", "dart_defines", "flutter_application", "flutter_pub_packages")
load("//flutter:web.bzl", "flutter_web_app", "flutter_web_bundle")
load("//flutter/internal:dev_files.bzl", "FlutterStockDevInfo", "flutter_dev_files")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load(
    "//flutter/private:dev_files.bzl",
    "app_scheme_root",
    "generated_dart_srcs",
    "generated_manifest",
    "reload_compiler_record",
)
load("//flutter/private:flutter_ios_application.bzl", "flutter_ios_application", "flutter_ios_model_application")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_DBG = {"//command_line_option:compilation_mode": "dbg"}
_OPT = {"//command_line_option:compilation_mode": "opt"}

def _probe_impl(ctx):
    """Returns the output groups and the record the aspect gave its dep."""
    return [ctx.attr.dep[OutputGroupInfo], ctx.attr.dep[FlutterStockDevInfo]]

_probe = rule(
    implementation = _probe_impl,
    attrs = {"dep": attr.label(aspects = [flutter_dev_files], mandatory = True)},
    doc = "Applies `flutter_dev_files` to `dep`, as `flutter_dev` does on the command line.",
)

def _basenames(target, group):
    return sorted([f.basename for f in getattr(target[OutputGroupInfo], group).to_list()])

def _groups_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(
        env,
        [
            "_stock_dev_app.flutter_stock_dev.json",
            "_stock_dev_app.package_config.json",
            "_stock_dev_app.version.json",
            "_stock_dev_defines.dart_defines",
        ],
        _basenames(target, "flutter_stock_dev"),
    )
    asserts.equals(
        env,
        ["_stock_dev_app.flutter_stock_dev_generated.json", "stock_dev_generated.dart"],
        _basenames(target, "flutter_stock_dev_generated"),
    )
    generated = [f for f in target[OutputGroupInfo].flutter_stock_dev_generated.to_list() if f.extension == "dart"]
    asserts.false(env, generated[0].is_source, "only generated sources are linked")
    asserts.equals(env, "flutter/tests/lib/stock_dev_generated.dart", generated[0].short_path)

    # The seed: the kernel the app bundles.
    seed = target[OutputGroupInfo].flutter_stock_dev_seed.to_list()
    asserts.equals(env, ["_stock_dev_app.dill"], [f.basename for f in seed])
    record = target[FlutterStockDevInfo].record
    asserts.equals(env, seed[0].path, record["kernel"])
    _assert_defines(env, target)

    # The compiler is in a group of its own, which an ordinary session does not ask for.
    reload_compiler = _basenames(target, "flutter_stock_dev_reload_compiler")
    asserts.true(env, "_stock_dev_app.flutter_stock_dev_reload_compiler.json" in reload_compiler, str(reload_compiler))
    asserts.equals(env, None, record["pubPackagesFile"])
    asserts.true(env, record["debug"])
    asserts.true(env, record["trackWidgetCreation"])
    return analysistest.end(env)

def _assert_defines(env, target):
    """The JSON names the application's environment: its defines, then its defines file; and its main."""
    record = target[FlutterStockDevInfo].record
    asserts.equals(env, "flutter/tests/lib/language_version_main.dart", record["main"])
    asserts.equals(env, ["APP_ENV=dev", "FLUTTER_APP_FLAVOR=dev"], record["defines"])
    files = [f for f in target[OutputGroupInfo].flutter_stock_dev.to_list() if f.extension == "dart_defines"]
    asserts.equals(env, [record["definesFile"]], [f.path for f in files])
    versions = [f.path for f in target[OutputGroupInfo].flutter_stock_dev.to_list() if f.basename.endswith(".version.json")]
    asserts.equals(env, [record["versionFile"]], versions)

_groups_test = analysistest.make(_groups_impl, config_settings = _DBG)

def _release_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, [], target[OutputGroupInfo].flutter_stock_dev_seed.to_list())
    record = target[FlutterStockDevInfo].record
    asserts.false(env, record["debug"])
    asserts.equals(env, None, record["kernel"])
    _assert_defines(env, target)
    return analysistest.end(env)

_release_test = analysistest.make(_release_impl, config_settings = _OPT)

def _generated_main_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    record = target[FlutterStockDevInfo].record
    asserts.equals(env, "flutter/tests/lib/stock_dev_generated_main.dart", record["main"])
    asserts.equals(
        env,
        ["_stock_dev_generated_main_app.flutter_stock_dev_generated.json", "stock_dev_generated_main.dart"],
        _basenames(target, "flutter_stock_dev_generated"),
    )
    return analysistest.end(env)

_generated_main_test = analysistest.make(_generated_main_impl, config_settings = _DBG)

def _pub_packages_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    record = target[FlutterStockDevInfo].record
    asserts.equals(
        env,
        [
            "_stock_dev_pub_packages_app.flutter_stock_dev.json",
            "_stock_dev_pub_packages_app.flutter_stock_dev_pub_packages.jsonl",
            "_stock_dev_pub_packages_app.package_config.json",
            "_stock_dev_pub_packages_app.version.json",
        ],
        _basenames(target, "flutter_stock_dev"),
    )
    files = {
        f.basename: f.path
        for f in target[OutputGroupInfo].flutter_stock_dev.to_list()
    }
    asserts.equals(
        env,
        files["_stock_dev_pub_packages_app.flutter_stock_dev_pub_packages.jsonl"],
        record["pubPackagesFile"],
    )
    asserts.equals(
        env,
        {"other": "packages/other"},
        record["pathPackages"],
    )
    return analysistest.end(env)

_pub_packages_test = analysistest.make(_pub_packages_impl, config_settings = _DBG)

def _wrapper_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    records = [f.basename for f in target[OutputGroupInfo].flutter_stock_dev.to_list() if f.basename.endswith(".flutter_stock_dev.json")]
    asserts.equals(env, ["_stock_dev_app.flutter_stock_dev.json"], records)
    record = target[FlutterStockDevInfo].record
    asserts.true(env, record["label"].endswith("//flutter/tests:_stock_dev_app"), record["label"])
    _assert_defines(env, target)
    return analysistest.end(env)

_wrapper_test = analysistest.make(_wrapper_impl, config_settings = _DBG)
_wrapper_release_test = analysistest.make(_wrapper_impl, config_settings = _OPT)

def _web_bundle_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(
        env,
        [
            "_stock_dev_web.flutter_stock_dev.json",
            "_stock_dev_web.flutter_stock_dev_pub_packages.jsonl",
            "_stock_dev_web.package_config.json",
            "_stock_dev_web.version.json",
        ],
        _basenames(target, "flutter_stock_dev"),
    )
    asserts.equals(env, [], target[OutputGroupInfo].flutter_stock_dev_seed.to_list())
    asserts.equals(
        env,
        ["_stock_dev_web.flutter_stock_dev_generated.json", "stock_dev_generated.dart"],
        _basenames(target, "flutter_stock_dev_generated"),
    )
    record = target[FlutterStockDevInfo].record
    asserts.true(env, record["web"])
    asserts.true(env, record["debug"])
    asserts.equals(env, None, record["kernel"])
    asserts.equals(env, None, record["trackWidgetCreation"])
    asserts.equals(env, "flutter/tests/lib/web_fixture_main.dart", record["main"])
    asserts.equals(env, "inputs_fixture", record["package"])
    asserts.equals(env, ["API_URL=https://web.example.com"], record["defines"])
    asserts.equals(env, None, record["definesFile"])
    asserts.equals(env, {"API_URL": "https://api.example.com", "MODE": "dev"}, record["webDefines"])
    asserts.equals(env, "/myapp/", record["baseHref"])
    files = {
        f.basename: f.path
        for f in target[OutputGroupInfo].flutter_stock_dev.to_list()
    }
    asserts.equals(
        env,
        files["_stock_dev_web.flutter_stock_dev_pub_packages.jsonl"],
        record["pubPackagesFile"],
    )
    asserts.equals(
        env,
        files["_stock_dev_web.package_config.json"],
        record["packageConfig"],
    )
    asserts.equals(env, files["_stock_dev_web.version.json"], record["versionFile"])
    return analysistest.end(env)

_web_bundle_test = analysistest.make(_web_bundle_impl, config_settings = _DBG)

def _web_release_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, [], target[OutputGroupInfo].flutter_stock_dev_seed.to_list())
    record = target[FlutterStockDevInfo].record
    asserts.true(env, record["web"])
    asserts.false(env, record["debug"])
    asserts.equals(env, None, record["kernel"])
    asserts.equals(env, None, record["baseHref"])
    asserts.equals(env, {}, record["webDefines"])
    asserts.equals(env, "flutter/tests/lib/stock_dev_generated_main.dart", record["main"])
    asserts.equals(
        env,
        ["_stock_dev_web_app.flutter_stock_dev_generated.json", "stock_dev_generated_main.dart"],
        _basenames(target, "flutter_stock_dev_generated"),
    )
    return analysistest.end(env)

_web_release_test = analysistest.make(_web_release_impl, config_settings = _OPT)

def _external_generated_srcs_impl(ctx):
    env = unittest.begin(ctx)
    main_gen = struct(is_source = False, extension = "dart", short_path = "lib/gen.dart", owner = "@@//:gen")
    ext_root_gen = struct(is_source = False, extension = "dart", short_path = "../ext_mod+/lib/gen.dart", owner = "@@ext_mod+//:gen")
    ext_sub_gen = struct(is_source = False, extension = "dart", short_path = "../ext_mod+/sub/pkg/lib/gen.dart", owner = "@@ext_mod+//sub/pkg:gen")
    ext_checked_in = struct(is_source = True, extension = "dart", short_path = "../ext_mod+/lib/checked.dart", owner = "@@ext_mod+//:lib/checked.dart")
    ext_json = struct(is_source = False, extension = "json", short_path = "../ext_mod+/lib/gen.json", owner = "@@ext_mod+//:gen")
    ext_main_gen = struct(is_source = False, extension = "dart", short_path = "../ext_mod+/lib/main_gen.dart", owner = "@@ext_mod+//:main_gen")

    got = generated_dart_srcs(
        [main_gen, ext_root_gen, ext_sub_gen, ext_checked_in, ext_json],
        main = ext_main_gen,
    )
    asserts.equals(
        env,
        [main_gen, ext_root_gen, ext_sub_gen, ext_main_gen],
        got,
    )
    asserts.equals(env, "external/ext_mod+/lib/gen.dart", app_scheme_root(ext_root_gen.short_path))
    asserts.equals(env, "lib/gen.dart", app_scheme_root(main_gen.short_path))
    return unittest.end(env)

_external_generated_srcs_test = unittest.make(_external_generated_srcs_impl)

def _external_manifest_repo_root_and_subdir_impl(ctx):
    env = unittest.begin(ctx)
    main_gen = struct(is_source = False, extension = "dart", short_path = "lib/gen.dart", owner = Label("//:gen"))
    ext_root_gen = struct(is_source = False, extension = "dart", short_path = "../ext_mod+/lib/gen.dart", owner = "@@ext_mod+//:gen")
    ext_sub_gen = struct(is_source = False, extension = "dart", short_path = "../ext_mod+/sub/pkg/lib/gen.dart", owner = "@@ext_mod+//sub/pkg:gen")

    records = [
        struct(package_name = "ext_root", lib_root = "../ext_mod+"),
        struct(package_name = "ext_sub", lib_root = "../ext_mod+/sub/pkg"),
    ]
    manifest = generated_manifest([main_gen, ext_root_gen, ext_sub_gen], records = records)
    asserts.equals(
        env,
        {
            "lib/gen.dart": str(main_gen.owner),
            "external/ext_mod+/lib/gen.dart": "@@ext_mod+//:gen",
            "external/ext_mod+/sub/pkg/lib/gen.dart": "@@ext_mod+//sub/pkg:gen",
        },
        manifest["sources"],
    )
    asserts.equals(
        env,
        {
            "external/ext_mod+/lib/gen.dart": {"name": "ext_root", "root": "external/ext_mod+"},
            "external/ext_mod+/sub/pkg/lib/gen.dart": {"name": "ext_sub", "root": "external/ext_mod+/sub/pkg"},
        },
        manifest["packages"],
    )

    # Main-repo only manifests omit the "packages" key for backwards compatibility.
    main_only = generated_manifest([main_gen])
    asserts.equals(env, {"sources": {"lib/gen.dart": str(main_gen.owner)}}, main_only)
    return unittest.end(env)

_external_manifest_repo_root_and_subdir_test = unittest.make(_external_manifest_repo_root_and_subdir_impl)

def _external_app_manifest_impl(ctx):
    env = unittest.begin(ctx)
    ext_main = struct(is_source = False, extension = "dart", short_path = "../ext_mod+/apps/demo/lib/main_gen.dart", owner = "@@ext_mod+//apps/demo:main_gen")
    manifest = generated_manifest(
        [ext_main],
        app_package = "ext_demo",
        workspace_root = "external/ext_mod+",
        label_package = "apps/demo/lib",
    )
    asserts.equals(
        env,
        {
            "external/ext_mod+/apps/demo/lib/main_gen.dart": {
                "name": "ext_demo",
                "root": "external/ext_mod+/apps/demo",
            },
        },
        manifest["packages"],
    )
    return unittest.end(env)

_external_app_manifest_test = unittest.make(_external_app_manifest_impl)

def _reload_compiler_impl(ctx):
    env = unittest.begin(ctx)
    sdk = struct(dart_sdk_version = "3.13.7")
    compiler = struct(path = "bazel-out/host/bin/external/sdk/reload_compiler.aot")
    found = reload_compiler_record(struct(dart_reload_compiler = compiler, flutter_sdk_info = sdk))
    asserts.equals(env, compiler, found.compiler)
    asserts.equals(env, {"compiler": compiler.path, "dartVersion": "3.13.7"}, found.record)

    # A Dart SDK without a compiler, and a toolchain of an older release of these rules.
    for toolchain in [
        struct(dart_reload_compiler = None, flutter_sdk_info = sdk),
        struct(flutter_sdk_info = sdk),
    ]:
        found = reload_compiler_record(toolchain)
        asserts.equals(env, None, found.compiler)
        asserts.equals(env, {"compiler": None, "dartVersion": "3.13.7"}, found.record)
    asserts.equals(env, {"compiler": None, "dartVersion": None}, reload_compiler_record(None).record)
    return unittest.end(env)

_reload_compiler_test = unittest.make(_reload_compiler_impl)

def stock_dev_files_test_suite(name):
    """Declares the fixture application and the tests.

    Args:
        name: The test_suite name.
    """
    write_file(
        name = "_stock_dev_generated",
        out = "lib/stock_dev_generated.dart",
        content = ["const int generated = 1;", ""],
        tags = ["manual"],
    )
    dart_defines(
        name = "_stock_dev_defines",
        values = ["API_URL=https://dev.example.com"],
        tags = ["manual"],
    )
    flutter_application(
        name = "_stock_dev_app",
        package_name = "inputs_fixture",
        srcs = ["lib/language_version_main.dart", ":_stock_dev_generated"],
        main = "lib/language_version_main.dart",
        defines = ["APP_ENV=dev"],
        flavor = "dev",
        dart_defines = ":_stock_dev_defines",
        deps = ["//flutter/tests/registrant_twin_fixture/app"],
        tags = ["manual"],
        target_compatible_with = HOST_COMPATIBLE,
    )
    _probe(name = "_stock_dev_probe", dep = ":_stock_dev_app", tags = ["manual"])

    # A generated main, which no `srcs` lists: linked like a generated source, since the stock tool
    # gets it as `--target`.
    write_file(
        name = "_stock_dev_generated_main",
        out = "lib/stock_dev_generated_main.dart",
        content = ["void main() {}", ""],
        tags = ["manual"],
    )
    flutter_application(
        name = "_stock_dev_generated_main_app",
        package_name = "inputs_fixture",
        main = ":_stock_dev_generated_main",
        tags = ["manual"],
        target_compatible_with = HOST_COMPATIBLE,
    )
    _probe(name = "_stock_dev_generated_main_probe", dep = ":_stock_dev_generated_main_app", tags = ["manual"])
    _generated_main_test(name = name + "_generated_main", target_under_test = ":_stock_dev_generated_main_probe")
    flutter_pub_packages(
        name = "_stock_dev_pub_packages",
        path_packages = {"other": "packages/other"},
        deps = [
            "//flutter/tests/registrant_twin_fixture/app",
            "//flutter/tests/registrant_twin_fixture/other",
        ],
        tags = ["manual"],
    )
    flutter_application(
        name = "_stock_dev_pub_packages_app",
        package_name = "inputs_fixture",
        main = "lib/language_version_main.dart",
        pub_packages = ":_stock_dev_pub_packages",
        deps = ["//flutter/tests/registrant_twin_fixture/app"],
        tags = ["manual"],
        target_compatible_with = HOST_COMPATIBLE,
    )
    _probe(name = "_stock_dev_pub_packages_probe", dep = ":_stock_dev_pub_packages_app", tags = ["manual"])
    _pub_packages_test(name = name + "_pub_packages", target_under_test = ":_stock_dev_pub_packages_probe")
    _groups_test(name = name + "_groups", target_under_test = ":_stock_dev_probe")
    _release_test(name = name + "_release", target_under_test = ":_stock_dev_probe")

    # The two iOS wrappers `flutter_ios_app` puts between its `ios_application` and the application.
    flutter_ios_application(
        name = "_stock_dev_ios",
        application = ":_stock_dev_app",
        tags = ["manual"],
        target_compatible_with = HOST_COMPATIBLE,
    )
    flutter_ios_model_application(
        name = "__stock_dev_ios_model_application",
        application = ":_stock_dev_app",
        model = "apple_model.json",
        tags = ["manual"],
        target_compatible_with = HOST_COMPATIBLE,
    )
    flutter_web_bundle(
        name = "_stock_dev_web",
        package_name = "inputs_fixture",
        srcs = ["lib/web_fixture_main.dart", ":_stock_dev_generated"],
        base_href = "/myapp/",
        defines = ["API_URL=https://web.example.com"],
        main = "lib/web_fixture_main.dart",
        pub_packages = ":_stock_dev_pub_packages",
        web_defines = {"API_URL": "https://api.example.com", "MODE": "dev"},
        deps = ["//flutter/tests/registrant_twin_fixture/app"],
        tags = ["manual"],
        target_compatible_with = HOST_COMPATIBLE,
    )
    _probe(name = "_stock_dev_web_probe", dep = ":_stock_dev_web", tags = ["manual"])
    _web_bundle_test(name = name + "_web_bundle", target_under_test = ":_stock_dev_web_probe")

    flutter_web_app(
        name = "_stock_dev_web_app",
        package_name = "inputs_fixture",
        main = ":_stock_dev_generated_main",
        deps = ["//flutter/tests/registrant_twin_fixture/app"],
        tags = ["manual"],
        target_compatible_with = HOST_COMPATIBLE,
    )
    _probe(name = "_stock_dev_web_app_probe", dep = ":_stock_dev_web_app", tags = ["manual"])
    _web_release_test(name = name + "_web_release", target_under_test = ":_stock_dev_web_app_probe")

    small_unittest_suite(
        name + "_unit",
        _external_generated_srcs_test,
        _external_manifest_repo_root_and_subdir_test,
        _external_app_manifest_test,
        _reload_compiler_test,
    )

    tests = [
        name + "_unit",
        name + "_groups",
        name + "_release",
        name + "_generated_main",
        name + "_pub_packages",
        name + "_web_bundle",
        name + "_web_release",
    ]
    for wrapper in ["_stock_dev_ios", "__stock_dev_ios_model_application"]:
        _probe(name = wrapper + "_probe", dep = ":" + wrapper, tags = ["manual"])
        _wrapper_test(name = name + wrapper + "_wrapper", target_under_test = ":" + wrapper + "_probe")
        _wrapper_release_test(name = name + wrapper + "_wrapper_release", target_under_test = ":" + wrapper + "_probe")
        tests += [name + wrapper + "_wrapper", name + wrapper + "_wrapper_release"]
    native.test_suite(name = name, tests = tests)
