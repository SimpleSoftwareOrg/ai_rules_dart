"""Analysis tests for an executable's `defines` as configuration.

A `dart_test`, or a `dart_binary` that links modules, makes its own `defines`
the configuration of its `deps` edge. Every module of its closure compiles with
them, its entry compiles with the same canonical list, and it stays modular.
Bazel keys an action by its outputs, and a module's outputs live in its
configuration's output directory, so equal module paths are one set of module
actions. The tests pin:

- a test and a kernel binary with `defines` link modules (`DartKernelLink`),
  and the entry and every dependency module carry the canonical `-D`s;
- two tests with equal `defines`, written in another order and with a
  repeated key, compile the same modules;
- a test with other `defines`, or none, compiles the same number of modules,
  none shared with the first;
- an `exe` binary, which compiles from sources, leaves its closure in the
  configuration of a binary without `defines`;
- the closure facts a test with `defines` reads through its `deps` edge are
  those of the transitioned configuration, and still clean, so it keeps the
  clean-closure fast path (`clean_closure`, `executable_package`);
- every module compile, whatever `defines` its executable sets and whether it
  is a test or a binary, runs one module compiler, built in one exec
  configuration: Bazel keys a persistent worker by its tool, so one compiler
  is one worker pool for every flavour;
- no tool those executables' module compiles and links run (the kernel
  linker, the import check) is built in an exec configuration that carries
  the Dart settings of the closure above it (`-exec-ST-`): every `defines`
  set and every test configuration runs the same tools, built once;
- a library whose `env_keys` leave out a key, or the `"*"`, of a dependency
  fails analysis, naming both targets and the keys; one that lists them
  passes them on.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//dart:providers.bzl", "DartInfo", "DartKernelInfo")
load("//dart:utils.bzl", "DartDefinesInfo", "EXECUTABLE_DEFINES_FILE_SETTING", "EXECUTABLE_DEFINES_SETTING", "executable_defines_settings")
load("//dart/private:build_settings.bzl", "DartEnvKeysInfo")
load("//dart/private:closure_facts.bzl", "clean_closure", "facts_of")

visibility(["//dart/tests/..."])

_FIXTURE = "//dart/tests/executable_defines_fixture"

_ModulesInfo = provider(
    doc = "The module compiles below one executable.",
    fields = {
        "kmods": "depset of module directory paths.",
        "argv": "depset of (label, its `-D`s joined by spaces) for each library's module compile.",
        "full_argv": "depset of (label, full argv tuple) for each library's module compile.",
        "compilers": "depset of the module compiler path each library's module compile runs.",
        "clean": "Whether every direct dependency's closure facts are clean, as `executable_package` reads them.",
        "exec_st": "depset of the inputs of those actions built in an exec configuration that carries Starlark settings.",
    },
)

# The actions below an executable that run a Dart tool.
_TOOL_MNEMONICS = ["DartKernel", "DartImportCheck", "DartKernelLink"]

def _request_argv(actions, action):
    """The request of a module compile: its `argv`, followed by the lines of its `--closure-file`."""
    argv = action.argv
    if "--closure-file" not in argv:
        return argv
    path = argv[argv.index("--closure-file") + 1]
    for a in actions:
        if a.content != None and [f for f in a.outputs.to_list() if f.path == path]:
            return argv + a.content.split("\n")
    fail("no action writes %s" % path)

def _modules_aspect_impl(target, ctx):
    deps = getattr(ctx.rule.attr, "deps", [])
    kmods = []
    argv = []
    full_argv = []
    compilers = []
    exec_st = []
    for action in target.actions:
        if action.mnemonic in _TOOL_MNEMONICS:
            exec_st.extend([f.path for f in action.inputs.to_list() if "-exec-ST-" in f.path])
    if DartKernelInfo in target and target[DartKernelInfo].kmod != None:
        kmods.append(target[DartKernelInfo].kmod.path)
        for action in target.actions:
            if action.mnemonic == "DartKernel":
                req_argv = _request_argv(target.actions, action)
                argv.append((str(target.label), " ".join([a for a in req_argv if a.startswith("-D") and not a.startswith("-Ddart.vm.")])))
                full_argv.append((str(target.label), tuple(action.argv)))

                # `dartaotruntime [--old_gen_heap_size=... --new_gen_semi_max_size=... --dontneed_on_sweep] <module compiler> ...`.
                compilers.append([a for a in action.argv[1:] if "module_compiler" in a][0])
    clean = all([DartInfo in d and clean_closure(facts_of(d[DartInfo])) != None for d in deps])
    return [_ModulesInfo(
        clean = clean,
        kmods = depset(kmods, transitive = [d[_ModulesInfo].kmods for d in deps if _ModulesInfo in d]),
        argv = depset(argv, transitive = [d[_ModulesInfo].argv for d in deps if _ModulesInfo in d]),
        full_argv = depset(full_argv, transitive = [d[_ModulesInfo].full_argv for d in deps if _ModulesInfo in d]),
        compilers = depset(compilers, transitive = [d[_ModulesInfo].compilers for d in deps if _ModulesInfo in d]),
        exec_st = depset(exec_st, transitive = [d[_ModulesInfo].exec_st for d in deps if _ModulesInfo in d]),
    )]

_modules_aspect = aspect(
    implementation = _modules_aspect_impl,
    attr_aspects = ["deps"],
)

_CompareInfo = provider(doc = "Each executable's modules, by target name.", fields = ["executables"])

def _compare_impl(ctx):
    return [_CompareInfo(executables = {
        t.label.name: struct(
            clean = t[_ModulesInfo].clean,
            kmods = sorted(t[_ModulesInfo].kmods.to_list()),
            argv = t[_ModulesInfo].argv.to_list(),
            full_argv = t[_ModulesInfo].full_argv.to_list(),
            compilers = t[_ModulesInfo].compilers.to_list(),
            exec_st = t[_ModulesInfo].exec_st.to_list(),
        )
        for t in ctx.attr.executables
    })]

_compare = rule(
    implementation = _compare_impl,
    attrs = {"executables": attr.label_list(aspects = [_modules_aspect])},
)

def _shares_test_impl(ctx):
    env = analysistest.begin(ctx)
    e = analysistest.target_under_test(env)[_CompareInfo].executables
    a = e["test_a"].kmods
    asserts.equals(env, 2, len(a), "the closure has two library modules, got %s" % a)
    asserts.equals(env, a, e["test_a_twin"].kmods, "equal defines must share every module")
    for other in ["test_b", "test_plain"]:
        asserts.equals(env, len(a), len(e[other].kmods), "%s must compile the closure's modules once" % other)
        asserts.equals(env, [], [k for k in e[other].kmods if k in a], "%s must share no module with other defines" % other)
    for label, defines in e["test_a"].argv:
        asserts.equals(env, "-DA=1 -DB=2", defines, "%s: the module must take the test's canonical defines" % label)
    for label, defines in e["test_plain"].argv:
        asserts.equals(env, "", defines, "%s: a test without defines adds none" % label)
    for label, defines in e["kernel_a"].argv:
        asserts.equals(env, "-DA=1 -DB=2", defines, "%s: the module must take the binary's defines" % label)
    for name in ["test_a", "test_b", "test_plain", "kernel_a"]:
        asserts.true(env, e[name].clean, "%s: the closure facts behind its deps edge must stay clean" % name)
    asserts.equals(
        env,
        e["exe_plain"].kmods,
        e["exe_a"].kmods,
        "a binary that compiles from sources must leave its closure's configuration alone",
    )
    compilers = {}
    for name in ["test_a", "test_b", "test_plain", "kernel_a", "kernel_plain"]:
        asserts.true(env, len(e[name].compilers) > 0, "%s: no module compile found" % name)
        for compiler in e[name].compilers:
            asserts.true(env, "module_compiler" in compiler, "%s: %s is not the module compiler" % (name, compiler))
            compilers.setdefault(compiler, []).append(name)
    asserts.equals(
        env,
        1,
        len(compilers),
        "every executable must compile its modules with one module compiler, " +
        "built in one exec configuration (one worker pool), got %s" % compilers,
    )
    for name in ["test_a", "test_b", "test_plain", "kernel_a", "kernel_plain"]:
        asserts.equals(
            env,
            [],
            sorted(e[name].exec_st)[:5],
            "%s: its Dart actions must run tools built in the plain exec configuration, " % name +
            "not one that carries the closure's Dart settings (one per flavour)",
        )
    return analysistest.end(env)

_shares_test = analysistest.make(_shares_test_impl)

def _modular_entry_test_impl(ctx):
    env = analysistest.begin(ctx)
    mnemonics = [a.mnemonic for a in analysistest.target_actions(env)]
    asserts.true(env, "DartKernelLink" in mnemonics, "an executable with defines must link modules, got %s" % mnemonics)
    entries = [a for a in analysistest.target_actions(env) if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(entries), "one entry module compile, got %s" % mnemonics)
    if entries:
        defines = [a for a in _request_argv(analysistest.target_actions(env), entries[0]) if a.startswith("-D") and not a.startswith("-Ddart.vm.")]
        asserts.equals(env, ["-DA=1", "-DB=2"], defines, "the entry must take the canonical defines")
    return analysistest.end(env)

_modular_entry_test = analysistest.make(_modular_entry_test_impl)

def _fake_defines_file_impl(ctx):
    f = ctx.actions.declare_file(ctx.label.name + ".txt")
    ctx.actions.write(f, "-DEXTRA=from_file\n")
    return [DartDefinesInfo(flagfile = f)]

_fake_defines_file = rule(
    implementation = _fake_defines_file_impl,
)

def _defines_file_transition_impl(_settings, attr):
    return executable_defines_settings(
        defines = ["A=1", "EXTRA=foo"],
        defines_file = attr.defines_file,
    )

_defines_file_transition = transition(
    implementation = _defines_file_transition_impl,
    inputs = [],
    outputs = [EXECUTABLE_DEFINES_SETTING, EXECUTABLE_DEFINES_FILE_SETTING],
)

def _with_defines_file_impl(_ctx):
    return []

_with_defines_file = rule(
    implementation = _with_defines_file_impl,
    attrs = {
        "deps": attr.label_list(
            cfg = _defines_file_transition,
        ),
        "defines_file": attr.label(),
    },
)

def _read_env_trimming_test_impl(ctx):
    env = analysistest.begin(ctx)
    e = analysistest.target_under_test(env)[_CompareInfo].executables
    t1 = e["trimmed_test_1"]
    t2 = e["trimmed_test_2"]
    t3 = e["trimmed_test_3"]

    # Both libraries are in the closure of trimmed_test_1 and trimmed_test_2.
    asserts.equals(env, 2, len(t1.kmods))
    asserts.equals(
        env,
        t1.kmods,
        t2.kmods,
        "executables differing only in untrimmed EXTRA must share trimmed_lib and empty_env_lib",
    )

    # empty_env_lib (env_keys = []) is shared even when A changes in trimmed_test_3,
    # whereas trimmed_lib (env_keys = ["A"]) changes configuration.
    empty_1 = [k for k in t1.kmods if "empty_env_lib" in k]
    empty_3 = [k for k in t3.kmods if "empty_env_lib" in k]
    trimmed_1 = [k for k in t1.kmods if "trimmed_lib" in k]
    trimmed_3 = [k for k in t3.kmods if "trimmed_lib" in k]
    asserts.equals(env, 1, len(empty_1))
    asserts.equals(env, empty_1, empty_3, "empty env_keys library must be shared across differing A")
    asserts.equals(env, 1, len(trimmed_1))
    asserts.true(env, trimmed_1 != trimmed_3, "trimmed_lib must differ when A changes")

    t1_argv = {lbl: d for lbl, d in t1.argv}
    for lbl, d in t1_argv.items():
        if "trimmed_lib" in lbl:
            asserts.equals(env, "-DA=1", d)
        elif "empty_env_lib" in lbl:
            asserts.equals(env, "", d)

    t1_full = {lbl: a for lbl, a in t1.full_argv}
    for lbl, a in t1_full.items():
        if "trimmed_lib" in lbl:
            asserts.true(env, "--check-env-keys" in a, "expected --check-env-keys in %s" % (a,))
            asserts.true(env, "--env-key" in a and "A" in a, "expected --env-key A in %s" % (a,))

    # With a DartDefinesInfo file set, defines stay untrimmed on trimmed_lib.
    file_mod = e["with_defines_file_probe"]
    file_argv = {lbl: d for lbl, d in file_mod.argv}
    for lbl, d in file_argv.items():
        if "trimmed_lib" in lbl:
            asserts.equals(env, "-DA=1 -DEXTRA=foo", d)
        elif "empty_env_lib" in lbl:
            asserts.equals(env, "-DA=1 -DEXTRA=foo", d)
    return analysistest.end(env)

_read_env_trimming_test = analysistest.make(_read_env_trimming_test_impl)

def _uncovered_env_keys_test_impl(ctx):
    env = analysistest.begin(ctx)
    for message in ctx.attr.messages:
        asserts.expect_failure(env, message)
    return analysistest.end(env)

_uncovered_env_keys_test = analysistest.make(
    _uncovered_env_keys_test_impl,
    expect_failure = True,
    attrs = {"messages": attr.string_list(doc = "Substrings the analysis error holds.")},
)

def _covered_env_keys_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(env, ["A", "B"], analysistest.target_under_test(env)[DartEnvKeysInfo].keys)
    return analysistest.end(env)

_covered_env_keys_test = analysistest.make(_covered_env_keys_test_impl)

def executable_defines_test_suite(name):
    """Fixtures and tests for an executable's `defines` as configuration.

    Args:
        name: The test suite name.
    """
    _fake_defines_file(
        name = name + "_fake_defines_file",
        tags = ["manual"],
    )
    _with_defines_file(
        name = "with_defines_file_probe",
        deps = [_FIXTURE + "/trimmed:trimmed_lib"],
        defines_file = ":" + name + "_fake_defines_file",
        testonly = True,
        tags = ["manual"],
    )
    _compare(
        name = name + "_compare",
        executables = [
            _FIXTURE + ":" + n
            for n in ["test_a", "test_a_twin", "test_b", "test_plain", "kernel_a", "kernel_plain", "exe_a", "exe_plain"]
        ],
        testonly = True,
        tags = ["manual"],
    )
    _compare(
        name = name + "_trim_compare",
        executables = [
            _FIXTURE + ":" + n
            for n in ["trimmed_test_1", "trimmed_test_2", "trimmed_test_3"]
        ] + [":with_defines_file_probe"],
        testonly = True,
        tags = ["manual"],
    )
    _shares_test(name = name + "_shares", target_under_test = ":" + name + "_compare", size = "small")
    _modular_entry_test(name = name + "_test_entry", target_under_test = _FIXTURE + ":test_a", size = "small")
    _modular_entry_test(name = name + "_kernel_entry", target_under_test = _FIXTURE + ":kernel_a", size = "small")
    _read_env_trimming_test(name = name + "_read_env", target_under_test = ":" + name + "_trim_compare", size = "small")
    _uncovered_env_keys_test(
        name = name + "_uncovered_any",
        target_under_test = _FIXTURE + "/uncovered:uncovered_bin",
        messages = [
            "uncovered:a_over_any: env_keys = [\"A\"], but the keys of its dependency ",
            "uncovered/reads_b:reads_b are unknown (env_keys = [\"*\"])",
            "Set env_keys = [\"*\"] on ",
            "or declare the env_keys of ",
        ],
        size = "small",
    )
    _uncovered_env_keys_test(
        name = name + "_uncovered_key",
        target_under_test = _FIXTURE + "/uncovered:a_over_b",
        messages = [
            "uncovered:a_over_b: env_keys = [\"A\"] leaves out [\"B\"], which the env_keys of its dependency ",
            "uncovered/lists_b:lists_b hold: that dependency would read them unset.",
        ],
        size = "small",
    )
    _covered_env_keys_test(name = name + "_covered", target_under_test = _FIXTURE + "/uncovered:a_b_over_b", size = "small")
    native.test_suite(
        name = name,
        tests = [":" + name + s for s in ["_shares", "_test_entry", "_kernel_entry", "_read_env", "_uncovered_any", "_uncovered_key", "_covered"]],
    )
