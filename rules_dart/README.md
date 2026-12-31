> **Built and maintained by AI agents.** `ai_rules_dart` is written, reviewed, tested and released by AI agents.
> Every change passes deterministic gates before it merges: hermeticity checks, byte-identical outputs, strict
> code-quality limits.
>
> **Open an issue or a PR.** Bugs, missing SDK features and slow builds are all welcome. Our agents read every
> one, fix what they can and release the fix.
>
> The goal is a fully autonomous Bazel rules workforce that keeps improving these rules, until they beat the
> hand-written alternatives.
>
> Security reports: [GitHub private advisory](https://github.com/SimpleSoftwareOrg/ai_rules_dart/security/advisories/new), reviewed by the human owner [@Mivr](https://github.com/Mivr). Continues [aran/rules_dart](https://github.com/aran/rules_dart) by Aran Donohue,
> with many thanks: see [History and thanks](#history-and-thanks).

# Bazel rules for Dart

[API reference](docs/api/README.md) · [Support policy](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/SUPPORT.md)

Bazel rules (`ai_rules_dart`, `@rules_dart`) for Dart libraries, binaries, tests, pub packages, analysis, formatting, codegen, and web builds. Core Dart rules, pub locks, and testing are **stable**; Apple-OS build hooks and Gazelle package-split modes are **beta** ([support policy](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/SUPPORT.md)). **Requirements:** Bazel `9.3.0`+ (`.bazelversion` below); `dart.toolchain` fetches Dart `3.14.2`; Linux C build hooks or `dart_code_asset` also need a C/C++ toolchain. Common errors and fixes: [Troubleshooting](docs/troubleshooting.md).

## Quick start

<!-- block: start-bazelversion -->

```text
9.3.0
```

<!-- block: start-module -->

```starlark
# MODULE.bazel
bazel_dep(name = "ai_rules_dart", version = "1.3.1", repo_name = "rules_dart")
archive_override(module_name = "ai_rules_dart", strip_prefix = "rules_dart-1.3.1", integrity = "sha256-wWF5ixg2dn8nLoCgDdy782EdDxl0J2gkpyXxSj67BKQ=", urls = ["https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_dart-v1.3.1/rules_dart-v1.3.1.tar.gz"])
dart = use_extension("@rules_dart//dart:extensions.bzl", "dart")
dart.toolchain(dart_version = "3.14.2")
use_repo(dart, "dart_toolchains")
register_toolchains("@dart_toolchains//:all")
```

Create `pubspec.yaml`, generate `pubspec.lock`, and wire `@pub_deps`:

<!-- block: start-pubspec -->

```yaml
# pubspec.yaml
name: my_app
environment: { sdk: ^3.14.0 }
dev_dependencies: { test: ^1.25.0 }
```

<!-- block: start-pub -->

```sh
touch BUILD.bazel && bazel run @rules_dart//dart -- pub get
```

<!-- block: start-module-pub -->

```sh
printf 'pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")\npub.from_lock(name = "pub_deps", lock = "//:pubspec.lock")\nuse_repo(pub, "pub_deps")\n' >> MODULE.bazel
```

Add a library, a test, and `BUILD.bazel`, then run `bazel test //...`:

<!-- block: start-lib -->

```dart
// lib/greeting.dart
String greet(String name) => 'Hello, $name!';
```

<!-- block: start-test-src -->

```dart
// test/greeting_test.dart
import 'package:my_app/greeting.dart'; import 'package:test/test.dart';
void main() => test('greet', () => expect(greet('Bazel'), 'Hello, Bazel!'));
```

<!-- block: start-build -->

```starlark
# BUILD.bazel
load("@rules_dart//dart:defs.bzl", "dart_library", "dart_test")
dart_library(name = "my_app", srcs = glob(["lib/**/*.dart"]))
dart_test(name = "greeting_test", main = "test/greeting_test.dart", deps = [":my_app", "@pub_deps//:test"])
```

<!-- block: start-test -->

```sh
bazel test //...
```

## New project

`dart create -t cli`, `-t package` or `-t server-shelf` writes a standard Dart project. After it, run the initializer from the project directory (or pass `--cwd=<path>`):

```sh
bazel run @rules_dart//dart -- create my_cli
cd my_cli
bazel run @rules_dart//dart:init -- --dry-run
bazel run @rules_dart//dart:init
bazel test //...
```

`init` reads `pubspec.yaml` and `pubspec.lock`, writes the missing workspace files (`.bazelversion`, `.bazelrc` with the Dart analysis and format aspect lines, `.gitignore`, `analysis_options.yaml`, `MODULE.bazel` with `pub.from_lock`, and a root `BUILD.bazel` with `gazelle`, `dart_analysis_options`, `dart_analysis_config` and `dart_format`), and prints snippets for existing files without overwriting them. It leaves unrelated files such as a server project's `Dockerfile` alone. Once `MODULE.bazel` already configures `ai_rules_dart`, the Dart toolchain, Gazelle and `pub.from_lock`, it runs `bazel run @rules_dart//dart -- pub get` if the lock is missing and `bazel run //:gazelle` once the root `BUILD.bazel` has its Gazelle target; a second run changes nothing. For a fresh `MODULE.bazel`, add the release's `archive_override` block and run the printed next commands. For Flutter projects use `bazel run @rules_flutter//tools/init` instead.

## Next step

| Topic                            | Where to go                                                                                                                                                                        |
| -------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Pub dependencies                 | [Using pub.dev packages](#using-pubdev-packages), [`docs/pub.md`](docs/pub.md), [Changing dependencies](docs/pub.md#changing-dependencies), [Update bots](docs/pub.md#update-bots) |
| Code generation (`build_runner`) | [Code generation](#code-generation), [`docs/build_runner.md`](docs/build_runner.md)                                                                                                |
| Web / JS / WASM                  | [Web compilation](#web-compilation)                                                                                                                                                |
| Native / FFI assets              | [Build hooks](docs/pub.md#build-hooks), [Recorded uses and link hooks](#recorded-uses-and-link-hooks), [`e2e/ext_exemplar/`](e2e/ext_exemplar/)                                    |
| Gazelle                          | [BUILD file generation with Gazelle](#build-file-generation-with-gazelle)                                                                                                          |
| Shipping a binary                | [Ship a program](#ship-a-program), [`docs/shipping.md`](docs/shipping.md)                                                                                                          |
| IDE setup                        | [IDE setup](#ide-setup), [`docs/ide.md`](docs/ide.md)                                                                                                                              |
| Coming from `dart` CLI           | [Command mapping and coding-agent notes](docs/cli-parity.md)                                                                                                                       |
| Troubleshooting                  | [Common error messages and fixes](docs/troubleshooting.md)                                                                                                                         |

## Contents

- [Quick start](#quick-start)
- [New project](#new-project)
- [Next step](#next-step)
- [Coming from `dart` commands](docs/cli-parity.md): stock command mapping, `pub publish`, and notes for coding agents
- [Troubleshooting](docs/troubleshooting.md)
- [Installation](#installation)
  - [Upgrading](#upgrading)
- [Usage](#usage)
  - [Running the Dart SDK](#running-the-dart-sdk)
  - [Rules](#rules)
  - [Tests](#tests)
  - [Running snapshots and split debug info](#running-snapshots-and-split-debug-info)
  - [Debugging a Dart program](#debugging-a-dart-program)
  - [Using pub.dev packages](#using-pubdev-packages)
  - [BUILD file generation with Gazelle](#build-file-generation-with-gazelle)
  - [Code generation](#code-generation)
  - [IDE setup](#ide-setup) and [IDE guide](docs/ide.md)
  - [Recommended Bazel settings](#recommended-bazel-settings)
  - [Diagnosing slow incremental builds](#diagnosing-slow-incremental-builds)
  - [Static analysis and formatting](#static-analysis-and-formatting)
  - [Web compilation](#web-compilation)
  - [Recorded uses and link hooks](#recorded-uses-and-link-hooks)
  - [Ship a program](#ship-a-program)
    - [Shipping servers (container images) and CLIs (archives)](docs/shipping.md)
- [Examples](#examples)
- [History and thanks](#history-and-thanks)

> **API stability.** What is public, how a name is deprecated, and what is experimental: [API stability](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/API-STABILITY.md).

## Installation

`ai_rules_dart` is released from [`SimpleSoftwareOrg/ai_rules_dart`](https://github.com/SimpleSoftwareOrg/ai_rules_dart), the repository that holds `rules_dart` and `rules_flutter`, each with its own tags and releases (`rules_dart-v<version>`). The notes of a release carry the block to paste, with the archive's real `integrity` hash, so every downloaded byte is verified. Add to your `MODULE.bazel`:

```starlark
bazel_dep(name = "ai_rules_dart", version = "<version>", repo_name = "rules_dart")
archive_override(
    module_name = "ai_rules_dart",
    urls = ["https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_dart-v<version>/rules_dart-v<version>.tar.gz"],
    integrity = "<sha256-... from the release notes>",
    strip_prefix = "rules_dart-<version>",
)

dart = use_extension("@rules_dart//dart:extensions.bzl", "dart")
dart.toolchain(dart_version = "3.14.5")
use_repo(dart, "dart_toolchains")

register_toolchains("@dart_toolchains//:all")
```

The `repo_name` keeps the `@rules_dart//` labels used throughout these docs working.

Which Dart and Bazel versions and which hosts are tested, and how long each stays supported:
[docs/SUPPORT.md](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/SUPPORT.md) (in the repository, not in the release archive).

A `dart.toolchain(...)` request from the root module takes precedence over
requests from dependencies (rules_dart's included), even when the root's version
is older; with no root request, the highest requested version is selected.

The SDKs this release lists are three stable lines: the current one, Dart 3.14.5, 3.14.4 (the Dart of Flutter 3.50.4),
3.14.3 (the Dart of Flutter 3.50.3), 3.14.2, 3.14.1 and 3.14.0 (the Dart of Flutter 3.50.1), the previous one, Dart
3.13.7 (the Dart of Flutter 3.47.9) and 3.13.5 (the Dart of Flutter 3.47.7), selected with
`dart.toolchain(dart_version = "3.13.7")`, and Dart 3.12.2 (the Dart of Flutter 3.44.8), selected with
`dart.toolchain(dart_version = "3.12.2")`. A workspace that names no version gets 3.14.5: Dart 3.11.0 to 3.13.7
miscompile an AOT loop that reads through a null test (dart-lang/sdk#63413, fixed in 3.14.0). Every rule works on each of them. On 3.12 and 3.13
`dart_format` runs the SDK's own `dart format`, since the formatter built into
the rules is 3.14's; on 3.14 it formats in process, as 3.14's `dart format` does.
On 3.12 `dart_analyze` runs the SDK's own `dart analyze` (see
[Static analysis and formatting](#static-analysis-and-formatting)): a lint rule that SDK does not know is reported, so
use a lint set made for 3.12.

### Upgrading

The steps of an upgrade, and what to change in your files after each breaking change, are on one page:
[docs/upgrading.md](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/upgrading.md) (in the
repository, not in the release archive). Each release note links to it.

## Usage

### Running the Dart SDK

No separate Dart SDK installation is needed. The toolchain downloads the SDK
automatically. `@rules_dart//dart` passes every argument directly to the pinned
SDK's `dart` binary in your current working directory:

```shell
bazel run @rules_dart//dart -- --version
bazel run @rules_dart//dart -- analyze lib/
bazel run @rules_dart//dart -- format lib/
bazel run @rules_dart//dart -- create my_app
bazel run @rules_dart//dart -- doc
bazel run @rules_dart//dart -- info
bazel run @rules_dart//dart -- devtools
```

Commands run through `@rules_dart//dart -- <command>` are **not cached** by
Bazel. For the full mapping from stock `dart` commands to Bazel targets (`dart
test`, `dart fix`, `dart format`, `dart pub publish`) and notes for coding
agents, see [Coming from `dart` commands](docs/cli-parity.md).

> **Tip**: Consider using [`bazel_env`](https://github.com/buildbuddy-io/bazel_env.bzl)
> to put Bazel-managed tool binaries on your `PATH` for IDE and shell use.

### Rules

```starlark
load("@rules_dart//dart:defs.bzl", "dart_library", "dart_binary", "dart_test")

dart_library(
    name = "greeter",
    srcs = glob(["lib/**/*.dart"]),
)

dart_binary(
    name = "app",
    main = "bin/main.dart",
    deps = [":greeter"],
)

dart_test(
    name = "greeter_test",
    main = "test/greeter_test.dart",
    deps = [":greeter"],
)
```

A library also ships the files its package needs at run time but never compiles
with `data`:

```starlark
dart_library(
    name = "greeter",
    srcs = glob(["lib/**/*.dart"]),
    data = ["pubspec.yaml", "LICENSE"],
)
```

Those files ride `DefaultInfo.runfiles`, and transitively the runfiles of every
`dart_binary`/`dart_test` that depends on the library, so a program can read
them through `package:runfiles` or by walking a dependency's package root. They
are never in `DefaultInfo.files`, never in `DartInfo.transitive_resources`, and
never in an action's inputs, so shipping one does not recompile or re-analyze
anything. `DartInfo.transitive_package_files` carries their closure for a
consumer that would rather not walk runfiles. A `.dart` file in `data` is
refused at analysis: it belongs in `srcs`. Non-Dart files under `lib/` belong
in `resources`, which is the analyzer-visible half of the package.

### Tests

A `dart_test` whose `deps` include `package:test` runs under `package:test`'s
own runner, built from that same package, so Bazel's test features work. See
[Testing](docs/testing.md) for the option mapping, coverage, `dart_test.yaml`
keys and test files.

- `bazel test --test_filter=<regex>` runs the cases whose names match.
- `shard_count` splits a file's cases across shards.
- `include_tags` and `exclude_tags` select or skip cases by `package:test` tag
  (such as `@Tags(['smoke'])`), where each entry is a complete selector
  evaluated on its own: `include_tags = ["smoke"]` runs only matching cases
  (`--tags`), and `exclude_tags = ["broken"]` skips them (`--exclude-tags`).
- Each case appears in Bazel's test report (`test.xml`).
- Bazel's `size`/`timeout` is the only time limit. `package:test`'s default
  30-second limit per case is switched off; a `timeout:` a test states on a
  case still applies.

`package:test` must be a direct entry in `deps` (for example `@deps//:test`),
not reached only through a helper library: the runner comes with that target.
A test whose `main` does not use `package:test` runs directly, and fails if
given a filter, shards or tag selectors, because it has no cases to select.

For code that uses `package:web` or `dart:js_interop`, `dart_web_test`
compiles the suite with dart2js and runs it in the pinned headless Chrome on
machines without a browser installed. `deps` must list `package:test` 1.34.0
or newer directly:

```starlark
load("@rules_dart//dart:defs.bzl", "dart_web_test")

dart_web_test(
    name = "dom_test",
    main = "test/dom_test.dart",
    pubspec = "pubspec.yaml",
    deps = [":my_pkg", "@pub_deps//:test", "@pub_deps//:web"],
)
```

See [Browser tests](docs/testing.md#browser-tests-dart_web_test) for the
attributes and how Chrome runs.

#### Coverage

`bazel coverage` collects line, function, and branch coverage for `dart_test`
targets as LCOV with workspace-relative `SF:` paths (`bazel-out/<cfg>/bin/...`
for generated files and `external/...` for external repositories). Matching
`dart test --coverage-path` and `package:coverage`, `// coverage:ignore-line`,
`// coverage:ignore-start` / `// coverage:ignore-end`, and
`// coverage:ignore-file` directives are honoured by default.

```sh
bazel coverage --combined_report=lcov --instrumentation_filter=^// --instrument_test_targets=false //...
```

#### What a test of a project gets by default

A project is a directory with a `pubspec.yaml` that a `pub.from_lock` or
`pub.project` lock of the root module names: the lock's own directory, the members of the pub
workspace its pubspec declares, and its relative `path:` packages. The
`dart_library`, `dart_binary` and `dart_test` macros give a target in that
directory's BUILD file what `dart test` and `dart run` give it, with nothing
restated:

- **Language version.** A library compiles at the version pub writes for the
  pubspec (its `environment: sdk:` lower bound). A binary or a test is a member
  of the pubspec's package (`package_name` and `language_version` from it). A
  target that states `language_version`, `package_name` or `package` keeps
  what it states, and a library of the package that states another version
  than its test fails the build naming both.
- **Working directory.** A test runs in the project's directory in its
  runfiles (the `pubspec` attribute, set to the project's `pubspec.yaml`), as
  `dart test` runs it in the package's, so `File('test/fixtures/x.json')` and
  `File('pubspec.yaml')` resolve. A test outside a project runs in the runfiles
  root of the main repository.
- **Fixtures.** Every file under the project's `test/` that is not Dart source
  and not hidden is in the test's `data`, a name with a space included. A
  directory with its own BUILD file is a package of its own and is left out, and
  so is `failures/`. A file whose name cannot be a label (a `:`, a `\` or a
  control character) fails the package's tests at analysis, naming it. A file
  outside `test/` that a test reads is named in `data`. Editing a fixture reruns
  every test of the package; adding or removing one loads that package again,
  and no other. The macro globs `test/` in the package, so a `dart_test` of a
  project's package is declared in its BUILD file or from a legacy macro: from
  a symbolic macro, Bazel refuses the `glob`.
- **`dart_test.yaml`.** The project's `dart_test.yaml` is in the test's
  `data`, and `package:test` reads it from the directory the test runs in, as
  under `dart test`: its tags, `skip` and `test_on` apply, and a preset only
  when the file selects it with `add_presets`. Nothing selects a preset from
  the command line yet ([`#734`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/734)).
  Its timeouts do not: Bazel's `size`/`timeout` is the limit.

Tests are declared in the project's own package, the BUILD file beside its
`pubspec.yaml`: a test in a BUILD file below it, such as `test/BUILD.bazel`,
gets none of these defaults.

A lock that another rule set resolves, such as rules_flutter's `flutter.pub`,
is named to these macros with `pub.project`, which indexes the lock's projects
and declares no hub, no package and no fetch. A lock that a `from_lock` tag
reads too names its projects once.

```starlark
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.project(lock = "//app:pubspec.lock")
```

A binary or test that takes the pubspec's `name` fails the build when a
library of the same directory states another `package_name`, naming both and
the pubspec's name: one directory is one package, and pub names it after the
pubspec.

The runner starts from an app-JIT snapshot, trained on one run of it, so each
test starts faster than from its kernel. The snapshot is skipped when the exec
and target SDKs differ, and on Windows. The training targets a baseline CPU
rather than the build host's, which is meant to let a remote cache share the
snapshot across machines. Set `--@rules_dart//dart:test_runner_snapshot=false`
to run the kernel instead, for example when a snapshot misbehaves.

**The suite host.** The runner loads each test into an isolate group of its own,
where the VM would otherwise compile `package:test` again. Each test starts
from one more app-JIT snapshot, which holds `package:test` compiled. Set
`--@rules_dart//dart:test_suite_host=false` to load `package:test` into each
test's own isolate group instead, for example when the host misbehaves.

- It works for tests whose `package:test` comes from a hub of rules_dart's `pub`
  extension or from rules_flutter's hubs (with a rules_flutter release that
  supports it).
- These tests run as without the flag: a test with code assets or its own
  `defines`, `bazel coverage`, `--debug`, a `dart_test_group`, a test without
  `package:test`, every test with a Dart SDK of a line that the rules do not
  list, and every test on a Windows host or for another platform than the host's.
- A test that calls `exit()` fails either way (see
  [docs/testing.md](docs/testing.md#tests-that-call-exit)), but the report
  loses its last events more often with the host.
- The first build takes about 1 to 3 s longer, and so does one after a new
  version of the Dart SDK, of `package:test` or of a package it uses; then it is
  cached.
- To `dart:mirrors`, the isolate's root library is the host's, not the one the
  rules generate for the test.
- An older `package:matcher` or another library of `package:test` is never
  replaced by the snapshot's: each version of `package:test` has a host of its
  own, and a test runs in the one it was compiled against or in none.

**Shared test part.** When many tests depend on a package whose files import
each other, the program of every test holds the same large part of that package
and of what it uses. On by default, that part is written once, and a `dart_test`
that uses it has a small program of its own and a link to the part. A test that
does not keeps its whole program. To turn it off, put
`common --@rules_dart//dart:dart_test_part=false` in `.bazelrc` and remove
`common --@rules_dart//dart:shared_test_part` if it is there: that older,
experimental flag (off by default) turns the part on for `dart_test` and
`flutter_test`, whatever the newer flags say.

- With 500 tests on a package of 2,456 files, an edit in it took 33 to 52 % less
  time without a disk cache and 53 to 66 % less with one, and the disk cache
  grew by 0.05 instead of 10.3 GB (three machines with 4 cores, workflow run
  51700273068). Clean builds are not measured.
- With a disk or remote cache, Bazel sometimes stores that link as a full copy
  of the part ([#1955](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1955)).
  This costs disk space, never results; `--noremote_cache_async` prevents it at
  the price that every step waits for its upload.
- It does not apply (a test is linked as without the flag) on Windows, when it
  runs without `package:test`, and when no library in its dependency chain has
  64 or more sources of its own built with a part (`package:test` and its base
  packages do not pass a part on, and targets without `DartKernelInfo` under
  `dart_test_module_aspect` make none). When a direct dependency has one, that
  part wins over any inherited part, even a larger one. A test that does not
  use the large package's shared files waits for its part without gain. The
  same holds for a dependency built for another configuration than the test, as
  one that reads the test's own `defines` is.

A `dart_test`'s runfiles carry only the parts of the SDK it needs to run its
kernel. A test that runs SDK commands itself (`dart format`, `dart compile`)
declares `@rules_dart//dart` in `data`, which brings the whole SDK.

Kernel compilation is modular by default for both `dart_test` and
`dart_binary(compile_mode = "kernel")` (including `package:test`'s
`test_runner`). Each `dart_library` compiles its own sources once, into one
kernel per group of libraries that import each other (`.kmod`), the module's
outline for downstream compilation (`.koutline`), and an index of those kernels.
The module compiler is built once per SDK, from the pinned sources of the Dart
SDK's own front end at that SDK's tag: the first build with an SDK fetches them
(a 39 MB archive) and compiles the tool (about 20 s).
A `dart_test` or kernel-mode `dart_binary` compiles only its own entry module and
links in only the `.kmod` kernels its imports reach, so a library no executable
imports is never linked. Editing a leaf library recompiles that library and the
dependents that reach its changed outline, not every test or kernel binary in the
repository, and `package:test` is compiled once rather than once per test.
Adding a file to a library recompiles that library only, in most cases. Its
dependents compile again too when it has fewer than 16 sources and the file
declares a public name, when the count of its sources passes a power of two, when
the file's names may be ones they look up, and when they are of the same package.

One source belongs to one target, with one exception for the entry point: an
executable whose `main` a library in its own `deps` lists (a `dart_library`
over all of `lib/`, `lib/main.dart` included) takes `main` from that library.
Its entry module compiles no copy of the file: the program's `main` is the
library's, under the library's `package:` URI, as `dart run` names it. Any other
source the executable and a library both list, and a `main` that only a library
further down lists, fails the build naming both targets.

A library's module compiles the sources it declares that compile for the VM.
The compiler's own result decides which those are. A library that imports a
`dart:` library the VM lacks, such as `dart:html`, is left out, and so is every
library that imports one that is left out. So is a library that imports or parts
a file the module does not declare, and a `part of` file whose library the module
does not list: another target of a package split across targets may declare it.
Any other compile error fails the library's own module, naming the error, before
anything that depends on it compiles. A conditional import takes its VM
alternative. Each module's `.vm_excluded.txt` sidecar lists the sources it left
out, and why. An executable that reaches one compiles it from source along with
its own code; if it still cannot, the compile fails naming the library, the
import and the module that left it out.
A kernel executable (`dart_test`, `dart_binary(compile_mode = "kernel")`) has no
other way to build its kernel: a shape the modules cannot take fails at analysis,
naming the target and the reason, and so does a library under an SDK whose
version has no module compiler. `modular_kernel = False` on a `dart_binary`
compiles the whole program with `gen_kernel` instead; only the rule set's own
tools need it.

`dart_binary(compile_mode = "auto")` takes its mode from the build. With
`--@rules_dart//dart:auto_binary_mode=kernel` (the default) it is a linked
kernel behind a native launcher in `fastbuild` and `dbg`, and an `exe` in `opt`;
with `--@rules_dart//dart:auto_binary_mode=exe` it is an `exe` everywhere. A
binary that does not say `auto` keeps its own mode (`exe` by default). Moving to
the default is a breaking change for an `auto` binary: see
[the dev loop](docs/dev-loop.md#migrating-to-the-kernel-default). The resolved mode names the output
(`app.dill` or `app`), `DartCompileInfo.compile_mode`, and which refusals apply.

`exe`, `aot-snapshot` and `jit-snapshot` binaries link per-library kernel
modules by default (`link_modules = True`; `link_modules = False` on a target,
or `build --@rules_dart//dart:link_modules=false` in `.bazelrc` for all of
them, compiles from sources as before). Modules compile against the JIT
platform, and at SDK 3.13.5 a module compile has no AOT target. Probed at that
SDK, only `dart.library.mirrors` differs (true on the JIT VM, false in AOT);
`io`, `html`, `js_interop`, `ffi`, `isolate`, `developer` and the other
`dart.library.*` keys agree, and `dart.vm.product` differs only for a module
compiled with it false, which `dart_test` and linking `jit-snapshot` binaries
use. An `exe` or `aot-snapshot` target takes the linked per-library kernel
path (modules, one link, then the whole-program steps over the linked kernel
with no `.dart` source as an input), so a body edit recompiles one module
(14.5 s to 7.5 s on a 2,000-library closure). It applies to a target whose
closure compiles as modules, with `dart.vm.product` true and not the `dbg`
compilation mode; any other target takes the source path. A `jit-snapshot`
target also links its modules (compiled with `dart.vm.product` false) and
trains the snapshot directly on the linked kernel, staying on sources on
Windows, in `dbg`, or with `dart_compile_flags` or `code_assets`. A linking
`exe` or `aot-snapshot` target also runs one validation action over every
`.dart` file of its dependency closure, other repositories' packages included.
The build fails with one `<path>:<line>: <what>` line per `import` or `export`
of `dart:mirrors`, per `dart.library.mirrors` key of an `if (...)`
configuration and per `bool.fromEnvironment` call naming it; comments are
skipped and a name built at run time is out of reach. Set `link_modules = False`
on the target to compile such a closure from sources. `jit-snapshot` runs on
the JIT VM, so its modules match the source path and it runs no validation.
Revisit at the next SDK pin.

A `dart_test` or kernel-mode `dart_binary` embeds its closure's native code
assets in its entry module, as `gen_kernel --native-assets` does in a whole
program. Its own `defines`, and the `-D` entries of a kernel binary's
`dart_compile_flags`, are the configuration of its `deps`, so every module of its
closure and its entry compile with them, followed by the
`//dart:extra_dart_defines` flag; any other `dart_compile_flags` entry fails the
build, naming the target and the flag. Executables with equal `defines` share every
module; another set compiles the closure's modules once more. A `dart_binary`
carries its `defines` this way only when it can link modules (`kernel`, or
`link_modules` for `exe`, `aot-snapshot` and `jit-snapshot`, on by default).

In Flutter-only workspaces whose apps compile with Flutter's own module
compiler and never consume `dart_library`'s eager VM modules (`bazel build
//lib:lib`), you can also set `common --@rules_dart//dart:library_vm_modules=false`
in `.bazelrc` to skip registering VM module actions and `DartKernelInfo` on
`dart_library` targets. `dart_binary` and `dart_test` targets still compile
the modules they need, on demand: each library's module once, however many
executables reach it, and with the same unused-inputs pruning of rebuilds as
by default.

A `dart_test` compiles its closure with `dart.vm.product = false`, as `dart
test` runs on the non-product VM. By default it does so by moving its whole
closure to a configuration of its own, so a library below a test and a binary
is analyzed, import-checked and linted twice. Experimental: `common
--@rules_dart//dart:test_module_aspect` in `.bazelrc` keeps the closure in the
binaries' configuration and compiles only the test's modules once more, under
`_test_vm/` (`dart_test_module_aspect`), so the rest is done once. With it on,
build a custom `package:test` runner with `dart_test_runner_binary`
(`@rules_dart//dart:utils.bzl`), which takes the attributes of `dart_binary`:
a `dart_binary` runner links product modules. The runners that `dart_pub`
generates already use it.

### Running snapshots and split debug info

A `dart_binary(compile_mode = "aot-snapshot")` or
`dart_binary(compile_mode = "jit-snapshot")` target is runnable with
`bazel run`, and `ctx.executable` consumers can start it the same way. The
`DefaultInfo.executable` is a launcher, not the raw `.aot` or `.jit` file: on
Unix it is `<name>.sh`, and on Windows it is `<name>.bat`. The launcher runs
the target's own pinned-SDK `dartaotruntime` (AOT) or `dart` VM (JIT) on the
snapshot in runfiles and forwards every command-line argument and the exit
code. A snapshot runs as a VM file form, which keeps the caller's environment
and writes nothing under `HOME`. The raw snapshot is still
`DefaultInfo.files` and is also the `snapshot` output group, so a build-only
consumer keeps receiving `<name>.aot` or `<name>.jit` at its usual path:

```sh
bazel build //app:app_aot
bazel build //app:app_aot --output_groups=snapshot
```

Every compiled `dart_binary` exposes the `snapshot` output group: the raw
`.aot`/`.jit` snapshot in those modes, the native executable in `exe`, and the
`.dill` kernel in `kernel`.

Set `split_debug_info = True` on an `exe` or `aot-snapshot` target to separate
the DWARF symbols for crash symbolication. The compile runs with
`--save-debugging-info` and `--dwarf-stack-traces`, writes `<name>.debug`, and
exposes it through the `debug_info` output group (it is also in
`DefaultInfo.files`):

```starlark
dart_binary(
    name = "app",
    main = "bin/main.dart",
    split_debug_info = True,
)
```

```sh
bazel build //app:app --output_groups=debug_info
```

`split_debug_info` is off by default and then produces no extra file. Setting
it on `kernel` or `jit-snapshot` fails analysis naming `compile_mode`, because
those modes do not produce a separate DWARF container.

### Debugging a Dart program

A kernel (`compile_mode = "kernel"` with `launcher = True`, or `auto` with the
default `auto_binary_mode = kernel` outside `-c opt`) and a `jit-snapshot`
binary run on the Dart VM, so VM options such as `--observe`
reach the program whether they are set on the target or passed at run time:

```starlark
dart_binary(
    name = "server",
    main = "bin/server.dart",
    compile_mode = "kernel",
    launcher = True,
    vm_options = ["--enable-asserts"],
)
```

```shell
bazel run //:server --@rules_dart//dart:vm_options=--observe -- --port 8080
bazel run @rules_dart//dart -- devtools
```

`vm_options` entries come first, then repeatable
`--@rules_dart//dart:vm_options` occurrences, then the space-separated
`RULES_DART_VM_OPTIONS` environment variable; all are placed before the
`.dill` or snapshot. Changing one updates only the launcher data, not the
compile. An `exe` takes no `vm_options` (setting one fails analysis), and an
`exe` or `aot-snapshot` has no VM service and refuses service options at
analysis; a compiled `exe` reads `DART_VM_OPTIONS` itself. A
`jit-snapshot` binary's assert mode is fixed at build time, so `--enable-asserts`
at launch cannot change it. The kernel and `jit-snapshot` launchers start the VM
without its service isolate unless an option such as `--observe` or
`--enable-vm-service` asks for one. See [Debug a Dart program](docs/dev-loop.md#debug-a-dart-program)
for attaching DevTools and enabling asserts. For a server or command-line
program, `bazel run @rules_dart//dart:dev -- run --bazel-target=//:server`
rebuilds and hot reloads on `r` (or on source changes with `--watch`); see
[Hot reload for servers](docs/dev-loop.md#hot-reload-for-servers).

### Using pub.dev packages

Declare individual packages with `pub.package()`:

```starlark
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.package(
    name = "path",
    version = "1.9.1",
    sha256 = "75cca69d1490965be98c73ceaea117e8a04dd21217b37b292c9ddbec0d955bc5",
)
use_repo(pub, "path")
```

Then depend on them in your targets:

```starlark
dart_binary(
    name = "app",
    main = "main.dart",
    deps = ["@path//:path"],
)
```

For projects with many dependencies, use `pub.from_lock()` to import all
packages from a `pubspec.lock` file at once:

```starlark
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.from_lock(
    name = "pub_deps",
    lock = "//:pubspec.lock",
)
use_repo(pub, "pub_deps")
```

`bazel run @rules_dart//dart -- pub get` writes the lock. Until it exists (or
while it is empty) the hub has no packages, and a build that uses one fails,
naming the lock and that command.

Each hosted package is downloaded into its own external repository for better
caching and parallelism. Packages are available as `@pub_deps//:package_name`:

```starlark
dart_binary(
    name = "app",
    main = "main.dart",
    deps = [
        "@pub_deps//:path",
        "@pub_deps//:collection",
    ],
)
```

Each generated spoke also stages the package's non-`lib/` runtime files, so a
consumer that scans a dependency's package root — Flutter's plugin discovery
reading `pubspec.yaml`, say — finds it. `package_files` controls the glob on
both `pub.from_lock()` and `pub.package()`:

```starlark
pub.from_lock(
    name = "pub_deps",
    lock = "//:pubspec.lock",
    # The default, stated explicitly. It never matches lib/**, BUILD* or
    # WORKSPACE*.
    package_files = ["pubspec.yaml", "LICENSE*"],
)
```

The default is deliberately small: every pattern multiplies every dependent
test's runfiles tree across all pub spokes. Pass a broader glob
(`package_files = ["assets/**"]`) to opt in to more files, or
`package_files = []` to opt out entirely. Pubspec-declared asset, font and
shader directories outside `lib/` already reach a Flutter build through
rules_flutter's own asset targets; `package_files` is not a second mechanism
for those.

> **Note**: `pub.from_lock()` resolves **hosted** packages (`sha256`-pinned)
> and **git** packages (pinned by the lock's 40-hex `resolved-ref`, fetching only
> the locked `path` subdirectory if given; symlinks escaping the root fail the
> fetch). Relative **`path`** packages inside the module resolve as aliases
> (`@pub_deps//:<name>` to `//<dir>:<name>`); a missing `BUILD` file fails when
> the target is used, and a path outside the module fails evaluation. **`sdk`**
> packages (such as Flutter's) fail when used with a message naming
> `flutter.pub`, and any other `source` fails evaluation. See
> [Where each package comes from](docs/pub.md#where-each-package-comes-from).

To add, upgrade, or inspect dependencies, see
[Changing dependencies](docs/pub.md#changing-dependencies) (`bazel run @rules_dart//dart -- pub ...`).
If Dependabot or Renovate updates `pubspec.lock`, see
[Update bots](docs/pub.md#update-bots) for refreshing `MODULE.bazel.lock`.

Set `isolated = True` on a `pub.from_lock()` to keep that hub out of the shared
registry: its spokes are namespaced `<hub>__<pkg>`, it pins the versions in its
own lock (no `on_version_conflict` resolution with other hubs), and its
spokes depend only on other spokes of the same hub. Use this for standalone
tools that legitimately need a different version of a package (for example an
analyzer-based checker) from the rest of the build:

```starlark
pub.from_lock(
    name = "tool_deps",
    lock = "//tools:pubspec.lock",
    isolated = True,
)
```

An isolated hub ignores `pub.package()` declarations for packages it contains:
it builds and uses its own spoke at the version its lock pins, so an explicit
declaration does not override an isolated hub's version. A non-isolated hub
continues to honour `pub.package()` as before.

Pub allows two packages to depend on each other (`dio` and `dio_web_adapter`
do), which would turn the generated `dart_library` targets into a dependency
cycle. `pub.from_lock()` merges every such cycle into one `dart_library` that
carries all of the cycle's packages — each keeps its own `package_name` and
its own `lib/` root — so `@pub_deps//:dio` and `@pub_deps//:dio_web_adapter`
keep working with no cycle in the target graph.

### BUILD file generation with Gazelle

rules_dart includes a [Gazelle](https://github.com/bazelbuild/bazel-gazelle)
plugin that generates `BUILD.bazel` files from your Dart source tree.

Add `gazelle` to your `MODULE.bazel`, at the version that the `bazel_dep` on `gazelle` in
[rules_dart's own `MODULE.bazel`](MODULE.bazel) names, or a newer one (an older one resolves to that version anyway):

```starlark
bazel_dep(name = "gazelle", version = "<version>")
```

Then create a root `BUILD.bazel` with the Gazelle targets:

```starlark
load("@gazelle//:def.bzl", "gazelle", "gazelle_binary")

# Needed only when the pub hub has another name than `pub_deps`.
# gazelle:dart_pub_deps_repo pub_deps

gazelle_binary(
    name = "gazelle_bin",
    languages = [
        "@rules_dart//gazelle/dart",
    ],
    tags = ["manual"],
)

gazelle(
    name = "gazelle",
    gazelle = "gazelle_bin",
    tags = ["manual"],
)
```

Both targets are tagged `manual` because they are tools you run on demand
(`bazel run //:gazelle` builds them); without `tags = ["manual"]`, every
`bazel build //...` and `bazel test //...` compiles Go / `rules_go` and
Gazelle.

Run Gazelle to generate or update BUILD files:

```shell
bazel run //:gazelle
```

In Dart the package is the unit: everything under `lib/` belongs to one
`package:` name. Gazelle writes all rules of a Dart package (the directory of a
`pubspec.yaml`) in the BUILD file next to `pubspec.yaml`, and no BUILD file in
the folders below it:

- one `dart_library` for all of `lib/`, `lib/src/` and its folders included;
- one `dart_binary` per file directly in `bin/` (`bin/tool.dart` is `tool`),
  and per file of `tool/` or `example/` with a top-level `main()`
  (`tool/gen.dart` is `tool_gen`);
- one `dart_test` per `test/**/*_test.dart` (`test/models/user_test.dart` is
  `models/user_test`), with the helpers of `test/` it imports in `srcs`.

Two files whose rules Bazel would refuse in one BUILD file (`bin/tool_gen.dart`
and `tool/gen.dart`, or `bin/models.dart` beside the test `models/user_test`)
stop Gazelle with an error that names both: rename one.

`web/` and folders with no Dart convention get no rule, and a package nested in
another (a folder with its own `pubspec.yaml`) gets its own BUILD file. Gazelle
resolves `import` statements to determine `deps`, including support for `show`
and `deferred` import modifiers. For a package in `app/` with `lib/app.dart`,
`lib/src/models/user.dart`, `bin/tool.dart` and `test/models/user_test.dart`,
`bazel run //:gazelle` writes `app/BUILD.bazel`:

```starlark
load("@rules_dart//dart:defs.bzl", "dart_binary", "dart_library", "dart_test")

dart_library(
    name = "app",
    package_name = "app",
    srcs = [
        "lib/app.dart",
        "lib/src/models/user.dart",
    ],
    visibility = ["//visibility:public"],
)

dart_binary(
    name = "tool",
    main = "bin/tool.dart",
    deps = [":app"],
)

dart_test(
    name = "models/user_test",
    main = "test/models/user_test.dart",
    deps = [":app"],
)
```

> **Upgrading from rules_dart before 1.0:** Gazelle wrote a BUILD file per
> folder (`lib/BUILD.bazel`, `lib/src/models/BUILD.bazel`, `bin/BUILD.bazel`,
> ...). Such a file makes its folder a Bazel package of its own, so the
> package's rules cannot list its files. When a BUILD file below a package has
> a `dart_library`, `dart_binary` or `dart_test` (without `# keep`), Gazelle
> writes no file and exits with an error that lists these files and both fixes:
> delete them with the `rm` command it prints and run Gazelle again, or keep the
> old layout with `# gazelle:dart_per_directory` in the BUILD file next to
> `pubspec.yaml`.

A folder with no `pubspec.yaml` at or above it gets the rules of its own files,
one BUILD file per folder: a `dart_library` (named after the folder, or the
`dart_package_name` directive), a `dart_binary` per file of a `bin/` folder and
a `dart_test` per `_test.dart` file.

When the lock has `build_runner` builders, Gazelle also writes one
`dart_build_runner` per Dart package, with the generated files its sources
name (`part 'user.g.dart';`, `import 'foo_test.mocks.dart';`) as outputs and in
the `srcs` of the rules that use them, in the same BUILD file. It reads the builders from the
pub hub, so give the hub's facts to the `gazelle` target:

```starlark
gazelle(
    name = "gazelle",
    data = ["@pub_deps//build_runner:builders.json"],
    gazelle = "gazelle_bin",
    tags = ["manual"],
)
```

See [Gazelle in `docs/build_runner.md`](./docs/build_runner.md#gazelle) for
what it writes and where its guess of the generated files can be wrong.

#### Directives

Add directives as comments in a `BUILD.bazel` file to control generation:

- **`# gazelle:dart_pub_deps_repo pub_deps`** — the pub hub (the repository
  of a `pub.from_lock`) whose labels Gazelle writes: `package:shelf/shelf.dart`
  resolves to `@pub_deps//:shelf`. Without the directive Gazelle reads the
  `use_repo` lines of the root `MODULE.bazel`: the hub is `pub_deps` when it
  is there, else the only hub there is. With no hub, labels are one
  repository per package (`@shelf`), as `pub.package` declares them; with
  several hubs and none `pub_deps` too, and Gazelle warns, naming the hubs.
  Set it empty (`# gazelle:dart_pub_deps_repo`) for one repository per
  package whatever `MODULE.bazel` holds.

- **`# gazelle:dart_package_name my_app`** — explicitly sets the
  `package_name` attribute on the generated `dart_library` rule. In a directory
  that already declares a `dart_package_metadata`, Gazelle emits
  `package = ":pkg"` on the rules it generates instead of an inline
  `package_name`, and warns when the declaration's name differs from the one the
  pubspec or this directive supplies.

- **`# gazelle:dart_build_runner pub_deps`** — the pub hub whose builders
  Gazelle reads (`@pub_deps//build_runner:builders.json`); the default is the
  hub of `dart_pub_deps_repo` above, else `pub_deps`, and none when that is
  set empty. `off` writes no code generation for the directory and below.

- **`# gazelle:dart_split_limit 2000`** — opt-in: writes the Dart package
  (the directory of a `pubspec.yaml`) as several `dart_library` modules of at
  most that many files, instead of one library for all of `lib/`. `off` or `0`
  is the default and changes nothing. See [Splitting a big package](#splitting-a-big-package).

- **`# gazelle:dart_per_directory`** — writes a BUILD file per folder of a Dart
  package, the layout before rules_dart 1.0, for the directory and below,
  instead of all the package's rules next to `pubspec.yaml`. A library of a
  folder below `lib/` fails at analysis: its files cannot be reached by a
  `package:` URI. `false` switches it off again.

- **`# gazelle:dart_flutter_rules on`** — opt-in: emits `flutter_library` and
  `flutter_test` (loaded from `@rules_flutter//flutter:defs.bzl`) instead of
  `dart_library` and `dart_test` for packages whose `pubspec.yaml` declares
  `flutter: sdk: flutter` under `dependencies:`, excludes `l10n.yaml` generated
  outputs, and skips `integration_test/` with a notice naming
  `flutter_integration_test`. `off` or `false` switches it off again below.
  A new `flutter_application` is tagged `manual`, because a build of the app
  takes time, and with `-c opt` compiles all of it for release:
  `bazel test //...` passes over it, so build the app by name where you want
  that check.
  The tags of a target that is already there never change.

- **`# gazelle:dart_test_kind dart_test`** — overrides the test rule kind in
  a directory and below (`flutter_test`, `dart_test`, or empty to restore the
  package default).

- **`# gazelle:resolve dart foo //third_party:foo`** — overrides
  automatic dependency resolution for a Dart package (the `foo` of
  `package:foo/...` imports), mapping it to an explicit Bazel target.

#### Splitting a big package

> **Before you switch it on:**
>
> - A directory below the package that already has a BUILD file of its own (the
>   per-directory rules of rules_dart before 1.0, or `dart_per_directory`) is
>   left out of the split, and its files stay owned by that BUILD file. Delete those BUILD files
>   (`lib/**/BUILD.bazel`, `bin/`, `test/`) first, then run Gazelle. Gazelle logs
>   each directory it skips.
> - If the package's own BUILD file has a `dart_library` with the package's name
>   and `srcs = glob(...)`, remove its `srcs`: the split uses that name for the
>   library without sources. Gazelle takes the files of a plain list out itself,
>   but not a `glob`, another expression or `# keep`; then it names the target and
>   leaves the package as it is.

A package of tens of thousands of files compiles, and rewrites its kernels, as
one module, so every edit pays for the whole package. With
`# gazelle:dart_split_limit N` in the BUILD file of the package's directory
(next to `pubspec.yaml`), Gazelle reads every file's `import`, `export`, `part`
and `part of` (and every alternate of a conditional import), and writes the
package's rules in that one BUILD file:

- one `dart_package_metadata` (`<pkg>_package`), which every module points at
  with `package`, so the name and language version (the pubspec's
  `environment: sdk:` lower bound) are stated once;
- one `dart_library` per module, with an explicit `srcs`, the `deps` on the
  modules it imports and the external packages;
- an empty `dart_library` named after the package that depends on every module,
  for imports Gazelle cannot place in a module;
- the `dart_binary` and `dart_test` rules of `bin/` and `test/`, with `deps` on
  the modules they import.

Every rule the split creates has the tag `dart_split_module`. The tag is how the
next run finds the modules, and it says whose a rule is: Gazelle replaces and
deletes only rules with the tag and without a `# keep` above them.

- A `dart_binary` or `dart_test` that is already there for a file of `bin/` or `test/`
  keeps its name and attributes; Gazelle updates its `srcs` and `deps` and adds
  no tag.
- A `dart_package_metadata` that is already there and declares this package is used
  as it is, its `language_version` too. One that declares another package is not
  used, and Gazelle says so.
- Any other `dart_library` with files of `lib/`, and a module with `# keep` above
  it, stays as it is. The modules get those files as well, so they compile twice,
  and Gazelle names the library.
- When a rule of another kind has the package's name, Gazelle writes no library of
  that name and says so.

This also holds for the kinds you give Gazelle with `# gazelle:map_kind` and
`# gazelle:alias_kind`.

Other packages that import the split package depend on the module that owns each
library they import (`package:core/a.dart` resolves to the module holding
`lib/a.dart`), not on the whole package, so an edit that changes one module's API
recompiles only its importers. An import of a barrel file that re-exports
everything resolves to the barrel's module, and a barrel depends on every module
it re-exports: that pulls them all in, which is inherent to how Dart exports
work, so keep barrels narrow. The index follows the committed `srcs`, so after a
merge or a move the importers' `deps` are corrected by the next run.

A module is a union of whole library cycles (a library with its `part` files is
one unit; libraries that import each other, directly or through others, stay
together), filled in dependency order up to `N` files, so the module graph has
no cycle. Files of one directory stay together when the cut allows it. A cycle
bigger than `N` is one module over the limit: the biggest cycle sets how small
a module can get.

The split is committed, and **sticky**: a later run keeps each library in the
module it was in, unless that would break the limit or close a cycle between
modules. New files go to a module of their directory or their dependencies
that has room, else to a new one. A new import that closes a cycle between two
modules merges them (Gazelle never writes a Bazel cycle), a module that is
emptied is removed, and one that outgrew `N` is cut again, the first part
keeping its name. Names come from the module's directory (`<pkg>_models_user`) and
are kept, except when more than a quarter of the libraries are new: such a run
cuts the package afresh and replaces the modules, with any names and attributes
edited by hand. A binary or test the split created goes when its file is gone.
Gazelle prints the attributes set by hand that go with a rule it removes, and
names the rules of yours that still refer to it.
Run `gazelle -mode=diff` in CI to catch a stale split.

The split does not combine with code generation (`dart_build_runner`): a package
that has it gets its one-library form and Gazelle says so; `# gazelle:dart_build_runner off`
in the package's BUILD file lets the split apply.

With `# gazelle:dart_split_limit off`, or when a split package gains code
generation, Gazelle removes the rules the split created. What a person wrote
stays: rules without the tag, rules with `# keep`, and a binary or test with an
attribute the split does not write, which loses the tag. Gazelle points the `deps`
of such a binary or test at the library that replaces the modules, and names the
rules you have to correct or move yourself.

#### pubspec.yaml auto-detection

Gazelle reads the `name` field of a package's `pubspec.yaml` and uses it as
both the target name and `package_name` of the package's `dart_library`. This
means most projects need no directives at all.

#### Analysis options

For every directory holding an `analysis_options.yaml`, Gazelle emits a
`dart_analysis_options` named `analysis_options` (`analysis_options_yaml` if
another rule in that directory has the name) whose `deps` are the packages its
`include: package:<pkg>/...` lines name. In the root package it keeps one
`dart_analysis_config` named `analysis_config` listing all of them, which is the
target the `analysis_config` flag points at. A run on part of the tree
(`gazelle path/to/dir`, or `-r=false`) updates only the directories it visits
and keeps the config's other entries, so `gazelle -mode=diff` over the whole
repository in CI reports an `analysis_options.yaml` nobody listed.

### Code generation

`dart_build_runner` runs the `build_runner` builders of your lock
(`json_serializable`, `freezed`, `mockito`, `drift_dev`, ...) for one Dart
package and writes the same bytes as `dart run build_runner build`. The runner
is built from your lock (`@<hub>//build_runner`, which needs `build_runner`
2.15.1 or later in the lock), and builder options stay in your `build.yaml`.

```starlark
load("@rules_dart//dart:defs.bzl", "dart_build_runner", "dart_library")

OUTS = ["lib/src/user.g.dart"]

dart_build_runner(
    name = "gen",
    outs = OUTS,
    runner = "@pub_deps//build_runner",
    deps = ["@pub_deps//:json_annotation"],
)

dart_library(
    name = "my_pkg",
    srcs = glob(["lib/**/*.dart"], exclude = OUTS) + [":" + o for o in OUTS],
    deps = ["@pub_deps//:json_annotation"],
)
```

A generator of your own runs as a `dart_binary` under skylib's `run_binary`
(see `e2e/codegen`). Gazelle writes `dart_build_runner` for you (see
[BUILD file generation with Gazelle](#build-file-generation-with-gazelle)).

See [`docs/build_runner.md`](./docs/build_runner.md) for attributes, Flutter,
`--release`/`--define`/`--config`, error messages, and migration from the
removed `*_library` builder macros and `dart_codegen` rules.

#### Stating a package's name once

Every rule that builds part of a package must agree on its `package_name` and
`language_version`: a library and a test of the same package, or several
`dart_library` targets that split one package. A `dart_package_metadata`
target declares them once and the rules point at it:

```starlark
load("@rules_dart//dart:defs.bzl", "dart_library", "dart_package_metadata", "dart_test")

dart_package_metadata(
    name = "pkg",
    package_name = "my_pkg",
    language_version = "3.11",
)

dart_library(
    name = "my_lib",
    srcs = glob(["lib/**/*.dart"]),
    package = ":pkg",
)

dart_test(
    name = "my_test",
    main = "test/my_test.dart",
    package = ":pkg",
    deps = [":my_lib"],
)
```

Set `package` or the inline attributes, never both — the rules refuse the
overlap rather than silently ignoring one. Because it is a target rather than a
macro, the rules referencing it can sit in different BUILD files, which is the
case nothing else covers.

This is not `pub.package()`, which fetches a published package from pub.dev;
`dart_package_metadata` states facts about a package you are building yourself.

#### Executables in a package

A `dart_binary` or `dart_test` in a project's directory is a member of the
pubspec's package by default (see "What a test of a project gets by default").
Elsewhere, a `dart_binary`, `dart_test`, `dart_js_binary` or `dart_wasm_binary` belongs to
no package unless it says so, and usually need not: its entrypoint takes the
language version of the package whose root directory contains it, as Dart does
for `bin/` and `test/`. A package with no `dart_library` has nothing to state
that version, so an executable may state it itself, with the same `package`, or
inline `package_name` / `language_version`, that a library takes:

```starlark
dart_binary(
    name = "tool",
    main = "bin/tool.dart",
    language_version = "3.6",
)
```

It is then a member of that package, rooted at its BUILD file's directory as a
`dart_library` there would be: the entrypoint compiles, analyzes and is
format-checked at that version. The package name defaults to the directory's
name. Everything it states must agree with its `deps`, or the build fails
naming both sides: a library of the same package (same directory) must state
the same name and the same `language_version`; a package in `deps` with the
same name must be rooted in the same directory; and each of the executable's
own files must sit in its directory and not inside another package's.

### IDE setup

Editors, `dart analyze`, and language servers expect `.dart_tool/package_config.json`,
`.dart_tool/package_graph.json`, and any generated `.dart` files inside the
source tree. Generate all of them across the repository in one step without
building kernels or executables:

```sh
bazel run @rules_dart//dart:ide
```

- **Scoped targets (`--target`)**: pass `--target=//pkgs/my_pkg/...` (repeatable)
  to update only a subset of targets. Defaults to `//...`.
- **Pub workspaces**: packages belonging to a `resolution: workspace` pub
  workspace receive one shared `.dart_tool/package_config.json` and
  `.dart_tool/package_graph.json` at the workspace root instead of per-member
  configs.
- **Generated sources**: `.dart` files produced by `dart_build_runner` or other
  Bazel rules are symlinked into their package source paths (or copied on
  Windows when symlink permission is unavailable). `dart:ide` tracks the links
  it creates, removes stale links when a generated file is dropped from a target,
  and refuses to overwrite an existing regular file written by hand. A copy
  edited since `dart:ide` wrote it (its SHA-256 recorded in
  `.dart_tool/rules_dart/state.json` no longer matches) is yours: it is never
  overwritten or deleted. When the build fails, links and copies it no longer
  lists are kept until a build succeeds.
- **Checked-in generated files**: for packages that commit generated sources and
  set `checked_in = True` on `dart_build_runner`, those files stay checked in
  and need no link.
- **CI staleness check (`--check`)**: run `bazel run @rules_dart//dart:ide -- --check`
  to verify configs and generated links are up to date (exits `1` when missing
  or stale).
- **Direct aspect use**: `@rules_dart//dart:ide.bzl%dart_ide_files` exposes the
  underlying `dart_ide_packages` and `dart_ide_generated` output groups for
  custom tooling.

Add `.dart_tool/` and generated non-checked-in file patterns to `.gitignore` so
editor files stay untracked, and exclude Bazel output symlinks in
`analysis_options.yaml` so your editor's analyzer never walks `bazel-*`:

```yaml
# analysis_options.yaml
analyzer:
  exclude:
    - "bazel-*/**"
```

For editor-specific instructions (VS Code, Android Studio / IntelliJ IDEA,
Neovim, Zed, and troubleshooting red lines), see the [IDE guide](docs/ide.md).

### Recommended Bazel settings

rules_dart ships `dart/consumer.bazelrc`, the settings only a bazelrc can set.
Import it from your `.bazelrc` with one line (the path is where you keep the
archive's file):

```
# .bazelrc
import %workspace%/third_party/rules_dart/dart/consumer.bazelrc
```

If you do not import it, copy at least the limits for the module compiler:

```
common --worker_max_instances=DartKernel=2
common --worker_max_instances=DartKernelBig=1
```

Without these limits Bazel starts up to four module compiles of each kind at
once. Four packages of about 50 MB of source can then use up a machine with
16 GB; with them, the same builds left at least 5 GB free. Measured on Linux with
made-up packages, 4 CPUs
([#1834](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1834)).

Each setting, and what it saves:

- `--nobuild_runfile_links` saves linking a runfiles tree for every binary and
  test on each build; use `--build_runfile_links` to run a built binary outside
  `bazel run`.
- `--incompatible_exclude_starlark_flags_from_exec_config` saves rebuilding
  other rule sets' build tools for each set of `defines`: an executable's
  `defines` are the configuration of its `deps`, and without this flag the
  exec configuration inherits them, so a `genrule` in a closure with
  `defines` builds its `tools` once per set. rules_dart's and rules_flutter's
  own tools (the module compiler, the kernel linker, the import check, the
  SDK toolchain, and any `dart_binary` built as a tool) reset those settings
  themselves and are built once without it.
- `--experimental_output_paths=strip` (commented out as opt-in in
  `consumer.bazelrc`) strips the configuration directory (`k8-fastbuild`,
  `k8-opt`, etc.) from output paths of `DartKernel`, `DartKernelBig`,
  `DartKernelLink`, `DartImportCheck`, `DartAnalyzerSdkSummary`,
  `DartAnalyzerSummary`, `DartAnalyzerSummaryBig`, `DartAnalyze`,
  `DartAnalyzeBig`, `DartFormat`, and `DartFix` so switching between
  `-c fastbuild`, `-c dbg` and `-c opt` with a disk or remote cache reuses
  cached modules, links, import checks, summaries, and analyses (Bazel still
  configures everything again when the mode changes); left opt-in
  because mapped workers run sandboxed and add ~5% on a clean single-mode
  build, and the flag is experimental in Bazel 9.
- `--worker_max_instances=DartKernel=2` runs two module-compiler workers per
  worker key instead of Bazel's default four; each holds one front-end state
  of about 250 MB. On a 12,810-file Dart and Flutter workspace built with
  rules_flutter 1.1.0 (two `DartKernel` worker keys, four kernel workers in
  all) the clean-lint peak was 16% lower and the total idle RSS (workers and
  the Bazel server) was 14% lower, with edits, builds and tests within noise
  and a clean lint +9% (inside the noise)
  ([#1291](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1291)).
  rules_flutter 1.1.0 and earlier compile Flutter modules under a second
  worker key, so a Flutter workspace on those runs up to two workers per key.
- Conservative worker pool caps (`--worker_max_instances=DartAnalyzeBig=1`,
  `DartAnalyzerSummaryBig=1`, `DartKernelBig=1`, `DartKernelLink=1` with
  `--max-cache-mb=512`, `DartBuildRunner=1`) bound persistent worker RSS on
  large workspaces instead of spawning four multi-GB copies of each pool, while
  remaining a no-op on small repositories. `DartFormat=4` and `DartAnalyze=4`
  (the latter covers both small `DartAnalyze` and small `DartAnalyzerSummary`
  via `worker-key-mnemonic = "DartAnalyze"`) are not caps: they pin Bazel's
  default of four, which a per-mnemonic setting keeps even when your own
  `.bazelrc` sets a global `--worker_max_instances`. `DartKernelLink` runs in
  one multiplex process, which `--worker_max_instances` does not bound: its
  `=1` applies only where Bazel falls back to singleplex workers.
- `startup --host_jvm_args=-XX:G1PeriodicGCInterval=15000` has an idle Bazel
  server collect its Java heap every 15 s
  ([#1290](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1290)).
  The heap free-ratio pair that also shrinks the committed heap after every
  collection (`-XX:MaxHeapFreeRatio=20`, `-XX:MinHeapFreeRatio=5`) is set only
  by `consumer_low_ram.bazelrc` (below): it keeps about 370 MB less in an idle
  server and lowers the clean-lint peak (−33 % against 1.1.0 with it, −27 %
  without), but each small command grows the heap back, which made incremental
  lints 0.1-0.3 s slower on a 12,810-file workspace
  ([#1412](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1412)).
  A changed startup option restarts the server once. The file chooses no
  collector: G1 is the JVM's default on a host with two or more CPUs and
  1,792 MB of memory, and `--host_jvm_args` add up and cannot be unset, so a
  `-XX:+UseG1GC` here would stop the server from starting for a user whose own
  `.bazelrc` picks another collector. The file sets no `-Xmx`, but sets
  `startup --host_jvm_args=-XX:MaxRAMPercentage=75`: without a maximum the JVM
  takes a quarter of the memory it sees (4 GB on a 16 GB host, under 2 GB on a
  7 GB macOS runner), which is a cap a large Flutter graph outgrows; three
  quarters lets it grow, and the idle collection above plus the native trim
  below give unused memory back. An explicit `-Xmx` wins over the percentage
  whatever the order, so `consumer_low_ram.bazelrc` (below) still caps the heap
  at 1,536 MB on small hosts.
- `startup --host_jvm_args=-XX:TrimNativeHeapInterval=30000` gives back the
  server's native memory as well: glibc keeps memory the JVM freed outside its
  Java heap until it is trimmed, and the JVM now trims it every 30 s. On the
  12,810-file workspace, after 120 s idle, the server held 40% less and server
  and workers together 11% less, with the peak unchanged and no timed step
  slower; a 60 s interval saved less
  ([#1348](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1348)).
  The flag is a product option of the JDK that Bazel 9 and later embed
  (JDK 25). It works on Linux with glibc only; on macOS, Windows and musl the
  JVM turns it off and writes one warning line to the server's `jvm.out`, and
  the server starts as usual.

None of them relaxes a gate, the lockfile mode, sandboxing or a checksum.
Earlier versions of the file also set `--reuse_sandbox_directories` and
`--experimental_shrink_worker_pool`. Neither did anything on the Bazel these
rules support (9.0 and later), so both lines were removed; keeping them in your
own copy is harmless. The first is Bazel's default. The second works only with
a worker memory limit (below): without one, Bazel 9's worker lifecycle manager
does no work. In a build, test, lint and edit session of a generated
100-library workspace (`ubuntu-latest`, Bazel 9.3.0, one run per arm), no
worker was evicted with the file as shipped or with
`--noexperimental_shrink_worker_pool` added (1,180 and 1,388 MB of Dart
workers left); only a 500 MB limit evicted idle workers (742 MB left)
([#844](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/844)).

On a machine short of memory (4-8 GB hosts or constrained CI VMs), import
`dart/consumer_low_ram.bazelrc` after `consumer.bazelrc`: it caps Bazel's JVM
heap (`startup --host_jvm_args=-Xmx1536m`; it chooses no garbage collector, so
your own `.bazelrc` may pick one) and has it give unused heap back after every
collection (`-XX:MaxHeapFreeRatio=20`, `-XX:MinHeapFreeRatio=5`: low-RAM idle
at 120 s −29 % against 1.1.0 instead of −17 %, and a lower clean-lint peak, in
the standard config −33 % instead of −27 %, for 0.1-0.3 s per incremental
lint), enables
`--experimental_total_worker_memory_limit_mb=3072` with
`--experimental_shrink_worker_pool` and
`--experimental_worker_metrics_poll_interval=2s`, caps every Dart worker pool to
one instance, except `DartAnalyze` (two instances, with no analysis store or
session pool: `--analysis-cache-mb=0`), and tightens worker-internal cache,
module, and session budgets. On a 12,810-file workspace a public-API edit took
15.3 s with one `DartAnalyze` worker and 8.5 s with two and no store, at the
same memory
([#1297](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1297)).
It also turns on the build feature `low_memory_tests`, with which
`rules_flutter` keeps 100 to 175 MB less for each running widget test
(`--features=-low_memory_tests` turns it off; pure Dart projects do not notice
it).
You can also set a smaller worker memory limit in `.bazelrc.user` (e.g.
800 MB on a 2 GB machine):

```
# .bazelrc.user
common --experimental_total_worker_memory_limit_mb=800
common --experimental_shrink_worker_pool
```

When the workers together use more than the limit, Bazel stops idle ones; if
they are still above it, the second flag also lowers the number of instances
Bazel keeps of a busy one. A stopped worker starts again the next time it is
needed. On a clean build of a generated 600-library workspace (4 CPUs of
`ubuntu-latest`, Bazel 9.3.0, three rounds), a 2 GB memory cap made the build
swap 367-511 MB and take 57.3-60.6 s, against 54.6-55.7 s without the cap; with
the two lines above it did not swap and took 55.7-60.5 s. Three rounds show that
the pair stops the swapping, not that it is faster.

The rules also set Dart VM flags for their long-lived workers, which no bazelrc
can reach (they come before the worker's snapshot), and which no setting turns
off. `dartaotruntime` starts each module compiler (`DartKernel`,
`DartKernelBig`, Dart and Flutter modules alike) and each analyzer
(`DartAnalyze`, `DartAnalyzeBig`, `DartAnalyzerSummary`,
`DartAnalyzerSummaryBig`) with no old-generation cap: the VM grows the old
generation as the work needs, as plain `dart` does. An old-generation cap
(1,536 MB, or 3,072 MB in the `Big` pools) made the VM stop with an
out-of-memory error (`Exhausted heap space`) on large modules in 1.2.0. The
memory the rules save comes from two flags and the worker's own eviction
(`--evict-others-above-mb` and `--max-rss-mb` for the module compiler,
described below, and `RULES_DART_ANALYSIS_MAX_RSS_MB` for the analyzer).
`--new_gen_semi_max_size=8` caps the young generation at 8 MB per semispace
instead of the VM's 32 MB. `--dontneed_on_sweep` has the VM's sweeper hand
the free space inside partly used heap pages back to the system (`madvise`;
Windows ignores it). On a 12,810-file Dart and Flutter workspace on Linux,
with both the module compiler and the analyzer workers capped, the young
generation cap lowered the body-edit peak by 9 % and the workers' peak by
9-12 %
([#1350](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1350)),
and the workers held 8 % less memory 120 s after a build
([#1351](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1351)),
with every timed step unchanged. `DartKernel` and `DartKernelBig` now drop
`--new_gen_semi_max_size=8` and use the VM's 32 MB default (at most
`2 * (32 - 8) = 48 MB` more per worker at peak), while analyzer workers keep
`8`: on two `DartKernel` workers on DevTools (not `DartKernelBig`, not next
to analyzers), clean `DartKernel` instructions dropped 4.1 % for +4.8 %
cgroup peak (+5.8 % two-worker sum, +5.5 % single worker). The 8 % is a Linux
figure: macOS frees those pages lazily (`MADV_FREE`), so its RSS may only drop
under memory pressure.

For large `dart_binary` AOT builds, the rules set no default memory booking on
`DartCompile` (`gen_snapshot`) or `DartKernel` (`gen_kernel --aot`): peak
memory follows reachable code rather than source count, so a fixed large booking
would serialize small binaries unnecessarily. To serialize `DartCompile`
(`gen_snapshot`) by hand on a tight host, add to `.bazelrc`:

```
common --modify_execution_info=DartCompile=+resources:memory:6000
```

This has two limits:

- It does not serialize `gen_kernel --aot`, which runs under mnemonic
  `DartKernel` (shared with module-compile workers) and holds the larger peak.
- No booking helps a single build whose peak exceeds host RAM.

(Verified on Linux `x86_64`; not verified on macOS or Windows.)

#### A disk cache

Of the settings that only you can set, a disk cache measured largest. Without one,
Bazel runs every action again after `bazel clean`, in a second checkout or
`git worktree` of the same project (each has its own output base), and after
an edit that brings a file back to an earlier state (an undo, `git stash`,
switching back to a branch): its action cache keeps only the last result of
each output. A disk cache keeps the results of every workspace that points to
it. Add it to your `.bazelrc` (or `.bazelrc.user`) from the first build on:

```
# .bazelrc
import %workspace%/third_party/rules_dart/dart/consumer.bazelrc

# One cache for every checkout and worktree on this machine: a second checkout,
# `bazel clean` and an undone edit reuse earlier results.
common --disk_cache=~/.cache/bazel-disk-cache
common --experimental_disk_cache_gc_max_size=10G
```

Measured on the two quick starts, rules_flutter's (`flutter create`'s counter
app, `bazel test //:widget_test`) and rules_dart's (`bazel test
//:greeter_test`), with the released rules_flutter 0.51.0 and rules_dart
0.45.0, Bazel 9.3.0, on GitHub-hosted `ubuntu-latest` (4 CPUs); medians of 5
or 10 alternating pairs, each workspace with its own output base
([#838](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/838)):

| Flow                                                                     | Without | With the cache | Faster with it |
| ------------------------------------------------------------------------ | ------- | -------------- | -------------- |
| Counter app, first test in a second checkout (cache filled by the first) | 32.5 s  | 10.5 s         | 5 of 5 pairs   |
| Counter app, `bazel clean`, then the test                                | 18.9 s  | 2.5 s          | 5 of 5         |
| Counter app, an edit undone, then the test                               | 1.12 s  | 0.21 s         | 10 of 10       |
| Dart quick start, an edit undone, then the test                          | 0.51 s  | 0.24 s         | 10 of 10       |
| Counter app, a new edit, then the test (cost)                            | 1.522 s | 1.549 s        | 1 of 10        |
| Dart quick start, a new edit, then the test (cost)                       | 0.585 s | 0.602 s        | 4 of 10        |
| Counter app, first test into an empty cache (cost)                       | 32.0 s  | 34.0 s         | 0 of 5         |

What it costs:

- **Time:** 0.01-0.02 s on each edit Bazel has not seen before, and about 6%
  on a first build into an empty cache, which writes every output. On a CI
  runner that starts with an empty cache each time, it is only that cost: keep the
  cache between runs ([On CI](#a-disk-cache-on-ci)).
- **Disk:** about 100 MB for each quick start after its first test (101 MB the
  counter app, 97 MB the Dart quick start). A test edit adds almost nothing
  (under 0.01 MB); each edit of an executable stores its whole-program files
  again (20.6 MB for the Dart quick start's `app`), so 100 such edits add about
  2 GB. That is why the second line bounds the cache.

Without a bound Bazel never shrinks a disk cache.
`--experimental_disk_cache_gc_max_size` (its name in Bazel 9) has the server
delete the entries used longest ago until the cache is under that size (`K`,
`M`, `G` or `T`), in the background once the server has been idle for 5 minutes
(`--experimental_disk_cache_gc_idle_delay`). `--experimental_disk_cache_gc_max_age`
bounds entries by age instead, and both can be set. Bazel 10 renames the flags
to `--disk_cache_gc_max_size` (and so on) and still accepts the
`--experimental_` names.

Where to keep it:

- Bazel expands a leading `~/` in the path to your home directory (on Windows,
  your user profile, `C:\Users\<you>`) and creates the directory, so the line
  above works unchanged on Linux, macOS and Windows. A bazelrc does not expand
  environment variables such as `$XDG_CACHE_HOME` or `%LOCALAPPDATA%`.
- `~/.cache` is the cache folder on Linux; Bazel keeps its own output root in
  `~/.cache/bazel`. On macOS the system's cache folder is `~/Library/Caches`,
  where Bazel 9 keeps its output root (`~/Library/Caches/bazel`);
  `~/Library/Caches/bazel-disk-cache` works as well as `~/.cache/...`. On
  Windows Bazel keeps its output root in the user profile too.
- Use one path in every workspace so that they share the cache.
- Keep it in a directory only you can write to. Bazel trusts every entry of a
  disk cache, so whoever can write there can change what your builds produce.

Added to a workspace that already has a build, the flag makes the next build
run every action once more (all 719 actions of rules_flutter's
`e2e/ios_spm_model`), so set it before the first build. For the first iOS and
macOS build, where a filled cache skips compiling the Swift worker, see
rules_flutter's [A cache for the iOS build](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/ios-build-cache.md).
Not measured: macOS (APFS clones may change the costs), a large workspace
(the cost of writing to the cache grows with the outputs), and a remote cache.

For packages whose build hooks compile C with `hermetic_cc_toolchain` (zig),
also give zig a cache outside Bazel's sandbox
(`HERMETIC_CC_TOOLCHAIN_CACHE_PREFIX` and `--sandbox_writable_path`): see
[Build hooks](docs/pub.md#build-hooks) (measured on Linux: saves ~18 s per
small C-hook edit and ~47 s on a first build of three hooks).

#### A disk cache on CI

A hosted CI runner starts empty, so every run builds and tests everything again.
Restore the disk cache of an earlier run first, and only what the change reaches
runs. For GitHub Actions:

```yaml
- uses: actions/checkout@v6
- uses: actions/cache/restore@v6
  id: cache
  with:
    path: ~/.cache/bazel-disk
    key: bazel-${{ runner.os }}-${{ hashFiles('.bazelversion', 'MODULE.bazel.lock', 'pubspec.lock') }}-${{ github.sha }}
    restore-keys: |
      bazel-${{ runner.os }}-${{ hashFiles('.bazelversion', 'MODULE.bazel.lock', 'pubspec.lock') }}-
      bazel-${{ runner.os }}-
- run: >-
    bazel test //...
    --disk_cache=$HOME/.cache/bazel-disk
    --experimental_disk_cache_gc_max_size=1G
    --experimental_disk_cache_gc_idle_delay=0
- run: sleep 5 && bazel shutdown
- uses: actions/cache/save@v6
  if: github.ref == 'refs/heads/main'
  with:
    path: ~/.cache/bazel-disk
    key: ${{ steps.cache.outputs.cache-primary-key }}
```

- The `sleep` and `--experimental_disk_cache_gc_idle_delay=0` belong to the size
  limit: Bazel trims the cache only while its server is idle, by default after 5
  minutes, which a CI job never reaches. Without the two, the limit does nothing.
- Only `main` saves, so a pull request reads the cache but never fills it.
- Cache the disk cache only. Bazel's repository cache (the downloaded SDK and
  packages, 1.3 GB on disk) takes about as long to restore as to download again,
  or longer.

Measured on GitHub-hosted `ubuntu-latest` (4 CPUs) after an edit of one library;
medians of 6 runs for the first row, of 5 for the others:

| Tests                                 | What was timed                | With the cache | Without                  |
| ------------------------------------- | ----------------------------- | -------------- | ------------------------ |
| 10 `dart_test` files (cache of 52 MB) | the whole job, steps as above | 45 s           | 56 s                     |
| 15 widget test files                  | the test command only         | 14.8 s         | 32.0 s (`flutter test`)  |
| 100 widget test files, 5 rerun        | the test command only         | 21.2 s         | 161.3 s (`flutter test`) |

The two widget test rows leave out downloading the SDKs and restoring the cache,
and compare with stock `flutter test`, which runs every file again. An edit that
every test reaches gains little: 137.9 s for the 100 files.

#### The edit-loop preset

For the whole edit loop (this preset, a long-lived server, linked binaries, tests,
Flutter Android), see [Fast edit loops](docs/fast-edit-loops.md).

`dart/dev.bazelrc` holds settings for the edit loop only. Import it after
`consumer.bazelrc` and pass `--config=dev` (or put `build --config=dev` in
`.bazelrc.user`):

```
# .bazelrc
import %workspace%/third_party/rules_dart/dart/consumer.bazelrc
import %workspace%/third_party/rules_dart/dart/dev.bazelrc
```

- `--watchfs` has Bazel ask the operating system which files changed rather
  than stat every source file at the start of a command. On a leaf edit of a
  generated 500k-line, 2,000-library workspace (Linux x86_64, Bazel 9.3.0, one
  warm server, paired against the same command without it) the command took
  0.77-0.89 of the time of the command without it (0.15 s on a 0.75 s kernel
  edit), 0.87-0.97 on a one-test run and 0.84 on an analyze check after a body
  edit; a command that spends
  its time compiling (an executable, or an analyze check after an API edit,
  134 s) did not change (1.00 and 1.01). Watching needs inotify watches: check
  `cat /proc/sys/fs/inotify/max_user_watches` and, when a large workspace
  (about one watch per directory) exhausts it, raise it with
  `sudo sysctl fs.inotify.max_user_watches=1048576`. On Windows it was no
  faster: +0.30 s on a `-c dbg` edit and build of the counter app as a Windows
  desktop app (`windows-latest`, 10 pairs, 4 faster;
  [#838](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/838)).
  macOS was not measured.

Measured and left out, so that you do not have to repeat the runs (the same
workspace, the same pairing; a ratio under 1 is faster than the command
without the flag, and identical commands paired against each other ranged
0.96-1.04):

- `--noexperimental_check_output_files` with
  `--noexperimental_check_external_repository_files` ranged 0.92-0.96 alone and
  0.90-0.97 over `--watchfs` on the kernel edits, a gain of 0.05 s. Bazel
  then does not notice a changed or deleted file in `bazel-out`, which is not
  worth that.
- `--worker_max_instances=DartKernel=2` and `=8` were 1.1-1.25 slower:
  a leaf edit recompiles a handful of modules, and a different pool size
  starts or loses workers. Set once, as `consumer.bazelrc` sets `DartKernel=2`
  to save memory, edits were within noise on a 12,810-file workspace
  ([#1291](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1291)).
  `--noexperimental_shrink_worker_pool` measured
  1.07-1.08 (0.84-1.34 over repeats), which is noise: without a worker memory
  limit the flag does nothing either way.
- VM flags for `dart_test` gain about 5% (a separate measurement), within the
  noise of one run.

Also measured and left out, on the quick starts of
[A disk cache](#a-disk-cache) with the same pairing (Linux unless it says
Windows; "4 of 5" is how many pairs were faster with the setting):

- `--remote_cache_compression` on the disk cache: slower after `bazel clean`
  (1.86 s to 2.50 s, 0 of 5), and the cache was no smaller (100 MB both).
- `startup --digest_function=blake3`: +0.001 s on an edit and test (5 of 10);
  -0.20 s of 25.9 s after `bazel clean` and a server restart (4 of 5).
- `--experimental_repository_cache_hardlinks`: -0.29 s of 17.5 s on the fetch
  in a new output base with a warm repository cache (3 of 4).
- `--noexperimental_check_external_repository_files`: under 0.02 s either way
  on an edit and test, a test with nothing changed and a server restart
  (Linux), and +0.008 s on a Windows edit and build (5 of 10).
- `--noexperimental_check_output_files` on Windows: +0.012 s on an edit and
  build (5 of 10); -0.106 s on a build with nothing to do (9 of 10), with the
  missed `bazel-out` changes above.

Analysis and format checks do not belong in the loop of a test run. A
`.bazelrc` with `test --aspects=//dart:analyze.bzl%dart_analyze` and
`test --output_groups=+dart_analyze` (the setup above asks for it) makes
`bazel test` of one test after a leaf body edit 1.03-1.17 times as slow in
three paired runs (1.11 in the quietest, 1.72 s against 1.93 s). `--config` cannot remove a flag, so put those lines
under a config of their own and run it as its own step:

```
# .bazelrc
test:lint --aspects=//dart:analyze.bzl%dart_analyze
test:lint --output_groups=+dart_analyze
test:lint --output_groups=+dart_format
```

```
bazel test //app/... --config=dev   # the loop
bazel test //app/... --config=lint  # before you push, and on CI
```

### Diagnosing slow incremental builds

Experimental: the action mnemonics (`DartKernel`, `DartKernelBig`,
`DartKernelLink`, `DartAnalyze`, `DartAnalyzeBig`, `DartAnalyzerSummary`,
`DartAnalyzerSummaryBig`) and `--worker_extra_flag` worker options documented
here are experimental and not promised as stable API: upcoming optimization work
may rename, split, or remove them in any minor release (see the
[API stability policy](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/API-STABILITY.md)).
The `dart/consumer_big_module.bazelrc` file is the supported entry point to
import when opting into the big-module worker settings.

An executable's debug kernel is compiled one library at a time (`DartKernel`
actions, the module compiler) and then linked (`DartKernelLink`, `kernel_link`).
Both run as persistent workers that keep state between requests:

- The module compiler keeps the front end's state for the last two targets and
  environments (target platform, widget-creation tracking, experiments,
  defines) with the outlines it loaded. Over 1024 MB after a request (2048 MB
  in `DartKernelBig`, see below) it drops the states of the other targets and
  environments, never the one it is using. Set another threshold with
  `--worker_extra_flag=DartKernel=--evict-others-above-mb=N`, or none with
  `0`. `--worker_extra_flag=DartKernel=--max-rss-mb=N` is a hard budget: over
  it the worker drops the state in use too when no other is left to drop, so
  the next request starts over.
  Packages that are being edited stay over both budgets, and with them the state
  in use, while a worker holds less than 3072 MB after a request. Edits in turn
  between large packages then compile only what changed: the later edits of two
  packages of 55 MB of source take 3 to 4 % of the instructions, and the worker
  holds 2.3 GB when idle instead of 1.2 GB. One package that alone takes a
  worker over 1536 MB stays too, where it starts over at almost every edit with
  `0`: seen from about 25 MB of source on with dense generated classes and from
  58 MB on with sources of the Dart compiler, but not with 61 MB of Flutter
  widgets or the 130 MB of `aws_client`. All this is for each worker, and
  `dart/consumer.bazelrc` has two.
  `--worker_extra_flag=DartKernel=--kept-rss-cap-mb=N` sets another N, and `0`
  turns this off. So does a limit below 3072 that you set yourself with one of
  the two flags above, unless you set N too, and
  `dart/consumer_low_ram.bazelrc`, which keeps no edited package.
  From N on the worker drops them; after an edit of one it first collects its
  heap, when it grew by an eighth since the last time, and drops none when that
  is enough. It stops collecting while that keeps no package for its next edit,
  and tries again every 16 edits that start over. A pair that holds just under N
  can therefore start over at every second edit.
  Before it compiles the whole of a large package it drops kept ones that do not
  fit next to it below N: it takes 25 bytes of memory for each byte of source,
  or more once a collection found that kept ones did not fit. With N at 3072
  that is 128 MB of source: two packages of 55 MB fit, two of 95 MB start over
  at each edit, as with `0`. The estimate never comes down again within a
  worker: after a package that takes much memory for its source, a pair that
  would fit can start over until the worker ends. The worker drops none before a
  compile when neither `--evict-others-above-mb` nor `--max-rss-mb` is set below
  N.
  N decides what a worker drops, it does not limit its memory: a compile comes
  on top of what the worker holds, and what is dropped stays in memory until a
  later collection. Seen with N at 3072, and no upper bound: 3.2 GB after an
  edit, with three packages of 40 MB in turn, and 3.8 GB in the compile of a
  package of 95 MB, where a worker with `0` reached up to 6.4 GB.
  Of each flag the last value counts, and Bazel puts what `build` lines say
  after what `common` lines say.
- A library module of 2,048 sources or more (`BIG_MODULE_MIN_SOURCES`; a source
  directory, which pub packages use, counts as one source) is compiled on a
  state of its own, which the worker keeps for the module's next request: that
  request compiles again only the sources whose digests changed and the libraries
  that import them, directly or not (an edit inside a block body leaves even
  those), and writes the same bytes as a compile from scratch. Every input
  but the module's own sources must be as it was (the dependency outlines,
  the SDK and the options) and none of its files may be gone or renamed, or the
  module starts over. A new file is one that changed.
  A module that has a class with `@pragma('track-creation-locations')`, or a
  mixin with an `external` instance member (`@Native`), always compiles whole,
  and so does a module whose compile of what changed reports an error (see
  below).
  The worker keeps several such modules, the least recently used going first
  once their estimated cost (what the module's first compile added to the
  worker, and at least 360 KB per source) passes 768 MB; the module in use
  stays whatever it costs. Set another budget with
  `--worker_extra_flag=DartKernelBig=--module-budget-mb=N` (`0` keeps one module;
  `RULES_DART_MODULE_BUDGET_MB` sets it for a measurement, and the flag wins)
  and another per-source cost with `--module-kb-per-source=N` (a 20,000-file
  package held 39 KB per source).
  Over `--evict-others-above-mb` the worker drops all but the one in use, over
  `--max-rss-mb` that one too when it is alone; with
  `--worker_extra_flag=DartKernelBig=--kept-rss-cap-mb=N` those that are being
  edited stay below N megabytes, as in the other pool (`0` by default here). It
  takes a larger `--module-budget-mb` too, as that budget drops them before:
  1500 for two packages of 55 MB of source.
  Such a module runs as `DartKernelBig`, a pool of its own, so that Bazel hands
  every request for a big module to a worker that keeps big modules only. That
  split alone takes a 20,000-file body edit from 36 s to about 15 s. For one
  worker with a 2,048 MB module budget, 85 KB per source, and a 2,560 MB hard
  RSS cap (`--max-rss-mb=2560`), import `dart/consumer_big_module.bazelrc`
  after `consumer.bazelrc`. A package that both tests and programs need is
  compiled in two versions, and that budget has room for both versions of one
  package of 2,500 files. With several such packages the idle worker may hold
  0.7 GB more than with 1,280 MB, for the same work;
  `--worker_extra_flag=DartKernelBig=--module-budget-mb=1280` goes back.
  Migrating: the action key of a big module changes once (the mnemonic is
  in it), so expect one cache miss; a `--strategy=DartKernel=...`,
  `--worker_extra_flag=DartKernel=...` or `--modify_execution_info=DartKernel=...`
  of yours needs a `DartKernelBig` twin, and the `worker_timing` config
  needs its second line (`--worker_extra_flag=DartKernelBig=--worker-timing`);
  the worker's log is `worker-<n>-DartKernelBig.log`.
- A smaller module runs as `DartKernel`, whose workers keep a library module of
  100 sources or more only while you edit it. From 200 sources on, a module's
  first request in a worker that arrives alone (the first request of the worker,
  or after 2 seconds idle) gets a state of its own right away, so from the
  second edit on it compiles only what changed, new files included; otherwise
  its second request with the same inputs gives it that state (0.1 s more in a
  Dart package, 0.3 to 0.4 s in a Flutter one), and from the third on it
  compiles only what changed. Between 100 and 199 sources, the first edit uses
  the shared state and only remembers the module; a second edit of the same
  module in a row in that worker (with no other module of 100 sources or more
  edited in between) gives it a state of its own, and the third compiles only
  what changed. A changed option, or
  a file that is gone or renamed, starts that over; a build that compiles
  every module once, one after the other, keeps at most one unconfirmed module
  per worker: a new alone request replaces it, and it goes first at every limit
  with no protection from `--kept-rss-cap-mb` until a second request with the
  same key confirms it.
  After a changed dependency the module is compiled whole once. When you were
  editing it, it gets its new state in that compile, so that your next edit of
  it compiles only what changed. That compile is 7 to 15 % more work for a package
  of 300 to 1,100 files, and the edit after it a ninth of what it was, or less.
  The gain ends where the worker reaches `--kept-rss-cap-mb` (3072, see above),
  often when it compiles the dependency: it then drops the module, which starts
  over as before. With that at `0` it ends at `--evict-others-above-mb`: with
  the default limit that was between 7 and 9 MB of source for the package that
  took the most memory for its size, and above 26 MB for sources of the Dart
  compiler.
  From 8 MB of source on, the old state of the module goes before that compile, so
  that the worker does not hold both; `--free-old-state-from-mb=N` in a
  `--worker_extra_flag` sets another size.
  A second change without an edit between starts over as above.
  An error is always that of a compile of the whole
  module: when the compile of what changed reports one, the worker compiles
  the whole module in the same request and answers with that alone. A build with
  an error so takes about as long as one that keeps nothing (0.3 s for 100 Dart
  files, 0.4 to 0.6 s for a Flutter app of 300 libraries), and 0.5 s longer in an
  app of 1,100 (1.6 to 1.9 s). The builds after it compile the whole module too,
  up to the first without an error, and the next only what changed. A state
  costs 70 MB (100 Dart files) to 230 MB (a Flutter app of 1,100 libraries), and a
  worker keeps up to 256 MB of them, but at least the last two. When more modules
  are edited in turn than fit, those that are kept stay and the others compile
  whole.
  Should the whole module compile without an error where what changed did not,
  the build passes, and the worker's log has a line that names the target and
  ends in `Please report it`. Such a line is a bug of these rules; find it with
  `grep "Please report it" "$(bazel info output_base)"/bazel-workers/*.log` and
  open an issue with it.
  `--worker_extra_flag=DartKernel=--keep-edited-min-sources=N` keeps modules of
  `N` or more sources from their first edit (`0` keeps none, as
  `consumer_low_ram.bazelrc` does), and
  `--worker_extra_flag=DartKernel=--module-budget-mb=N` another budget.
  `--worker_extra_flag=DartKernel=--keep-module-min-sources=N` keeps modules of
  `N` or more sources from their first compile, which a clean build pays for.
  A Flutter workspace compiles with the worker that its rules_flutter ships, so
  there this begins with the first release of rules_flutter after 1.7.0.
- A library with 50 MB of Dart source or more compiles in groups of about 16 MB,
  each after the files it imports, so that the worker does not hold the code of
  all of it at once, whether or not the worker keeps it for the next edit. The
  outputs are the same bytes. A clean build of such a library needs 25 to 50 %
  less memory at its peak and takes up to 15 % longer; an edit takes no longer
  than without groups. Files that import each other in a circle stay together,
  and the worker keeps their code for the next edit: the fewer files are in such
  circles, the less memory the library needs.
  A file that names a `part` file of a dependency's library (by an import, say)
  is compiled first, with all that it imports. Where that reaches a file that
  exports the whole library, much less memory is saved: list the part instead,
  or import it only from a file that reaches little.
  `--worker_extra_flag=DartKernel=--group-from-mb=N` sets another size and `0`
  turns it off; a library of 2,048 files or more needs the same flag for
  `DartKernelBig`.
  **Experimental:** for people who edit such a library all day,
  `common --worker_extra_flag=DartKernel=--keep-large-from-first` keeps it from
  its first compile on, not from the second. The first edit after a clean build
  or after a changed dependency then compiles what changed and not the whole
  library: 1 to 2 s instead of 40 s for a package of 130 MB, 0.7 s instead of
  15 s for 55 MB of Flutter sources (on a busy machine). It is off because a
  build that nobody edits pays for it: 14 % more CPU time for a clean build of
  three such Flutter packages. In a library with a large import cycle the first
  edit inside the cycle compiles all of the cycle, and the peak can be 20 %
  higher. It has no effect on libraries of 2,048 files or more, which are always
  kept from the first compile, nor with `--keep-edited-min-sources=0`. Flutter
  workspaces need rules_flutter 1.11.0 or later.
- `kernel_link` keeps the `index.json`, base keys and `.dill` files it read,
  within 1024 MB: enough for an app of about 60k files, whose kernels come to
  about 850 MB. Set another budget with
  `--worker_extra_flag=DartKernelLink=--max-cache-mb=N`.
- The analyzer worker of the `dart_analyze` aspect (`DartAnalyze` and small
  `DartAnalyzerSummary`, which share one `DartAnalyze` worker pool via
  `worker-key-mnemonic = "DartAnalyze"` so `--worker_max_instances=DartAnalyze=N`
  and `--worker_extra_flag=DartAnalyze=...` apply to both; `DartAnalyzeBig` and
  `DartAnalyzerSummaryBig` for a package of 2,048 or more sources keep separate
  pools) keeps the analyzer's parsed units, linked libraries and diagnostics,
  within 512 MB (`--worker_extra_flag=DartAnalyze=--analysis-cache-mb=N`, `0`
  turns it off).
  It skips the store for requests with fewer than 16 non-`.sum` inputs
  (`--analysis-store-min-inputs=N`, `0` uses the store for every request), so
  small targets do not pay per-summary key hashing across large dependency
  closures. It keeps each package of 1,024 or more files
  (`--analysis-session-min-files=N`) open between builds, so a body edit in a
  20,000-file package is checked in about a quarter of a second, within
  30,000 files per worker (`--analysis-session-files=N`, about 25 KB each,
  and 1,600 more per package). It writes a package's summary again only when an
  edit changed its API or when it no longer has the record of the last one:
  after 45 seconds without a request, or over its memory limit, a worker keeps
  only its newest record, and the next edit of a small package may reach another
  worker of the pool, which has none. The summary worker keeps a package of
  1,024 or more files open the same way. The analyze worker does not keep a
  package open that has files of its own in a directory an `analyzer: exclude:`
  names without `/**` (`lib/gen`, `**/gen`), as an edit can change which of them
  are reported:
  write `lib/gen/**`, which also leaves out a part there whose library is
  elsewhere. With
  `--analysis-cache-dir=<dir>` — an absolute path, or a path relative to Bazel's
  output base such as `rules_dart_analysis_cache` (removed by
  `bazel clean --expunge`) — and `--analysis-cache-dir-mb=N` (4096 by default,
  trimmed to 80%) it also keeps its entries on disk, so a new worker, after
  `bazel shutdown` or a changed flag, starts from them.
  A lint that makes the worker grow by 1,500 MB, which takes a package of about
  45 MB of source, lets go of the libraries it loaded and reads back from that
  store what it still needs (`--analysis-let-go-mb=N`, `0` never does;
  experimental). A package of 106 MB is linted in 2.4 GB instead of 4.1 GB, in
  3 to 13 % more time; `aws_client`, 130 MB, in 2.1 GB instead of 4.3 GB, in 3
  to 18 % more time. It saves little where the options exclude most files of a
  package. Give the worker `--analysis-cache-dir` for a package of this size. A
  summary does not let go.
  `--verify-analysis-cache` checks every request against one run without any
  of it and fails the request when the two differ.
  `--analysis-fine-dependencies` has no effect from rules_dart 1.11.0 on, in a
  Flutter workspace from rules_flutter 1.12.0 on: after an edit the worker could
  report outdated findings, so a lint could pass although the code had a finding
  ([issue 1718](https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1718)).
  A `.bazelrc` that still sets it, such as your copy of an older
  `consumer_big_module.bazelrc`, goes on working; take it out while you use an
  older version.
  `consumer_big_module.bazelrc` gives the big pools one worker each with
  bounded budgets (`--analysis-cache-mb=1024` for `DartAnalyzeBig`, `512` for
  `DartAnalyzerSummaryBig`, and `--analysis-session-files=40000` for both), and
  enables `--analysis-cache-dir=rules_dart_analysis_cache` by default for
  `DartAnalyzeBig` (about 25 KB per analyzed file on disk, bounded by the
  4096 MB default of `--analysis-cache-dir-mb`; `DartAnalyzerSummaryBig` leaves
  the disk tier off). Override the directory or disk budget
  with later `--worker_extra_flag=DartAnalyzeBig=--analysis-cache-dir=<dir>` or
  `--worker_extra_flag=DartAnalyzeBig=--analysis-cache-dir-mb=N` flags; to
  disable the disk tier while keeping memory caching, pass
  `--worker_extra_flag=DartAnalyzeBig=--analysis-cache-dir=` (or pass
  `--worker_extra_flag=DartAnalyzeBig=--analysis-cache-mb=0` to turn off the
  store altogether).
- `format_runner` keeps the digest of each file it found formatted, with the
  options and the SDK it was checked with, and gives the formatter only the
  other files. That takes about 0.5 MB for 1,000 files, and stops at 50,000.

A build is slow when that state is dropped, so the workers can say when and
why:

```
# .bazelrc
build:worker_timing --worker_extra_flag=DartKernel=--worker-timing
build:worker_timing --worker_extra_flag=DartKernelBig=--worker-timing
build:worker_timing --worker_extra_flag=DartKernelLink=--worker-timing
build:worker_timing --worker_extra_flag=DartAnalyze=--worker-timing
build:worker_timing --worker_extra_flag=DartAnalyzeBig=--worker-timing
build:worker_timing --worker_extra_flag=DartAnalyzerSummaryBig=--worker-timing
build:worker_timing --worker_extra_flag=DartFormat=--worker-timing
```

`bazel build --config=worker_timing //app` then writes one line per request to
each worker's log, `$(bazel info output_base)/bazel-workers/worker-<n>-DartKernel.log`
(plus `-DartKernelBig.log`, `-DartKernelLink.log`, `-DartAnalyze.log`, `-DartAnalyzeBig.log`, `-DartAnalyzerSummaryBig.log`, and `-DartFormat.log`):

```
module_compiler: timing //lib:util total=412ms read=1ms init=38ms compile=350ms check=2ms write=21ms state=fresh outlines=12 passes=1 loaded=12 exit=0 rss=610MB reason=evicted: requests for 2 other targets or environments came since (the worker keeps 2)
kernel_link: timing bazel-out/darwin_arm64-fastbuild/bin/app.dill total=31ms index=2ms walk=0ms read=12ms write=17ms kernels=140 hits=279 reads=2 stale=1 evicted=0 uncacheable=0 cache=96MB exit=0 reason=changed: 1 cached inputs had new contents
analyzer_summary: timing bazel-out/k8-fastbuild/bin/app/app.dart_analyze.analyzed total=38ms session=1ms analyze=29ms session=hit changed=1 mode=analyze files=1024 reused=1023 hits=42 misses=3 puts=1 storeMb=12 storeEntries=48 rss=410MB
```

- The phases (`read`, `init`, `compile`, `check`, `write`; for the link `index`,
  `walk`, `read`, which also writes the linked kernel, and `write`) are
  milliseconds, after `total`. `failed` is the time of a compile that threw
  and was compiled again from a fresh state.
- `state=kept` means the module compiler reused its state; `state=fresh` comes
  with a `reason`: `cold-start` (a new worker process), `new` (a target or
  environment it has no state for), `evicted` (two others came since),
  `max-rss` (after a request the worker held more than a budget and dropped
  this state: over `--evict-others-above-mb` the states of other targets and
  environments go, `dropped=others` on that request's line; over
  `--max-rss-mb` the state in use goes too when it is alone, `dropped=all`),
  `retry` (an internal front-end error), or `reset` (the front end started
  over: the platform or an option changed). `loaded` counts the dependency
  outlines it read again, of `outlines`.
- `trim=2100>1300MB/900ms` says that the module compiler collected its heap
  before it would have dropped a package that is being edited (see
  `--kept-rss-cap-mb`): the memory before and after, and the time it took.
  `freed=` says the same of the collection after it dropped one, when it had not
  collected before.
  `room=1` says that it dropped the state of one large package before a compile
  that would not fit next to it.
- A module the worker keeps says `state=module-kept`, with the sources that
  `changed` and the libraries it `reused`, or `state=module-fresh` with a
  `reason`: `module-new`, `module-alone` (the first request for a module below
  `BIG_MODULE_MIN_SOURCES` that arrived alone), `module-edited` (the second
  request in a row for such a module), `module-inputs` (an input other than
  its own sources changed), `module-evicted` (other kept modules came since,
  past the module budget), `max-rss`, `retry`, or `reused-wrong` (the front end
  reused a library whose source changed, and the module was compiled again from
  scratch). `again=error` says that the compile of what changed reported an
  error, and that the whole module was compiled in the same request.
- `kernel_link` counts the inputs its caches served (`hits`), the ones it read
  from disk (`reads`), and of those the ones whose cached copy changed
  (`stale`); `evicted` entries went to stay within the budget, and
  `uncacheable` inputs were too large to keep.
- `analyzer_summary` writes `mode` (`analyze` or `summarize`); `session`
  (`hit`, `new`, `swapped`, `relinked`, or `none`) and `reopen` when a kept
  session had to reopen (`inputs`, `key`, `stale`, `changed:<file>`, or
  `swap:<error>`); `replay` (`hit` or `miss`) and `memo` (`hit` or `miss`) for
  its summary replay and summary memo caches; `missed`, why nothing was
  replayed (`no-record`, `api`, `sources`, `dep-source`, or `outputs`);
  `record`, what became of the new record (`kept`, `late`, `too-large`,
  `sources`, `no-digest`, `dep-dir`, `no-store`, or `no-unused`), and
  `records`, how many the worker holds; plus the shared cache store's
  `hits`, `misses`, `puts`, `storeMb`, and `storeEntries`, and `rss`.
- `format_runner` counts the `files` of a format check, how many of them it
  `remembered` as formatted, and how many the formatter `checked`.

The flag is not part of any action key, so turning it on or off rebuilds
nothing, but Bazel starts new worker processes for new flags: the first request
of each is a cold start. It reaches only actions that run as workers. The
kernel actions set their own environment, so `--action_env` does not reach
them; `RULES_DART_WORKER_TIMING=1` turns the line on for the tools run by hand.
Add `--worker_verbose` to see when Bazel starts and destroys workers, and why. For
the build as a whole, `--profile=/tmp/profile.json.gz` writes a trace of every
action (open it in `chrome://tracing` or ui.perfetto.dev, or summarize it with
`bazel analyze-profile`), and `--execution_log_json_file=/tmp/exec.json` lists
each action that ran, with its inputs and whether it ran in a worker, from a
cache or in a sandbox.

### Static analysis and formatting

`dart analyze` and the `dart format` check run as an aspect, `dart_analyze`,
over every Dart target a `bazel test` names. Enable it in `.bazelrc`, and list
every `analysis_options.yaml` in the repository in one `dart_analysis_config`:

```
# .bazelrc
test --aspects=@rules_dart//dart:analyze.bzl%dart_analyze
test --output_groups=+dart_analyze
test --output_groups=+dart_format
common --@rules_dart//dart:analysis_config=//:analysis_config
```

Each check is its own output group: keep the `dart_analyze` line for analysis,
the `dart_format` line for the format check, or both. A check whose group is
not requested does not run.

```starlark
# BUILD.bazel
load("@rules_dart//dart:defs.bzl", "dart_analysis_config", "dart_analysis_options")

dart_analysis_options(
    name = "analysis_options",
    src = "analysis_options.yaml",
    deps = ["@very_good_analysis"],  # packages its `include:` names
)

dart_analysis_config(
    name = "analysis_config",
    options = [
        ":analysis_options",
        "//tools:analysis_options",  # tools/analysis_options.yaml
    ],
)
```

Each file is judged by the nearest listed `analysis_options.yaml` above it, as
in the IDE, so every listed file must have that name. An options file may
`include:` a listed one above it by relative path (`include:
../analysis_options.yaml`); relative includes must point upward, matching how
the IDE finds options files, so sibling relative includes like
`../other_pkg/analysis_options.yaml` are not staged. Any other yaml it includes
comes from a package, by `package:` URI, with that package in the
`dart_analysis_options`'s `deps`: only the governing listed options files and
those packages are staged, so a relative include of any other file fails both
checks rather than reading a file no target declares. `bazel test //...` then
analyzes every Dart target it matches, and any diagnostic, down to an info,
fails the build. Only each target's own hand-written files are checked: its
dependencies are resolved but not re-checked (each is checked as a target of
its own), generated files are never checked, and targets in other repositories
(pub packages, other Bazel modules) are left to the module that owns them.
Options files from other repositories are refused; to share a ruleset across
modules, `include:` it from an options file of your own and put its package in
that `dart_analysis_options`'s `deps`. A `dart_test_group` or
`flutter_test_group` has its members checked with it, `manual` ones too, but not
on a platform where Bazel skips the group. Tag a target `no-dart-analyze` to skip
its analysis, and `no-dart-format` to skip its format check; each tag leaves
the other check in place. For a test group the tags go on its members; on the
group itself they do nothing. `rules_dart` does not run analyzer plugins: when a
governing `analysis_options.yaml` (or an included file) lists top-level
`plugins:`, `dart_analyze` warns and writes the warning to its output file; set
`ignore_plugins = True` on `dart_analysis_config` to hide it, or
`fatal_plugins = True` to fail analysis instead. By default `dart_analyze` fails
on any diagnostic, including warnings and infos (`fatal_infos = True`,
`fatal_warnings = True` on `dart_analysis_config`). Set `fatal_infos = False`
to print info diagnostics and write them to its output file without failing the
build, or set both `fatal_infos = False` and `fatal_warnings = False` to allow
warnings as well while still failing on errors (`fatal_infos = True` with
`fatal_warnings = False` is rejected). A `baseline` on `dart_analysis_config`
and `dart_fix` still count all diagnostics regardless of `fatal_infos` and
`fatal_warnings`.

A `dart_binary`, `dart_test`, `dart_js_binary` or `dart_wasm_binary` has its
entrypoint checked, which is how you lint a `main.dart`: it sits outside any
package's `lib/`, so no `dart_library` will accept it, and it would otherwise be
the one file in a project nothing checks.

The format check runs `dart format --set-exit-if-changed` over the same files,
and fails the build if formatting would change any of them. Its settings are
the `formatter:` section (`page_width`, `trailing_commas`) of the same nearest
listed `analysis_options.yaml`, including what that file `include:`s, and a
file under no listed options file gets stock defaults. Options files the
config does not list are never read, whatever directory they sit in: the check
runs against a staged copy of your sources, not the sources themselves, so the
verdict cannot depend on files no target declares or on sandboxing settings.
If an options file cannot be read — an `include:` that does not resolve — the
check fails rather than quietly formatting at stock defaults, as `dart format`
itself would.

The language version selects the formatting _style_: below `3.7`, `dart format`
writes the old short style, and from `3.7` on the tall one. The check formats
each target at its own package's `language_version` (set on the `dart_library`
or its `dart_package_metadata`; Gazelle copies it from `pubspec.yaml`). An
executable's entrypoint takes the version of the package whose directory
contains it, as Dart does for `bin/` and `test/`, or the one the executable
states for itself (see [Executables in a package](#executables-in-a-package)). With no version stated, the
check uses the newest the SDK knows, so a package on an older version must
state it for the check to hold it to the style its own `dart format` produces.

`dart_format` is the check's `bazel run` counterpart: it rewrites files in your
workspace with the settings the check applies to them. It reads the same
`analysis_config`, which is why that flag goes under `common`, and stages the
options exactly as the check does, so each file gets its nearest listed
options file. Running the SDK's formatter over the workspace directly
(`bazel run @rules_dart//dart -- format`) cannot resolve an `include:` by
`package:` URI, because there is no package config for it to use, and the SDK
then ignores every key in the options file, not only the included ones.

```starlark
load("@rules_dart//dart:defs.bzl", "dart_format")

dart_format(name = "format")
```

```sh
bazel run //:format -- lib test  # files or directories, relative to where you run it
```

It formats at the newest language version the SDK knows unless you pass
`--language-version=<major>.<minor>`. The check uses each target's own
version, so pass it when formatting a package below `3.7`. Files outside the
workspace are refused: no listed options could govern them.

`dart_fix` applies the analyzer's automated fixes — the same quick-fixes an IDE
offers, driven by the lints your options enable. It fixes its target's own
files over the very project the `dart_analyze` aspect stages to analyze them,
under the same `analysis_config`, which is why that flag goes under `common`:
`bazel run` then sees the options `bazel test` checks against.

```starlark
load("@rules_dart//dart:defs.bzl", "dart_fix")

dart_fix(
    name = "fix",
    target = ":greeter",
)
```

```sh
bazel run //:fix              # write the fixes into your sources
bazel run //:fix -- --dry-run # print them as a diff, change nothing
```

Select only some fix codes with the repeatable
`@rules_dart//dart:fix_codes` build setting, which reaches
`dart fix --apply --code=<code>`:

```sh
bazel run //:fix --@rules_dart//dart:fix_codes=annotate_overrides
bazel run //:fix --@rules_dart//dart:fix_codes=annotate_overrides \
    --@rules_dart//dart:fix_codes=prefer_final_locals
bazel run //:fix --@rules_dart//dart:fix_codes=annotate_overrides -- --dry-run
```

A selected code's fixes apply even when the project's options do not enable
its lint, as with stock `dart fix --code`. The build setting is empty by
default, which applies every enabled fix. The fixes are computed by a build
action before the applier runs, so `-- --code=...` cannot select them: the
applier refuses it and prints the build setting to use instead. An unknown
code fails with `dart fix`'s error.

Generated files are never rewritten: only files Bazel records as sources are
eligible, so codegen output stays resolvable to its importers without being
edited. A target tagged `no-dart-analyze` can still be fixed. To inspect what a
run would do without applying anything, build the outputs directly:

```sh
bazel build //:fix --output_groups=+dart_fix_manifest  # what was fixed, and what was skipped
bazel build //:fix --output_groups=+dart_fix_fixes     # the fixed files themselves
```

`dart/consumer.bazelrc` does not set `--@rules_dart//dart:analyzer_fix_outputs`: a `bazel test //...` without `--aspects` never applies the `dart_analyze` aspect, and setting it for `test` only would give `build` and `test` different configurations, so Bazel would discard its analysis cache at every switch. A repository that runs tests with the aspect can set `common --@rules_dart//dart:analyzer_fix_outputs=false` (`dart_fix` rules transition the setting back to `True` on their `target`).

#### Analysis baseline

`dart_analysis_config` accepts an optional `baseline` file (a **stable**
attribute) to adopt `dart_analyze` on a repository with existing diagnostics
and keep counts from growing:

```starlark
dart_analysis_config(
    name = "analysis_config",
    baseline = "analysis_baseline.json",
    options = [":analysis_options"],
)
```

When `baseline` is absent or `{}` (an empty JSON object), every diagnostic fails
analysis as before. The baseline applies only to `dart_analyze`, not to
`dart_format`.

The file is JSON mapping workspace-relative file paths to maps from diagnostic
codes to non-negative integer ceilings:

```json
{
  "lib/legacy.dart": {
    "avoid_print": 2,
    "prefer_const_declarations": 1
  },
  "pkg/analysis_options.yaml": {
    "parse_error": 1
  }
}
```

Building `dart_analysis_config` validates the baseline (`DartBaselineValidate`)
and fails immediately—naming the config label, the baseline file, and the
offending entry—unless every rule holds:

- **Path keys** must be non-empty, normalized workspace-relative POSIX paths (`/`
  separators, no `\`, no leading `/`, no Windows drive prefix, no empty `//`
  segments, no `.` or `..` components, and no leading or trailing whitespace).
- **Diagnostic code keys** must be non-empty without leading or trailing
  whitespace. Codes compare case-insensitively and are normalized to lowercase,
  so listing two casings of the same code in one file (such as `AVOID_PRINT`
  and `avoid_print`) is rejected as a duplicate.
- **Ceilings** must be non-negative JSON integers (`0`, `1`, ...). Negative
  numbers, decimals/exponents, strings, booleans, trailing tokens, and duplicate
  object keys at any nesting level are rejected.

The aspect slices the baseline per target (`DartBaselineSlice`) to only that
target's own checked files and governing `analysis_options.yaml` paths, so
editing one target's entry leaves unrelated targets' `DartAnalyze` action keys
unchanged. During analysis (both summary mode and `analyze_runner` fallback),
diagnostics across all severities (`error`, `warning`, and `info`) are grouped
by `(path, code)`:

- When `observed <= ceiling`, each diagnostic in the group is printed with
  ` - baselined (<observed>/<ceiling>)` and the target passes.
- When `observed > ceiling`, analysis fails and prints
  `baseline: <path> <code>: observed <observed>, ceiling <ceiling>`.
- Any `(path, code)` group omitted from the baseline has ceiling `0` and fails
  on the first diagnostic. Keyed `error`-severity diagnostics (including
  `parse_error` in a governing `analysis_options.yaml`) are held to their
  ceiling, whereas unkeyed diagnostics outside the staged `src/` tree always
  fail, and a non-zero analyzer exit with no diagnostics fails closed.

`rules_dart` has no automatic baseline generator; keep `analysis_baseline.json`
checked in so ceiling changes are reviewed. To seed or refresh entries, run
`bazel test //... --output_groups=+dart_analyze --keep_going` without a baseline
(or with `{}`), then record the printed workspace-relative paths, lowercase
diagnostic codes (the trailing token on each diagnostic line, or the
`observed <N>` counts in `baseline:` lines), and observed counts as integer
ceilings.

#### Analyzer summaries

Experimental: `@rules_dart//dart:analyzer_summaries`,
`@rules_dart//dart:analyzer_split_summaries`, and
`@rules_dart//dart:analyzer_summary_tool` are experimental flags and may change or
be removed in a minor release as analysis optimization work settles (see the
[API stability policy](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/API-STABILITY.md)).

`dart_analyze` checks each target against summaries of its dependencies, on by
default. Each dependency is summarized once, as its declarations without
function bodies, and the target is checked against those summaries rather than
against its dependencies' source. The check is faster, and a body edit in a
library no longer re-checks the libraries above it.

To analyze from staged transitive sources, turn summaries off in `.bazelrc`:

```
# .bazelrc
common --@rules_dart//dart:analyzer_summaries=false
```

In both modes, the pinned `analyzer_summary` worker is the sole analysis engine on
supported Dart SDKs (3.13 to 3.14, bounded by `ANALYZER_MIN_LANGUAGE_VERSION` and
`ANALYZER_MAX_LANGUAGE_VERSION` in `dart/private/dart_analyzer_summary.bzl`). With
the flag off, zero per-package summaries are built and `analyzer_summary` analyzes
staged sources with zero `--summary` flags. Flutter targets resolve `dart:ui` via
`sky_engine`'s embedder SDK summary in both modes.

Turning the flag off therefore no longer runs the SDK's own `dart analyze`: it
runs the pinned `package:analyzer` and the vendored linter, the same as with the
flag on, so both modes report the same diagnostics. On an older SDK inside the
supported range (such as `3.13`), a lint rule added in `3.14` that the SDK
lacks is accepted by the pinned worker rather than reported as `undefined_lint`.

Stock SDK `dart analyze` via `analyze_runner` is used only as fallback in these
cases:

- The toolchain's Dart SDK is outside the supported range (`< 3.13` or `> 3.14`),
  in which case `dart_analyze` prints a notice.
- Its closure holds an unbacked embedder (a `lib/_embedder.yaml` outside Flutter's
  `sky_engine`).

When a target cannot be analyzed from summaries (such as an opaque `srcs_dir`
dependency or a package split across targets), it is analyzed over staged sources
by `analyzer_summary` without summaries. For a package whose targets list
different `lib/` files, and no `part` apart from its library,
`common --@rules_dart//dart:analyzer_split_summaries=true` keeps those targets and
their dependents on summaries.

The diagnostics come from rules_dart's pinned `package:analyzer` (14.5.0) and
rules_dart's internal `rules_dart_project_lints` hosted in the `analyzer_summary`
worker, with lint rules from `third_party/dart_linter`. `dart fix` still runs on
the SDK, and the format check is unchanged.

#### Analyzer limits

- **Custom lints are unsupported.** `dart_analyze` runs only the pinned SDK
  linter rules (`linter: rules:`), not user-defined or third-party custom lints
  (such as `custom_lint` or analyzer plugins).
  `//dart/lints:rules_dart_project_lints` is private to `rules_dart` for its own
  internal build-tool checks.
- **Analyzer plugins (`plugins:` in `analysis_options.yaml`) are not supported.**
  When a governing `analysis_options.yaml` (or an included file) lists top-level
  `plugins:`, `dart_analyze` skips them, prints a warning on stderr, and writes
  it to the `.analyzed` output file (`ignore_plugins = True` hides it). Because
  Bazel does not replay passing action stderr on cached or incremental builds,
  set `fatal_plugins = True` on `dart_analysis_config` in CI to fail builds
  whenever `plugins:` is present.
- **Unknown lint rule names (`linter: rules:`):** both the pinned worker and the
  stock SDK fallback report unrecognized lint names as `undefined_lint` (or
  `included_file_warning` when introduced via `include:`) at `warning` severity,
  failing by default under `fatal_warnings = True` (or printing and writing to
  `.analyzed` when `fatal_warnings = False`). On stock SDK fallback (`<= 3.12`
  or `> 3.14`), only `rules_dart_project_lints` rule keys are stripped; any other
  lint the analyzing SDK lacks is reported as `undefined_lint`.

#### Checking targets `//...` does not reach

The `.bazelrc` setup checks the targets a test run names, so it never reaches a
target tagged `manual`, or a fixture that must not be built by a wildcard. The
members of a test group are the exception: naming the group checks them.
`dart_analysis_test` applies the same aspect to the targets it lists:

```starlark
load("@rules_dart//dart:defs.bzl", "dart_analysis_test")

dart_analysis_test(
    name = "fixtures_analysis_test",
    targets = [":manual_fixture"],
)
```

Both checks run on each listed target, less what its `no-dart-analyze` or
`no-dart-format` tag removes, under the same `analysis_config` flag, whatever
output groups the command line asks for. A violation fails the build of the
test. It is not the way to enable the checks — the `.bazelrc` setup is — only
the way to reach what that setup cannot name.

### Web compilation

`dart_js_binary` compiles a Dart entrypoint to JavaScript via `dart compile js`.
`dart_wasm_binary` compiles to WebAssembly via `dart compile wasm` (requires a
browser with WasmGC support).

```starlark
load("@rules_dart//dart:defs.bzl", "dart_js_binary", "dart_wasm_binary")

dart_js_binary(
    name = "app",
    main = "main.dart",
    deps = [":my_lib"],
)

dart_wasm_binary(
    name = "app_wasm",
    main = "main.dart",
    deps = [":my_lib"],
)
```

For `package:test` suites using `package:web` or `dart:js_interop`,
[`dart_web_test`](#tests) compiles with the same action and runs the suite in
the pinned headless Chrome.

When an application uses `deferred` imports, the compiler emits extra files
(`<name>.js_<N>.part.js` for JavaScript, `<name>_module<N>.wasm` for WebAssembly)
whose count is only known at compile time. Both rules expose the full output
directory — main outputs plus any deferred parts, with compiler-internal `.deps`
and `.unopt.wasm` sidecars removed — through the `web_dir` output group, and
warn when deferred parts are produced:

```starlark
filegroup(
    name = "app_files",
    srcs = [":app"],
    output_group = "web_dir",
)
```

### Recorded uses and link hooks

Experimental: `dart_link_hook` may change in a minor release (see the
[API stability policy](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/API-STABILITY.md)).

A package can ship a `hook/link.dart` that decides what to include from how the
program uses the package: the compiler records each constant instance of a
`@RecordUse` class (and each constant call to a `@RecordUse` static method)
that survives tree-shaking. `dart_binary(record_use = True)` writes those uses
beside the executable, and `dart_link_hook` runs the link hooks in its `deps`
over them and collects the data assets they emit.

```starlark
load("@rules_dart//dart:defs.bzl", "dart_binary", "dart_library", "dart_link_hook")

dart_library(
    name = "glyphs",
    srcs = glob(["lib/**/*.dart"]),
    link_hook = "hook/link.dart",
    deps = ["@pub_deps//:data_assets", "@pub_deps//:hooks", "@pub_deps//:meta", "@pub_deps//:record_use"],
)

dart_binary(
    name = "app",
    main = "bin/main.dart",
    record_use = True,
    deps = [":glyphs"],
)

dart_link_hook(
    name = "app_assets",
    data_assets = ["package:glyphs/glyphs/index.json"],
    recorded_uses = ":app",
    deps = [":glyphs"],
)
```

Uses are recorded in the `exe` and `aot-snapshot` modes; in `kernel` and
`jit-snapshot` the hooks see none. The data assets a hook emits are declared by
id in `data_assets`, since Bazel names every output before the hooks run; the
build fails if a hook emits a different set, or if it fails itself, with the
hook's message. Pub packages that ship a link hook get `link_hook` set by
`pub.from_lock()`.

## Ship a program

A `dart_binary` in `exe` mode (`compile_mode = "exe"`, or `auto` under `-c opt`) produces a single native executable only as long as it uses no native libraries. Once a package adds a build hook or `dart_code_asset`, those shared libraries live in Bazel runfiles, so copying the binary alone out of `bazel-bin` breaks at run time. Use `dart_binary_bundle` to assemble a standalone folder matching `dart build cli`:

```starlark
load("@rules_dart//dart:defs.bzl", "dart_binary", "dart_binary_bundle")

dart_binary(
    name = "server",
    compile_mode = "exe",
    main = "bin/server.dart",
    deps = ["@pub_deps//:sqlite3"],
)

dart_binary_bundle(
    name = "server_bundle",
    binary = ":server",
)
```

Building `bazel build //:server_bundle` (with `-c opt` when `server` uses `compile_mode = "auto"`) outputs one directory `server_bundle/` ready for `pkg_tar`, container image layers, or `cp -rL`:

- **`bin/<exe>`** — the compiled binary (`server`, or `server.exe` on Windows), recompiled when needed so native assets resolve relative paths in `../lib/<file>`. For `compile_mode = "aot-snapshot"`, `bin/` holds `<exe>.aot` and the matching `dartaotruntime` beside it.
- **`lib/<libraries>`** — every bundled dynamic library (`.so`, `.dylib`, or `.dll`). Programs without bundled native libraries omit `lib/` and contain only `bin/`.
- **`share/<path>`** — emitted only when `include_data = True` is set, carrying the binary's `data` files.

`dart_binary_bundle` refuses `kernel`, `jit-snapshot`, or `auto` outside `-c opt` (`dart_binary_bundle needs compile_mode = "exe"; build with -c opt`).

For container images (`glibc` vs Alpine, CA certificates, non-root users, `PORT`, `SIGTERM`, multi-arch `rules_img`), multi-platform CLI archives (`tar.gz`, `zip`, `SHA256SUMS`), and server framework status (`shelf`, Dart Frog, Serverpod, gRPC), see [Shipping Dart servers and CLIs](docs/shipping.md).

## Examples

Copy [`examples/dart_server`](../examples/dart_server/) as a standalone starting workspace pinned to released `rules_dart` archives (HTTP `shelf` server as `compile_mode = "exe"`, loopback test, and multi-arch OCI container image via `rules_img`).

The [`e2e/`](e2e/) directory contains focused feature and test workspaces:

| Example                                               | What it demonstrates                                                                      |
| ----------------------------------------------------- | ----------------------------------------------------------------------------------------- |
| [`hello_world`](e2e/hello_world/)                     | Minimal binary + all compile modes (`exe`, `aot-snapshot`, `kernel`, `jit-snapshot`)      |
| [`library_deps`](e2e/library_deps/)                   | Transitive `dart_library` dependencies, `srcs` attribute                                  |
| [`dart_test`](e2e/dart_test/)                         | Tests with and without deps, `srcs` for test helpers                                      |
| [`coverage`](e2e/coverage/)                           | `bazel coverage` LCOV report with function, branch, and `// coverage:ignore-*` filtering  |
| [`analysis`](e2e/analysis/)                           | The `dart_analyze` aspect's checks with `package:`-included options                       |
| [`fix`](e2e/fix/)                                     | `dart_fix` write-back, and that generated files are never rewritten                       |
| [`analyze_composition`](e2e/analyze_composition/)     | A lint ruleset shared from another Bazel module                                           |
| [`web_app`](e2e/web_app/)                             | JavaScript and WebAssembly compilation with library deps                                  |
| [`web_test`](e2e/web_test/)                           | `dart_web_test` with `package:web` in headless Chrome, including a failing case           |
| [`pub_deps`](e2e/pub_deps/)                           | Single pub.dev package via `pub.package()`                                                |
| [`pub_lock`](e2e/pub_lock/)                           | Multiple packages from `pubspec.lock` via `pub.from_lock()`                               |
| [`gazelle`](e2e/gazelle/)                             | Automatic BUILD file generation with Gazelle, code generation of a stock package included |
| [`cross_compile`](e2e/cross_compile/)                 | Cross-compilation to other platforms via `platform_data` transition                       |
| [`dart_test_pkg`](e2e/dart_test_pkg/)                 | `dart_test` with pub dependencies via `pub.from_lock()`                                   |
| [`pub_lock_dedup`](e2e/pub_lock_dedup/)               | Cross-lock-file package deduplication                                                     |
| [`pub_lock_upgrade`](e2e/pub_lock_upgrade/)           | Version conflict resolution with `on_version_conflict = "upgrade"`                        |
| [`pub_lock_conflict`](e2e/pub_lock_conflict/)         | Version conflict detection across lock files                                              |
| [`pub_lock_cross_module`](e2e/pub_lock_cross_module/) | `pub.from_lock()` across Bazel module boundaries                                          |
| [`build_runner`](e2e/build_runner/)                   | `dart_build_runner` with real builders, compared with stock `build_runner build`          |
| [`codegen`](e2e/codegen/)                             | Custom generators as `dart_binary` + `run_binary` over parts, re-exports and source sets  |
| [`ext_exemplar`](e2e/ext_exemplar/)                   | Native `code_assets` (sqlite3, webcrypto) and a pub cycle merged by `dart_package_member` |
| [`link_hook`](e2e/link_hook/)                         | `record_use` and a package's `hook/link.dart` emitting a data asset via `dart_link_hook`  |
| [`ide`](e2e/ide/)                                     | `@rules_dart//dart:ide` package configs, pub workspace root, and generated-source links   |

Open-source apps built every week from the release archives, as a user builds them, with their overlays as worked
migrations: [`real_apps/`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/tree/main/real_apps)
(an Android and iOS app, and the DevTools web app).

> **Note**: Only the `exe` and `aot-snapshot` compile modes cross-compile via
> `--platforms`. `kernel` is a VM format that ignores target flags, and a JIT
> snapshot is host-only, so a cross-configured `jit-snapshot` target fails
> analysis: it is trained and run on the machine that builds it. `dart_test`
> always runs on the host. Linux targets are `linux-x64`,
> `linux-arm64`, `linux-riscv64` and `linux-arm` (armv7, selected by
> `@platforms//cpu:armv7`), reachable from every supported host.
> Cross-compiling fetches the SHA-256-pinned `gen_snapshot` and
> `dartaotruntime` artifacts during repository fetch (via `dart_repositories`
> and `dart_cross_repositories`), not at action time, so cross-compilation
> actions run hermetically without network access. See
> [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#cross-compilation) for details.

## History and thanks

`ai_rules_dart` started as [aran/rules_dart](https://github.com/aran/rules_dart), written by
[Aran Donohue](https://github.com/aran). He designed this rule set and wrote 329 of its commits: the toolchain,
the pub integration, the analyzer and the compile modes that everything here still builds on. Thank you, Aran. This
project would not exist without your work, and its whole history is kept here with your name on every one of
those commits. Thanks also to [Paul Cody](https://github.com/pcj) for his upstream fix.

From October 15 to October 28, 2026 the rules were developed in the [Mivr/rules_dart](https://github.com/Mivr/rules_dart)
fork. They continue here as a standalone project: every upstream and fork commit, every tag and every release is
in this repository. The fork's closed issues stay where they are. New issues, releases and the BCR module
`ai_rules_dart` live here. Upstream's own rules continue at [aran/rules_dart](https://github.com/aran/rules_dart)
and on the BCR as `rules_dart`. We keep reading upstream and port its ideas with credit to their authors.
