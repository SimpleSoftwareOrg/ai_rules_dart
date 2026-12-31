"""The providers a `package:test` runner target carries.

Kept in a leaf file so `//dart:providers.bzl` can re-export them: the rule file
that builds them (`dart_test_runner.bzl`) itself loads `//dart:providers.bzl`.
"""

visibility(["//dart/..."])

DartTestRunnerInfo = provider(
    doc = "The `package:test` runner built from a `package:test` library.",
    fields = {
        "runner": "File: the runner the launcher runs — its kernel (`.dill`), or the app-JIT snapshot of it where one was built.",
        "sdk_version": "str: The Dart SDK version that compiled `runner` when it is a kernel, or empty.",
        "suite_host": "Experimental. `DartTestSuiteHostInfo` or None: the snapshot tests start from. Absent or None when `//dart:test_suite_host=false` and where it cannot be built.",
    },
)

DartTestRunnerSnapshotInfo = provider(
    doc = "The app-JIT snapshot of a `package:test` runner, or `None` where it cannot be built.",
    fields = {
        "snapshot": "File or None: the snapshot, written by the exec SDK's `dart`.",
    },
)

DartTestSuiteHostInfo = provider(
    doc = "The app-JIT snapshot of the suite host (`suite_host.dart`), which a test's isolate starts from.",
    fields = {
        "snapshot": "File or None: the snapshot, written by the exec SDK's `dart`, or None where it cannot be built.",
        "base_dill": "File or None: the shared base kernel the snapshot holds. A test linked against another one must not run in the host.",
    },
)

DartTestSuiteInfo = provider(
    doc = "What `dart_test_group` needs to run a `dart_test`'s kernel in one `package:test` process with others. " +
          "A `dart_test` returns it when it runs under the `package:test` runner.",
    fields = {
        "dill": "File: the linked kernel of the test.",
        "base_dill": "File or None: the shared kernel `dill` is a delta against.",
        "part": "File or None: the shared part `.part.dill` of a dependency (paired with `part_ref`), or legacy `<name>.part` when `part_ref` is None. None when the test has no candidate shared part.",
        "part_ref": "File or None: `<name>.part_ref` manifest naming `part` when `dill` omits it, or empty when `dill` keeps a whole program. None when no shared part is configured.",
        "test_path": "str: the test's path as the runner names it.",
        "main": "File: the test's source, which the runner reads for its annotations.",
        "package_roots": "File: the packages of the runtime package config.",
        "packages": "list or depset of `DartPackageInfo`: the records `package_roots` lists.",
        "runner": "File: the `package:test` runner.",
        "project_dir": "str or None: the directory the test runs in, as `RULES_DART_TEST_PROJECT_DIR` names it.",
        "launcher_env": "dict: the launcher variables that choose the VM and the cases (runner, VM, tags).",
        "env": "dict: the test's `env`, with locations expanded.",
        "env_inherit": "list of str: the test's `env_inherit`.",
        "args": "list of str: the test's `args`.",
        "has_code_assets": "bool: whether the test ships native code assets.",
        "runfiles": "runfiles: everything the test needs at run time.",
    },
)
