# Coming from `flutter` and `dart` commands

This page maps every stock `dart` CLI command (`dart --help`) to its Bazel equivalent in `rules_dart`, notes the limits of each equivalent, and gives a short block to paste into coding-agent instructions.

For `flutter` commands (`flutter --help`), see [`rules_flutter`'s `docs/cli-parity.md`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/cli-parity.md).

## How the Bazel workflow differs

- **Hermetic, cached builds and tests.** `bazel build` and `bazel test` track declared sources, `pubspec.lock`, and pinned SDK toolchains (`dart/private/versions.bzl`), rather than reading `.dart_tool/package_config.json` or writing under `build/`.
- **Bazel reads `pubspec.lock` and never writes it.** Update dependencies with `bazel run @rules_dart//dart -- pub ...`, then re-run `bazel run //:gazelle` if imports, files, or dependencies changed.
- **Pass-through SDK commands are uncached.** Running `bazel run @rules_dart//dart -- <command>` invokes the pinned SDK's `dart` binary directly in your working directory (`BUILD_WORKING_DIRECTORY`) with every argument forwarded unchanged. Bazel does not cache those invocations or track their side effects on disk.

## Command mapping (`dart --help`)

| Stock `dart` command | Bazel equivalent                                                                                | Limits                                                                                                                                                                                                                                                                                                                                                                            |
| -------------------- | ----------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `dart install`       | `bazel run @rules_dart//dart -- install <pkg>` (or add a `dart_binary` target)                  | Uncached pass-through; installs globally into the host pub cache (`PUB_CACHE`), outside Bazel's build graph.                                                                                                                                                                                                                                                                      |
| `dart installed`     | `bazel run @rules_dart//dart -- installed`                                                      | Uncached pass-through; lists host pub-cache executables rather than Bazel targets.                                                                                                                                                                                                                                                                                                |
| `dart uninstall`     | `bazel run @rules_dart//dart -- uninstall <pkg>`                                                | Uncached pass-through; modifies the host pub cache only.                                                                                                                                                                                                                                                                                                                          |
| `dart build`         | `bazel build //:app` (`dart_binary` with `dart_code_asset` / `dart_link_hook`)                  | Build hooks (`hook/build.dart`) and link hooks (`hook/link.dart`) run inside Bazel actions ([`docs/pub.md`](pub.md#build-hooks)); there is no `dart build` subcommand wrapper.                                                                                                                                                                                                    |
| `dart compile`       | `bazel build //:app` (`dart_binary`, `dart_js_binary`, `dart_wasm_binary`)                      | `compile_mode` selects `exe`, `aot-snapshot`, `jit-snapshot`, `kernel`, or `auto` (default `"exe"` for `dart_binary`; `"auto"` builds linked `.dill` in `fastbuild`/`dbg` and `exe` in `opt`). `exe` and `aot-snapshot` cross-compile to Linux targets via `--platforms` (`split_debug_info = True` writes `<name>.debug`); `jit-snapshot` is host-only; `kernel` is VM bytecode. |
| `dart create`        | `bazel run @rules_dart//dart -- create <dir>`                                                   | Uncached pass-through; creates standard Dart files only — add `MODULE.bazel` and run `bazel run //:gazelle` to generate `BUILD.bazel` targets.                                                                                                                                                                                                                                    |
| `dart pub`           | `bazel run @rules_dart//dart -- pub <subcommand>`                                               | Uncached pass-through in the directory you run it from (or `--directory <pkg>`). Updates `pubspec.lock` for `pub.from_lock` to read; run `bazel run //:gazelle` afterward if packages changed. See [Publishing with `dart pub publish`](#publishing-with-dart-pub-publish).                                                                                                       |
| `dart run`           | `bazel run //:app [-- <args>]`                                                                  | Runs a Bazel-built `dart_binary` target (`compile_mode = "auto"` runs a linked `.dill` in `fastbuild`/`dbg` and a native executable in `opt`). You can also use `bazel run @rules_dart//dart -- run ...` as an uncached pass-through outside Bazel targets.                                                                                                                       |
| `dart test`          | `bazel test //...` (`dart_test`)                                                                | Runs hermetically on the host (`--test_filter=<regex>` filters cases; `bazel coverage --combined_report=lcov ...` collects LCOV). Filtering, sharding, and `package:test` tags require `package:test` as a direct dependency in `deps`.                                                                                                                                           |
| `dart analyze`       | `bazel test //...` (with `dart_analyze` aspect in `.bazelrc`)                                   | Analyzes each target's own hand-written sources against `dart_analysis_config`; generated files are staged so imports resolve but are never linted; custom analyzer plugins are unsupported. Pass-through `bazel run @rules_dart//dart -- analyze` is uncached and requires `.dart_tool/package_config.json` on disk.                                                             |
| `dart doc`           | `bazel run @rules_dart//dart -- doc`                                                            | Uncached pass-through; there is no `dart_doc` Bazel rule.                                                                                                                                                                                                                                                                                                                         |
| `dart fix --apply`   | `bazel run //:fix` (`dart_fix`)                                                                 | Rewrites only hand-written Bazel source files (never generated outputs) using the same staged `dart_analysis_config` as `dart_analyze`; pass `-- --dry-run` to preview changes without writing.                                                                                                                                                                                   |
| `dart format`        | `bazel test //...` (`+dart_format` check) and `bazel run //:format -- lib test` (`dart_format`) | Both the check and `dart_format` stage your declared `dart_analysis_config` (`formatter:` settings and `include: package:...`). Pass `--language-version=<major>.<minor>` to `dart_format` for packages below Dart 3.7. Uncached `@rules_dart//dart -- format` cannot resolve `include: package:...` without a package config on disk.                                            |
| `dart devtools`      | `bazel run @rules_dart//dart -- devtools`                                                       | Uncached pass-through; launches DevTools interactively on the host.                                                                                                                                                                                                                                                                                                               |
| `dart info`          | `bazel run @rules_dart//dart -- info`                                                           | Uncached pass-through; inspects the host environment and pub cache rather than Bazel's toolchain configuration.                                                                                                                                                                                                                                                                   |

## Publishing with `dart pub publish`

Use the SDK pass-through from the package directory to preview a package upload:

```sh
bazel run @rules_dart//dart -- pub publish --dry-run
```

`dart pub publish` packages and uploads **the files on disk** (including workspace files such as `BUILD.bazel` and `MODULE.bazel` unless excluded in `.pubignore`), **not** the build outputs Bazel wrote under `bazel-bin/`. Before publishing:

1. Run `bazel test //...` (and any `dart_build_runner` targets) first so compilation, analysis, formatting, and tests pass.
2. Commit any generated Dart files (for example `*.g.dart`) that consumers of the published package expect to exist on disk.
3. Run `bazel run @rules_dart//dart -- pub publish --dry-run` and check the listed archive files and warnings before publishing.

## For coding agents

Paste this block into `AGENTS.md` or `CLAUDE.md` (for Flutter projects, use the Flutter block in [`rules_flutter`'s `docs/cli-parity.md`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/cli-parity.md#for-coding-agents)):

```markdown
- Test, analyze, and check formatting with `bazel test //...` (do not run `dart test` or `dart analyze`).
- Add or update dependencies with `bazel run @rules_dart//dart -- pub add <pkg>` (or `get` / `upgrade`).
- Run `bazel run //:gazelle` after changing imports, Dart files, or `pubspec.yaml` dependencies.
- Build and run executables with `bazel build //...` and `bazel run //:app [-- <args>]`.
- Fix or format sources with `bazel run //:fix` and `bazel run //:format -- lib test`.
- Never hand-edit generated outputs (`*.g.dart`, `bazel-*`); re-run `bazel build` / `bazel test` instead.
- If publishing to pub.dev, run `bazel test //...` first and commit any generated files users need; `bazel run @rules_dart//dart -- pub publish --dry-run` checks the files on disk.
```
