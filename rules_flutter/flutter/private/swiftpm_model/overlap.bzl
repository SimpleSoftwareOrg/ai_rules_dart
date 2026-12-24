"""One SDK reached through both models: a pod of `apple_model.json` and a package of `swiftpm_model.json`.

Detected by source identity, not by name (ADR 0008, point 4): each entry is reduced to a normalised
repository URL, and equal keys are one SDK. A pod without a git source is linked by `sdk_aliases`;
where neither works it is recorded in `overlap_unchecked` and nothing fails.
"""

visibility(["//flutter/...", "//tests/swiftpm_model/..."])

def source_key(url):
    """Reduces a repository URL to its identity: lower-case host and path, no scheme, no `.git`, no trailing `/`.

    Args:
        url: A git URL (`https://`, `http://`, `git://`, `ssh://`, or scp-like `git@host:path`).

    Returns:
        The key, or None when `url` is not a string with a host and a path.
    """
    if type(url) != "string":
        return None
    key = url.strip().lower()
    scheme_end = key.find("://")
    if scheme_end >= 0:
        key = key[scheme_end + 3:]
    else:
        # scp-like: `git@github.com:owner/repo.git`
        head = key.split("/")[0]
        if "@" in head and ":" in head:
            key = key.replace(":", "/", 1)
    if "@" in key.split("/")[0]:
        key = key.split("@", 1)[1]
    key = key.rstrip("/")
    key = key.removesuffix(".git").rstrip("/")
    if "/" not in key:
        return None
    return key

def _reached(pods, names):
    """The pods `names` and every pod under them in the dependency graph, as a dict."""
    seen = {}
    todo = [name for name in names if name in pods]
    for _ in range(len(pods) * len(pods) + len(todo) + 1):
        if not todo:
            break
        name = todo.pop()
        if name in seen:
            continue
        seen[name] = True
        todo.extend([dep for dep in pods[name].get("dependencies", []) if dep in pods])
    return seen

def without_plugin_pods(apple_model, plugins):
    """`apple_model` without the pods that are there only for `plugins`.

    Args:
        apple_model: The decoded `apple_model.json`.
        plugins: Names of plugins whose pods are left out, with the pods only they need.

    Returns:
        The model; the given one when no pod is left out.
    """
    pods = apple_model.get("pods", {})
    dropped = _reached(pods, plugins)
    if not dropped:
        return apple_model
    kept = _reached(pods, [name for name in pods if name not in dropped])
    return apple_model | {"pods": {name: pod for name, pod in pods.items() if name in kept}}

def _needed_by(apple_model, pod_name):
    """The plugins whose pods need `pod_name`, for messages; empty when only the Podfile names it."""
    pods = apple_model.get("pods", {})
    return sorted([
        name
        for name in apple_model.get("pub_packages", {})
        if name in pods and pod_name in _reached(pods, [name])
    ])

def find_overlaps(swiftpm_model, apple_model, swiftpm_file = "swiftpm_model.json", apple_file = "apple_model.json"):
    """Finds one SDK reached through both models.

    Linear in the two models: the packages are indexed by key once, then each pod is looked up.

    Args:
        swiftpm_model: The decoded `swiftpm_model.json`.
        apple_model: The decoded `apple_model.json`.
        swiftpm_file: The first file's name or label, for messages.
        apple_file: The second file's name or label, for messages.

    Returns:
        A struct: `errors` (one message per overlap, naming both entries, their files, the key and
        the fix) and `unchecked` (the pods that could not be compared: no git source and no alias).
    """
    by_key = {}
    for identity, package in swiftpm_model.get("packages", {}).items():
        key = source_key(package.get("source", {}).get("url"))
        if key != None:
            by_key.setdefault(key, []).append(identity)
    aliased = {}
    for identity, pods in swiftpm_model.get("sdk_aliases", {}).items():
        for pod in pods:
            aliased.setdefault(pod, []).append(identity)

    errors = []
    unchecked = []
    for pod_name, pod in apple_model.get("pods", {}).items():
        source = pod.get("source", {})
        identities = []
        how = ""
        key = source_key(source.get("git"))
        if key != None:
            identities = by_key.get(key, [])
            how = "the same source `%s`" % key
        if not identities and pod_name in aliased:
            identities = [i for i in aliased[pod_name] if i in swiftpm_model.get("packages", {})]
            how = "`sdk_aliases` of %s" % swiftpm_file
        if not identities and key == None and pod_name not in aliased and "path" not in source:
            # An `http` archive, or a source we cannot reduce: it cannot be compared.
            unchecked.append(pod_name)
        needs = ""
        if identities:
            plugins = _needed_by(apple_model, pod_name)
            needs = "The pod is needed by " + (", ".join(["`%s`" % name for name in plugins]) or "the app's Podfile")
        for identity in identities:
            errors.append(
                ("one SDK is linked through both models: pod `%s` of %s and package `%s` of %s (%s). " +
                 "Two copies of it would be linked into the app. %s. " +
                 "Fix, one of: move what needs the pod to a version that has a `Package.swift`, then " +
                 "`bazel run //:apple_pin` and `bazel run //:swiftpm_pin`; or take every plugin from " +
                 "CocoaPods until there is one: set `enable-swift-package-manager: false` under " +
                 "`flutter: config:` in pubspec.yaml, take `swiftpm_model` out of `flutter.pub` and " +
                 "`apple_model.pin`, delete %s, run `flutter pub get` and `bazel run //:apple_pin`.") %
                (pod_name, apple_file, identity, swiftpm_file, how, needs, swiftpm_file),
            )
    return struct(errors = errors, unchecked = sorted(unchecked))
