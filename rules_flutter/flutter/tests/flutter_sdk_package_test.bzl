"""Unit tests for the Flutter SDK spoke's generated BUILD content.

The fidelity claim under test: pub writes a `languageVersion` for every
Flutter SDK package, derived from that package's own `environment.sdk`.
Measured against a real `flutter pub get` (Flutter 3.41.6, whose
`packages/flutter/pubspec.yaml` declares `^3.9.0-0`): pub wrote
`"languageVersion": "3.9"` for `flutter`, `flutter_test`, `sky_engine`,
`flutter_localizations` and `flutter_web_plugins` alike. A spoke that
emits no language version hands those packages the *current* SDK's
language version instead — silently more permissive than pub.
"""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/pub/internal:pub_lock_package.bzl", "derive_language_version")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/pub/internal:yaml.bzl", "pubspec_deps", "pubspec_environment_error", "pubspec_sdk_constraint")
load("//flutter/private:flutter_kernel_module.bzl", "is_whole_flutter", "warn_of_whole_flutter")
load("//flutter/private:flutter_pub_package_helpers.bzl", "LIBRARY_DIGESTS_FEATURE")
load("//flutter/private:flutter_sdk_package.bzl", "app_env_libraries", "divide_flutter", "make_flutter_sdk_build_content", "undivided_error")
load("//flutter/private:versions.bzl", "FLUTTER_SDK_ARCHIVES")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

# `packages/flutter/pubspec.yaml` from the pinned Flutter 3.47.7, as
# `yaml_to_json` decodes it: a nested `sky_engine: {sdk: flutter}` entry and
# a `dev_dependencies:` section whose members must not be mistaken for
# runtime deps.
_FLUTTER_PUBSPEC = {
    "name": "flutter",
    "description": "A framework for writing Flutter applications",
    "homepage": "https://flutter.dev",
    "environment": {"sdk": "^3.11.0-0"},
    "resolution": "workspace",
    "dependencies": {
        "characters": "^1.4.1",
        "collection": "^1.19.1",
        "material_color_utilities": "0.13.0",
        "meta": "^1.18.3",
        "vector_math": "^2.4.0",
        "sky_engine": {"sdk": "flutter"},
    },
    "dev_dependencies": {
        "flutter_driver": {"sdk": "flutter"},
        "flutter_test": {"sdk": "flutter"},
        "fake_async": "any",
        "web": "any",
    },
}

def _derives_the_language_version_from_the_sdk_constraint_test_impl(ctx):
    """`^3.11.0-0` yields `3.11` — the prerelease suffix is not a language version.

    Every Flutter SDK package pins a `-0` prerelease floor so that a beta of
    the same triple satisfies it. Pub drops the suffix before formatting;
    ground-truthed above against a real lockfile-and-`pub get` pair.
    """
    env = unittest.begin(ctx)

    constraint = pubspec_sdk_constraint(_FLUTTER_PUBSPEC)
    asserts.equals(env, "^3.11.0-0", constraint)
    asserts.equals(env, "3.11", derive_language_version(constraint))

    return unittest.end(env)

def _reads_runtime_deps_without_dev_deps_test_impl(ctx):
    """The shared projection sees exactly the runtime deps, nesting notwithstanding.

    `sky_engine` (a nested `sdk:` entry) counts; `flutter_driver` and `web`
    (dev-only) do not.
    """
    env = unittest.begin(ctx)

    asserts.equals(
        env,
        ["characters", "collection", "material_color_utilities", "meta", "sky_engine", "vector_math"],
        sorted(pubspec_deps(_FLUTTER_PUBSPEC)),
    )

    return unittest.end(env)

def _flutter_spoke_declares_its_language_version_test_impl(ctx):
    """`package:flutter` builds a flutter_library carrying the derived version."""
    env = unittest.begin(ctx)

    content = make_flutter_sdk_build_content(
        name = "flutter",
        deps = ["meta"],
        language_version = "3.11",
        hub_name = "hub",
    )

    asserts.true(env, "flutter_library(" in content, content)
    asserts.true(env, 'language_version = "3.11",' in content, content)

    asserts.true(env, 'load("@hub//:packages.bzl", "hub_deps")' in content, content)
    asserts.true(env, 'deps = hub_deps([\n        "meta",\n    ]),' in content, content)

    return unittest.end(env)

def _non_flutter_spoke_declares_its_language_version_test_impl(ctx):
    """`package:flutter_test` and friends are plain dart_library spokes."""
    env = unittest.begin(ctx)

    content = make_flutter_sdk_build_content(
        name = "flutter_test",
        deps = [],
        language_version = "3.11",
        hub_name = "hub",
    )

    asserts.true(env, "dart_library(" in content, content)
    asserts.true(env, "flutter_library(" not in content, content)
    asserts.true(env, 'language_version = "3.11",' in content, content)

    # No deps means no `deps` attribute at all, not an empty list.
    asserts.true(env, "deps = " not in content and "packages.bzl" not in content, content)

    return unittest.end(env)

def _pubspec_without_environment_yields_no_language_version_test_impl(ctx):
    """A pubspec with no `environment.sdk` must not invent a version.

    `derive_language_version` answers `"2.7"` for a *missing* constraint —
    pub's own default. That answer is only correct when a pubspec was read
    and found to have no constraint. When there is no pubspec at all the
    spoke passes `""`, and the emitted empty string is what makes
    `dart_library` omit the `languageVersion` key downstream.
    """
    env = unittest.begin(ctx)

    asserts.equals(env, "", pubspec_sdk_constraint({"name": "flutter"}))

    content = make_flutter_sdk_build_content(
        name = "flutter_test",
        deps = [],
        language_version = "",
        hub_name = "hub",
    )
    asserts.true(env, 'language_version = "",' in content, content)

    return unittest.end(env)

# A pubspec whose `environment.sdk` is a string pub_semver refuses. `3.10`
# is a bare partial version; the fetch must fail rather than fall back to a
# default language version. The `fail()` itself runs in the repository rule
# and is untestable here, so these tests pin the predicate and its message.
_SDK_BAD_STRING_PUBSPEC = {"name": "probe_pkg", "environment": {"sdk": "3.10"}}

# A pubspec whose `environment.sdk` is a bare YAML number. It reads as its
# text, `3.5`, a partial version pub refuses like the quoted one.
_SDK_NON_STRING_PUBSPEC = {"name": "probe_pkg", "environment": {"sdk": "3.5"}}

def _bad_string_sdk_constraint_is_refused_test_impl(ctx):
    """A refused sdk string fails naming package, pubspec.yaml and environment.sdk."""
    env = unittest.begin(ctx)

    err = pubspec_environment_error(_SDK_BAD_STRING_PUBSPEC, "probe_pkg/pubspec.yaml")
    asserts.true(env, err != None, "bad sdk string is refused")
    asserts.true(env, "probe_pkg" in err, "refusal names the package: %s" % err)
    asserts.true(env, "pubspec.yaml" in err, "refusal names pubspec.yaml: %s" % err)
    asserts.true(env, "environment.sdk" in err, "refusal names environment.sdk: %s" % err)
    asserts.true(env, '"3.10"' in err, "refusal quotes the value: %s" % err)

    return unittest.end(env)

def _bare_number_sdk_constraint_is_refused_test_impl(ctx):
    """A bare-number sdk fails naming package, pubspec.yaml and environment.sdk."""
    env = unittest.begin(ctx)

    err = pubspec_environment_error(_SDK_NON_STRING_PUBSPEC, "probe_pkg/pubspec.yaml")
    asserts.true(env, err != None, "bare-number sdk is refused")
    asserts.true(env, "probe_pkg" in err, "refusal names the package: %s" % err)
    asserts.true(env, "pubspec.yaml" in err, "refusal names pubspec.yaml: %s" % err)
    asserts.true(env, "environment.sdk" in err, "refusal names environment.sdk: %s" % err)
    asserts.true(env, '"3.5"' in err, "refusal quotes the value: %s" % err)

    return unittest.end(env)

def _clean_sdk_constraints_read_as_before_test_impl(ctx):
    """A valid, null or missing `environment.sdk` reads exactly as before.

    The predicate is refusal-only: anything it does not refuse returns
    None, and the spoke derives the language version down the old path.
    """
    env = unittest.begin(ctx)

    for content in [
        {"name": "probe_pkg", "environment": {"sdk": "^3.0.0"}},
        {"name": "probe_pkg", "environment": {"sdk": None}},
        {"name": "probe_pkg"},
    ]:
        asserts.true(
            env,
            pubspec_environment_error(content, "probe_pkg/pubspec.yaml") == None,
            "sdk block reads as before: %s" % content,
        )

    return unittest.end(env)

def _sdk_spoke_emits_env_keys_when_enabled_test_impl(ctx):
    env = unittest.begin(ctx)

    flutter_content = make_flutter_sdk_build_content(
        name = "flutter",
        deps = ["meta"],
        language_version = "3.11",
        hub_name = "hub",
        env_keys = True,
    )
    asserts.true(env, 'load(":env_keys.bzl", "ENV_KEYS")' in flutter_content, flutter_content)
    asserts.true(env, "env_keys = ENV_KEYS," in flutter_content, flutter_content)

    other_content = make_flutter_sdk_build_content(
        name = "flutter_test",
        deps = [],
        language_version = "3.11",
        hub_name = "hub",
        env_keys = True,
    )
    asserts.true(env, 'load(":env_keys.bzl", "ENV_KEYS")' in other_content, other_content)
    asserts.true(env, "env_keys = ENV_KEYS," in other_content, other_content)

    return unittest.end(env)

def _sdk_spoke_disables_library_digests_test_impl(ctx):
    """SDK spokes disable library digests only when `library_digests = False`."""
    env = unittest.begin(ctx)
    expected = 'package(features = ["-%s"])' % LIBRARY_DIGESTS_FEATURE

    default_content = make_flutter_sdk_build_content(
        name = "flutter",
        deps = ["meta"],
        language_version = "3.11",
        hub_name = "hub",
    )
    asserts.false(env, "package(" in default_content, default_content)
    asserts.false(env, LIBRARY_DIGESTS_FEATURE in default_content, default_content)

    for pkg, rule_call in [("flutter", "flutter_library("), ("flutter_test", "dart_library(")]:
        content = make_flutter_sdk_build_content(
            name = pkg,
            deps = ["meta"],
            language_version = "3.11",
            hub_name = "hub",
            env_keys = True,
            library_digests = False,
        )
        pkg_at = content.find(expected)
        load_at = content.rfind("load(")
        rule_at = content.find(rule_call)
        asserts.true(env, pkg_at != -1, content)
        asserts.true(env, load_at < pkg_at and pkg_at < rule_at, content)

    return unittest.end(env)

def _app_env_libraries_test_impl(ctx):
    env = unittest.begin(ctx)
    texts = {
        "lib/src/flavor.dart": "const f = String.fromEnvironment('FLUTTER_APP_FLAVOR');",
        "lib/src/needy.dart": "import 'x.dart';\nconst f = String.fromEnvironment('FLUTTER_BUILD_NAME');",
        "lib/src/version.dart": "library;\nconst v = String.fromEnvironment('FLUTTER_BUILD_NAME');",
    }

    def libraries(files):
        return app_env_libraries(files, lambda path: texts[path])

    # Only the libraries that read one of the app's keys, with every key they read.
    asserts.equals(
        env,
        struct(srcs = ["lib/src/flavor.dart", "lib/src/version.dart"], env_keys = ["FLUTTER_APP_FLAVOR", "FLUTTER_BUILD_NAME", "OTHER"], problem = ""),
        libraries({
            "lib/src/version.dart": ["FLUTTER_BUILD_NAME", "OTHER"],
            "lib/src/flavor.dart": ["FLUTTER_APP_FLAVOR"],
            "lib/src/release.dart": ["dart.vm.product"],
        }),
    )
    asserts.equals(env, struct(srcs = [], env_keys = [], problem = ""), libraries({"lib/src/release.dart": ["dart.vm.product"]}))

    # One library that cannot stand alone, or that may read anything: no division at all, and the reason.
    needy = libraries({"lib/src/flavor.dart": ["FLUTTER_APP_FLAVOR"], "lib/src/needy.dart": ["FLUTTER_BUILD_NAME"]})
    asserts.equals(env, [], needy.srcs)
    asserts.equals(env, "lib/src/needy.dart reads FLUTTER_BUILD_NAME and has an import, an export or a part", needy.problem)
    dynamic = libraries({"lib/src/any.dart": ["*"], "lib/src/flavor.dart": ["FLUTTER_APP_FLAVOR"]})
    asserts.equals(env, [], dynamic.srcs)
    asserts.equals(env, "lib/src/any.dart reads the environment by a key that is not written out", dynamic.problem)
    return unittest.end(env)

def _undivided_flutter_is_told_test_impl(ctx):
    env = unittest.begin(ctx)

    # Why it cannot be divided.
    asserts.equals(env, None, undivided_error("deps__flutter", "9.9.9", struct(srcs = ["lib/a.dart"], problem = "")))
    needy = undivided_error("deps__flutter", "9.9.9", struct(srcs = [], problem = "lib/a.dart is to blame"))
    asserts.true(env, "Flutter 9.9.9 cannot be divided" in needy and "lib/a.dart is to blame" in needy, needy)
    moved = undivided_error("deps__flutter", "9.9.9", struct(srcs = [], problem = ""))
    asserts.true(env, "no library reads FLUTTER_APP_FLAVOR, FLUTTER_BUILD_NAME, FLUTTER_BUILD_NUMBER" in moved, moved)

    # The application warns, for the SDK's own `flutter` alone.
    def whole(name = "flutter", repo = "deps__flutter", **attrs):
        return is_whole_flutter(struct(label = struct(name = name, repo_name = repo), rule = struct(attr = struct(**attrs))))

    asserts.true(env, whole(package_name = "flutter", package_part = None, env_keys = ["FLUTTER_APP_FLAVOR"]))
    asserts.true(env, whole(package_name = "flutter", package_part = None, env_keys = ["*"]))
    asserts.false(env, whole(package_name = "flutter", package_part = "part", env_keys = ["FLUTTER_APP_FLAVOR"]))
    asserts.false(env, whole(package_name = "flutter", package_part = None, env_keys = ["dart.vm.product"]))
    asserts.false(env, whole(name = "flutter_app_env", package_name = "flutter", package_part = None, env_keys = ["FLUTTER_APP_FLAVOR"]))
    asserts.false(env, whole(repo = "", package_name = "flutter", package_part = None, env_keys = ["*"]))
    asserts.false(env, whole(package_name = "other", env_keys = ["*"]))
    return unittest.end(env)

def _flutter_spoke_divides_the_app_env_libraries_test_impl(ctx):
    env = unittest.begin(ctx)

    def content(app_env, deps = ["meta"]):
        return make_flutter_sdk_build_content(
            name = "flutter",
            deps = deps,
            language_version = "3.11",
            hub_name = "hub",
            env_keys = True,
            library_digests = False,
            app_env = app_env,
        )

    divided = content(struct(srcs = ["lib/src/flavor.dart"], env_keys = ["FLUTTER_APP_FLAVOR"], problem = ""))
    part_at = divided.find('    name = "flutter_app_env",\n    srcs = [\n        "lib/src/flavor.dart",\n    ],\n')
    whole_at = divided.find('    name = "flutter",\n    package_part = ":flutter_app_env",\n    srcs = glob(\n        ["lib/**/*.dart"],\n        exclude = [\n            "lib/src/flavor.dart",\n        ],\n    ),\n')
    asserts.true(env, 0 <= part_at and part_at < whole_at, divided)
    asserts.equals(env, 2, divided.count('package_name = "flutter",'), divided)
    asserts.equals(env, 2, divided.count('language_version = "3.11",'), divided)
    asserts.equals(env, 1, divided.count('env_keys = ["FLUTTER_APP_FLAVOR"],'), divided)
    asserts.equals(env, 1, divided.count('visibility = ["//visibility:private"],'), divided)
    asserts.equals(env, 1, divided.count('visibility = ["//visibility:public"],'), divided)
    asserts.true(env, 'deps = [":flutter_app_env"] + hub_deps(' in divided, divided)
    asserts.true(env, 'deps = [":flutter_app_env"],' in content(struct(srcs = ["lib/a.dart"], env_keys = ["K"], problem = ""), deps = []))

    # One target, as before, and why.
    whole = content(None)
    asserts.false(env, "package_part" in whole, whole)
    refused = content(struct(srcs = [], env_keys = [], problem = "lib/a.dart is to blame"))
    asserts.true(env, "# lib/a.dart is to blame.\n" in refused, refused)
    asserts.false(env, "package_part" in refused, refused)
    asserts.equals(env, whole, content(struct(srcs = [], env_keys = [], problem = "")))
    return unittest.end(env)

def _undivided_listed_flutter_is_refused_test_impl(ctx):
    env = unittest.begin(ctx)
    texts = {
        "lib/src/flavor.dart": "const f = String.fromEnvironment('FLUTTER_APP_FLAVOR');",
        "lib/src/needy.dart": "import 'x.dart';\nconst f = String.fromEnvironment('FLUTTER_APP_FLAVOR');",
    }

    def refusals(version, path):
        refused = []
        app_env = divide_flutter(
            struct(name = "deps__flutter", attr = struct(flutter_version = version), read = lambda path, watch: texts[path]),
            {path: ["FLUTTER_APP_FLAVOR"]},
            refuse = refused.append,
        )
        asserts.equals(env, [path] if path == "lib/src/flavor.dart" else [], app_env.srcs)
        return refused

    asserts.true(env, len(FLUTTER_SDK_ARCHIVES) > 0)
    for version in FLUTTER_SDK_ARCHIVES:
        asserts.equals(env, [], refusals(version, "lib/src/flavor.dart"))
        refused = refusals(version, "lib/src/needy.dart")
        asserts.equals(env, 1, len(refused))
        said = "".join(refused)
        asserts.true(env, "Flutter %s cannot be divided" % version in said and "lib/src/needy.dart reads" in said, said)

    # A local SDK, and a version that only the root module registers.
    for version in ["", "9.9.9"]:
        asserts.equals(env, [], refusals(version, "lib/src/needy.dart"))
    return unittest.end(env)

def _undivided_flutter_warns_a_flavored_or_versioned_app_test_impl(ctx):
    env = unittest.begin(ctx)
    nodes = [
        struct(label = "@@deps__meta//:meta", whole_flutter = False),
        struct(label = "@@deps__flutter//:flutter", whole_flutter = True),
    ]

    def warnings(nodes, flavor = "", version_defines = None):
        said = []
        app = struct(label = "//:app", attr = struct(flavor = flavor))
        warn_of_whole_flutter(app, nodes, version_defines, warn = said.append)
        return said

    for warned in [warnings(nodes, flavor = "dev"), warnings(nodes, version_defines = "version.defines")]:
        asserts.equals(env, 1, len(warned))
        said = "".join(warned)
        asserts.true(env, said.startswith("WARNING: //:app: "), said)
        asserts.true(env, "@@deps__flutter//:flutter says why" in said, said)
        asserts.true(env, "An application without them loses nothing." in said, said)
    asserts.equals(env, [], warnings(nodes))
    asserts.equals(env, [], warnings(nodes[:1], flavor = "dev", version_defines = "version.defines"))
    return unittest.end(env)

_app_env_libraries_test = unittest.make(_app_env_libraries_test_impl)
_undivided_flutter_is_told_test = unittest.make(_undivided_flutter_is_told_test_impl)
_undivided_listed_flutter_is_refused_test = unittest.make(_undivided_listed_flutter_is_refused_test_impl)
_undivided_flutter_warns_a_flavored_or_versioned_app_test = unittest.make(
    _undivided_flutter_warns_a_flavored_or_versioned_app_test_impl,
)
_flutter_spoke_divides_the_app_env_libraries_test = unittest.make(
    _flutter_spoke_divides_the_app_env_libraries_test_impl,
)
_derives_the_language_version_from_the_sdk_constraint_test = unittest.make(
    _derives_the_language_version_from_the_sdk_constraint_test_impl,
)
_reads_runtime_deps_without_dev_deps_test = unittest.make(
    _reads_runtime_deps_without_dev_deps_test_impl,
)
_flutter_spoke_declares_its_language_version_test = unittest.make(
    _flutter_spoke_declares_its_language_version_test_impl,
)
_non_flutter_spoke_declares_its_language_version_test = unittest.make(
    _non_flutter_spoke_declares_its_language_version_test_impl,
)
_pubspec_without_environment_yields_no_language_version_test = unittest.make(
    _pubspec_without_environment_yields_no_language_version_test_impl,
)
_bad_string_sdk_constraint_is_refused_test = unittest.make(
    _bad_string_sdk_constraint_is_refused_test_impl,
)
_bare_number_sdk_constraint_is_refused_test = unittest.make(
    _bare_number_sdk_constraint_is_refused_test_impl,
)
_clean_sdk_constraints_read_as_before_test = unittest.make(
    _clean_sdk_constraints_read_as_before_test_impl,
)
_sdk_spoke_emits_env_keys_when_enabled_test = unittest.make(
    _sdk_spoke_emits_env_keys_when_enabled_test_impl,
)
_sdk_spoke_disables_library_digests_test = unittest.make(
    _sdk_spoke_disables_library_digests_test_impl,
)

def flutter_sdk_package_test_suite(name):
    small_unittest_suite(
        name,
        _app_env_libraries_test,
        _undivided_flutter_is_told_test,
        _undivided_listed_flutter_is_refused_test,
        _undivided_flutter_warns_a_flavored_or_versioned_app_test,
        _flutter_spoke_divides_the_app_env_libraries_test,
        _derives_the_language_version_from_the_sdk_constraint_test,
        _reads_runtime_deps_without_dev_deps_test,
        _flutter_spoke_declares_its_language_version_test,
        _non_flutter_spoke_declares_its_language_version_test,
        _pubspec_without_environment_yields_no_language_version_test,
        _bad_string_sdk_constraint_is_refused_test,
        _bare_number_sdk_constraint_is_refused_test,
        _clean_sdk_constraints_read_as_before_test,
        _sdk_spoke_emits_env_keys_when_enabled_test,
        _sdk_spoke_disables_library_digests_test,
    )
