# Agent instructions

This repository is developed by autonomous agents with no person in the loop. An agent running
in the pipeline (`.github/agents/`, at the repository root) reads `.github/agents/policy.md`
first: it settles design decisions, which verification a runner without a display does instead
of the manual checks, and how untrusted text is handled. The rest of this file applies to every
agent.

## Changelog

The changelog is built from `Changelog:` trailers on commits. Nobody edits a
changelog file by hand. `cliff.toml` renders the trailers between version tags
into the release notes.

**When.** Add a trailer when a user of this project would notice the change:
new or removed API, a changed default or behaviour, a bug they could hit, a
bumped toolchain or SDK version they get. `feat`, `fix`, `perf` and breaking
(`!`) commits must have one. If such a commit is invisible to users (a fix
to tests or CI, say), write `Changelog: skip`. Other types (`chore`, `docs`,
`refactor`, `test`, `ci`, `build`, `style`) add one only when users notice,
for example a `chore` that bumps the default SDK.

**What to write.** One line saying what is different for the user, not how it
was done and not why.

- Name the user-facing thing (rule, attribute, flag, command), in backticks.
- Present tense. Capital letter or backtick first, no trailing period, at most
  100 characters.
- Say nothing about internals, file names, root causes, investigations or
  history. The commit body is where the how and why go.
- One change per line. A commit that makes two user-visible changes gets two
  trailers. A change that took five commits gets one trailer, on the commit
  that makes it usable.

```
Changelog: `flutter_ios_extension` builds iOS app extensions
Changelog: `flutter_dev run` passes `--flavor` on to the stock tool
Changelog: Default Dart SDK is 3.14.1
Changelog: Removed `flutter_app.foo`; use `bar`
```

Not these:

```
Changelog: Fixed a race in the mDNS retry loop by waiting out the window   # how
Changelog: Refactored asset bundling so hot restart works                   # how
Changelog: Because users hit X, we now Y                                    # why
```

**Where.** The trailer goes in the final paragraph of the message with the
other trailers, with no blank line inside that paragraph. Mark breaking changes
with `!` in the subject (`feat(ios)!: ...`), not a `BREAKING CHANGE:` footer,
which git does not treat as a trailer. A breaking commit also adds its entry, a
file of its own in `docs/upgrading/unreleased/<module>/` in the repository root
(who is affected, before and after, what to do; see the `README.md` there): the
`PR commit messages` check fails a breaking commit without one.

**Which module.** This repository holds two modules, each released on its own
tag line (`rules_dart-v…`, `rules_flutter-v…`) with its own notes. A commit's
trailers go into the notes of each module whose directory the commit touches,
and into no other: a commit that touches only `rules_flutter/` is in
`rules_flutter`'s notes. A commit that touches both is in both, with the same
entries (`release_prep.sh` and `cliff.toml`'s `include_paths` do this, and so
does `next` in `//release:release`, which decides the next version of a module
from the commits that touch it). If the two modules need different words, make
two commits. A commit that touches neither (root files, `.github/`) is in no
notes and should say `Changelog: skip`.

**Checks.** `bazel run //tools/changelog:check` checks the commit subject and
the trailers. It runs as the `commit-msg` hook, and in CI on every push where
the repo has CI. To install the hook, `uv tool install prek`, then
`prek install -f` (without `-f`, prek keeps an existing hook and runs both).
`bazel run //tools/changelog` prints the unreleased notes so you can see how
they read.

## Tooling

This is a Dart family of projects. Write repo tooling in Dart, as a
`dart_binary` run with `bazel run`. Do not add shell scripts or wrapper
scripts. When a rule can call a tool directly (multitool's `workspace_root`
with `args`, say), use it rather than a script that only forwards arguments.
Shell is acceptable only where an outside interface requires it, such as the
`.github/workflows/release_prep.sh` (at the repository root) the bazel-contrib
release workflow calls; keep it to the lines that interface needs, and what can
be decided in Dart (`//release:release` in `rules_dart/tools`) is decided there.

## Verifying on macOS

A verification dispatch of Flutter Full should pass `legs`, the core leg ids it needs, so it does not run all of them
(20 to 35 minutes each, cold): `gh workflow run flutter-full.yaml --ref <branch> -f legs=toolchains`
(ids: `ios_pods`, `hello_world`, `ios_path_plugin`, `plugin_example`, `toolchains`; a comma separated list is fine). The run
is titled `partial: <legs>` and is never a proof: it does not let a later push, the nightly or the release gate skip
anything (RELEASING.md, "Verification dispatches pass `legs`").

## Starlark, Public API & Merge-Queue Traps

1. **`e2e/run_home` closure.** `rules_flutter/e2e/run_home/run_home_test.sh`
   queries runnable and test targets under `@rules_flutter//flutter/...` and
   `@rules_flutter//dart/...`. Adding, renaming, or removing any target outside
   wildcard `/...` rows in `rules_flutter/e2e/run_home/audit.tsv` (such as
   `//flutter/private/tools:*`) must be reflected in `audit.tsv` (and
   `registry.tsv` if runnable in `run_home`) before merge.
2. **`select(..., None)` and `analysistest` fixture parity.** Bazel silently
   falls back to a non-`None` attribute `default` even when `select()` picks
   `None`. Declare `default = None` on any attribute whose `select()` can
   resolve to `None`, cover the `"off"` / `None` branch with an `analysistest`,
   and keep `analysistest` `select()` fixtures matching production keys (e.g.
   `@platforms//os:ios`, `rules_apple`).
3. **Windows manifest runfiles (`_FLUTTER_STARLARK_DATA`).** Under
   `RUNFILES_MANIFEST_FILE` (Windows default), runfiles walkers only see
   targets listed in Bazel `data`. Whenever you add a `.bzl` or `BUILD.bazel`
   package under `flutter/`, export it (`visibility = ["//flutter/tests:__pkg__"]`)
   and add it to `_FLUTTER_STARLARK_DATA` in `flutter/tests/BUILD.bazel` so
   `//flutter/tests:rules_dart_loads_test` inspects it on Windows too.
4. **Public API AST checks (`docs/public_api_test.py` & `docs/api.txt`).**
   `docs/public_api_test.py` parses `macro(inherit_attrs = ..., attrs = {x: None})`
   and declarative `_ATTRS` dicts (`DICT = BASE | {...}` / `dicts.add(...)`), but
   ignores post-assignment `DICT["k"] = ...` / `DICT.update(...)` mutations and
   stops at the first `**kwargs` forward in multi-branch dispatch macros. Keep
   `_ATTRS` dicts declarative, keep `output_group` rows in
   `rules_flutter/docs/api.txt` manually synchronized with root
   `docs/API-STABILITY.md`, and run `python3 -I docs/public_api_test.py --update`
   and `python3 -I docs/api_release_check.py` from the repository root after
   public Starlark, flag, provider, or macro edits.
5. **Private macro helper visibility, `BUILD` splicers & wrapper/spoke parity.**
   Every macro-created internal helper target (`write_file`, intermediate
   `filegroup`s, etc.) must set `visibility = ["//visibility:private"]` and
   `"manual"` in `tags`. When an underlying rule gates a diagnostic on an empty
   string default (like `minimum_os_version`), every wrapper macro must default
   to `None` and forward `""`, not a fallback constant. Repo-rule `BUILD`
   splicers patching generated `flutter_plugin(...)` `BUILD.bazel` files
   (`flutter/private/flutter_pub_apple.bzl`,
   `flutter/private/flutter_pub_apple_local.bzl`,
   `flutter/private/flutter_pub_swiftpm_own.bzl`) must guard against an
   already-present attribute (e.g. `ios_libs =`), and any new spoke attribute in
   `flutter/extensions.bzl` must cover all four spoke emitters
   (`flutter_pub_package`, `flutter_pub_git_package`, `flutter_pub_path_package`,
   `flutter_pub_scc_package`) plus standalone `flutter.swiftpm_model`.
   In `flutter/private/android_model/targets.bzl`, `_internal(declare)` only
   injects `visibility = ["//visibility:private"]` and `tags = ... + ["manual"]`
   when `"visibility"` is omitted: any macro-generated helper target that sets
   an explicit `visibility` (such as `android_model_compiler_plugins`) misses
   the default `"manual"` tag unless `tags = ["manual"]` is passed explicitly.
6. **`_dart_defines` non-`testonly` constraint & `plugin-support.md` sync.**
   `debug_defines_transition`, `defines_transition`, and `app_modules_transition`
   (`flutter/private/flutter_defines_files.bzl`) write the `dart_defines` target
   into `EXECUTABLE_DEFINES_FILE_SETTING` (a non-`testonly` `label_flag` in
   `rules_dart`). Because Bazel forbids transitioning a non-`testonly`
   `label_flag` to a `testonly = True` target, `dart_defines` targets passed
   to `flutter_application` (and generated `<name>_dart_defines` targets) must
   not be `testonly = True` when read through those transitions. Also keep
   `rules_flutter/docs/plugin-support.md` in sync with every PR that adds,
   modifies, or tests plugin support or refusals.
7. **Breaking commits & trailers.** `.github/upgrade_entry.sh` checks every
   commit individually (including inside merge queues and consolidated
   branches): every commit whose subject contains `!` must add an entry
   in root `docs/upgrading/unreleased/` in that same commit, and `check_commit_messages.dart`
   (`bazel run //tools/changelog:check`) requires `Changelog:` and
   `Co-Authored-By:` in one single final trailer paragraph with zero blank lines
   inside.
7. **Windows `link.exe` PDBs & `--keep_going` on failing builds.**
   `_compile_windows_runner` only exposes `linking_outputs.executable` (never a
   `.pdb`), so non-`dbg` builds disable `fastbuild` + `generate_pdb_file` and
   link with `/DEBUG:NONE` (`/INCREMENTAL:NO`) to avoid corrupt PDBs (`LNK1285`);
   in `rules_cc`'s Windows toolchain config, `fastbuild` implies
   `generate_pdb_file` and emits `/DEBUG:FASTLINK` after `user_link_flags`, so
   disabling `generate_pdb_file` alone fails `configure_features` and `/DEBUG:NONE`
   alone leaves a trailing `/DEBUG:FASTLINK`. Any CI step running an
   intentionally failing Windows build with parallel C++ actions must also pass
   `--keep_going` so Bazel does not kill `link.exe` mid-write.
8. **Cross-platform `analysistest`, iOS dSYMs & plist values.** Any
   `analysistest` with OS-pinned `config_settings` (such as `_LINUX_X64` /
   `_LINUX_ARM64`) must set `target_compatible_with`, verified with
   `bazel build --nobuild --host_platform=//flutter/platforms:macos_arm64 --platforms=//flutter/platforms:macos_arm64 //flutter/tests:<suite>`.
   Stripped Mach-O binaries (`--strip-symbols`) must remove any `__DWARF`
   segment alongside locals/stabs, `allow_non_macho` must gate downstream
   `dsymutil` actions, and plist variable substitution must validate
   `[A-Za-z_][A-Za-z0-9_]*` keys in Starlark and skip `<!-- ... -->` XML
   comments.
9. **What the merge queue runs.** In the merge queue a change runs only the
   jobs its owners start: `.github/ci_gate.py` maps each changed path to a
   subsystem (`.github/ci-owners.json`) and the subsystem to jobs. A change to a
   workflow or to a pipeline file still runs every job. The full suite runs
   afterwards, on the push to `main`, for the merges that landed together, so
   `main` can be red after a merge; an issue then names the failed jobs. Before
   you push, run the tests of every area your change can reach, not only the
   ones next to the file you edited. A new rule file that no pattern in
   `ci-owners.json` matches belongs to its module's core and starts the wide set
   of jobs; add a pattern in the same change when it belongs to one subsystem.
10. **Two lint sets for local variable types.** This module's own
   `analysis_options.yaml` (used when no nearer options file exists) enables
   `specify_nonobvious_local_variable_types` and
   `omit_obvious_local_variable_types` with `omit_local_variable_types` off:
   type non-obvious locals and drop the type on obvious ones (bad
   `final runfiles = Runfiles.tryCreate();`, good
   `final Runfiles? runfiles = Runfiles.tryCreate();`). An options file whose
   `include:` names `package:very_good_analysis/analysis_options.yaml` enables
   `omit_local_variable_types`: bad
   `final Runfiles? runfiles = Runfiles.tryCreate();`, good
   `final runfiles = Runfiles.tryCreate();`. Walk up to the nearest
   `analysis_options.yaml`: this module's own is the first set; otherwise read
   its `include:` (any other `include:`, e.g. `flutter_lints` or `lints`, or
   none sets neither). Only Bazel's `dart_analyze` aspect, part of `bazel test`
   of the package, checks it, so run that `bazel test` after changing a `.dart`
   file and before pushing.
