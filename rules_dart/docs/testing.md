# Testing with `dart_test`

| `dart test`                                      | Bazel                                                                                                                                           |
| ------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------- |
| `--name <regex>`                                 | `--test_filter=<regex>`                                                                                                                         |
| `--tags <selector>`, `--exclude-tags <selector>` | `include_tags`, `exclude_tags` attributes (and keys in `dart_test.yaml`); each entry is a complete selector                                     |
| `--total-shards <n>`                             | `shard_count = <n>` on the `dart_test`                                                                                                          |
| `--concurrency <n>`                              | `--local_test_jobs=<n>` limits how many test targets run at once; a `dart_test` is one suite, so it has no per-target concurrency option        |
| `--test-randomize-ordering-seed=1`               | `--test_arg=--test-randomize-ordering-seed=1`, or `=random`; `args` on the target works too                                                     |
| `--reporter=<name>`                              | `--test_output=all` or `--test_output=streamed`; the runner always passes `--reporter=expanded`                                                 |
| `--file-reporter=<name>:<file>`                  | `test.xml` in `bazel-testlogs/<package>/<target>/test.xml`                                                                                      |
| `retry: <n>` on a case                           | works; for a whole target use `--flaky_test_attempts=<n>` (`flaky = True` gets 3 attempts at the default)                                       |
| `--timeout <duration>`                           | `size` or `timeout` on the target; a `timeout:` on a case still applies                                                                         |
| `--coverage-path <file>`                         | `bazel coverage --combined_report=lcov ...`, which writes `bazel-out/_coverage/_coverage_report.dat`                                            |
| `--pause-after-load`                             | `bazel run //<pkg>:<target> -- --debug` (see [Debugging a test](#debugging-a-test))                                                             |
| `-P`, `--preset`                                 | not yet (see also: [#734](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/734)); a preset the file selects with `add_presets` applies |
| `-p chrome`                                      | `dart_web_test` (see [Browser tests](#browser-tests-dart_web_test))                                                                             |

The filter, sharding, tag selectors and per-case report need `package:test` as a
direct entry in `deps` (for example `@pub_deps//:test`). The runner comes from
that target. A test whose `main` does not use `package:test` runs directly, and
fails if given `--test_filter`, `shard_count`, `include_tags` or `exclude_tags`.

`--test_arg` values other than the ordering seed reach the test's `main` when it
takes a `List<String>`. The seed goes to `package:test` instead, and a plain
`main` ignores it.

The runner prints the seed it shuffled with:

```text
Shuffling test order with --test-randomize-ordering-seed=12345
```

Pass that number back to repeat the order. A seed in a target's `args` is
overridden by `--test_arg`.

## Browser tests (`dart_web_test`)

`dart_web_test` compiles a `package:test` suite to JavaScript and runs it in the
pinned headless Chrome, so code using `package:web` or `dart:js_interop` runs
without a browser installed on the machine:

```starlark
load("@rules_dart//dart:defs.bzl", "dart_web_test")

dart_web_test(
    name = "dom_test",
    size = "small",
    main = "test/dom_test.dart",
    pubspec = "pubspec.yaml",
    deps = [
        ":my_pkg",
        "@pub_deps//:test",
        "@pub_deps//:web",
    ],
)
```

- The browser is pinned for Linux and macOS target platforms, `x86_64` and `arm64`, so a
  client of any OS can run the tests on Linux executors. For another target
  platform `bazel test //...` skips the test without downloading a browser, and
  naming it fails on the constraint
  `chrome_headless_shell_requires_linux_or_macos`.
- `deps` must list `package:test` directly (for example `@pub_deps//:test`),
  as for `dart_test`. `dart_web_test` requires `package:test` 1.34.0 or newer;
  older versions fail analysis with the resolved version and `1.34.0` in the
  message, because before 1.34.0 the browser runner does not follow the
  symlinks a Bazel runfiles tree is made of.
- The test source keeps its `@TestOn('browser')` annotation; the runner reads
  it from the test file at run time, so `pubspec` puts the test in its project
  directory as for `dart_test`.
- The runner starts `package:test` with `-p chrome --precompiled=<dir>`,
  points `CHROME_EXECUTABLE` at the pinned `chrome-headless-shell`, and writes
  the `override_platforms` setting that passes Chrome `--no-sandbox` into its
  own `DART_TEST_CONFIG`. The pinned Chrome runtime libraries and font
  configuration come from runfiles.
- Each run's browser profile and temporary files live in that test's own
  directory under `TEST_TMPDIR`, so two tests never share a profile.
- `defines` are `-D` compile declarations, as on `dart_test`;
  `srcs` adds Dart sources compiled with the suite, `env` sets the runner's
  environment and `data` adds files to its runfiles. Browser code has no
  `dart:io`, and a test that reads files cannot be compiled for the browser.
- `--test_filter` works as for `dart_test`. Shards and tag attributes are not
  yet available on `dart_web_test` (see [#593](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/593)).

### Web modules (experimental)

By default dart2js compiles each test with all of its dependencies as one program, so
an edit to a library compiles the program of every test that uses it. With `dartdevc`, the compiler of
`flutter run -d chrome`, each `dart_library` is a JavaScript module that all tests share: the
same edit compiles that library, and the tests only run again. In `.bazelrc`:

```
build --@rules_dart//dart:web_test_compiler=dartdevc
```

`compiler = "dartdevc"` or `compiler = "dart2js"` on a `dart_web_test` decides for that test and wins
over the setting. Under `-c opt` the setting is not read, and dart2js compiles every test that does not
name its compiler: run `bazel test -c opt` on CI to test the code that ships.

A test that cannot be built from modules fails the build and says why: a library whose
files Bazel does not know before the build (`srcs_dir`), a source listed both in the test's `srcs`
and by a library of its `deps`, or a Dart SDK without the files of `dartdevc`.
Set `compiler = "dart2js"` on it, or repair what the message names. A test with its own
`defines` compiles its dependencies once more for them.

The two compilers differ in small ways. A test that passes with dart2js can fail on
modules when it depends on one of these:

| The test expects                                                                           | With `dartdevc`                                                       | Way out                                   |
| ------------------------------------------------------------------------------------------ | --------------------------------------------------------------------- | ----------------------------------------- |
| to catch a `null` that JavaScript throws, or a promise rejected with it                    | no `catch` gets it: "Unexpected null value"                           | `compiler = "dart2js"`                    |
| the exact text of an error, such as `'$e' == 'Unsupported operation: add'`                 | another text; a failed assert also names its file and line            | expect the type: `throwsUnsupportedError` |
| a `TypeError` from a dynamic call on `null`                                                | `NoSuchMethodError`, as on the VM                                     | `throwsA(isA<Error>())`                   |
| `ConcurrentModificationError` when a list grows while it is iterated                       | the list grows until JavaScript has no larger one, then another error | `compiler = "dart2js"`                    |
| the `runtimeType` or `toString()` of a function, a list, a JavaScript object or a DOM node | another text                                                          | test a property                           |
| an error from a dynamic read of a JavaScript object's property                             | the value                                                             | use `dart:js_interop` types               |
| `bool.fromEnvironment('dart.tool.dart2js')` to be true                                     | false; `dart.tool.dartdevc` is true                                   | `dart.library.js_interop`                 |
| a stack trace of JavaScript frames                                                         | Dart files and lines, and more frames                                 | do not compare traces                     |

A lazy top-level variable read inside a string interpolation is evaluated in its place, as the
language says; dart2js can read its neighbours first (`'$order $lazy $order'`).

## `dart_test.yaml`

The project's `dart_test.yaml` is read from the directory the test runs in, as
under `dart test`. The `dart_test` macro puts the project's file in `data`.
A per-user `~/.dart_test.yaml` is ignored: the runner points
`DART_TEST_CONFIG` at a file that does not exist.

| Key                                                        | Outcome   | Notes                                                                                                                                        |
| ---------------------------------------------------------- | --------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| `timeout`                                                  | no effect | The runner passes `--timeout=<TEST_TIMEOUT>s`; use Bazel `size`/`timeout`. A `timeout:` on a test case still applies.                        |
| `suite_load_timeout`                                       | applies   | Bounds loading the suite; Bazel's timeout still ends the test.                                                                               |
| `ignore-timeouts`                                          | no effect | Bazel's timeout still ends the test.                                                                                                         |
| `verbose_trace`, `chain_stack_traces`, `fold_stack_frames` | applies   | Stack trace output.                                                                                                                          |
| `js_trace`, `custom_html_template_path`                    | no effect | Browser tests only.                                                                                                                          |
| `skip`                                                     | applies   | Skips tests; `run_skipped` overrides.                                                                                                        |
| `retry`                                                    | applies   | Retries a failing case in `package:test`.                                                                                                    |
| `test_on`                                                  | applies   | Platform selector; only the VM runs.                                                                                                         |
| `allow_test_randomization`, `allow_duplicate_test_names`   | applies   | Passed to `package:test`.                                                                                                                    |
| `include`                                                  | applies   | The included file must be in `data`, or the test fails.                                                                                      |
| `paths`, `filename`                                        | no effect | The runner is given the test file path; it does not discover tests.                                                                          |
| `names`, `plain_names`                                     | applies   | Filter case names; every pattern must match.                                                                                                 |
| `include_tags`, `exclude_tags`                             | applies   | Combine with the target's `include_tags` and `exclude_tags`.                                                                                 |
| `platforms`                                                | error     | Only `vm` is built; another platform fails to load its suite.                                                                                |
| `compilers`                                                | error     | Leave unset (the default is `kernel`); another compiler fails with the precompiled suite.                                                    |
| `concurrency`                                              | no effect | One target is one suite; use `--local_test_jobs` across targets.                                                                             |
| `pause_after_load`                                         | error     | Use `bazel run //<pkg>:<target> -- --debug` instead (see [Debugging a test](#debugging-a-test)).                                             |
| `run_skipped`                                              | applies   | Runs skipped tests.                                                                                                                          |
| `reporter`                                                 | no effect | The runner passes `--reporter=expanded`; use `--test_output`.                                                                                |
| `file_reporters`                                           | applies   | Writes relative to the test's working directory; Bazel does not collect the file. A `json` entry is overridden by the runner's own report.   |
| `tags`                                                     | applies   | Tag declarations and per-tag settings; a per-tag `timeout` is overridden by Bazel.                                                           |
| `add_tags`                                                 | applies   | Adds tags to matching tests.                                                                                                                 |
| `on_os`                                                    | applies   | Applied on the matching host OS.                                                                                                             |
| `on_platform`                                              | applies   | Applied when the selector matches `vm`.                                                                                                      |
| `override_platforms`                                       | error     | The VM platform cannot be customized; other platforms never run.                                                                             |
| `define_platforms`                                         | error     | Defining a platform does nothing; selecting one other than `vm` fails.                                                                       |
| `presets`                                                  | no effect | Defines presets only. Nothing selects one from the command line yet ([#734](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/734)). |
| `add_presets`                                              | applies   | Selects presets from the file; an unknown name fails the run.                                                                                |

A malformed file, an unknown value type, a missing `include` file or an unknown
preset name fails the test before it runs.

## Debugging a test

Start the test under `bazel run` with `--debug`. It starts the VM service, pauses
before the first test, prints the address IDEs read, and turns off the suite's
and cases' time limits:

```sh
bazel run //app:widget_test -- --debug
```

The runner prints one line such as:

```text
The Dart VM service is listening on http://127.0.0.1:52345/AbC=/
```

`--debug` waits for a person, so `bazel test --test_arg=--debug` fails with
`--debug waits for a person; use bazel run`. It can be combined with
`--test-randomize-ordering-seed=`; a sharded target runs all its cases.

In VS Code, add an attach configuration to `.vscode/launch.json` and paste the
printed URI as `vmServiceUri`:

```json
{
  "name": "Bazel test (debug)",
  "type": "dart",
  "request": "attach",
  "vmServiceUri": "http://127.0.0.1:52345/AbC=/"
}
```

Set breakpoints in `lib/` or the test file, start the configuration, and resume
when the debugger attaches. In IntelliJ and Android Studio, choose
**Run -> Attach to Process** (or **Attach to Dart VM**) and enter the same URI
in the Dart VM Service field, set breakpoints, then resume the isolate. Press
Ctrl+C in the terminal to stop the run.

Do not set `DART_VM_OPTIONS` for `bazel test` or `bazel run`: the precompiled
launcher reads it at startup and fails with `Setting VM flags failed:
Unrecognized flags: ...`. Use `--debug` (or `RULES_DART_VM_OPTIONS` on
`dart_binary`) instead.

## Coverage

```sh
bazel coverage --combined_report=lcov --instrumentation_filter='^//app[/:]' //app/...
genhtml bazel-out/_coverage/_coverage_report.dat -o coverage_html
```

`genhtml` comes from the `lcov` package. The combined LCOV report has line
(`DA`), function (`FN`, `FNDA`) and branch (`BRDA`) records. `SF:` is
workspace-relative for source files, `bazel-out/<cfg>/bin/...` for generated
files, and `external/...` for external repositories.

`--instrumentation_filter` is a regex over target labels. It selects the
targets whose Dart sources are measured and which generated files count.

`// coverage:ignore-line`, `// coverage:ignore-start` /
`// coverage:ignore-end` and `// coverage:ignore-file` are honored by default.
An unbalanced ignore directive fails the report, as does a collection that
reports none of the files it was asked to measure. A test whose loaded libraries
have no line that can run, only constants for example, passes with an empty
coverage file, and its log says so.

After an edit, `bazel coverage` runs the tests that `bazel test` would, and those
that cover a file whose ignored lines changed. The build hands a test the ignored
lines of its sources, in `<name>.coverage_ignores.json`, and not the sources: code
under test that opens a `.dart` file needs it in `data`, as under `bazel test`.

A test can run a program from its `data` with `Isolate.spawnUri`. A checked-in
program is known by its name: `.dill`, `.jit` or `.snapshot`. One with another
name fails the coverage run when it covers a library in `deps` that the test does
not import; rename it, or add that library's `.dart` files to `data`.

A generated `.dart` file gets into the report when it is in `srcs` (or `main`)
of a `dart_library`, `dart_source_set` or `dart_test` that the filter selects.
The `dart_test` writes the selected generated files' exec paths, one per line,
to `<name>.coverage_generated`; the runner adds them to the coverage manifest,
since Bazel's manifest lists only source files. The
`SF:` record is its exec path (`bazel-out/<cfg>/bin/...`), not the generator's
input path. `// coverage:ignore-file` leaves it out.

Bazel writes the combined report after every test finishes. A test in the same
invocation cannot read it.

## Tests that call `exit`

A `dart_test` with `package:test` fails when its run stops early, whatever the
exit code: a test (or code under test) that calls `exit()` ends the process, and
the cases after it never run. The log names the cases that had started and did
not finish, as far as the report got: an `exit()` can take the report's last
lines with it, and then no name is known. `dart test` passes such a run.

The exit code belongs to the whole process, so an isolate a test left over can
set `exitCode` to 0 after the run, where `dart test` passes. The target goes by
`package:test`'s report as well: it fails when the report records a failure or
is missing, and, without `--test_filter` and `shard_count`, when it shows no
test (exit code 79, as `package:test`'s own).

## Many files in one process (`dart_test_group`, experimental)

```starlark
load("@rules_dart//dart:defs.bzl", "dart_test", "dart_test_group")

[dart_test(
    name = name,
    size = "small",
    main = "test/%s.dart" % name,
    tags = ["manual"],
    deps = ["@pub_deps//:test"],
) for name in ["a_test", "b_test"]]

dart_test_group(
    name = "all_tests",
    size = "medium",
    tests = [":a_test", ":b_test"],
)
```

A group runs its members' files in one `package:test` process, as `dart test`
does. It compiles nothing: it uses the kernels of the members. What one test
process costs to start is paid once.

Measured on a hosted Linux runner with 4 CPUs, small test files and
`concurrency = 4`, the whole command:

| what runs                              | files | separate targets | group                             |
| -------------------------------------- | ----- | ---------------- | --------------------------------- |
| every test again, everything built     | 10    | 0.95 s           | 0.65 s                            |
| every test again, everything built     | 50    | 4.14 s           | 2.13 s                            |
| first build and test                   | 50    |                  | 11 to 12 % faster                 |
| CI with a disk cache, one library edit | 50    |                  | 17 to 19 % slower (+1.2 to 2.2 s) |
| one test file edited                   | 5     | 0.40 s           | 0.55 s                            |
| one test file edited                   | 20    | 0.45 s           | 1.14 s                            |
| one test file edited                   | 50    | 0.38 s           | 2.14 s                            |
| one test file edited, 200 ms per file  | 20    | 0.61 s           | 2.09 s                            |

**Use it** for many small files that have to run anyway, such as CI without
cached test results. Peak memory of the tests falls too: 194 to 149 MB with 50
files.

**It is slower in CI with a disk cache.** One edited file reruns the whole
group, so members the edit does not reach are no cache hits any more.

**Do not use it** for the loop of editing and testing, for the same reason.
Files that run long themselves gain little: 8 % with 10 files of 1 s each.

- The files share a process. A file that calls `exit()` fails the whole group.
  `Directory.current` set by one file is seen by the others, and they share one
  `TEST_TMPDIR`, at every `concurrency`: create files under a directory of the
  test's own.
- A file that reports no test fails the group, which names its target: no
  `test()` declared before `main` returned, `@TestOn` for another platform, or
  every test excluded by tags. Alone, each such target fails too. With
  `--test_filter` a file may have nothing to run: it passes when the runner
  loaded it and found no case, as the target does on its own.
- `concurrency` (default 4) is how many files run at a time. The target
  reserves as many CPUs.
- `--test_filter`, the ordering seed and `test.xml` (one `testsuite` per file)
  work as for one test. Set `size`, `timeout`, `flaky` and execution tags on the
  group: the members' do not apply to it. A file that hangs while it loads is
  not named when the time runs out; the members' own targets show which one.
- A group takes no `shard_count`, as every shard would load all the files; make
  several groups instead. With `--test_sharding_strategy=forced=N` it fails.
- Keep tests with `target_compatible_with` out of a group. One member that does
  not fit the platform makes Bazel skip the whole group, and `bazel test` of
  `//...` still passes, whatever the other members would report.
- Members share the runner, the `pubspec` directory, `include_tags`,
  `exclude_tags`, `env` and `env_inherit`. A member with `args` or native code
  assets is refused, and so are members that differ in having a `dart_test.yaml`
  in `data`, or in which package a package name stands for.
- **A test in a group can pass although it fails alone.** The `data` of all
  members is staged together, for example: a file that reads what only another
  member declares passes in the group. You find this only when you run each test
  alone, so do not use groups without such a run. Run this every night; then you
  learn of such a failure within a day:

  ```sh
  bazel test $(bazel query 'labels(tests, kind("^dart_group_test rule$", //...))')
  ```

- `--debug` and coverage stay with the separate targets: `bazel run` the file's
  own target. A group writes no coverage.

`//...` matches the group and its members, so it runs every file twice. Tag
either `manual`. With the group `manual` and named by CI, `bazel test //...` on
your machine runs the separate targets. With the members `manual`, as above:

- `bazel coverage //...` skips them.
- A new `dart_test` tagged `manual` runs nowhere until you add it to a group.
- `dart_analyze` and `dart_format` of rules_dart 1.13.0 and older do not check
  them, and nothing says so: list them in a `dart_analysis_test` there. Newer
  versions check them through the group.

### Browser tests in one Chrome

A group also takes `dart_web_test` targets on [web modules](#web-modules-experimental).
One Chrome starts, and runs their files one after another:

```starlark
load("@rules_dart//dart:defs.bzl", "dart_test_group", "dart_web_test")

[dart_web_test(
    name = name,
    size = "small",
    compiler = "dartdevc",
    main = "test/%s.dart" % name,
    tags = ["manual"],
    deps = ["@pub_deps//:test"],
) for name in ["a_web_test", "b_web_test"]]

dart_test_group(
    name = "web_tests",
    size = "medium",
    tests = [":a_web_test", ":b_web_test"],
)
```

Most of a small browser test is the start of Chrome and the loading of the
modules. A group pays for that once, and compiles nothing again. Counted with
20 small test files over 500 libraries, everything built, in billions of CPU
instructions, Bazel included, two rounds:

| what runs                                      | separate targets | group      |
| ---------------------------------------------- | ---------------- | ---------- |
| all 20 files, after an edit that reaches them  | 165.9, 168.1     | 37.6, 40.2 |
| one file of the 20, after an edit of that file | 13.2, 13.5       | 36.9, 39.6 |

**Use it** where an edit usually reaches most of the files, such as an edit to a
library below all of them. **It is the wrong choice** where you edit one test
file at a time: the group runs every file again. Computed from these numbers, the
group of 20 is cheaper from about five files that an edit reaches.

What the files share, and what they do not:

| of the browser                                                  | in a group                                              |
| --------------------------------------------------------------- | ------------------------------------------------------- |
| `window`, the document, static and top-level variables          | new for each file                                       |
| `localStorage`, `sessionStorage`, cookies that a script can see | cleared before each file                                |
| IndexedDB, `caches`, service workers                            | **shared**: a later file finds what an earlier one left |
| `window.top`, the page around the tests                         | **shared**                                              |

A file that stores something in a shared place removes it itself, or stays out of
the group.

- **A file that breaks the browser fails the group.** When a file crashes the
  browser or leaves the page, the group names it and counts it as failed. Each
  file that had not started yet then runs in a browser of its own, and its result
  counts. If the report does not tell which file it was, the group names those
  that it can be, and fails.
- **A file that hangs holds the whole group** until Bazel's time limit. The files
  after it have no result in that run: the log lists them as not started, and
  `test.xml` has an error for each.
- `concurrency` is 1. That is the default when one of `tests` is a
  `dart_web_test` declared above the group in the same package; write it
  otherwise. Another value fails.
- All members are browser tests, name `compiler = "dartdevc"` or get it from the
  setting, and agree on `defines`, `env` and the `pubspec` directory. So
  `bazel test -c opt` refuses a group whose members take their compiler from the
  setting.
- The files run in the order of `tests`.
- `--test_filter` and `test.xml` work as for the files alone. `shard_count`,
  forced shards and `--debug` are refused, and a group writes no coverage.

## Tests that fail only sometimes

```sh
bazel test //app:test --runs_per_test=50 --nocache_test_results
bazel test //app/... --test_filter='connects' --nocache_test_results
bazel test //app:test --test_arg=--test-randomize-ordering-seed=1 --nocache_test_results
bazel test //app:test --test_arg=--test-randomize-ordering-seed=random --nocache_test_results
bazel test //app:test --flaky_test_attempts=5 --nocache_test_results
```

- `--runs_per_test=50` runs each matched target 50 times. Without
  `--runs_per_test_detects_flakes`, any failed run fails the command. With it,
  Bazel reports a mixed result as `FLAKY` and still exits 0, so CI reads the
  test status to fail on it.
- `--test_filter=<regex>` runs only the cases whose names match. A target with
  no matching case passes. Quote a filter containing shell characters.
- `--test_arg=--test-randomize-ordering-seed=<n>` repeats one order.
  `=random` prints the chosen seed in `test.log`.
- `--flaky_test_attempts=5` runs a failed target up to 5 attempts; an integer
  applies to every target, while the default allows one attempt for a regular
  target and three for one with `flaky = True`. Bazel retries the whole target,
  not only the failed case. A per-case `retry:` retries only that case.
- `--nocache_test_results` forces the tests to run when Bazel has a result for
  the same command.

## Files and the test's environment

```starlark
dart_test(
    name = "fixture_test",
    size = "small",
    main = "test/fixture_test.dart",
    data = ["testdata/config.json"],
    env = {"CONFIG": "$(rlocationpath testdata/config.json)"},
    deps = ["@pub_deps//:test"],
)
```

- **`data`** adds files to runfiles. In a project package the macro already
  adds every non-Dart file under `test/` (not hidden, not `failures/`, not in a
  directory with its own `BUILD.bazel`) to `data`, and stages `pubspec.yaml`
  and `dart_test.yaml` in runfiles. List files outside `test/` yourself.
- **Working directory.** A test in a project package runs in the package's
  directory in its runfiles, so `File('test/fixtures/x.json')` and
  `File('pubspec.yaml')` resolve as under `dart test`. A test outside a project
  runs in the runfiles root of the main repository. `Runfiles.rlocation()` or
  `$(rlocationpath ...)` reaches every file in runfiles.
- **`env`** sets environment variables for the test. Values expand location
  functions such as `$(rlocationpath ...)` for labels in `data`. A key starting
  with `RULES_DART_` fails analysis. `env_inherit` lists variables to pass
  through from the environment `bazel test` runs in.
- **`defines`** are compile-time `-D` declarations for `String.fromEnvironment`.
  They are resolved by the build-time compile; they are not runtime environment
  variables.
- **`TEST_TMPDIR`** is a writable directory Bazel makes for each test run. Write
  temporary files there, not in the working directory or runfiles, and read it
  with `Platform.environment['TEST_TMPDIR']`.

## Packages and benchmarks

Pure-Dart packages need no setup beyond the lock and `deps`. Examples are
`mocktail`, `checks` and `fake_async`. Add them in `pubspec.yaml`:

```sh
bazel run @rules_dart//dart -- pub add dev:mocktail dev:checks dev:fake_async
```

Then list the hub target in each target that imports the package:

```starlark
dart_test(
    name = "service_test",
    size = "small",
    main = "test/service_test.dart",
    deps = [
        ":service",
        "@pub_deps//:mocktail",
        "@pub_deps//:test",
    ],
)
```

`mockito` generates its mock classes. Add `mockito` and `build_runner` as dev
dependencies, annotate the test, and declare a `dart_build_runner` for the
generated file:

```starlark
load("@rules_dart//dart:defs.bzl", "dart_build_runner", "dart_test")

OUTS = ["test/service_test.mocks.dart"]

dart_build_runner(
    name = "gen",
    outs = OUTS,
    runner = "@pub_deps//build_runner",
    deps = [
        "@pub_deps//:mockito",
        "@pub_deps//:test",
    ],
)

dart_test(
    name = "service_test",
    size = "small",
    srcs = [":test/service_test.mocks.dart"],
    main = "test/service_test.dart",
    deps = [
        ":service",
        "@pub_deps//:mockito",
        "@pub_deps//:test",
    ],
)
```

See [build_runner.md](build_runner.md) for `checked_in` and the other builder
attributes.

A benchmark is a `dart_binary`, not a `dart_test`: a test runs on the
non-product VM with asserts enabled. Run the binary in an optimized build:

```starlark
load("@rules_dart//dart:defs.bzl", "dart_binary")

dart_binary(
    name = "bench",
    main = "bench/bench.dart",
    deps = [":lib"],
)
```

```sh
bazel run -c opt //:bench
```

## VM options

Do not set `DART_VM_OPTIONS` for `bazel test` or `bazel run`. A `dart_test`
fails when it is set: the precompiled test launcher reads it at startup and
stops with `Setting VM flags failed: Unrecognized flags: ...`. A compiled `exe`
binary and the `kernel` launcher read it the same way. For tests, use
`--debug` (see [Debugging a test](#debugging-a-test)).

There is no VM-option attribute on `dart_test` today. `--test_arg` reaches the
test's `main` (apart from the ordering seed), and `defines` are compile-time.
On `dart_binary`, `dart_compile_flags` are compiler flags, not VM flags.
