# `@rules_flutter//flutter:utils.bzl`

[API reference](README.md)

Public compile helpers for downstream rules.

What `flutter_application` compiles with, published the way
`@rules_dart//dart:utils.bzl` publishes its helpers: a rule in another module
composes its own kernel compile over these with nothing but public loads.

```starlark
load(
    "@rules_flutter//flutter:utils.bzl",
    "FLUTTER_KERNEL_COMPILE_ATTRS",
    "FLUTTER_KERNEL_COMPILE_TOOLCHAINS",
    "compile_package_config",
    "flutter_kernel_compile_action",
    "flutter_kernel_compile_tools",
    "flutter_kernel_dills",
    "flutter_kernel_options",
    "flutter_kernel_outputs",
    "flutter_kernel_sources",
)

def _my_compile_impl(ctx):
    tools = flutter_kernel_compile_tools(ctx)
    pc = compile_package_config(ctx, packages, all_srcs)
    output = ctx.actions.declare_file(ctx.label.name + ".dill")
    flutter_kernel_compile_action(
        ctx,
        tools,
        flutter_kernel_sources(
            main = ctx.file.main,
            srcs = pc.srcs,
            package_config = pc.config_file,
        ),
        flutter_kernel_outputs(output = output),
        flutter_kernel_options(),
        flutter_kernel_dills(),
    )
    return [DefaultInfo(files = depset([output]))]

my_compile = rule(
    implementation = _my_compile_impl,
    attrs = {
        "main": attr.label(mandatory = True, allow_single_file = [".dart"]),
        "srcs": attr.label_list(allow_files = [".dart"]),
        "deps": attr.label_list(providers = [DartInfo]),
    } | FLUTTER_KERNEL_COMPILE_ATTRS,
    toolchains = FLUTTER_KERNEL_COMPILE_TOOLCHAINS,
)
```

Stability note: these helpers are stable for external use. `flutter_kernel_compile_action`
takes grouped parameter objects: `flutter_kernel_sources(...)` for what the
compile reads, `flutter_kernel_outputs(...)` for what it writes,
`flutter_kernel_options(...)` for how it runs, and `flutter_kernel_dills(...)`
for the precompiled dills it builds on. The full call is
`flutter_kernel_compile_action(ctx, tools, sources, outputs, options, dills)`
with an optional trailing `resource_set`; the flat keyword call shape is gone.
Two defaults changed once, and those calls' argv and action keys change with
them: an omitted `entrypoint_uri` now compiles the entrypoint's stable
`org-dartlang-app:///` URI instead of its exec path, and
`compile_package_config` writes `org-dartlang-app:///` rootUris instead of
exec-root-relative ones. The minimal example above is itself a tested
shape: `//flutter/tests:compile_api_test_docstring_example` instantiates this
exact call, and `//flutter/tests:compile_api_test_full_argv` pins the resulting
action's full argv element for element.

Reproducibility guarantee: a kernel compiled through these helpers embeds no
absolute host path. `compile_package_config` names every package root under
`org-dartlang-app:///`, and `flutter_kernel_compile_action` compiles the
entrypoint under that same scheme unless given an explicit `entrypoint_uri`,
so the `.dill` is byte-identical across output bases, machines and runs —
the same URIs the stock `flutter_test` kernel carries. Existing callers get
this without code changes: a bootstrap importing its suite by the documented
relative `"../" * depth` climb keeps working — URI resolution drops excess
`..` segments at the scheme root, so the climb lands on the staged source —
as `e2e/hello_world/custom_test_kernel.bzl` exercises.

Allowed `vm_flags` (Dart VM flags before the snapshot): heap/GC sizing, each
spelled `--name=<integer>` (`--old-gen-heap-size`,
`--new-gen-semi-initial-size` and `--new-gen-semi-max-size` in megabytes,
`--new-gen-garbage-threshold`, `--new-gen-growth-factor`), and bare
diagnostics (`--enable-asserts`, `--verbose-gc`, `--concurrent-mark`,
`--concurrent-sweep`). Anything else — notably `--packages`, `--platform`,
`--*-dill`, `--native-assets`, `--timeline-recorder`, `--snapshot*`,
`--observe`, `--dfe` — fails the build at analysis, as does any
`extra_flags` entry outside the allow-list (`--incremental`,
`--track-widget-creation`, `--target-os <os>` and
`--delete-tostring-package-uri=<uri>`, which read no file), and any
spelling of `--[no-]print-incremental-dependencies` (the compile controls
the dependency report it verifies). The compile
guard takes every allowed read from a manifest of declared files, never from
the argv, so a smuggled flag cannot widen what the compile may read.

## Contents

- [`flutter_kernel_module_aspect`](#flutter_kernel_module_aspect)
- [`FlutterKernelModuleInfo`](#flutterkernelmoduleinfo)
- [`compile_package_config`](#compile_package_config)
- [`flutter_kernel_compile_action`](#flutter_kernel_compile_action)
- [`flutter_kernel_compile_tools`](#flutter_kernel_compile_tools)
- [`flutter_kernel_dills`](#flutter_kernel_dills)
- [`flutter_kernel_options`](#flutter_kernel_options)
- [`flutter_kernel_outputs`](#flutter_kernel_outputs)
- [`flutter_kernel_sources`](#flutter_kernel_sources)
- [`flutter_modular_app_kernel`](#flutter_modular_app_kernel)
- [`flutter_modular_test_kernel`](#flutter_modular_test_kernel)
- [`flutter_test_bootstrap`](#flutter_test_bootstrap)

## `flutter_kernel_module_aspect`

*Aspect*

```starlark
load("@rules_flutter//flutter:utils.bzl", "flutter_kernel_module_aspect")
```

Compiles each DartInfo library in a dependency closure into a modular .flutter.kmod directory.

## `FlutterKernelModuleInfo`

*Provider*

```starlark
load("@rules_flutter//flutter:utils.bzl", "FlutterKernelModuleInfo")
```

Modular Flutter kernel info for a DartInfo target.

### Fields

| Field | Description |
| --- | --- |
| `kernel_info` | DartKernelInfo compiled for the Flutter target and patched SDK. |
| `flutter_tracked` | Whether the closure's SDK `flutter` module compiled with `--track-widget-creation`, or None when the closure has no `flutter`. |
| `test_snapshot` | File or None: directory holding the snapshot of `base_dill` (with `platform_kernel_dill`), or None. |
| `registrant_twins` | Deprecated: always None; package:flutter now compiles once with the registrant define. |
| `recipes` | An application's debug modules only: a postorder depset of the closure's module recipes, from which the application fixes each module up for its flavour (`flavour_module_kernels`). |
| `recipe_id` | The id of this target's recipe in `recipes`, or None. |
| `root_anchors` | list[File]: one outline `File` for each output folder of the closure that is not the one of this module's own `koutline`; for a header-only module (`koutline == None`) for each folder. Empty for a compiled module whose closure lies in one folder. |
| `transitive_source_texts` | depset[File]: the source texts of the closure's modules (`kernel_link_action`'s `texts`); empty when they hold none or carry their own. |
| `dep_part` | struct or None: The shared part (`part` or `dep_part`) with the most sources among this library's direct dependencies built in the same configuration. None when both `//flutter:flutter_test_part` and `@rules_dart//dart:shared_test_part` are off, on Windows, for `package:test` or a `package:flutter_test` base package, or when no direct dependency has one in this configuration. Optional: read with `getattr(..., None)`. |

## `compile_package_config`

*Function*

```starlark
load("@rules_flutter//flutter:utils.bzl", "compile_package_config")

compile_package_config(ctx, packages, all_srcs, extra_roots = {})
```

Write a multi-root `package_config.json` under `APP_SCHEME`, copying no sources.

Every package's `rootUri` is `org-dartlang-app:///<stable_path>`, which
`flutter_kernel_compile_action` resolves across the roots `in_place_roots`
gives, via `--filesystem-root` and `--filesystem-scheme org-dartlang-app`.
Sources in the source tree and generated siblings (`.g.dart`, `.freezed.dart`)
in `bazel-out` resolve under one `package:` URI where they are, by workspace
path, so the compiled `.dill` embeds stable
`org-dartlang-app:///` URIs instead of machine-specific sandbox `file://`
paths. The same generator backs `compile_kernel_package_config`, so a
public custom pipeline and the stock rules emit the same entries, and the
dill is byte-identical across output bases, machines and runs.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The rule context. |
| `packages` | Yes | — | List of `DartPackageInfo` (already synthesized via `synthesize_app_package` when applicable). |
| `all_srcs` | Yes | — | Flat list of transitive source Files; should include the app's own `main`, so the entrypoint resolves through the roots. |
| `extra_roots` | No | `{}` | Optional dict of package name to exec-root-relative root, for packages with no sources in `all_srcs` (flutter, flutter_test, sky_engine from the toolchain) so they still get entries. Only the keys keep a package; a package some file names keeps the root its record states (a root found from the files wins), while a sourceless one is re-rooted at the given value under the stable scheme. Every value is validated at analysis — an absolute, empty, or `..`-escaping root fails the build naming the package and the value. The caller must also make those roots' files action inputs — an entry whose files the compile action did not declare resolves nowhere at compile time under the sandbox (the compile fails there); unsandboxed the compiler reads it off the exec root and the post-compile read-set check refuses the undeclared read. |

### Returns

`struct(config_file, srcs, packages)` — `srcs` and `packages` are the
values to feed the compile action.

## `flutter_kernel_compile_action`

*Function*

```starlark
load("@rules_flutter//flutter:utils.bzl", "flutter_kernel_compile_action")

flutter_kernel_compile_action(ctx, tools, sources, outputs, options, dills, resource_set = None)
```

Creates a Flutter kernel compilation action.

Invokes the frontend_server via dartaotruntime to compile Dart sources
to a kernel .dill file using Flutter's patched platform SDK.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The rule context. |
| `tools` | Yes | — | The struct from `flutter_kernel_compile_tools`: the `dartaotruntime` executable, the `kernel_filter` guard, the `frontend_server` snapshot and the platform dill to compile against. |
| `sources` | Yes | — | The struct from `flutter_kernel_sources`: what the compile reads and resolves. |
| `outputs` | Yes | — | The struct from `flutter_kernel_outputs`: what the compile produces. |
| `options` | Yes | — | The struct from `flutter_kernel_options`: how the compile runs. |
| `dills` | Yes | — | The struct from `flutter_kernel_dills`: the precompiled dills the compile builds on, if any. |
| `resource_set` | No | `None` | Optional value passed to `ctx.actions.run(resource_set = ...)`: the CPU and memory that Bazel counts for the compile. By default an AOT compile books 400 MB and 0.3 MB per input, and any other has Bazel's own default. |

## `flutter_kernel_compile_tools`

*Function*

```starlark
load("@rules_flutter//flutter:utils.bzl", "flutter_kernel_compile_tools")

flutter_kernel_compile_tools(ctx, product = False)
```

Resolves the tool Files a `flutter_kernel_compile_action` call needs.

For a rule in another module composing over `@rules_flutter//flutter:utils.bzl`
— the Flutter half of what rules_dart publishes as `find_kernel_module_tools`.
The rule declares `FLUTTER_KERNEL_COMPILE_ATTRS` in its `attrs` and
`FLUTTER_KERNEL_COMPILE_TOOLCHAINS` in its `toolchains`, then calls this
and threads the struct into `flutter_kernel_compile_action`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The caller rule's context. |
| `product` | No | `False` | When True, `platform_dill` is the release `platform_strong_product.dill`; otherwise the debug `platform_strong.dill`. A True caller needs the product-tools sub-toolchain resolved (it is in `FLUTTER_KERNEL_COMPILE_TOOLCHAINS`). |

### Returns

struct with `dartaotruntime`, `kernel_filter_tool`, `frontend_server`
  and `platform_dill`.

## `flutter_kernel_dills`

*Function*

```starlark
load("@rules_flutter//flutter:utils.bzl", "flutter_kernel_dills")

flutter_kernel_dills(from_dill = None, import_dill = None)
```

The precompiled dills a Flutter kernel compile builds on, if any.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `from_dill` | No | `None` | Optional pre-linked modular `.dill` File passed via `--from-dill` to initialize `frontend_server` without re-parsing transitive sources. When set, only `main` is declared as a source; the rest arrives through the dill. |
| `import_dill` | No | `None` | Optional pre-compiled summary `.dill` File passed via `--import-dill=<path>` and added to the action inputs. Libraries arriving through it are compiled, declared inputs — not sources — so the read-set check and the directive guard accept them while still refusing undeclared source reads beside them. |

### Returns

A struct with those fields.

## `flutter_kernel_options`

*Function*

```starlark
load("@rules_flutter//flutter:utils.bzl", "flutter_kernel_options")

flutter_kernel_options(aot = False, defines = [], define_flagfiles = [], extra_flags = [], target = "flutter", vm_flags = [])
```

How a Flutter kernel compile runs.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `aot` | No | `False` | If True, compile for AOT (adds `--aot` `--tfa` flags). |
| `defines` | No | `[]` | Environment declarations; each entry becomes a `-D` flag. Each entry must be single-line: a line break would split the worker's param file into extra argv elements. |
| `define_flagfiles` | No | `[]` | Files of environment declarations, each line an already-spelled `-Dname=value` argument. Each `File` is added to the compiler argv as `@<path>` before the `defines` flags, so a `-D` of the same key wins, and is declared as an action input; its contents are never read at analysis. `kernel_filter` and the incremental worker expand the files recursively and refuse a line that is not a `-D` argument. |
| `extra_flags` | No | `[]` | Additional `frontend_server` flags: `--incremental`, `--track-widget-creation`, `--target-os <os>` (for `android`, `ios`, `linux`, `macos`, `windows`), and `--delete-tostring-package-uri=<uri>` (with a `dart:` or `package:` URI), which read no file and cannot change which files the compile reads. Any other flag fails the build at analysis — with a more specific message for a flag naming a file the compile does not declare (`--packages`, `--platform`, `--filesystem-root`, `--source`, `--native-assets`, `--recorded-uses`, `--from-dill`, `--import-dill`, `--output-dill` and similar) and for any spelling of `--[no-]print-incremental-dependencies` (the compile controls the dependency report it verifies). Each entry must be single-line, like every other argv-bound string. |
| `target` | No | `"flutter"` | Frontend server target model (`"flutter"` or `"dartdevc"` for web). |
| `vm_flags` | No | `[]` | Optional Dart VM flags placed right after `dartaotruntime`, before the `frontend_server` snapshot (e.g. `--old-gen-heap-size=4096`). Only side-effect-free tuning is allowed: heap/GC sizing (`--old-gen-heap-size`, `--new-gen-semi-initial-size` and `--new-gen-semi-max-size` in megabytes, `--new-gen-garbage-threshold` in percent, `--new-gen-growth-factor`, each `--name=<integer>`; the VM takes a size beyond the address space as no limit) and bare diagnostics (`--enable-asserts`, `--verbose-gc`, `--concurrent-mark`, `--concurrent-sweep`). Every entry must be a `--flag` from that list (a bare `--` or anything else fails the build); flags naming files or side effects (`--packages`, `--*-dill`, `--platform`, `--native-assets`, `--timeline-recorder`, `--snapshot*` and similar) fail at analysis. The allow-list is enforced here, and `kernel_filter` additionally takes every allowed read from its manifest — never from the argv — so a smuggled flag cannot widen what the compile may read. |

### Returns

A struct with those fields.

## `flutter_kernel_outputs`

*Function*

```starlark
load("@rules_flutter//flutter:utils.bzl", "flutter_kernel_outputs")

flutter_kernel_outputs(output, recorded_uses = None)
```

What a Flutter kernel compile produces.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `output` | Yes | — | The output `.dill` File to produce. |
| `recorded_uses` | No | `None` | Optional declared File the compiler writes the `@RecordUse` uses that survive tree-shaking to (`--recorded-uses`), the input of package link hooks. Only an AOT compile records; a JIT compile writes an empty file. |

### Returns

A struct with those fields.

## `flutter_kernel_sources`

*Function*

```starlark
load("@rules_flutter//flutter:utils.bzl", "flutter_kernel_sources")

flutter_kernel_sources(main, srcs, package_config, entrypoint_uri = None, filesystem_roots = [], native_assets_manifest = None, dart_plugin_registrant_uri = None)
```

What a Flutter kernel compile reads and resolves.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `main` | Yes | — | The entrypoint `.dart` source File. Always an action input and used for the progress message; it is *not* automatically the string handed to `frontend_server` — see `entrypoint_uri`. |
| `srcs` | Yes | — | List of all source Files (direct + transitive). |
| `package_config` | Yes | — | The `package_config.json` File. |
| `entrypoint_uri` | No | `None` | The string `frontend_server` compiles as the root library, which fixes that library's `importUri` in the kernel. When None (the default), the entrypoint is `main`'s stable `org-dartlang-app:///` URI, so the compiled `.dill` embeds no sandbox path and is byte-identical across output bases, machines and runs. Pass an explicit `package:` URI (resolved via `package_config`) instead when the entrypoint must key under a package name — this is required for hot reload, because `reloadSources` only applies a delta when the dev tool's incremental dill keys the library by the *same* URI as the running program. |
| `filesystem_roots` | No | `[]` | Extra exec-root-relative directories mounted under `APP_SCHEME` after the generated inputs' output directories and the exec root (`.`), which the compile always mounts: sources and generated files are declared as themselves and read in place. Undeclared files are visible through the exec root under local and worker strategies, so hermeticity rests on three layers rather than invisibility — the directive guard before the compile, the frontend's dependency report verified against the declared-inputs manifest after it, and the sandbox (or remote execution) exposing only declared inputs. Every entry is validated at analysis like `extra_roots` — an absolute, empty, or `..`-escaping root fails the build naming the target, the parameter and the value — and must be single-line. (`"."` entries are dropped: the exec root is already mounted.) |
| `native_assets_manifest` | No | `None` | Optional `native_assets.json` File. Passed to the `frontend_server` via `--native-assets`. The frontend server embeds the manifest into the resulting kernel so the engine can resolve `package:` Native Assets at runtime. |
| `dart_plugin_registrant_uri` | No | `None` | Optional `APP_SCHEME` URI of the generated plugin registrant (`app_scheme_location`). When set, the registrant is compiled into the kernel as an extra source and advertised via `-Dflutter.dart_plugin_registrant=` so the engine invokes `_PluginRegistrant.register()` before main() on every root-isolate launch (including hot restart). The multi-root scheme keeps the library's importUri identical to the define regardless of sandbox location — the engine matches them by exact string equality. |

### Returns

A struct with those fields.

## `flutter_modular_app_kernel`

*Function*

```starlark
load("@rules_flutter//flutter:utils.bzl", "flutter_modular_app_kernel")

flutter_modular_app_kernel(ctx, main, package_name, srcs, deps, output, use_base_dill = False)
```

Compile a custom modular app kernel: the app's own sources, then link.

The modular sibling of the whole-program app compile: synthesizes the
`package:<package_name>/` mapping for `main`/`srcs`, compiles them as one
entry module against the dependency outlines, and links everything with the
debug `platform_kernel_dill` prepended. A body-only edit to a library then
recompiles only that library's module plus the entry/link actions.

By default the link is complete. With `use_base_dill = True` the kernel
delta-links against a shared base dill when a dependency provides one, and
the returned base dill must be kept alongside the kernel at run time.

A complete calling rule (this exact shape is a built target in
`e2e/hello_world` — see `custom_modular_test_kernel.bzl` there):

```starlark
load(
    "@rules_flutter//flutter:utils.bzl",
    "FLUTTER_MODULAR_KERNEL_ATTRS",
    "FLUTTER_MODULAR_KERNEL_TOOLCHAINS",
    "flutter_modular_app_kernel",
)

def _my_modular_app_impl(ctx):
    kernel_dill = ctx.actions.declare_file(ctx.label.name + ".dill")
    flutter_modular_app_kernel(
        ctx,
        main = ctx.file.main,
        package_name = "my_pkg",
        srcs = ctx.files.srcs,
        deps = ctx.attr.deps,
        output = kernel_dill,
    )
    return [DefaultInfo(files = depset([kernel_dill]))]

my_modular_app = rule(
    implementation = _my_modular_app_impl,
    attrs = {
        "main": attr.label(mandatory = True, allow_single_file = [".dart"]),
        "srcs": attr.label_list(allow_files = [".dart"]),
    } | FLUTTER_MODULAR_KERNEL_ATTRS,
    toolchains = FLUTTER_MODULAR_KERNEL_TOOLCHAINS,
)
```

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The calling rule's context. |
| `main` | Yes | — | The app's entry-point File. |
| `package_name` | Yes | — | The `package:` name `main`/`srcs` are reachable under. |
| `srcs` | Yes | — | The app's own `.dart` Files (may include `main`). |
| `deps` | Yes | — | The calling target's dependency Targets (`ctx.attr.deps`). |
| `output` | Yes | — | The already-declared linked app `.dill` File to produce. |
| `use_base_dill` | No | `False` | When True, delta-link against the shared base dill and return it; otherwise link a complete kernel and return None. |

### Returns

The shared `base_dill` File if `use_base_dill` is True and a dependency
  provides one, or None.

## `flutter_modular_test_kernel`

*Function*

```starlark
load("@rules_flutter//flutter:utils.bzl", "flutter_modular_test_kernel")

flutter_modular_test_kernel(ctx, test_uri, deps, output, use_base_dill = False)
```

Compile a custom modular test kernel runnable by `flutter_prebuilt_test`.

The modular sibling of `flutter_test_bootstrap` + `flutter_kernel_compile_action`:
writes the same test bootstrap (plus the golden comparator when the closure
carries `package:flutter_test`), compiles it as one entry module against the
dependency outlines, and links it. A body-only edit to a library then
recompiles only that library's module plus the entry/link actions — never
the whole program.

By default the link is complete: every reachable module lands in `output`,
which runs under `flutter_prebuilt_test(dill = ...)` with no `base_dill`.
With `use_base_dill = True` the kernel delta-links against the shared
`flutter_test` base dill instead — worthwhile when many test targets share
one SDK base, since each per-test dill stays small — and the returned base
dill must reach `flutter_prebuilt_test`'s `base_dill`: the delta is
incomplete without it and `flutter_tester` aborts before connecting when
it is missing.

A complete calling rule (this exact shape is a built-and-run target in
`e2e/hello_world` — see `custom_modular_test_kernel.bzl` there):

```starlark
load(
    "@rules_flutter//flutter:utils.bzl",
    "FLUTTER_MODULAR_KERNEL_ATTRS",
    "FLUTTER_MODULAR_KERNEL_TOOLCHAINS",
    "FLUTTER_TEST_BOOTSTRAP_ATTRS",
    "flutter_modular_test_kernel",
)

def _my_modular_test_impl(ctx):
    kernel_dill = ctx.actions.declare_file(ctx.label.name + ".dill")
    base_dill = flutter_modular_test_kernel(
        ctx,
        test_uri = "package:my_pkg/widget_test.dart",
        deps = ctx.attr.deps,
        output = kernel_dill,
    )
    return [
        DefaultInfo(files = depset([kernel_dill])),
        # The kernel links no base dill when no dependency carries one, so
        # `test_base_kernel` is empty rather than absent then — the same
        # shape a `flutter_test` that linked no base dill exposes.
        OutputGroupInfo(
            test_kernel = depset([kernel_dill]),
            test_base_kernel = depset([base_dill]) if base_dill else depset(),
        ),
    ]

my_modular_test = rule(
    implementation = _my_modular_test_impl,
    attrs = {} | FLUTTER_MODULAR_KERNEL_ATTRS | FLUTTER_TEST_BOOTSTRAP_ATTRS,
    toolchains = FLUTTER_MODULAR_KERNEL_TOOLCHAINS,
)
```

Then point a `flutter_prebuilt_test` at the `test_kernel` / `test_base_kernel`
output groups. `deps` comes from `FLUTTER_MODULAR_KERNEL_ATTRS` (with
`flutter_kernel_module_aspect` applied), so the rule declares no `deps` of
its own; merge `FLUTTER_TEST_BOOTSTRAP_ATTRS` for the golden comparator.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The calling rule's context. |
| `test_uri` | Yes | — | The `package:` URI of the test library the bootstrap imports. |
| `deps` | Yes | — | The calling target's dependency Targets (`ctx.attr.deps`). |
| `output` | Yes | — | The already-declared linked test `.dill` File to produce. |
| `use_base_dill` | No | `False` | When True, delta-link against the shared `flutter_test` base dill and return it; otherwise link a complete kernel and return None. |

### Returns

The `base_dill` File linked against when `use_base_dill` is True and a
  dependency provides one (feed it to `flutter_prebuilt_test`'s
  `base_dill`), or `None` — always `None` with the default complete link.

## `flutter_test_bootstrap`

*Function*

```starlark
load("@rules_flutter//flutter:utils.bzl", "flutter_test_bootstrap")

flutter_test_bootstrap(ctx, test_main_uri, output)
```

Write the bootstrap library a prebuilt test kernel is compiled from.

The same bootstrap `flutter_test` compiles into its own test kernel: a
generated entry point that imports the test at `test_main_uri`, registers
it with `package:test_api`'s `RemoteListener`, and dials the test harness
back over a WebSocket. A kernel compiled from anything else does not speak
the harness protocol, so a `flutter_prebuilt_test` over it fails to
connect rather than running zero tests.

When the calling target's `deps` expose `package:flutter_test`, the golden
comparator is staged next to `output` and imported by the bootstrap, as in
`flutter_test`. That needs `FLUTTER_TEST_BOOTSTRAP_ATTRS` merged into the
calling rule's attrs; without it — or with only `package:test_api` in
`deps` — the bootstrap carries no golden block. Either way the harness, tag
and JUnit handling match `flutter_test`'s.

A suite outside any `lib/` has no `package:` URI to import it by. Name it
by path from the bootstrap instead — climb out of the bootstrap's directory,
then descend to the suite's exec-root-relative path — as
`e2e/hello_world/custom_test_kernel.bzl` does:

```starlark
bootstrap = ctx.actions.declare_file(ctx.label.name + "_bootstrap.dart")
test_main_uri = "../" * len(bootstrap.path.split("/")[:-1]) + ctx.file.main.path
comparator = flutter_test_bootstrap(ctx, test_main_uri, bootstrap)
srcs = [bootstrap] + ([comparator] if comparator else [])
pc = compile_package_config(ctx, packages, srcs + all_test_srcs)
flutter_kernel_compile_action(
    ctx,
    tools,
    flutter_kernel_sources(
        main = bootstrap,
        srcs = pc.srcs,
        package_config = pc.config_file,
    ),
    flutter_kernel_outputs(output = kernel_dill),
    flutter_kernel_options(),
    flutter_kernel_dills(),
)
```

Then run the resulting dill under `flutter_prebuilt_test`.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `ctx` | Yes | — | The calling rule's context. Reads the calling target's `deps` for `package:flutter_test`, and the `_golden_comparator_src` file when the rule merges `FLUTTER_TEST_BOOTSTRAP_ATTRS`. |
| `test_main_uri` | Yes | — | Import URI from the bootstrap to the test entrypoint. |
| `output` | Yes | — | The already-declared bootstrap `.dart` File to write. |

### Returns

The staged golden comparator File, or None. Pass it to the kernel
  compile alongside the bootstrap when present.
