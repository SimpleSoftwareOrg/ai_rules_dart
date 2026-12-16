"""The `pub_lock_test` rule: checks that `pubspec.yaml` and `pubspec.lock` agree offline."""

load("//dart/private:common.bzl", "WINDOWS_CONSTRAINT_ATTR", "create_test_executable", "runfiles_path")

visibility(["//dart/pub:__subpackages__", "//docs"])

def _file_dir(f):
    """Returns the repository-relative directory of `f`, `""` for the root."""
    pkg = f.owner.package
    sub = f.owner.name.rpartition("/")[0]
    if pkg and sub:
        return pkg + "/" + sub
    return pkg or sub

def _file_spec(f, workspace_name):
    """Returns the JSON-serializable metadata dict for a YAML input file."""
    return {
        "label": str(f.owner),
        "dir": _file_dir(f),
        "rlocation": runfiles_path(f, workspace_name),
    }

def _collect_overrides(ctx, pubspec_file, member_files, workspace_name):
    """Matches `overrides` and `pubspec_overrides.yaml` files in `data` to pubspecs."""
    by_location = {
        (pubspec_file.owner.workspace_name, _file_dir(pubspec_file)): pubspec_file,
    }
    for member in member_files:
        loc = (member.owner.workspace_name, _file_dir(member))
        if loc not in by_location:
            by_location[loc] = member

    matched = {}
    for f in ctx.files.data:
        if f.basename != "pubspec_overrides.yaml":
            continue
        loc = (f.owner.workspace_name, _file_dir(f))
        target = by_location.get(loc)
        if target == None:
            fail("%s: `data` lists %s, which is not beside `pubspec` or any `workspace_members` pubspec.yaml" % (ctx.label, f.owner))
        matched[target] = f

    if ctx.file.overrides != None:
        existing = matched.get(pubspec_file)
        if existing != None and existing != ctx.file.overrides:
            fail("%s: sets both `overrides` (%s) and `pubspec_overrides.yaml` in `data` (%s) for the root pubspec" % (
                ctx.label,
                ctx.file.overrides.owner,
                existing.owner,
            ))
        matched[pubspec_file] = ctx.file.overrides

    specs = []
    for target in [pubspec_file] + member_files:
        override_file = matched.get(target)
        if override_file == None:
            continue
        spec = _file_spec(override_file, workspace_name)
        spec["target_label"] = str(target.owner)
        specs.append(spec)
    return specs

def _pub_lock_test_impl(ctx):
    toolchain = ctx.toolchains["//dart:toolchain_type"]
    dart_sdk_info = toolchain.dart_sdk_info
    workspace_name = ctx.workspace_name

    override_specs = _collect_overrides(
        ctx,
        ctx.file.pubspec,
        ctx.files.workspace_members,
        workspace_name,
    )

    config_data = {
        "sdk_version": dart_sdk_info.version,
        "yaml2json": runfiles_path(ctx.file._yaml2json, workspace_name),
        "lock": _file_spec(ctx.file.lock, workspace_name),
        "pubspec": _file_spec(ctx.file.pubspec, workspace_name),
        "workspace_members": [_file_spec(m, workspace_name) for m in ctx.files.workspace_members],
        "overrides": override_specs,
    }
    config_file = ctx.actions.declare_file(ctx.label.name + ".pub_lock_test.json")
    ctx.actions.write(
        output = config_file,
        content = json.encode(config_data) + "\n",
    )

    executable, env_info, tool_runfiles = create_test_executable(
        ctx,
        ctx.attr._tool,
        env = {"PUB_LOCK_TEST_CONFIG": runfiles_path(config_file, workspace_name)},
    )

    extra_files = [
        config_file,
        ctx.file.lock,
        ctx.file.pubspec,
        ctx.file._yaml2json,
    ] + ctx.files.workspace_members + ctx.files.data
    if ctx.file.overrides != None:
        extra_files.append(ctx.file.overrides)

    runfiles = ctx.runfiles(files = extra_files)
    runfiles = runfiles.merge(tool_runfiles)
    runfiles = runfiles.merge(ctx.attr._yaml2json[DefaultInfo].default_runfiles)
    for dep in ctx.attr.data:
        runfiles = runfiles.merge(dep[DefaultInfo].default_runfiles)

    return [
        DefaultInfo(executable = executable, runfiles = runfiles),
        env_info,
    ]

pub_lock_test = rule(
    implementation = _pub_lock_test_impl,
    attrs = dict({
        "lock": attr.label(
            default = "pubspec.lock",
            allow_single_file = True,
            doc = "The `pubspec.lock` file to verify against the declared dependencies. Defaults to `\"pubspec.lock\"`.",
        ),
        "pubspec": attr.label(
            default = "pubspec.yaml",
            allow_single_file = True,
            doc = "The root `pubspec.yaml` file to check against `lock`. Defaults to `\"pubspec.yaml\"`.",
        ),
        "workspace_members": attr.label_list(
            default = [],
            allow_files = True,
            doc = "Labels of a pub workspace's member `pubspec.yaml` files to check against the root `lock`. Defaults to `[]`.",
        ),
        "overrides": attr.label(
            default = None,
            allow_single_file = True,
            doc = "Optional `pubspec_overrides.yaml` file merged over `pubspec` before checking; `pubspec_overrides.yaml` files in `data` beside `pubspec` or any member are merged automatically. Defaults to `None`.",
        ),
        "data": attr.label_list(
            default = [],
            allow_files = True,
            doc = "Additional runtime files for the check, such as `pubspec_overrides.yaml` files beside `pubspec` or `workspace_members` entries. Defaults to `[]`.",
        ),
        "_tool": attr.label(
            default = Label("//dart/pub/private:pub_lock_check"),
            executable = True,
            cfg = "exec",
            doc = "Compiled `pub_lock_check` executable that validates decoded YAML inputs against the lockfile and Dart toolchain version.",
        ),
        "_yaml2json": attr.label(
            default = Label("@dart_yaml2json//:bin"),
            allow_single_file = True,
            cfg = "exec",
            doc = "Pinned `yaml2json` binary used by `pub_lock_check` to decode pubspec and lock YAML files.",
        ),
    }, **WINDOWS_CONSTRAINT_ATTR),
    test = True,
    toolchains = ["//dart:toolchain_type"],
    doc = """Checks offline that `pubspec.yaml` and `pubspec.lock` agree, as the Bazel form of `dart pub get --enforce-lockfile`.

Verifies that every dependency in `dependencies`, `dev_dependencies`, and
`dependency_overrides` (across the root `pubspec`, any `workspace_members`, and
any `pubspec_overrides.yaml`) is present in `lock` with matching source,
version constraint, and `dependency:` role, and that the resolved Dart
toolchain version satisfies `sdks.dart`. Lists every difference and ends with
`bazel run @rules_dart//dart -- pub get`.

```starlark
load("@rules_dart//dart/pub:defs.bzl", "pub_lock_test")

pub_lock_test(
    name = "pubspec_lock_test",
    lock = "pubspec.lock",
    pubspec = "pubspec.yaml",
    workspace_members = [],
)
```""",
)
