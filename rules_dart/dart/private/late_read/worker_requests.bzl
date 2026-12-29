"""The worker actions that the rules register, as files that a test can replay."""

load("//dart/build_runner/private:build_runner.bzl", "package_deps_aspect")
load("//dart/private:dart_analyze_aspect.bzl", "dart_analyze")
load("//dart/private:dart_analyzer_summary.bzl", "dart_analyzer_summary")

visibility("public")

# The workers that only `//e2e/build_runner` can run, with a lock of its own.
E2E_WORKERS = ["DartBuildRunner"]

_ActionsInfo = provider("The actions of a target.", fields = ["actions"])

_actions = aspect(
    implementation = lambda target, ctx: [_ActionsInfo(actions = target.actions)],
    requires = [dart_analyze, dart_analyzer_summary, package_deps_aspect],
)

_OUTLINES = "//dart:build_runner_dep_outlines"

_with_outlines = transition(
    implementation = lambda settings, attr: {_OUTLINES: attr.dep_outlines or settings[_OUTLINES]},
    inputs = [_OUTLINES],
    outputs = [_OUTLINES],
)

def _input(file):
    return "%s\t%s" % (file.path, file.short_path)

def _is_runfiles_tree(file):
    return file.path.endswith(".runfiles")

def _worker_requests_impl(ctx):
    requests = []
    files = []
    inputs = []

    def write(name, content):
        file = ctx.actions.declare_file("%s/%s" % (ctx.label.name, name))
        ctx.actions.write(file, content)
        files.append(file)

    for target, mnemonics in ctx.attr.targets.items():
        for mnemonic in mnemonics.split(" "):
            found = [a for a in target[_ActionsInfo].actions if a.mnemonic == mnemonic]
            if len(found) != 1:
                fail("%s has %d actions %s, not one, of %s" % (target.label, len(found), mnemonic, sorted([a.mnemonic for a in target[_ActionsInfo].actions])))
            action = found[0]
            name = str(len(requests))

            # Bazel starts a worker with every argument but the params file,
            # which holds the request.
            for i, args in enumerate(action.args):
                write("%s.args%d" % (name, i), args)
            rows = ctx.actions.args()
            rows.set_param_file_format("multiline")
            rows.add_all(action.inputs, map_each = _input, expand_directories = False)
            write(name + ".inputs", rows)

            # lint-allow: depset-flatten only tests have this rule, with a few small targets
            inputs += [f for f in action.inputs.to_list() if not _is_runfiles_tree(f)]
            requests.append(struct(
                mnemonic = mnemonic,
                args = len(action.args),
                env = action.env,
                # lint-allow: depset-flatten only tests have this rule, with a few small targets
                outputs = [struct(path = f.path, directory = f.is_directory) for f in action.outputs.to_list()],
            ))
    write("requests.json", json.encode(requests))
    return [DefaultInfo(
        files = depset(files[-1:]),
        runfiles = ctx.runfiles(files + inputs).merge_all([t[DefaultInfo].default_runfiles for t in ctx.attr.tools]),
    )]

worker_requests = rule(
    implementation = _worker_requests_impl,
    # Of the rule, not of `targets`: Bazel 9.0.0 crashes on a transition of a
    # dictionary of labels.
    cfg = _with_outlines,
    doc = "Writes the startup arguments, the request and the inputs of worker actions of `targets`; its runfiles hold the inputs.",
    attrs = {
        "dep_outlines": attr.bool(doc = "Whether `dart_build_runner` outlines its dependencies."),
        "targets": attr.label_keyed_string_dict(
            aspects = [_actions],
            doc = "Target to the mnemonics of its worker actions, separated by spaces.",
            mandatory = True,
        ),
        "tools": attr.label_list(
            cfg = "exec",
            doc = "The programs of the actions that need runfiles of their own.",
        ),
        "_allowlist_function_transition": attr.label(default = "@bazel_tools//tools/allowlists/function_transition_allowlist"),
    },
)
