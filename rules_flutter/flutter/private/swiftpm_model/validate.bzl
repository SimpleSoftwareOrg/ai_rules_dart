"""Reads `swiftpm_model.json`: the schema, and what a model must hold to be read by a build.

Pure Starlark, no repository rule. Every function returns the problems it found as a list of
messages, so that a test can look at them; `check_model` fails with all of them at once. A message
names the model file, the key that is wrong and the fix.

Schema 2 is frozen for all 1.x releases: additive optional keys are ignored with a concise warning
so a 1.0 pin loads cleanly in every 1.x release and newer 1.x pins degrade gracefully on older 1.x
readers.

The model is checked in one pass over its packages and targets, with the index of what exists built
once, so the cost is linear in the size of the model.
"""

visibility(["//flutter/...", "//tests/swiftpm_model/..."])

SCHEMA = 2

# The kinds of a target, as `swift package describe` calls the module types.
TARGET_KINDS = ["clang", "swift", "binary"]

_TOOLS = ["c", "cxx", "swift", "linker"]
_SETTING_KINDS = {
    # kind: the key that holds its value (`define` may also have a `value`; `unsafe_flags` is a list)
    "define": "name",
    "header_search_path": "path",
    "unsafe_flags": "flags",
    "linked_framework": "name",
    "linked_library": "name",
    "enable_upcoming_feature": "name",
    "swift_language_mode": "name",
}
_RESOURCE_RULES = ["process", "copy", "embed_in_code"]
_PIN_FIX = "Pin again: `bazel run //:swiftpm_pin`."

_TOP_KEYS = {
    "schema": True,
    "toolchain": True,
    "inputs": True,
    "roots": True,
    "packages": True,
    "plugins": True,
    "extra_products": True,
    "sdk_aliases": True,
    "overlap_unchecked": True,
}
_TOOLCHAIN_KEYS = {"swift": True, "manifest_choice": True}
_INPUTS_KEYS = {"Package.resolved": True, "manifests": True, "host_inputs": True}
_HOST_INPUTS_KEYS = {"env": True, "files": True}
_PACKAGE_KEYS = {"name": True, "default_localization": True, "source": True, "traits": True, "products": True, "targets": True}
_OWN_PACKAGE_KEYS = {"name": True, "default_localization": True, "traits": True, "products": True, "targets": True, "binary_targets": True}
_OWN_BINARY_TARGET_KEYS = {"url": True, "checksum": True, "path": True}
_SOURCE_KEYS = {"url": True, "version": True, "revision": True, "archive": True, "sha256": True}
_BINARY_TARGET_KEYS = {"kind": True, "url": True, "checksum": True}
_SWIFT_TARGET_KEYS = {"kind": True, "c99name": True, "path": True, "sources": True, "settings": True, "deps": True, "resources": True}
_CLANG_TARGET_KEYS = {
    "kind": True,
    "c99name": True,
    "path": True,
    "sources": True,
    "public_headers": True,
    "public_header_files": True,
    "module_map": True,
    "settings": True,
    "deps": True,
    "resources": True,
}
_MODULE_MAP_KEYS = {"path": True, "umbrella": True}
_RESOURCE_KEYS = {"path": True, "rule": True, "localization": True}
_WHEN_KEYS = {"platforms": True, "traits": True}
_PLUGIN_KEYS = {"products": True, "version": True, "own": True}
_PLUGIN_PRODUCT_KEYS = {"package": True, "name": True}

def _problem(file, key, message):
    return "%s: %s: %s %s" % (file, key, message, _PIN_FIX)

def _record_unknown(warnings, obj, known, path, shape_path):
    """Records keys in `obj` not in `known`, grouped by `(shape_path, key)` to avoid warning spam."""
    extra = [key for key in obj if key not in known]
    if not extra:
        return
    for key in sorted(extra):
        sig = "%s.%s" % (shape_path, key) if shape_path else key
        exact = "%s.%s" % (path, key) if path else key
        if sig not in warnings:
            warnings[sig] = [exact, 1]
        else:
            warnings[sig][1] += 1

def _need(problems, file, owner, obj, key, want):
    """Returns `obj[key]` when it is there and of type `want`; else records a problem and returns None."""
    path = "%s.%s" % (owner, key) if owner else key
    if key not in obj:
        problems.append(_problem(file, path, "missing field (a %s)." % want))
        return None
    value = obj[key]
    if type(value) != want:
        problems.append(_problem(file, path, "must be a %s, it is a %s." % (want, type(value))))
        return None
    return value

def _check_condition(problems, warnings, file, path, shape_path, obj):
    when = obj.get("when")
    if when == None:
        return
    if type(when) != "dict":
        problems.append(_problem(file, path + ".when", "must be a dict with `platforms` and/or `traits`."))
        return
    _record_unknown(warnings, when, _WHEN_KEYS, path + ".when", shape_path + ".when")
    for key in ("platforms", "traits"):
        if key not in when:
            continue
        value = when[key]
        if type(value) != "list" or not value or [v for v in value if type(v) != "string"]:
            problems.append(_problem(file, "%s.when.%s" % (path, key), "a condition is `platforms` and/or `traits`, each a non-empty list of strings."))

def _check_setting(problems, warnings, file, path, shape_path, setting):
    if type(setting) != "dict":
        problems.append(_problem(file, path, "must be a dict."))
        return
    tool = setting.get("tool")
    if tool not in _TOOLS:
        problems.append(_problem(file, path + ".tool", "unknown tool %r (one of %s)." % (tool, ", ".join(_TOOLS))))
    kind = setting.get("kind")
    value_key = _SETTING_KINDS.get(kind) if type(kind) == "string" else None
    if value_key == None:
        problems.append(_problem(file, path + ".kind", "unknown setting kind %r (one of %s)." % (kind, ", ".join(_SETTING_KINDS.keys()))))
        return
    want = "list" if value_key == "flags" else "string"
    if type(setting.get(value_key)) != want:
        problems.append(_problem(file, "%s.%s" % (path, value_key), "missing field (a %s) for a `%s` setting." % (want, kind)))
    if "value" in setting and (kind != "define" or type(setting["value"]) != "string"):
        problems.append(_problem(file, path + ".value", "only a `define` has a `value`, a string."))
    known = {"tool": True, "kind": True, "when": True, "value": True, value_key: True}
    _record_unknown(warnings, setting, known, path, shape_path)
    _check_condition(problems, warnings, file, path, shape_path, setting)

def _check_target(problems, warnings, file, path, shape_path, target, packages, own):
    """One target. `packages` is the index of every package's products; `own` the package's target names."""
    if type(target) != "dict":
        problems.append(_problem(file, path, "must be a dict."))
        return
    kind = target.get("kind")
    if "kind" not in target:
        problems.append(_problem(file, path + ".kind", "missing field (one of %s)." % ", ".join(TARGET_KINDS)))
        return
    if kind not in TARGET_KINDS:
        problems.append(_problem(file, path + ".kind", "unknown target kind %r (one of %s)." % (kind, ", ".join(TARGET_KINDS))))
        return
    if kind == "binary":
        _record_unknown(warnings, target, _BINARY_TARGET_KEYS, path, shape_path)
        _need(problems, file, path, target, "url", "string")
        _need(problems, file, path, target, "checksum", "string")
        return
    _record_unknown(warnings, target, _CLANG_TARGET_KEYS if kind == "clang" else _SWIFT_TARGET_KEYS, path, shape_path)
    _need(problems, file, path, target, "c99name", "string")
    _need(problems, file, path, target, "path", "string")
    _need(problems, file, path, target, "sources", "list")
    if kind == "clang":
        _need(problems, file, path, target, "public_headers", "string")
        _need(problems, file, path, target, "public_header_files", "list")
        module_map = target.get("module_map")
        if module_map != None:
            has_path = type(module_map) == "dict" and "path" in module_map
            has_umbrella = type(module_map) == "dict" and "umbrella" in module_map
            if type(module_map) != "dict" or (has_path == has_umbrella) or type(module_map["path" if has_path else "umbrella"]) != "string":
                problems.append(_problem(file, path + ".module_map", "is the module map file (`{\"path\": ...}`) or the umbrella header one is generated for (`{\"umbrella\": ...}`); leave it out to generate it from the public headers."))
            else:
                _record_unknown(warnings, module_map, _MODULE_MAP_KEYS, path + ".module_map", shape_path + ".module_map")
    settings = _need(problems, file, path, target, "settings", "list")
    for i, setting in enumerate(settings or []):
        _check_setting(problems, warnings, file, "%s.settings[%d]" % (path, i), shape_path + ".settings[]", setting)
    deps = _need(problems, file, path, target, "deps", "list")
    for i, dep in enumerate(deps or []):
        dep_path = "%s.deps[%d]" % (path, i)
        dep_shape = shape_path + ".deps[]"
        if type(dep) != "dict":
            problems.append(_problem(file, dep_path, "must be a dict."))
        elif "target" in dep:
            target_name = dep["target"]
            if type(target_name) != "string" or target_name not in own:
                problems.append(_problem(file, dep_path + ".target", "names target %r, which the package does not have." % (target_name,)))
            _record_unknown(warnings, dep, {"target": True, "when": True}, dep_path, dep_shape)
        elif "product" in dep:
            pkg_name = dep.get("package")
            prod_name = dep["product"]
            products = packages.get(pkg_name) if type(pkg_name) == "string" else None
            if products == None:
                problems.append(_problem(file, dep_path + ".package", "names package %r, which the model does not have." % (pkg_name,)))
            elif type(prod_name) != "string" or prod_name not in products:
                known = ", ".join(sorted(products.keys())) or "(none)"
                problems.append(_problem(file, dep_path + ".product", "package %r has no product %r (known products: %s)." % (pkg_name, prod_name, known)))
            _record_unknown(warnings, dep, {"product": True, "package": True, "when": True}, dep_path, dep_shape)
        else:
            problems.append(_problem(file, dep_path, "a dependency is a `target`, or a `product` and its `package`."))
        if type(dep) == "dict":
            _check_condition(problems, warnings, file, dep_path, dep_shape, dep)
    resources = _need(problems, file, path, target, "resources", "list")
    for i, resource in enumerate(resources or []):
        res_path = "%s.resources[%d]" % (path, i)
        if type(resource) != "dict" or type(resource.get("path")) != "string":
            problems.append(_problem(file, res_path + ".path", "missing field (a string)."))
        elif resource.get("rule") not in _RESOURCE_RULES:
            problems.append(_problem(file, res_path + ".rule", "unknown rule %r (one of %s)." % (resource.get("rule"), ", ".join(_RESOURCE_RULES))))
        elif "localization" in resource and type(resource["localization"]) != "string":
            problems.append(_problem(file, res_path + ".localization", "must be a string."))
        if type(resource) == "dict":
            _record_unknown(warnings, resource, _RESOURCE_KEYS, res_path, shape_path + ".resources[]")

def _check_own_binary_targets(problems, warnings, file, path, shape_path, binary_targets):
    """Checks an optional `plugins.<name>.own.binary_targets` dict."""
    if type(binary_targets) != "dict":
        problems.append(_problem(file, path, "must be a dict, it is a %s." % type(binary_targets)))
        return
    for name in sorted(binary_targets.keys()):
        bt = binary_targets[name]
        bt_path = "%s.%s" % (path, name)
        bt_shape = shape_path + ".*"
        if type(bt) != "dict":
            problems.append(_problem(file, bt_path, "must be a dict."))
            continue
        _record_unknown(warnings, bt, _OWN_BINARY_TARGET_KEYS, bt_path, bt_shape)
        has_url = "url" in bt
        has_path = "path" in bt
        if has_url and has_path:
            problems.append(_problem(file, bt_path, "cannot set both `url` and `path`."))
        elif has_url:
            _need(problems, file, bt_path, bt, "url", "string")
            _need(problems, file, bt_path, bt, "checksum", "string")
        elif has_path:
            _need(problems, file, bt_path, bt, "path", "string")
        else:
            problems.append(_problem(file, bt_path, "must set `url` and `checksum`, or `path`."))

def _check_package(problems, warnings, file, path, shape_path, package, index, has_source):
    """One package: a model package, or (`has_source` False) a plugin's `own` package, which has no archive."""
    if type(package) != "dict":
        problems.append(_problem(file, path, "must be a dict."))
        return
    _record_unknown(warnings, package, _PACKAGE_KEYS if has_source else _OWN_PACKAGE_KEYS, path, shape_path)
    if has_source:
        source = _need(problems, file, path, package, "source", "dict")
        if source != None:
            _record_unknown(warnings, source, _SOURCE_KEYS, path + ".source", shape_path + ".source")
            for key in ["url", "version", "revision", "archive", "sha256"]:
                _need(problems, file, path + ".source", source, key, "string")
    elif "binary_targets" in package:
        _check_own_binary_targets(problems, warnings, file, path + ".binary_targets", shape_path + ".binary_targets", package["binary_targets"])
    _need(problems, file, path, package, "name", "string")
    if "default_localization" in package and type(package["default_localization"]) != "string":
        problems.append(_problem(file, path + ".default_localization", "must be a string."))
    traits = _need(problems, file, path, package, "traits", "list")
    for i, trait in enumerate(traits or []):
        if type(trait) != "string":
            problems.append(_problem(file, "%s.traits[%d]" % (path, i), "must be a string."))
    products = _need(problems, file, path, package, "products", "dict")
    targets = _need(problems, file, path, package, "targets", "dict")
    for product, members in (products or {}).items():
        if type(members) != "list":
            problems.append(_problem(file, "%s.products.%s" % (path, product), "must be a list of target names."))
            continue
        for member in members:
            if type(member) != "string" or member not in (targets or {}):
                problems.append(_problem(file, "%s.products.%s" % (path, product), "names target %r, which the package does not have." % (member,)))
    for target_name in sorted((targets or {}).keys()):
        _check_target(problems, warnings, file, "%s.targets.%s" % (path, target_name), shape_path + ".targets.*", targets[target_name], index, targets)

def _check_packages(problems, warnings, file, packages):
    # The index of what every package offers, built once: a dependency on a product is a lookup.
    index = {}
    for name, package in packages.items():
        if type(package) == "dict" and type(package.get("products")) == "dict":
            index[name] = package["products"]
    for name in sorted(packages.keys()):
        _check_package(problems, warnings, file, "packages.%s" % name, "packages.*", packages[name], index, True)
    return index

def _check_absolute(problems, file, model):
    """Fails any key or value that starts with `/`: the model is built from named roots."""
    stack = [("", model)]

    # Starlark has no recursion and no `while`; every node is pushed once, so the bound is never met.
    for _ in range(1 << 30):
        if not stack:
            break
        path, node = stack.pop()
        if type(node) == "string":
            if node.startswith("/"):
                problems.append(_problem(file, path, "the value %r is an absolute path; every path is relative to a named root." % node))
        elif type(node) == "dict":
            for key, value in node.items():
                child = "%s.%s" % (path, key) if path else key
                if key.startswith("/"):
                    problems.append(_problem(file, child, "the key %r is an absolute path; every path is relative to a named root." % key))
                stack.append((child, value))
        elif type(node) == "list":
            for i, value in enumerate(node):
                stack.append(("%s[%d]" % (path, i), value))

def inspect_model(model, file = "swiftpm_model.json"):
    """Checks a decoded `swiftpm_model.json` against schema 2 and collects unknown-key warnings.

    Args:
        model: The decoded file.
        file: The file's name or label, for messages.

    Returns:
        `struct(problems, warnings)`: `problems` is the list of schema error messages (empty when
        valid), and `warnings` is a deduplicated list of unknown optional key locations.
    """
    problems = []
    warnings = {}
    if type(model) != "dict":
        return struct(problems = [_problem(file, "(the file)", "must hold a JSON object.")], warnings = [])
    if "schema" not in model:
        return struct(problems = [_problem(file, "schema", "missing field (the schema version, %d)." % SCHEMA)], warnings = [])
    if type(model["schema"]) == "int" and model["schema"] < SCHEMA:
        return struct(problems = [_problem(file, "schema", "schema %d has no plugin own targets (this rules_flutter reads schema %d): re-pin the model with the pin command." % (model["schema"], SCHEMA))], warnings = [])
    if model["schema"] != SCHEMA:
        return struct(problems = [_problem(file, "schema", "unknown schema version %r: this rules_flutter reads schema %d." % (model["schema"], SCHEMA))], warnings = [])

    _record_unknown(warnings, model, _TOP_KEYS, "", "")
    toolchain = _need(problems, file, "", model, "toolchain", "dict")
    if toolchain != None:
        _record_unknown(warnings, toolchain, _TOOLCHAIN_KEYS, "toolchain", "toolchain")
        _need(problems, file, "toolchain", toolchain, "swift", "string")
        _need(problems, file, "toolchain", toolchain, "manifest_choice", "dict")
    inputs = _need(problems, file, "", model, "inputs", "dict")
    if inputs != None:
        _record_unknown(warnings, inputs, _INPUTS_KEYS, "inputs", "inputs")
        _need(problems, file, "inputs", inputs, "Package.resolved", "string")
        _need(problems, file, "inputs", inputs, "manifests", "dict")
        host = _need(problems, file, "inputs", inputs, "host_inputs", "dict")
        if host != None:
            _record_unknown(warnings, host, _HOST_INPUTS_KEYS, "inputs.host_inputs", "inputs.host_inputs")
            _need(problems, file, "inputs.host_inputs", host, "env", "list")
            _need(problems, file, "inputs.host_inputs", host, "files", "dict")
    _need(problems, file, "", model, "roots", "dict")
    packages = _need(problems, file, "", model, "packages", "dict")
    index = _check_packages(problems, warnings, file, packages) if packages != None else {}
    plugins = _need(problems, file, "", model, "plugins", "dict")
    for name in sorted((plugins or {}).keys()):
        plugin = plugins[name]
        if type(plugin) == "dict":
            _record_unknown(warnings, plugin, _PLUGIN_KEYS, "plugins." + name, "plugins.*")
        products = _need(problems, file, "plugins." + name, plugin, "products", "list") if type(plugin) == "dict" else None
        for i, ref in enumerate(products or []):
            where = "plugins.%s.products[%d]" % (name, i)
            pkg_name = ref.get("package") if type(ref) == "dict" else ref
            if type(ref) != "dict" or type(pkg_name) != "string" or pkg_name not in index:
                problems.append(_problem(file, where + ".package", "names package %r, which the model does not have." % (pkg_name,)))
            elif type(ref.get("name")) != "string" or ref.get("name") not in index[pkg_name]:
                known = ", ".join(sorted(index[pkg_name].keys())) or "(none)"
                problems.append(_problem(file, where + ".name", "package %r has no product %r (known products: %s)." % (pkg_name, ref.get("name"), known)))
            if type(ref) == "dict":
                _record_unknown(warnings, ref, _PLUGIN_PRODUCT_KEYS, where, "plugins.*.products[]")
        if type(plugin) == "dict" and "version" in plugin and type(plugin["version"]) != "string":
            problems.append(_problem(file, "plugins.%s.version" % name, "must be a string, it is a %s." % type(plugin["version"])))
        if type(plugin) == "dict" and "own" in plugin:
            _check_package(problems, warnings, file, "plugins.%s.own" % name, "plugins.*.own", plugin["own"], index, False)
    if "extra_products" in model:
        extra_products = model["extra_products"]
        if type(extra_products) != "dict":
            problems.append(_problem(file, "extra_products", "must be a dict, it is a %s." % type(extra_products)))
        else:
            for pkg_id in sorted(extra_products.keys()):
                where = "extra_products." + pkg_id
                prods = extra_products[pkg_id]
                if packages != None and pkg_id not in index:
                    problems.append(_problem(file, where, "names package %r, which the model does not have." % pkg_id))
                if type(prods) != "list" or [p for p in prods if type(p) != "string" or not p]:
                    problems.append(_problem(file, where, "must be a list of product names."))
                elif packages != None and pkg_id in index:
                    known_map = index[pkg_id]
                    for prod in prods:
                        if prod not in known_map:
                            known = ", ".join(sorted(known_map.keys())) or "(none)"
                            problems.append(_problem(file, where, "package %r has no product %r (known products: %s)." % (pkg_id, prod, known)))
    aliases = _need(problems, file, "", model, "sdk_aliases", "dict")
    for package, pods in (aliases or {}).items():
        if packages != None and package not in packages:
            problems.append(_problem(file, "sdk_aliases." + package, "names package %r, which the model does not have." % package))
        if type(pods) != "list" or [p for p in pods if type(p) != "string"]:
            problems.append(_problem(file, "sdk_aliases." + package, "must be a list of pod names."))
    unchecked = _need(problems, file, "", model, "overlap_unchecked", "list")
    for i, pod in enumerate(unchecked or []):
        if type(pod) != "string":
            problems.append(_problem(file, "overlap_unchecked[%d]" % i, "must be a pod name."))
    _check_absolute(problems, file, model)

    formatted_warnings = []
    for sig in sorted(warnings.keys()):
        exact, count = warnings[sig]
        formatted_warnings.append(exact if count == 1 else "%s (and %d more)" % (exact, count - 1))
    return struct(problems = problems, warnings = formatted_warnings)

def validate_model(model, file = "swiftpm_model.json"):
    """Checks a decoded `swiftpm_model.json` against schema 2.

    Args:
        model: The decoded file.
        file: The file's name or label, for messages.

    Returns:
        A list of messages, empty when the model is valid. Each names `file`, the key and the fix.
    """
    return inspect_model(model, file).problems

def model_warnings(model, file = "swiftpm_model.json"):
    """Returns concise locations for unknown optional keys in a decoded `swiftpm_model.json`.

    Args:
        model: The decoded file.
        file: The file's name or label, for messages.

    Returns:
        A list of deduplicated unknown key locations, empty when none are unknown.
    """
    return inspect_model(model, file).warnings

def check_model(model, file = "swiftpm_model.json", warn = True):
    """Fails, naming every problem, when the model is not valid schema 2.

    Args:
        model: The decoded file.
        file: The file's name or label, for messages.
        warn: Whether to print a single concise warning when unknown optional keys are present.
    """
    result = inspect_model(model, file)
    if result.problems:
        fail("swiftpm_model: %d problem(s):\n%s" % (len(result.problems), "\n".join(result.problems)))
    if warn and result.warnings:
        # buildifier: disable=print
        print("WARNING: %s: ignoring unknown key(s): %s" % (file, ", ".join(result.warnings)))

def locked_plugin_versions(lock_packages):
    """What `plugins.<name>.version` is compared with: the version of each package a `pubspec.lock` pins.

    A `hosted` package has its locked `version`; a `git` package its `resolved-ref` (the version of a git
    package does not change when its code does). A `path` or `sdk` package, or a git package without a
    `resolved-ref`, has none: the build cannot tell whether it changed, and `--check` does.

    Args:
        lock_packages: The lock's packages by name, as `lock_packages` of rules_dart returns them.

    Returns:
        A dict from package name to its locked version string, without the packages that have none.
    """
    versions = {}
    for name, entry in lock_packages.items():
        source = entry.get("source")
        description = entry.get("description")
        if source == "hosted" and type(entry.get("version")) == "string":
            versions[name] = entry["version"]
        elif source == "git" and type(description) == "dict" and type(description.get("resolved-ref")) == "string":
            versions[name] = description["resolved-ref"]
    return versions

def plugin_version_problems(model, locked, file = "swiftpm_model.json"):
    """Compares the version each plugin was pinned with against the version the lock has now.

    A plugin with no `version` in the model (a `path` plugin, or a model pinned before the field), a
    plugin the lock does not hold, and a lock package without a version are not compared.

    Args:
        model: The decoded file.
        locked: `locked_plugin_versions` of the app's `pubspec.lock`.
        file: The model's name or label, for messages.

    Returns:
        One message per plugin that differs, in the model's order: the plugin, both versions and the fix.
    """
    problems = []
    plugins = model.get("plugins") if type(model) == "dict" else None
    for name, plugin in (plugins or {}).items():
        pinned = plugin.get("version") if type(plugin) == "dict" else None
        if type(pinned) != "string" or name not in locked or locked[name] == pinned:
            continue
        problems.append("%s was pinned with %s %s, pubspec.lock has %s. Run: bazel run //:swiftpm_pin" % (file, name, pinned, locked[name]))
    return problems
