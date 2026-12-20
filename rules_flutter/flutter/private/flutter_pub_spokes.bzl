"""Hub spoke attribute wiring and non-SCC spoke declaration helpers."""

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/pub/internal:pub_lock_package.bzl", "hook_repo_attrs")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/pub/internal:pub_plan.bzl", "own_dep_labels")
load("//flutter/private/swiftpm_model:validate.bzl", "check_model")
load(":flutter_pub_package.bzl", "flutter_pub_git_package", "flutter_pub_package", "flutter_pub_path_package")
load(":swiftpm_binary.bzl", "swiftpm_own_binary_repo_name")
load(":swiftpm_resolved.bzl", "pub_spoke_swiftpm_attrs")

visibility(["//flutter/..."])

def read_swiftpm_model_if_present(module_ctx, label):
    """Watches and decodes a `swiftpm_model.json` label, or returns None when absent or empty.

    Args:
      module_ctx: Module extension context providing `.path(...)`, `.watch(...)`, and `.read(...)`.
      label: Label of the `swiftpm_model.json` file to watch and read.

    Returns:
      Decoded JSON dict, or `None` when the file is missing or empty.
    """
    path = module_ctx.path(label)
    module_ctx.watch(path)
    text = module_ctx.read(path) if path.exists else ""
    return (json.decode(text) or None) if text.strip() else None

def _hub_swiftpm_own_from(module_ctx, model_label, checks_by_model = {}):
    """Extract `plugins.<name>.own` JSON specs from a single model label."""
    if not model_label:
        return {}
    model = read_swiftpm_model_if_present(module_ctx, model_label)
    if model == None:
        return {}

    # `_declare_swiftpm_model_repos` validates and emits unknown-key warnings once per pin.
    check_model(model, str(model_label), warn = False)
    version_check = checks_by_model.get(str(model_label), "")
    found = {}
    for name, plugin in model["plugins"].items():
        if "own" in plugin:
            own = plugin["own"]
            entry = {"own": own, "root": model["roots"]["flutter_pub:" + name]}
            binary_repos = {
                bt: swiftpm_own_binary_repo_name(bt, bt_entry["checksum"])
                for bt, bt_entry in own.get("binary_targets", {}).items()
                if "url" in bt_entry
            }
            if binary_repos:
                entry["binary_repos"] = binary_repos
            if version_check:
                entry["version_check"] = version_check
            found[name] = json.encode(entry)
    return found

def hub_swiftpm_own(module_ctx, pub_tag, checks_by_model = {}):
    """The hub's plugin to JSON of the plugin's `own` package and the directory it lies in, from its `swiftpm_model`.

    Args:
      module_ctx: Module extension context providing `.path(...)`, `.watch(...)`, and `.read(...)`.
      pub_tag: The `flutter.pub` tag.
      checks_by_model: Optional mapping from stringified `swiftpm_model` label to Swift version check JSON.

    Returns:
      Dict mapping plugin name to JSON-encoded `{"own": ..., "root": ..., ...}`.
    """
    return _hub_swiftpm_own_from(module_ctx, pub_tag.swiftpm_model, checks_by_model)

def hub_swiftpm_own_macos(module_ctx, pub_tag, checks_by_model = {}):
    """The hub's plugin to JSON of the plugin's `own` package from `swiftpm_model_macos`."""
    return _hub_swiftpm_own_from(module_ctx, getattr(pub_tag, "swiftpm_model_macos", None), checks_by_model)

def flutter_spoke_attrs(hub, name, graph, hook_settings, swiftpm_own = {}, swiftpm_own_macos = {}):
    """The attributes every Flutter package repository of the hub shares, plus its own native, cycle and hook ones.

    Args:
      hub: Collected `flutter.pub` hub struct.
      name: Package name string.
      graph: Planned hub dependency graph struct (`raw`, `kept`, `sccs`).
      hook_settings: Per-package hook settings dict.
      swiftpm_own: Mapping of plugin name to JSON-encoded `swiftpm_own` spec.
      swiftpm_own_macos: Mapping of plugin name to JSON-encoded `swiftpm_own_macos` spec.

    Returns:
      Dict of shared keyword arguments for a Flutter spoke repository rule.
    """
    pub_tag = hub.pub_tag
    swiftpm_attrs = pub_spoke_swiftpm_attrs(
        pub_tag,
        include_ios_native_deps = True,
        plugin_name = name,
        has_standalone_swiftpm_model = hub.has_standalone_swiftpm_model,
        apple_plugin_deps = hub.apple_plugin_deps,
        has_standalone_swiftpm_model_macos = getattr(hub, "has_standalone_swiftpm_model_macos", False),
    )
    win_libs = getattr(hub, "windows_plugin_link_libs", {})
    return dict(
        hub_name = hub.hub_name,
        cycle_deps = {dep: graph.sccs.members[dep] for dep in graph.raw[name] if dep in graph.sccs.members},
        hub_packages = "@%s//:pub_packages.json" % hub.hub_name,
        desktop_libraries = "@%s//:desktop_libraries.bzl" % hub.hub_name,
        plugin_defines = hub.apple_plugin_defines.get(name, []),
        windows_link_libs = win_libs.get(name, []),
        has_windows_link_libs = name in win_libs,
        overlay_roots = hub.overlay_roots,
        package_resolved = swiftpm_attrs.package_resolved,
        package_sha256 = swiftpm_attrs.package_sha256,
        ios_native_deps = swiftpm_attrs.ios_native_deps,
        plugin_native_deps = swiftpm_attrs.plugin_deps,
        has_swiftpm_model = swiftpm_attrs.has_swiftpm_model,
        has_swiftpm_model_macos = swiftpm_attrs.has_swiftpm_model_macos,
        swiftpm_own = swiftpm_own.get(name, ""),
        swiftpm_own_macos = swiftpm_own_macos.get(name, ""),
        pubspec_lock = pub_tag.lock,
        **hook_repo_attrs(hook_settings.get(name))
    )

def emit_hub_package_spokes(
        hub,
        plans,
        graph,
        labels,
        hook_settings,
        swiftpm_own,
        hosted_rule = flutter_pub_package,
        git_rule = flutter_pub_git_package,
        path_rule = flutter_pub_path_package,
        swiftpm_own_macos = {}):
    """Declares hosted, git, and path non-SCC spoke repositories for one `flutter.pub` hub.

    Args:
      hub: Collected `flutter.pub` hub struct.
      plans: Archive plan dict keyed by hosted package name.
      graph: Planned hub dependency graph struct (`raw`, `kept`, `sccs`).
      labels: Map of package name to `@<hub>//:<pkg>` label.
      hook_settings: Per-package hook settings dict.
      swiftpm_own: Mapping of plugin name to JSON-encoded `swiftpm_own` spec.
      hosted_rule: Repository rule callable for hosted packages.
      git_rule: Repository rule callable for git packages.
      path_rule: Repository rule callable for path packages.
      swiftpm_own_macos: Mapping of plugin name to JSON-encoded `swiftpm_own_macos` spec.
    """
    hub_name = hub.hub_name

    for name in sorted(hub.hosted.keys()):
        pkg = hub.hosted[name]
        if name not in graph.sccs.members:
            hosted_rule(
                name = hub_name + "__" + name,
                package_name = name,
                version = pkg.version,
                sha256 = pkg.sha256,
                url = plans[name]["archive_url"],
                planned_deps = graph.raw[name],
                deps = own_dep_labels(name, graph.kept[name], labels),
                **flutter_spoke_attrs(hub, name, graph, hook_settings, swiftpm_own, swiftpm_own_macos)
            )

    for name in sorted(hub.git.keys()):
        pkg = hub.git[name]
        git_attrs = dict(url = pkg.url, resolved_ref = pkg.resolved_ref, git_path = pkg.path)
        if name not in graph.sccs.members:
            git_rule(
                name = hub_name + "__" + name,
                package_name = name,
                version = pkg.version,
                planned_deps = graph.raw[name],
                deps = own_dep_labels(name, graph.kept[name], labels),
                **dict(git_attrs, **flutter_spoke_attrs(hub, name, graph, hook_settings, swiftpm_own, swiftpm_own_macos))
            )

    for name in sorted(hub.path_pkgs.keys()):
        path_info = hub.path_pkgs[name]
        if name not in graph.sccs.members:
            path_rule(
                name = hub_name + "__" + name,
                package_name = name,
                path = path_info.path,
                version = path_info.version,
                planned_deps = graph.raw[name],
                deps = own_dep_labels(name, graph.kept[name], labels),
                **flutter_spoke_attrs(hub, name, graph, hook_settings, swiftpm_own, swiftpm_own_macos)
            )
