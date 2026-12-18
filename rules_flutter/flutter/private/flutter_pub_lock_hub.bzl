"""What a `flutter.pub` hub adds to rules_dart's pub hub.

`flutter.pub` generates its hub with rules_dart's `pub_lock_hub`: one alias
per package (`@<hub>//:pkg` to `@<hub>__<pkg>//:<pkg>`, or to the merged
repository of a dependency cycle). This file renders what a Flutter hub adds
through that rule's `files`:

- `swift_package_sha256.json` and `ios_native_deps.json`, the SwiftPM checksum
  table and product mapping a plugin spoke reads lazily, only once it finds a
  `Package.swift` that links a product.
- `pub_packages.json`, the hub's package names and cycle members, which an
  Apple plugin spoke reads lazily to name a sibling plugin's library.
- `packages.bzl`, which a Flutter SDK package's BUILD file loads to keep the
  dependencies the lock pins (an SDK package's own pubspec is read only when
  its spoke is fetched, so its names cannot be planned).
- `packages/BUILD.bazel`, the lock's packages for an app's `pub_packages`:
  `:main`, those the project's regular dependencies reach (the default), and
  `:packages`, every one, dev dependencies too.
"""

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/pub/internal:pub_plan.bzl", "package_graph_json")
load(
    ":flutter_pub_hub_read.bzl",
    _hub_package_finder = "hub_package_finder",
    _read_hub_pub_packages = "read_hub_pub_packages",
)
load(":flutter_pub_linux_libs.bzl", "BUILTIN_LINUX_PKG_CONFIG")

visibility(["//flutter/..."])

hub_package_finder = _hub_package_finder
read_hub_pub_packages = _read_hub_pub_packages

def hub_scc_targets(merged_members):
    """Where the hub's alias of each cycle member points: the merged repository of its cycle.

    Args:
        merged_members: Mapping of cycle member to its merged repository name.

    Returns:
        Mapping of member to the label its hub alias names.
    """
    return {
        member: "@{repo}//:{pkg}".format(repo = merged_members[member], pkg = member)
        for member in sorted(merged_members)
    }

def ios_native_deps_json(swift_package_product_deps, macos_product_deps = None):
    """Renders the hub's `ios_native_deps.json`.

    It holds the SwiftPM product mapping only. When `macos_product_deps` is
    provided, it is written alongside under `macos_swift_package_product_deps`
    so iOS and macOS models stay isolated.

    Each label is already canonical (the extension serialised it from the
    module that wrote the tag), so a spoke's generated BUILD file can name it
    directly. Keys are sorted so the output is deterministic.

    Args:
        swift_package_product_deps: `<identity>:<product>` to canonical label for iOS.
        macos_product_deps: Optional `<identity>:<product>` to canonical label for macOS.

    Returns:
        The file content.
    """
    payload = {
        "swift_package_product_deps": {key: swift_package_product_deps[key] for key in sorted(swift_package_product_deps)},
        "version": 1,
    }
    if macos_product_deps != None:
        payload["macos_swift_package_product_deps"] = {
            key: macos_product_deps[key]
            for key in sorted(macos_product_deps)
        }
    return json.encode(payload)

def hub_packages_bzl_content(hub_name, packages):
    """Renders the hub's `packages.bzl`, which an SDK package's BUILD file loads.

    Args:
        hub_name: The hub's repository name, for the docstring.
        packages: The hub's package names.

    Returns:
        The `.bzl` text: `hub_deps(names)` keeps the names the hub holds,
        as labels of its aliases.
    """
    return """\
\"\"\"The packages of the `{hub}` hub, for the Flutter SDK packages' BUILD files.\"\"\"

_PACKAGES = {{name: True for name in {packages}}}

def hub_deps(names):
    \"\"\"Labels of the hub's aliases for the names it holds; other names are dropped.

    Args:
        names: Dependency names from an SDK package's pubspec.

    Returns:
        The labels, in the order given.
    \"\"\"
    return [Label("//:" + name) for name in names if name in _PACKAGES]
""".format(hub = hub_name, packages = repr(sorted(packages)))

def hub_pub_packages_json(packages, merged_members):
    """Renders the hub's `pub_packages.json`, read lazily by Apple plugin spokes.

    Args:
        packages: The hub's package names.
        merged_members: Mapping of cycle member to its merged repository name.

    Returns:
        The file content: `packages` and `scc_targets` (member to
        `@<merged repository>//:<member>`).
    """
    return json.encode({
        "packages": sorted(packages),
        "scc_targets": {m: "@{repo}//:{m}".format(repo = merged_members[m], m = m) for m in sorted(merged_members)},
    })

# The kinds of a lock entry (`dependency:`) that are not a root of the
# project's regular dependencies. An entry of another kind (`direct main`,
# `direct overridden`, or none at all) is one.
_NOT_MAIN_ROOTS = ("direct dev", "transitive")

def hub_main_packages(names, kinds, planned, roots = []):
    """The packages of the lock that the project's regular (non-dev) dependencies reach.

    pub marks each package of a lock `direct main`, `direct dev`, `direct
    overridden` or `transitive`, for the lock's own pubspec only: the
    dependencies of the members of its pub workspace are `transitive` and come
    in as `roots`. From every root, the planned dependencies (each package's
    regular dependencies, as pub resolved them) are followed. What is left is
    reached only from dev dependencies.

    Args:
        names: The hub's package names.
        kinds: Each package's `dependency:` in the lock; one not listed is a root.
        planned: Each package's planned dependency names; a package not
          listed (a Flutter SDK one) is a leaf here.
        roots: More roots: the regular dependencies of the workspace's members.

    Returns:
        The names, sorted.
    """
    known = {name: True for name in names}
    order = []
    seen = {}
    for name in [n for n in names if kinds.get(n, "") not in _NOT_MAIN_ROOTS] + list(roots):
        if name in known and name not in seen:
            seen[name] = True
            order.append(name)
    i = 0
    for _ in range(len(names) + 1):
        if i >= len(order):
            break
        for dep in planned.get(order[i], []):
            if dep in known and dep not in seen:
                seen[dep] = True
                order.append(dep)
        i += 1
    return sorted(order)

def hub_lock_packages_build_content(packages, main = None, path_packages = {}, git_refs = {}):
    """Renders the hub's `packages/BUILD.bazel`: the lock's packages, as an app's `pub_packages`.

    `:main` holds the packages the project's regular dependencies reach
    (`hub_main_packages`), and names the others as left out: an app's
    `pub_packages` is it by default, so building an app fetches and analyses
    no dev-only package. `:packages` holds every package of the lock, as `pub
    get` lists them in the package config, for an app that wants its dev
    dependencies' licences in `NOTICES` too. Both read the lock's package graph
    beside them.

    Args:
        packages: The hub's package names.
        main: The names `:main` holds; None for every package.
        path_packages: Mapping of `source: path` package name to its
            workspace-relative source directory.
        git_refs: Mapping of git package name to its locked `resolved-ref` commit.

    Returns:
        The BUILD file text.
    """
    main = sorted(packages) if main == None else sorted(main)
    in_main = {name: True for name in main}
    left_out = [name for name in sorted(packages) if name not in in_main]
    sorted_paths = {name: path_packages[name] for name in sorted(path_packages)}
    path_attr = "    path_packages = %s,\n" % repr(sorted_paths) if sorted_paths else ""
    main_git_refs = {name: git_refs[name] for name in main if name in git_refs}
    all_git_refs = {name: git_refs[name] for name in sorted(packages) if name in git_refs}

    def deps(names):
        return "".join(['        "//:%s",\n' % name for name in names])

    def git_refs_line(refs):
        return "    git_refs = %s,\n" % repr(refs) if refs else ""

    return """\
load("@rules_flutter//flutter:defs.bzl", "flutter_pub_packages")

flutter_pub_packages(
    name = "main",
    package_graph = "package_graph.json",
    deps = [
{main}    ],
    left_out = {left_out},
{path_attr}{main_git_refs}    visibility = ["//visibility:public"],
)

flutter_pub_packages(
    name = "packages",
    package_graph = "package_graph.json",
    deps = [
{deps}    ],
{path_attr}{all_git_refs}    visibility = ["//visibility:public"],
)
""".format(
        main = deps(main),
        deps = deps(sorted(packages)),
        left_out = repr(left_out),
        path_attr = path_attr,
        main_git_refs = git_refs_line(main_git_refs),
        all_git_refs = git_refs_line(all_git_refs),
    )

def hub_package_graph(versions, planned):
    """The lock's package graph, for the hub's `packages/package_graph.json`.

    Holds the packages whose dependencies the lock's plan knows (hosted, git
    and path ones); the asset tool adds the project's own package and reads
    the Flutter SDK's packages from their pubspecs.

    Args:
        versions: Package name to its locked version, for the planned packages.
        planned: Package name to its planned dependency names.

    Returns:
        The JSON text.
    """
    return package_graph_json(versions, {name: planned.get(name, []) for name in versions})

def hub_desktop_libraries_bzl_content(linux_pkg_config = None):
    """Renders `@<hub>//:desktop_libraries.bzl` loaded by plugin spoke BUILD files.

    Args:
        linux_pkg_config: Optional dict mapping pkg-config module names to Bazel
            target label strings; defaults to `BUILTIN_LINUX_PKG_CONFIG`.

    Returns:
        Contents of `desktop_libraries.bzl` defining `LINUX_PKG_CONFIG`.
    """
    mapping = BUILTIN_LINUX_PKG_CONFIG if linux_pkg_config == None else linux_pkg_config
    entries = [
        "    %s: %s" % (json.encode(k), json.encode(mapping[k]))
        for k in sorted(mapping)
    ]
    body = "{\n" + ",\n".join(entries) + "\n}" if entries else "{}"
    return "# Generated by @rules_flutter; do not edit.\n\nLINUX_PKG_CONFIG = " + body + "\n"

def hub_spm_build_files(spm_products):
    """Renders `spm/<identity>/BUILD.bazel` files for a hub's SwiftPM products.

    Each product becomes a public `alias` to the internal SwiftPM target, so
    app targets and extensions depend on `@<hub>//spm/<identity>:<product>`.

    Args:
        spm_products: Dict of SwiftPM package identity to dict of product name
            to canonical Bazel label.

    Returns:
        Dict of hub-relative BUILD path (`spm/<identity>/BUILD.bazel`) to BUILD
        file text.
    """
    files = {}
    for identity in sorted(spm_products.keys()):
        products = spm_products[identity]
        if not products:
            continue
        blocks = [
            """\
alias(
    name = {name},
    actual = {actual},
    visibility = ["//visibility:public"],
)""".format(name = repr(product), actual = repr(products[product]))
            for product in sorted(products.keys())
        ]
        files["spm/%s/BUILD.bazel" % identity] = "\n\n".join(blocks) + "\n"
    return files

def flutter_pub_hub_files(hub_name, packages, merged_members, swift_package_sha256, ios_native_deps, package_graph = None, main_packages = None, path_packages = {}, git_refs = {}, linux_pkg_config = None, spm_products = {}):
    """Every file a Flutter hub adds to rules_dart's hub (`pub_lock_hub(files = ...)`).

    Args:
        hub_name: The hub's repository name.
        packages: The hub's package names.
        merged_members: Mapping of cycle member to its merged repository name.
        swift_package_sha256: The tag's SwiftPM checksum table.
        ios_native_deps: The rendered `ios_native_deps.json`.
        package_graph: The rendered `packages/package_graph.json` (`hub_package_graph`).
        main_packages: The packages `:main` holds (`hub_main_packages`); None for every one.
        path_packages: Mapping of `source: path` package name to its
            workspace-relative source directory.
        git_refs: Mapping of git package name to its locked `resolved-ref` commit.
        linux_pkg_config: Mapping of pkg-config module name to target label string.
        spm_products: Dict of SwiftPM package identity to `{product: label}` for `@<hub>//spm/<identity>:<product>`.

    Returns:
        Dict of hub-relative path to content.
    """
    files = {
        "desktop_libraries.bzl": hub_desktop_libraries_bzl_content(linux_pkg_config),
        "packages/BUILD.bazel": hub_lock_packages_build_content(packages, main_packages, path_packages = path_packages, git_refs = git_refs),
        "packages/package_graph.json": package_graph or hub_package_graph({}, {}),
        "flutter/BUILD.bazel": 'load("{rule}", "flutter_hub_plugins")\n\nflutter_hub_plugins(\n    name = "plugins.json",\n    src = "{src}",\n    visibility = ["//visibility:public"],\n)\n'.format(
            rule = str(Label("//flutter/private:flutter_project_plugins_rule.bzl")),
            src = str(Label("@flutter_plugins//:plugins.json")),
        ),
        "ios_native_deps.json": ios_native_deps,
        "packages.bzl": hub_packages_bzl_content(hub_name, packages),
        "pub_packages.json": hub_pub_packages_json(packages, merged_members),
        "swift_package_sha256.json": json.encode(swift_package_sha256),
    }
    files.update(hub_spm_build_files(spm_products))
    return files
