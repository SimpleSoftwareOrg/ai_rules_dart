"""Rules for building, testing, and analyzing Dart code.

Load this file from your BUILD files to access the following rules:

- `dart_library`: Collects Dart sources and propagates dependency information. Does not compile.
- `dart_package_metadata`: Declares a Dart package's name and language version once, for every rule that builds part of it.
- `dart_source_set`: Assembles Dart sources (hand-written + generated) into one directory.
- `dart_binary`: Compiles a Dart application (`exe`, `aot-snapshot`, `kernel`, `jit-snapshot`, or `auto`, which picks `exe` or `kernel` from the `//dart:auto_binary_mode` setting).
- `dart_binary_bundle`: Packages a `dart_binary` into a standalone folder with `bin/<exe>` and `lib/<libraries>` (and optional `share/<data>`).
- `dart_test`: Runs a Dart test file using the Dart VM.
- `dart_test_group`: Experimental. Runs several `dart_test` or `dart_web_test` files in one `package:test` process.
- `dart_web_test`: Runs a `package:test` suite in headless Chrome.
- `dart_analysis_options`: An `analysis_options.yaml` plus the packages its `include:` directives resolve against.
- `dart_analysis_config`: Lists every `dart_analysis_options` for the `dart_analyze` aspect (`//dart:analyze.bzl`), which runs `dart analyze` and the `dart format` check under `bazel test`.
- `dart_analysis_test`: Runs the `dart_analyze` aspect's checks on named targets `bazel test //...` cannot reach (tagged `manual`, fixtures).
- `dart_fix`: Applies `dart fix` to a target's own sources via `bazel run`, under the `dart_analyze` aspect's options.
- `dart_format`: Formats workspace files via `bazel run`, under the options the `dart_analyze` aspect's format check applies.
- `dart_js_binary`: Compiles a Dart web application to JavaScript.
- `dart_wasm_binary`: Compiles a Dart web application to WebAssembly.
- `dart_build_runner`: Builds a Dart package's generated files with the `build_runner` builders of the lock, byte for byte what `dart run build_runner build` writes.
- `build_runner_sdk_summary`: The SDK summary `dart_build_runner` needs for a package that imports Flutter.
- `dart_code_asset`: Binds a native dynamic library — a Bazel-built `cc_shared_library` or a pinned prebuilt file — to a Dart code-asset id, for a `dart_library`'s `code_assets` (or a `dart_test`/`dart_binary`'s).
- `dart_link_hook`: Runs packages' `hook/link.dart` over a `dart_binary`'s recorded uses and collects the data assets they emit.
"""

load("@dart_projects//:index.bzl", "PROJECTS")
load("//dart:providers.bzl", _DartCodeAssetInfo = "DartCodeAssetInfo")
load("//dart/build_runner/private:build_runner.bzl", _build_runner_sdk_summary = "build_runner_sdk_summary", _dart_build_runner = "dart_build_runner")
load("//dart/private:dart_analysis_options.bzl", _dart_analysis_options = "dart_analysis_options")
load("//dart/private:dart_analysis_test.bzl", _dart_analysis_test = "dart_analysis_test")
load("//dart/private:dart_analyze_aspect.bzl", _dart_analysis_config = "dart_analysis_config")
load("//dart/private:dart_binary.bzl", _dart_binary = "dart_binary", _dart_binary_from_pubspec = "dart_binary_from_pubspec")
load("//dart/private:dart_binary_bundle.bzl", _dart_binary_bundle = "dart_binary_bundle")
load("//dart/private:dart_code_asset.bzl", _dart_code_asset = "dart_code_asset")
load("//dart/private:dart_fix.bzl", _dart_fix = "dart_fix")
load("//dart/private:dart_format.bzl", _dart_format = "dart_format")
load("//dart/private:dart_library.bzl", _dart_library = "dart_library")
load("//dart/private:dart_link_hook.bzl", _dart_link_hook = "dart_link_hook")
load("//dart/private:dart_package_member.bzl", _dart_package_member = "dart_package_member")
load("//dart/private:dart_package_metadata.bzl", _dart_package_metadata = "dart_package_metadata")
load("//dart/private:dart_test.bzl", _dart_test = "dart_test", _dart_test_from_pubspec = "from_pubspec_dart_test")
load("//dart/private:dart_test_group.bzl", _dart_group_test = "dart_group_test")
load("//dart/private:dart_web_application.bzl", _dart_js_binary = "dart_js_binary", _dart_wasm_binary = "dart_wasm_binary")
load("//dart/private:dart_web_test.bzl", _dart_web_test = "dart_web_test")
load("//dart/private:project_defaults.bzl", "project_identity", "project_language_version", "project_of", "project_test_dir", "project_test_files")
load("//dart/private:source_set.bzl", _dart_source_set = "dart_source_set")

visibility("public")

# The project defaults of a target in a project's own package (see
# `project_defaults.bzl`); what a target states wins.

def dart_library(name, **kwargs):
    """The `dart_library` rule, with its project's language version by default.

    In the directory of a project the `pub` extension knows (a `pubspec.yaml`
    a root-module `pub.from_lock` lock names), `language_version` defaults to
    the one pub writes for the pubspec (its `environment: sdk:` lower bound),
    unless the target states `language_version`, `package` or `members`.
    Elsewhere, and for every other attribute, it is the rule.

    Args:
      name: The target's name.
      **kwargs: The `dart_library` rule's attributes.
    """
    project_language_version(kwargs, project_of(PROJECTS))
    _dart_library(name = name, **kwargs)

def dart_binary(name, **kwargs):
    """The `dart_binary` rule, a member of its project's package by default.

    In a project's directory, `package_name` and `language_version` default to
    the pubspec's `name` and language version, unless the target states
    `package_name`, `language_version` or `package`, or names a `main` or
    `srcs` of another package. Elsewhere, and for every other attribute, it is
    the rule.

    Args:
      name: The target's name.
      **kwargs: The `dart_binary` rule's attributes.
    """
    if not project_identity(kwargs, project_of(PROJECTS)):
        _dart_binary(name = name, **kwargs)
    else:
        _dart_binary_from_pubspec(name = name, **kwargs)

def dart_test(name, **kwargs):
    """The `dart_test` rule, run as `dart test` runs it by default.

    In a project's directory: `package_name` and `language_version` default as
    for `dart_binary`; `pubspec` defaults to the project's `pubspec.yaml`, so
    the test runs in its directory; and `data` gains the project's
    `dart_test.yaml` and every file under its `test/` that is not Dart source,
    not hidden, not under `failures/` and not in a directory with a BUILD file
    of its own (`test_data = False` leaves those files out, so a fixture edit
    reruns only the tests that name it in `data`). A file there whose name cannot be a label fails the package's
    tests at analysis, naming it. Elsewhere, and for every other attribute, it
    is the rule.

    Args:
      name: The target's name.
      **kwargs: The `dart_test` rule's attributes.
    """
    project = project_of(PROJECTS)
    from_pubspec = project_identity(kwargs, project)
    project_test_dir(kwargs, project)
    project_test_files(kwargs, project, "dart_test")
    if not from_pubspec:
        _dart_test(name = name, **kwargs)
    else:
        _dart_test_from_pubspec(name = name, **kwargs)

def dart_test_group(name, concurrency = None, tags = None, **kwargs):
    """Experimental. Runs the files of several `dart_test` targets in one `package:test` process.

    For full runs of many small files: what a test process costs to start is
    paid once, not once per file. Each file keeps its own isolate, annotations
    and results. The group compiles nothing and reuses the members' kernels.
    A file that calls `exit()` or changes `Directory.current` affects the
    others. An edit of one file reruns every file of the group, so keep the
    separate targets for editing: the members stay targets of their own.
    The members can be `dart_web_test` targets on web modules instead. They
    run in one browser, one file at a time, and share its IndexedDB and
    caches. A file that breaks the browser fails the group.
    Use `dart_test_group` only where the suite host does not apply and most runs
    repeat all the tests; otherwise separate `dart_test` targets cost less.

    Args:
      name: The target's name.
      concurrency: Experimental. How many files run at a time, by default 4. Over
        1, the target gets a `cpu:<concurrency>` tag, so Bazel reserves as many
        CPUs. Browser tests take 1. That is the default when one of `tests` is a
        `dart_web_test` declared above the group in the same package.
      tags: The target's tags.
      **kwargs: `tests`, the `dart_test` or `dart_web_test` targets, and the common test
        attributes (`size`, `timeout`, `flaky`). There is no `shard_count`.
    """
    if type(concurrency) == "select":
        fail("dart_test_group %s: `concurrency` takes a number, not `select()`: the `cpu:` tag is written from it" % name)
    tags = tags or []
    tests = kwargs.get("tests")
    browser = False
    for test in tests if type(tests) == "list" else []:
        member = native.existing_rule(test.removeprefix(":")) if type(test) == "string" else None
        if member and member.get("target_compatible_with"):
            fail("dart_test_group %s: %s has `target_compatible_with`, which would skip the whole group; leave it out" % (name, test))
        browser = browser or (member != None and member["kind"] == "dart_web_test")
    if concurrency == None:
        concurrency = 1 if browser else 4
    if concurrency > 1 and not [tag for tag in tags if tag.startswith("cpu:")]:
        tags = tags + ["cpu:%d" % concurrency]
    _dart_group_test(name = name, concurrency = concurrency, tags = tags, **kwargs)

dart_package_member = _dart_package_member
dart_package_metadata = _dart_package_metadata
dart_source_set = _dart_source_set
dart_analysis_options = _dart_analysis_options
dart_analysis_config = _dart_analysis_config
dart_analysis_test = _dart_analysis_test
dart_binary_bundle = _dart_binary_bundle
dart_fix = _dart_fix
dart_format = _dart_format
dart_js_binary = _dart_js_binary
dart_wasm_binary = _dart_wasm_binary
dart_web_test = _dart_web_test
dart_build_runner = _dart_build_runner
build_runner_sdk_summary = _build_runner_sdk_summary
dart_code_asset = _dart_code_asset
dart_link_hook = _dart_link_hook
DartCodeAssetInfo = _DartCodeAssetInfo
