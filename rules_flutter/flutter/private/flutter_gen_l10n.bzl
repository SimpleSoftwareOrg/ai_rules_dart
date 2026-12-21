"""gen-l10n from the project's `l10n.yaml`, run by the Flutter tool's own code.

A project with an `l10n.yaml` gets its localizations as `flutter build` and
`flutter pub get` write them: the Dart files land in the project at the paths
`l10n.yaml` names, and the library holding the project's `lib/` compiles them.
Nothing is restated in a BUILD file.

Bazel needs the names of the generated files before analysis, and they depend
on `l10n.yaml` and on the `.arb` files there are. The `flutter` module
extension finds each project of a `flutter.pub` lock that has an `l10n.yaml`
(the lock's own directory, and the `path:` packages of the lock), and a
repository rule per project (`flutter_l10n_repo.bzl`) reads `l10n.yaml`, the
list of `.arb` files and their `@@locale` through the pinned `yaml2json`, and
writes the output names. `flutter_library`, `flutter_application`,
`flutter_test` and `flutter_web_app` look the project up when their package
has an `l10n.yaml`, declare one `flutter_gen_l10n` target per package and a
library of its Dart files, and depend on that library (`l10n_attach`).

The action runs `GenerateLocalizationsTarget` of the release's `flutter_tools`
in the asset tool (`flutter_assets_tool.dart gen-l10n`): the tool reads
`l10n.yaml` itself, so every option it knows (`header`, `nullable-getter`,
`untranslated-messages-file`, `format`, ...) applies with the tool's defaults.
It checks what the tool wrote against the declared names and fails, naming the
difference, when they disagree.
"""

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:project.bzl", "add_project_files", "project_test_files", "project_test_tree", _project_dart_test_yaml = "project_dart_test_yaml")
load("//flutter/private:flutter_assets_tool.bzl", "flutter_assets_tool_of")
load("//flutter/private:flutter_library.bzl", "flutter_library")

visibility(["//flutter/..."])

project_dart_test_yaml = _project_dart_test_yaml

# The one gen-l10n target a package gets, and the library of its Dart files.
L10N_TARGET = "_gen_l10n"
L10N_LIBRARY = "_l10n"

def _flutter_gen_l10n_impl(ctx):
    sdk = ctx.toolchains["@rules_flutter//flutter:toolchain_type"].flutter_sdk_info
    tool = flutter_assets_tool_of(sdk, ctx.label)
    project = ctx.file.pubspec.dirname
    prefix = ctx.label.package + "/" if ctx.label.package else ""
    outs = [ctx.actions.declare_file(rel) for rel in ctx.attr.outputs]

    # The directory the declared files are under at their project paths.
    out_dir = outs[0].path[:-len(ctx.attr.outputs[0])].rstrip("/") if outs else ctx.bin_dir.path

    args = ctx.actions.args()
    args.add("--project", project)
    args.add("--label", str(ctx.label))
    args.add("--flutter-version", sdk.version)
    args.add("--engine-revision", sdk.engine_revision)
    args.add("--out", out_dir)
    inputs = [ctx.file.pubspec, ctx.file.l10n_yaml]
    args.add("--project-file", "pubspec.yaml=" + ctx.file.pubspec.path)
    args.add("--project-file", "l10n.yaml=" + ctx.file.l10n_yaml.path)

    # `dart format` takes the page width and trailing commas from the
    # project's `analysis_options.yaml`, as for stock.
    if ctx.file.analysis_options:
        args.add("--project-file", "analysis_options.yaml=" + ctx.file.analysis_options.path)
        inputs.append(ctx.file.analysis_options)
    for f in ctx.files.srcs:
        if not f.short_path.startswith(prefix):
            fail("%s: %s is not in the project's package %s." % (ctx.label, f.short_path, ctx.label.package))
        args.add("--project-file", f.short_path[len(prefix):] + "=" + f.path)
        inputs.append(f)
    for rel in ctx.attr.outputs:
        args.add("--output", rel)

    # The language version `dart format` formats the files for.
    if ctx.attr.language_version:
        args.add("--language-version", ctx.attr.language_version)

    # `format: true` (the default) runs the release's `dart format` on the
    # files, as `Artifact.engineDartBinary` names it.
    args.add("--sdk", "bin/cache/dart-sdk/bin/" + sdk.dart.basename + "=" + sdk.dart.path)
    inputs.append(sdk.dart)

    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")
    ctx.actions.run(
        executable = tool.runtime,
        arguments = [tool.snapshot.path, "gen-l10n", args],
        inputs = depset(direct = [tool.snapshot] + inputs, transitive = [sdk.dart_pub_files]),
        outputs = outs,
        mnemonic = "FlutterGenL10n",
        progress_message = "Generating the localizations of %{label}",
        toolchain = None,
    )

    # The Dart files are sources of the library; the untranslated messages
    # file, a report, is built with them and requested by its group.
    return [
        DefaultInfo(files = depset([f for f in outs if f.extension == "dart"])),
        OutputGroupInfo(untranslated_messages = depset([f for f in outs if f.extension != "dart"])),
    ]

flutter_gen_l10n = rule(
    implementation = _flutter_gen_l10n_impl,
    doc = "Runs gen-l10n over a project's `l10n.yaml`, as `flutter build` does. Declared by `flutter_library` and `flutter_application` in a package with an `l10n.yaml`; not written by hand.",
    attrs = {
        "pubspec": attr.label(
            doc = "The project's `pubspec.yaml` (gen-l10n requires `flutter: generate: true`).",
            allow_single_file = [".yaml"],
            mandatory = True,
        ),
        "l10n_yaml": attr.label(
            doc = "The project's `l10n.yaml`.",
            allow_single_file = [".yaml"],
            mandatory = True,
        ),
        "analysis_options": attr.label(
            doc = "The project's `analysis_options.yaml`, whose `formatter:` options `dart format` applies.",
            allow_single_file = [".yaml"],
        ),
        "srcs": attr.label_list(
            doc = "The `.arb` files of `arb-dir`, and the `header-file`, if any.",
            allow_files = True,
        ),
        "outputs": attr.string_list(
            doc = "What gen-l10n writes, by path under the project, as read from `l10n.yaml` and the `.arb` files.",
            mandatory = True,
        ),
        "language_version": attr.string(
            doc = "The project's language version, which `dart format` formats the files for; by default the SDK's.",
        ),
    },
    toolchains = ["@rules_flutter//flutter:toolchain_type"],
)

def _under_lib(value):
    """Whether a `srcs` entry or `main` names a file under `lib/` of this package."""
    if type(value) == "Label":
        return value.repo_name == "" and value.package == native.package_name() and value.name.startswith("lib/")
    return type(value) == "string" and value.startswith("lib/")

# A helper of the macros that sets an argument, not a macro of its own.
# buildifier: disable=unnamed-macro
def project_language_version(kwargs, l10n):
    """Sets `language_version` to the one pub writes for the package's project, unless it is set.

    The project index (`PROJECTS`) holds, for each project of the main
    repository the `flutter` extension read, the `languageVersion` `pub get`
    writes for it: its pubspec's `environment: sdk:` lower bound. A target
    in that package compiles with it, as stock does, with nothing in the
    BUILD file; `language_version` overrides it.

    Args:
      kwargs: The target's arguments; changed in place.
      l10n: The `PROJECTS` table of `@flutter_projects//:index.bzl`.
    """
    if native.repo_name():
        return
    version = language_version_default(kwargs, l10n.get(native.package_name()))
    if version:
        kwargs["language_version"] = version

def pubspec_package_name(label, package_name, project, own_pubspec):
    """The Dart package name of a target: its `package_name`, else the pubspec's `name:`.

    `flutter build` takes the name from `pubspec.yaml` only. A target of a
    project in the index (`PROJECTS`) whose `pubspec` is the package's own
    `pubspec.yaml` (or unset) takes the name from there, and a different
    `package_name` is refused. A `select()` cannot be read in a macro, and a
    project whose pubspec has no `name:` gives none: both are left alone.

    Args:
      label: The target, as `//package:name`, for the message.
      package_name: The `package_name` argument: `""` or None when unset.
      project: The package's entry of `PROJECTS`, or None outside a `flutter.pub` lock.
      own_pubspec: Whether the target's `pubspec` is the package's own `pubspec.yaml`, or unset.

    Returns:
      `struct(value, error)`: the package name (None to leave the argument
      as it is) and the message of a refused value, or None.
    """
    name = getattr(project, "name", "") if project != None and own_pubspec else ""
    if not name or type(package_name) not in ("string", "NoneType"):
        return struct(value = None, error = None)
    if not package_name:
        return struct(value = name, error = None)
    if package_name != name:
        return struct(value = None, error = (
            "%s: package_name is \"%s\", but pubspec.yaml has name: %s. " +
            "Remove package_name or set it to \"%s\"."
        ) % (label, package_name, name, name))
    return struct(value = None, error = None)

def pubspec_default_flavor(label, kwargs, project, own_pubspec):
    """The `default_flavor` of an application: the pubspec's `flutter: default-flavor:`, unless it is set.

    `flutter build` builds the pubspec's `default-flavor` when `--flavor` is
    not given. An application of a project in the index whose `pubspec` is the
    package's own `pubspec.yaml` takes it from there; a `default_flavor` that
    is another value fails, and `default_flavor = ""` written out builds
    without a flavor (stock has no way to say that). `flavor` still wins over
    both. A `select()` is left alone.

    Args:
      label: The target, as `//package:name`, for the message.
      kwargs: The target's arguments.
      project: The package's entry of `PROJECTS`, or None outside a `flutter.pub` lock.
      own_pubspec: Whether the target's `pubspec` is the package's own `pubspec.yaml`.

    Returns:
      `struct(value, error)`: the `default_flavor` to set (None to leave the
      arguments as they are) and the message of a refused value, or None.
    """
    if project == None or not own_pubspec:
        return struct(value = None, error = None)
    pubspec = getattr(project, "default_flavor", "")
    if "default_flavor" not in kwargs:
        return struct(value = pubspec or None, error = None)
    value = kwargs["default_flavor"]
    if type(value) != "string" or value == "" or value == pubspec:
        return struct(value = None, error = None)
    if pubspec:
        found = "pubspec.yaml has default-flavor: %s. Remove default_flavor or set it to \"%s\"" % (pubspec, pubspec)
    else:
        found = "pubspec.yaml has no default-flavor. Remove default_flavor, or add `default-flavor: %s` under `flutter:` in pubspec.yaml" % value
    return struct(value = None, error = (
        "%s: default_flavor is \"%s\", but %s; default_flavor = \"\" builds without a flavor."
    ) % (label, value, found))

def _own_pubspec(pubspec):
    """Whether a target's `pubspec` argument is the package's own `pubspec.yaml` (None: unset)."""
    if pubspec == None:
        return None
    if type(pubspec) not in ("string", "Label"):
        return False
    return native.package_relative_label(pubspec) == native.package_relative_label("pubspec.yaml")

# A helper of the macros that sets an argument, not a macro of its own.
# buildifier: disable=unnamed-macro
def project_pubspec_identity(name, kwargs, l10n, flavor = None):
    """Sets `package_name` (and the default flavor) from the project's pubspec, and refuses other values.

    See `pubspec_package_name` and `pubspec_default_flavor`. Only a target of
    the main repository, in a project the `flutter` extension indexed
    (`PROJECTS`), whose `pubspec` is the package's own `pubspec.yaml` is
    changed; `package_name` also when `pubspec` is unset. Other targets keep
    their arguments, and the macro's own fallback (the target's name).

    Args:
      name: The target's name, for the message.
      kwargs: The target's arguments, `package_name` among them; changed in place.
      l10n: The `PROJECTS` table of `@flutter_projects//:index.bzl`.
      flavor: How the rule takes the pubspec's `default-flavor`: `"default_flavor"`
        (an application or a web bundle: that attribute, refused when it differs), `"flavor"` (an
        integration test, which has only `flavor`: set to the default when it is
        not given, also when `pubspec` is unset, as `flutter test` builds the
        project's default flavor), or None (a rule without a flavor: nothing is
        passed).
    """
    if native.repo_name():
        return
    project = l10n.get(native.package_name())
    if project == None:
        return
    label = "//%s:%s" % (native.package_name(), name)
    own = _own_pubspec(kwargs.get("pubspec"))
    found = pubspec_package_name(label, kwargs.get("package_name"), project, own != False)
    if found.error:
        fail(found.error)
    if found.value:
        kwargs["package_name"] = found.value
    if flavor == "default_flavor":
        found = pubspec_default_flavor(label, kwargs, project, own == True)
        if found.error:
            fail(found.error)
        if found.value:
            kwargs["default_flavor"] = found.value
    elif flavor == "flavor" and "flavor" not in kwargs:
        found = pubspec_default_flavor(label, {}, project, own != False)
        if found.value:
            kwargs["flavor"] = found.value
    elif flavor not in (None, "flavor"):
        fail("project_pubspec_identity: flavor is %r; it must be \"default_flavor\", \"flavor\" or None" % flavor)

# A helper of the macros that sets an argument, not a macro of its own.
# buildifier: disable=unnamed-macro
def project_license(kwargs, l10n):
    """Adds the project's licence file to `pubspec_srcs`, so `NOTICES` holds it as stock's does.

    The tool's `LicenseCollector` reads a `NOTICES` or `LICENSE` file at the
    root of every package of the package config, the project's own included.
    For a target in a project's package (`PROJECTS`) that has one and
    whose `pubspec` is that package's `pubspec.yaml`, the file is staged with
    the files the pubspec names.

    Args:
      kwargs: The target's arguments; changed in place.
      l10n: The `PROJECTS` table of `@flutter_projects//:index.bzl`.
    """
    pubspec = kwargs.get("pubspec")
    if native.repo_name() or type(pubspec) not in ("string", "Label"):
        return
    if native.package_relative_label(pubspec) != native.package_relative_label("pubspec.yaml"):
        return
    project = l10n.get(native.package_name())
    license = getattr(project, "license", "") if project != None else ""
    if license:
        add_project_files(kwargs, "pubspec_srcs", [license])

# A helper of the macros that sets an argument, not a macro of its own.
# buildifier: disable=unnamed-macro
def project_test_data(kwargs, l10n):
    """Adds the fixtures of the project's test tree to a test's `data`, and its `flutter_test_config.dart` to `srcs`.

    The fixtures are rules_dart's default (`project_test_files`): every file
    under `test/` that is not Dart source and not hidden, and is in the
    project's package, globbed in the package itself. `test_data = False`
    leaves them out (the attribute is removed: the rule has none); the
    `flutter_test_config.dart` still joins `srcs`. Files outside `test/` that a test reads
    (`lib/l10n/*.arb`, a platform manifest) are named in `data`.

    `flutter test` also wraps a test in the `flutter_test_config.dart` nearest
    its `main`, in its directory or above up to the project's: that file joins
    `srcs` when `srcs` names none of the project's. What the config imports is
    named in `srcs` as any other source.

    Args:
      kwargs: The target's arguments; changed in place.
      l10n: The `PROJECTS` table of `@flutter_projects//:index.bzl`.
    """
    project = None if native.repo_name() else l10n.get(native.package_name())
    if project == None:
        kwargs.pop("test_data", None)  # the rule has no such attribute
        return
    tree = project_test_tree(_TEST_CONFIG)
    project_test_files(kwargs, project, "flutter_test", tree)
    config = _nearest_test_config(kwargs.get("main"), tree.test_configs)
    srcs = kwargs.get("srcs", [])
    if config and not (type(srcs) == "list" and [s for s in srcs if type(s) == "string" and s.rpartition(":")[2].rpartition("/")[2] == "flutter_test_config.dart"]):
        add_project_files(kwargs, "srcs", [config])

# The file `flutter test` wraps the tests of its directory and below in.
_TEST_CONFIG = "flutter_test_config.dart"

def _nearest_test_config(main, configs):
    """The config of `configs` (package-relative paths) nearest `main`, or None."""
    if not configs or type(main) != "string" or main.startswith("//") or main.startswith("@"):
        return None
    directory = main.removeprefix(":").rpartition("/")[0]
    for _ in range(main.count("/") + 1):
        candidate = (directory + "/" if directory else "") + "flutter_test_config.dart"
        if candidate in configs:
            return candidate
        if not directory:
            return None
        directory = directory.rpartition("/")[0]
    return None

def language_version_default(kwargs, project):
    """The language version a target takes from its project, or None to leave its arguments alone.

    Args:
      kwargs: The target's arguments.
      project: The package's entry of `PROJECTS`, or None.

    Returns:
      The project's language version when `kwargs` states none, else None.
    """
    if "language_version" in kwargs or project == None:
        return None
    return getattr(project, "language_version", "") or None

def l10n_wanted(name, kwargs):
    """Takes `gen_l10n` out of a target's arguments and says whether to generate.

    Args:
      name: The calling target's name, for messages.
      kwargs: The calling target's arguments; `gen_l10n` is removed.

    Returns:
      False when the target sets `gen_l10n = False`, else True.
    """
    gen_l10n = kwargs.pop("gen_l10n", True)
    if type(gen_l10n) != "bool":
        fail("//%s:%s: `gen_l10n` must be a bool, got %r" % (native.package_name(), name, gen_l10n))
    return gen_l10n

def l10n_attach(name, kwargs, l10n, always = False):
    """Gives a target in a project with an `l10n.yaml` what gen-l10n writes.

    In a package of the main repository whose `l10n.yaml` the `flutter`
    extension read (`PROJECTS`), declares once per package the
    `flutter_gen_l10n` target (`_gen_l10n`) and a `flutter_library` of its
    Dart files (`_l10n`, the project's package), and adds that library to the
    `deps` of a target whose `srcs` or `main` is under `lib/`, of a target
    whose `srcs` is a `select()` (which cannot be read here), and of every
    target when `always`. Copies of the generated files in the source tree,
    which the stock tool writes there, are left out of a list `srcs`.
    `gen_l10n = False` in `kwargs` (removed here, so the rule never sees it)
    skips all of this: the target compiles the files it lists.

    A package the extension did not read is left alone without reading the
    package: no `glob`, no `existing_rule`, so a target of such a package can
    be declared from a symbolic macro. In a package with localizations the
    per-package targets need `native.existing_rule`, which a symbolic macro
    cannot call: there Bazel fails with "existing_rule() can only be used
    while evaluating a BUILD file, a legacy macro, or a rule finalizer".

    Args:
      name: The calling target's name, for messages.
      kwargs: The calling target's arguments; changed in place.
      l10n: The `PROJECTS` table of `@flutter_projects//:index.bzl`.
      always: Whether to add the library whatever `srcs` and `main` are.
    """
    if not l10n_wanted(name, kwargs):
        return
    if native.repo_name():
        return
    package = native.package_name()
    project = l10n.get(package)
    if project == None:
        return
    srcs = kwargs.get("srcs")
    readable = srcs == None or type(srcs) == "list"
    under_lib = (readable and [s for s in (srcs or []) if _under_lib(s)]) or _under_lib(kwargs.get("main"))
    if not always and readable and not under_lib:
        return
    if project.error:
        fail("//%s:%s: %s" % (package, name, project.error))
    if not project.outputs:
        return
    if not native.existing_rule(L10N_TARGET):
        flutter_gen_l10n(
            name = L10N_TARGET,
            pubspec = "pubspec.yaml",
            l10n_yaml = "l10n.yaml",
            analysis_options = "analysis_options.yaml" if project.analysis_options else None,
            srcs = project.srcs,
            outputs = project.outputs,
            language_version = kwargs.get("language_version", ""),
            visibility = ["//visibility:private"],
        )
    deps = kwargs.get("deps")
    labels = [native.package_relative_label(d) if type(d) == "string" else d for d in deps] if type(deps) == "list" else []
    library, library_deps = l10n_library_of(project, labels)
    if not native.existing_rule(library):
        flutter_library(
            name = library,
            package_name = project.package,
            srcs = [":" + L10N_TARGET],
            language_version = kwargs.get("language_version", ""),
            deps = library_deps,
            visibility = ["//visibility:private"],
        )
    if type(srcs) == "list":
        generated = {rel: True for rel in project.outputs}
        kwargs["srcs"] = [s for s in srcs if s not in generated]
    kwargs["deps"] = kwargs.get("deps", []) + [":" + library]

def l10n_library_of(project, deps):
    """The library of the generated files a target takes, and its `deps`.

    A project's lock can have several hubs (an iOS plugin mode's twins). The
    generated files import `flutter`, `flutter_localizations` and `intl` from
    the hub the target's own `deps` come from, so the target's closure has
    one copy of each: `_l10n` for the first hub declared with the lock (and
    for a target none of whose `deps` names a hub, or whose `deps` is a
    `select()`), `_l10n_<i>` for the hub declared `i`-th after it.

    Args:
      project: The package's entry of `PROJECTS`.
      deps: The target's `deps`, as labels.

    Returns:
      `(name, deps)` of the library.
    """
    index = {project.hubs[i][0]: i for i in range(len(project.hubs))}
    chosen = 0
    for label in deps:
        if type(label) == "Label" and label.repo_name in index:
            chosen = index[label.repo_name]
            break
    name = L10N_LIBRARY if chosen == 0 else "%s_%d" % (L10N_LIBRARY, chosen)
    return name, (project.hubs[chosen][1] if project.hubs else [])
