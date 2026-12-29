"""Tests for the kernel `unused_inputs_list` wiring (`flutter_kernel_module`).

Every Flutter kernel-module compile — the aspect's library modules and the
test, web, and app entry modules — writes the
`unused_inputs_list` rules_dart's `kernel_module` tool derives, so Bazel skips
the compile when only inputs it did not use changed. The fixture
(`flutter/tests/unused_inputs_fixture`) packs every dependency shape the list
must keep into one closure: `:a` adopts `:b`'s `part of` file, re-exports
`:c`, and folds a constant from `:d`.

Each library module also writes the digest of each of its libraries' outline
(`DartKernelInfo.library_digests`), and a dependant reads its direct
dependencies' digests, so its list can name the digest of each library it did
not use: an edit to the outline of a library no dependant uses reruns no
dependant.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:utils.bzl", "BIG_MODULE_MIN_SOURCES", "KEEP_MODULE_MIN_SOURCES")
load("//flutter/private:app_entrypoint.bzl", "APP_SCHEME")
load("//flutter/private:flutter_kernel_module.bzl", "FlutterKernelModuleInfo", "closed_dep_outline_inputs", "closed_dep_static_outlines", "direct_dep_root_files", "flutter_kernel_module_action", "flutter_kernel_module_aspect", "module_pack_use", "module_text_use", "publish_outline")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _kernel_actions(env):
    actions = analysistest.target_actions(env)
    kernel_actions = [a for a in actions if a.mnemonic == "DartKernel"]
    asserts.true(
        env,
        len(kernel_actions) > 0,
        "expected DartKernel actions, got %s" % [a.mnemonic for a in actions],
    )
    return kernel_actions

def _entry_unused_inputs_test_impl(ctx):
    env = analysistest.begin(ctx)
    for action in _kernel_actions(env):
        basenames = [f.basename for f in action.outputs.to_list()]
        lists = [b for b in basenames if b.endswith(".unused_inputs")]
        asserts.equals(
            env,
            1,
            len(lists),
            "each DartKernel action declares one unused-inputs list, got %s" % basenames,
        )
    entries = [
        a
        for a in _kernel_actions(env)
        if any(["flutter_entry.kmod" in f.basename for f in a.outputs.to_list()])
    ]
    asserts.equals(env, 1, len(entries), "the test compiles one flutter entry module")
    basenames = [f.basename for f in entries[0].outputs.to_list()]
    asserts.true(
        env,
        ctx.attr.target_under_test.label.name + ".flutter_entry.kmod.unused_inputs" in basenames,
        "the entry action declares the unused-inputs list, got %s" % basenames,
    )
    asserts.true(
        env,
        "--input-library-digests" in entries[0].argv,
        "the entry action reads the library digests of its dependencies",
    )
    return analysistest.end(env)

_entry_unused_inputs_test = analysistest.make(_entry_unused_inputs_test_impl)

def _fake_file(path):
    short_path = path
    return struct(
        basename = short_path.split("/")[-1],
        dirname = "/".join(short_path.split("/")[:-1]),
        is_directory = False,
        is_source = True,
        path = short_path,
        short_path = short_path,
    )

def _record_add_all(added, *a, **kw):
    """Records an `add_all` call; `before_each` records `struct(before_each, values)`, else flattened values."""
    items = a[0].to_list() if type(a[0]) == "depset" else list(a[0])
    map_each = kw.get("map_each")
    mapped = [map_each(x) for x in items] if map_each != None else items
    fmt = kw.get("format_each")
    if fmt != None:
        mapped = [fmt % (v.path if hasattr(v, "path") else v) for v in mapped]
    added.append(a[0])
    if "before_each" in kw:
        added.append(struct(before_each = kw["before_each"], values = mapped))
    else:
        for v in mapped:
            added.append(v.path if hasattr(v, "path") else v)

def _fake_args(added):
    # Records single-argument adds as strings and `--flag value` adds as
    # pairs, so tests can assert both forwarded flags and multi-root values.
    # `add_all(..., before_each = flag)` also records a `struct(before_each, values)`.
    return struct(
        add = lambda *a, **_kw: added.append((a[0].path if hasattr(a[0], "path") else a[0]) if len(a) == 1 else a),
        add_all = lambda *a, **kw: _record_add_all(added, *a, **kw),
        set_param_file_format = lambda *a, **_kw: None,
        use_param_file = lambda *a, **_kw: None,
    )

def _compile(added, runs, **kw):
    """Runs `flutter_kernel_module_action` against a fake context, capturing the action."""
    fake_actions = struct(
        declare_file = lambda name, **_kw: _fake_file("bazel-out/bin/fake/" + name),
        symlink = lambda **_kw: None,
        write = lambda **_kw: None,
        args = lambda: _fake_args(added),
        run = lambda **run_kw: runs.append(run_kw),
    )
    fake_ctx = struct(
        label = struct(name = "manual_target", package = "flutter/tests/foo"),
        attr = struct(tags = ["manual"], _kernel_module = None),
        executable = struct(_kernel_module = _fake_file("kernel_module.dill")),
        actions = fake_actions,
    )
    fake_tools = struct(
        dart = _fake_file("dart"),
        dartvm = _fake_file("dartvm"),
        runtime_files = None,
        dartaotruntime = _fake_file("dartaotruntime"),
        module_compiler = _fake_file("module_compiler.aot"),
        platform_dill = _fake_file("platform_strong.dill"),
        libraries_json = _fake_file("libraries.json"),
        version = "3.13.5",
    )
    kwargs = dict(
        koutline = None,
        extra_inputs = None,
        closure_excluded = None,
        droppable = True,
        unused_inputs = False,
        library_digests = None,
        dep_library_digests = (),
        closed_outline = False,
    )
    kwargs.update(kw)
    module = struct(
        sources = [struct(
            uri = "package:unused_a/adopt.dart",
            file = _fake_file("flutter/tests/unused_inputs_fixture/a/lib/adopt.dart"),
        )],
        packages = [],
        dep_kmods = depset(),
        output = _fake_file("manual_target.flutter.kmod"),
        koutline = kwargs["koutline"],
        closed_outline = kwargs["closed_outline"],
        extra_inputs = kwargs["extra_inputs"],
        closure_excluded = kwargs["closure_excluded"],
        library_digests = kwargs["library_digests"],
        dep_library_digests = kwargs["dep_library_digests"],
        prebuilt_pack = kwargs.get("prebuilt_pack"),
        pack_output = kwargs.get("pack_output"),
    )
    options = struct(
        defines = [],
        exclude_non_sources = True,
        droppable = kwargs["droppable"],
        target = "flutter",
        platform_dill = None,
        libraries_json = None,
        libraries_platform = None,
        extra_libraries = [],
        scheme = APP_SCHEME,
        extra_frontend_flags = [],
        unused_inputs = kwargs["unused_inputs"],
    )
    flutter_kernel_module_action(ctx = fake_ctx, tools = fake_tools, module = module, options = options)

def _recorded_flags(added):
    """Returns flag names recorded from `add` and non-empty `add_all(..., before_each = ...)` calls."""
    return (
        [a for a in added if type(a) == "string"] +
        [a[0] for a in added if type(a) == "tuple"] +
        [a.before_each for a in added if type(a) == "struct" and a.values]
    )

def _library_unused_inputs_test_impl(ctx):
    env = unittest.begin(ctx)
    added = []
    runs = []
    _compile(
        added,
        runs,
        koutline = _fake_file("manual_target.flutter.koutline"),
        unused_inputs = True,
    )
    asserts.equals(env, 1, len(runs), "registers one DartKernel action")
    asserts.true(
        env,
        runs[0]["unused_inputs_list"] != None,
        "unused_inputs = True passes unused_inputs_list to the action",
    )
    asserts.equals(
        env,
        "manual_target.flutter.kmod.unused_inputs",
        runs[0]["unused_inputs_list"].basename,
        "the list file sits next to the module output",
    )
    flags = _recorded_flags(added)
    for flag in ["--unused-inputs-list", "--own-source-file", "--input-source"]:
        asserts.true(
            env,
            flag in flags,
            "unused_inputs = True forwards %s to kernel_module" % flag,
        )
    return unittest.end(env)

def _entry_extra_inputs_test_impl(ctx):
    env = unittest.begin(ctx)
    added = []
    runs = []
    _compile(
        added,
        runs,
        droppable = False,
        extra_inputs = depset([_fake_file("flutter/tests/unused_inputs_fixture/b/lib/other.dart")]),
        unused_inputs = True,
    )
    asserts.equals(env, 1, len(runs), "registers one DartKernel action")
    asserts.true(
        env,
        runs[0]["unused_inputs_list"] != None,
        "an entry compile takes unused_inputs_list",
    )
    return unittest.end(env)

def _declared_sources_test_impl(ctx):
    """The compile is told every source the action gives it, and no other.

    The module compiler reads only the files its request declares
    (`--input-source`), so a source the action takes as an input but does not
    declare would be missing for the compile, and the library that needs it
    would silently be left out of the module. That holds for the module's own
    source and for an extra input. The sources are read where they are: no
    staged copy is an input.
    """
    env = unittest.begin(ctx)
    added = []
    runs = []
    extra = _fake_file("flutter/tests/unused_inputs_fixture/b/lib/other.dart")
    _compile(added, runs, extra_inputs = depset([extra]))
    asserts.equals(env, 1, len(runs), "registers one DartKernel action")
    declared = {a[1].path: True for a in added if type(a) == "tuple" and a[0] == "--input-source"}
    for batch in [a for a in added if type(a) == "struct" and a.before_each == "--input-source"]:
        for f in batch.values:
            declared[f.path] = True
    inputs = [f.path for f in runs[0]["inputs"].to_list()]
    sources = [p for p in inputs if p.endswith(".dart")]
    staged = [p for p in sources if ".stage/" in p]
    asserts.equals(env, [], staged, "no source is staged, got inputs %s" % inputs)
    asserts.equals(
        env,
        sorted(sources),
        sorted(declared.keys()),
        "every source among the action's inputs is declared to the compile, and nothing else is",
    )
    for path in ["flutter/tests/unused_inputs_fixture/a/lib/adopt.dart", extra.path]:
        asserts.true(env, path in declared, "%s is declared" % path)
    return unittest.end(env)

def _default_no_list_test_impl(ctx):
    env = unittest.begin(ctx)
    added = []
    runs = []
    _compile(added, runs)
    asserts.equals(env, 1, len(runs), "registers one DartKernel action by default")
    asserts.true(
        env,
        runs[0]["unused_inputs_list"] == None,
        "the default registers the historical action with no list",
    )
    flags = _recorded_flags(added)
    asserts.true(
        env,
        "--unused-inputs-list" not in flags,
        "the default passes no --unused-inputs-list to kernel_module",
    )
    asserts.true(
        env,
        "--own-source-file" not in flags,
        "the default reports no own sources for the used-input check",
    )
    return unittest.end(env)

def _roots_in_place_test_impl(ctx):
    """A modular kernel compile mounts the roots its declared files sit under, and stages nothing.

    The module compiler serves only the files the request declares
    (`--input-source`), so mounting the exec root exposes no undeclared file;
    a source file's root is the exec root (`.`) and a generated file's its
    output directory, which comes first so a generated file shadows a source
    at the same path.
    """
    env = unittest.begin(ctx)
    added = []
    runs = []
    _compile(added, runs, unused_inputs = True)
    roots = []
    for batch in [a for a in added if type(a) == "struct" and a.before_each == "--multi-root"]:
        roots.extend(batch.values)
    asserts.equals(env, ["."], roots, "a module of source files mounts the exec root alone")
    generated = _fake_file("bazel-out/k8-fastbuild/bin/flutter/tests/unused_inputs_fixture/b/lib/gen.dart")
    generated = struct(is_directory = False, is_source = False, path = generated.path, short_path = "flutter/tests/unused_inputs_fixture/b/lib/gen.dart")
    added = []
    runs = []
    _compile(added, runs, extra_inputs = depset([generated]))
    roots = []
    for batch in [a for a in added if type(a) == "struct" and a.before_each == "--multi-root"]:
        roots.extend(batch.values)
    asserts.equals(env, ["bazel-out/k8-fastbuild/bin", "."], roots, "a generated file's root comes before the exec root")
    return unittest.end(env)

def _fake_digests(name, keys):
    shards = 16
    files = [
        _fake_file("bazel-out/bin/fake/%s.flutter.klib/%s" % (name, k))
        for k in [".libraries", ".extensions"] + [".names/%d" % i for i in range(shards)] + keys
    ]
    return struct(
        koutline = _fake_file("bazel-out/bin/fake/%s.flutter.koutline" % name),
        root = "bazel-out/bin/fake/%s.flutter.klib" % name,
        keys = keys,
        shards = shards,
        files = files,
        inputs = depset(files),
    )

def _digest_wiring_test_impl(ctx):
    """The action forwards the module's own digests and, with an unused-inputs list, its dependencies'."""
    env = unittest.begin(ctx)
    own = _fake_digests("manual_target", ["flutter/tests/unused_inputs_fixture/a/lib/adopt.dart"])
    dep = _fake_digests("b", ["flutter/tests/unused_inputs_fixture/b/lib/other.dart"])
    for unused_inputs in [True, False]:
        added = []
        runs = []
        _compile(
            added,
            runs,
            koutline = _fake_file("manual_target.flutter.koutline"),
            unused_inputs = unused_inputs,
            library_digests = own,
            dep_library_digests = [dep],
        )
        outputs = [f.path for f in runs[0]["outputs"]]
        for f in own.files:
            asserts.true(env, f.path in outputs, "the module's digest %s is an output" % f.path)
        pairs = [a for a in added if type(a) == "tuple"]
        flat = [a for a in added if type(a) == "string"]
        out_idx = flat.index("--output-library-digests") if "--output-library-digests" in flat else -1
        asserts.true(env, out_idx >= 0 and flat[out_idx + 1] == own.root, "names where its digests go: %s" % flat)
        batches = [a.values for a in added if type(a) == "struct" and a.before_each == "--library-digest"]
        asserts.equals(env, [own.keys], batches, "names the key of each digest it writes")
        asserts.true(env, ("--name-shards", "16") in pairs, "names how many name shards it writes: %s" % pairs)
        inputs = [f.path for f in runs[0]["inputs"].to_list()]
        reads = "--input-library-digests" in flat
        if unused_inputs:
            i = flat.index("--input-library-digests") if reads else 0
            asserts.equals(env, ["--input-library-digests", dep.koutline.path, dep.root], flat[i:i + 3], "names the dependency's outline and digests")
            for f in dep.files:
                asserts.true(env, f.path in inputs, "the dependency's digest %s is an input" % f.path)
        else:
            asserts.false(env, reads, "with no unused-inputs list, no dependency digest is named")
            asserts.false(env, dep.files[0].path in inputs, "with no unused-inputs list, no dependency digest is an input")
    return unittest.end(env)

def _write_closure_wiring_test_impl(ctx):
    """A module that writes an outline asks for its closure only when it is closed."""
    env = unittest.begin(ctx)
    for closed in [True, False]:
        added = []
        _compile(added, [], koutline = _fake_file("manual_target.flutter.koutline"), closed_outline = closed)
        flat = [a for a in added if type(a) == "string"]
        asserts.equals(env, closed, "--write-closure" in flat, "--write-closure follows closed_outline=%s: %s" % (closed, flat))
    added = []
    _compile(added, [], koutline = _fake_file("external.flutter.koutline"), closed_outline = "static")
    flat = [a for a in added if type(a) == "string"]
    asserts.true(env, "--static-outline" in flat, "an external module is static: %s" % flat)
    asserts.false(env, "--write-closure" in flat, "an external module writes no closure: %s" % flat)
    added = []
    _compile(added, [], closed_outline = True)
    asserts.false(env, "--write-closure" in added, "a module with no outline writes no closure")
    return unittest.end(env)

def _static_inputs_test_impl(ctx):
    """What a closed module declares: direct outline inputs, and the static (external) modules its dependencies reach."""
    env = unittest.begin(ctx)

    # `mid` is a workspace module: its own outline, plus the external `ext` it names without carrying it.
    mid = struct(outline_inputs = depset(["mid"]), static_outlines = depset(["ext"]), transitive_koutlines = depset(["mid", "ext", "deep"]))
    got = sorted(closed_dep_outline_inputs([mid]).to_list())
    asserts.equals(env, ["ext", "mid"], got, "a dependent declares the static module its dependency reaches, and not the rest of the closure")
    asserts.equals(env, ["ext"], closed_dep_static_outlines([mid]).to_list(), "and forwards it")

    # A dependency written without closed outlines (no fields): its whole closure, as before.
    old = struct(transitive_koutlines = depset(["old", "older"]))
    asserts.equals(env, ["old", "older"], sorted(closed_dep_outline_inputs([old]).to_list()), "a missing field declares the whole closure")
    asserts.equals(env, [], closed_dep_static_outlines([old]).to_list(), "and reaches no static module")

    # An empty `outline_inputs` is a value, not a missing field: nothing falls back to the closure.
    empty = struct(outline_inputs = depset(), static_outlines = depset(), transitive_koutlines = depset(["x"]))
    asserts.equals(env, [], closed_dep_outline_inputs([empty]).to_list(), "an empty depset is not a missing field")

    # A static (external) module declares every outline of its closure, as without the flag.
    asserts.equals(env, ["mid", "ext", "deep"], closed_dep_outline_inputs([mid], static = True).to_list(), "a static module declares the whole closure")
    return unittest.end(env)

_static_inputs_test = unittest.make(_static_inputs_test_impl)

_DBG = {
    "//command_line_option:compilation_mode": "dbg",
    str(Label("//flutter:profile")): False,
}

_ActionsInfo = provider(
    doc = "The actions registered for the target by the kernel module aspect.",
    fields = ["actions"],
)

def _inspect_impl(target, _ctx):
    return [_ActionsInfo(actions = target.actions)]

_inspect_aspect = aspect(
    implementation = _inspect_impl,
    requires = [flutter_kernel_module_aspect],
    doc = "Exposes the actions of the target, the kernel module aspect's among them.",
)

def _request_argv(actions, action):
    """The request of a module compile: its `argv`, followed by the lines of its `--closure-file`, which the worker reads in place."""
    argv = action.argv
    if "--closure-file" not in argv:
        return argv
    path = argv[argv.index("--closure-file") + 1]
    for a in actions:
        if a.content != None and [f for f in a.outputs.to_list() if f.path == path]:
            return argv + a.content.split("\n")
    fail("no action writes %s" % path)

def _library_digests_test_impl(ctx):
    """The aspect's module of `:a` writes its library digests and reads those of `:b`, `:c` and `:d`."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    compiles = [
        a
        for a in target[_ActionsInfo].actions
        if a.mnemonic == "DartKernel" and [f for f in a.outputs.to_list() if f.basename == "a.flutter.kmod"]
    ]
    asserts.equals(env, 1, len(compiles), "the aspect compiles one module of :a")
    key = "flutter/tests/unused_inputs_fixture/a/lib/adopt.dart"
    digests = target[FlutterKernelModuleInfo].kernel_info.library_digests
    asserts.true(env, digests != None, "the module's DartKernelInfo carries its library digests")
    if not compiles or digests == None:
        return analysistest.end(env)
    action = compiles[0]
    argv = _request_argv(target[_ActionsInfo].actions, action)
    asserts.false(env, "--write-closure" in argv, "a module writes no closure unless closed outlines are on")
    asserts.equals(env, None, getattr(target[FlutterKernelModuleInfo].kernel_info, "outline_inputs", None), "it sets no outline_inputs")

    # The compile writes its outline to a private directory and one symlink action publishes it, from the raw directory alone.
    at = argv.index("--output-outline") if "--output-outline" in argv else -1
    asserts.true(env, at >= 0 and argv[at + 1].endswith("/a.flutter.koutline.raw"), "the compile writes the outline to <name>.koutline.raw: %s" % argv)
    published = [a for a in target[_ActionsInfo].actions if [f for f in a.outputs.to_list() if f.basename == "a.flutter.koutline"]]
    asserts.equals(env, 1, len(published), "one action publishes the module's outline")
    if published:
        asserts.equals(env, "Symlink", published[0].mnemonic, "the published outline is a symlink action")
        asserts.equals(env, ["a.flutter.koutline.raw"], [f.basename for f in published[0].inputs.to_list()], "the symlink points at the raw outline alone")
        asserts.equals(env, None, published[0].argv, "Bazel makes the symlink itself: no spawn, no shell")
    asserts.equals(env, [], [a for a in target[_ActionsInfo].actions if a.mnemonic == "DartOutlineStable"], "no outline copy spawn is left")
    kmods = [argv[j + 1] for j in range(len(argv) - 1) if argv[j] == "--input-kmod"]
    asserts.true(env, len(kmods) > 0, "the module compiles against its dependencies' outlines")
    for k in kmods:
        asserts.true(env, k.endswith(".koutline"), "--input-kmod names a published outline: " + k)
    asserts.false(env, any([".koutline.raw" in f.path for f in action.inputs.to_list()]), "no raw outline is an input of a dependant")
    asserts.equals(env, [key], digests.keys)
    asserts.true(env, digests.root.endswith("/a.flutter.klib"), digests.root)
    asserts.equals(env, digests.koutline.basename, "a.flutter.koutline")
    outputs = [f.path for f in action.outputs.to_list()]
    for f in digests.files:
        asserts.true(env, f.path in outputs, "%s is an output of the compile" % f.path)
    asserts.true(env, digests.root + "/" + key in outputs, "the digest of adopt.dart is an output: %s" % outputs)
    i = argv.index("--output-library-digests") if "--output-library-digests" in argv else -1
    asserts.true(env, i >= 0 and argv[i + 1] == digests.root, "names where its digests go: %s" % argv)
    asserts.equals(env, [key], [argv[j + 1] for j in range(len(argv) - 1) if argv[j] == "--library-digest"])
    named = [(argv[j + 1].split("/")[-1], argv[j + 2].split("/")[-1]) for j in range(len(argv) - 2) if argv[j] == "--input-library-digests"]
    asserts.equals(
        env,
        sorted([(d + ".flutter.koutline", d + ".flutter.klib") for d in ["b", "c", "d"]]),
        sorted(named),
        "names each direct dependency's outline with its digests",
    )
    inputs = [f.short_path for f in action.inputs.to_list()]
    for path in [
        "flutter/tests/unused_inputs_fixture/b/b.flutter.klib/.libraries",
        "flutter/tests/unused_inputs_fixture/b/b.flutter.klib/flutter/tests/unused_inputs_fixture/b/lib/other.dart",
        "flutter/tests/unused_inputs_fixture/d/d.flutter.klib/flutter/tests/unused_inputs_fixture/d/lib/consts.dart",
    ]:
        asserts.true(env, path in inputs, "the compile reads %s" % path)
    return analysistest.end(env)

_library_digests_test = analysistest.make(
    _library_digests_test_impl,
    config_settings = _DBG,
    extra_target_under_test_aspects = [_inspect_aspect],
)

def _no_library_digests_test_impl(ctx):
    """A module with `_rules_dart_library_digests` disabled emits no digests."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, None, target[FlutterKernelModuleInfo].kernel_info.library_digests, "feature off passes library_digests = None")
    compiles = [
        a
        for a in target[_ActionsInfo].actions
        if a.mnemonic == "DartKernel" and [f for f in a.outputs.to_list() if f.basename == "no_digests.flutter.kmod"]
    ]
    asserts.equals(env, 1, len(compiles), "the aspect compiles one module of :no_digests")
    if compiles:
        action = compiles[0]
        outputs = [f.short_path for f in action.outputs.to_list()]
        asserts.false(env, any([".klib/" in p or p.endswith(".klib") for p in outputs]), "no .klib outputs when feature is disabled: %s" % outputs)
        argv = _request_argv(target[_ActionsInfo].actions, action)
        asserts.false(env, "--output-library-digests" in argv, "no --output-library-digests when feature is disabled")
        asserts.false(env, "--name-shards" in argv, "no --name-shards when feature is disabled")
        asserts.false(env, "--library-digest" in argv, "no --library-digest when feature is disabled")
    return analysistest.end(env)

_no_library_digests_test = analysistest.make(
    _no_library_digests_test_impl,
    config_settings = _DBG,
    extra_target_under_test_aspects = [_inspect_aspect],
)

def _no_library_digests_dependant_test_impl(ctx):
    """A dependant of a digest-less module keeps its own digests and reads the dep's whole outline."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(env, target[FlutterKernelModuleInfo].kernel_info.library_digests != None, "dependant keeps its own library digests")
    compiles = [
        a
        for a in target[_ActionsInfo].actions
        if a.mnemonic == "DartKernel" and [f for f in a.outputs.to_list() if f.basename == "no_digests_dep.flutter.kmod"]
    ]
    asserts.equals(env, 1, len(compiles), "the aspect compiles one module of :no_digests_dep")
    if compiles:
        action = compiles[0]
        argv = _request_argv(target[_ActionsInfo].actions, action)
        outputs = [f.short_path for f in action.outputs.to_list()]
        asserts.true(env, any(["no_digests_dep.flutter.klib/" in p for p in outputs]), "dependant writes its own library digests: %s" % outputs)
        asserts.true(env, "--output-library-digests" in argv, "dependant writes its own library digests")
        asserts.false(env, "--input-library-digests" in argv, "no --input-library-digests for a dependency without digests")
        inputs = [f.short_path for f in action.inputs.to_list()]
        asserts.false(env, any(["no_digests.flutter.klib" in p for p in inputs]), "no digest inputs for dep without digests: %s" % inputs)
        asserts.true(
            env,
            any(["no_digests.flutter.koutline" in p for p in inputs]),
            "dependant still reads dep outline: %s" % inputs,
        )
    return analysistest.end(env)

_no_library_digests_dependant_test = analysistest.make(
    _no_library_digests_dependant_test_impl,
    config_settings = _DBG,
    extra_target_under_test_aspects = [_inspect_aspect],
)

def _closed_outlines_test_impl(ctx):
    """With `--@rules_dart//dart:closed_outlines` a module writes its closure and names its direct dependencies' outlines."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    compiles = [
        a
        for a in target[_ActionsInfo].actions
        if a.mnemonic == "DartKernel" and [f for f in a.outputs.to_list() if f.basename == "a.flutter.kmod"]
    ]
    asserts.equals(env, 1, len(compiles), "the aspect compiles one module of :a")
    if not compiles:
        return analysistest.end(env)
    argv = _request_argv(target[_ActionsInfo].actions, compiles[0])
    asserts.true(env, "--write-closure" in argv, "the compile writes its closure: %s" % argv)
    kmods = sorted([argv[i + 1].split("/")[-1] for i in range(len(argv) - 1) if argv[i] == "--input-kmod"])
    asserts.equals(env, ["b.flutter.koutline", "c.flutter.koutline", "d.flutter.koutline"], kmods, "it names the direct dependencies' outlines only")
    info = target[FlutterKernelModuleInfo].kernel_info
    asserts.equals(env, ["a.flutter.koutline"], [f.basename for f in info.outline_inputs.to_list()], "a dependant names this module's own outline")
    return analysistest.end(env)

_closed_outlines_test = analysistest.make(
    _closed_outlines_test_impl,
    config_settings = _DBG | {str(Label("@rules_dart//dart:closed_outlines")): True},
    extra_target_under_test_aspects = [_inspect_aspect],
)

def _external_outline_direct_test_impl(ctx):
    """An external-repository target writes its Flutter outline directly without `publish_outline`."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    actions = target[_ActionsInfo].actions
    compiles = [
        a
        for a in actions
        if a.mnemonic == "DartKernel" and [f for f in a.outputs.to_list() if f.basename == "runfiles.flutter.kmod"]
    ]
    asserts.equals(env, 1, len(compiles), "the aspect compiles one module of @rules_dart//dart/runfiles:runfiles")
    if compiles:
        argv = compiles[0].argv
        at = argv.index("--output-outline") if "--output-outline" in argv else -1
        asserts.true(env, at >= 0 and argv[at + 1].endswith("/runfiles.flutter.koutline"), "external compile writes outline directly to <name>.flutter.koutline: %s" % argv)
        asserts.false(env, any([f.basename.endswith(".koutline.raw") for f in compiles[0].outputs.to_list()]), "external compile declares no .koutline.raw")
    symlinks = [a for a in actions if a.mnemonic == "Symlink"]
    asserts.equals(env, [], symlinks, "external target registers no Symlink outline action")
    copies = [a for a in actions if a.mnemonic == "DartOutlineStable"]
    asserts.equals(env, [], copies, "external target registers no DartOutlineStable copy action")
    info = target[FlutterKernelModuleInfo].kernel_info
    asserts.true(env, info.koutline != None and info.koutline.basename == "runfiles.flutter.koutline", "kernel_info.koutline names the published outline")
    return analysistest.end(env)

_external_outline_direct_test = analysistest.make(
    _external_outline_direct_test_impl,
    config_settings = _DBG,
    extra_target_under_test_aspects = [_inspect_aspect],
)

def _direct_records_test_impl(ctx):
    """When `dart_layering_check` is active, a module's `--record` args name direct deps only."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    kmod_name = target.label.name + ".flutter.kmod"
    compiles = [
        a
        for a in target[_ActionsInfo].actions
        if a.mnemonic == "DartKernel" and [f for f in a.outputs.to_list() if f.basename == kmod_name]
    ]
    asserts.equals(env, 1, len(compiles), "the aspect compiles one module of %s" % target.label)
    if compiles:
        raw_argv = compiles[0].argv
        asserts.true(env, "--closure-file" in raw_argv, "library module passes --closure-file")
        asserts.false(env, "--input-kmod" in raw_argv, "library module omits --input-kmod from argv")
        raw_pkgs = [raw_argv[i + 1].split("|")[0] for i in range(len(raw_argv) - 1) if raw_argv[i] == "--record"]
        asserts.equals(env, ["layering_fixture"], raw_pkgs, "only own package stays in argv --record: %s" % raw_pkgs)
        argv = _request_argv(target[_ActionsInfo].actions, compiles[0])
        record_pkgs = [argv[i + 1].split("|")[0] for i in range(len(argv) - 1) if argv[i] == "--record"]
        asserts.true(env, "layering_fixture" in record_pkgs, "own package is in --record: %s" % record_pkgs)
        asserts.true(env, "mid" in record_pkgs, "direct dependency is in --record: %s" % record_pkgs)
        if ctx.attr.expect_transitive:
            asserts.true(env, "leaf" in record_pkgs, "transitive dependency is in --record when opt-out: %s" % record_pkgs)
        else:
            asserts.false(env, "leaf" in record_pkgs, "transitive dependency is omitted from --record: %s" % record_pkgs)
    return analysistest.end(env)

_direct_records_test = analysistest.make(
    _direct_records_test_impl,
    attrs = {"expect_transitive": attr.bool(mandatory = True)},
    config_settings = _DBG,
    extra_target_under_test_aspects = [_inspect_aspect],
)

_library_unused_inputs_test = unittest.make(_library_unused_inputs_test_impl)
_write_closure_wiring_test = unittest.make(_write_closure_wiring_test_impl)
_digest_wiring_test = unittest.make(_digest_wiring_test_impl)
_entry_extra_inputs_test = unittest.make(_entry_extra_inputs_test_impl)
_declared_sources_test = unittest.make(_declared_sources_test_impl)
_default_no_list_test = unittest.make(_default_no_list_test_impl)
_roots_in_place_test = unittest.make(_roots_in_place_test_impl)

def _assert_remote_executable_reqs(env, action_kwargs, mnemonic):
    """Asserts a captured action's `execution_requirements` allow remote execution."""
    reqs = action_kwargs.get("execution_requirements") or {}
    for key in ["no-remote-exec", "local", "no-sandbox"]:
        asserts.false(
            env,
            key in reqs,
            "%s must not carry %s: %s" % (mnemonic, key, reqs),
        )

def _outline_publish_execution_requirements_test_impl(ctx):
    env = unittest.begin(ctx)
    symlinks, spawns = [], []
    fake_ctx = struct(
        actions = struct(
            symlink = lambda **kw: symlinks.append(kw),
            run = lambda **kw: spawns.append(kw),
            run_shell = lambda **kw: spawns.append(kw),
        ),
    )
    raw = _fake_file("out/a.flutter.koutline.raw")
    published = _fake_file("out/a.flutter.koutline")
    publish_outline(fake_ctx, raw, published)

    # A symlink Bazel makes itself: no spawn, so no shell and nothing for a sandbox to run.
    asserts.equals(env, [], spawns, "publish_outline registers no spawn action")
    asserts.equals(env, 1, len(symlinks), "publish_outline registers one symlink action")
    if symlinks:
        asserts.equals(env, published, symlinks[0]["output"], "the published outline is the symlink")
        asserts.equals(env, raw, symlinks[0]["target_file"], "it points at the raw outline")
        _assert_remote_executable_reqs(env, symlinks[0], "Symlink")
        asserts.equals(env, ["output", "progress_message", "target_file"], sorted(symlinks[0].keys()), "and carries no execution requirements")
    return unittest.end(env)

def _module_execution_requirements_test_impl(ctx):
    """Neither `flutter_kernel_module_action` nor `publish_outline` sets `no-remote-exec`, `local`, or `no-sandbox`."""
    env = unittest.begin(ctx)
    for tags in [[], ["manual"]]:
        added = []
        runs = []
        symlinks = []
        shells = []
        fake_actions = struct(
            declare_file = lambda name, **_kw: _fake_file("bazel-out/bin/fake/" + name),
            symlink = lambda **kw: symlinks.append(kw),
            write = lambda **_kw: None,
            args = lambda: _fake_args(added),
            run = lambda **kw: runs.append(kw),
            run_shell = lambda **kw: shells.append(kw),
        )
        fake_ctx = struct(
            label = struct(name = "mod_target", package = "app/foo"),
            attr = struct(tags = tags, _kernel_module = None),
            executable = struct(_kernel_module = _fake_file("kernel_module.dill")),
            actions = fake_actions,
        )
        fake_tools = struct(
            dart = _fake_file("dart"),
            dartvm = _fake_file("dartvm"),
            runtime_files = None,
            dartaotruntime = _fake_file("dartaotruntime"),
            module_compiler = _fake_file("module_compiler.aot"),
            platform_dill = _fake_file("platform_strong.dill"),
            libraries_json = _fake_file("libraries.json"),
            version = "3.13.5",
        )
        koutline_raw = _fake_file("out/mod.flutter.koutline.raw")
        koutline = _fake_file("out/mod.flutter.koutline")
        flutter_kernel_module_action(
            ctx = fake_ctx,
            tools = fake_tools,
            module = struct(
                sources = [struct(uri = "package:foo/a.dart", file = _fake_file("a.dart"))],
                packages = [],
                dep_kmods = depset(),
                output = _fake_file("out/mod.flutter.kmod"),
                koutline = koutline_raw,
                closed_outline = False,
                extra_inputs = None,
                closure_excluded = None,
                library_digests = None,
                dep_library_digests = (),
            ),
            options = struct(
                defines = [],
                define_file = None,
                exclude_non_sources = True,
                droppable = True,
                target = "flutter",
                platform_dill = fake_tools.platform_dill,
                libraries_json = None,
                libraries_platform = None,
                extra_libraries = ["ui", "nativewrappers"],
                scheme = APP_SCHEME,
                extra_frontend_flags = [],
                native_assets = None,
                unused_inputs = True,
            ),
        )
        publish_outline(fake_ctx, koutline_raw, koutline)
        asserts.equals(env, 1, len(runs), "registers one DartKernel action")
        asserts.equals(env, [], shells, "publish_outline registers no shell action")
        asserts.equals(env, 1, len(symlinks), "registers one publish_outline symlink action")
        for r in runs:
            _assert_remote_executable_reqs(env, r, r.get("mnemonic"))
            expected_reqs = {} if "manual" in tags else {
                "supports-workers": "1",
                "requires-worker-protocol": "proto",
                "supports-path-mapping": "1",
            }
            asserts.equals(
                env,
                expected_reqs,
                r.get("execution_requirements"),
                "unexpected execution_requirements for tags=%s" % tags,
            )
        for s in symlinks:
            _assert_remote_executable_reqs(env, s, "Symlink")
            asserts.equals(env, ["output", "progress_message", "target_file"], sorted(s.keys()), "publish_outline symlink carries no execution_requirements")
    return unittest.end(env)

def _worker_startup_args_test_impl(ctx):
    """Both `DartKernel` and `DartKernelBig` pass the shared VM flags, pool RSS limits and keep thresholds, without an old-generation heap cap."""
    env = unittest.begin(ctx)
    for count, expected_mnemonic, expected_flags in [
        (1, "DartKernel", ["--new_gen_semi_max_size=8", "--dontneed_on_sweep", "module_compiler.aot", "--evict-others-above-mb=1024", "--max-rss-mb=1536", "--keep-module-min-sources=0"]),
        (BIG_MODULE_MIN_SOURCES, "DartKernelBig", ["--new_gen_semi_max_size=8", "--dontneed_on_sweep", "module_compiler.aot", "--evict-others-above-mb=2048", "--max-rss-mb=3072", "--keep-module-min-sources=%d" % KEEP_MODULE_MIN_SOURCES]),
    ]:
        added = []
        runs = []
        fake_ctx = struct(
            label = struct(name = "mod_target", package = "app/foo"),
            attr = struct(tags = [], _kernel_module = None),
            executable = struct(_kernel_module = _fake_file("kernel_module.dill")),
            actions = struct(
                declare_file = lambda name, **_kw: _fake_file("bazel-out/bin/fake/" + name),
                write = lambda **_kw: None,
                args = lambda: _fake_args(added),
                run = lambda **kw: runs.append(kw),
            ),
        )
        fake_tools = struct(
            dart = _fake_file("dart"),
            dartvm = _fake_file("dartvm"),
            runtime_files = None,
            dartaotruntime = _fake_file("dartaotruntime"),
            module_compiler = _fake_file("module_compiler.aot"),
            platform_dill = _fake_file("platform_strong.dill"),
            libraries_json = _fake_file("libraries.json"),
            version = "3.13.5",
        )
        flutter_kernel_module_action(
            ctx = fake_ctx,
            tools = fake_tools,
            module = struct(
                sources = [struct(uri = "package:foo/f%d.dart" % i, file = _fake_file("f%d.dart" % i)) for i in range(count)],
                packages = [],
                dep_kmods = depset(),
                output = _fake_file("out/mod.flutter.kmod"),
                koutline = None,
                closed_outline = False,
                extra_inputs = None,
                closure_excluded = None,
                library_digests = None,
                dep_library_digests = (),
            ),
            options = struct(
                defines = [],
                define_file = None,
                exclude_non_sources = True,
                droppable = True,
                target = "flutter",
                platform_dill = fake_tools.platform_dill,
                libraries_json = None,
                libraries_platform = None,
                extra_libraries = ["ui", "nativewrappers"],
                scheme = APP_SCHEME,
                extra_frontend_flags = [],
                native_assets = None,
                unused_inputs = False,
            ),
        )
        asserts.equals(env, 1, len(runs))
        asserts.equals(env, expected_mnemonic, runs[0]["mnemonic"])
        asserts.equals(env, "1", runs[0]["execution_requirements"].get("supports-path-mapping"))
        startup = [v.path if hasattr(v, "path") else v for v in added if type(v) == "string" or hasattr(v, "path")]
        asserts.false(env, any([a.startswith("--old_gen_heap_size") for a in startup]), "%s has no old-generation heap cap: %s" % (expected_mnemonic, startup))
        asserts.equals(env, expected_flags, startup[:len(expected_flags)], "unexpected startup flags for %s" % expected_mnemonic)
    return unittest.end(env)

def _closure_file_wiring_test_impl(ctx):
    """Library modules put closure records and `--input-kmod` in `.closure`; flavour fix-ups keep them in argv."""
    env = unittest.begin(ctx)
    own_rec = struct(package_name = "own", lib_root = "pkg/own", language_version = "3.9")
    dep_rec = struct(package_name = "dep", lib_root = "pkg/dep", language_version = "")
    dep_koutline = _fake_file("out/dep.flutter.koutline")

    def _isolated_args():
        items = []
        base = _fake_args(items)
        return struct(
            items = items,
            add = base.add,
            add_all = base.add_all,
            set_param_file_format = base.set_param_file_format,
            use_param_file = base.use_param_file,
        )

    def _run_case(fixup = None, unused_inputs = True, closure_defines = True):
        runs = []
        writes = []
        fake_ctx = struct(
            label = struct(name = "mod_target", package = "flutter/tests/foo"),
            attr = struct(tags = ["manual"], _kernel_module = None),
            executable = struct(_kernel_module = _fake_file("kernel_module.dill")),
            actions = struct(
                declare_file = lambda name, **_kw: _fake_file("bazel-out/bin/fake/" + name),
                symlink = lambda **_kw: None,
                write = lambda output = None, content = None, **_kw: writes.append((output, content)),
                args = _isolated_args,
                run = lambda **run_kw: runs.append(run_kw),
            ),
        )
        tools_kwargs = dict(
            dart = _fake_file("dart"),
            dartvm = _fake_file("dartvm"),
            runtime_files = None,
            dartaotruntime = _fake_file("dartaotruntime"),
            module_compiler = _fake_file("module_compiler.aot"),
            platform_dill = _fake_file("platform_strong.dill"),
            libraries_json = _fake_file("libraries.json"),
            version = "3.13.5",
        )
        if closure_defines != None:
            tools_kwargs["closure_defines"] = closure_defines
        fake_tools = struct(**tools_kwargs)
        flutter_kernel_module_action(
            ctx = fake_ctx,
            tools = fake_tools,
            module = struct(
                sources = [struct(uri = "package:own/a.dart", file = _fake_file("pkg/own/lib/a.dart"))],
                packages = ([own_rec], depset([dep_rec])),
                dep_kmods = depset([dep_koutline]),
                output = _fake_file("manual_target.flutter.kmod"),
                koutline = _fake_file("manual_target.flutter.koutline"),
                closed_outline = False,
                extra_inputs = None,
                closure_excluded = None,
                library_digests = None,
                dep_library_digests = (),
                fixup = fixup,
            ),
            options = struct(
                defines = ["FOO=bar"],
                define_file = None,
                exclude_non_sources = True,
                droppable = True,
                target = "flutter",
                platform_dill = fake_tools.platform_dill,
                libraries_json = None,
                libraries_platform = None,
                extra_libraries = [],
                scheme = APP_SCHEME,
                extra_frontend_flags = [],
                native_assets = None,
                unused_inputs = unused_inputs,
            ),
        )
        return runs, writes

    # Normal library module: writes <output>.closure, passes --closure-file, keeps own record in argv.
    runs, writes = _run_case(fixup = None, unused_inputs = True)
    argv_items = runs[0]["arguments"][1].items
    flags = _recorded_flags(argv_items)
    closure_writes = [w for w in writes if w[0] != None and w[0].basename.endswith(".closure")]
    asserts.equals(env, 1, len(closure_writes), "writes one .closure file")
    asserts.equals(env, "manual_target.flutter.kmod.closure", closure_writes[0][0].basename)
    asserts.true(env, "--closure-file" in flags, "passes --closure-file")
    asserts.false(env, "--input-kmod" in flags, "moves --input-kmod into .closure")
    record_vals = [v for a in argv_items if type(a) == "struct" and a.before_each == "--record" for v in a.values]
    asserts.equals(env, ["own|pkg/own|3.9"], record_vals, "keeps only own record in argv")
    asserts.true(env, closure_writes[0][0] in runs[0]["inputs"].to_list(), ".closure is a direct input")
    closure_flags = _recorded_flags(closure_writes[0][1].items)
    asserts.true(env, "--record" in closure_flags, "closure file holds transitive --record")
    asserts.true(env, "--input-kmod" in closure_flags, "closure file holds --input-kmod")
    asserts.true(env, "-DFOO=bar" in closure_writes[0][1].items, "closure file holds -D defines when closure_defines = True")
    asserts.false(env, "-DFOO=bar" in argv_items, "argv omits -D defines when closure_defines = True")

    # ABI 1 fallback: writes .closure for records/kmods, keeps -D defines inline in argv.
    runs_abi1, writes_abi1 = _run_case(fixup = None, unused_inputs = True, closure_defines = False)
    argv_items_abi1 = runs_abi1[0]["arguments"][1].items
    closure_writes_abi1 = [w for w in writes_abi1 if w[0] != None and w[0].basename.endswith(".closure")]
    asserts.equals(env, 1, len(closure_writes_abi1), "ABI 1 writes one .closure file")
    asserts.true(env, "-DFOO=bar" in argv_items_abi1, "ABI 1 keeps -D defines inline in argv")
    asserts.false(env, "-DFOO=bar" in closure_writes_abi1[0][1].items, "ABI 1 keeps -D defines out of .closure")

    # Missing closure_defines (rules_dart 1.2.0 exec_tools): keeps -D defines inline in argv.
    runs_old, writes_old = _run_case(fixup = None, unused_inputs = True, closure_defines = None)
    argv_items_old = runs_old[0]["arguments"][1].items
    closure_writes_old = [w for w in writes_old if w[0] != None and w[0].basename.endswith(".closure")]
    asserts.equals(env, 1, len(closure_writes_old), "missing closure_defines writes one .closure file")
    asserts.true(env, "-DFOO=bar" in argv_items_old, "missing closure_defines keeps -D defines inline in argv")
    asserts.false(env, "-DFOO=bar" in closure_writes_old[0][1].items, "missing closure_defines keeps -D defines out of .closure")

    # Per-flavour fix-up: keeps --record and --input-kmod as args, writes no .closure file.
    fixup = struct(
        shared = struct(
            kmod = _fake_file("s.kmod"),
            koutline = _fake_file("s.koutline"),
            excluded = _fake_file("s.excluded"),
            unused = _fake_file("s.unused"),
            env_record = _fake_file("s.env"),
            library_digests = None,
        ),
        marker = _fake_file("m.fixup"),
        deps = depset(),
        dep_digests = [],
        inputs = depset(),
    )
    runs_f, writes_f = _run_case(fixup = fixup, unused_inputs = False)
    argv_items_f = runs_f[0]["arguments"][1].items
    flags_f = _recorded_flags(argv_items_f)
    asserts.equals(env, [], [w for w in writes_f if w[0] != None and w[0].basename.endswith(".closure")], "fixup writes no .closure")
    asserts.false(env, "--closure-file" in flags_f, "fixup passes no --closure-file")
    asserts.true(env, "--input-kmod" in flags_f, "fixup keeps --input-kmod in argv")
    record_vals_f = [v for a in argv_items_f if type(a) == "struct" and a.before_each == "--record" for v in a.values]
    asserts.equals(env, ["own|pkg/own|3.9", "dep|pkg/dep|"], record_vals_f, "fixup keeps all records in argv")
    return unittest.end(env)

def _fake_rooted_file(root, rel):
    path = root + "/" + rel
    return struct(
        basename = rel.split("/")[-1],
        dirname = "/".join(path.split("/")[:-1]),
        is_directory = False,
        is_source = False,
        path = path,
        short_path = rel,
        root = struct(path = root),
    )

def _isolated_fake_args():
    """Returns a fake `Args` with its own recorded `items` list (reusing `_fake_args`)."""
    items = []
    base = _fake_args(items)
    return struct(
        items = items,
        add = base.add,
        add_all = base.add_all,
        set_param_file_format = base.set_param_file_format,
        use_param_file = base.use_param_file,
    )

def _run_closure_root_case(dbg_root, dep_kmods, closure_root_files):
    """Runs `flutter_kernel_module_action` with `closure_relative = True` and returns `(argv_items, writes)`."""
    own_rec = struct(package_name = "own", lib_root = "pkg/own", language_version = "3.9")
    dep_rec = struct(package_name = "dep", lib_root = "pkg/dep", language_version = "")
    runs = []
    writes = []
    fake_ctx = struct(
        label = struct(name = "app", package = "flutter/tests/foo"),
        attr = struct(tags = ["manual"], _kernel_module = None),
        executable = struct(_kernel_module = _fake_file("kernel_module.dill")),
        actions = struct(
            declare_file = lambda name, **_kw: _fake_rooted_file(dbg_root, "flutter/tests/foo/" + name),
            symlink = lambda **_kw: None,
            write = lambda output = None, content = None, **_kw: writes.append((output, content)),
            args = _isolated_fake_args,
            run = lambda **run_kw: runs.append(run_kw),
        ),
    )
    fake_tools = struct(
        dart = _fake_file("dart"),
        dartvm = _fake_file("dartvm"),
        runtime_files = None,
        dartaotruntime = _fake_file("dartaotruntime"),
        module_compiler = _fake_file("module_compiler.aot"),
        platform_dill = _fake_file("platform_strong.dill"),
        libraries_json = _fake_file("libraries.json"),
        version = "3.13.5",
        closure_relative = True,
    )
    flutter_kernel_module_action(
        ctx = fake_ctx,
        tools = fake_tools,
        module = struct(
            sources = [struct(uri = "package:own/a.dart", file = _fake_file("pkg/own/lib/a.dart"))],
            packages = ([own_rec], depset([dep_rec])),
            dep_kmods = dep_kmods,
            closure_root_files = closure_root_files,
            output = _fake_rooted_file(dbg_root, "flutter/tests/foo/app.flutter_entry.kmod"),
            koutline = None,
            closed_outline = False,
            extra_inputs = None,
            closure_excluded = None,
            library_digests = None,
            dep_library_digests = (),
        ),
        options = struct(
            defines = [],
            define_file = None,
            exclude_non_sources = True,
            droppable = False,
            target = "flutter",
            platform_dill = fake_tools.platform_dill,
            libraries_json = None,
            libraries_platform = None,
            extra_libraries = [],
            scheme = APP_SCHEME,
            extra_frontend_flags = [],
            native_assets = None,
            unused_inputs = True,
        ),
    )
    return runs[0]["arguments"][1].items, writes

def _closure_root_args_test_impl(ctx):
    """`--closure-root` uses deduplicated direct-dep roots (or closure_file), never `module.dep_kmods`."""
    env = unittest.begin(ctx)
    dbg_root = "bazel-out/android_arm64-dbg/bin"
    fast_root = "bazel-out/k8-fastbuild/bin"
    trans_root = "bazel-out/k8-opt/bin"
    dep_a = _fake_rooted_file(fast_root, "pkg/dep_a.koutline")
    dep_b = _fake_rooted_file(fast_root, "pkg/dep_b.koutline")
    trans = _fake_rooted_file(trans_root, "pkg/trans.koutline")
    dep_kmods = depset([dep_a, dep_b, trans])

    items_direct, writes_direct = _run_closure_root_case(dbg_root, dep_kmods, [dep_a, dep_b])
    asserts.equals(env, 1, len(writes_direct), "writes one .closure file")
    asserts.false(env, dep_kmods in items_direct, "module.dep_kmods depset is never passed to args.add_all")
    roots_direct = [a.values for a in items_direct if type(a) == "struct" and a.before_each == "--closure-root"]
    asserts.equals(env, [[fast_root]], roots_direct, "uses deduplicated direct-dep fastbuild root without dbg or transitive root")

    items_fallback, writes_fallback = _run_closure_root_case(dbg_root, dep_kmods, [])
    asserts.equals(env, 1, len(writes_fallback), "fallback writes one .closure file")
    asserts.false(env, dep_kmods in items_fallback, "fallback never passes module.dep_kmods depset to args.add_all")
    roots_fallback = [a.values for a in items_fallback if type(a) == "struct" and a.before_each == "--closure-root"]
    asserts.equals(env, [[dbg_root]], roots_fallback, "empty closure_root_files falls back to closure_file root")

    # Two folders that differ in their first part only leave one short name: the closure file holds whole paths.
    member = _fake_rooted_file("bazel-out/k8-dbg/bin", "pkg/member.koutline")
    items_whole, writes_whole = _run_closure_root_case(dbg_root, dep_kmods, [dep_a, member])
    asserts.equals(env, 1, len(writes_whole), "whole paths go to one .closure file")
    asserts.equals(env, [], [a for a in items_whole if type(a) == "struct" and a.before_each == "--closure-root"], "whole paths need no root")
    return unittest.end(env)

def _closure_root_facade_anchors_test_impl(ctx):
    """Header-only facades forward bounded `root_anchors` so entries never fall back to `dbg`."""
    env = unittest.begin(ctx)
    dbg_root = "bazel-out/android_arm64-dbg/bin"
    fast_root = "bazel-out/k8-fastbuild/bin"
    fast_st_root = "bazel-out/k8-fastbuild-ST-abc/bin"
    real_fast = _fake_rooted_file(fast_root, "pkg/real.koutline")
    real_fast_st = _fake_rooted_file(fast_st_root, "pkg/real_st.koutline")
    dep_kmods = depset([real_fast, real_fast_st])

    real_info = struct(kernel_info = struct(koutline = real_fast), root_anchors = [])
    real_st_info = struct(kernel_info = struct(koutline = real_fast_st), root_anchors = [])
    facade_info = struct(kernel_info = struct(koutline = None), root_anchors = direct_dep_root_files([real_info]))
    facade_over_facade_info = struct(kernel_info = struct(koutline = None), root_anchors = direct_dep_root_files([facade_info]))
    facade_st_info = struct(kernel_info = struct(koutline = None), root_anchors = direct_dep_root_files([real_st_info]))

    # Direct deps all facades: gets fastbuild root from anchor, not dbg closure_file.
    items_facade, writes_facade = _run_closure_root_case(dbg_root, dep_kmods, direct_dep_root_files([facade_info]))
    asserts.equals(env, 1, len(writes_facade), "facade-only case writes one .closure file")
    asserts.false(env, dep_kmods in items_facade, "facade-only case never passes module.dep_kmods")
    roots_facade = [a.values for a in items_facade if type(a) == "struct" and a.before_each == "--closure-root"]
    asserts.equals(env, [[fast_root]], roots_facade, "facade-only direct dep resolves fastbuild root, not dbg")

    # Facade over facade: preserves fastbuild root across multiple header-only hops.
    items_nested, _writes_nested = _run_closure_root_case(dbg_root, dep_kmods, direct_dep_root_files([facade_over_facade_info]))
    roots_nested = [a.values for a in items_nested if type(a) == "struct" and a.before_each == "--closure-root"]
    asserts.equals(env, [[fast_root]], roots_nested, "facade over facade preserves fastbuild root")

    # Mixed facade and real dependency: deduplicates matching roots and keeps distinct ones.
    items_mixed_same, _writes_mixed_same = _run_closure_root_case(dbg_root, dep_kmods, direct_dep_root_files([facade_info, real_info]))
    roots_mixed_same = [a.values for a in items_mixed_same if type(a) == "struct" and a.before_each == "--closure-root"]
    asserts.equals(env, [[fast_root]], roots_mixed_same, "mixed facade + real with same root deduplicates")

    items_mixed_distinct, _writes_mixed_distinct = _run_closure_root_case(dbg_root, dep_kmods, direct_dep_root_files([facade_st_info, real_info]))
    roots_mixed_distinct = [a.values for a in items_mixed_distinct if type(a) == "struct" and a.before_each == "--closure-root"]
    asserts.equals(env, [[fast_st_root, fast_root]], roots_mixed_distinct, "mixed facade + real keeps distinct roots")

    # A compiled module over one that a transition built in another mode: the two folders leave the same rest.
    opt_root = "bazel-out/k8-opt/bin"
    opt_info = struct(kernel_info = struct(koutline = _fake_rooted_file(opt_root, "pkg/opt.koutline")), root_anchors = [])
    over_opt_info = struct(kernel_info = struct(koutline = real_fast), root_anchors = direct_dep_root_files([opt_info]))
    over_opt = direct_dep_root_files([over_opt_info])
    asserts.equals(env, [fast_root, opt_root], [f.root.path for f in over_opt], "a compiled module names the other folder below it")
    items_deep, writes_deep = _run_closure_root_case(fast_root, dep_kmods, over_opt)
    asserts.equals(env, 1, len(writes_deep), "a closure in two modes still goes to one .closure file")
    asserts.equals(env, [], [a for a in items_deep if type(a) == "struct" and a.before_each == "--closure-root"], "whole paths need no root")
    return unittest.end(env)

_outline_publish_execution_requirements_test = unittest.make(_outline_publish_execution_requirements_test_impl)
_module_execution_requirements_test = unittest.make(_module_execution_requirements_test_impl)
_worker_startup_args_test = unittest.make(_worker_startup_args_test_impl)
_closure_file_wiring_test = unittest.make(_closure_file_wiring_test_impl)
_closure_root_args_test = unittest.make(_closure_root_args_test_impl)
_closure_root_facade_anchors_test = unittest.make(_closure_root_facade_anchors_test_impl)

def _module_pack_use_test_impl(ctx):
    """Which module compiles name a pack of prebuilt modules, and which write one."""
    env = unittest.begin(ctx)
    pack = _fake_file("external/tools/files/flutter.pack")
    takes_pack = struct(prebuilt_module = True)
    case = dict(
        target_name = "flutter",
        package_name = "flutter",
        workspace_name = "deps__flutter",
        tracked = False,
        record_env = False,
        worker = True,
        tools = takes_pack,
        pack = pack,
        pack_output = False,
        pack_tracks = False,
    )
    asserts.equals(env, struct(pack = pack, write = False), module_pack_use(**case))
    tracking = {"pack_tracks": True, "record_env": True, "tracked": True}
    asserts.equals(env, struct(pack = pack, write = False), module_pack_use(**(case | tracking)))
    asserts.equals(env, struct(pack = None, write = True), module_pack_use(**(case | tracking | {"pack_output": True})))
    asserts.equals(env, struct(pack = None, write = True), module_pack_use(**(case | {"pack_output": True})))
    asserts.equals(env, struct(pack = None, write = True), module_pack_use(**(case | {"pack_output": True, "pack": None})))
    asserts.equals(env, struct(pack = None, write = False), module_pack_use(**(case | {"pack": None})))
    for change in [
        {"target_name": "flutter_app_env"},
        {"package_name": "flutter_test"},
        {"package_name": ""},
        {"workspace_name": ""},
        {"tracked": True},
        {"record_env": True},
        {"record_env": True, "tracked": True},
        {"pack_tracks": True},
        {"pack_tracks": True, "tracked": True},
        {"pack_tracks": True, "record_env": True},
        {"worker": False},
        {"tools": struct(prebuilt_module = False)},
        {"tools": struct()},
    ]:
        for pack_output in [False, True]:
            asserts.equals(
                env,
                struct(pack = None, write = False),
                module_pack_use(**(case | change | {"pack_output": pack_output})),
                "%s, pack_output = %s" % (change, pack_output),
            )
    return unittest.end(env)

_module_pack_use_test = unittest.make(_module_pack_use_test_impl)

def _module_text_use_test_impl(ctx):
    """A module compiler that writes the source text apart never embeds it; an older one embeds it; neither does it unasked."""
    env = unittest.begin(ctx)
    for tools in [struct(texts = False), struct()]:
        asserts.equals(env, struct(embed = True, apart = False), module_text_use(True, tools))
        asserts.equals(env, struct(embed = False, apart = False), module_text_use(False, tools))
    asserts.equals(env, struct(embed = False, apart = True), module_text_use(True, struct(texts = True)))
    asserts.equals(env, struct(embed = False, apart = False), module_text_use(False, struct(texts = True)))
    return unittest.end(env)

_module_text_use_test = unittest.make(_module_text_use_test_impl)

def _module_pack_action_test_impl(ctx):
    """A pack adds one argument and one input, a pack to write one argument and one output; without either the action is as before."""
    env = unittest.begin(ctx)
    pack = _fake_file("external/tools/files/flutter.pack")
    output = _fake_file("bazel-out/bin/fake/flutter.flutter.module_pack")
    added = {}
    runs = {}
    for case, kw in [("plain", {}), ("takes", {"prebuilt_pack": pack}), ("writes", {"pack_output": output})]:
        case_added = []
        case_runs = []
        _compile(case_added, case_runs, unused_inputs = True, **kw)
        added[case] = [str(a) for a in case_added]
        runs[case] = case_runs[0]
    inputs = {case: [str(f) for f in run["inputs"].to_list()] for case, run in runs.items()}

    asserts.false(env, any(["--prebuilt-module" in a or "--pack-output" in a for a in added["plain"]]))
    for case, flag, file in [("takes", "--prebuilt-module", pack), ("writes", "--pack-output", output)]:
        new = str((flag, file))
        asserts.equals(env, [new], [a for a in added[case] if a == new], "%s names %s once" % (case, flag))
        asserts.equals(env, added["plain"], [a for a in added[case] if a != new], "%s: the other arguments are unchanged" % case)
    asserts.equals(env, sorted(inputs["plain"] + [str(pack)]), sorted(inputs["takes"]))
    asserts.equals(env, inputs["plain"], inputs["writes"])
    asserts.equals(env, runs["plain"]["outputs"], runs["takes"]["outputs"])
    asserts.equals(env, runs["plain"]["outputs"] + [output], runs["writes"]["outputs"])
    return unittest.end(env)

_module_pack_action_test = unittest.make(_module_pack_action_test_impl)

def unused_inputs_test_suite(name):
    """Defines tests for the kernel `unused_inputs_list` wiring.

    Args:
        name: The test suite name.
    """
    small_unittest_suite(
        name,
        _library_unused_inputs_test,
        _entry_extra_inputs_test,
        _declared_sources_test,
        _default_no_list_test,
        _roots_in_place_test,
        _digest_wiring_test,
        _write_closure_wiring_test,
        _static_inputs_test,
        _outline_publish_execution_requirements_test,
        _module_execution_requirements_test,
        _worker_startup_args_test,
        _closure_file_wiring_test,
        _closure_root_args_test,
        _closure_root_facade_anchors_test,
        _module_pack_use_test,
        _module_text_use_test,
        _module_pack_action_test,
    )
    _entry_unused_inputs_test(
        name = name + "_entry",
        target_under_test = "//flutter/tests/unused_inputs_fixture:fixture_test",
    )
    _library_digests_test(
        name = name + "_library_digests",
        target_under_test = "//flutter/tests/unused_inputs_fixture/a",
    )
    _no_library_digests_test(
        name = name + "_no_library_digests",
        target_under_test = "//flutter/tests/unused_inputs_fixture/no_digests",
    )
    _no_library_digests_dependant_test(
        name = name + "_no_library_digests_dependant",
        target_under_test = "//flutter/tests/unused_inputs_fixture/no_digests_dep",
    )
    _closed_outlines_test(
        name = name + "_closed_outlines",
        target_under_test = "//flutter/tests/unused_inputs_fixture/a",
    )
    _external_outline_direct_test(
        name = name + "_external_outline_direct",
        target_under_test = "@rules_dart//dart/runfiles:runfiles",
    )
    _direct_records_test(
        name = name + "_direct_records_layering_on",
        expect_transitive = False,
        target_under_test = "//flutter/tests/layering_fixture:top",
    )
    _direct_records_test(
        name = name + "_direct_records_layering_off",
        expect_transitive = True,
        target_under_test = "//flutter/tests/layering_fixture:top_optout",
    )
