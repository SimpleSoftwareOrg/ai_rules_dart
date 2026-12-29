"""Spoke repository rule for Flutter SDK packages (package:flutter).

Downloads the Flutter SDK source from GitHub and generates a dart_library
target for the framework. Follows the same hub/spoke pattern as rules_dart's
pub_lock_package, so it integrates seamlessly into the same hub repo.

The framework source tarball is downloaded and extracted once per SDK version
by `flutter_sdk_source_repo`; every spoke (and the gen-l10n repo) reads its
package out of that one extraction instead of unpacking the tarball again.

Like a pub spoke, an SDK spoke declares the language version its own
`environment.sdk` implies, which is what pub writes for these packages too.
Omitting it is not neutral: `package_config.json` reads a missing
`languageVersion` as the current SDK's.
"""

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/pub/internal:pub_lock_package.bzl", "derive_language_version", "make_spoke_env_keys_bzl", "merge_file_env_keys", "needs_other_files", "scan_lib_env_files")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/pub/internal:yaml.bzl", "pubspec_deps", "pubspec_environment_error", "pubspec_sdk_constraint", "yaml_to_json")
load("//flutter/private:artifact_urls.bzl", "flutter_source_tarball_url", "require_sha256", "source_strip_prefix")
load("//flutter/private:constants.bzl", "APP_ENV_KEYS")
load("//flutter/private:download.bzl", "pinned_download_and_extract")
load("//flutter/private:flutter_pub_package_helpers.bzl", "NO_LIBRARY_DIGESTS_PACKAGE")
load("//flutter/private:flutter_sky_engine_repo.bzl", "list_local_files")
load("//flutter/private:local_sdk.bzl", "link_local_dir", "link_local_file", "resolve_local_sdk_root")
load("//flutter/private:repo_metadata.bzl", "download_mode_metadata")
load("//flutter/private:versions.bzl", "FLUTTER_SDK_ARCHIVES")

visibility(["//flutter/...", "//tools/module_pack_fixture"])

def app_env_libraries(files, read):
    """The libraries of a package that read an app's flavor or version.

    They become a target of their own, so that another flavor or version
    compiles them again and not the whole package. That takes libraries which
    stand alone: one that needs another file of the package would need the
    target that depends on it.

    Args:
        files: What `scan_lib_env_files` returns.
        read: A function from a path of `files` to the text of the file.

    Returns:
        `struct(srcs, env_keys, problem)`: the sorted paths and the keys they
        read, or no path and why the package cannot be divided. `problem` is
        empty when no library reads the flavor or version.
    """
    srcs = []
    for path, keys in sorted(files.items()):
        if "*" in keys:
            problem = "%s reads the environment by a key that is not written out" % path
        elif not [key for key in keys if key in APP_ENV_KEYS]:
            continue
        elif needs_other_files(read(path)):
            problem = "%s reads %s and has an import, an export or a part" % (path, " and ".join(keys))
        else:
            srcs.append(path)
            continue
        return struct(srcs = [], env_keys = [], problem = problem)
    return struct(srcs = srcs, env_keys = merge_file_env_keys({path: files[path] for path in srcs}), problem = "")

def undivided_error(name, version, app_env):
    """Why a listed Flutter version is refused, or None.

    Args:
        name: The repository's name.
        version: The Flutter version.
        app_env: What `app_env_libraries` returns for its `package:flutter`.

    Returns:
        The message, or None when the package can be divided.
    """
    if app_env.srcs:
        return None
    return ("%s: package:flutter of Flutter %s cannot be divided into what reads an app's flavor and version and what does not: %s. " +
            "Every flavor and version would compile all of it again. See `app_env_libraries` in flutter_sdk_package.bzl.") % (
        name,
        version,
        app_env.problem or "no library reads " + ", ".join(APP_ENV_KEYS),
    )

def divide_flutter(repository_ctx, env_files, refuse = fail):
    """What `app_env_libraries` returns for the SDK's `package:flutter`; a listed version must be divided.

    These rules know the source of a version they list. Any other SDK (a local
    one, a `flutter.version`) keeps one target when it cannot be divided, and
    `warn_of_whole_flutter` tells the application.

    Args:
        repository_ctx: The repository context.
        env_files: What `scan_lib_env_files` returns.
        refuse: `fail`, replaceable for tests.

    Returns:
        What `app_env_libraries` returns.
    """
    app_env = app_env_libraries(env_files, lambda path: repository_ctx.read(path, watch = "no"))
    version = repository_ctx.attr.flutter_version
    error = undivided_error(repository_ctx.name, version, app_env)
    if error and version in FLUTTER_SDK_ARCHIVES:
        refuse(error)
    return app_env

def make_flutter_sdk_build_content(name, deps, language_version, hub_name, env_keys = False, library_digests = True, app_env = None):
    """Generate BUILD content for a Flutter SDK spoke.

    The "flutter" package uses flutter_library (not dart_library) so that
    its shader source files are propagated transitively via FlutterInfo.
    Other SDK packages (flutter_test, etc.) use plain dart_library.

    Both branches partition lib/ into `srcs` + `resources`, the same shape
    rules_dart's pub spokes use: everything under lib/ is addressable as
    `package:<name>/<path>` whatever its extension (package:flutter ships
    lib/analysis_options.yaml and lib/fix_data/*.yaml), so the non-Dart
    remainder rides `DartInfo.transitive_resources` rather than being
    dropped. The ink_sparkle .frag appears on both channels by design:
    `shaders` routes it through the impellerc compile into flutter_assets,
    `resources` keeps it a member of the staged package tree.

    The dependencies are the package's own pubspec names, kept by the hub's
    `hub_deps` to those the lock pins: an SDK package is read only when its
    spoke is fetched, so its names cannot be planned, and filtering them at
    load time keeps the spoke's attributes free of the lock's package list
    (adding a package to the lock does not refetch an SDK package).

    Args:
        name: Package name (also the target name).
        deps: The package's pubspec dependency names.
        language_version: Dart language version string (e.g. `"3.11"`), or
            `""` when no pubspec was read. An empty string reaches the
            generated target as `language_version = ""`, which is what makes
            the `languageVersion` key absent from `package_config.json`
            entries downstream.
        hub_name: The hub whose `packages.bzl` filters the dependencies.
        env_keys: When True, load `ENV_KEYS` from `:env_keys.bzl` and pass
            `env_keys = ENV_KEYS` to the generated library target.
        library_digests: When False, emit
            `package(features = ["-_rules_dart_library_digests"])` so the
            package declares no per-library digest files.
        app_env: What `app_env_libraries` returns, for `flutter` only. With
            sources, they are the target `flutter_app_env`, private to the
            package, and `flutter` holds the others.

    Returns:
        BUILD.bazel content as a string.
    """
    deps_block = ""
    hub_load = ""
    if deps:
        dep_lines = ['        "{}",'.format(dep) for dep in deps]
        deps_block = "    deps = hub_deps([\n{}\n    ]),\n".format("\n".join(dep_lines))
        hub_load = 'load("@{hub}//:packages.bzl", "hub_deps")\n'.format(hub = hub_name)
    env_keys_load = 'load(":env_keys.bzl", "ENV_KEYS")\n' if env_keys else ""
    env_keys_block = "    env_keys = ENV_KEYS,\n" if env_keys else ""
    package_block = "" if library_digests else NO_LIBRARY_DIGESTS_PACKAGE

    if name == "flutter":
        srcs_block = '    srcs = glob(["lib/**/*.dart"]),\n'
        app_env_block = ""
        if app_env != None and app_env.srcs:
            srcs_list = "[\n%s    ]" % "".join(['        "%s",\n' % src for src in app_env.srcs])
            srcs_block = '    package_part = ":flutter_app_env",\n    srcs = glob(\n        ["lib/**/*.dart"],\n        exclude = %s,\n    ),\n' % srcs_list.replace("\n", "\n    ")
            deps_block = '    deps = [":flutter_app_env"]%s,\n' % (" + " + deps_block.strip()[len("deps = "):-1] if deps else "")
            app_env_block = """\
# The libraries that read an app's flavor and version, apart from the others so
# that another flavor or version does not compile those again.
flutter_library(
    name = "flutter_app_env",
    srcs = {srcs},
    package_name = "flutter",
    language_version = "{language_version}",
    env_keys = {env_keys},
    visibility = ["//visibility:private"],
)

""".format(srcs = srcs_list, language_version = language_version, env_keys = json.encode(app_env.env_keys))
        elif app_env != None and app_env.problem:
            app_env_block = "# One target, so every flavor and version compiles all of it again:\n# %s.\n" % app_env.problem
        return hub_load + env_keys_load + """\
load("@rules_flutter//flutter:defs.bzl", "flutter_library")

{package_block}{app_env}flutter_library(
    name = "{name}",
{srcs}    resources = glob(
        ["lib/**"],
        exclude = ["lib/**/*.dart"],
        allow_empty = True,
    ),
    data = glob(["pubspec.yaml", "LICENSE"], allow_empty = True),
{deps}    package_name = "{name}",
    language_version = "{language_version}",
{env_keys}    visibility = ["//visibility:public"],
)
""".format(
            package_block = package_block,
            app_env = app_env_block,
            name = name,
            srcs = srcs_block,
            deps = deps_block,
            language_version = language_version,
            env_keys = env_keys_block,
        )

    return hub_load + env_keys_load + """\
load("@rules_dart//dart:defs.bzl", "dart_library")

{package_block}dart_library(
    name = "{name}",
    srcs = glob(["lib/**/*.dart"]),
    resources = glob(
        ["lib/**"],
        exclude = ["lib/**/*.dart"],
        allow_empty = True,
    ),
    data = glob(["pubspec.yaml", "LICENSE"], allow_empty = True),
{deps}    package_name = "{name}",
    language_version = "{language_version}",
{env_keys}    visibility = ["//visibility:public"],
)
""".format(
        package_block = package_block,
        name = name,
        deps = deps_block,
        language_version = language_version,
        env_keys = env_keys_block,
    )

def copy_sdk_package_from_source(repository_ctx, package_name):
    """Stages `lib/` and `pubspec.yaml` as repo-owned copies from `sdk_source`.

    Args:
        repository_ctx: The repository rule context.
        package_name: The SDK package name under `packages/`.
    """
    source_root = repository_ctx.path(repository_ctx.attr.sdk_source).dirname
    pubspec_src = source_root.get_child("packages/{}/pubspec.yaml".format(package_name))
    if not pubspec_src.exists:
        fail("{}: the Flutter {} source has no packages/{}/pubspec.yaml".format(
            repository_ctx.name,
            repository_ctx.attr.flutter_version,
            package_name,
        ))
    repository_ctx.file("pubspec.yaml", repository_ctx.read(pubspec_src), executable = False)

    # The licence an app's `NOTICES` collects (only `flutter` ships one).
    license_src = source_root.get_child("packages/{}/LICENSE".format(package_name))
    if license_src.exists:
        repository_ctx.file("LICENSE", repository_ctx.read(license_src), executable = False)
    lib_src = source_root.get_child("packages/{}/lib".format(package_name))
    if not lib_src.exists:
        fail("{}: the Flutter {} source has no packages/{}/lib".format(
            repository_ctx.name,
            repository_ctx.attr.flutter_version,
            package_name,
        ))
    what = "the {} package sources".format(package_name)
    for rel in list_local_files(lib_src, what, str(lib_src)):
        repository_ctx.file(
            "lib/" + rel,
            repository_ctx.read(lib_src.get_child(rel)),
            executable = False,
        )

def _flutter_sdk_package_impl(repository_ctx):
    package_name = repository_ctx.attr.package_name

    if getattr(repository_ctx.attr, "local_path", ""):
        # The spoke root is the package directory itself (the download mode
        # strips the tarball to it). Only `lib/` and the pubspec are linked:
        # they are everything the spoke BUILD below consumes, and linking the
        # whole directory would drag in per-package tooling the build never
        # references. Both links are watched, so SDK edits invalidate the
        # repository.
        sdk_root = resolve_local_sdk_root(repository_ctx, getattr(repository_ctx.attr, "local_path", ""))
        pkg_rel = "packages/" + package_name
        link_local_dir(
            repository_ctx,
            sdk_root,
            pkg_rel + "/lib",
            "lib",
            "the {} package sources".format(package_name),
        )
        link_local_file(
            repository_ctx,
            sdk_root,
            pkg_rel + "/pubspec.yaml",
            "pubspec.yaml",
            "the {} package pubspec".format(package_name),
        )
        if sdk_root.get_child(pkg_rel + "/LICENSE").exists:
            link_local_file(
                repository_ctx,
                sdk_root,
                pkg_rel + "/LICENSE",
                "LICENSE",
                "the {} package licence".format(package_name),
            )
    else:
        # The package comes out of the version's one shared extraction (see
        # `flutter_sdk_source_repo`), staged as repo-owned copies so the spoke
        # holds no symlink into another repository and can share one entry in
        # the repo contents cache across output bases.
        copy_sdk_package_from_source(repository_ctx, package_name)

    # Discover deps and the language version from the spoke pubspec.yaml.
    # The hub's `packages.bzl` keeps the names the lock pins when the BUILD
    # file loads. Both modes always stage the pubspec (the local fetch links
    # it, the download extracts it), so it is always read here.
    bazel_deps = []
    language_version = ""
    pubspec_path = repository_ctx.path("pubspec.yaml")
    if pubspec_path.exists:
        pubspec_label = package_name + "/pubspec.yaml"
        pubspec = yaml_to_json(repository_ctx, [pubspec_path], [pubspec_label])[0]
        sdk_err = pubspec_environment_error(pubspec, pubspec_label)
        if sdk_err:
            fail(sdk_err)
        bazel_deps = sorted(pubspec_deps(pubspec))
        language_version = derive_language_version(
            pubspec_sdk_constraint(pubspec),
        )

    env_files = scan_lib_env_files(repository_ctx)
    own_env_keys = merge_file_env_keys(env_files)
    app_env = divide_flutter(repository_ctx, env_files) if package_name == "flutter" else None
    dep_env_labels = None
    if repository_ctx.attr.hub_packages != None:
        hub_pkgs = {
            p: True
            for p in json.decode(repository_ctx.read(repository_ctx.attr.hub_packages)).get("packages", [])
        }
        dep_env_labels = [
            "@%s//:env_%s.bzl" % (repository_ctx.attr.hub_name, dep)
            for dep in bazel_deps
            if dep in hub_pkgs and dep != "sky_engine"
        ]
    elif not bazel_deps:
        dep_env_labels = []
    repository_ctx.file("env_keys.bzl", make_spoke_env_keys_bzl(own_env_keys, dep_env_labels))

    repository_ctx.file("BUILD.bazel", make_flutter_sdk_build_content(
        name = package_name,
        deps = bazel_deps,
        language_version = language_version,
        hub_name = repository_ctx.attr.hub_name,
        env_keys = True,
        library_digests = False,
        app_env = app_env,
    ))

    return download_mode_metadata(repository_ctx)

flutter_sdk_package = repository_rule(
    implementation = _flutter_sdk_package_impl,
    doc = "Downloads a Flutter SDK package (e.g. package:flutter) and generates a dart_library target.",
    attrs = {
        "flutter_version": attr.string(
            doc = "Flutter SDK version, for error messages. Empty means a local " +
                  "SDK (with `local_path`). `package:flutter` of a version these " +
                  "rules list must be divisible (`divide_flutter`).",
            default = "",
        ),
        "package_name": attr.string(
            doc = "The package name within the Flutter SDK (e.g. 'flutter', 'flutter_test').",
            mandatory = True,
        ),
        "sdk_source": attr.label(
            doc = "The `flutter_sdk_source_repo` extraction of this version " +
                  "(its `BUILD.bazel`), shared by every spoke. Unused with " +
                  "`local_path`.",
            allow_single_file = True,
        ),
        "local_path": attr.string(
            doc = "Optional path to a pre-extracted Flutter SDK " +
                  "(bin/cache layout) to source every artifact from instead " +
                  "of the network. Mutually exclusive with downloading.",
            default = "",
        ),
        "hub_name": attr.string(
            doc = "Name of the hub repo, whose `packages.bzl` keeps the dependencies the lock pins.",
            mandatory = True,
        ),
        "hub_packages": attr.label(
            doc = "Optional hub `pub_packages.json` label for filtering transitive `env_*.bzl` loads.",
            allow_single_file = True,
            default = None,
        ),
    },
)

def sdk_source_load():
    """The `load` for the BUILD file of a repository that links a package of `@flutter_sdk_source` and globs the link.

    `glob` leaves out a file behind a link whose target is not there, without a word. That is so when the SDK's source
    is gone from the repo contents cache and Bazel has not fetched it again yet. The `load` makes Bazel fetch it before
    the package's globs run.

    Returns:
        The line.
    """
    return 'load("%s", "FETCHED")\n' % Label("@flutter_sdk_source//:fetched.bzl")

def _write_fetched(repository_ctx):
    repository_ctx.file("fetched.bzl", "# See `sdk_source_load` in flutter_sdk_package.bzl.\nFETCHED = True\n")

def _flutter_sdk_source_repo_impl(repository_ctx):
    version = repository_ctx.attr.flutter_version
    url = repository_ctx.attr.source_url or flutter_source_tarball_url(version)
    strip_prefix = repository_ctx.attr.source_strip_prefix or "flutter-{}/".format(version)

    # The one extraction of the version's tarball: `packages/` only, which
    # holds every SDK package spoke and flutter_tools (gen-l10n). The
    # content-addressed repository cache shares the download; this rule is what
    # shares the extraction.
    pinned_download_and_extract(
        repository_ctx,
        url = url,
        sha256 = require_sha256(repository_ctx.attr.sha256, url),
        output = "packages",
        stripPrefix = strip_prefix + "packages",
    )
    repository_ctx.file("BUILD.bazel", """# Generated by flutter_sdk_package.bzl
# What //tools/module_pack checks the locks of the packs against.
exports_files([
    "packages/flutter/pubspec.yaml",
    "packages/flutter_test/pubspec.yaml",
])
""")
    _write_fetched(repository_ctx)
    return repository_ctx.repo_metadata(reproducible = True)

flutter_sdk_source_repo = repository_rule(
    implementation = _flutter_sdk_source_repo_impl,
    doc = "Downloads and extracts the packages/ tree of one Flutter SDK source tarball, once.",
    attrs = {
        "flutter_version": attr.string(doc = "Flutter SDK version tag on GitHub.", mandatory = True),
        "sha256": attr.string(
            doc = "Expected SHA-256 of the source tarball, guaranteed non-empty by the caller " +
                  "(`flutter_source_sha256()` refuses a version with no recorded checksum).",
            mandatory = True,
        ),
        "source_url": attr.string(
            doc = "Optional replacement framework source tarball URL from a custom " +
                  "`flutter.version` registration. Empty means the default GitHub tag tarball.",
            default = "",
        ),
        "source_strip_prefix": attr.string(
            doc = "Top-level directory the source tarball extracts to. Empty means `flutter-{version}/`.",
            default = "",
        ),
    },
)

def _flutter_sdk_local_source_repo_impl(repository_ctx):
    sdk_root = resolve_local_sdk_root(repository_ctx, repository_ctx.attr.local_path)
    link_local_dir(repository_ctx, sdk_root, "packages", "packages", "the Flutter SDK's packages")
    repository_ctx.file("BUILD.bazel", "# Generated by flutter_sdk_package.bzl\n")
    _write_fetched(repository_ctx)

flutter_sdk_local_source_repo = repository_rule(
    implementation = _flutter_sdk_local_source_repo_impl,
    doc = "The packages/ tree of a local Flutter SDK, under the name a downloaded SDK's source has.",
    attrs = {
        "local_path": attr.string(doc = "Path of the local Flutter SDK.", mandatory = True),
    },
    local = True,
)

def declare_sdk_source(toolchain_name, flutter_version, sha256, source_url, rule = flutter_sdk_source_repo):
    """Declares the one shared source repository of a downloaded SDK version.

    Args:
        toolchain_name: The toolchain registration name (`flutter`).
        flutter_version: The Flutter SDK version.
        sha256: The source tarball checksum, from `flutter_source_sha256()`.
        source_url: The custom source tarball URL, or `""`.
        rule: The repository rule to declare; replaceable so a test can count
            the extractions without fetching.

    Returns:
        The label string spokes and gen-l10n use to find the extraction.
    """
    name = toolchain_name + "_sdk_source"
    rule(
        name = name,
        flutter_version = flutter_version,
        sha256 = sha256,
        source_url = source_url,
        source_strip_prefix = source_strip_prefix(flutter_version, source_url),
    )
    return "@{}//:BUILD.bazel".format(name)

def declare_sdk_spokes(plan, packages, sdk, rule = flutter_sdk_package):
    """Declares one `flutter_sdk_package` spoke per SDK package.

    None of them unpacks a tarball: a downloaded version's spokes link into
    the `declare_sdk_source` extraction (`sdk.source_label`), a local SDK's
    into the local tree.

    Args:
        plan: The hub, with `hub_name`.
        packages: The SDK package names that get a spoke.
        sdk: Struct with `version`, `local_path` and `source_label`
            (empty for a local SDK).
        rule: The repository rule to declare; replaceable for tests.
    """
    hub_packages = getattr(plan, "hub_packages", None)
    for name in packages:
        kwargs = dict(
            name = plan.hub_name + "__" + name,
            package_name = name,
            flutter_version = sdk.version,
            local_path = sdk.local_path,
            sdk_source = sdk.source_label or None,
            hub_name = plan.hub_name,
        )
        if hub_packages != None:
            kwargs["hub_packages"] = hub_packages
        rule(**kwargs)
