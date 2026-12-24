"""Reads `swiftpm_model.json` into the BUILD files of its packages (slice 3 of docs/swiftpm-model.md).

Pure functions, no fetch. The extension asks `swiftpm_model_reached_packages` which packages the model's
plugins reach, and creates one lazy repository per package named by `swiftpm_model_repo_name`. The
repository rule hands one package's model entry to `swiftpm_model_package_build`, which builds the
structures the Package.swift translator (`swiftpm_translate.bzl`) takes from the entry's fields, not from a
directory walk, and returns its BUILD text and the module maps it generates.

What the model does not carry, and this reader fills in: the manifest's tools version (the language mode
is Swift 5 unless a `swift_language_mode` setting says otherwise) and the target's private headers (the
repository rule lists them, `private_headers` below). A target whose resources cannot be bundled or an
`unsafe_flags` setting becomes a `swiftpm_unsupported` rule: it fails when analysed, so only a build
that reaches it fails. A `binary` target becomes an alias of the xcframework import of its own
repository (`swiftpm_binary.bzl`).
"""

load(":swiftpm_binary.bzl", "swiftpm_binary_alias_block", "swiftpm_binary_source_free_build", "swiftpm_binary_source_unused")
load(":swiftpm_clang.bzl", "swiftpm_clang_module_spec", "swiftpm_generated_modulemap_content")
load(":swiftpm_paths.bzl", "swiftpm_join_path", "swiftpm_normalize_relative_path")
load(":swiftpm_resources.bzl", "swiftpm_clang_accessor", "swiftpm_resource_contribution", "swiftpm_resource_plan")
load(":swiftpm_translate.bzl", "swiftpm_c99name", "swiftpm_emit_build")

visibility(["//flutter/...", "//tests/..."])

# The platforms the translator builds for; a condition on others never holds.
_APPLE_PLATFORMS = ["ios", "macos"]

_UNSUPPORTED_LOAD = "load(\"@rules_flutter//flutter/private:swiftpm_unsupported.bzl\", \"swiftpm_unsupported\")"

_OBJC_LIBRARY_LOAD = "load(\"@rules_cc//cc:objc_library.bzl\", \"objc_library\")"

_SETTING_KINDS = {
    "define": "define",
    "enable_upcoming_feature": "enableUpcomingFeature",
    "header_search_path": "headerSearchPath",
    "linked_framework": "linkedFramework",
    "linked_library": "linkedLibrary",
}

_SETTING_LISTS = {
    "c": "c_settings",
    "cxx": "cxx_settings",
    "linker": "linker_settings",
    "swift": "swift_settings",
}

# What SwiftPM passes to every C-family target: `SWIFT_PACKAGE` (modules are on: `enable_modules`).
_CLANG_COPTS = ["-DSWIFT_PACKAGE=1"]

def swiftpm_model_repo_name(identity, sha256):
    """The repository name of one package: its identity and the sha256 of its archive.

    Args:
        identity: The SwiftPM identity (the model's package key).
        sha256: The archive's sha256, as `source.sha256` holds it.

    Returns:
        `swift_<identity>_<sha256>`: a new revision is a new repository, and Bazel's repository cache
        serves the archive by the digest.
    """
    return "swift_{identity}_{sha256}".format(identity = identity, sha256 = sha256)

def _holds(condition, traits):
    """Whether a model `when` holds on an Apple platform for a package's resolved traits."""
    if not condition:
        return True
    wanted = condition.get("traits")
    if wanted and not [t for t in wanted if t in traits]:
        return False
    return True

def _platforms(condition):
    """The `struct(platforms)` condition the translator takes, or None when unconditional."""
    if not condition or "platforms" not in condition:
        return None
    return struct(platforms = [p for p in condition["platforms"] if p in _APPLE_PLATFORMS])

def swiftpm_model_reached_packages(model):
    """The packages (and targets of them) the model's plugins reach.

    Args:
        model: The decoded and validated `swiftpm_model.json`.

    Returns:
        A dict of package identity to the sorted list of reached target names. A package no plugin
        reaches is absent, so it gets no repository.
    """
    packages = model["packages"]
    reached = {}
    stack = []
    for plugin in model["plugins"].values():
        for product in plugin["products"]:
            stack.append((product["package"], product["name"], True))
    for identity, products in model.get("extra_products", {}).items():
        for product in products:
            stack.append((identity, product, True))

    # A target pushes its deps once, when first reached, so the pops are bounded by the pushes.
    deps = 0
    for package in packages.values():
        for target in package["targets"].values():
            deps += len(target.get("deps", []))
    for _ in range(len(stack) + deps + 1):
        if not stack:
            break
        identity, name, is_product = stack.pop()
        package = packages[identity]
        names = package["products"][name] if is_product else [name]
        seen = reached.setdefault(identity, {})
        for target in names:
            if target in seen:
                continue
            seen[target] = True
            for dep in package["targets"][target].get("deps", []):
                if not _holds(dep.get("when"), package["traits"]):
                    continue
                if "platforms" in dep.get("when", {}) and not [p for p in dep["when"]["platforms"] if p in _APPLE_PLATFORMS]:
                    continue
                if "target" in dep:
                    stack.append((identity, dep["target"], False))
                else:
                    stack.append((dep["package"], dep["product"], True))
    return {identity: sorted(targets.keys()) for identity, targets in reached.items()}

def swiftpm_model_product_deps(model):
    """The hub's `swift_package_product_deps` a model implies: one entry per product its plugins name.

    Args:
        model: The decoded and validated `swiftpm_model.json`.

    Returns:
        A dict of `<identity>:<product>` to the label `@swift_<identity>_<sha256>//:<product>` of
        the product in the repository of its package, as the extension declares it.
    """
    packages = model["packages"]
    deps = {}
    for plugin in model["plugins"].values():
        for product in plugin["products"]:
            identity = product["package"]
            repo = swiftpm_model_repo_name(identity, packages[identity]["source"]["sha256"])
            deps[identity + ":" + product["name"]] = "@{}//:{}".format(repo, product["name"])
    return deps

def swiftpm_model_hub_products(model):
    """The `@<hub>//spm/<identity>:<product>` alias map a model implies.

    Args:
        model: The decoded and validated `swiftpm_model.json`.

    Returns:
        A dict of `<identity>` to `{<product>: "@swift_<identity>_<sha256>//:<product>"}` for
        every reached package and its products.
    """
    reached = swiftpm_model_reached_packages(model)
    packages = model["packages"]
    out = {}
    for identity in sorted(reached.keys()):
        pkg = packages[identity]
        repo = swiftpm_model_repo_name(identity, pkg["source"]["sha256"])
        source_unused = swiftpm_binary_source_unused(pkg, reached[identity])
        products = {}
        for product in sorted(pkg["products"].keys()):
            members = pkg["products"][product]
            if source_unused and [m for m in members if pkg["targets"][m]["kind"] != "binary"]:
                continue
            products[product] = "@{}//:{}".format(repo, product)
        if products:
            out[identity] = products
    return out

def swiftpm_model_dep_packages(package):
    """The identities of the other packages one package's targets depend on.

    Args:
        package: The package's model entry.

    Returns:
        The sorted identities.
    """
    found = {}
    for target in package["targets"].values():
        for dep in target.get("deps", []):
            if "package" in dep:
                found[dep["package"]] = True
    return sorted(found.keys())

def _who(identity, name):
    return "SwiftPM package {identity}: target {name}".format(identity = repr(identity), name = repr(name))

def _unsupported(identity, name, target):
    """The reason a target cannot be built yet, or ""."""
    who = _who(identity, name)
    for setting in target.get("settings", []):
        if setting["kind"] == "unsafe_flags":
            return who + " uses unsafeFlags {flags}, which have no Bazel translation".format(flags = setting["flags"])
    return ""

def _setting(raw, traits):
    """One model setting as a translator setting, or None when its condition cannot hold."""
    if not _holds(raw.get("when"), traits):
        return None
    return struct(
        category = raw["tool"],
        kind = _SETTING_KINDS[raw["kind"]],
        name = raw.get("name", raw.get("path", "")),
        value = raw.get("value", ""),
        condition = _platforms(raw.get("when")),
        within_package = True,
        line = 0,
    )

def _language_modes(target):
    modes = []
    for setting in target.get("settings", []):
        if setting["kind"] == "swift_language_mode":
            parts = setting["name"].split(".")
            modes.append(struct(major = int(parts[0]), minor = int(parts[1]) if len(parts) > 1 else 0))
    return modes

def _adapt_target(name, target, traits):
    """The translator's target struct for one model target."""
    lists = {key: [] for key in _SETTING_LISTS.values()}
    for raw in target.get("settings", []):
        if raw["kind"] in _SETTING_KINDS:
            adapted = _setting(raw, traits)
            if adapted:
                lists[_SETTING_LISTS[raw["tool"]]].append(adapted)

    # SwiftPM defines `SWIFT_PACKAGE` in every Swift target (the C-family targets get it in
    # `_CLANG_COPTS`); sources choose between `import Module` and a CocoaPods import by it.
    lists["swift_settings"].append(struct(category = "swift", kind = "define", name = "SWIFT_PACKAGE", value = "", condition = None, within_package = True, line = 0))
    deps = []
    for dep in target.get("deps", []):
        if not _holds(dep.get("when"), traits):
            continue
        deps.append(struct(
            kind = "same" if "target" in dep else "product",
            name = dep.get("target", dep.get("product")),
            package = dep.get("package", ""),
            condition = _platforms(dep.get("when")),
            by_name = False,
        ))
    return struct(
        kind = "target",
        name = name,
        deps = deps,
        path = target["path"],
        exclude = [],
        sources = None,
        public_headers_path = target.get("public_headers"),
        c_settings = lists["c_settings"],
        cxx_settings = lists["cxx_settings"],
        swift_settings = lists["swift_settings"],
        linker_settings = lists["linker_settings"],
        line = 0,
    )

def _edges(identity, target, dep_repos):
    """The dep labels of one adapted target."""
    labels = []
    for dep in target.deps:
        if dep.kind == "same":
            text = ":" + dep.name + "_lib"
        else:
            repo = dep_repos.get(dep.package)
            if not repo:
                fail("SwiftPM package {identity}: target {name} depends on package {package}, which has no repository.".format(identity = repr(identity), name = repr(target.name), package = repr(dep.package)))
            text = "@{repo}//:{product}".format(repo = repo, product = dep.name)
        labels.append(struct(text = text, platforms = dep.condition.platforms if dep.condition != None else None))
    return labels

def _target_files(name, target, private_headers, contribution):
    """The translator's `files` struct for one model target, from the entry alone."""
    path = swiftpm_normalize_relative_path(target["path"])
    if not path.ok:
        fail("target {name}: `path` {path} is {error}".format(name = repr(name), path = repr(target["path"]), error = path.error))
    root = path.path
    sources = sorted([swiftpm_join_path(root, s) for s in target.get("sources", [])])
    if target["kind"] == "swift":
        return struct(dir = root, srcs = sorted(sources + contribution.srcs), data = contribution.data, generates_header = True)
    public = swiftpm_join_path(root, swiftpm_normalize_relative_path(target.get("public_headers", "include")).path)
    public_hdrs = sorted([swiftpm_join_path(public, h) for h in target.get("public_header_files", [])])
    explicit = None
    in_include = False
    module_map = target.get("module_map", {})
    if "path" in module_map:
        explicit = swiftpm_join_path(root, swiftpm_normalize_relative_path(module_map["path"]).path)
        in_include = explicit.startswith(public + "/") if public else True
    return struct(
        dir = root,
        srcs = [],
        data = contribution.data,
        resource_includes = contribution.includes,
        resource_copts = _CLANG_COPTS + contribution.copts,
        enable_modules = True,
        c_srcs = sorted(sources + contribution.srcs),
        public_hdrs = public_hdrs,
        private_hdrs = sorted(private_headers.get(name, []) + contribution.private_hdrs),
        explicit_map = explicit,
        map_in_include = in_include,
    )

def _umbrella_in_public(target):
    """The model's `module_map.umbrella` (relative to the target `path`) relative to the public headers."""
    umbrella = target.get("module_map", {}).get("umbrella")
    if not umbrella:
        return None
    umbrella = swiftpm_normalize_relative_path(umbrella).path
    public = swiftpm_normalize_relative_path(target.get("public_headers", "include")).path
    if public and umbrella.startswith(public + "/"):
        return umbrella[len(public) + 1:]
    return umbrella

def _generated_map(identity, name, adapted, files, umbrella):
    """The `(path, content)` of the module map generated for one clang target, or None."""
    if files.explicit_map != None:
        return None
    module = swiftpm_c99name(name)
    spec = swiftpm_clang_module_spec(adapted, module, files.dir, files.c_srcs, files.public_hdrs, None)
    if not spec.ok:
        fail("SwiftPM package {identity}: {detail}.".format(identity = repr(identity), detail = spec.detail))
    if spec.module_map == None:
        return None
    header = umbrella if umbrella else spec.umbrella_header
    return (spec.module_map, swiftpm_generated_modulemap_content(module, header, spec.include_dir, files.public_hdrs))

def swiftpm_model_package_build(identity, package, dep_repos, private_headers, resource_files = {}, binary_repos = {}, reached_targets = [], source_unused = False, version_checks = []):
    """The BUILD text and generated files of one model package.

    Args:
        identity: The package identity (its key in the model).
        package: The package's model entry.
        dep_repos: A dict of the identity of each package this one depends on to its repository name.
        private_headers: A dict of clang target name to the target's private headers, relative to the
            package root.
        resource_files: A dict of target name to what `swiftpm_list_resource_files` listed for it.
        binary_repos: A dict of the name of each reached binary target to its repository name.
        reached_targets: The names of the package's reached targets (read when `source_unused`).
        source_unused: True when every reached target is binary: the BUILD holds the aliases only.
        version_checks: Optional check labels attached to each source target.

    Returns:
        `struct(ok, error, text, files)`: `files` is a dict of package-relative path to content (the
        generated module maps); on a translation refusal, `ok` is False and `error` names it.
    """
    if source_unused:
        return struct(ok = True, error = "", text = swiftpm_binary_source_free_build(identity, package, reached_targets, binary_repos), files = {})
    traits = package["traits"]
    targets = package["targets"]
    unsupported = {}
    binary_blocks = []
    names = []
    adapted = {}
    files_by_target = {}
    generated = {}
    modes = []
    resource_blocks = []
    resource_loads = []
    bundles = {}
    for name in sorted(targets.keys()):
        target = targets[name]
        if target["kind"] == "binary":
            alias = swiftpm_binary_alias_block(identity, name, target, binary_repos.get(name, ""))
            binary_blocks.append(alias)
            continue
        reason = _unsupported(identity, name, target)
        if reason:
            unsupported[name] = reason
            continue
        contribution = swiftpm_resource_contribution(name, target["kind"], "", struct(bundle = "", embeds = [], entries = [], info = ""))
        if target.get("resources"):
            root = swiftpm_normalize_relative_path(target["path"]).path
            plan = swiftpm_resource_plan(package["name"], name, root, target["resources"], resource_files.get(name, {}), package.get("default_localization", ""))
            if not plan.ok:
                unsupported[name] = _who(identity, name) + " has " + plan.error
                continue
            if plan.bundle:
                bundle_key = plan.bundle.lower()
                if bundle_key in bundles:
                    return struct(
                        ok = False,
                        error = "{who} and target {other} both produce resource bundle {bundle}".format(
                            who = _who(identity, name),
                            other = repr(bundles[bundle_key]),
                            bundle = repr(plan.bundle),
                        ),
                        text = "",
                        files = {},
                    )
                bundles[bundle_key] = name
            contribution = swiftpm_resource_contribution(name, target["kind"], root, plan)
            generated.update(contribution.files)
            resource_blocks += contribution.blocks
            resource_loads += [text for text in contribution.loads if text not in resource_loads]
        names.append(name)
        adapted[name] = _adapt_target(name, target, traits)
        modes += _language_modes(target)
        files = _target_files(name, target, private_headers, contribution)
        files_by_target[name] = files
        if target["kind"] == "clang":
            made = _generated_map(identity, name, adapted[name], files, _umbrella_in_public(target))
            if made:
                generated[made[0]] = made[1]
    edges = {}
    for name in names:
        edges[name] = _edges(identity, adapted[name], dep_repos)
    products = [struct(kind = "library", name = product, targets = package["products"][product], line = 0) for product in sorted(package["products"].keys())]
    model = struct(
        tools_major = 5,
        tools_minor = 9,
        products = products,
        targets = [adapted[name] for name in names],
        pkg_deps = [],
        modes = modes,
    )
    emitted = swiftpm_emit_build(identity, model, names, edges, files_by_target, version_checks = version_checks)
    if not emitted.ok:
        return struct(ok = False, error = emitted.error, text = "", files = {})

    # The products come last in the emitted text, and a product alias names `<target>_lib`, so
    # an unsupported target needs a rule of that name too.
    blocks = [b.text for b in binary_blocks]
    needs_unsupported = bool(unsupported) or [b for b in binary_blocks if b.needs_unsupported]
    for name in sorted(unsupported.keys()):
        blocks.append("swiftpm_unsupported(\n    name = {name},\n    message = {message},\n    tags = [\"manual\"],\n    visibility = [\"//visibility:public\"],\n)".format(
            name = repr(name + "_lib"),
            message = repr(unsupported[name]),
        ))
    text = emitted.text
    if resource_blocks:
        text = "\n".join(resource_loads) + "\n" + text + "\n" + "\n\n".join(resource_blocks) + "\n"
    if blocks:
        text = text + "\n" + "\n\n".join(blocks) + "\n"
    if needs_unsupported:
        text = _UNSUPPORTED_LOAD + "\n" + text
    return struct(ok = True, error = "", text = text, files = generated)

def swiftpm_model_own_build(plugin, own, resource_files = {}, target_suffix = "", platform = "auto", package_dir = ""):
    """The BUILD text of a plugin's own resource bundles (schema 2, `plugins.<name>.own`).

    The plugin's code stays on the Apple (pods) model, so only what a target's resources add is built:
    for each target with resources, a `<target><suffix>_resources` rule that makes `<Package>_<Target>.bundle`
    (the privacy manifest goes inside it) and the `<target><suffix>_bundle` import that carries it into an app.
    A Clang target also gets the `SWIFTPM_MODULE_BUNDLE` accessor stock writes for it, as the
    `<target><suffix>_resource_accessor` library: stock compiles every source of the target with `-include` of
    the accessor's header, which imports Foundation, and some plugins rely on that (`sqflite_darwin`,
    #892). The spoke gives the plugin's library that `-include` (`flutter_pub_swiftpm_own.bzl`). A Swift
    target gets no `Bundle.module`: that is a source of the code, which this does not build.

    Args:
        plugin: The plugin's name (its key in the model), for messages.
        own: The plugin's `own` entry of the model.
        resource_files: A dict of target name to what `swiftpm_list_resource_files` listed for it.
        target_suffix: Optional suffix appended to generated Bazel target names
            (e.g., `"_macos"` so macOS and iOS own targets do not collide in one spoke).
        platform: Layout platform (`"auto"`, `"ios"`, or `"macos"`).
        package_dir: The directory of the plugin's `Package.swift`, relative to the spoke's root.

    Returns:
        `struct(ok, error, text, bundles, accessors, files)`: `bundles` is a dict of target name to the
        bundle's name; `accessors` a dict of the name of a Clang target with a bundle to
        `struct(label, header)`, the accessor library's label and the header's file name for `-include`;
        `files` the generated files (path relative to the spoke to content), for the spoke to write. On
        a refusal `ok` is False and `error` names it.
    """
    blocks = []
    loads = []
    bundles = {}
    seen_bundles = {}
    accessors = {}
    files = {}
    for name in sorted(own["targets"].keys()):
        target = own["targets"][name]
        if not target.get("resources"):
            continue
        root = swiftpm_normalize_relative_path(target["path"]).path
        plan = swiftpm_resource_plan(own["name"], name, root, target["resources"], resource_files.get(name, {}), own.get("default_localization", ""), package_dir)
        if not plan.ok:
            return _own_refusal("plugin {plugin}: target {name} has {error}".format(plugin = repr(plugin), name = repr(name), error = plan.error))
        if plan.embeds:
            return _own_refusal("plugin {plugin}: target {name} has an `embed_in_code` resource, which is code and stays on the Apple model: no bundle can hold it".format(plugin = repr(plugin), name = repr(name)))
        if plan.bundle:
            bundle_key = plan.bundle.lower()
            if bundle_key in seen_bundles:
                return _own_refusal("plugin {plugin}: targets {a} and {b} both produce resource bundle {bundle}".format(
                    plugin = repr(plugin),
                    a = repr(seen_bundles[bundle_key]),
                    b = repr(name),
                    bundle = repr(plan.bundle),
                ))
            seen_bundles[bundle_key] = name
            bundles[name] = plan.bundle
        contribution = swiftpm_resource_contribution(name, target["kind"], root, plan, target_suffix = target_suffix, platform = platform)
        blocks += contribution.blocks
        loads += [text for text in contribution.loads if text not in loads]
        if plan.compiled:
            for path, content in contribution.files.items():
                if path.endswith("_resource_bundle_Info.plist"):
                    files[path] = content
        if plan.bundle and target["kind"] == "clang":
            # Outside the plugin's source directories, so the plugin library's `glob` does not take it too.
            stem = name + target_suffix
            accessor = swiftpm_clang_accessor(stem, plan.bundle, ("_swiftpm_own" + target_suffix) + "/" + swiftpm_c99name(name))
            files.update(accessor.files)
            library = stem + "_resource_accessor"
            accessors[name] = struct(label = ":" + library, header = accessor.header)
            blocks.append("objc_library(\n    name = {name},\n    srcs = [{src}],\n    hdrs = [{hdr}],\n    includes = [{include}],\n    tags = [\"manual\"],\n)".format(
                name = repr(library),
                src = repr(accessor.src),
                hdr = repr(accessor.hdr),
                include = repr(accessor.hdr.rsplit("/", 1)[0]),
            ))
            if _OBJC_LIBRARY_LOAD not in loads:
                loads.append(_OBJC_LIBRARY_LOAD)
    text = "\n".join(loads) + "\n\n" + "\n\n".join(blocks) + "\n" if blocks else ""
    return struct(ok = True, error = "", text = text, bundles = bundles, accessors = accessors, files = files)

def _own_refusal(error):
    return struct(ok = False, error = error, text = "", bundles = {}, accessors = {}, files = {})
