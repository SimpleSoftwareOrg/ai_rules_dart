"""`Package.resolved` reading and pin classification for SwiftPM spokes.

Only versions 2 and 3 (`{"pins": [...], "version": N}`) are supported;
version 1 (`object.pins`) fails naming the file. Starlark's `json.decode`
reports no file on malformed input, so a bounded tokenizer and checker run
first and fail naming the resolved label. Pin classification is pure, so
Starlark unit tests drive every pinned/unpinned shape without fetching.
"""

visibility(["//flutter/..."])

def is_swiftpm_identity(text):
    """Whether `text` is a usable SwiftPM package identity.

    Args:
        text: The candidate identity.

    Returns:
        True for non-empty lowercase letters, digits, `.`, `_` and `-`.
    """
    if not text:
        return False
    for i in range(len(text)):
        char = text[i]
        if not (("a" <= char and char <= "z") or ("0" <= char and char <= "9") or char == "." or char == "_" or char == "-"):
            return False
    return True

def is_swiftpm_sha256(text):
    """Whether `text` is a pinned SHA-256 hex digest.

    Args:
        text: The candidate digest.

    Returns:
        True for exactly 64 lowercase hex characters.
    """
    if len(text) != 64:
        return False
    for i in range(len(text)):
        char = text[i]
        if not (("0" <= char and char <= "9") or ("a" <= char and char <= "f")):
            return False
    return True

def is_swiftpm_revision(text):
    """Whether `text` is a usable commit revision.

    Args:
        text: The candidate `state.revision`.

    Returns:
        True for exactly 40 hex characters of either case.
    """
    if len(text) != 40:
        return False
    for i in range(len(text)):
        char = text[i]
        if not (("0" <= char and char <= "9") or ("a" <= char and char <= "f") or ("A" <= char and char <= "F")):
            return False
    return True

def swiftpm_spoke_name(hub_name, identity):
    """The spoke repository name for one SwiftPM pin.

    Args:
        hub_name: The `flutter.pub` hub name.
        identity: The SwiftPM package identity.

    Returns:
        The spoke repository name, formatted as `<hub>__swiftpm-<identity>`.
    """
    return hub_name + "__swiftpm-" + identity

def _swiftpm_bad_location():
    """The `swiftpm_github_parts` failure for a non-GitHub location.

    Returns:
        The failure struct with reason `"location"`.
    """
    return struct(ok = False, owner = "", repo = "", reason = "location")

def _swiftpm_https_parts(rest):
    """Split the host-and-path remainder of an `https://` location.

    Args:
        rest: The location past the `https://` scheme.

    Returns:
        `struct(ok, owner, repo, reason)`.
    """
    slash = rest.find("/")
    if slash < 0:
        return _swiftpm_bad_location()
    if rest[:slash].lower() != "github.com":
        return _swiftpm_bad_location()
    path = rest[slash + 1:]
    first = path.find("/")
    if first < 0 or path.find("/", first + 1) >= 0:
        return _swiftpm_bad_location()
    owner = path[:first]
    repo = path[first + 1:]
    if repo.endswith(".git"):
        repo = repo[:len(repo) - 4]
    if not owner or not repo:
        return _swiftpm_bad_location()
    return struct(ok = True, owner = owner, repo = repo, reason = "")

def _swiftpm_scp_parts(rest):
    """Split the remainder of a `git@` scp-like location.

    Args:
        rest: The location past the `git@` prefix.

    Returns:
        `struct(ok, owner, repo, reason)`: reason `"ssh"` marks a
        `git@github.com` location without the `.git` suffix.
    """
    colon = rest.find(":")
    if colon < 0:
        return _swiftpm_bad_location()
    if rest[:colon].lower() != "github.com":
        return _swiftpm_bad_location()
    path = rest[colon + 1:]
    if not path.endswith(".git"):
        return struct(ok = False, owner = "", repo = "", reason = "ssh")
    path = path[:len(path) - 4]
    first = path.find("/")
    if first < 0 or path.find("/", first + 1) >= 0:
        return _swiftpm_bad_location()
    owner = path[:first]
    repo = path[first + 1:]
    if not owner or not repo:
        return _swiftpm_bad_location()
    return struct(ok = True, owner = owner, repo = repo, reason = "")

def swiftpm_github_parts(location):
    """Split a pin location into a GitHub owner/repo.

    Accepts `https://github.com/<owner>/<repo>[.git]` (any host letter
    case) and `git@github.com:<owner>/<repo>.git`. Anything else —
    another host, another scheme, a `git@` location without the `.git`
    suffix — is not a fetchable GitHub repository.

    Args:
        location: The pin's `location` string.

    Returns:
        `struct(ok, owner, repo, reason)`: `reason` is "" when ok, else
        `"ssh"` (a `git@github.com` location without `.git`) or
        `"location"` (not a GitHub repository location at all).
    """
    if location[:8].lower() == "https://":
        return _swiftpm_https_parts(location[len("https://"):])
    if location.startswith("git@"):
        return _swiftpm_scp_parts(location[len("git@"):])
    return _swiftpm_bad_location()

# No JSON text decodes to a tuple.
_NOT_JSON_MARK = ("not JSON",)

def _swiftpm_decode_json(text, label):
    """Decode JSON, or say which file is not JSON (a plain `json.decode` fails without naming it).

    Args:
        text: The file content.
        label: The file label, for messages.

    Returns:
        `struct(error, data)`: `error` is "" when the text decodes.
    """
    data = json.decode(text, default = _NOT_JSON_MARK)
    if data == _NOT_JSON_MARK:
        return struct(error = "Cannot parse {label} as JSON.".format(label = label), data = None)
    return struct(error = "", data = data)

def read_swiftpm_pins(content, label):
    """Read the pins out of a `Package.resolved` file.

    Args:
        content: The file content.
        label: The resolved label, for messages.

    Returns:
        `struct(ok, error, pins)`: `pins` lists `struct(identity, kind,
        location, revision)`. A pin that is not pinned keeps its (possibly
        empty) kind, location and revision: every pin gets a repository, and
        the spoke fetch refuses it before any download.
    """
    decoded = _swiftpm_decode_json(content, label)
    if decoded.error:
        return struct(ok = False, error = decoded.error, pins = [])
    data = decoded.data
    if type(data) != "dict":
        return struct(ok = False, error = "{label} must hold a JSON object.".format(label = label), pins = [])
    version = data.get("version", 0)
    if version == 1 or "object" in data:
        return struct(ok = False, error = "{label} is a version 1 `Package.resolved` (`object.pins`): re-resolve it with Xcode to version 2 or 3.".format(label = label), pins = [])
    if version != 2 and version != 3:
        return struct(ok = False, error = "{label} has an unsupported version ({version}): only versions 2 and 3 parse.".format(label = label, version = repr(version)), pins = [])
    raw_pins = data.get("pins", None)
    if type(raw_pins) != "list":
        return struct(ok = False, error = "{label} has no top-level `pins` array.".format(label = label), pins = [])
    pins = []
    for raw in raw_pins:
        if type(raw) != "dict":
            return struct(ok = False, error = "{label} holds a pin that is not an object.".format(label = label), pins = [])
        identity = raw.get("identity", "")
        kind = raw.get("kind", "")
        location = raw.get("location", "")
        state = raw.get("state", None)
        revision = state.get("revision", "") if type(state) == "dict" else ""
        if type(identity) != "string" or not is_swiftpm_identity(identity):
            return struct(ok = False, error = "{label} holds a pin with an unusable identity ({identity}): identities are lowercase letters, digits, `.`, `_` and `-`.".format(label = label, identity = repr(identity)), pins = [])

        # A pin that is not pinned (wrong kind, non-GitHub location, missing
        # or malformed revision, missing sha256) still gets its repository:
        # the spoke fetch fails before any download, naming the fix. Only the
        # identity must parse here — without it no spoke can be named.
        if type(kind) != "string":
            kind = ""
        if type(location) != "string":
            location = ""
        if type(revision) != "string":
            revision = ""
        pins.append(struct(identity = identity, kind = kind, location = location, revision = revision))
    return struct(ok = True, error = "", pins = pins)

def _swiftpm_sha256_failure(error):
    """The `read_swiftpm_checksums` failure result."""
    return struct(ok = False, error = error, sha256_by_identity = {})

def read_swiftpm_checksums(content, label):
    """Read the hub's SwiftPM checksum table.

    A plugin spoke reads this table lazily, only after finding its own
    `Package.swift`, so a pure-Dart spoke never depends on it. The file
    is written by the hub rule from the `swift_package_sha256` tag and
    holds identity-to-digest entries.

    Args:
        content: The file content.
        label: The checksum-file label, for messages.

    Returns:
        `struct(ok, error, sha256_by_identity)`: the map on success, or
        the failure naming the file and the first malformed entry.
    """
    decoded = _swiftpm_decode_json(content, label)
    if decoded.error:
        return _swiftpm_sha256_failure(decoded.error)
    data = decoded.data
    if type(data) != "dict":
        return _swiftpm_sha256_failure("{label} must hold a JSON object.".format(label = label))
    sha256_by_identity = {}
    for identity in data.keys():
        digest = data[identity]
        if type(identity) != "string" or not is_swiftpm_identity(identity):
            return _swiftpm_sha256_failure("{label} holds an unusable package identity ({identity}): identities are lowercase letters, digits, `.`, `_` and `-`.".format(label = label, identity = repr(identity)))
        if type(digest) != "string" or not is_swiftpm_sha256(digest):
            return _swiftpm_sha256_failure("{label} holds an invalid checksum for {identity}: expected 64 lowercase hex characters.".format(label = label, identity = repr(identity)))
        sha256_by_identity[identity] = digest
    return struct(ok = True, error = "", sha256_by_identity = sha256_by_identity)

def swiftpm_unpinned_errors(pins, sha256_by_identity, hub_name, resolved_label):
    """Build the identity-to-refusal map a plugin reader consults.

    Args:
        pins: The pin structs from `read_swiftpm_pins`.
        sha256_by_identity: The `swift_package_sha256` map.
        hub_name: The `flutter.pub` hub name, for messages.
        resolved_label: The resolved label, for messages.

    Returns:
        Identity-to-refusal dict for every pin that cannot be fetched;
        an empty dict when every pin is pinned.
    """
    unpinned = {}
    for pin in pins:
        classified = classify_swiftpm_pin(pin, sha256_by_identity, hub_name, resolved_label)
        if not classified.ok:
            unpinned[pin.identity] = classified.error
    return unpinned

def classify_swiftpm_pin(pin, sha256_by_identity, hub_name, resolved_label):
    """Decide how one pin fetches: pinned download or fail-closed refusal.

    A pin is pinned only with all of kind `remoteSourceControl`, a GitHub
    location, a usable `state.revision`, and a `swift_package_sha256` dict
    entry. Anything missing becomes one fetch failure whose clauses each
    name their fix; the checksum clause carries the exact archive URL when
    the location parses.

    Args:
        pin: The pin struct from `read_swiftpm_pins`.
        sha256_by_identity: The `swift_package_sha256` dict.
        hub_name: The `flutter.pub` hub name.
        resolved_label: The resolved label, for messages.

    Returns:
        `struct(ok, url, sha256, error)`: the exact archive URL and digest
        when pinned, else the fetch failure.
    """
    sha = sha256_by_identity.get(pin.identity, "")
    parts = swiftpm_github_parts(pin.location)
    kind_ok = pin.kind == "remoteSourceControl"
    rev_ok = is_swiftpm_revision(pin.revision)
    sha_ok = sha != "" and is_swiftpm_sha256(sha)
    if kind_ok and parts.ok and rev_ok and sha_ok:
        url = "https://github.com/{owner}/{repo}/archive/{revision}.tar.gz".format(owner = parts.owner, repo = parts.repo, revision = pin.revision)
        return struct(ok = True, url = url, sha256 = sha, error = "")
    problems = []
    if not sha_ok:
        if sha == "":
            if parts.ok:
                url = "https://github.com/{owner}/{repo}/archive/{revision}.tar.gz".format(owner = parts.owner, repo = parts.repo, revision = pin.revision)
                problems.append("has no `swift_package_sha256[{identity}]` entry: download {url} and record its SHA-256 digest".format(identity = repr(pin.identity), url = url))
            else:
                problems.append("has no `swift_package_sha256[{identity}]` entry, and its location parses to no downloadable archive URL".format(identity = repr(pin.identity)))
        else:
            problems.append("has an invalid `swift_package_sha256[{identity}]` entry (not 64 lowercase hex characters)".format(identity = repr(pin.identity)))
    if not rev_ok:
        problems.append("has no usable `state.revision` (a 40-character commit hash)")
    if not kind_ok:
        problems.append("has kind {kind} (not `remoteSourceControl`)".format(kind = repr(pin.kind)))
    if not parts.ok:
        if parts.reason == "ssh":
            problems.append("has a `git@github.com` location without a `.git` suffix, which is unresolvable: {location}".format(location = repr(pin.location)))
        else:
            problems.append("has a location that is not a GitHub repository (`https://github.com/<owner>/<repo>` or `git@github.com:<owner>/<repo>.git`): {location}".format(location = repr(pin.location)))
    return struct(ok = False, url = "", sha256 = "", error = "{spoke}: SwiftPM package {identity} (pinned in {label}) cannot be fetched: {problems}.".format(
        spoke = swiftpm_spoke_name(hub_name, pin.identity),
        identity = repr(pin.identity),
        label = resolved_label,
        problems = "; ".join(problems),
    ))

def check_swiftpm_config_present(resolved, sha256_by_identity, build_files):
    """Refuse checksum/build-file dicts with no resolved file to pin.

    Args:
        resolved: The resolved label string, or None when unset.
        sha256_by_identity: The `swift_package_sha256` dict.
        build_files: The `swift_package_build_files` dict.

    Returns:
        "" or the failure naming the dicts without entries to attach to.
    """
    if resolved != None:
        return ""
    problems = []
    if sha256_by_identity:
        problems.append("`swift_package_sha256` names checksums with no `swift_package_resolved` file pinning the packages they belong to")
    if build_files:
        problems.append("`swift_package_build_files` names overrides with no `swift_package_resolved` file pinning the packages they belong to")
    if not problems:
        return ""
    return "flutter.pub: {problems}; set `swift_package_resolved` first.".format(problems = "; ".join(problems))

def read_ios_native_deps(content, label, hub_name):
    """Read a hub's `ios_native_deps.json` into its product mapping.

    The file is the hub's own output, so a missing, malformed or
    wrong-shaped file means a broken hub, never an empty mapping: every
    failure names the hub and the file.

    Args:
        content: The full text of the file that is being parsed.
        label: The file label, for messages.
        hub_name: The `flutter.pub` hub name, for messages.

    Returns:
        `struct(ok, error, product_deps)`: `product_deps` maps
        `<identity>:<product>` to a canonical label string.
    """
    decoded = _swiftpm_decode_json(content, label)
    if decoded.error:
        return struct(
            ok = False,
            error = "flutter.pub hub {hub}: {bad}".format(hub = repr(hub_name), bad = decoded.error),
            product_deps = {},
        )
    data = decoded.data
    if type(data) != "dict":
        return struct(
            ok = False,
            error = "flutter.pub hub {hub}: {label} must hold a JSON object.".format(hub = repr(hub_name), label = label),
            product_deps = {},
        )
    if data.get("version", 0) != 1:
        return struct(
            ok = False,
            error = (
                "flutter.pub hub {hub}: {label} has an unsupported version " +
                "({version}): only version 1 parses."
            ).format(hub = repr(hub_name), label = label, version = repr(data.get("version", 0))),
            product_deps = {},
        )
    product_deps = data.get("swift_package_product_deps", None)
    if type(product_deps) != "dict":
        return struct(
            ok = False,
            error = (
                "flutter.pub hub {hub}: {label} has no " +
                "`swift_package_product_deps` object."
            ).format(hub = repr(hub_name), label = label),
            product_deps = {},
        )
    for key in product_deps:
        if type(key) != "string" or type(product_deps[key]) != "string":
            return struct(
                ok = False,
                error = "flutter.pub hub {hub}: {label} maps a non-string key to a non-string label.".format(hub = repr(hub_name), label = label),
                product_deps = {},
            )
    return struct(
        ok = True,
        error = "",
        product_deps = product_deps,
    )

# Shared by `flutter_pub_package` and `flutter_pub_path_package`. Kept
# here so the pub-package rule file does not grow another copy of the
# same attribute documentation.
pub_spoke_package_resolved_attr = attr.label(
    doc = "Label of the hub's `swift_package_resolved` file. A plugin " +
          "spoke that ships a `Package.swift` reads it to link its " +
          "SwiftPM products; an unread label keeps pure-Dart spokes " +
          "independent of the hub's pin list. The path-package rule uses " +
          "the same attribute.",
    allow_single_file = True,
    default = None,
)

pub_spoke_package_sha256_attr = attr.label(
    doc = "Label of the hub's SwiftPM checksum table, read only together " +
          "with `package_resolved` when this package ships a " +
          "`Package.swift`. A plugin that links a pin with no entry fails " +
          "its fetch naming the plugin, the manifest and the missing " +
          "`swift_package_sha256` entry.",
    allow_single_file = True,
    default = None,
)

pub_spoke_ios_native_deps_attr = attr.label(
    doc = "Label of the hub's `ios_native_deps.json`, read only when this " +
          "package ships a `Package.swift` with at least one product " +
          "dependency. A pure-Dart spoke, or an Apple plugin with no " +
          "manifest or no product dependency, never reads it, so adding, " +
          "removing or changing a mapping leaves its marker unchanged.",
    allow_single_file = True,
    default = None,
)

pub_spoke_plugin_native_deps_attr = attr.label(
    doc = "Target providing native Apple dependencies for this plugin spoke, " +
          "from `flutter.pub(ios_plugin_deps = ...)`. When set, replaces " +
          "reading the plugin's lock entry, podspec or Package.swift.",
    default = None,
)

pub_spoke_podfile_lock_attr = attr.label(
    doc = "Label of the hub's `ios_podfile_lock` file, named in messages and " +
          "never read: set means CocoaPods mode, where the plugin's pods come " +
          "from `ios_pods`. Unset (the default) means SwiftPM mode.",
    allow_single_file = True,
    default = None,
)

pub_spoke_ios_pods_attr = attr.string(
    doc = "In CocoaPods mode, this plugin's own slice of `ios_podfile_lock`: " +
          "JSON `{\"kept\": [pod], \"pods\": {pod: resolution}}`, the pods " +
          "its lock entries depend on, each resolved as the hub resolves it. " +
          "Empty when the lock lists no pod for the package. Only a change to " +
          "this slice refetches the spoke, not every `Podfile.lock` edit.",
    default = "",
)

pub_spoke_swiftpm_own_attr = attr.string(
    doc = "From a `swiftpm_model.json` with `plugins.<name>.own` (schema 2): JSON " +
          "`{\"own\": <the plugin's own package>, \"root\": <the plugin's SwiftPM directory>}`. " +
          "The spoke builds the `<Package>_<Target>.bundle` of each own target with resources, and " +
          "the privacy manifests those bundles hold leave the plugin's loose `apple_privacy_files`. " +
          "Empty (the default) for a plugin without `own`: the spoke does not change.",
    default = "",
)

def pub_spoke_swiftpm_rule_attrs(attrs):
    """Add the SwiftPM file labels every pub-spoke repository rule declares.

    Kept beside the attribute declarations, so both pub spoke rules share
    one copy and `flutter_pub_package.bzl` stays at its size.

    Args:
        attrs: The rule's own attribute dict.

    Returns:
        The same dict with `package_resolved`, `package_sha256`,
        `ios_native_deps`, `plugin_native_deps`, `podfile_lock` and
        `ios_pods` added.
    """
    attrs["package_resolved"] = pub_spoke_package_resolved_attr
    attrs["package_sha256"] = pub_spoke_package_sha256_attr
    attrs["ios_native_deps"] = pub_spoke_ios_native_deps_attr
    attrs["plugin_native_deps"] = pub_spoke_plugin_native_deps_attr
    attrs["podfile_lock"] = pub_spoke_podfile_lock_attr
    attrs["ios_pods"] = pub_spoke_ios_pods_attr
    attrs["swiftpm_own"] = pub_spoke_swiftpm_own_attr
    return attrs

def pub_spoke_swiftpm_attrs(pub_tag, include_ios_native_deps = False, plugin_name = ""):
    """The SwiftPM repository arguments every pub spoke receives.

    A pub spoke gets constant labels: the hub's resolved file and checksum
    table, plus the hub's iOS native-deps map when the caller asks for it,
    and the plugin's own mapped native dependencies when set.
    None of the values is the pin list or the map itself, and all are
    read only if the package ships a `Package.swift` (the map only when
    it also has a product dependency). Pure-Dart spokes therefore keep
    their marker when a pin, a checksum or a mapping is added, removed or
    changed.

    Args:
        pub_tag: The `flutter.pub` tag.
        include_ios_native_deps: Whether to add the hub's
            `ios_native_deps.json` label. The extension passes True for
            every pub spoke; a tag that itself declares
            `swift_package_product_deps` also gets it.
        plugin_name: The pub package name to look up in `ios_plugin_deps`.

    Returns:
        `struct(package_resolved, package_sha256[, podfile_lock][, ios_native_deps][, plugin_deps])`:
        the resolved label, the checksum-file label, the CocoaPods lock
        label when the tag declares one or native deps are requested, the
        native-deps-file label when requested, and the plugin's mapped
        native dependency label. Each is None when unset; the native-deps
        label is constant for every spoke of a named hub.
    """
    resolved = pub_tag.swift_package_resolved
    hub_name = pub_tag.name if hasattr(pub_tag, "name") else ""
    include_native_deps = include_ios_native_deps or hasattr(pub_tag, "swift_package_product_deps")
    include_plugin = plugin_name != "" or hasattr(pub_tag, "ios_plugin_deps")
    sha256 = ("@%s//:swift_package_sha256.json" % hub_name) if (hub_name and resolved != None) else None
    out = {
        "package_resolved": resolved,
        "package_sha256": sha256,
    }
    if hasattr(pub_tag, "ios_podfile_lock") or include_native_deps:
        out["podfile_lock"] = pub_tag.ios_podfile_lock if hasattr(pub_tag, "ios_podfile_lock") else None
    if include_native_deps:
        out["ios_native_deps"] = ("@%s//:ios_native_deps.json" % hub_name) if hub_name else None
    if include_plugin:
        out["plugin_deps"] = (
            pub_tag.ios_plugin_deps.get(plugin_name) if hasattr(pub_tag, "ios_plugin_deps") and plugin_name else None
        )
    return struct(**out)

def swiftpm_spoke_attrs(hub_name, pin, classified, build_file):
    """The repository arguments one SwiftPM spoke receives.

    Only that pin's own translation inputs are passed: its identity, its
    resolved archive URL and checksum, its refusal and its optional
    BUILD-file override. No hub-wide pin list travels with them, so a pin
    added elsewhere leaves this spoke's attributes unchanged.

    Args:
        hub_name: The `flutter.pub` hub name.
        pin: The pin struct from `read_swiftpm_pins`.
        classified: The pin's `classify_swiftpm_pin` result.
        build_file: The pin's `swift_package_build_files` override, or None.

    Returns:
        `struct(name, identity, hub_name, archive_url, sha256,
        unpinned_error, build_file)`.
    """
    return struct(
        name = swiftpm_spoke_name(hub_name, pin.identity),
        identity = pin.identity,
        hub_name = hub_name,
        archive_url = classified.url,
        sha256 = classified.sha256,
        unpinned_error = classified.error,
        build_file = build_file,
    )

def check_swiftpm_dicts(sha256_by_identity, build_files, pin_identities, resolved_label):
    """Validate the checksum/build-file dicts against the pins.

    Args:
        sha256_by_identity: The `swift_package_sha256` dict.
        build_files: The `swift_package_build_files` label dict (keys are
            identities; values are Labels Bazel resolved in the module that
            wrote the tag, so no label-shape check remains).
        pin_identities: Every identity pinned in the resolved file.
        resolved_label: The resolved label, for messages.

    Returns:
        "" or the first failure: unknown dict keys or malformed digests.
    """
    pinned = {identity: True for identity in pin_identities}
    for identity in sorted(sha256_by_identity.keys()):
        if identity not in pinned:
            return "flutter.pub: `swift_package_sha256[{identity}]` names a package pinned nowhere in {label}.".format(identity = repr(identity), label = resolved_label)
        if not is_swiftpm_sha256(sha256_by_identity[identity]):
            return "flutter.pub: `swift_package_sha256[{identity}]` is not 64 lowercase hex characters.".format(identity = repr(identity))
    for identity in sorted(build_files.keys()):
        if identity not in pinned:
            return "flutter.pub: `swift_package_build_files[{identity}]` names a package pinned nowhere in {label}.".format(identity = repr(identity), label = resolved_label)
    return ""
