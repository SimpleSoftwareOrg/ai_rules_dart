"""Modular kernel compilation for `dart_library`, `dart_binary(compile_mode = "kernel")`, and `dart_test`.

Whole-program compilation puts every package in an executable's closure into that
executable's own kernel. With 30 tests, `package:test` is compiled 30 times, and a
one-line edit in a leaf library recompiles every test that reaches it.

Every `dart_test`, `dart_binary(compile_mode = "kernel")` and linked
`dart_binary` in `exe`, `aot-snapshot` or `jit-snapshot` mode compiles this way,
splitting the work along `dart_library` boundaries; a binary compiles from
sources when `link_modules = False` or it is otherwise ineligible, and
`modular_kernel = False` compiles a `kernel` binary from sources (the rule set's
own tools). Each library
compiles its own sources into a module: a `.kmod` directory of one kernel per
component of its sources (without the source text), a `.koutline` directory
holding the module's outline, which is what a dependant compiles against, and an
index in each. The outline is the compiled module without executable code; a
class that can be used as a mixin (`mixin`, `mixin class`, and every class in a
library whose language version is below 3.0) stays whole in it. Both are written
by the module compiler, a program built on the SDK's own front end at the tag of
the SDK that runs it (see `module_compiler.bzl`), so nothing in the rules reads
or writes the kernel format. An executable compiles only its entry module, and
links the `.kmod` kernels it reaches through the indexes, in dependency order,
which the VM runs as one program. A kernel nothing reaches is never linked.

A module's package config names every package by a multi-root URI,
`org-dartlang-root:///<path>`. The compiler resolves that against the source tree
and the output tree alike, so a package split between the two (a generated
part) is read where it lies and never copied.

A module compiles the sources its library declares that compile for the target.
The module compiler decides which those are from the front end's own result: a
library that does not compile (it imports a `dart:` library the VM lacks, say),
one that imports a library no dependency module defines, and every library that
imports one of those are left out, and the module compiles once more with exactly
the libraries it keeps. The sources left out are listed, with the reason, in the
module's `.vm_excluded.txt` sidecar and in its outline directory, which stages
them. An executable whose entry module reaches one compiles it from source, so it
fails exactly as a whole-program compile would when the VM cannot run it, and
names the module that left it out and why. An import of a file that is not a
declared input is not a reason to leave a library out: it fails the module.

A kernel executable has one path: its entry module and the link. A shape that
path cannot take fails the build where it is found, naming the target and the
reason, rather than compiling the program another way. The actions are built
only when a consumer needs them, so a library used only by AOT binaries never
compiles its module.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//dart:providers.bzl", "DartInfo", _DartKernelInfo = "DartKernelInfo")
load("//dart/private:aot_tool.bzl", "AOT_WORKER_VM_FLAGS", "aot_tool_launch")
load(
    "//dart/private:build_settings.bzl",
    "EXECUTABLE_DEFINES_ATTRS",
    "EXTRA_DART_DEFINES_ATTR",
    "LIBRARY_VM_MODULES_ATTR",
    "REFUSED_DART_LIBRARIES_ATTR",
    "canonical_dart_defines",
    "executable_dart_defines",
    "library_vm_modules_enabled",
    "resolve_compile_mode",
    "resolve_link_modules",
    "validate_dart_defines",
    _global_dart_defines = "global_dart_defines",
)
load("//dart/private:closure_facts.bzl", "clean_closure", "closure_facts", "lib_roots_of", "root_key", "roots_containing")
load(
    "//dart/private:common.bzl",
    "STABLE_SCHEME",
    "collect_transitive_srcs",
    "generate_stable_package_config",
    "owned_package_records",
    "runfiles_path",
    "sdk_path_from_dart",
    "stable_path",
    "writable_home_env",
)
load("//dart/private:dart_info.bzl", "package_lib_prefix")
load("//dart/private:entry_point.bzl", "entry_point_library", "entry_sources_from_library")
load("//dart/private:kernel_exec_link.bzl", "exec_base_dill", "exec_link_closure")
load(
    "//dart/private:kernel_library_state.bzl",
    "DartKernelCycleInfo",
    "DartTestModuleInfo",
    "LAYERING_FEATURE",
    "LIBRARY_DIGESTS_FEATURE",
    "add_package_records",
    "direct_package_records",
    "direct_packages",
    "lib_has_cross",
    "lib_kernel_base",
    "lib_kernel_facade",
    "lib_kernel_fast_state",
    "lib_kernel_graph",
    "lib_kernel_needs_graph",
    "lib_kernel_plain_srcs",
    "lib_owns_compatible",
    "library_module_inputs",
    "own_packages",
)
load(
    "//dart/private:kernel_params.bzl",
    "CLOSED_OUTLINES_ATTR",
    "DART_TEST_PART_ATTR",
    "SHARED_TEST_PART_ATTR",
    "VM_PRODUCT_ATTR",
    "kernel_compile_settings",
    "kernel_module_inputs",
    "kernel_module_options",
    "kernel_module_outputs",
    "library_closed_outlines",
    "library_kernel_options",
    "library_kernel_sources",
    "library_vm_product",
    "shared_test_part_enabled",
)
load("//dart/private:prebuilt_tools.bzl", "PrebuiltToolAbiInfo")
load("//dart/private:worker_requirements.bzl", "worker_requirements")

visibility(["//dart/..."])

# The `org-dartlang-root` scheme `--multi-root` maps onto the exec root (`.`) and
# the output directory (`ctx.bin_dir`). Its URIs are the exec-root-relative paths
# a `File.short_path` already gives, so no path is copied or rewritten to make a
# generated file reachable.

_TOOLCHAIN_TYPE = Label("//dart:toolchain_type")
EXEC_TOOLS_TOOLCHAIN = Label("//dart:exec_tools_toolchain_type")

DartKernelInfo = _DartKernelInfo

def _kernel_link_for_mode(compile_mode, modular_kernel):
    if compile_mode in ("kernel", "exe", "aot-snapshot", "jit-snapshot", "auto") and modular_kernel:
        return Label("@rules_dart_tools//:kernel_link")
    return None

# The link tool. `dart_library` takes these (its module), `dart_test` takes
# `MODULAR_KERNEL_ATTRS`, and `dart_binary` takes `BINARY_MODULAR_KERNEL_ATTRS`
# (which resolves the link tool only for the modes that link modules, `kernel`,
# `exe`, `aot-snapshot` and `jit-snapshot`, and only when `modular_kernel` is
# on: the tools set it to `False`, so none depends on itself).
#
# The module compiler is not an attribute: it is built per SDK and comes with the
# exec tools toolchain (`DartSdkInfo.module_compiler`).
KERNEL_MODULE_ATTRS = {
    "_kernel_link": attr.label(
        doc = "The tool that links an executable's kernel from the kernels its entry reaches. See `kernel_link.dart`.",
        default = Label("@rules_dart_tools//:kernel_link"),
        executable = True,
        cfg = "exec",
    ),
} | VM_PRODUCT_ATTR | CLOSED_OUTLINES_ATTR | SHARED_TEST_PART_ATTR | EXECUTABLE_DEFINES_ATTRS | REFUSED_DART_LIBRARIES_ATTR

MODULAR_KERNEL_ATTRS = dict(KERNEL_MODULE_ATTRS)

BINARY_MODULAR_KERNEL_ATTRS = {
    "modular_kernel": attr.bool(
        default = True,
        doc = "Internal. Whether `compile_mode = \"kernel\"` compiles as kernel modules linked into one kernel (`exe`, `aot-snapshot` and `jit-snapshot` compile from sources unless `link_modules = True` opts them in, see `compile_mode`). `True` by default; a shape the modules cannot take then fails the build, naming the reason. `False` compiles the whole program from sources with `gen_kernel`: only the rule set's own tools do, because the link tool cannot link itself.",
    ),
    "_kernel_link": attr.label(
        doc = "The tool that links an executable's kernel from the kernels its entry reaches, when `compile_mode` is `kernel`, `exe`, `aot-snapshot` or `jit-snapshot`.",
        default = _kernel_link_for_mode,
        executable = True,
        cfg = "exec",
    ),
}

# Optional, so a rule that compiles no module (an AOT binary, a library only AOT
# binaries reach) builds without it. A kernel executable, and a library, whose
# exec tools toolchain is absent or names an SDK version with no pinned module
# compiler sources fail at analysis. See `kernel_tools_for`.
MODULAR_KERNEL_TOOLCHAINS = [
    config_common.toolchain_type(EXEC_TOOLS_TOOLCHAIN, mandatory = False),
]

def multi_root_uri(short_path, scheme = STABLE_SCHEME):
    """The multi-root URI for a path, or for a package root.

    The URI is the shared stable URI of `common.bzl`, so the module compile and the
    whole-program compile name a file the same way. The root package's empty
    `lib_root` maps to the bare scheme root, which the scheme's roots resolve to the
    exec root and the output directory.

    Args:
        short_path: A `File.short_path`, or a `DartPackageInfo.lib_root`.
        scheme: The multi-root URI scheme (`STABLE_SCHEME` by default).

    Returns:
        The URI string, e.g. `org-dartlang-root:///pkg/a`.
    """
    return scheme + ":///" + stable_path(short_path)

def entry_source_uri(short_path, scheme = STABLE_SCHEME):
    """The URI an entry module's source is compiled under.

    Entry sources are addressed by where they sit, not by `package:` name, because
    a test reaches its own files by relative path and that path has to resolve the
    way it does in the monolithic compile.

    Args:
      short_path: The source's `File.short_path`.
      scheme: The multi-root URI scheme (`STABLE_SCHEME` by default).

    Returns:
      The URI string.
    """
    return multi_root_uri(short_path, scheme = scheme)

def _owned_source_uri(short_path, packages):
    """The `package:` URI of an owned source of a multi-package library.

    The library owns several packages, so the single-package
    `library_source_uri` cannot name the file: the package is the one of the
    library's records whose `lib/` contains it.

    Args:
      short_path: The source's `File.short_path`.
      packages: The library's deduplicated `DartPackageInfo` records.

    Returns:
      The URI string, e.g. `package:dio/dio.dart`.
    """
    name = package_of_source(short_path, packages)
    if name == None:
        fail("kernel module source `%s` is in none of the library's packages: %s." % (
            short_path,
            ", ".join(sorted([pkg.package_name for pkg in packages])),
        ))
    for pkg in packages:
        if pkg.package_name == name:
            return library_source_uri(pkg.package_name, pkg.lib_root, short_path)
    fail("kernel module source `%s` names package \"%s\", which has no record." % (short_path, name))

def library_source_uri(package_name, lib_root, short_path):
    """The `package:` URI of a library's own source.

    The file's `short_path` lies under `<lib_root>/lib/`, which `dart_library`
    enforces. The URI is that path relative to `lib/`, so the package config's
    root for the package turns it back into the same file.

    Args:
      package_name: The package the library declares.
      lib_root: The package's `lib_root`; empty for the root package.
      short_path: The source's `File.short_path`.

    Returns:
      The URI string, e.g. `package:a/src/x.dart`.
    """
    prefix = package_lib_prefix(lib_root)
    return "package:%s/%s" % (package_name, short_path[len(prefix):])

def library_module_source(package_name, lib_root, f):
    """One source of a single-package library's module, as `kernel_module_inputs` takes it.

    A source directory (a `srcs_dir`, assembled by `dart_source_set`) is the
    package root: the module compiler compiles each `.dart` file under its
    `lib/`, under `package:<name>/` plus the file's path, finding the files when
    it runs. A file is named by `library_source_uri`.

    Args:
      package_name: The package the library declares.
      lib_root: The package's `lib_root`; for a source directory, its short path.
      f: The source File, or the source directory.

    Returns:
      A `struct(uri, file)`, with `dir` (the directory whose files are the sources) for a directory.
    """
    if f.is_directory:
        return struct(uri = "package:%s/" % package_name, file = f, dir = f.path + "/lib")
    return struct(uri = library_source_uri(package_name, lib_root, f.short_path), file = f)

def add_module_source_args(args, sources, own_files):
    """Adds a module's sources to its compile request. Returns None.

    Args:
      args: The request `Args`.
      sources: The `struct(uri, file)` sources (`dir` set for a source directory).
      own_files: Whether to name each source file as the module's own (`--own-source-file`), which the
        unused-inputs list never names.
    """
    plain = []
    for s in sources:
        if getattr(s, "dir", None) != None:
            args.add("--source-dir", s.uri)
            if getattr(s, "file", None) != None:
                args.add_all([s.file], map_each = _dir_lib, expand_directories = False)
            else:
                args.add(s.dir)
        else:
            plain.append(s)
    if plain:
        args.add_all([s.uri for s in plain], before_each = "--source")
        files = [s.file for s in plain if s.file != None]
        if files:
            args.add_all(files, before_each = "--input-source")
            if own_files:
                args.add_all(files, before_each = "--own-source-file")

def kernel_package_config(packages, scheme = STABLE_SCHEME):
    """The package config a module or an entry compiles against.

    `generate_stable_package_config` with every package kept. Its filter drops a
    package no file of `all_srcs` lives in, and a module must keep every package its
    own sources may import, whichever files they are, so every name is given as a
    root.

    Args:
        packages: `DartPackageInfo` records, one per package name.
        scheme: The multi-root URI scheme (`STABLE_SCHEME` by default).

    Returns:
        The `package_config.json` content.
    """
    return generate_stable_package_config(
        packages,
        [],
        roots = {pkg.package_name: True for pkg in packages},
        scheme = scheme,
    )

def kernel_packages_consistent(records):
    """Whether a closure's package records fit one multi-root URI per name.

    A package config holds one `rootUri` per name. Two `lib_root`s under one name
    (a package split across targets that sit in different directories, or two pub
    hubs) cannot both be named, so the closure must compile whole-program. Two
    root packages cannot share the bare scheme root either.

    Args:
      records: `DartPackageInfo` records, duplicates kept.

    Returns:
      True when every name has one `lib_root` and at most one package is the root.
    """
    root_of = {}
    root_names = {}
    for pkg in records:
        seen = root_of.get(pkg.package_name)
        if seen == None:
            root_of[pkg.package_name] = pkg.lib_root
        elif seen != pkg.lib_root:
            return False
        if not pkg.lib_root:
            root_names[pkg.package_name] = True
    return len(root_names) <= 1

def first_per_package(records):
    """Keeps the first record for each package name, in order.

    Used for a module's package config, after `kernel_packages_consistent` has
    confirmed that a name never appears with two roots. Unlike
    `merge_package_records` this does not compare versions: a library analysed
    alone should not fail on a disagreement that only an executable reaching both
    could see, and that executable's own `merge_package_records` still reports it.

    Args:
      records: `DartPackageInfo` records, duplicates kept.

    Returns:
      One record per package name.
    """
    seen = {}
    out = []
    for pkg in records:
        if pkg.package_name in seen:
            continue
        seen[pkg.package_name] = True
        out.append(pkg)
    return out

def _edge_list(edges):
    """The `(label, dep_label)` edge list, flattened only when asked for.

    Callers that may not need the edges pass a depset, or a function returning
    the list (see `_closure_scan`), so the closure-sized flatten runs only on
    the shapes that read them.

    Args:
      edges: A list, a depset, or a function of no arguments returning a list.

    Returns:
      The list of edges.
    """
    if type(edges) == "function":
        return edges()
    if type(edges) == "depset":
        return edges.to_list()
    return edges

def duplicated_source(own_paths, owned, edges):
    """The source a modular executable cannot compile, or None.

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

    Args:
      own_paths: The `short_path` of each of the executable's own sources.
      owned: The `(label, short_path)` of each source of each library in its closure.
      edges: The `(label, dep_label)` of each `dart_library` dependency in its
        closure: a list, or a depset or function (see `_edge_list`) that is
        flattened only when some source has two owners.

    Returns:
      The `short_path` of the first source that cannot compile modularly, or None.
    """
    found = duplicated_source_owners(own_paths, owned, edges)
    return found.path if found != None else None

def duplicated_source_owners(own_paths, owned, edges):
    """The source a modular executable cannot compile, and the targets that list it, or None.

    See `duplicated_source`.

    Args:
      own_paths: The `short_path` of each of the executable's own sources.
      owned: The `(label, short_path)` of each source of each library in its closure.
      edges: The `(label, dep_label)` of each `dart_library` dependency in its closure.

    Returns:
      `struct(path, own, owners)`, or None: `path` is the source's `short_path`;
      `own` is True when the executable lists it too; `owners` the sorted labels
      of the libraries that list it (both of them when `own` is False).
    """
    own = {}
    for path in own_paths:
        own[path] = True
    owners = {}
    shared = False
    for label, path in owned:
        if path in own:
            listing = sorted({lbl: True for lbl, p in owned if p == path}.keys())
            return struct(path = path, own = True, owners = listing)
        labels = owners.setdefault(path, {})
        labels[label] = True
        if len(labels) > 1:
            shared = True
    if not shared:
        # Every source has one owner: no pair to test, so the edges are not read.
        return None
    reaches = {}
    for label, dep in _edge_list(edges):
        reaches.setdefault(label, {})[dep] = True
    for path in sorted(owners.keys()):
        labels = sorted(owners[path].keys())
        for i in range(len(labels)):
            for j in range(i + 1, len(labels)):
                first = labels[i]
                second = labels[j]
                if not _depends_on(reaches, first, second) and not _depends_on(reaches, second, first):
                    return struct(path = path, own = False, owners = [first, second])
    return None

def _package_relative(label, path):
    """`path` relative to the package of `label`, or `path` when it lies outside it."""
    package = label.split("//", 1)[-1].split(":", 1)[0]
    if package and path.startswith(package + "/"):
        return path[len(package) + 1:]
    return path

def duplicated_source_message(found, program, main = None):
    """What a user reads when one source belongs to two targets: which, and what to change.

    Args:
      found: The struct from `duplicated_source_owners`.
      program: The label of the executable, as a string.
      main: The executable's `main` File, or None. When the source is `main`,
        the message says that a library in `deps` may own it.

    Returns:
      The message.
    """
    libraries = " and ".join(found.owners)
    if found.own:
        rel = _package_relative(found.owners[0], found.path)
        message = (
            "source %s is listed by two targets, %s and %s: one source belongs to one target. " +
            "Remove it from the library's `srcs` (for example `glob([\"lib/**/*.dart\"], exclude = [\"%s\"])`), " +
            "or give %s only `main` and leave the rest of `lib/` to the library"
        ) % (found.path, program, libraries, rel, program)
        if main != None and main.short_path == found.path:
            message += (
                ". A `main` that a library lists is taken from that library only when the library is in " +
                "%s's own `deps`: add %s there"
            ) % (program, found.owners[0])
        return message
    return (
        "source %s is listed by two libraries, %s, and neither depends on the other: one source belongs " +
        "to one target. Remove it from the `srcs` of one of them, or make one depend on the other"
    ) % (found.path, libraries)

def _depends_on(reaches, label, target):
    """Whether `label` depends on `target`, directly or through other libraries.

    Args:
      reaches: The `label` -> {dep_label: True} edges of the closure.
      label: The depending label.
      target: The label it may depend on.

    Returns:
      True when `target` is reached from `label` by at least one edge.
    """
    visited = {label: True}
    frontier = [label]
    for _ in range(len(reaches) + 1):
        if not frontier:
            break
        following = []
        for current in frontier:
            for dep in reaches.get(current, {}):
                if dep == target:
                    return True
                if dep not in visited:
                    visited[dep] = True
                    following.append(dep)
        frontier = following
    return False

def package_of_source(short_path, packages):
    """The `package_name` of the deepest `DartPackageInfo` whose `lib/` contains `short_path`, or None.

    Args:
      short_path: The source file's `File.short_path`.
      packages: The `DartPackageInfo` records to search; the one with the deepest matching `lib/` wins.

    Returns:
      The matching `package_name` string, or None.
    """
    best_name = None
    best_len = -1
    for pkg in packages:
        prefix = package_lib_prefix(pkg.lib_root)
        if short_path.startswith(prefix) and len(prefix) > best_len:
            best_name = pkg.package_name
            best_len = len(prefix)
    return best_name

def package_prefix_index(packages):
    """Indexes packages by the `lib/` prefix their files lie under.

    `package_of_indexed_source` answers with this index what `package_of_source`
    answers by scanning every package, so a closure of files costs one lookup
    per directory level of each file instead of one comparison per package.

    Args:
      packages: The `DartPackageInfo` records, in the order `package_of_source`
        would scan them.

    Returns:
      A dict from `lib/` prefix (e.g. `pkg/a/lib/`) to `package_name`. When two
      records share a prefix the first one wins, as in `package_of_source`.
    """
    index = {}
    for pkg in packages:
        prefix = package_lib_prefix(pkg.lib_root)
        if prefix not in index:
            index[prefix] = pkg.package_name
    return index

def package_of_indexed_source(short_path, index):
    """`package_of_source` over a `package_prefix_index`.

    Every `lib/` prefix ends in `/`, so a prefix that `short_path` starts with
    is one of the path's own directory prefixes. Checking each of them, the
    deepest that is indexed wins, exactly as the deepest matching package wins
    in `package_of_source`.

    Args:
      short_path: The source file's `File.short_path`.
      index: The dict from `package_prefix_index`.

    Returns:
      The matching `package_name` string, or None.
    """
    best = None
    prefix = ""
    parts = short_path.split("/")
    for part in parts[:-1]:
        prefix += part + "/"
        name = index.get(prefix)
        if name != None:
            best = name
    return best

def _cyclic_label_index(owned, packages):
    """Indexes owned sources by label and package. Returns (pkg_of_label, labels_of_pkg, paths_of_label)."""
    pkg_of_label = {}
    labels_of_pkg = {}
    paths_of_label = {}
    index = package_prefix_index(packages)
    for label, path in owned:
        paths_of_label.setdefault(label, []).append(path)
        pkg = package_of_indexed_source(path, index)
        if pkg != None:
            pkg_of_label[label] = pkg
            labels_of_pkg.setdefault(pkg, {})[label] = True
    return pkg_of_label, labels_of_pkg, paths_of_label

def _dependents(edges, seeds):
    """Every label that depends on one of `seeds` through at least one edge.

    One walk up the reversed edges from all seeds at once, so the cost is
    linear in the edges rather than one `_depends_on` search per label and
    seed. A seed is in the result only when another seed, or a cycle, leads
    back to it, as `_depends_on` would report.

    Args:
      edges: The `(label, dep_label)` edge list.
      seeds: The labels to find the dependents of.

    Returns:
      A dict whose keys are the dependent labels.
    """
    parents = {}
    for label, dep in edges:
        parents.setdefault(dep, []).append(label)
    found = {}
    frontier = list(seeds)

    # Each round finds at least one new label, and there are at most as many
    # labels as edges, so the walk always ends before the bound.
    for _ in range(len(edges) + 1):
        if not frontier:
            break
        following = []
        for current in frontier:
            for parent in parents.get(current, []):
                if parent not in found:
                    found[parent] = True
                    following.append(parent)
        frontier = following
    return found

def _cyclic_split_pkgs(own_package, dep_packages, labels_of_pkg, pkg_of_label, edges, is_executable):
    """Returns the set of split packages seeding the cyclic-paths computation."""
    split_pkgs = {
        pkg: True
        for pkg, labels in labels_of_pkg.items()
        if len(labels) > 1
    }
    if not is_executable and bool(own_package) and any([p.package_name == own_package for p in dep_packages]):
        split_pkgs[own_package] = True
    if is_executable and bool(own_package) and own_package not in split_pkgs:
        own_pkg_labels = [label for label, pkg in pkg_of_label.items() if pkg == own_package]
        others = [label for label, pkg in pkg_of_label.items() if pkg != own_package]
        if own_pkg_labels and others:
            dependents = _dependents(_edge_list(edges), own_pkg_labels)
            for label in others:
                if label in dependents:
                    split_pkgs[own_package] = True
                    break
    return split_pkgs

def _cyclic_active_labels(paths_of_label, pkg_of_label, edges, split_pkgs):
    """Returns the labels in split packages plus everything depending on them."""
    seed_labels = {label: True for label, pkg in pkg_of_label.items() if pkg in split_pkgs}
    dependents = _dependents(_edge_list(edges), seed_labels.keys())
    return {
        label: True
        for label in paths_of_label
        if label in seed_labels or label in dependents
    }

def _cyclic_source_paths(own_package, dep_packages, owned, edges, packages, is_executable = False):
    """The `short_path`s of sources in split or cyclic packages and targets depending on them.

    `edges` is a list, or a depset or function (see `_edge_list`) that is
    flattened only when a package is split.
    """
    pkg_of_label, labels_of_pkg, paths_of_label = _cyclic_label_index(owned, packages)
    split_pkgs = _cyclic_split_pkgs(own_package, dep_packages, labels_of_pkg, pkg_of_label, edges, is_executable)
    if not split_pkgs:
        return {}
    active_labels = _cyclic_active_labels(paths_of_label, pkg_of_label, edges, split_pkgs)
    return {
        path: True
        for label in active_labels
        for path in paths_of_label.get(label, [])
    }

def has_cross_pkg_cycle(
        own_package,
        dep_packages,
        owned = [],
        edges = [],
        packages = [],
        non_standalone = False,
        is_executable = False):
    """Whether a library or executable participates in a cross-target package split or cycle.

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

    Args:
      own_package: The target's own `package_name` (empty when it contributes no
        package).
      dep_packages: The `DartPackageInfo` records of the target's dependencies.
      owned: Optional `(label, short_path)` pairs of library sources in the closure.
      edges: Optional `(label, dep_label)` dependency edges in the closure.
      packages: Optional deduplicated `DartPackageInfo` records (including the
        target's own record). Defaults to `dep_packages`.
      non_standalone: True when the target carries the `no-dart-analyze` tag.
      is_executable: True when evaluating an executable rather than a library.

    Returns:
      True when the closure has a cross-target package split or cycle (or is tagged
      `no-dart-analyze`).
    """
    if non_standalone:
        return True
    if not is_executable and bool(own_package) and any([p.package_name == own_package for p in dep_packages]):
        return True
    if not owned and len({p.package_name: True for p in dep_packages}) < len(dep_packages):
        return True
    pkgs = packages if packages else dep_packages
    return len(_cyclic_source_paths(own_package, dep_packages, owned, edges, pkgs, is_executable = is_executable)) > 0

def _has_no_analyze_tag(ctx):
    for holder in [getattr(ctx, "rule", None), ctx]:
        if holder != None and hasattr(holder, "attr") and hasattr(holder.attr, "tags"):
            if "no-dart-analyze" in holder.attr.tags:
                return True
    return False

def find_kernel_module_tools(dart_sdk_info):
    """Locates the files a module compile runs from, in an SDK.

    Args:
      dart_sdk_info: The `DartSdkInfo` of the exec tools toolchain.

    Returns:
      `struct(dart, dartvm, runtime_files, dartaotruntime, module_compiler,
      platform_dill, version)`, or None when the SDK has no module compiler:
      its version has no pinned source closure (see
      `module_compiler_versions.bzl`), or it lacks `dartaotruntime` or the
      platform kernel.
    """
    module_compiler = getattr(dart_sdk_info, "module_compiler", None)
    if module_compiler == None:
        return None

    # `dart_toolchain` finds the files once and carries them; a `DartSdkInfo`
    # built elsewhere may not, and then this searches.
    named = getattr(dart_sdk_info, "kernel_module_files", None)
    if named == None:
        sdk_root = sdk_path_from_dart(dart_sdk_info.dart)
        found = {}
        for f in dart_sdk_info.compile_files.to_list():
            if f.path in (sdk_root + "/bin/dartvm", sdk_root + "/bin/dartvm.exe"):
                found["dartvm"] = f
            elif f.path in (sdk_root + "/bin/dartaotruntime", sdk_root + "/bin/dartaotruntime.exe"):
                found["dartaotruntime"] = f
            elif f.path == sdk_root + "/lib/_internal/vm_platform_strong.dill":
                found["platform_dill"] = f
        named = struct(
            dartvm = found.get("dartvm"),
            dartaotruntime = found.get("dartaotruntime"),
            platform_dill = found.get("platform_dill"),
        )
    if named.dartaotruntime == None or named.platform_dill == None:
        return None
    return struct(
        dart = dart_sdk_info.dart,
        dartvm = named.dartvm,
        runtime_files = dart_sdk_info.runtime_files,
        dartaotruntime = named.dartaotruntime,
        module_compiler = module_compiler,
        platform_dill = named.platform_dill,
        version = dart_sdk_info.version,
    )

def kernel_tools_for(ctx):
    """The exec SDK's kernel tools for a rule, or None when modular compile cannot run.

    Modules are built on the exec platform. A kernel is platform-independent, and
    the exec SDK is the one that runs on the machine doing the build.

    Args:
      ctx: A rule context that declares `EXEC_TOOLS_TOOLCHAIN`, optionally.

    Returns:
      The struct from `find_kernel_module_tools`, or None.
    """
    toolchain = ctx.toolchains[EXEC_TOOLS_TOOLCHAIN]
    if toolchain == None:
        return None
    tools = find_kernel_module_tools(toolchain.dart_sdk_info)
    if tools == None:
        return None
    return struct(
        dart = tools.dart,
        dartvm = tools.dartvm,
        runtime_files = tools.runtime_files,
        dartaotruntime = tools.dartaotruntime,
        module_compiler = tools.module_compiler,
        platform_dill = tools.platform_dill,
        version = tools.version,
        closure_file = getattr(toolchain, "module_compiler_closure_file", True),
        closure_relative = getattr(toolchain, "module_compiler_closure_relative", True),
        closure_defines = getattr(toolchain, "module_compiler_closure_defines", True),
        prebuilt_module = getattr(toolchain, "module_compiler_prebuilt", False),
        texts = getattr(toolchain, "module_compiler_texts", False),
    )

def no_module_compiler_error(label, dart_sdk_info):
    """The analysis error for an executable whose SDK has no module compiler.

    Args:
      label: The executable's label.
      dart_sdk_info: The `DartSdkInfo` of the exec tools toolchain.

    Returns:
      The message.
    """
    return ("%s compiles as kernel modules, but the module compiler cannot be built for Dart SDK %s: " +
            "its version has no pinned sources in `MODULE_COMPILER_SOURCES` " +
            "(@rules_dart//dart/private:module_compiler_versions.bzl), and its toolchain was given none " +
            "(`declare_dart_sdk_toolchains(module_compiler_sources = ...)`; for the Dart SDK of a Flutter " +
            "release rules_flutter does not list, the `module_compiler` part of the root module's `tools_pin`). " +
            "Use an SDK version that table lists, or give its sources.") % (
        label,
        dart_sdk_info.version,
    )

def dep_kernels_or_none(deps):
    """The `DartKernelInfo` of each dependency, or None if any lacks one.

    Args:
      deps: The `deps` attribute's targets.

    Returns:
      A list of `DartKernelInfo`, or None.
    """
    out = []
    for dep in deps:
        if DartKernelInfo not in dep:
            return None
        out.append(dep[DartKernelInfo])
    return out

def _linked_kernel(dep):
    if DartTestModuleInfo in dep:
        return dep[DartTestModuleInfo].kernel
    return dep[DartKernelInfo] if DartKernelInfo in dep else None

def linked_kernels(deps):
    """The `DartKernelInfo` an executable links for each dependency.

    Args:
      deps: The executable's dependencies, each with a `DartKernelInfo`.

    Returns:
      For each, its test modules (`DartTestModuleInfo`, from
      `dart_test_module_aspect` while `//dart:test_module_aspect` is on), else
      the library's own `DartKernelInfo`.
    """
    return [_linked_kernel(dep) for dep in deps]

def no_kernel_module(reason = None):
    """The `DartKernelInfo` of a library that compiles no module and is not modular.

    Args:
      reason: Why, naming the library: what a kernel executable that reaches
        it reports when it fails.

    Returns:
      A `DartKernelInfo` whose `modular` is False.
    """
    return DartKernelInfo(
        not_modular = reason,
        kmod = None,
        koutline = None,
        transitive_kmods = depset(order = "postorder"),
        transitive_koutlines = depset(order = "postorder"),
        modular = False,
        closure_excluded = depset(),
        cross_pkg_srcs = depset(),
        owned = depset(),
        edges = depset(),
        base_dill = None,
        base_keys = None,
        base_kmods = depset(),
        unseeded_base_kmods = depset(),
    )

def _kmod_declare_outputs(ctx, output, packages, scheme, unused_inputs):
    """Declares and writes the module's package config. Returns (package_config, excluded, unused_inputs_list).

    `packages` is either the deduplicated record list (an executable's entry or
    a test fixture, written inline as before) or an `(own_records, transitive)`
    pair (a library module, whose worker writes the file from request
    arguments, so analysis never flattens the closure or formats the JSON in
    Starlark and no action of its own runs).
    """
    package_config = ctx.actions.declare_file(output.basename + ".package_config.json", sibling = output)
    if type(packages) != "tuple":
        ctx.actions.write(output = package_config, content = kernel_package_config(packages, scheme = scheme))
    excluded = ctx.actions.declare_file(output.basename + ".vm_excluded.txt", sibling = output)
    if unused_inputs:
        # Written by the module compiler alongside the module. Declared here, where
        # the one registering action is, so the declaration and the action
        # that generates the file can never part ways.
        unused_inputs_list = ctx.actions.declare_file(output.basename + ".unused_inputs", sibling = output)
    else:
        unused_inputs_list = None
    return package_config, excluded, unused_inputs_list

def _name_shards(sources):
    """How many shards a module of `sources` source files writes its exported names in.

    1 when `sources` is below 16, else the smallest power of two at least
    `sources`, from 16 to 4096: a name the module adds reruns a dependant only
    when the name's shard holds a name the dependant looks up, so more shards
    rerun fewer dependants, and each is a file of the module and an input of
    each dependant.
    """
    if sources < 16:
        return 1
    shards = 16
    for _ in range(8):
        if shards >= sources or shards >= 4096:
            break
        shards *= 2
    return shards

def declare_library_digests(ctx, name, koutline, srcs):
    """Declares the library digests a module compile writes beside its outline.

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

    Args:
      ctx: The rule context.
      name: The module's name: the outputs sit beside `<name>.koutline`.
      koutline: The module's outline directory File.
      srcs: The module's own source Files. A directory among them (whose files
        analysis cannot name) declares none.

    Returns:
      A `struct(koutline, root, keys, shards, files, inputs)` for
      `kernel_module_outputs` and `DartKernelInfo.library_digests`, or None.
      `files` is a list and `inputs` a depset of the same files.
    """
    keys = {}
    for f in srcs:
        if f.is_directory:
            return None
        keys[f.path[len(f.root.path) + 1:] if f.root.path else f.path] = True
    if not keys:
        return None
    keys = sorted(keys)
    shards = _name_shards(len(keys))
    libraries = ctx.actions.declare_file(name + ".klib/.libraries")
    files = [libraries, ctx.actions.declare_file(name + ".klib/.extensions")] + [
        ctx.actions.declare_file("%s.klib/.names/%d" % (name, i))
        for i in range(shards)
    ] + [ctx.actions.declare_file("%s.klib/%s" % (name, key)) for key in keys]
    return struct(
        koutline = koutline,
        root = libraries.dirname,
        keys = keys,
        shards = shards,
        files = files,
        inputs = depset(files),
    )

def publish_outline(ctx, raw, published):
    """Registers the action that publishes a module's outline as the directory dependants declare.

    A body edit rewrites the outline with the bytes it had, and the module's
    `.kmod` with new ones. A dependant reads an output through the action that
    wrote it, so with the outline written by the compile it would be evaluated
    again for every edit, which with the whole outline closure declared is
    every module above it. The published directory is written by an action of
    its own, a symlink to the raw directory: its value is the raw directory's
    contents, so equal bytes are expected to leave it, and every dependant,
    unchanged. That is not measured for the symlink: the action-cache hit and
    the Skyframe change pruning were measured for the copy it replaces. The
    closure stays declared in full.

    Bazel makes the symlink itself, with no spawn: no shell, no tool and no
    toolchain, so no spawn strategy has to run it, and the sandboxes
    (`--spawn_strategy=sandboxed`, the strict hermetic Linux one with no /bin)
    never see it.

    Args:
      ctx: The rule or aspect context.
      raw: The directory File the module compile writes its outline to.
      published: The directory File to publish it as, which dependants name as
        `--input-kmod` and `DartKernelInfo.koutline` reports.
    """
    ctx.actions.symlink(
        output = published,
        target_file = raw,
        progress_message = "Publishing Dart outline %s" % published.short_path,
    )

def _config_of(root):
    """The first part of an output folder's configuration: `k8-opt` for `bazel-out/k8-opt-ST-1234/bin`."""
    parts = root.split("/")
    return parts[1].partition("-ST-")[0] if len(parts) == 3 and parts[0] == "bazel-out" else root

def closure_config(dep_kernels, own = None):
    """The first part of the configuration that a module and its closure's outlines lie in.

    A closure file names an outline without it (`write_closure_file`), and the module compiler puts the module's own
    back: with another one below, which a transition to another compilation mode makes, it would read another build's.

    Args:
      dep_kernels: The `DartKernelInfo` of each direct dependency.
      own: The root path of the module's own outputs, or None for a facade, which has none.

    Returns:
      It, `""` when there are several, or None for a facade over nothing.
    """
    config = _config_of(own) if own != None else None
    for k in dep_kernels:
        below = getattr(k, "closure_config", None)
        if below == None:
            koutline = getattr(k, "koutline", None)
            if koutline == None:
                continue
            below = _config_of(_root_path(koutline))
        if config != None and below != config:
            return ""

        # The string of the dependency, so that a closure holds one.
        config = below
    return config

def dep_library_digests(dep_kernels):
    """The `DartKernelInfo.library_digests` of each of `dep_kernels` that has them.

    Args:
      dep_kernels: The `DartKernelInfo` of each direct dependency.

    Returns:
      A list of `declare_library_digests` structs, for `kernel_module_inputs`.
    """
    return [k.library_digests for k in dep_kernels if getattr(k, "library_digests", None) != None]

def add_library_digest_args(args, dep_digests, library_digests):
    """Adds a module compile's library-digest flags to its request. Returns None.

    Args:
      args: The request `Args`.
      dep_digests: The `dep_library_digests` of the compile's direct
        dependencies, whose files (`inputs`) are its inputs. Only for a
        compile that writes an unused-inputs list: the list names the digest
        of each library of theirs it did not use, and each name shard none of
        its lookups falls in.
      library_digests: The `declare_library_digests` struct of the module's own
        digests, which are its outputs, or None.
    """
    for digests in dep_digests:
        args.add("--input-library-digests")
        args.add_all([digests.koutline], expand_directories = False)
        dir = getattr(digests, "dir", None)
        if dir != None:
            args.add_all([dir], expand_directories = False)
        else:
            args.add_all(digests.files[:1], map_each = _dirname)
    if library_digests != None:
        args.add("--output-library-digests")
        dir = getattr(library_digests, "dir", None)
        if dir != None:
            args.add_all([dir], expand_directories = False)
        else:
            args.add_all(library_digests.files[:1], map_each = _dirname)
        args.add("--name-shards", str(library_digests.shards))
        args.add_all(library_digests.keys, before_each = "--library-digest")

def _kmod_args(args, request):
    """Adds one module compile's request to `args`.

    Args:
      args: The params-file args object to add to.
      request: The module-compile struct (see `kernel_module_action`).
    """
    args.add("--target", request.target)
    args.add("--dart-sdk-summary", request.platform)
    args.add("--packages-file", request.package_config)
    if request.package_records != None:
        add_package_records(args, request.package_records)
    args.add("--multi-root", ".")

    # The output's root, not `ctx.bin_dir.path`: path mapping maps a File's root.
    args.add_all([request.output], before_each = "--multi-root", map_each = _root_path, expand_directories = False)
    args.add("--multi-root-scheme", request.scheme)
    if request.target == "vm":
        args.add_all([
            "-Ddart.vm.product=" + ("true" if request.product else "false"),
            "-Ddart.vm.asan=false",
            "-Ddart.vm.msan=false",
            "-Ddart.vm.tsan=false",
        ])

    # The defines reach the front end as a map, so a value keeps its commas.
    if request.define_file != None:
        args.add("--define-file", request.define_file)
    args.add_all(request.defines, format_each = "-D%s")
    if getattr(request, "embed_sources", False):
        args.add("--embed-sources")
    args.add_all(request.extra_frontend_flags)

    # A module directory is one argument, not its files: `expand_directories` is off.
    if getattr(request, "closure_list", None) != None:
        args.add("--closure-file", request.closure_list)
        if getattr(request, "closure_root", None) != None:
            # Use the closure file's root, not `request.dep_kmods`: adding a
            # transitive dependency changes `dep_kmods` and would change the
            # action key even with `uniquify = True`, defeating `unused_inputs_list`.
            args.add_all([request.closure_root], before_each = "--closure-root", map_each = _root_path, expand_directories = False)
    else:
        args.add_all(request.dep_kmods, before_each = "--input-kmod", expand_directories = False)
    add_module_source_args(args, request.sources, request.unused_inputs_list != None)

    # Directories as Files (path mapping maps a File, not a `.path` string), one value each.
    args.add_all([request.output], before_each = "--output", expand_directories = False)
    if request.koutline != None:
        args.add_all([request.koutline], before_each = "--output-outline", expand_directories = False)
        if request.closed_outline == "static":
            args.add("--static-outline")
        elif request.closed_outline:
            args.add("--write-closure")
    args.add("--excluded-output", request.excluded)
    if request.unused_inputs_list != None:
        args.add("--unused-inputs-list", request.unused_inputs_list)
    add_library_digest_args(
        args,
        request.dep_library_digests if request.unused_inputs_list != None else (),
        request.library_digests,
    )
    if not request.droppable:
        args.add("--no-drop")
    if request.native_assets != None:
        args.add("--native-assets", request.native_assets)
    if request.extra_inputs:
        args.add_all(request.extra_inputs, before_each = "--input-source")
    env_keys = getattr(request, "env_keys", None)
    if request.check_imports:
        args.add("--check-imports")
        if request.target_label:
            args.add("--target-label", request.target_label)
        args.add_all(request.own_packages, before_each = "--own-package")
        args.add_all(request.direct_packages, before_each = "--direct-package")
        args.add_all(request.refused_libraries, before_each = "--refused-library")
    elif request.target_label and (env_keys != None or not request.droppable):
        args.add("--target-label", request.target_label)
    if env_keys != None:
        args.add("--check-env-keys")
        args.add_all(env_keys, before_each = "--env-key")

# Over these megabytes after a request, a module compiler worker drops
# idle kept modules and the front-end states of other targets and environments,
# never the one in use (`--evict-others-above-mb`), or drops even the active
# state when over the hard limit (`--max-rss-mb`). Modules that are being edited
# stay in the small pool until 3 GB (`--kept-rss-cap-mb`, whose default is in
# the worker): the worker takes a limit that is given again for the workspace's
# own, so pass each once. `dartaotruntime` gets no old-generation heap cap: the
# VM grows the old generation as the work needs.
_SMALL_EVICT_OTHERS_ABOVE_MB = 1024
_SMALL_MAX_RSS_MB = 1536

_BIG_EVICT_OTHERS_ABOVE_MB = 2048
_BIG_MAX_RSS_MB = 3072

# A module of at least `KEEP_MODULE_MIN_SOURCES` sources is one the worker keeps
# for its next request (the worker's `--keep-module-min-sources`, which
# `kernel_keep_args` passes from this constant). One of at least
# `BIG_MODULE_MIN_SOURCES` has the mnemonic `DartKernelBig`: a pool of its own,
# so Bazel hands every request for such a module to the worker that keeps it.
# The pool is for the few packages of thousands of files: with the keep
# threshold, the 500-file feature modules of an app fill the one worker's
# budget and evict the big ones (measured at 61k: `core_big` was dropped for
# the 16 features and recompiled from scratch).
KEEP_MODULE_MIN_SOURCES = 256
BIG_MODULE_MIN_SOURCES = 2048

def kernel_mnemonic(sources):
    """The mnemonic of a module of `sources`: `DartKernelBig` for a package of thousands of files.

    Args:
      sources: The module's `struct(uri, file)` sources. A source directory
        counts as one source: its files are not counted at analysis, and the
        packages assembled that way are pub dependencies, rarely edited, so
        they stay in the small pool (a big pool would serialize their compiles).

    Returns:
      `"DartKernelBig"` for `BIG_MODULE_MIN_SOURCES` or more sources, else `"DartKernel"`.
    """
    return "DartKernelBig" if len(sources) >= BIG_MODULE_MIN_SOURCES else "DartKernel"

def kernel_keep_args(mnemonic):
    """The worker's startup flag for the keep threshold of a module action.

    `DartKernelBig` keeps modules of at least `KEEP_MODULE_MIN_SOURCES` sources;
    `DartKernel` passes `--keep-module-min-sources=0`: a build compiles most
    modules once, and a state for each would be wasted. Its workers keep a
    module only while it is being edited (`--keep-edited-min-sources`, whose
    default is in the worker).

    Args:
      mnemonic: The action's mnemonic, from `kernel_mnemonic`.

    Returns:
      A list: `["--keep-module-min-sources=..."]` for the pool.
    """
    return ["--keep-module-min-sources=%d" % (KEEP_MODULE_MIN_SOURCES if mnemonic == "DartKernelBig" else 0)]

def kernel_worker_vm_flags():
    """VM flags passed before `module_compiler` to `dartaotruntime`.

    The VM has no old-generation heap cap here, so it grows the old generation
    as the work needs, as plain `dart` does. The young-generation cap of
    `AOT_WORKER_VM_FLAGS` stays on analyzer workers only: dropping it lets
    `DartKernel` and `DartKernelBig` use the VM's 32 MB default (at most 48 MB
    more per worker at peak). On two `DartKernel` workers on DevTools (not
    `DartKernelBig`, not next to analyzers), clean `DartKernel` instructions
    dropped 4.1 % for +4.8 % cgroup peak (+5.8 % two-worker sum, +5.5 % single
    worker).

    Returns:
      A list of VM flags: `AOT_WORKER_VM_FLAGS` without `--new_gen_semi_max_size=`.
    """
    return [f for f in AOT_WORKER_VM_FLAGS if not f.startswith("--new_gen_semi_max_size=")]

def kernel_worker_flags(mnemonic):
    """Default worker flags passed after `module_compiler`.

    Args:
      mnemonic: The action's mnemonic, from `kernel_mnemonic`.

    Returns:
      A list of worker RSS and module-keep flags.
    """
    is_big = mnemonic == "DartKernelBig"
    return [
        "--evict-others-above-mb=%d" % (_BIG_EVICT_OTHERS_ABOVE_MB if is_big else _SMALL_EVICT_OTHERS_ABOVE_MB),
        "--max-rss-mb=%d" % (_BIG_MAX_RSS_MB if is_big else _SMALL_MAX_RSS_MB),
    ] + kernel_keep_args(mnemonic)

def kernel_worker_startup_args(ctx, tool, mnemonic):
    """A kernel worker's startup arguments: VM flags, the tool `File`, then worker flags.

    Args:
      ctx: The rule context.
      tool: The `module_compiler` snapshot `File` (kept as a `File` for path mapping).
      mnemonic: The action's mnemonic, from `kernel_mnemonic`.

    Returns:
      An `Args` object for the worker startup flags.
    """
    args = ctx.actions.args()
    args.add_all(kernel_worker_vm_flags())
    args.add(tool)
    args.add_all(kernel_worker_flags(mnemonic))
    return args

def write_closure_file(ctx, output, dep_kmods, records = None, relative = False, defines = []):
    """Writes the arguments of a module compile that grow with its closure to a file. Returns the File.

    As arguments of the action they would be part of its key, so a package that
    joins the closure anywhere below would rerun every module above it. The
    compile names this file in its unused-inputs list: a module that read none
    of the new outlines compiles to the same bytes, and the ones it read are
    inputs of their own. It leaves the file out of the list when it left a
    source out, as a new module may then define what was missing, or when its
    front end read any define from the environment.

    Args:
      ctx: The rule or aspect context.
      output: The module's directory File, which the file is declared beside.
      dep_kmods: The depset of outline directory Files.
      records: The depset of the closure's package records, or None when the
        action's arguments name every record. The record that decides the
        language version of an own source must be an argument too: an outline
        holds the version of the libraries it describes, and nothing but the
        argument holds the module's own.
      relative: Whether to write each `--input-kmod` as `=<root-relative path>`
        so `--experimental_output_paths=strip` shares the closure file across
        configurations (paired with `--closure-root` in the compile request).
      defines: The `NAME=value` environment of the compile. Its front end
        records each read of it, and a compile with one leaves this file out
        of its unused-inputs list: every other module is the same bytes
        whatever they are.

    Returns:
      The declared `<output>.closure` File.
    """
    closure_file = ctx.actions.declare_file(output.basename + ".closure", sibling = output)
    lines = ctx.actions.args()
    lines.set_param_file_format("multiline")
    if records != None:
        add_package_records(lines, ([], records))
    if relative:
        lines.add_all(dep_kmods, before_each = "--input-kmod", map_each = _closure_kmod_arg, expand_directories = False)
    else:
        lines.add_all(dep_kmods, before_each = "--input-kmod", expand_directories = False)
    lines.add_all(defines, format_each = "-D%s")
    ctx.actions.write(closure_file, lines)
    return closure_file

def _entry_key_records(sources, clean, deps):
    """The package records a clean closure's entry has to name in its action key, or None when one is out of reach.

    A source outside every `lib/` takes its language version from the package
    whose root holds it. When the executable states its package that is its own
    record; otherwise it is the record of the innermost root of the closure,
    which a direct dependency normally owns. With no such root no record
    applies, and a package that brings one later changes what this returns, and
    so the key.

    Args:
      sources: The entry's `struct(uri, file)` list, less the sources a library
        compiles.
      clean: The clean closure with its `own_record`.
      deps: The executable's `deps`.

    Returns:
      A list of `DartPackageInfo`, or None: the compile then names every record
      in its arguments.
    """
    if getattr(clean, "own_record", None) != None:
        return [clean.own_record]
    roots = {}
    for s in sources:
        for root in roots_containing(s.file.short_path):
            if root_key(root) in clean.keys:
                roots[root] = True
                break
    if not roots:
        return []

    # lint-allow: depset-flatten terminal executable entry: finds direct packages owning an own source's root
    found = [record for record in direct_package_records(deps).to_list() if record.lib_root in roots]
    return found if len(found) == len(roots) else None

def kernel_module_action(ctx, tools, inputs, outputs, options, compile):
    """Compiles one module with the SDK's module compiler.

    The module compiler is a Bazel persistent worker: it keeps the platform and
    the dependency outlines loaded between requests, each by the digest Bazel
    sent, and reads only the files the request declares. The request goes in a
    params file, which keeps long dependency lists off the command line; the
    startup arguments name only the tool, so every module of one SDK shares a
    worker.

    Args:
      ctx: The rule context.
      tools: The struct from `find_kernel_module_tools`.
      inputs: The struct from `kernel_module_inputs()`: the module's sources,
        packages, dependency modules, and closure inputs.
      outputs: The struct from `kernel_module_outputs()`: the module and
        outline directories to produce, and whether to write unused inputs.
      options: The struct from `kernel_module_options()`: the defines and
        whether the module may leave libraries out.
      compile: The struct from `kernel_compile_settings()`: the frontend
        target, platform, scheme, and extra flags.

    Returns:
      The `.vm_excluded.txt` sidecar File, which lists each source that the module
      leaves out for the target, and why.
    """
    settings = compile
    platform = settings.platform_dill if settings.platform_dill != None else tools.platform_dill
    package_config, excluded, unused_inputs_list = _kmod_declare_outputs(
        ctx,
        outputs.output,
        inputs.packages,
        settings.scheme,
        outputs.unused_inputs,
    )
    exec_tc = ctx.toolchains[EXEC_TOOLS_TOOLCHAIN] if EXEC_TOOLS_TOOLCHAIN in ctx.toolchains else None
    supports_closure_file = getattr(tools, "closure_file", True) and (
        exec_tc == None or getattr(exec_tc, "module_compiler_closure_file", True)
    )
    supports_closure_relative = supports_closure_file and getattr(inputs, "short_names", True) and getattr(tools, "closure_relative", True) and (
        exec_tc == None or getattr(exec_tc, "module_compiler_closure_relative", True)
    )
    supports_closure_defines = supports_closure_file and getattr(tools, "closure_defines", True) and (
        exec_tc == None or getattr(exec_tc, "module_compiler_closure_defines", True)
    )
    package_records = inputs.packages if type(inputs.packages) == "tuple" else None
    closure_list = None
    if supports_closure_file and getattr(inputs, "list_closure", False) and unused_inputs_list != None:
        closure_list = write_closure_file(
            ctx,
            outputs.output,
            inputs.dep_kmods,
            package_records[1] if package_records != None else None,
            relative = supports_closure_relative,
            defines = options.defines if supports_closure_defines else [],
        )
        if package_records != None:
            package_records = (package_records[0], depset())

    args = ctx.actions.args()
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")
    _kmod_args(args, struct(
        platform = platform,
        package_config = package_config,
        package_records = package_records,
        target = settings.target,
        product = settings.product,
        defines = [] if (closure_list != None and supports_closure_defines) else options.defines,
        define_file = options.define_file,
        extra_frontend_flags = settings.extra_frontend_flags,
        embed_sources = getattr(settings, "embed_sources", False),
        scheme = settings.scheme,
        sources = inputs.sources,
        dep_kmods = inputs.dep_kmods,
        closure_list = closure_list,
        closure_root = closure_list if (closure_list != None and supports_closure_relative) else None,
        dep_library_digests = getattr(inputs, "dep_library_digests", ()),
        output = outputs.output,
        koutline = outputs.koutline,
        closed_outline = getattr(outputs, "closed_outline", False),
        library_digests = getattr(outputs, "library_digests", None),
        excluded = excluded,
        unused_inputs_list = unused_inputs_list,
        droppable = options.droppable,
        native_assets = options.native_assets,
        extra_inputs = inputs.extra_inputs,
        check_imports = options.check_imports,
        target_label = options.target_label,
        own_packages = options.own_packages,
        direct_packages = options.direct_packages,
        refused_libraries = getattr(options, "refused_libraries", ()),
        env_keys = getattr(options, "env_keys", None),
    ))

    direct_inputs = [platform] + [s.file for s in inputs.sources if s.file != None]
    dep_digest_inputs = [
        digests.inputs
        for digests in getattr(inputs, "dep_library_digests", ())
    ] if unused_inputs_list != None else []
    library_digests = getattr(outputs, "library_digests", None)
    if closure_list != None:
        direct_inputs.append(closure_list)
    if options.define_file != None:
        direct_inputs.append(options.define_file)
    if options.native_assets != None:
        direct_inputs.append(options.native_assets)
    if package_records == None:
        # An inline-written config is an input; a worker-written one is an output.
        direct_inputs.append(package_config)
    mnemonic = kernel_mnemonic(inputs.sources)
    ctx.actions.run(
        executable = tools.dartaotruntime,
        # The startup arguments name the SDK's compiler, so every module of one
        # SDK shares a worker per mnemonic pool (`DartKernel` vs `DartKernelBig`).
        # Bazel sends each request's arguments through the params file. A
        # worker over `--evict-others-above-mb` drops idle kept modules and other
        # targets/environments; over `--max-rss-mb` it drops the active state
        # too. A user's `--worker_extra_flag=DartKernel=--max-rss-mb=N` comes
        # later and wins.
        arguments = [kernel_worker_startup_args(ctx, tools.module_compiler, mnemonic), args],
        inputs = depset(
            direct = direct_inputs,
            transitive = [inputs.dep_kmods] + ([inputs.extra_inputs] if inputs.extra_inputs else []) + dep_digest_inputs,
        ),
        tools = [tools.dartaotruntime, tools.module_compiler],
        outputs = [outputs.output, excluded] + [f for f in [
            unused_inputs_list,
            outputs.koutline,
            package_config if package_records != None else None,
        ] if f] + (library_digests.files if library_digests != None else []),
        unused_inputs_list = unused_inputs_list,
        mnemonic = mnemonic,
        progress_message = "Compiling Dart kernel module %s" % outputs.output.short_path,
        env = writable_home_env(tools.dartaotruntime, outputs.output),
        # Bazel maps no path inside a file, so none where the closure file holds whole paths.
        execution_requirements = worker_requirements(mnemonic, path_mapping = closure_list == None or supports_closure_relative),
        # `tools` come from the exec tools toolchain (`kernel_tools_for`). A rule
        # that resolves none hands over tools of its own, from no toolchain.
        toolchain = EXEC_TOOLS_TOOLCHAIN if exec_tc != None else None,
    )
    return excluded

def kernel_link_action(
        ctx,
        dep_kmods,
        entry = None,
        output = None,
        seed_modules = [],
        base_keys = None,
        write_keys = None,
        platform_dill = None,
        append_base = None,
        part_of = None,
        part_keys_out = None,
        part_skip_packages = None,
        part = None,
        part_output = None,
        texts = None,
        part_ref_output = None):
    """Links an executable's or base module's kernel from reachable module kernels.

    `kernel_link` reads each module's `index.json`, and writes the kernels reachable
    from the entry's imports (or `seed_modules`), each after the kernels it imports,
    then the entry's own. The link tool reads only these directories, so it needs no
    SDK as an input unless `platform_dill` is provided.

    Args:
      ctx: The rule context, carrying the `_kernel_link` executable.
      dep_kmods: Postorder depset of the dependency module directories.
      entry: The entry module's directory, which holds its kernel and index, or
        None when linking a shared base `.dill` from `seed_modules`.
      output: The linked kernel File to produce.
      seed_modules: List of module directories to seed reachability from when
        linking a shared base `.dill`.
      base_keys: Optional `.keys` File listing `<kmod>:<dill>` SCCs already present
        in a shared base `.dill` (to skip emitting into `output`).
      write_keys: Optional `.keys` File to write the emitted `<kmod>:<dill>` keys to.
      platform_dill: Optional platform `.dill` File to prepend as the first
        sub-component in `output`.
      append_base: Experimental. Optional base `.dill` File to write after the delta, so
        `output` is a whole program that holds exactly that base.
      part_of: Optional module directory of a library whose shared part is written
        to `output`, with the chosen root and member keys written to `part_keys_out`.
      part_keys_out: Optional File receiving the keys of the shared part when
        `part_of` is set.
      part_skip_packages: Optional collection of target names left out of the
        shared part when `part_of` is set (compared against the target's name,
        not its Dart `package_name`). Defaults to `package:test`'s base
        packages (`_TEST_API_BASE_PACKAGES`).
      part: Optional `struct(dill, keys, src_count)` naming a dependency's shared
        part; when the linked program reaches its root and holds every key in
        `part.keys`, those kernels are left out of `output` and recorded in
        `part_ref_output` (or `part_output`).
      part_output: Optional File receiving the relative symlink to `part.dill`, or
        an empty file when the linked program does not use the part. Kept for
        compatibility with released `rules_flutter` callers.
      texts: Optional depset of source text Files (`--output-texts` of the module compiler) the link puts
        into the kernels, for a program a debugger attaches to.
      part_ref_output: Optional File receiving the runfiles path of `part.dill`
        when the linked program uses `part`, or an empty file when it does not.
    """

    if (part_of != None) != (part_keys_out != None):
        fail("kernel_link_action: `part_of` and `part_keys_out` must be passed together.")
    if (part != None) != (part_output != None or part_ref_output != None):
        fail("kernel_link_action: `part` and `part_output` (or `part_ref_output`) must be passed together.")

    # The module list can run long, and a Windows command line has a length limit,
    # so the arguments go in a params file. The tool expands it.
    args = ctx.actions.args()
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")
    if write_keys != None:
        args.add("--write-keys", write_keys)
    if base_keys != None:
        args.add("--base-keys", base_keys)
    if append_base != None:
        args.add("--append-base", append_base)
    if part_of != None:
        args.add_all(["--part-of", part_of], expand_directories = False)
        args.add("--part-keys-out", part_keys_out)

        # The library itself stays, whatever its name.
        skip_packages = _TEST_API_BASE_PACKAGES if part_skip_packages == None else part_skip_packages

        def skipped(kmod):
            return kmod.path if kmod != part_of and _kmod_pkg_name(kmod) in skip_packages else None

        args.add_joined("--part-skip", dep_kmods, map_each = skipped, allow_closure = True, join_with = ",", expand_directories = False)
        args.add_all(["--seed-module", part_of], expand_directories = False)
    if part != None:
        args.add("--part-keys", part.keys)
        if part_output != None:
            args.add("--part", part.dill)
            args.add("--part-output", part_output)
        if part_ref_output != None:
            workspace_name = getattr(ctx, "workspace_name", "") or "_main"
            args.add("--part-ref", runfiles_path(part.dill, workspace_name))
            args.add("--part-ref-output", part_ref_output)
    if seed_modules:
        args.add_all(seed_modules, before_each = "--seed-module", expand_directories = False)
    if platform_dill != None:
        args.add("--platform", platform_dill)
    if texts != None:
        args.add_all(texts, before_each = "--texts")
    link_tool = getattr(ctx.attr, "_kernel_link", None)
    supports_label = (
        link_tool == None or
        PrebuiltToolAbiInfo not in link_tool or
        link_tool[PrebuiltToolAbiInfo].abi >= 1
    )
    if entry != None and supports_label:
        # What a message calls the program: `//pkg:name` in the main repository.
        # One argument so a label starting with `@` is not read as a params file.
        label = str(ctx.label)
        args.add("--label=" + (label[2:] if label.startswith("@@//") else label))
    args.add(output)
    if entry != None:
        args.add_all([entry], expand_directories = False)
    args.add_all(dep_kmods, expand_directories = False)

    direct_inputs = []
    if entry != None:
        direct_inputs.append(entry)
    direct_inputs.extend(seed_modules)
    if base_keys != None:
        direct_inputs.append(base_keys)
    if append_base != None:
        direct_inputs.append(append_base)
    if platform_dill != None:
        direct_inputs.append(platform_dill)

    outputs = [output] + [f for f in (write_keys, part_keys_out, part_output, part_ref_output) if f != None]
    if part != None:
        if part_output != None:
            direct_inputs.extend([part.dill, part.keys])
        else:
            direct_inputs.append(part.keys)

    exec_tc = ctx.toolchains[EXEC_TOOLS_TOOLCHAIN] if EXEC_TOOLS_TOOLCHAIN in ctx.toolchains else None
    exec_sdk = exec_tc.dart_sdk_info if exec_tc != None else None
    link_tools = [platform_dill] if platform_dill != None else []
    if exec_sdk != None:
        launch = aot_tool_launch(ctx, "_kernel_link", exec_sdk, exec_sdk.compile_files)
        direct_inputs.append(launch.tool)
        link_tools.extend(launch.inputs)
        executable = launch.executable
        arguments = launch.prefix + [args]

        # Only the kernel-form fallback runs `dart`, which needs the VM and its snapshots; an AOT
        # link runs on `dartaotruntime`, which `launch.inputs` already carries.
        runtime = [exec_sdk.runtime_files] if launch.executable == exec_sdk.dart else []
        transitive_inputs = [dep_kmods] + runtime + ([texts] if texts != None else [])
        link_tool_depsets = runtime
    else:
        link_tools.append(ctx.executable._kernel_link)
        executable = ctx.executable._kernel_link
        arguments = [args]
        transitive_inputs = [dep_kmods] + ([texts] if texts != None else [])
        link_tool_depsets = []

    ctx.actions.run(
        executable = executable,
        arguments = arguments,
        inputs = depset(direct = direct_inputs, transitive = transitive_inputs),
        tools = depset(direct = link_tools, transitive = link_tool_depsets),
        outputs = outputs,
        mnemonic = "DartKernelLink",
        progress_message = "Linking Dart kernel %s" % ctx.label,
        env = writable_home_env(exec_sdk.dart if exec_sdk != None else executable, output),
        # The keys of a part name its modules by path, and the output is a relative link to it. A mapped path names
        # no output folder: the link could dangle, and a module of another configuration could pass for one of the part.
        execution_requirements = worker_requirements("DartKernelLink", path_mapping = part == None and part_of == None),
        # Without the exec SDK the executable is the implicit `_kernel_link`.
        toolchain = EXEC_TOOLS_TOOLCHAIN if exec_sdk != None else None,
    )

def kernel_link_supports_part_ref(ctx):
    """Whether `ctx`'s `_kernel_link` tool supports `--part-ref` and `--part-ref-output`.

    Args:
      ctx: A rule context that may declare `_kernel_link`.

    Returns:
      True for source-built tools and prebuilt tools at ABI 2 or newer; False
      for older prebuilt `kernel_link` snapshots (ABI 0 or 1).
    """
    link_tool = getattr(ctx.attr, "_kernel_link", None)
    return (
        link_tool == None or
        PrebuiltToolAbiInfo not in link_tool or
        link_tool[PrebuiltToolAbiInfo].abi >= 2
    )

def entry_sources(files, scheme = STABLE_SCHEME):
    """Pairs each entry file with the URI it is compiled under.

    Args:
      files: The entry module's files, its entry point first.
      scheme: The multi-root URI scheme (`STABLE_SCHEME` by default).

    Returns:
      A list of `struct(uri, file)`.
    """
    return [struct(uri = entry_source_uri(f.short_path, scheme = scheme), file = f) for f in files]

global_dart_defines = _global_dart_defines

def _inconsistent_package(records):
    """The package name a closure's records give two roots, or the root packages there are two of.

    Args:
      records: `DartPackageInfo` records, duplicates kept.

    Returns:
      A message fragment, or None when the records are consistent.
    """
    root_of = {}
    roots = []
    for pkg in records:
        seen = root_of.get(pkg.package_name)
        if seen == None:
            root_of[pkg.package_name] = pkg.lib_root
        elif seen != pkg.lib_root:
            return "package `%s` has two roots in its closure (`%s` and `%s`): a package config names one" % (
                pkg.package_name,
                seen or ".",
                pkg.lib_root or ".",
            )
        if not pkg.lib_root and pkg.package_name not in roots:
            roots.append(pkg.package_name)
    if len(roots) > 1:
        return "packages %s all sit at the workspace root: a package config holds one root package" % ", ".join(["`%s`" % r for r in roots])
    return None

def _not_modular_reasons(ctx, tools, target_sdk, closure, own_files, own_record, kernels, entry_point = None):
    """Why an executable's closure cannot compile and link as modules: a list of messages, empty when it can.

    Args:
      ctx: The executable's rule context.
      tools: The struct from `find_kernel_module_tools`.
      target_sdk: The `DartSdkInfo` that runs the linked kernel.
      closure: The clean closure of `executable_package`, or None.
      own_files: The executable's own `.dart` files.
      own_record: The executable's own `DartPackageInfo`, or None.
      kernels: The `DartKernelInfo` of each dependency, or None when one has none.
      entry_point: The struct from `entry_point_library` when a library in
        `deps` lists `main`, or None. That library owns `main`, so `main` is
        no source of the executable's own.

    Returns:
      `(reasons, scan)`: the messages, and the flattened closure scan (or None).
    """
    reasons = []
    if tools.version != target_sdk.version:
        reasons.append(
            "the exec SDK (%s) and the target SDK (%s) differ: the module compiler of one writes kernels the VM of the other refuses; register one Dart SDK version for both" %
            (tools.version, target_sdk.version),
        )
    if kernels == None:
        missing = [str(dep.label) for dep in ctx.attr.deps if DartKernelInfo not in dep]
        reasons.append("%s provide no kernel module (`DartKernelInfo`)" % ", ".join(missing))
    else:
        for k in kernels:
            if not k.modular:
                reasons.append(getattr(k, "not_modular", None) or "a dependency's closure compiles no module")
                break
    if closure == None:
        records = depset(transitive = [dep[DartInfo].transitive_packages for dep in ctx.attr.deps]).to_list()
        if own_record != None:
            records = [own_record] + records
        inconsistent = _inconsistent_package(records)
        if inconsistent != None:
            reasons.append(inconsistent)
    own_paths = [f.short_path for f in own_files if entry_point == None or f != entry_point.file]
    scan = None
    if closure == None or _clean_own_in_lib(own_paths, closure.keys):
        scan = _closure_scan(kernels or [])
        duplicate = duplicated_source_owners(own_paths, scan.owned, scan.edges)
        if duplicate != None:
            reasons.append(duplicated_source_message(duplicate, str(ctx.label), own_files[0] if own_files else None))
    return reasons, scan

def modular_executable_tools(
        ctx,
        own_files,
        own_record,
        kernel_mode,
        resolved_assets = [],
        compile_flags = [],
        target_sdk = None,
        closure = None,
        own_defines = [],
        aot_link = False):
    """The tools an executable compiles its entry module with, or None when it compiles from sources.

    A kernel executable (`dart_test`, `dart_binary(compile_mode = "kernel")`)
    has one path: it compiles its entry module against the outlines of its
    closure and links the modules. A shape that path cannot take fails the
    build here, naming the target and every reason; nothing compiles the
    program another way. The caller compiles with `modular_executable_kernel`.

    Args:
      ctx: The executable's rule context, carrying `MODULAR_KERNEL_ATTRS` and
        `deps`.
      own_files: The executable's own `.dart` files, its entry point first.
      own_record: The executable's own `DartPackageInfo`, or None.
      kernel_mode: Whether the executable links modules at all. False returns
        None: the program compiles from sources (an AOT binary).
      resolved_assets: The code assets resolved for the executable. A kernel
        executable embeds their mapping in its entry module
        (`modular_executable_kernel(native_assets = ...)`).
      compile_flags: The `dart_compile_flags` that no module compile takes.
        Each fails a kernel executable, naming the flag.
      target_sdk: Optional `DartSdkInfo` that will execute the output kernel;
        defaults to `ctx.toolchains["//dart:toolchain_type"].dart_sdk_info`.
      closure: Optional `executable_package`'s `closure`: the closure's
        records as a depset and the index of their owners, set only when the
        closure is clean (see `clean_closure`). Its records are then one per
        name with one root each, so they are consistent without a walk, and
        `modular_executable_kernel` takes `packages = None`.
      own_defines: Defines of the executable that its `deps` edge does NOT
        carry as configuration. No module took them, so any fails the build.
        The built-in rules pass none: their `deps` edge sets
        `executable_defines_transition`, and they hand their `defines` to
        `modular_executable_kernel` instead. A custom rule does the same.
      aot_link: Whether this is an `exe`, `aot-snapshot` or `jit-snapshot`
        binary that opted into linking its modules (`link_modules`). That is a
        release path: a shape it cannot link (code assets, `dart_compile_flags`,
        any reason above) takes the program's sources instead, and this returns
        None.

    Returns:
      The struct from `find_kernel_module_tools`, or None. Its `entry_point`
      is the struct from `entry_point_library` when a library in `deps` lists
      `own_files[0]` (`main`), or None; `modular_executable_kernel` then
      takes `main` from that library's module.
    """
    if not kernel_mode:
        return None
    exec_tc = ctx.toolchains[EXEC_TOOLS_TOOLCHAIN]
    tools = kernel_tools_for(ctx)
    if tools == None:
        if aot_link:
            return None
        if exec_tc != None:
            fail(no_module_compiler_error(ctx.label, exec_tc.dart_sdk_info))
        fail(("%s compiles as kernel modules, which the module compiler of the exec tools toolchain " +
              "(`@rules_dart//dart:exec_tools_toolchain_type`) builds, but the build registers none. " +
              "Register the Dart toolchains (`dart.toolchain()` in MODULE.bazel).") % ctx.label)
    if target_sdk == None:
        target_sdk = ctx.toolchains[_TOOLCHAIN_TYPE].dart_sdk_info

    kernels = dep_kernels_or_none(ctx.attr.deps)
    entry_point = entry_point_library(own_files[0] if own_files else None, ctx.attr.deps)
    reasons, scan = _not_modular_reasons(ctx, tools, target_sdk, closure, own_files, own_record, kernels, entry_point)
    for flag in compile_flags:
        reasons.append("`dart_compile_flags` entry `%s` cannot be given to a kernel module compile; only `-D` defines can, as `defines`" % flag)
    if own_defines:
        reasons.append("its `defines` (%s) reach no module: give its `deps` edge `executable_defines_transition` and pass them to `modular_executable_kernel`" % ", ".join(own_defines))
    if aot_link:
        if reasons or resolved_assets:
            return None
    elif reasons:
        fail("%s compiles as kernel modules, and cannot:\n%s" % (
            ctx.label,
            "\n".join(["  - " + r for r in reasons]),
        ))

    # The executable's entry compile reads the same closure: hand the one
    # flattened copy over with the tools, so `modular_executable_kernel` does
    # not flatten it again.
    clean = struct(records = closure.records, keys = closure.keys, own_record = own_record) if closure != None else None
    return struct(closure_scan = scan, clean_closure = clean, entry_point = entry_point, **_struct_fields(tools))

def _struct_fields(value):
    """The fields of a struct as a dict, for rebuilding it with one more field."""
    return {
        name: getattr(value, name)
        for name in dir(value)
        if name not in ("to_json", "to_proto", "closure_scan", "clean_closure", "entry_point")
    }

def _clean_own_in_lib(own_paths, keys):
    """Whether one of an executable's own files lies in a clean closure package's `lib/`.

    In a clean closure every root has one owner and no root sits inside
    another package's `lib/`. A library that compiles a module lists only
    files under its own package's `lib/` (anything else makes it opaque, and
    its closure not modular), so two libraries listing one file would own one
    root, which a clean closure rules out. What `duplicated_source` can still
    find is an own file that a library lists too, and that file lies in a
    closure package's `lib/`. This answers that from the owner index, with no
    walk; when it says True, the precise scan runs.

    Args:
      own_paths: The `short_path` of each of the executable's own sources.
      keys: The `owner_keys` of the clean closure.

    Returns:
      True when some own file lies under a closure package's `lib/`.
    """
    for path in own_paths:
        for root in lib_roots_of(path):
            if root_key(root) in keys:
                return True
    return False

def shared_source_scan_needed(dep_infos, own_paths):
    """Whether a program has to expand its closure's sources to find one that two targets list.

    `duplicated_source_owners` reads every source of the closure, once per
    program. When the closure of the program's dependencies is clean
    (`clean_closure`), the only source it can find is one of the program's own
    files that lies in a closure package's `lib/` (see `_clean_own_in_lib`),
    which the closure's owner keys answer without the walk. A program whose
    closure is not clean, or carries no facts, takes the walk.

    Args:
      dep_infos: The `DartInfo` of each of the program's dependencies, None
        for a dependency without one.
      own_paths: The `short_path` of each of the program's own sources, less
        a `main` a library in `deps` lists (`entry_point_library`).

    Returns:
      False when no source of the closure can have two owners; True when the
      caller has to run `duplicated_source_owners`.
    """
    if None in dep_infos:
        return True
    clean = clean_closure(closure_facts(None, [], [], dep_infos, []))
    return clean == None or _clean_own_in_lib(own_paths, clean.keys)

def clean_entry_needs_scan(sources, keys):
    """Whether a clean closure's entry still needs the cross-package scan.

    A clean closure has one owner per package, so each module was compiled
    with every library its sources can import, and none is left to the entry.
    Only an own file of the entry that lies in a closure package's `lib/` can
    be what a module lacked; such an entry takes the scan, which gives the
    precise answer. How many sources the entry has does not matter: a test's
    bootstrap and its `main` lie outside every `lib/`.

    Args:
      sources: The entry's `struct(uri, file)` list.
      keys: The `owner_keys` of the clean closure.

    Returns:
      True when the scan has to run.
    """
    return _clean_own_in_lib([s.file.short_path for s in sources], keys)

def _closure_scan(dep_kernels):
    """The closure ownership an executable checks, flattened once.

    `owned` is flattened here: the duplicate-source check and the
    cross-package scan both read every source of the closure, and no flag
    the libraries carry answers either. The edges are flattened on first use
    and kept, since only a source with two owners or a split package reads
    them.

    Args:
      dep_kernels: The `DartKernelInfo` of each direct dependency.

    Returns:
      `struct(kernels, owned, edges)`: `kernels` is `dep_kernels`, `owned` the
      `(label, short_path)` list, and `edges` a function returning the
      `(label, dep_label)` list.
    """
    memo = {}
    edges_depset = depset(transitive = [k.edges for k in dep_kernels])

    def edges():
        if "edges" not in memo:
            memo["edges"] = edges_depset.to_list()
        return memo["edges"]

    return struct(
        kernels = dep_kernels,
        owned = depset(transitive = [k.owned for k in dep_kernels]).to_list(),
        edges = edges,
    )

def _exec_entry_inputs(ctx, dep_kernels, packages, sources, closure = None, clean = None):
    """Collects the entry module's closures and cross-package sources. Returns (dep_closure, dep_outline_closure, cross_pkg_srcs)."""
    dep_closure = depset(
        order = "postorder",
        transitive = [k.transitive_kmods for k in dep_kernels],
    )
    dep_outline_closure = depset(
        order = "postorder",
        transitive = [k.transitive_koutlines for k in dep_kernels],
    )
    if clean != None and not clean_entry_needs_scan(sources, clean.keys):
        return dep_closure, dep_outline_closure, depset(transitive = [k.cross_pkg_srcs for k in dep_kernels])
    if packages == None:
        # lint-allow: depset-flatten terminal executable entry whose cross-package scan needs every record
        records = clean.records.to_list()
        packages = ([clean.own_record] + records) if getattr(clean, "own_record", None) != None else records
    if closure == None or closure.kernels != dep_kernels:
        closure = _closure_scan(dep_kernels)
    exec_owned = closure.owned
    exec_edges = closure.edges
    own_has_lib = bool(packages and any([package_of_source(s.file.short_path, packages[:1]) != None for s in sources]))
    own_pkg = packages[0].package_name if (packages and (len(sources) > 1 or own_has_lib)) else ""
    cyclic_paths = _cyclic_source_paths(
        own_pkg,
        packages,
        exec_owned,
        exec_edges,
        packages,
        is_executable = not own_has_lib,
    )
    extra_cross_pkg = []
    if cyclic_paths and hasattr(ctx.attr, "deps"):
        extra_cross_pkg = [
            f
            for f in collect_transitive_srcs(ctx.attr.deps).to_list()
            if f.short_path in cyclic_paths
        ]
    cross_pkg_srcs = depset(
        extra_cross_pkg,
        transitive = [k.cross_pkg_srcs for k in dep_kernels],
    )
    return dep_closure, dep_outline_closure, cross_pkg_srcs

def _entry_point_in_lib(sources, packages, clean):
    """An entry module's sources, its entry point named as the front end names it.

    The front end calls a file in the `lib/` of a package it knows by its
    `package:` URI, however the compile was asked for it. The module compiler
    looks the entry point up by the URI it was given, so an entry point in a
    `lib/` has to be given by its `package:` URI. The other sources need none:
    the program reaches them through imports.

    Args:
      sources: The entry module's `struct(uri, file)` list, its entry point first.
      packages: The executable's `DartPackageInfo` records, or None with a clean closure.
      clean: The clean closure with its `own_record`, or None.

    Returns:
      `sources`, with the first one's URI changed when its file lies in the
      `lib/` of one of the program's packages.
    """
    main = sources[0]
    if main.file == None or main.uri.startswith("package:"):
        return sources
    path = main.file.short_path
    if clean != None:
        packages = [clean.own_record] if getattr(clean, "own_record", None) != None else []
        if _clean_own_in_lib([path], clean.keys):
            # lint-allow: depset-flatten terminal executable whose own entry point lies in a closure package's `lib/`: finds that package's record
            packages = packages + clean.records.to_list()
    if package_of_source(path, packages or []) == None:
        return sources
    return [struct(uri = _owned_source_uri(path, packages), file = main.file)] + sources[1:]

def modular_executable_kernel(
        ctx,
        tools,
        sources,
        packages,
        dep_kernels,
        output,
        compile,
        link,
        own_defines = [],
        native_assets = None,
        part_output = None,
        part_ref_output = None):
    """Compiles an executable's entry module, then links it to `output`.

    The entry compiles from source whatever it reaches that no dependency module
    holds, so it takes the closure's sources as inputs: an excluded file is among
    them, and the entry compiles it from source.

    Args:
      ctx: The rule context.
      tools: The struct from `find_kernel_module_tools`.
      sources: The entry module's `struct(uri, file)` list, its entry point first.
      packages: The executable's `DartPackageInfo` records, its own first; or
        None when `modular_executable_tools` was given a clean `closure`,
        whose record depset then stands in for them.
      dep_kernels: The `DartKernelInfo` of each direct dependency.
      output: The linked kernel File the executable runs.
      compile: The struct from `kernel_compile_settings()`: the frontend
        target, platform, scheme, and extra flags.
      link: The struct from `kernel_link_options()`: `use_base_dill` links
        `output` as a delta against any shared `base_dill`/`base_keys` in
        `dep_kernels` and returns `base_dill`; `platform_dill` is prepended to
        `output`, so it is a whole program a front end can load with `--from-dill`.
      own_defines: The executable's own `defines`, which its `deps` edge made
        the environment of every dependency module
        (`executable_defines_transition`). The entry compiles with the same
        canonical list, then the `//dart:extra_dart_defines` flag, exactly as
        the modules did.
      native_assets: The code-asset mapping (`native_assets.yaml`) the entry
        embeds, or None. The VM resolves each `@Native` asset of the linked
        program through it, as through a whole program's `--native-assets`.
      part_output: Optional File receiving a relative symlink to the chosen
        shared part of a dependency (or an empty file when unused), or None.
      part_ref_output: Optional File receiving the runfiles path of the chosen
        shared part of a dependency (or an empty file when unused), or None.

    Returns:
      The shared `base_dill` File if `link.use_base_dill` is True and a dependency
      provides one, or None.
    """
    validate_dart_defines(own_defines, "the `defines` attribute of %s" % ctx.label)
    sources = entry_sources_from_library(sources, getattr(tools, "entry_point", None))
    clean = getattr(tools, "clean_closure", None) if packages == None else None
    if packages == None and clean == None:
        fail("modular_executable_kernel: `packages` is None, but the tools carry no clean closure.")
    sources = _entry_point_in_lib(sources, packages, clean)
    dep_closure, dep_outline_closure, cross_pkg_srcs = _exec_entry_inputs(
        ctx,
        dep_kernels,
        packages,
        [s for s in sources if s.file != None],
        getattr(tools, "closure_scan", None),
        clean,
    )
    if clean != None:
        # The records are one per name already, in the order the merged list
        # would have, so the worker gets the same `--record` arguments from
        # the depset that it would from the list. A clean closure with no
        # record and no own package has an empty index.
        own = [clean.own_record] if getattr(clean, "own_record", None) != None else []
        key_records = _entry_key_records([s for s in sources if s.file != None], clean, ctx.attr.deps) if not cross_pkg_srcs else None
        list_closure = key_records != None and bool(own or clean.keys)
        entry_packages = (key_records if list_closure else own, clean.records) if own or clean.keys else []
    else:
        entry_packages = (packages, depset()) if packages else packages
        list_closure = False
    entry = ctx.actions.declare_directory(ctx.label.name + ".entry.kmod")
    kernel_module_action(
        ctx,
        tools,
        kernel_module_inputs(
            sources = sources,
            # The worker writes the entry's package config from the records,
            # as it does a library's, so analysis formats no closure-sized
            # JSON. The bytes are those `kernel_package_config` writes. With
            # no records the worker writes nothing, so that config stays inline.
            packages = entry_packages,
            dep_kmods = dep_outline_closure,
            extra_inputs = cross_pkg_srcs,
            dep_library_digests = dep_library_digests(dep_kernels),
            list_closure = list_closure,
            short_names = closure_config(dep_kernels, ctx.bin_dir.path) != "",
        ),
        kernel_module_outputs(
            output = entry,
            # This entry compiles in exactly one action registered by the
            # executable's own rule, so the list file stays single-owner.
            unused_inputs = True,
        ),
        kernel_module_options(
            defines = canonical_dart_defines(own_defines) + global_dart_defines(ctx),
            droppable = False,
            native_assets = native_assets,
            target_label = ("//%s:%s" % (ctx.label.package, ctx.label.name)) if not ctx.label.workspace_name else str(ctx.label),
        ),
        compile,
    )
    base_dill = None
    base_keys = None
    base_kmods = depset()
    if link.use_base_dill:
        base_dill, base_keys, base_kmods = exec_base_dill(dep_kernels)
    link_dep_closure = exec_link_closure(dep_closure, base_dill, base_keys, base_kmods)
    part = shared_test_part(ctx, dep_kernels) if (part_output != None or part_ref_output != None) else None
    kernel_link_action(
        ctx,
        link_dep_closure,
        entry,
        output,
        base_keys = base_keys,
        part = part,
        part_output = part_output if part != None else None,
        part_ref_output = part_ref_output if part != None else None,
        platform_dill = link.platform_dill,
        append_base = base_dill if link.append_base else None,
    )
    return base_dill

SHARED_TEST_PART_MIN = 64

def _best_part(ctx, dep_kernels, fields):
    best = None
    for k in dep_kernels:
        for field in fields:
            part = getattr(k, field, None)
            if part == None:
                continue

            # Never use a part from another configuration: under path mapping both
            # have one path and the wrong one would be used silently.
            if part.dill.root.path != ctx.bin_dir.path:
                continue
            if best == None or part.src_count > best.src_count:
                best = part
    return best

def best_dep_part(ctx, dep_kernels):
    """The shared part with the most sources among direct deps' `part` and `dep_part` in this configuration.

    Args:
      ctx: The library rule or aspect context, providing `bin_dir`, `//dart:dart_test_part` and `//dart:shared_test_part`.
      dep_kernels: The `DartKernelInfo` of each direct dependency.

    Returns:
      The chosen `struct(dill, keys, src_count)`, or None when the flag is off
      or no direct dependency has one in `ctx`'s configuration.
    """
    if not shared_test_part_enabled(ctx):
        return None
    return _best_part(ctx, dep_kernels, ("part", "dep_part"))

def shared_test_part(ctx, dep_kernels):
    """The shared part for a test in this configuration.

    Takes the direct dependency `part` with the most sources; only when no
    direct dependency has one in `ctx`'s configuration does it take the best
    `dep_part`. A link to a part of another configuration would name the
    wrong file under path mapping (`--experimental_output_paths=strip`),
    where both have one path and the wrong one would be used silently.

    Args:
      ctx: The test rule context, providing `bin_dir`, `//dart:dart_test_part` and `//dart:shared_test_part`.
      dep_kernels: The `DartKernelInfo` of each direct dependency.

    Returns:
      The chosen `struct(dill, keys, src_count)`, or None when the flag is off
      or no direct dependency has a `part` or `dep_part` in `ctx`'s configuration.
    """
    if not shared_test_part_enabled(ctx):
        return None
    direct = _best_part(ctx, dep_kernels, ("part",))
    if direct != None:
        return direct
    return _best_part(ctx, dep_kernels, ("dep_part",))

_TEST_API_BASE_PACKAGES = {
    "async": True,
    "boolean_selector": True,
    "collection": True,
    "coverage": True,
    "file": True,
    "glob": True,
    "matcher": True,
    "meta": True,
    "package_config": True,
    "path": True,
    "pool": True,
    "source_maps": True,
    "source_span": True,
    "stack_trace": True,
    "stream_channel": True,
    "string_scanner": True,
    "term_glyph": True,
    "test": True,
    "test_api": True,
    "vm_service": True,
    "yaml": True,
}

def _is_base_pkg_dep(dep):
    if DartInfo not in dep:
        return False
    names = [dep[DartInfo].package_name] + [r.package_name for r in owned_package_records(dep[DartInfo])]
    return any([n in _TEST_API_BASE_PACKAGES for n in names])

def _passed_on_part(ctx, deps, dep_kernels, packages):
    """The part a library of `packages` passes on; `package:test` and what it uses pass nothing on."""
    if not shared_test_part_enabled(ctx) or any([n in _TEST_API_BASE_PACKAGES for n in packages]):
        return None
    return best_dep_part(ctx, [k for d, k in zip(deps, dep_kernels) if not _is_base_pkg_dep(d)])

def _kmod_pkg_name(kmod):
    name = kmod.basename
    for suffix in (
        ".app_debug.tracked.flutter.kmod",
        ".app_debug.flutter.kmod",
        ".tracked.flutter.kmod",
        ".flutter.kmod",
        ".kmod",
    ):
        if name.endswith(suffix):
            return name[:-len(suffix)]
    return name

def _lib_kernel_gate(ctx, opaque, rule_deps, test_vm = False):
    """Returns (tools, deps, dep_kernels, env), or a reason string when no module is built.

    `env` is `struct(defines, define_file)`: the environment of the executable
    whose closure this is (the `executable_dart_defines` settings), then the
    `//dart:extra_dart_defines` flag. An exec SDK with no module compiler fails
    here, as it fails a kernel executable: the library would compile no module.
    """
    exe_env = executable_dart_defines(ctx)
    env = struct(
        defines = exe_env.defines + global_dart_defines(ctx),
        define_file = exe_env.flagfile,
    )
    if opaque:
        return "%s compiles no module: %s" % (ctx.label, opaque if type(opaque) == "string" else "its sources are not known at analysis")
    tools = kernel_tools_for(ctx)
    if tools == None:
        exec_tc = ctx.toolchains[EXEC_TOOLS_TOOLCHAIN]
        if exec_tc != None:
            fail(no_module_compiler_error(ctx.label, exec_tc.dart_sdk_info))
        return "%s compiles no module: the build registers no exec tools toolchain (`@rules_dart//dart:exec_tools_toolchain_type`)" % ctx.label
    deps = rule_deps if rule_deps != None else ctx.attr.deps

    # A test module compiles against its dependencies' test modules.
    dep_kernels = linked_kernels(deps) if test_vm else dep_kernels_or_none(deps)
    if dep_kernels == None or None in dep_kernels:
        missing = [str(dep.label) for dep in deps if DartKernelInfo not in dep and DartTestModuleInfo not in dep]
        return "%s compiles no module: its dependencies %s provide none (`DartKernelInfo`)" % (ctx.label, ", ".join(missing))
    return tools, deps, dep_kernels, env

def _lib_kernel_records(deps, own_record, own_records):
    """Returns (records, raw, own_records), or why the closure is not modular (a string)."""
    raw = depset(transitive = [dep[DartInfo].transitive_packages for dep in deps if DartInfo in dep]).to_list()
    if own_records == None:
        own_records = [own_record] if own_record != None else []
    records = own_records + raw
    inconsistent = _inconsistent_package(records)
    if inconsistent != None:
        return inconsistent
    return records, raw, own_records

def _lib_kernel_has_cycle(single_package_name, raw, owned_list, edges_list, pkgs, non_standalone):
    """Whether the library's packages form a cross-package cycle."""

    # One name for the cross-package check: a merged library owns several,
    # and its members compile in this very module, so no member can be split
    # across targets. A single-package library passes its own name as before.
    return has_cross_pkg_cycle(
        single_package_name,
        raw,
        owned = owned_list,
        edges = edges_list,
        packages = pkgs,
        non_standalone = non_standalone,
    )

def _lib_kernel_cyclic_srcs(deps, dep_kernels, own_srcs, single_package_name, raw, owned_list, edges_list, pkgs):
    """Returns (cross_pkg_srcs, dep_cross_pkg_srcs) for the cyclic case."""
    cyclic_paths = _cyclic_source_paths(
        single_package_name,
        raw,
        owned_list,
        edges_list,
        pkgs,
    )
    dep_cyclic_srcs = [
        f
        for f in collect_transitive_srcs(deps).to_list()
        if f.short_path in cyclic_paths
    ]
    return (
        depset(
            own_srcs + dep_cyclic_srcs,
            transitive = [k.cross_pkg_srcs for k in dep_kernels],
        ),
        depset(
            dep_cyclic_srcs,
            transitive = [k.cross_pkg_srcs for k in dep_kernels],
        ),
    )

def _lib_kernel_sources(package_name, lib_root, own_srcs, own_records, pkgs):
    """Returns the module's `struct(uri, file)` sources, named per owning member."""
    if len(own_records) == 1:
        cut = len(package_lib_prefix(lib_root))
        base = "package:%s/" % package_name
        return [
            library_module_source(package_name, lib_root, f) if f.is_directory else struct(uri = base + f.short_path[cut:], file = f)
            for f in own_srcs
        ]

    # A merged library's sources span its members' roots: each file is
    # named by the member package whose `lib/` holds it.
    return [
        struct(uri = _owned_source_uri(f.short_path, pkgs), file = f)
        for f in own_srcs
    ]

# Exposed for unit tests in //dart/tests.
lib_kernel_sources = _lib_kernel_sources

def _lib_kernel_seed_base(ctx, name, dep_closure, kmod, package_name, own_records, target):
    """Links the shared test base dill. Returns a struct with `base_dill`, `base_keys`, `base_kmods`, and `unseeded_base_kmods`, or None."""
    if target == "vm" and hasattr(ctx.executable, "_kernel_link") and "test" in [package_name] + [r.package_name for r in own_records]:
        base_dill = ctx.actions.declare_file(name + ".base.dill")
        base_keys = ctx.actions.declare_file(name + ".base.keys")
        seeded_dep_kmods = [
            k
            for k in dep_closure.to_list()
            if _kmod_pkg_name(k) in _TEST_API_BASE_PACKAGES
        ]
        seed_kmods = [kmod] + seeded_dep_kmods
        unseeded_kmods = [
            k
            for k in dep_closure.to_list()
            if _kmod_pkg_name(k) not in _TEST_API_BASE_PACKAGES
        ]
        kernel_link_action(
            ctx,
            dep_closure,
            entry = None,
            output = base_dill,
            seed_modules = seed_kmods,
            write_keys = base_keys,
        )
        return struct(
            base_dill = base_dill,
            base_keys = base_keys,
            base_kmods = depset(seeded_dep_kmods),
            unseeded_base_kmods = depset(unseeded_kmods),
        )
    return None

def _lib_kernel_slow_state(ctx, library, options, deps, dep_kernels):
    """The precise module state for a library needing the ownership graph.

    A merged multi-package library and a library whose own package repeats
    across the direct edge take this path: only the flattened closure tells
    which sources a cross-package split excludes. Small and rare shapes pay
    the flattening; the common single-package chain never runs it.

    Args:
      ctx: The `dart_library` rule or aspect context.
      library: The struct from `library_kernel_sources()`.
      options: The struct from `library_kernel_options()`.
      deps: The direct dependency targets.
      dep_kernels: The `DartKernelInfo` of each direct dependency.

    Returns:
      The state struct `library_kernel_info` compiles from, or why the precise
      records do not stay modular (a string).
    """
    recs = _lib_kernel_records(deps, library.own_record, library.own_records)
    if type(recs) == "string":
        return recs
    records, raw, own_records = recs
    pkgs = first_per_package(records)
    graph = lib_kernel_graph(ctx, deps, dep_kernels, library.own_srcs, records, pkgs)
    single = own_records[0].package_name if len(own_records) == 1 else ""
    has_cycle = _lib_kernel_has_cycle(
        single,
        raw,
        graph.owned_list,
        graph.edges_list,
        graph.pkgs,
        options.non_standalone,
    )
    if has_cycle and graph.need_graph:
        cross, dep_cross = _lib_kernel_cyclic_srcs(
            deps,
            dep_kernels,
            library.own_srcs,
            single,
            raw,
            graph.owned_list,
            graph.edges_list,
            graph.pkgs,
        )
    else:
        cross, dep_cross = lib_kernel_plain_srcs(
            dep_kernels,
            library.own_srcs,
            has_cycle or graph.has_upstream_cross_pkg,
        )
    return struct(
        graph = graph,
        cross_pkg_srcs = cross,
        dep_cross_pkg_srcs = dep_cross,
        module_packages = graph.pkgs,
    )

def library_kernel_info(ctx, library, compile, options):
    """The `DartKernelInfo` a `dart_library` provides.

    The module is declared only here. Nothing builds it until an executable links
    it, so a library reached only through AOT binaries compiles no module at all.

    Args:
      ctx: The `dart_library` rule or aspect context.
      library: The struct from `library_kernel_sources()`: the library's
        package identity, own sources, and own package records.
      compile: The struct from `kernel_compile_settings()`: the frontend
        target, platform, scheme, and extra flags.
      options: The struct from `library_kernel_options()`: opaqueness, the
        dependency targets, and the unused-inputs and standalone behavior.

    Returns:
      A `DartKernelInfo`.
    """

    # A test's module (`dart.vm.product` false, from `dart_test_module_aspect`) sits beside the library's own.
    test_vm = options.test_vm
    name = ("_test_vm/" if test_vm else "") + ctx.label.name
    gated = _lib_kernel_gate(ctx, options.opaque, options.rule_deps, test_vm)
    if type(gated) == "string":
        return no_kernel_module(gated)
    tools, deps, dep_kernels, env = gated
    for k in dep_kernels:
        if not k.modular:
            return no_kernel_module(getattr(k, "not_modular", None))
    if not lib_owns_compatible(library.own_records, deps):
        return no_kernel_module(
            "%s compiles no module: one of its packages has another root, or it is a second root package, among its direct dependencies' packages: a package config names one root per package" % ctx.label,
        )

    if lib_kernel_needs_graph(library, options, deps):
        state = _lib_kernel_slow_state(ctx, library, options, deps, dep_kernels)
        if type(state) == "string":
            return no_kernel_module("%s compiles no module: %s" % (ctx.label, state))
    else:
        state = lib_kernel_fast_state(ctx, library, options, deps, dep_kernels)
    graph = state.graph
    cross_pkg_srcs = state.cross_pkg_srcs
    dep_cross_pkg_srcs = state.dep_cross_pkg_srcs
    own_records = library.own_records

    dep_part = _passed_on_part(ctx, deps, dep_kernels, own_packages(own_records, library.package_name))
    bases = lib_kernel_base(dep_kernels)
    if not library.own_srcs:
        return lib_kernel_facade(graph, bases, cross_pkg_srcs, dep_part = dep_part, closure_config = closure_config(dep_kernels))
    config = closure_config(dep_kernels, ctx.bin_dir.path)

    kmod = ctx.actions.declare_directory(name + ".kmod")
    closed = library_closed_outlines(ctx)

    # An external module (another repository) is declared in full by every
    # dependant and carried by no outline, so it exists once: see
    # `ai-docs/performance/kernel-closure.md`.
    is_external = bool(ctx.label.workspace_name)
    static = closed and is_external

    # A workspace module writes its outline to a private directory and a symlink
    # action publishes it (`publish_outline`), so equal-byte body edits stop at
    # the published outline. An external-repository module writes its published
    # outline directly.
    koutline = ctx.actions.declare_directory(name + ".koutline")
    koutline_raw = None if is_external else ctx.actions.declare_directory(name + ".koutline.raw")
    sources = _lib_kernel_sources(library.package_name, library.lib_root, library.own_srcs, own_records, graph.pkgs)

    # Only the rule's own module, which writes an unused-inputs list, writes
    # and reads library digests: the aspect's fallback compile is registered
    # by several evaluations, which must declare the same outputs.
    # Locked pub packages disable LIBRARY_DIGESTS_FEATURE so they skip them.
    write_digests = options.unused_inputs and LIBRARY_DIGESTS_FEATURE not in ctx.disabled_features
    library_digests = declare_library_digests(ctx, name, koutline, library.own_srcs) if write_digests else None
    check_imports = LAYERING_FEATURE not in ctx.disabled_features and not ctx.label.workspace_name

    # With strict layering on, a main-repo module without dependency sources to
    # compile can import only its own and direct dependencies' packages, so its
    # package config needs only those records instead of the whole closure.
    packages = (
        (own_records, direct_package_records(deps)) if check_imports and not dep_cross_pkg_srcs else state.module_packages
    )
    env_keys = getattr(options, "env_keys", ["*"])
    checked_env_keys = None if "*" in env_keys else env_keys
    target_label = ("//%s:%s" % (ctx.label.package, ctx.label.name)) if not ctx.label.workspace_name else str(ctx.label)
    excluded = kernel_module_action(
        ctx,
        tools,
        kernel_module_inputs(
            sources = sources,
            packages = packages,
            dep_kmods = depset(transitive = [graph.dep_outline_inputs, graph.dep_static_outlines]) if closed and not static else graph.dep_outline_closure,
            extra_inputs = dep_cross_pkg_srcs,
            dep_library_digests = dep_library_digests(dep_kernels) if options.unused_inputs else (),
            list_closure = type(packages) == "tuple" and not dep_cross_pkg_srcs,
            short_names = config != "",
        ),
        kernel_module_outputs(
            output = kmod,
            koutline = koutline_raw or koutline,
            unused_inputs = options.unused_inputs,
            library_digests = library_digests,
            closed_outline = "static" if static else closed,
        ),
        kernel_module_options(
            defines = env.defines,
            define_file = env.define_file,
            droppable = True,
            check_imports = check_imports,
            target_label = target_label,
            own_packages = own_packages(own_records, library.package_name),
            direct_packages = direct_packages(deps),
            refused_libraries = ctx.attr._refused_dart_libraries[BuildSettingInfo].value if hasattr(ctx.attr, "_refused_dart_libraries") else (),
            env_keys = checked_env_keys,
        ),
        compile,
    )
    if koutline_raw != None:
        publish_outline(ctx, koutline_raw, koutline)
    part = None
    if shared_test_part_enabled(ctx) and options.unused_inputs and len(library.own_srcs) >= SHARED_TEST_PART_MIN and hasattr(ctx.executable, "_kernel_link"):
        part = struct(
            dill = ctx.actions.declare_file(name + ".part.dill"),
            keys = ctx.actions.declare_file(name + ".part.keys"),
            src_count = len(library.own_srcs),
        )
        kernel_link_action(
            ctx,
            depset(order = "postorder", direct = [kmod], transitive = [graph.dep_closure]),
            output = part.dill,
            part_of = kmod,
            part_keys_out = part.keys,
        )
    seeded = _lib_kernel_seed_base(ctx, name, graph.dep_closure, kmod, library.package_name, own_records, compile.target)
    if seeded != None:
        bases = seeded

        # Do not pass on a part from package:test's unseeded CLI deps (such as
        # analyzer): tests would build it and never reach it, and it would
        # shadow a smaller wrapped library's part.
        dep_part = None
    return DartKernelInfo(
        kmod = kmod,
        koutline = koutline,
        library_digests = library_digests,
        transitive_kmods = depset(order = "postorder", direct = [kmod], transitive = [graph.dep_closure]),
        transitive_koutlines = depset(order = "postorder", direct = [koutline], transitive = [graph.dep_outline_closure]),
        outline_inputs = depset([koutline]) if closed and not static else None,
        static_outlines = (depset(order = "postorder", direct = [koutline], transitive = [graph.dep_outline_closure]) if static else graph.dep_static_outlines) if closed else None,
        modular = True,
        closure_excluded = depset(direct = [excluded], transitive = [graph.upstream_excluded]),
        cross_pkg_srcs = cross_pkg_srcs,
        owned = graph.owned,
        edges = graph.edges,
        base_dill = bases.base_dill,
        base_keys = bases.base_keys,
        base_kmods = bases.base_kmods,
        unseeded_base_kmods = bases.unseeded_base_kmods,
        closure_config = config,
        part = part,
        dep_part = dep_part,
    )

def library_own_module(ctx, rule_attr, rule_files, info):
    """The providers of a `dart_library`'s own module compile, if it has one.

    The one module a library compiles with an unused-inputs list and library
    digests. The `dart_library` rule registers it by default;
    `dart_library_module_aspect` registers it in its place when
    `//dart:library_vm_modules` is off. Either way one registration serves
    every kernel module aspect evaluation of the library. A library with no
    module (opaque, or unresolvable against its dependencies) yields nothing,
    and `dart_kernel_module_aspect` states why for it
    (`DartKernelInfo.not_modular`).

    Args:
      ctx: The rule or aspect context.
      rule_attr: The library's attributes (`ctx.attr` or `ctx.rule.attr`).
      rule_files: The library's files (`ctx.files` or `ctx.rule.files`).
      info: The library's `DartInfo`.

    Returns:
      `[DartKernelInfo, DartKernelCycleInfo]`, or `[]`.
    """
    module_inputs = library_module_inputs(rule_attr, rule_files, info)
    kernel_info = library_kernel_info(
        ctx,
        library_kernel_sources(
            package_name = module_inputs.package_name,
            lib_root = module_inputs.lib_root,
            own_srcs = module_inputs.own_srcs,
            own_record = module_inputs.own_record,
            own_records = module_inputs.own_records,
        ),
        kernel_compile_settings(product = library_vm_product(ctx)),
        library_kernel_options(
            opaque = module_inputs.opaque_reason,
            rule_deps = module_inputs.rule_deps,
            unused_inputs = True,
            env_keys = getattr(rule_attr, "env_keys", ["*"]),
        ),
    )
    if not kernel_info.modular:
        return []
    single = module_inputs.package_name if len(module_inputs.own_records) == 1 else ""
    has_cross = lib_has_cross(single, module_inputs.rule_deps, False)
    return [kernel_info, DartKernelCycleInfo(has_cross = has_cross)]

def _dart_library_module_aspect_impl(target, ctx):
    if ctx.rule.kind != "dart_library" or library_vm_modules_enabled(ctx):
        return []
    return library_own_module(ctx, ctx.rule.attr, ctx.rule.files, target[DartInfo])

dart_library_module_aspect = aspect(
    implementation = _dart_library_module_aspect_impl,
    attr_aspects = ["deps", "library"],
    attrs = KERNEL_MODULE_ATTRS | DART_TEST_PART_ATTR | EXTRA_DART_DEFINES_ATTR | LIBRARY_VM_MODULES_ATTR,
    toolchains = MODULAR_KERNEL_TOOLCHAINS,
    doc = "Compiles each `dart_library`'s own module once, for every `dart_kernel_module_aspect` evaluation, when `//dart:library_vm_modules` is off. It has no parameters, so executables with different `compile_mode` or `link_modules` share it.",
)

def _aspect_module(target, ctx, product, test_vm):
    """Compiles the module of the library `target` from an aspect. Returns its `DartKernelInfo` and `has_cross`."""
    inputs = library_module_inputs(ctx.rule.attr, ctx.rule.files, target[DartInfo])
    single = inputs.package_name if len(inputs.own_records) == 1 else ""

    # A library's test module is registered once, by the one parameterless aspect, as its own module is by the rule.
    own_module = test_vm and DartKernelInfo in target
    non_standalone = not own_module and _has_no_analyze_tag(ctx)
    info = library_kernel_info(
        ctx,
        library_kernel_sources(
            package_name = inputs.package_name,
            lib_root = inputs.lib_root,
            own_srcs = inputs.own_srcs,
            own_record = inputs.own_record,
            own_records = inputs.own_records,
        ),
        kernel_compile_settings(product = product),
        library_kernel_options(
            opaque = inputs.opaque_reason,
            rule_deps = inputs.rule_deps,
            unused_inputs = own_module,
            non_standalone = non_standalone,
            test_vm = test_vm,
            env_keys = getattr(ctx.rule.attr, "env_keys", ["*"]),
        ),
    )
    return info, lib_has_cross(single, inputs.rule_deps, non_standalone)

def _dart_kernel_module_aspect_impl(target, ctx):
    if DartKernelInfo in target:
        return []
    mode = resolve_compile_mode(
        ctx.attr.compile_mode,
        ctx.attr._auto_binary_mode[BuildSettingInfo].value,
        ctx.var["COMPILATION_MODE"],
    )
    linked = mode == "kernel" or (resolve_link_modules(ctx.attr.link_modules, ctx.attr._link_modules_setting[BuildSettingInfo].value) and mode in ("exe", "aot-snapshot", "jit-snapshot"))
    if DartInfo not in target or not linked or not ctx.attr.modular_kernel:
        return [no_kernel_module()]
    library = getattr(ctx.rule.attr, "library", None)
    if library != None and DartKernelInfo in library:
        return [library[provider] for provider in (DartKernelInfo, DartKernelCycleInfo) if provider in library]
    info, has_cross = _aspect_module(target, ctx, product = ctx.attr._vm_product[BuildSettingInfo].value, test_vm = False)
    return [info, DartKernelCycleInfo(has_cross = has_cross)]

dart_kernel_module_aspect = aspect(
    implementation = _dart_kernel_module_aspect_impl,
    attr_aspects = ["deps", "library"],
    requires = [dart_library_module_aspect],
    attrs = KERNEL_MODULE_ATTRS | DART_TEST_PART_ATTR | EXTRA_DART_DEFINES_ATTR | {
        "compile_mode": attr.string(
            doc = "The originating executable's `compile_mode` (`kernel` for `dart_test`). Defaults to `kernel`.",
            default = "kernel",
            values = ["exe", "aot-snapshot", "kernel", "jit-snapshot", "auto"],
        ),
        "_auto_binary_mode": attr.label(
            doc = "The `//dart:auto_binary_mode` setting, which resolves an originating `compile_mode` of `auto`.",
            default = Label("//dart:auto_binary_mode"),
            providers = [BuildSettingInfo],
        ),
        "modular_kernel": attr.bool(
            doc = "Whether the originating executable compiles modularly against dependency `.kmod` outputs. Defaults to `True`.",
            default = True,
        ),
        "_link_modules_setting": attr.label(
            doc = "The `//dart:link_modules` setting: false turns off the linked path of every `exe`, `aot-snapshot` and `jit-snapshot` binary.",
            default = Label("//dart:link_modules"),
            providers = [BuildSettingInfo],
        ),
        "link_modules": attr.bool(default = True, doc = "The `dart_binary`'s `link_modules`; `True` only because Bazel refuses a `False` default for a parameter the rule lacks."),
    },
    toolchains = MODULAR_KERNEL_TOOLCHAINS,
    doc = "Compiles each `dart_library` in a modular executable's or test's closure to a `.kmod` directory.",
)

def _dart_test_module_aspect_impl(target, ctx):
    if DartInfo not in target or not ctx.attr._test_module_aspect[BuildSettingInfo].value:
        return []
    library = getattr(ctx.rule.attr, "library", None)
    if library != None and (DartKernelInfo in library or DartTestModuleInfo in library):
        # A target that forwards a library, with its `DartKernelInfo` or without.
        return [library[DartTestModuleInfo]] if DartTestModuleInfo in library else []
    if DartKernelInfo in target:
        kmod = target[DartKernelInfo].kmod
        if library != None or (kmod != None and kmod.owner != ctx.label):
            return []  # It forwards a library this aspect does not reach, whose own module serves the test.
    info, has_cross = _aspect_module(target, ctx, product = False, test_vm = True)
    return [DartTestModuleInfo(kernel = info, has_cross = has_cross)]

# Parameterless: an aspect with parameters evaluates once for each way a rule
# states them, and a module that writes an unused-inputs list can only be
# registered once. It returns only `DartTestModuleInfo`, beside the
# `dart_kernel_module_aspect` of the same edge, which keeps the `DartKernelInfo`
# of a library without a module of its own.
dart_test_module_aspect = aspect(
    implementation = _dart_test_module_aspect_impl,
    attr_aspects = ["deps", "library"],
    # With `//dart:library_vm_modules` off, the library's own module comes from this aspect.
    requires = [dart_library_module_aspect],
    attrs = KERNEL_MODULE_ATTRS | DART_TEST_PART_ATTR | EXTRA_DART_DEFINES_ATTR | {
        "_test_module_aspect": attr.label(
            doc = "The `//dart:test_module_aspect` setting: off, this aspect registers nothing.",
            default = Label("//dart:test_module_aspect"),
            providers = [BuildSettingInfo],
        ),
    },
    toolchains = MODULAR_KERNEL_TOOLCHAINS,
    doc = "While `//dart:test_module_aspect` is on, compiles each `dart_library` in a test's closure (through `deps` and `library`) once more, with `dart.vm.product` false, under `_test_vm/`. A library registers its own module alone, so one that no test reaches pays nothing.",
)

def _dir_lib(f):
    return f.path + "/lib"

def _dirname(f):
    return f.dirname

def _closure_kmod_arg(f):
    root = getattr(getattr(f, "root", None), "path", "")
    if not root or not f.path.startswith(root + "/"):
        return f.path
    rel = f.path[len(root) + 1:]
    parts = root.split("/")
    if len(parts) == 3 and parts[0] == "bazel-out":
        cfg = parts[1]
        st_idx = cfg.find("-ST-")
        st = cfg[st_idx:] if st_idx >= 0 else ""
        return "=%s|%s|%s" % (st, parts[2], rel)
    return "=" + rel

def _root_path(f):
    return getattr(getattr(f, "root", None), "path", "")
