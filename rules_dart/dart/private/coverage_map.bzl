"""The `<name>.coverage_map.json` of a `dart_test`, and the origins it needs for `srcs_dir`.

The launcher turns the VM's coverage into LCOV with the map: a JSON object of the
source URIs the VM reports to the **exec path** of the file (`File.path`), which
is what `COVERAGE_MANIFEST` lists and the report's `SF:` records name.

The map is written by an action, only under `bazel coverage`. A directory source
(a `dart_library(srcs_dir = ...)` over a `dart_source_set`) holds files only the
execution knows, so its entries come from that action too. The
`dart_source_set` that assembled the directory records, for every staged file,
the exec path of the input it was copied from (`CoverageOriginInfo`), and the map
names that input, the file `COVERAGE_MANIFEST` lists.

The same action writes `<name>.coverage_ignores.json`: the `// coverage:ignore-*`
lines of the instrumented sources that the test's kernel holds. The launcher
reads it in place of the sources, so an edit runs only the tests whose kernel or
whose ignored lines it changes, as under `bazel test`.

This module loads only `dart_info.bzl` from the rest of `dart/private`:
`source_set.bzl` returns `CoverageOriginInfo`, so it must be loadable from there.
"""

load("//dart/private:dart_info.bzl", "package_lib_prefix")

_COPY_TOOLCHAIN_TYPE = Label("//dart:copy_toolchain_type")
_DEFAULT_SCHEME = "org-dartlang-root"

# The toolchain that supplies `copy_tree`, which also completes a map for
# directory sources.
COVERAGE_MAP_TOOLCHAINS = [_COPY_TOOLCHAIN_TYPE]

CoverageOriginInfo = provider(
    doc = """Where the files of an assembled directory came from, for `bazel coverage`.

Private to rules_dart: `dart_source_set` returns it, `dart_library` forwards it across
`srcs_dir`, `deps` and `members`, and `dart_test` reads it. Not part of any public provider.""",
    fields = {
        "maps": "depset of JSON files, each an object of a staged file's path to the exec path of its input.",
        "generated": "depset of the generated Dart files that rules the instrumentation filter selects own.",
        "sources": "depset of the Dart files (source and generated) that rules the instrumentation filter selects own.",
    },
)

def forward_origins(targets, direct = [], generated = []):
    """The `CoverageOriginInfo` a rule returns: its own maps, generated files, and instrumented sources plus those of `targets`.

    Args:
      targets: Targets whose origin maps and instrumented files are forwarded; those without any are skipped.
      direct: Origin map Files this rule writes itself.
      generated: The rule's own source Files; see `instrumented_generated` and `instrumented_sources`.

    Returns:
      A `CoverageOriginInfo`.
    """
    return CoverageOriginInfo(
        maps = depset(
            direct = direct,
            transitive = [t[CoverageOriginInfo].maps for t in targets if CoverageOriginInfo in t],
        ),
        generated = depset(
            direct = instrumented_generated(generated),
            transitive = [t[CoverageOriginInfo].generated for t in targets if CoverageOriginInfo in t],
        ),
        sources = depset(
            direct = instrumented_sources(generated),
            transitive = [t[CoverageOriginInfo].sources for t in targets if CoverageOriginInfo in t],
        ),
    )

def instrumented_sources(files):
    """The Dart files among `files` (both source and generated).

    A rule calls this for its own sources when the instrumentation filter selects
    it (`ctx.coverage_instrumented()`), and passes nothing otherwise, so that
    `write_coverage_files` can look for `// coverage:ignore-*` comments in them.

    Args:
      files: Files a rule owns.

    Returns:
      The non-directory `.dart` Files among them.
    """
    return [f for f in files if f.extension == "dart" and not f.is_directory]

def instrumented_generated(files):
    """The generated Dart files among `files`.

    Bazel's `COVERAGE_MANIFEST` lists source files only, so the launcher is told
    these by name. A rule calls this for its own sources when the instrumentation
    filter selects it (`ctx.coverage_instrumented()`), and passes nothing otherwise.

    Args:
      files: Files a rule owns.

    Returns:
      The generated, non-directory `.dart` Files among them.
    """
    return [f for f in files if f.extension == "dart" and not f.is_source and not f.is_directory]

def write_generated_list(ctx, own_files, targets):
    """Writes `<name>.coverage_generated`: the exec paths of generated Dart files to instrument.

    Args:
      ctx: The `dart_test` rule context.
      own_files: The test's own source Files, listed only when the filter selects the test.
      targets: The `deps` whose generated files are listed.

    Returns:
      The File, one exec path per line.
    """
    generated = forward_origins(targets, [], own_files if ctx.coverage_instrumented() else []).generated
    out = ctx.actions.declare_file(ctx.label.name + ".coverage_generated")
    args = ctx.actions.args()
    args.set_param_file_format("multiline")
    args.add_all(generated, map_each = _exec_path_line)
    ctx.actions.write(output = out, content = args)
    return out

def _exec_path_line(f):
    """The exec path of `f` with `/` separators."""
    return f.path.replace("\\", "/")

def _file_record(f):
    """The `--file` record for one Dart file (a directory source is expanded to its files); none otherwise."""
    if f.extension != "dart":
        return []
    return ["--file", f.path, f.short_path]

def _dir_record(f):
    """The `--dir` record for a directory source; none for any other file."""
    if not f.is_directory:
        return []
    return ["--dir", f.path, f.short_path]

def _package_record(pkg):
    """The `--package` record for one `DartPackageInfo`."""
    return ["--package", pkg.package_name, package_lib_prefix(pkg.lib_root), pkg.lib_root]

def write_coverage_map(ctx, dep_srcs, own_files, packages, scheme = _DEFAULT_SCHEME):
    """Writes `<name>.coverage_map.json` alone, for a rule set that stages the sources in the runfiles.

    rules_flutter 1.8.0 and older call this.

    Args:
      ctx: The test rule context, with the copy toolchain.
      dep_srcs: Depset of the Files of the test's dependencies' transitive sources.
      own_files: The test's own source Files.
      packages: The `DartPackageInfo` records the compile resolves against.
      scheme: Multi-root URI scheme for files without a `package:` URI.

    Returns:
      The `<name>.coverage_map.json` File.
    """
    return write_coverage_files(ctx, ctx.attr.deps, dep_srcs, own_files, packages, None, scheme = scheme).map

# What `Isolate.spawnUri` runs in the JIT VM of a test beside a `.dart` file: a
# kernel and a JIT snapshot. That VM refuses AOT snapshots and executables.
_PROGRAM_EXTENSIONS = ["dill", "jit", "snapshot"]

def _maybe_program(f):
    # A build can put a program under any name, and no provider has to say so. Of
    # a checked-in file only the name is known here.
    if f.is_source and f.extension.lower() not in _PROGRAM_EXTENSIONS:
        return None
    return "--every-source"

def _maybe_program_symlink(entry):
    return _maybe_program(entry.target_file)

def write_coverage_files(ctx, targets, dep_srcs, own_files, packages, kernels, data = None, scheme = _DEFAULT_SCHEME, part_ref = None, part_dill = None):
    """Writes `<name>.coverage_map.json` and `<name>.coverage_ignores.json` with one action.

    The sources reach the action as lazily expanded records of a params file, so
    analysis never flattens the closure. The action maps each Dart file to its
    multi-root (`scheme`, default `org-dartlang-root`) and `package:` URIs, and
    a directory source to its files.

    It opens only the instrumented sources that one of `kernels` holds, for their
    `// coverage:ignore-*` lines. `<name>.coverage_map.unused_inputs` lists the
    other plain sources, so an edit of one of those does not rerun it, while
    added, removed, or renamed plain sources change the params file, a source
    that a kernel now reaches changes that kernel, and directory sources
    (`srcs_dir`) stay ordinary used inputs.

    Args:
      ctx: The test rule context, with the copy toolchain.
      targets: The test's dependencies, whose origin maps and instrumented sources count.
      dep_srcs: Depset of the Files of the test's dependencies' transitive sources.
      own_files: The test's own source Files.
      packages: The `DartPackageInfo` records the compile resolves against.
      kernels: The kernel Files the test runs from, or None to write the map alone.
      data: The runfiles that the `data` and `resources` of the test and of its
        dependencies bring. A test can start a program among them, whose kernel
        is not known here: with a generated file in them, or one named like a
        program, every instrumented source counts as held. A source that is not
        read is listed as such, and the launcher fails when the test reports it.
      scheme: Multi-root URI scheme for files without a `package:` URI; defaults
        to `"org-dartlang-root"`.
      part_ref: Optional `<name>.part_ref` manifest File naming `part_dill` when
        the test uses a shared part (empty when unused).
      part_dill: Optional shared part `.dill` File paired with `part_ref`, read
        for held sources only when `part_ref` is non-empty.

    Returns:
      `struct(map, ignores)`: the two JSON Files; `ignores` is None without `kernels`.
    """
    if (part_ref != None) != (part_dill != None):
        fail("write_coverage_files: `part_ref` and `part_dill` must be passed together.")
    out = ctx.actions.declare_file(ctx.label.name + ".coverage_map.json")
    unused_inputs = ctx.actions.declare_file(ctx.label.name + ".coverage_map.unused_inputs")
    ignores = None
    origins = forward_origins(targets, [], own_files if kernels != None and ctx.coverage_instrumented() else [])
    maps = origins.maps
    args = ctx.actions.args()
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")
    args.add("--coverage-map")
    args.add(out.path)
    args.add("--unused-inputs-out")
    args.add(unused_inputs.path)
    if scheme and scheme != _DEFAULT_SCHEME:
        args.add("--scheme", scheme)
    args.add_all(packages, map_each = _package_record)
    args.add_all(maps, before_each = "--origin-map")
    for srcs in [dep_srcs, own_files]:
        args.add_all(srcs, map_each = _dir_record, expand_directories = False)
        args.add_all(srcs, map_each = _file_record, expand_directories = True)
    part_inputs = []
    if kernels != None:
        ignores = ctx.actions.declare_file(ctx.label.name + ".coverage_ignores.json")
        args.add("--ignores-out")
        args.add(ignores.path)
        if data != None:
            args.add_all(data.files, map_each = _maybe_program, expand_directories = False, uniquify = True)
            for links in [data.symlinks, data.root_symlinks]:
                args.add_all(links, map_each = _maybe_program_symlink, expand_directories = False, uniquify = True)
        args.add_all(kernels, before_each = "--kernel")
        if part_ref != None:
            args.add("--part-ref")
            args.add(part_ref.path)
            args.add(part_dill.path)
            part_inputs = [part_ref, part_dill]
        args.add_all(origins.sources, before_each = "--instrumented")
    copy_tc = ctx.toolchains[_COPY_TOOLCHAIN_TYPE]
    ctx.actions.run(
        executable = copy_tc.launch.executable,
        arguments = copy_tc.launch.prefix + [args],
        inputs = depset(
            direct = copy_tc.launch.inputs + own_files + (kernels or []) + part_inputs,
            transitive = [copy_tc.launch.sdk_inputs, maps, dep_srcs] + ([origins.sources] if kernels != None else []),
        ),
        tools = depset(
            direct = copy_tc.launch.inputs,
            transitive = [copy_tc.launch.runtime_files],
        ),
        outputs = [out, unused_inputs] + ([ignores] if ignores != None else []),
        unused_inputs_list = unused_inputs,
        mnemonic = "DartCoverageMap",
        progress_message = "Mapping coverage sources of %{label}",
        toolchain = _COPY_TOOLCHAIN_TYPE,
    )
    return struct(map = out, ignores = ignores)
