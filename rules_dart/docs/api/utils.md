# `@rules_dart//dart:utils.bzl`

[API reference](README.md)

Public utility functions for Dart rules.

Provides helpers for package resolution, source collection, library root
derivation, `package_config.json` generation, and `DartInfo` / `DartAnalyzableInfo`
construction.

## Contents

- [`dart_kernel_module_aspect`](#dart_kernel_module_aspect)
- [`dart_test_kernel`](#dart_test_kernel)
- [`dart_test_package`](#dart_test_package)
- [`dart_test_runner_binary`](#dart_test_runner_binary)
- [`dart_test_runner_main`](#dart_test_runner_main)
- [`dart_test_runner_snapshot`](#dart_test_runner_snapshot)
- [`DartDefinesInfo`](#dartdefinesinfo)
- [`DartKernelInfo`](#dartkernelinfo)
- [`add_library_digest_args`](#add_library_digest_args)
- [`add_module_source_args`](#add_module_source_args)
- [`add_package_records`](#add_package_records)
- [`canonical_dart_defines`](#canonical_dart_defines)
- [`collect_native_assets`](#collect_native_assets)
- [`collect_packages`](#collect_packages)
- [`collect_transitive_resources`](#collect_transitive_resources)
- [`collect_transitive_srcs`](#collect_transitive_srcs)
- [`colocate_entrypoint`](#colocate_entrypoint)
- [`colocate_packages`](#colocate_packages)
- [`dart_analyzable_info`](#dart_analyzable_info)
- [`dart_analyzable_info_with_package`](#dart_analyzable_info_with_package)
- [`dart_info`](#dart_info)
- [`dart_info_multi`](#dart_info_multi)
- [`dart_info_no_package`](#dart_info_no_package)
- [`dart_link_hook_actions`](#dart_link_hook_actions)
- [`dart_package_identity`](#dart_package_identity)
- [`declare_hooks`](#declare_hooks)
- [`declare_library_digests`](#declare_library_digests)
- [`dep_kernels_or_none`](#dep_kernels_or_none)
- [`dep_library_digests`](#dep_library_digests)
- [`derive_lib_root`](#derive_lib_root)
- [`derive_package_name`](#derive_package_name)
- [`duplicated_source`](#duplicated_source)
- [`duplicated_source_message`](#duplicated_source_message)
- [`duplicated_source_owners`](#duplicated_source_owners)
- [`entry_point_library`](#entry_point_library)
- [`entry_source_uri`](#entry_source_uri)
- [`entry_sources`](#entry_sources)
- [`entry_sources_from_library`](#entry_sources_from_library)
- [`executable_dart_defines`](#executable_dart_defines)
- [`executable_defines_settings`](#executable_defines_settings)
- [`find_kernel_module_tools`](#find_kernel_module_tools)
- [`first_per_package`](#first_per_package)
- [`generate_package_config`](#generate_package_config)
- [`generate_package_config_content`](#generate_package_config_content)
- [`generate_stable_package_config`](#generate_stable_package_config)
- [`global_dart_defines`](#global_dart_defines)
- [`has_cross_pkg_cycle`](#has_cross_pkg_cycle)
- [`hook_errors`](#hook_errors)
- [`hook_target`](#hook_target)
- [`kernel_compile_settings`](#kernel_compile_settings)
- [`kernel_keep_args`](#kernel_keep_args)
- [`kernel_link_action`](#kernel_link_action)
- [`kernel_mnemonic`](#kernel_mnemonic)
- [`kernel_module_action`](#kernel_module_action)
- [`kernel_module_inputs`](#kernel_module_inputs)
- [`kernel_module_options`](#kernel_module_options)
- [`kernel_module_outputs`](#kernel_module_outputs)
- [`kernel_package_config`](#kernel_package_config)
- [`kernel_packages_consistent`](#kernel_packages_consistent)
- [`kernel_tools_for`](#kernel_tools_for)
- [`kernel_uri`](#kernel_uri)
- [`library_kernel_info`](#library_kernel_info)
- [`library_kernel_options`](#library_kernel_options)
- [`library_kernel_sources`](#library_kernel_sources)
- [`library_module_source`](#library_module_source)
- [`library_source_uri`](#library_source_uri)
- [`link_hook_runner_attr`](#link_hook_runner_attr)
- [`modular_executable_kernel`](#modular_executable_kernel)
- [`modular_executable_tools`](#modular_executable_tools)
- [`multi_root_uri`](#multi_root_uri)
- [`native_assets_manifest`](#native_assets_manifest)
- [`no_kernel_module`](#no_kernel_module)
- [`owned_package_records`](#owned_package_records)
- [`package_of_source`](#package_of_source)
- [`parse_data_asset_ids`](#parse_data_asset_ids)
- [`pinned_download`](#pinned_download)
- [`pinned_download_and_extract`](#pinned_download_and_extract)
- [`register_hook_actions`](#register_hook_actions)
- [`runfiles_path`](#runfiles_path)
- [`shared_source_scan_needed`](#shared_source_scan_needed)
- [`stable_entry_path`](#stable_entry_path)
- [`stable_path`](#stable_path)

## `dart_kernel_module_aspect`

*Aspect*

```starlark
load("@rules_dart//dart:utils.bzl", "dart_kernel_module_aspect")
```

Compiles each `dart_library` in a modular executable's or test's closure to a `.kmod` directory.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `compile_mode` | `STRING` | No | `"kernel"` | The originating executable's `compile_mode` (`kernel` for `dart_test`). Defaults to `kernel`. |
| `link_modules` | `BOOLEAN` | No | `True` | The `dart_binary`'s `link_modules`; `True` only because Bazel refuses a `False` default for a parameter the rule lacks. |
| `modular_kernel` | `BOOLEAN` | No | `True` | Whether the originating executable compiles modularly against dependency `.kmod` outputs. Defaults to `True`. |

## `dart_test_kernel`

*Rule*

```starlark
load("@rules_dart//dart:utils.bzl", "dart_test_kernel")
```

Compiles a test to the kernel that `dart_test` runs under the `package:test` runner, without a runner of its own. `dart_test_runner_snapshot` trains the runner on one of these.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `main` | `LABEL` | Yes | — | The Dart test file to run. Must contain a top-level `main()` function. |
| `code_assets` | `LABEL_LIST` | No | `[]` | `dart_code_asset` targets the test's `@Native` FFI bindings resolve against, besides the code assets its `deps` bring (their packages' build hooks, and their own `code_assets`). The test's kernel embeds the mapping, and the libraries ship in runfiles. |
| `code_assets_from_deps` | `BOOLEAN` | No | `True` | Whether to take the native code assets of `deps`: the outputs of their packages' build hooks, and their `code_assets`. Defaults to `True`. Leave this on for a test that runs the native packages it depends on. Turn it off for a pure-Dart `dart_test` that imports packages for their Dart API (such as `package:drift` with a mock or custom executor) without loading their native libraries at runtime: no build hook then runs. |
| `defines` | `STRING_LIST` | No | `[]` | Dart environment declarations (`key=value`). Each entry becomes a `-Dkey=value` flag on the build-time compile, so `String.fromEnvironment` resolves to it. Set these here rather than at run time: the test's `main` is compiled to a kernel during the build, and environment declarations are resolved by the front end at that point — the VM cannot supply them later. |
| `deps` | `LABEL_LIST` | No | `[]` | `dart_library` targets this test depends on, compiled with the test's `defines` as for `dart_test`. |
| `kind` | `STRING` | No | `"runner"` | Experimental. What the kernel is for: `runner` (default), a whole program for the `package:test` runner; `suite`, a test the suite host loads, linked against the shared base kernel of `package:test`; `suite_host`, the suite host itself, a program that holds that base kernel. |
| `language_version` | `STRING` | No | `""` | Dart language version of the package this executable is part of, in `<major>.<minor>` form. Emitted as the package's `languageVersion` in the generated `package_config.json`, so the entrypoint compiles, analyzes and is format-checked at it. For an executable whose Bazel package has no `dart_library` to state it. Must equal the version a `dart_library` of the same package states. Set this or `package`, not both. |
| `package` | `LABEL` | No | `None` | A `dart_package_metadata` declaring this Dart package's `package_name` and `language_version`. Mutually exclusive with the inline `package_name` / `language_version` attributes: set `package` to state those facts once for every rule building this package, or set them inline, but never both. Referencing a target is what lets rules in *different* BUILD files share one declaration, which a macro cannot do. |
| `package_name` | `STRING` | No | `""` | The Dart package this executable is part of. Optional: set it (or `language_version`, or `package`) only to make this target a member of a package rooted at its Bazel package directory, as a `dart_library` there would be; left unset, the target contributes no package and its entrypoint takes the version of the package whose root contains it. Defaults to the last component of the Bazel package path when only `language_version` is set. Must agree with every package in `deps` that shares its name or root. Set this or `package`, not both. |
| `srcs` | `LABEL_LIST` | No | `[]` | Additional Dart source files that are part of this test's package but not reachable via `deps`. |

## `dart_test_package`

*Rule*

```starlark
load("@rules_dart//dart:utils.bzl", "dart_test_package")
```

`package:test` as a dependency, carrying the runner built from it.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `library` | `LABEL` | Yes | — | The `package:test` `dart_library`. |
| `runner` | `LABEL` | Yes | — | A kernel-mode `dart_binary` built from `library`. |
| `snapshot` | `LABEL` | No | `None` | A `dart_test_runner_snapshot` of `runner`. Its snapshot runs in place of the kernel when one was built. |
| `suite_host` | `LABEL` | No | `None` | Experimental. The `dart_test_suite_host` tests start from, or None when `//dart:test_suite_host=false`. |

## `dart_test_runner_binary`

*Executable rule*

```starlark
load("@rules_dart//dart:utils.bzl", "dart_test_runner_binary")
```

A `package:test` runner: `dart_binary` (same attributes). Kept for compatibility after `//dart:test_module_aspect` was removed.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `main` | `LABEL` | Yes | — | The runner's entrypoint: a `dart_test_runner_main`, or a file with a top-level `main()` that runs `package:test`. |
| `code_assets` | `LABEL_LIST` | No | `[]` | `dart_code_asset` targets the binary's `@Native` FFI bindings resolve against, besides the code assets its `deps` bring (their packages' build hooks, and their own `code_assets`). The program embeds the mapping, and the libraries ship in runfiles, in one directory resolved relative to the executable. |
| `code_assets_from_deps` | `BOOLEAN` | No | `True` | Whether to take the native code assets of `deps`: the outputs of their packages' build hooks, and their `code_assets`. Defaults to `True`. Leave this on for a program that runs the packages it depends on. Turn it off for a `dart_binary` used purely as a *build tool* — a code generator, a linter — which imports pub packages for their Dart API but never loads their native libraries: no build hook then runs for it (`drift_dev` depends on `package:sqlite3`, but generating code never calls into libsqlite3). The rule set's own tools set it to `False`. |
| `compile_mode` | `STRING` | No | `"exe"` | The `dart compile` mode. Determines the output format: - `exe` (default): Self-contained native machine code. No Dart SDK needed at runtime. Best for deployment. - `aot-snapshot`: AOT-compiled snapshot. Requires `dartaotruntime` to execute. Smaller than `exe`. - `kernel`: Dart kernel binary (`.dill`). Requires `dart` to execute. Fastest compilation, useful for development. Compiles as kernel modules linked into one kernel: the entry module against the dependency `.koutline` outlines, then the link. `defines` and the `-D` entries of `dart_compile_flags` are the environment every module of the closure compiles with; code assets ride the entry module's native-assets mapping. A shape the modules cannot take (any other `dart_compile_flags` entry, a dependency with no module, a package at two roots, a source in two targets) fails at analysis, naming the target and the reason. `modular_kernel = False` compiles the whole program with `gen_kernel` instead: only the rule set's own tools do, because the link tool cannot link itself. - `auto`: `kernel` when the `--@rules_dart//dart:auto_binary_mode` setting is `kernel` and the Bazel compilation mode (`-c`) is not `opt`, otherwise `exe`. The setting defaults to `kernel`, so an `auto` binary is a linked kernel behind a native launcher (always: `launcher` is implied) in `fastbuild` and `dbg`, with the fast edit loop of the `kernel` mode, and a native executable in `opt`. A build that wants the native executable everywhere sets `--@rules_dart//dart:auto_binary_mode=exe` (for example in `.bazelrc`), and one target sets `compile_mode = "exe"`. The binary's mode is the resolved one everywhere: the output name, `DartCompileInfo.compile_mode`, `launcher`, and the `kernel` mode's analysis-time refusals apply to an `auto` binary that resolves to `kernel`; the `exe` mode's `split_debug_info` and `link_modules` apply to one that resolves to `exe`. Do not use it for a binary another rule runs by its `.dill` or native executable name (the resolved mode changes the output). - `jit-snapshot`: JIT snapshot with trained profile data. Requires `dart` to execute. Fastest startup after warmup. The program is trained once, with no arguments, at the keyed absolute path for its output (`/tmp/rules_dart_jit-<key>`, where `<key>` is 16 lowercase hex characters of a deterministic digest of the output's root-relative path) used as its working directory and with no `--packages` value, so the snapshot is byte-identical across builds. The snapshot is reproducible only if that training run is deterministic: a program that reads the clock, random numbers, or files outside the build gives a different snapshot each build (see `app_jit_snapshot.dart`). The training runs from a copy of the SDK's `dart`, so the snapshot does not depend on where the SDK is installed or where the build runs. A training waits for the keyed lock up to `--@rules_dart//dart:jit_snapshot_lock_timeout` seconds (default 300), printing the holder's PID while it waits; when the keyed training path is blocked by an entry another user owns, or the lock stays held past the deadline, the action fails and names the entry rather than training elsewhere under the same action key; `--@rules_dart//dart:jit_snapshot_fallback=true` allows the non-reproducible private-scratch fallback instead. A fallback-trained snapshot stays cached under the same action key (in the local action cache and the output tree) until `bazel clean`, so a build after the host is fixed keeps the fallback bytes. With the flag on, both snapshot actions carry `no-cache`, so they are never uploaded to or served from a disk or remote cache. `exe`, `aot-snapshot` and `jit-snapshot` compile from sources with `link_modules = False`: the whole-program front end reads every transitive `.dart` file, then `dart compile` runs (or the JIT snapshot training), whatever `modular_kernel` says. Per-library modules are compiled against the JIT platform, so the source path keeps the AOT answers to `dart.library.*` for `exe` and `aot-snapshot`; `jit-snapshot` trains on the JIT VM, where the answers match. By default (`link_modules = True`; `link_modules = False`, or `--@rules_dart//dart:link_modules=false` for every binary, compiles from sources) `exe` and `aot-snapshot` take the per-library kernel modules joined into one kernel instead, when the target is eligible for modular compilation (the `kernel` mode's rules, plus `dart.vm.product` true and not the `dbg` compilation mode): a body edit in one library recompiles that module only, then the whole-program steps (tree shaking, `gen_snapshot`) run over the joined kernel and no `.dart` source is an input of them. An ineligible target takes the source path silently. `jit-snapshot` takes the linked path too when eligible, with its `deps` compiled at `dart.vm.product` false (the test configuration), and trains the app-JIT snapshot directly on the linked kernel; it stays on sources on Windows and in `dbg`. A linking `exe` or `aot-snapshot` binary also runs a validation that refuses a closure using `dart:mirrors` or `dart.library.mirrors` (see `link_modules`). |
| `dart_compile_flags` | `STRING_LIST` | No | `[]` | Extra compiler flags, appended after the compilation-mode defaults so they can override them (e.g., `--extra-gen-snapshot-options=--optimization_level=3`). Each flag goes to the stage that consumes it. A source entrypoint is first compiled to a kernel by `gen_kernel`, the Dart front end, and then by `dart compile`. The front end takes these flags, so they go to `gen_kernel`: - `--enable-experiment=<name>`, or `--enable-experiment <name>` - `-D<KEY=VALUE>`, `--define=<KEY=VALUE>`, or `-D <KEY=VALUE>`, `--define <KEY=VALUE>` - `--enable-asserts` Every other flag goes to `dart compile`. In the `kernel` mode a `-D` entry is a define of the closure's modules, and any other entry fails the build: a module compile takes no other front-end flag (set `modular_kernel = False` to pass them to `gen_kernel`). For a pre-built kernel, all flags go to `dart compile`. The `jit-snapshot` mode takes no `dart compile` flags, so any other flag there is an error. A comma-containing `-D`/`--define` value takes the same comma-safe path as `defines`: the compile runs the toolchain's patched `gen_kernel` snapshot. |
| `data` | `LABEL_LIST` | No | `[]` | Additional files needed at runtime. These are added to runfiles so they can be found via the runfiles tree when using `bazel run`. |
| `defines` | `STRING_LIST` | No | `[]` | Dart environment declarations (`key=value`) of the runner, as on `dart_binary`: each becomes a `-Dkey=value` flag. |
| `deps` | `LABEL_LIST` | No | `[]` | `dart_library` targets the runner depends on (`package:test`), as for `dart_binary`. |
| `language_version` | `STRING` | No | `""` | Dart language version of the package this executable is part of, in `<major>.<minor>` form. Emitted as the package's `languageVersion` in the generated `package_config.json`, so the entrypoint compiles, analyzes and is format-checked at it. For an executable whose Bazel package has no `dart_library` to state it. Must equal the version a `dart_library` of the same package states. Set this or `package`, not both. |
| `launcher` | `BOOLEAN` | No | `False` | Whether `compile_mode = "kernel"` (an `auto` binary that resolves to `kernel` always does) also emits a native launcher executable as `DefaultInfo.executable` so the target can be invoked directly with `bazel run` or `ctx.executable`, while `DartCompileInfo.executable` continues to carry the compiled `.dill` kernel for rules that run it on their own VM. |
| `link_modules` | `BOOLEAN` | No | `True` | Whether `compile_mode` `exe`, `aot-snapshot` and `jit-snapshot` link per-library kernel modules instead of compiling from sources. On by default; `--@rules_dart//dart:link_modules=false` turns it off for every binary. On, an eligible `exe` or `aot-snapshot` target (the rules of `modular_kernel`: no `dart_compile_flags` or `code_assets`, no package split, not the `dbg` compilation mode, `dart.vm.product` true) compiles each library to a module, links them, and runs the whole-program steps over the linked kernel with no `.dart` source as an input: a body edit recompiles one module. An ineligible target silently takes the source path, as `kernel` mode does. A `jit-snapshot` target links the modules compiled at `dart.vm.product` false (its `deps` edge transitions them) and trains the snapshot on the linked kernel, unless it is built on Windows, the compilation mode adds flags, or the target is otherwise ineligible. Modules compile against the JIT platform and a module compile has no AOT target at SDK 3.13.5. Of every `dart.library.*` key, only `dart.library.mirrors` differs (true on the JIT VM, false in AOT), so a linked `exe` or `aot-snapshot` binary would answer it wrongly. Building a linking `exe` or `aot-snapshot` target therefore runs one validation action over every `.dart` file of the dependency closure, other repositories' packages included. It fails with one `<path>:<line>: <what>` line per `import` or `export` of `dart:mirrors`, per `dart.library.mirrors` key of an `if (...)` configuration, and per `bool.fromEnvironment` call naming it; comments are skipped. A name built at run time is out of reach. Set `link_modules = False` on the target to compile such a closure from sources. `jit-snapshot` runs on the JIT VM, so its modules match the source path and it runs no validation. |
| `modular_kernel` | `BOOLEAN` | No | `True` | Internal. Whether `compile_mode = "kernel"` compiles as kernel modules linked into one kernel (`exe`, `aot-snapshot` and `jit-snapshot` compile from sources unless `link_modules = True` opts them in, see `compile_mode`). `True` by default; a shape the modules cannot take then fails the build, naming the reason. `False` compiles the whole program from sources with `gen_kernel`: only the rule set's own tools do, because the link tool cannot link itself. |
| `package` | `LABEL` | No | `None` | A `dart_package_metadata` declaring this Dart package's `package_name` and `language_version`. Mutually exclusive with the inline `package_name` / `language_version` attributes: set `package` to state those facts once for every rule building this package, or set them inline, but never both. Referencing a target is what lets rules in *different* BUILD files share one declaration, which a macro cannot do. |
| `package_name` | `STRING` | No | `""` | The Dart package this executable is part of. Optional: set it (or `language_version`, or `package`) only to make this target a member of a package rooted at its Bazel package directory, as a `dart_library` there would be; left unset, the target contributes no package and its entrypoint takes the version of the package whose root contains it. Defaults to the last component of the Bazel package path when only `language_version` is set. Must agree with every package in `deps` that shares its name or root. Set this or `package`, not both. |
| `record_use` | `BOOLEAN` | No | `False` | Record the uses of `@RecordUse` definitions (`package:meta`) as `<name>.recorded_uses.json`, provided as `DartRecordedUsesInfo` for `dart_link_hook`. In the `exe` and `aot-snapshot` modes the compiler records them as it tree-shakes. The `kernel` and `jit-snapshot` modes do not tree-shake, so nothing is recorded and the file is the empty JSON object `{}` (`kind = "empty"`). |
| `snapshot_launcher` | `BOOLEAN` | No | `True` | Whether `aot-snapshot` and `jit-snapshot` also emit a run launcher as `DefaultInfo.executable`. On by default. Turn it off only for a build-time tool that executes its raw snapshot directly through `dartaotruntime` or `dart` (for example rules_dart's own `kernel_link` worker), where the raw file must stay the executable. |
| `split_debug_info` | `BOOLEAN` | No | `False` | Whether to compile with `--save-debugging-info` and `--dwarf-stack-traces` and declare a separate DWARF symbols file. Only `compile_mode = "exe"` and `compile_mode = "aot-snapshot"` support it; setting it on `kernel` or `jit-snapshot` fails analysis naming `compile_mode`. The symbols file is `<name>.debug` and is exposed through the `debug_info` output group (and `DefaultInfo.files`). Off by default, so no extra file is produced. |
| `srcs` | `LABEL_LIST` | No | `[]` | Additional Dart source files that are part of this binary's package but not reachable via `deps`. |
| `use_compile_wrapper` | `BOOLEAN` | No | `True` | Whether the `exe`, `aot-snapshot`, `jit-snapshot` and `gen_kernel` actions run the prebuilt AOT snapshot of the compile wrapper. When off they run the wrapper from source. Only `//dart/private/tools:compile_wrapper`, the snapshot itself, turns it off, because it cannot be built by itself; it also skips the layering-check tool, itself compiled through the snapshot. |
| `vm_options` | `STRING_LIST` | No | `[]` | VM options passed before the kernel or snapshot when the binary is run, as `dart run` takes them (for example `--enable-asserts`, `--observe`, `--enable-vm-service=0`, `--serve-devtools` or `--pause-isolates-on-start`). The kernel launcher and the snapshot launchers pass them before the `.dill` or snapshot, and they live in the launcher's data rather than the compile, so changing one does not recompile the program. Each entry stays one argument, spaces included. Options from the repeatable `--@rules_dart//dart:vm_options` flag follow this list, and the space-separated `RULES_DART_VM_OPTIONS` environment variable adds more at run time. A `jit-snapshot` binary's assert mode is fixed at build time, so `--enable-asserts` at launch cannot change it. `compile_mode = "exe"` takes no `vm_options` (a service option fails with the no-VM-service message); `"aot-snapshot"` has no VM service, so a service option there fails analysis. A compiled `exe` reads `DART_VM_OPTIONS` itself; the rules' launchers read `RULES_DART_VM_OPTIONS`. |

## `dart_test_runner_main`

*Rule*

```starlark
load("@rules_dart//dart:utils.bzl", "dart_test_runner_main")
```

Writes the entrypoint the `package:test` runner is compiled from.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |

## `dart_test_runner_snapshot`

*Rule*

```starlark
load("@rules_dart//dart:utils.bzl", "dart_test_runner_snapshot")
```

Runs one training test under the `package:test` runner and keeps the app-JIT snapshot that run writes. Empty where exec and target SDKs differ, where the exec host is Windows, or where `--@rules_dart//dart:test_runner_snapshot=false` turns snapshots off. Fails where the keyed training path is blocked by another user's entry, or its lock stays held past `--@rules_dart//dart:jit_snapshot_lock_timeout` seconds, unless `--@rules_dart//dart:jit_snapshot_fallback=true` allows the fallback.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `runner` | `LABEL` | Yes | — | A kernel-mode `dart_binary` built from `library`, as `dart_test_package`'s `runner`. |
| `training` | `LABEL` | Yes | — | A `dart_test_kernel` of the test the runner is trained on. |

## `DartDefinesInfo`

*Provider*

```starlark
load("@rules_dart//dart:utils.bzl", "DartDefinesInfo")
```

A set of Dart environment declarations, written by an action as one `-DKEY=VALUE` line each.

### Fields

| Field | Description |
| --- | --- |
| `flagfile` | The File of `-DKEY=VALUE` lines, or None for no declarations. |

## `DartKernelInfo`

*Provider* — Re-exported from [`@rules_dart//dart:providers.bzl`](providers.md#dartkernelinfo).

## `add_library_digest_args`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "add_library_digest_args")

add_library_digest_args(args, dep_digests, library_digests)
```

Adds a module compile's library-digest flags to its request. Returns None.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `args` | Yes | — | The request `Args`. |
| `dep_digests` | Yes | — | The `dep_library_digests` of the compile's direct dependencies, whose files (`inputs`) are its inputs. Only for a compile that writes an unused-inputs list: the list names the digest of each library of theirs it did not use, and each name shard none of its lookups falls in. |
| `library_digests` | Yes | — | The `declare_library_digests` struct of the module's own digests, which are its outputs, or None. |

## `add_module_source_args`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "add_module_source_args")

add_module_source_args(args, sources, own_files)
```

Adds a module's sources to its compile request. Returns None.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `args` | Yes | — | The request `Args`. |
| `sources` | Yes | — | The `struct(uri, file)` sources (`dir` set for a source directory). |
| `own_files` | Yes | — | Whether to name each source file as the module's own (`--own-source-file`), which the unused-inputs list never names. |

## `add_package_records`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "add_package_records")

add_package_records(args, packages)
```

Adds a module's package records to its worker request. Returns None.

The module worker writes the module's `package_config.json` from these
arguments before it compiles, so no action of its own does. The records
reach the request as `--record` arguments over the transitive
depset, expanded at execution, so per-target analysis holds no list and
formats no JSON string no matter how large the closure grows. The bytes
match `kernel_package_config` for the same records.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `args` | Yes | — | The worker request `Args` to add to. |
| `packages` | Yes | — | A `(own_records, transitive)` pair: the library's own record list first, then its transitive record depset. The worker keeps the first of each package name, so the own records win exactly as in `first_per_package` over the flattened closure. |

## `canonical_dart_defines`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "canonical_dart_defines")

canonical_dart_defines(defines)
```

One entry per key, the last one written winning as with `-D`, sorted by key.

Sorting makes the configuration independent of the order the defines were
written in, so equal environments share every module.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `defines` | Yes | — | `KEY` or `KEY=VALUE` strings. |

### Returns

The sorted list.

## `collect_native_assets`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "collect_native_assets")

collect_native_assets(deps)
```

Merges `DartInfo.transitive_native_assets` across deps.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `deps` | Yes | — | List of targets providing `DartInfo`. |

### Returns

`depset[File]`: every transitive build hook output directory, and each
`dart_code_asset`'s `.assets.json` and library.

## `collect_packages`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "collect_packages")

collect_packages(deps)
```

Collect unique DartPackageInfo providers from transitive deps.

Flattens the merged transitive depset exactly once (package metadata is
inspected per-entry for dedup, so a flatten is unavoidable here — but it
is bounded by the package count, not the source-file count).

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `deps` | Yes | — | List of targets providing DartInfo. |

### Returns

List of unique DartPackageInfo providers in dependency order.

## `collect_transitive_resources`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "collect_transitive_resources")

collect_transitive_resources(deps)
```

Collect all transitive `resources` files from DartInfo deps.

The sibling of `collect_transitive_srcs`, for the non-Dart files a package
ships inside `lib/`. Kept a separate call rather than folded into that one
so every consumer has to say which of the two it means: staging a package
whole wants both, feeding the compiler wants only the sources.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `deps` | Yes | — | List of targets providing DartInfo. |

### Returns

Depset of Files from the transitive resource closure.

## `collect_transitive_srcs`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "collect_transitive_srcs")

collect_transitive_srcs(deps)
```

Collect all transitive source files from DartInfo deps.

Returns a depset so consumers can feed action inputs / runfiles without
flattening. Callers that genuinely inspect per-file paths (package
lookup, package_config root resolution) call `.to_list()` exactly
once at that point.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `deps` | Yes | — | List of targets providing DartInfo. |

### Returns

Depset of Files from the transitive source closure.

## `colocate_entrypoint`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "colocate_entrypoint")

colocate_entrypoint(ctx, main, own_srcs)
```

Assembles an entrypoint `main` with its own generated sibling sources.

For a caller that needs `main` and its siblings in one real directory. Not
used by rules_dart's executables: a generated sibling such as a mockito
`.mocks.dart` resolves beside `main` through the multi-root compile (see
`executable_inputs`).

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The rule context (must carry `COPY_TO_DIRECTORY_TOOLCHAINS`). |
| `main` | Yes | — | The entrypoint `.dart` File. |
| `own_srcs` | Yes | — | The rule's own `srcs` Files (not those from `deps`). |

### Returns

`(main_input, main_arg, extra_inputs)` — `main_input` is the File to add to
action inputs (the assembled directory when assembled, else `main`);
`main_arg` is the path string to pass as the compile target; `extra_inputs`
are `own_srcs` to add as inputs when not assembled (empty when assembled).

## `colocate_packages`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "colocate_packages")

colocate_packages(ctx, packages, all_srcs, members = {})
```

Assembles each package's split source/generated files into one directory.

For a caller that needs every package to have one real `rootUri`. Groups
`all_srcs` by the package whose `lib/` they belong to (longest `lib_root`
match — see `package_for`). Any package with at least one generated file (and
not already a single pre-assembled directory) is assembled into one
tree-artifact directory. rules_dart's own executables do not call this: their
multi-root compile resolves such a package in place (see `executable_inputs`).

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The rule context (must carry `COPY_TO_DIRECTORY_TOOLCHAINS`). |
| `packages` | Yes | — | List of `DartPackageInfo` (from `collect_packages`). |
| `all_srcs` | Yes | — | Flat list of transitive source Files. |
| `members` | No | `{}` | Dict of package name to Files that belong to that package outside its `lib/` — an executable's own sources, when it states the package. They are assembled with the package's `lib/` so they sit inside its root, where its `languageVersion` applies. |

### Returns

`(packages2, srcs2)` — packages with each assembled package's `lib_root`
rewritten to its assembled directory, and the matching File list (assembled
directories plus untouched files) to feed the compile action.

## `dart_analyzable_info`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "dart_analyzable_info")

dart_analyzable_info(deps = [], srcs = [])
```

Builds a `DartAnalyzableInfo` for an executable target.

The third constructor, and the one place `DartAnalyzableInfo` is built. It
adds no depset of its own beyond `srcs`: the closure is the `DartInfo` that
`dart_info_no_package()` already knows how to merge, carried whole rather
than re-enumerated field by field — which is the mistake this file exists to
prevent, and which a provider with its own `transitive_*` fields would
reintroduce one merge at a time.

`srcs` is the one thing that `DartInfo` genuinely cannot carry. An
entrypoint contributes no package (under pub it belongs to the root package
but lives outside its `lib/`), so no `DartPackageInfo` can name it and no
`package:` URI reaches it — but the analyzer still has to see it.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `deps` | No | `[]` | Targets providing `DartInfo` whose closures the entrypoint reaches. |
| `srcs` | No | `[]` | The target's own entrypoint sources (its `main` and `srcs`). Pass the rule's own `File`s, before any colocation copy: consumers stage by `short_path`, and a colocated copy's is the assembled directory's. |

### Returns

A `DartAnalyzableInfo`.

## `dart_analyzable_info_with_package`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "dart_analyzable_info_with_package")

dart_analyzable_info_with_package(label, package, deps = [], srcs = [], package_srcs = [], resources = [], code_assets = [])
```

Builds a `DartAnalyzableInfo` for an executable that contributes a package.

The sibling of `dart_analyzable_info()`, for the one case its narrow
signature cannot state: a target that is an executable *and* owns a package.
A downstream `flutter_test` is the shape — it names a `package_name` and its
sources are that package's `lib/` files, which import each other by
`package:` URI. Built through `dart_analyzable_info()`, those imports have no
package record to resolve against and every one of them reports
`uri_does_not_exist`; the analyzer is right, because nothing in a
package-less closure names the package they ask for.

So this nests a `dart_info()` where the other nests a
`dart_info_no_package()`, and that is the whole difference. Neither
enumerates a `DartInfo` field, which is what keeps a rule in this position
from writing `DartAnalyzableInfo(dart_info = dart_info(...))` by hand — a
second construction site for the outer provider, and precisely what this
file exists to prevent.

The two source lists are not interchangeable, and swapping them fails
silently rather than loudly: staging places both by `short_path`, so
analysis resolves either way, and a `lib/` file routed through `srcs` is
merely invisible to every `DartInfo` consumer downstream. Split them by
`package:` reachability — a file under `lib_root`'s `lib/`, reachable as
`package:<package_name>/…`, belongs in `package_srcs`; a file outside it (a
`test/` entrypoint, a `bin/` main) belongs in `srcs`, which no
`DartPackageInfo` can name.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `label` | Yes | — | The constructing rule's label, for error messages. |
| `package` | Yes | — | The struct from `dart_package_identity()`: the package name, `lib/` root, language version, and resolved version this target provides. Required: an executable contributing no package is what `dart_analyzable_info()` is for. |
| `deps` | No | `[]` | Targets providing `DartInfo` whose closures are merged in. |
| `srcs` | No | `[]` | The target's own sources belonging to no package's `lib/` — its entrypoint. Pass the rule's own `File`s, before any colocation copy: consumers stage by `short_path`, and a colocated copy's is the assembled directory's. |
| `package_srcs` | No | `[]` | The target's own sources that *are* the package's `lib/` files, reachable as `package:<package_name>/…`. |
| `resources` | No | `[]` | This target's own non-Dart files under `lib/`. |
| `code_assets` | No | `[]` | Targets providing `DartCodeAssetInfo` that this package owns. |

### Returns

A `DartAnalyzableInfo` whose nested `DartInfo` records this package.

## `dart_info`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "dart_info")

dart_info(label, package, deps = [], srcs = [], resources = [], code_assets = [], link_hook = None, hooks = None)
```

Builds a `DartInfo` for a library, merging its dependencies' closures.

The caller supplies only what this target contributes itself; everything
transitive is merged here. Adding a field to `DartInfo` is therefore a
change to this file and nothing else.

Attribute hygiene stays with the calling rule — whether `srcs` and
`srcs_dir` are mutually exclusive, whether a file sits under the package's
`lib/` — because those are statements about that rule's attributes, and a
rule generating its package as one tree artifact has no such files to check.
What belongs here is what is true of any `DartInfo`: the merges, the package
record, and code-asset ownership.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `label` | Yes | — | The constructing rule's label, for error messages. |
| `package` | Yes | — | The struct from `dart_package_identity()`: the package name, `lib/` root, language version, resolved version this target provides, and its runtime `package_files` (its `data` files). |
| `deps` | No | `[]` | Targets providing `DartInfo` whose closures are merged in. |
| `srcs` | No | `[]` | This target's own Dart sources (or its source directory). |
| `resources` | No | `[]` | This target's own non-Dart files under `lib/`. |
| `code_assets` | No | `[]` | Targets providing `DartCodeAssetInfo` that this package owns. |
| `link_hook` | No | `None` | The package's `hook/link.dart` File, or None. |
| `hooks` | No | `None` | The struct `build_hook_outputs()` returns, or None for a library without hooks: the build hook's output directory and what a link hook run needs. |

### Returns

A `DartInfo`.

## `dart_info_multi`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "dart_info_multi")

dart_info_multi(label, records, deps = [], srcs = [], resources = [], package_files = [])
```

Builds a `DartInfo` for a library that owns several packages at once.

The one case `dart_info()` cannot state: a single `dart_library` merged
over a pub dependency cycle, whose member packages each keep their own
`package_name` and their own `lib/` root. The members' sources are
compiled and summarized together, in one module, against a package config
naming every member — which is what keeps a cycle in the pubspec graph
from becoming a cycle in the Bazel target graph.

The records arrive built (by the `dart_package_member` targets the merged
library names in `members`), so this takes them rather than the facts
they were built from. Names must be distinct: two records for one name
would silently compile against whichever came first, so a duplicate fails
here, where the merged library is declared, rather than deep in a
consumer.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `label` | Yes | — | The constructing rule's label, for error messages. |
| `records` | Yes | — | The member packages' `DartPackageInfo` records, one per package, in a stable order. Must be non-empty with distinct names: an empty merge is what `dart_info_no_package()` is for. |
| `deps` | No | `[]` | Targets providing `DartInfo` whose closures are merged in. Edges inside the merged cycle are gone already — the members name no dependency on each other — so these are only the edges leaving it. |
| `srcs` | No | `[]` | The members' own Dart sources. |
| `resources` | No | `[]` | The members' own non-Dart files under their `lib/`s. |
| `package_files` | No | `[]` | One `(package_name, lib_root, files)` record per member that ships runtime `data`, in the same order as `records`, plus an empty-identity record for the merged target's own `data` when it has some. Empty when nothing ships data. |

### Returns

A `DartInfo` whose `owned_packages` are `records`. Its `package_name`
and `lib_root` are those of a single record, and empty for several.

## `dart_info_no_package`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "dart_info_no_package")

dart_info_no_package(deps = [])
```

Builds a `DartInfo` for a target that contributes no Dart package.

For a target that has to be listed in a `deps` attribute requiring
`DartInfo` but ships no Dart: `flutter_material_icons` provides a font, and
wants the provider present, not contributing. It records no
`DartPackageInfo`, so nothing it is listed on gains a `package_config.json`
entry or a source to compile.

There is deliberately no `package_name`, `lib_root`, `srcs`, `resources` or
`code_assets` here. `DartInfo.package_name` and `.lib_root` describe the
package a target contributes, and no consumer reads them off the provider —
package identity is read from `transitive_packages` — so a no-package target
reports the empty string for both rather than inventing a name with no
record behind it. Code assets are owned by a `DartPackageInfo`, which this
target does not have.

`deps` exists because a facade that groups other libraries is still a
coherent no-package target, and forwarding their closures is then the whole
job.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `deps` | No | `[]` | Targets providing `DartInfo` whose closures are merged in. |

### Returns

A `DartInfo` carrying its dependencies' closures and nothing else.

## `dart_link_hook_actions`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "dart_link_hook_actions")

dart_link_hook_actions(ctx, runner, sdk, recorded_uses, deps, data_asset_ids, name)
```

Registers the link-hook actions for a closure; what `dart_link_hook` runs.

For a rule that compiles its own kernel and so cannot depend on a
`dart_link_hook` target without a cycle. The caller's rule needs the
`//dart:exec_tools_toolchain_type` toolchain and `link_hook_runner_attr()`
in its `attrs`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The rule context. |
| `runner` | Yes | — | The hook runner (`ctx.executable._link_hook_runner`). |
| `sdk` | Yes | — | The exec toolchain's `dart_sdk_info`. |
| `recorded_uses` | Yes | — | The recorded-uses JSON File. |
| `deps` | Yes | — | Targets providing `DartInfo`; their closure is linked. |
| `data_asset_ids` | Yes | — | The declared ids, each `package:<package>/<name>`. |
| `name` | Yes | — | Prefix for declared outputs, unique within the package. |

### Returns

A struct: `assets` (a list of `struct(package, name, file, id)`, the
content of `DartDataAssetInfo`), and `validation_outputs` (Files to
put in an `_validation` output group, so every hook runs whenever the
target builds even if it emits no asset).

## `dart_package_identity`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "dart_package_identity")

dart_package_identity(package_name, lib_root, language_version, version = "", package_files = [])
```

The package a target contributes to the build.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `package_name` | Yes | — | The Dart package name this target provides. |
| `lib_root` | Yes | — | `short_path`-based path to the package root (parent of `lib/`). Empty string for the root package. |
| `language_version` | Yes | — | Dart language version in `<major>.<minor>` form, or "" when the package states none. Required to pass — not because a package must have one, but because omitting the argument and stating `""` are different intentions that used to produce the same call. An absent `languageVersion` in `package_config.json` is not "no language version", it is *the current SDK's*, so a forgotten argument silently compiles the package under newer semantics than its pubspec allows. `""` remains a legal, meaningful value; only not answering is gone. |
| `version` | No | `""` | The package's own resolved version, or "" when unknown. Only pub spokes know it; a hand-written `dart_library` leaves it empty. |
| `package_files` | No | `[]` | The package's runtime-only files: `dart_library`'s `data` files, which ride runfiles and never enter an action. They travel with the identity so `dart_info()` can record them in `DartInfo.package_files` without a ninth parameter of its own. Empty when the package ships none. |

### Returns

A struct with those fields.

## `declare_hooks`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "declare_hooks")

declare_hooks(ctx, own_srcs, own_resources)
```

Declares what a library's hooks produce, before its `DartInfo` exists.

The package record names the build hook's output, and the hook actions
read the closure's records, so the outputs are declared first and the
actions registered after (`register_hook_actions`).

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | A rule context with `BUILD_HOOK_ATTRS` and a `link_hook` attribute. |
| `own_srcs` | Yes | — | The package's own Dart sources. |
| `own_resources` | Yes | — | The package's own non-Dart files under `lib/`. |

### Returns

None for a library without hooks, else `struct(build_output,
build_kernel, record)`: the build hook's output directory and kernel
(None without a build hook), and the `DartPackageInfo.hooks` value. A
link hook is compiled and run where an app links
(`dart_link_hook_actions`).

## `declare_library_digests`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "declare_library_digests")

declare_library_digests(ctx, name, koutline, srcs)
```

Declares the library digests a module compile writes beside its outline.

One file per source, `<name>.klib/<key>`, where the key is the source's
path below its root, as the module compiler names it, and
`<name>.klib/.libraries`, which lists them. A library's digest changes when
its outline does, and only then: a dependant that writes an unused-inputs
list reruns only when a library it uses changes. Beside them, the names
the module's libraries export, in `<name>.klib/.names/<i>` by a hash of
the name, and the extensions they export, `<name>.klib/.extensions`, after
the packages the module has sources of: a name added to a library a
dependant does not use reruns the dependant only when it looks a name of
that shard up.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The rule context. |
| `name` | Yes | — | The module's name: the outputs sit beside `<name>.koutline`. |
| `koutline` | Yes | — | The module's outline directory File. |
| `srcs` | Yes | — | The module's own source Files. A directory among them (whose files analysis cannot name) declares none. |

### Returns

A `struct(koutline, root, keys, shards, files, inputs)` for
`kernel_module_outputs` and `DartKernelInfo.library_digests`, or None.
`files` is a list and `inputs` a depset of the same files.

## `dep_kernels_or_none`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "dep_kernels_or_none")

dep_kernels_or_none(deps, module_info = None)
```

The `DartKernelInfo` of each dependency, or None if any lacks one.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `deps` | Yes | — | The `deps` attribute's targets. |
| `module_info` | No | `None` | Experimental. The provider whose `kernel_info` is the module, such as `DartWebModuleInfo`; None for the dependency's own `DartKernelInfo`. |

### Returns

A list of `DartKernelInfo`, or None.

## `dep_library_digests`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "dep_library_digests")

dep_library_digests(dep_kernels)
```

The `DartKernelInfo.library_digests` of each of `dep_kernels` that has them.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `dep_kernels` | Yes | — | The `DartKernelInfo` of each direct dependency. |

### Returns

A list of `declare_library_digests` structs, for `kernel_module_inputs`.

## `derive_lib_root`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "derive_lib_root")

derive_lib_root(workspace_root, label_package)
```

Derive the library root path (short_path-based, without /lib suffix).

For external repos, converts "external/X" to "../X" to match
File.short_path convention. Strips trailing /lib since Dart's
packageUri: "lib/" is appended to rootUri in package_config.json.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `workspace_root` | Yes | — | The workspace root of the label (ctx.label.workspace_root). |
| `label_package` | Yes | — | The Bazel label package path (ctx.label.package). |

### Returns

The library root path with any trailing /lib stripped.

## `derive_package_name`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "derive_package_name")

derive_package_name(package_name_attr, label_package, label_name)
```

Derive the Dart package name from rule attributes and label.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `package_name_attr` | Yes | — | Explicit package name attribute, or empty string. |
| `label_package` | Yes | — | The Bazel label package path. |
| `label_name` | Yes | — | The Bazel label name. |

### Returns

The derived Dart package name.

## `duplicated_source`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "duplicated_source")

duplicated_source(own_paths, owned, edges)
```

The source a modular executable cannot compile, or None.

Each `dart_library` compiles the sources it lists into its module, and the
executable links the modules it reaches. Within one dependency chain the module
compiler keeps one definition of a source: a library whose dependency module
already defines the source does not compile it again. Two
libraries that do not depend on each other each compile their own copy, and the
executable would link two kernels that define one library. The frontend refuses
that, and a whole-program compile merges the copies by file, so it never saw the
problem. Such an executable falls back to whole-program compilation.

The executable's own sources are compiled by its entry module, which does not
dedupe against the libraries, so a source it shares with a library is refused
too. The one exception is a `main` that a library in the executable's `deps`
lists: that library owns it, and the caller leaves it out of `own_paths`
(see `entry_point.bzl`).

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `own_paths` | Yes | — | The `short_path` of each of the executable's own sources. |
| `owned` | Yes | — | The `(label, short_path)` of each source of each library in its closure. |
| `edges` | Yes | — | The `(label, dep_label)` of each `dart_library` dependency in its closure: a list, or a depset or function (see `_edge_list`) that is flattened only when some source has two owners. |

### Returns

The `short_path` of the first source that cannot compile modularly, or None.

## `duplicated_source_message`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "duplicated_source_message")

duplicated_source_message(found, program, main = None)
```

What a user reads when one source belongs to two targets: which, and what to change.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `found` | Yes | — | The struct from `duplicated_source_owners`. |
| `program` | Yes | — | The label of the executable, as a string. |
| `main` | No | `None` | The executable's `main` File, or None. When the source is `main`, the message says that a library in `deps` may own it. |

### Returns

The message.

## `duplicated_source_owners`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "duplicated_source_owners")

duplicated_source_owners(own_paths, owned, edges)
```

The source a modular executable cannot compile, and the targets that list it, or None.

See `duplicated_source`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `own_paths` | Yes | — | The `short_path` of each of the executable's own sources. |
| `owned` | Yes | — | The `(label, short_path)` of each source of each library in its closure. |
| `edges` | Yes | — | The `(label, dep_label)` of each `dart_library` dependency in its closure. |

### Returns

`struct(path, own, owners)`, or None: `path` is the source's `short_path`;
`own` is True when the executable lists it too; `owners` the sorted labels
of the libraries that list it (both of them when `own` is False).

## `entry_point_library`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "entry_point_library")

entry_point_library(main, deps)
```

The library in `deps` that lists `main` among its own sources, or None.

Reads each candidate's own files (`DefaultInfo.files`, which a library
sets to its own sources), never a closure: only a dependency whose
package's `lib/` holds `main` can list it.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `main` | Yes | — | The executable's `main` File, or None. |
| `deps` | Yes | — | The executable's direct dependency targets. |

### Returns

`struct(label, uri, file)`, or None: the library's label as a string, the
`package:` URI its module compiles `main` under, and `main`.

## `entry_source_uri`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "entry_source_uri")

entry_source_uri(short_path, scheme = "org-dartlang-root")
```

The URI an entry module's source is compiled under.

Entry sources are addressed by where they sit, not by `package:` name, because
a test reaches its own files by relative path and that path has to resolve the
way it does in the monolithic compile.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `short_path` | Yes | — | The source's `File.short_path`. |
| `scheme` | No | `"org-dartlang-root"` | The multi-root URI scheme (`STABLE_SCHEME` by default). |

### Returns

The URI string.

## `entry_sources`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "entry_sources")

entry_sources(files, scheme = "org-dartlang-root")
```

Pairs each entry file with the URI it is compiled under.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `files` | Yes | — | The entry module's files, its entry point first. |
| `scheme` | No | `"org-dartlang-root"` | The multi-root URI scheme (`STABLE_SCHEME` by default). |

### Returns

A list of `struct(uri, file)`.

## `entry_sources_from_library`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "entry_sources_from_library")

entry_sources_from_library(sources, entry_point)
```

An entry module's sources once `main` comes from a library: no file of it.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `sources` | Yes | — | The entry's `struct(uri, file)` list, as the executable would compile it with `main` its own. |
| `entry_point` | Yes | — | The struct from `entry_point_library`, or None. |

### Returns

`sources` unchanged when `entry_point` is None. Otherwise the list with
`main` replaced by `struct(uri = <its package: URI>, file = None)` when
`main` is the entry point (first), and left out when another source
(a bootstrap) is, since that source imports it by the same URI.

## `executable_dart_defines`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "executable_dart_defines")

executable_dart_defines(ctx)
```

The executable environment this configuration carries.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | A rule or aspect context carrying `EXECUTABLE_DEFINES_ATTRS`. |

### Returns

struct(defines, flagfile): the canonical defines and the defines File (or None).

## `executable_defines_settings`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "executable_defines_settings")

executable_defines_settings(defines = [], defines_file = None)
```

The settings an executable's `deps` edge writes.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `defines` | No | `[]` | The executable's own `KEY=VALUE` defines (a Flutter app adds its flavor define); canonicalized here. |
| `defines_file` | No | `None` | The Label of a target providing `DartDefinesInfo`, or None. |

### Returns

A dict from setting label to value, for a transition to return. With no
arguments it holds the defaults, which Bazel drops from the configuration.

## `find_kernel_module_tools`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "find_kernel_module_tools")

find_kernel_module_tools(dart_sdk_info)
```

Locates the files a module compile runs from, in an SDK.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `dart_sdk_info` | Yes | — | The `DartSdkInfo` of the exec tools toolchain. |

### Returns

`struct(dart, dartvm, runtime_files, dartaotruntime, module_compiler,
platform_dill, version)`, or None when the SDK has no module compiler:
its version has no pinned source closure (see
`module_compiler_versions.bzl`), or it lacks `dartaotruntime` or the
platform kernel.

## `first_per_package`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "first_per_package")

first_per_package(records)
```

Keeps the first record for each package name, in order.

Used for a module's package config, after `kernel_packages_consistent` has
confirmed that a name never appears with two roots. Unlike
`merge_package_records` this does not compare versions: a library analysed
alone should not fail on a disagreement that only an executable reaching both
could see, and that executable's own `merge_package_records` still reports it.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `records` | Yes | — | `DartPackageInfo` records, duplicates kept. |

### Returns

One record per package name.

## `generate_package_config`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "generate_package_config")

generate_package_config(packages, all_srcs, config_file, roots = {})
```

Generate package_config.json content using short_path-based lib_root.

Resolves exec-root paths from source files, then computes relative
rootUri from config_file's dirname to each package's exec-root location.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `packages` | Yes | — | List of DartPackageInfo providers. |
| `all_srcs` | Yes | — | List of File objects from the transitive source closure. |
| `config_file` | Yes | — | The output File for package_config.json (used for dirname). |
| `roots` | No | `{}` | Dict of package name to exec-root-relative root, for packages whose root no file in `all_srcs` reveals — an executable's own package with no `lib/` files (see `executable_inputs`). A root found from the files wins. |

### Returns

String content of the package_config.json file.

## `generate_package_config_content`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "generate_package_config_content")

generate_package_config_content(packages, prefix)
```

Generate package_config.json content string (prefix-based).

Simple version for staging-directory contexts where the relationship between
the config file and package roots is known statically (e.g., dart_analyze
where config is at .dart_tool/ and packages are at ../<lib_root>).

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `packages` | Yes | — | List of DartPackageInfo providers. |
| `prefix` | Yes | — | Path prefix to prepend to each package's lib_root for rootUri. |

### Returns

String content of the package_config.json file.

## `generate_stable_package_config`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "generate_stable_package_config")

generate_stable_package_config(packages, all_srcs, roots = None, scheme = "org-dartlang-root")
```

Generates a package_config.json whose roots are stable scheme URIs.

`generate_package_config` gives each package an exec-root-relative
`rootUri`, which `dart compile` turns into an absolute `file:` URI, so every
compiled output embeds the sandbox it was built in. This variant names each
package by its `lib_root` under `scheme`, which `gen_kernel_args`
resolves against the exec root and the bin root. A colocated `.pkgsrcs`
directory's `lib_root` is its own `short_path`, so it resolves the same way.

Packages are kept under the same rule as `generate_package_config`: a
package with no `.dart` source in `all_srcs` and no `roots` entry is an
asset-only pub dependency, and no consumer needs its root.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `packages` | Yes | — | List of DartPackageInfo providers. |
| `all_srcs` | Yes | — | List of File objects from the transitive source closure. |
| `roots` | No | `None` | Dict of package name to exec-root-relative root for packages whose files no `lib/` file reveals (see `executable_inputs`). Only the keys are read: a package named here is kept. |
| `scheme` | No | `"org-dartlang-root"` | The multi-root URI scheme (`STABLE_SCHEME` by default). |

### Returns

String content of the package_config.json file.

## `global_dart_defines`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "global_dart_defines")

global_dart_defines(ctx)
```

The `//dart:extra_dart_defines` flag's values, shared by every module of a build.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | A rule context carrying `_extra_dart_defines` (`EXTRA_DART_DEFINES_ATTR`). |

### Returns

The list of `KEY` or `KEY=VALUE` strings.

## `has_cross_pkg_cycle`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "has_cross_pkg_cycle")

has_cross_pkg_cycle(own_package, dep_packages, owned = [], edges = [], packages = [], non_standalone = False, is_executable = False)
```

Whether a library or executable participates in a cross-target package split or cycle.

A Dart package split across multiple `dart_library` targets (such as a cycle
between `package:a` and `package:b` broken into `a_base <- b <- a_top`, or two
sibling libraries sharing `package_name = "a"`), or a library tagged
`no-dart-analyze` because its sources are not standalone, can cause a file in
one target to import a `package:` URI owned by another target that is not in its
own module closure. The module compiler leaves those files out at module compile time
so the entry module compiles them from source together with the rest of the
closure. When this returns True, the participating sources are carried in
`DartKernelInfo.cross_pkg_srcs` so the entry module action declares them as
inputs.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `own_package` | Yes | — | The target's own `package_name` (empty when it contributes no package). |
| `dep_packages` | Yes | — | The `DartPackageInfo` records of the target's dependencies. |
| `owned` | No | `[]` | Optional `(label, short_path)` pairs of library sources in the closure. |
| `edges` | No | `[]` | Optional `(label, dep_label)` dependency edges in the closure. |
| `packages` | No | `[]` | Optional deduplicated `DartPackageInfo` records (including the target's own record). Defaults to `dep_packages`. |
| `non_standalone` | No | `False` | True when the target carries the `no-dart-analyze` tag. |
| `is_executable` | No | `False` | True when evaluating an executable rather than a library. |

### Returns

True when the closure has a cross-target package split or cycle (or is tagged
`no-dart-analyze`).

## `hook_errors`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "hook_errors")

hook_errors(label, packages)
```

The error for a closure holding a package whose build hook cannot run.

A member of a merged pub dependency cycle is compiled inside the merged
library, so no library of its own runs its hook. Checked where an
executable is built rather than when the repository is generated: the
whole lock is materialised, and failing there would fail on packages
nothing depends on.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `label` | Yes | — | The consuming target's label. |
| `packages` | Yes | — | List of `DartPackageInfo` in the transitive closure. |

### Returns

An error message string, or `None`.

## `hook_target`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "hook_target")

hook_target(ctx)
```

The hook's target OS and architecture, in `package:code_assets` names.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | A rule context with `BUILD_HOOK_ATTRS`. |

### Returns

`struct(os, arch)`, either empty when the platform names no OS or CPU
the hook protocol knows.

## `kernel_compile_settings`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "kernel_compile_settings")

kernel_compile_settings(target = "vm", platform_dill = None, scheme = "org-dartlang-root", extra_frontend_flags = [], product = True, embed_sources = False)
```

The frontend settings every kernel compile of a build shares.

The same struct reaches `kernel_module_action()`,
`modular_executable_kernel()` and `library_kernel_info()`, so a setting
stated for one compile cannot be forgotten for another.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `target` | No | `"vm"` | The front end's target name (`"vm"` by default; `"flutter"` for Flutter modules). |
| `platform_dill` | No | `None` | The platform `.dill` File to compile against; defaults to the tools' `platform_dill` when None. Which `dart:` libraries a module may import is what this kernel holds. |
| `scheme` | No | `"org-dartlang-root"` | The multi-root URI scheme (`STABLE_SCHEME` by default). |
| `extra_frontend_flags` | No | `[]` | Extra flags for the module compiler: `--track-widget-creation`, `--enable-experiment=<name>`. |
| `product` | No | `True` | The value of `-Ddart.vm.product` for a `vm` target: `True` for kernel binaries, `False` for tests and `jit-snapshot` binaries (as under the JIT VM). |
| `embed_sources` | No | `False` | Whether library modules embed their own source text (`--embed-sources`). False by default, so `dart_test` and Dart CLI tools keep textless modules. |

### Returns

A struct with those fields.

## `kernel_keep_args`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "kernel_keep_args")

kernel_keep_args(mnemonic)
```

The worker's startup flag for the keep threshold of a module action.

`DartKernelBig` keeps modules of at least `KEEP_MODULE_MIN_SOURCES` sources;
`DartKernel` passes `--keep-module-min-sources=0`: a build compiles most
modules once, and a state for each would be wasted. Its workers keep a
module only while it is being edited (`--keep-edited-min-sources`, whose
default is in the worker).

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `mnemonic` | Yes | — | The action's mnemonic, from `kernel_mnemonic`. |

### Returns

A list: `["--keep-module-min-sources=..."]` for the pool.

## `kernel_link_action`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "kernel_link_action")

kernel_link_action(ctx, dep_kmods, entry = None, output = None, seed_modules = [], base_keys = None, write_keys = None, platform_dill = None, append_base = None, part_of = None, part_keys_out = None, part_skip_packages = None, part = None, part_output = None, texts = None, shared_modules = None)
```

Links an executable's or base module's kernel from reachable module kernels.

`kernel_link` reads each module's `index.json`, and writes the kernels reachable
from the entry's imports (or `seed_modules`), each after the kernels it imports,
then the entry's own. The link tool reads only these directories, so it needs no
SDK as an input unless `platform_dill` is provided.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The rule context, carrying the `_kernel_link` executable. |
| `dep_kmods` | Yes | — | Postorder depset of the dependency module directories. |
| `entry` | No | `None` | The entry module's directory, which holds its kernel and index, or None when linking a shared base `.dill` from `seed_modules`. |
| `output` | No | `None` | The linked kernel File to produce. |
| `seed_modules` | No | `[]` | List of module directories to seed reachability from when linking a shared base `.dill`. |
| `base_keys` | No | `None` | Optional `.keys` File listing `<kmod>:<dill>` SCCs already present in a shared base `.dill` (to skip emitting into `output`). |
| `write_keys` | No | `None` | Optional `.keys` File to write the emitted `<kmod>:<dill>` keys to. |
| `platform_dill` | No | `None` | Optional platform `.dill` File to prepend as the first sub-component in `output`. |
| `append_base` | No | `None` | Experimental. Optional base `.dill` File to write after the delta, so `output` is a whole program that holds exactly that base. |
| `part_of` | No | `None` | Optional module directory of a library whose shared part is written to `output`, with the chosen root and member keys written to `part_keys_out`. |
| `part_keys_out` | No | `None` | Optional File receiving the keys of the shared part when `part_of` is set. |
| `part_skip_packages` | No | `None` | Optional collection of target names left out of the shared part when `part_of` is set (compared against the target's name, not its Dart `package_name`). Defaults to `package:test`'s base packages (`_TEST_API_BASE_PACKAGES`). |
| `part` | No | `None` | Optional `struct(dill, keys, src_count)` naming a dependency's shared part; when the linked program reaches its root and holds every key in `part.keys`, `part_output` becomes a relative symlink to `part.dill` and those kernels are left out of `output`. |
| `part_output` | No | `None` | Optional File receiving the relative symlink to `part.dill`, or an empty file when the linked program does not use the part. |
| `texts` | No | `None` | Optional depset of source text Files (`--output-texts` of the module compiler) the link puts into the kernels, for a program a debugger attaches to. |
| `shared_modules` | No | `None` | Experimental. Optional `struct(pairs, files)` for the modules of `dep_kmods` that a fix-up wrote with the module compiler's `--fixup-note`: `pairs` is a depset of `struct(module, shared_module)` with the directory of each and the shared one it may be the same as, and `files` a depset of the shared ones. The link reads a shared module in place of a note. Not with `seed_modules` or `part_of`. |

## `kernel_mnemonic`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "kernel_mnemonic")

kernel_mnemonic(sources)
```

The mnemonic of a module of `sources`: `DartKernelBig` for a package of thousands of files.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `sources` | Yes | — | The module's `struct(uri, file)` sources. A source directory counts as one source: its files are not counted at analysis, and the packages assembled that way are pub dependencies, rarely edited, so they stay in the small pool (a big pool would serialize their compiles). |

### Returns

`"DartKernelBig"` for `BIG_MODULE_MIN_SOURCES` or more sources, else `"DartKernel"`.

## `kernel_module_action`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "kernel_module_action")

kernel_module_action(ctx, tools, inputs, outputs, options, compile)
```

Compiles one module with the SDK's module compiler.

The module compiler is a Bazel persistent worker: it keeps the platform and
the dependency outlines loaded between requests, each by the digest Bazel
sent, and reads only the files the request declares. The request goes in a
params file, which keeps long dependency lists off the command line; the
startup arguments name only the tool, so every module of one SDK shares a
worker.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The rule context. |
| `tools` | Yes | — | The struct from `find_kernel_module_tools`. |
| `inputs` | Yes | — | The struct from `kernel_module_inputs()`: the module's sources, packages, dependency modules, and closure inputs. |
| `outputs` | Yes | — | The struct from `kernel_module_outputs()`: the module and outline directories to produce, and whether to write unused inputs. |
| `options` | Yes | — | The struct from `kernel_module_options()`: the defines and whether the module may leave libraries out. |
| `compile` | Yes | — | The struct from `kernel_compile_settings()`: the frontend target, platform, scheme, and extra flags. |

### Returns

The `.vm_excluded.txt` sidecar File, which lists each source that the module
leaves out for the target, and why.

## `kernel_module_inputs`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "kernel_module_inputs")

kernel_module_inputs(sources, packages, dep_kmods, extra_inputs = None, dep_library_digests = (), list_closure = False, short_names = True)
```

What a module compile reads: its own sources and its closure.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `sources` | Yes | — | `struct(uri, file)` for each source the module compiles. The URI is the one the source is compiled under. |
| `packages` | Yes | — | The `DartPackageInfo` records the module's package config names: either the deduplicated list (an executable's entry or a fixture) or an `(own_records, transitive)` pair (a library module, whose config the module compiler writes). |
| `dep_kmods` | Yes | — | Postorder depset of the outline directories of the modules it compiles against. |
| `extra_inputs` | No | `None` | A depset of files the compile may read beyond `sources`, such as the closure's cross-package sources, which an entry module compiles from source when it reaches one. None for a library. |
| `dep_library_digests` | No | `()` | The `DartKernelInfo.library_digests` of each direct dependency that has them. They become inputs, and the unused-inputs list names the outline of such a dependency, with the digest of each library of it the compile did not use: an edit to the outline of one of its libraries reruns only the dependants that use that library. Only for a compile that writes an unused-inputs list. |
| `list_closure` | No | `False` | Whether `dep_kmods` and the closure's package records reach the compile in a file that its unused-inputs list names, in place of arguments, so a package joining the closure below does not rerun it. Only where the action's arguments state everything else that decides the module's own sources. |
| `short_names` | No | `True` | Whether that file may name an outline without the first part of its configuration: not where the closure has several (`DartKernelInfo.closure_config`). |

### Returns

A struct with those fields.

## `kernel_module_options`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "kernel_module_options")

kernel_module_options(defines, droppable, check_imports = False, target_label = None, own_packages = (), direct_packages = (), define_file = None, native_assets = None, refused_libraries = (), env_keys = None)
```

How a module compile treats its sources.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `defines` | Yes | — | The `-D` declarations every compile of this module takes: the environment of the executable whose closure this is (the `executable_dart_defines` setting; an entry module takes the executable's own `defines`), then the `//dart:extra_dart_defines` flag. A value may hold a comma. |
| `droppable` | Yes | — | Whether the module may leave out the own libraries that do not compile for the target, and those that import them. A library's module may. An entry module may not: leaving out one of the test's own files would silently run a test without it, so any error fails its action. |
| `check_imports` | No | `False` | Whether to run the strict-layering import check during the module compile. |
| `target_label` | No | `None` | The Bazel target label for diagnostics when checking imports. |
| `own_packages` | No | `()` | Package names this target owns. |
| `direct_packages` | No | `()` | Package names this target's direct dependencies provide. |
| `define_file` | No | `None` | A File of `-DKEY=VALUE` lines whose defines go before `defines` (a Flutter app's `dart_defines`), or None. |
| `native_assets` | No | `None` | The native-assets mapping (`native_assets.yaml`) an executable's entry module embeds, or None. Only an entry (`droppable` False) takes one. |
| `refused_libraries` | No | `()` | The `dart:` libraries (`//dart:refused_dart_libraries`) the import check refuses in the module's own sources. |
| `env_keys` | No | `None` | Experimental. Optional list/tuple of allowed Dart environment keys when checked at compile time, or None when unchecked (`*`). |

### Returns

A struct with those fields.

## `kernel_module_outputs`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "kernel_module_outputs")

kernel_module_outputs(output, koutline = None, unused_inputs = False, library_digests = None, closed_outline = False)
```

What a module compile produces.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `output` | Yes | — | The module's directory File to produce. It holds one kernel per component of the module's sources, and an `index.json` that lists them. |
| `koutline` | No | `None` | Optional directory File to receive the module's outline, the sources it left out and an `index.json`, which dependant modules compile against. A library's module passes a private directory here and publishes it with `publish_outline`, so a rewrite with equal bytes does not invalidate its dependants. |
| `unused_inputs` | No | `False` | Whether the compile writes its unused-inputs list — the declared inputs no compile of this action read — and takes it as the action's `unused_inputs_list`, so Bazel skips the action when only an unread input changed. True only where one evaluation registers the action: an executable's entry, or a `dart_library`'s own module. The aspect's fallback compile leaves it False: several evaluations register that action, and a file each declared itself would keep their keys from matching. False registers the historical action with no list. |
| `library_digests` | No | `None` | Optional struct from `declare_library_digests`: the digest of each source's library, which the compile writes from the outline (`koutline` is then required). |
| `closed_outline` | No | `False` | Whether the outline carries the outlines of the modules it names (`--write-closure`): a dependant then declares only the outlines of its direct dependencies. Needs `koutline`. The string `"static"` marks a module no outline carries (`--static-outline`): a dependant declares it in full. |

### Returns

A struct with those fields.

## `kernel_package_config`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "kernel_package_config")

kernel_package_config(packages, scheme = "org-dartlang-root")
```

The package config a module or an entry compiles against.

`generate_stable_package_config` with every package kept. Its filter drops a
package no file of `all_srcs` lives in, and a module must keep every package its
own sources may import, whichever files they are, so every name is given as a
root.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `packages` | Yes | — | `DartPackageInfo` records, one per package name. |
| `scheme` | No | `"org-dartlang-root"` | The multi-root URI scheme (`STABLE_SCHEME` by default). |

### Returns

The `package_config.json` content.

## `kernel_packages_consistent`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "kernel_packages_consistent")

kernel_packages_consistent(records)
```

Whether a closure's package records fit one multi-root URI per name.

A package config holds one `rootUri` per name. Two `lib_root`s under one name
(a package split across targets that sit in different directories, or two pub
hubs) cannot both be named, so the closure must compile whole-program. Two
root packages cannot share the bare scheme root either.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `records` | Yes | — | `DartPackageInfo` records, duplicates kept. |

### Returns

True when every name has one `lib_root` and at most one package is the root.

## `kernel_tools_for`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "kernel_tools_for")

kernel_tools_for(ctx)
```

The exec SDK's kernel tools for a rule, or None when modular compile cannot run.

Modules are built on the exec platform. A kernel is platform-independent, and
the exec SDK is the one that runs on the machine doing the build.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | A rule context that declares `EXEC_TOOLS_TOOLCHAIN`, optionally. |

### Returns

The struct from `find_kernel_module_tools`, or None.

## `kernel_uri`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "kernel_uri")

kernel_uri(path)
```

Builds the `KERNEL_FILESYSTEM_SCHEME` URI of an exec-root-relative path.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `path` | Yes | — | The path of the file relative to the execution root. |

### Returns

The URI string `org-dartlang-root:///<path>`.

## `library_kernel_info`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "library_kernel_info")

library_kernel_info(ctx, library, compile, options)
```

The `DartKernelInfo` a `dart_library` provides.

The module is declared only here. Nothing builds it until an executable links
it, so a library reached only through AOT binaries compiles no module at all.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The `dart_library` rule or aspect context. |
| `library` | Yes | — | The struct from `library_kernel_sources()`: the library's package identity, own sources, and own package records. |
| `compile` | Yes | — | The struct from `kernel_compile_settings()`: the frontend target, platform, scheme, and extra flags. |
| `options` | Yes | — | The struct from `library_kernel_options()`: opaqueness, the dependency targets, and the unused-inputs and standalone behavior. |

### Returns

A `DartKernelInfo`.

## `library_kernel_options`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "library_kernel_options")

library_kernel_options(opaque, rule_deps = None, unused_inputs = False, non_standalone = False, test_vm = False, env_keys = ["*"], module_info = None)
```

How `library_kernel_info()` reaches the module's dependencies.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `opaque` | Yes | — | None when the library can compile a module; otherwise why it cannot (a string, see `library_module_inputs`'s `opaque_reason`), such as sources that arrive as one directory (`srcs_dir`), whose files are not known here. |
| `rule_deps` | No | `None` | Optional list of dependency targets (defaults to `ctx.attr.deps`). |
| `unused_inputs` | No | `False` | Whether `kernel_module_action` writes an unused-inputs list. True when the caller registers the action once (the `dart_library` rule compiles its own module); False in the aspect's fallback compile, where several evaluations register it. |
| `non_standalone` | No | `False` | True when the target carries the `no-dart-analyze` tag. The aspect computes this from its host; the rule passes nothing. |
| `test_vm` | No | `False` | Unused; kept for compatibility after `//dart:test_module_aspect` was removed. |
| `env_keys` | No | `["*"]` | Experimental. Declared `env_keys` of the library (`["*"]` when unchecked). |
| `module_info` | No | `None` | Experimental. The provider that carries the modules of this target, when they are not a dependency's `DartKernelInfo` and `DartKernelCycleInfo`: one with `kernel_info` and `has_cross`, as `DartWebModuleInfo`. |

### Returns

A struct with those fields.

## `library_kernel_sources`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "library_kernel_sources")

library_kernel_sources(package_name, lib_root, own_srcs, own_record = None, own_records = None)
```

The library whose module `library_kernel_info()` compiles.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `package_name` | Yes | — | The package the library declares. |
| `lib_root` | Yes | — | The package's `lib_root`. |
| `own_srcs` | Yes | — | The library's own `.dart` files. |
| `own_record` | No | `None` | The library's own `DartPackageInfo`, or None for a facade. |
| `own_records` | No | `None` | The library's own `DartPackageInfo` records, one per owned package. Defaults to `[own_record]` (or empty when it is None), which is what every one-package library passes; a merged multi-package library passes one record per member, and its module compiles all of their sources together, against a package config naming every member. |

### Returns

A struct with those fields.

## `library_module_source`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "library_module_source")

library_module_source(package_name, lib_root, f)
```

One source of a single-package library's module, as `kernel_module_inputs` takes it.

A source directory (a `srcs_dir`, assembled by `dart_source_set`) is the
package root: the module compiler compiles each `.dart` file under its
`lib/`, under `package:<name>/` plus the file's path, finding the files when
it runs. A file is named by `library_source_uri`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `package_name` | Yes | — | The package the library declares. |
| `lib_root` | Yes | — | The package's `lib_root`; for a source directory, its short path. |
| `f` | Yes | — | The source File, or the source directory. |

### Returns

A `struct(uri, file)`, with `dir` (the directory whose files are the sources) for a directory.

## `library_source_uri`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "library_source_uri")

library_source_uri(package_name, lib_root, short_path)
```

The `package:` URI of a library's own source.

The file's `short_path` lies under `<lib_root>/lib/`, which `dart_library`
enforces. The URI is that path relative to `lib/`, so the package config's
root for the package turns it back into the same file.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `package_name` | Yes | — | The package the library declares. |
| `lib_root` | Yes | — | The package's `lib_root`; empty for the root package. |
| `short_path` | Yes | — | The source's `File.short_path`. |

### Returns

The URI string, e.g. `package:a/src/x.dart`.

## `link_hook_runner_attr`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "link_hook_runner_attr")

link_hook_runner_attr()
```

The private attributes a rule calling `dart_link_hook_actions` declares.

### Returns

A dict to merge into the rule's `attrs`; pass `ctx.executable.
_link_hook_runner` as `runner`.

## `modular_executable_kernel`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "modular_executable_kernel")

modular_executable_kernel(ctx, tools, sources, packages, dep_kernels, output, compile, link, own_defines = [], native_assets = None, part_output = None)
```

Compiles an executable's entry module, then links it to `output`.

The entry compiles from source whatever it reaches that no dependency module
holds, so it takes the closure's sources as inputs: an excluded file is among
them, and the entry compiles it from source.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The rule context. |
| `tools` | Yes | — | The struct from `find_kernel_module_tools`. |
| `sources` | Yes | — | The entry module's `struct(uri, file)` list, its entry point first. |
| `packages` | Yes | — | The executable's `DartPackageInfo` records, its own first; or None when `modular_executable_tools` was given a clean `closure`, whose record depset then stands in for them. |
| `dep_kernels` | Yes | — | The `DartKernelInfo` of each direct dependency. |
| `output` | Yes | — | The linked kernel File the executable runs. |
| `compile` | Yes | — | The struct from `kernel_compile_settings()`: the frontend target, platform, scheme, and extra flags. |
| `link` | Yes | — | The struct from `kernel_link_options()`: `use_base_dill` links `output` as a delta against any shared `base_dill`/`base_keys` in `dep_kernels` and returns `base_dill`; `platform_dill` is prepended to `output`, so it is a whole program a front end can load with `--from-dill`. |
| `own_defines` | No | `[]` | The executable's own `defines`, which its `deps` edge made the environment of every dependency module (`executable_defines_transition`). The entry compiles with the same canonical list, then the `//dart:extra_dart_defines` flag, exactly as the modules did. |
| `native_assets` | No | `None` | The code-asset mapping (`native_assets.yaml`) the entry embeds, or None. The VM resolves each `@Native` asset of the linked program through it, as through a whole program's `--native-assets`. |
| `part_output` | No | `None` | Optional File receiving a relative symlink to the chosen shared part of a dependency (or an empty file when unused), or None to link a whole program. |

### Returns

The shared `base_dill` File if `link.use_base_dill` is True and a dependency
provides one, or None.

## `modular_executable_tools`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "modular_executable_tools")

modular_executable_tools(ctx, own_files, own_record, kernel_mode, resolved_assets = [], compile_flags = [], target_sdk = None, closure = None, own_defines = [], aot_link = False, module_info = None)
```

The tools an executable compiles its entry module with, or None when it compiles from sources.

A kernel executable (`dart_test`, `dart_binary(compile_mode = "kernel")`)
has one path: it compiles its entry module against the outlines of its
closure and links the modules. A shape that path cannot take fails the
build here, naming the target and every reason; nothing compiles the
program another way. The caller compiles with `modular_executable_kernel`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The executable's rule context, carrying `MODULAR_KERNEL_ATTRS` and `deps`. |
| `own_files` | Yes | — | The executable's own `.dart` files, its entry point first. |
| `own_record` | Yes | — | The executable's own `DartPackageInfo`, or None. |
| `kernel_mode` | Yes | — | Whether the executable links modules at all. False returns None: the program compiles from sources (an AOT binary). |
| `resolved_assets` | No | `[]` | The code assets resolved for the executable. A kernel executable embeds their mapping in its entry module (`modular_executable_kernel(native_assets = ...)`). |
| `compile_flags` | No | `[]` | The `dart_compile_flags` that no module compile takes. Each fails a kernel executable, naming the flag. |
| `target_sdk` | No | `None` | Optional `DartSdkInfo` that will execute the output kernel; defaults to `ctx.toolchains["//dart:toolchain_type"].dart_sdk_info`. |
| `closure` | No | `None` | Optional `executable_package`'s `closure`: the closure's records as a depset and the index of their owners, set only when the closure is clean (see `clean_closure`). Its records are then one per name with one root each, so they are consistent without a walk, and `modular_executable_kernel` takes `packages = None`. |
| `own_defines` | No | `[]` | Defines of the executable that its `deps` edge does NOT carry as configuration. No module took them, so any fails the build. The built-in rules pass none: their `deps` edge sets `executable_defines_transition`, and they hand their `defines` to `modular_executable_kernel` instead. A custom rule does the same. |
| `aot_link` | No | `False` | Whether this is an `exe`, `aot-snapshot` or `jit-snapshot` binary that opted into linking its modules (`link_modules`). That is a release path: a shape it cannot link (code assets, `dart_compile_flags`, any reason above) takes the program's sources instead, and this returns None. |
| `module_info` | No | `None` | Experimental. The provider that carries the dependencies' modules, as `dep_kernels_or_none` takes it; None for `DartKernelInfo`. |

### Returns

The struct from `find_kernel_module_tools`, or None. Its `entry_point`
is the struct from `entry_point_library` when a library in `deps` lists
`own_files[0]` (`main`), or None; `modular_executable_kernel` then
takes `main` from that library's module.

## `multi_root_uri`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "multi_root_uri")

multi_root_uri(short_path, scheme = "org-dartlang-root")
```

The multi-root URI for a path, or for a package root.

The URI is the shared stable URI of `common.bzl`, so the module compile and the
whole-program compile name a file the same way. The root package's empty
`lib_root` maps to the bare scheme root, which the scheme's roots resolve to the
exec root and the output directory.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `short_path` | Yes | — | A `File.short_path`, or a `DartPackageInfo.lib_root`. |
| `scheme` | No | `"org-dartlang-root"` | The multi-root URI scheme (`STABLE_SCHEME` by default). |

### Returns

The URI string, e.g. `org-dartlang-root:///pkg/a`.

## `native_assets_manifest`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "native_assets_manifest")

native_assets_manifest(ctx, assets, target, name, style = "relative", relative_to = None, relative_to_bundle = None, lib_dir = "", runfiles_prefix = "", bundle = True, bundle_path = None, format = "dart", bundle_hook_libraries_only = False)
```

Writes an app's native-assets manifest and bundles its libraries.

One action (`DartNativeAssets`) reads the code assets of every hook
output and `dart_code_asset` in `assets` and writes the mapping the
compiler embeds (`native_assets.yaml`, through `package:hooks_runner`'s
own `KernelAssets`), and copies each bundled library into one directory.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | A rule context with `_hook_runner` and the exec tools toolchain. |
| `assets` | Yes | — | depset of the closure's native-asset Files (`DartInfo.transitive_native_assets`). |
| `target` | Yes | — | The `<os>_<arch>` the app runs on. |
| `name` | Yes | — | Prefix of the declared outputs. |
| `style` | No | `"relative"` | How the manifest names a bundled library: `relative` (to `relative_to`), `basename` (the loader finds it by name, as a Flutter app's are), `runfiles` (`runfiles_prefix` + its path in the bundle) or `framework` (an Apple framework). |
| `relative_to` | No | `None` | Directory (exec path) a `relative` path starts from. |
| `relative_to_bundle` | No | `None` | Subdirectory inside `bundle_dir` used as `relative_to` when `relative_to` is omitted and `bundle` is True. |
| `lib_dir` | No | `""` | Subdirectory of the bundle the libraries go to. |
| `runfiles_prefix` | No | `""` | Prefix of a `runfiles` path. |
| `bundle` | No | `True` | Whether to copy the libraries (into `<name>.native_assets/`). |
| `bundle_path` | No | `None` | Where to declare the bundle directory instead, relative to the package. |
| `format` | No | `"dart"` | `dart` (`native_assets.yaml`, as `dart build` writes it) or `flutter` (`native_assets.json`, compact JSON as the Flutter tool writes it: a Flutter app's bundle carries it as `NativeAssetsManifest.json`). |
| `bundle_hook_libraries_only` | No | `False` | With `bundle`, copy only the libraries build hooks built; a `dart_code_asset`'s library, a File the caller embeds itself, is named in the manifest and left out of the bundle. Every bundled name is still checked for a clash (an iOS app embeds both kinds as frameworks, side by side). |

### Returns

`struct(manifest, bundle)`: the manifest File and the bundle directory
(None when `bundle` is false).

## `no_kernel_module`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "no_kernel_module")

no_kernel_module(reason = None)
```

The `DartKernelInfo` of a library that compiles no module and is not modular.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `reason` | No | `None` | Why, naming the library: what a kernel executable that reaches it reports when it fails. |

### Returns

A `DartKernelInfo` whose `modular` is False.

## `owned_package_records`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "owned_package_records")

owned_package_records(info)
```

Returns every `DartPackageInfo` record the `DartInfo` itself owns.

Most targets own exactly one package, and this returns it in a list.
A merged multi-package target (one `dart_library` over a pub dependency
cycle) owns one record per member package, and a facade owns none.

Reads `DartInfo.owned_packages`, which every constructor in
`dart_info.bzl` sets. A `DartInfo` built by hand — or by a producer from
before the field existed — carries none, so those fall back to the
single record `own_package_record` matches, or to empty when the target
contributes no package at all.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `info` | Yes | — | The `DartInfo` whose owned package records to list. |

### Returns

The owned `DartPackageInfo` records, in order.

## `package_of_source`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "package_of_source")

package_of_source(short_path, packages)
```

The `package_name` of the deepest `DartPackageInfo` whose `lib/` contains `short_path`, or None.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `short_path` | Yes | — | The source file's `File.short_path`. |
| `packages` | Yes | — | The `DartPackageInfo` records to search; the one with the deepest matching `lib/` wins. |

### Returns

The matching `package_name` string, or None.

## `parse_data_asset_ids`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "parse_data_asset_ids")

parse_data_asset_ids(label, ids)
```

Splits declared data asset ids into package and name.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `label` | Yes | — | The rule's label, for messages. |
| `ids` | Yes | — | The `data_assets` strings, each `package:<package>/<name>`. |

### Returns

`(assets, error)`: a list of `struct(package, name, id)` in declaration
order, and None; or None and an error string.

## `pinned_download`

*Macro*

```starlark
load("@rules_dart//dart:utils.bzl", "pinned_download")

pinned_download(ctx, sha256, **kwargs)
```

Fetches a file only when `sha256` pins it, like `ctx.download`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | A repository context or module-extension context. |
| `sha256` | Yes | — | Exactly 64 lowercase hex digits. Anything else — empty, short, uppercase, an SRI string, a conditional that evaluated to blank — fails the fetch with a message naming the URL. |
| `**kwargs` | No | — | Passed to `ctx.download` unchanged (`url`, `output`, `executable`, ...). Must not carry `sha256` or `integrity`. |

### Returns

What `ctx.download` returns.

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to Bazel `repository_ctx.download` (for example `headers` or `auth`).

## `pinned_download_and_extract`

*Macro*

```starlark
load("@rules_dart//dart:utils.bzl", "pinned_download_and_extract")

pinned_download_and_extract(ctx, sha256, **kwargs)
```

Fetches and extracts an archive only when `sha256` pins it.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | A repository context or module-extension context. |
| `sha256` | Yes | — | Exactly 64 lowercase hex digits. Anything else fails the fetch with a message naming the URL. |
| `**kwargs` | No | — | Passed to `ctx.download_and_extract` unchanged (`url`, `stripPrefix`, `type`, ...). Must not carry `sha256` or `integrity`. |

### Returns

What `ctx.download_and_extract` returns.

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to Bazel `repository_ctx.download_and_extract` (for example `strip_prefix` or `type`).

## `register_hook_actions`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "register_hook_actions")

register_hook_actions(ctx, hooks, package, dep_infos)
```

Registers the build hook compile and run of one package.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | A rule context with `BUILD_HOOK_ATTRS`, the exec tools toolchain and `BUILD_HOOK_FRAGMENTS`. |
| `hooks` | Yes | — | What `declare_hooks` returned, or None. |
| `package` | Yes | — | This package's `DartPackageInfo` record. |
| `dep_infos` | Yes | — | The `DartInfo` of each dependency. |

## `runfiles_path`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "runfiles_path")

runfiles_path(f, workspace_name)
```

Convert a File to its runfiles-relative path.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `f` | Yes | — | The `File` whose runfiles path is wanted; its `short_path` decides the result. |
| `workspace_name` | Yes | — | The workspace name (ctx.workspace_name). |

### Returns

The runfiles-relative path string.

## `shared_source_scan_needed`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "shared_source_scan_needed")

shared_source_scan_needed(dep_infos, own_paths)
```

Whether a program has to expand its closure's sources to find one that two targets list.

`duplicated_source_owners` reads every source of the closure, once per
program. When the closure of the program's dependencies is clean
(`clean_closure`), the only source it can find is one of the program's own
files that lies in a closure package's `lib/` (see `_clean_own_in_lib`),
which the closure's owner keys answer without the walk. A program whose
closure is not clean, or carries no facts, takes the walk.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `dep_infos` | Yes | — | The `DartInfo` of each of the program's dependencies, None for a dependency without one. |
| `own_paths` | Yes | — | The `short_path` of each of the program's own sources, less a `main` a library in `deps` lists (`entry_point_library`). |

### Returns

False when no source of the closure can have two owners; True when the
caller has to run `duplicated_source_owners`.

## `stable_entry_path`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "stable_entry_path")

stable_entry_path(ctx, exec_path)
```

Returns the stable path of an entrypoint given by its exec path.

The entrypoint may be a generated file, so its exec path begins with the
bin root; that prefix is what the scheme's second root supplies, and is
removed here.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The rule context, for its bin directory. |
| `exec_path` | Yes | — | The entrypoint's exec-root-relative path. |

### Returns

The path to append to `STABLE_SCHEME:///`.

## `stable_path`

*Function*

```starlark
load("@rules_dart//dart:utils.bzl", "stable_path")

stable_path(path)
```

Returns the path a stable URI names, for a `short_path` or an exec path.

A file from another repository has the short path `../repo/x`, and lives at
`external/repo/x` under the exec root, where the scheme's roots look.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `path` | Yes | — | A `short_path`, or an exec-root-relative path without the bin root. |

### Returns

The path with a leading `../` replaced by `external/`.
