"""The checks of an app that takes pods and packages: one SDK through both, a plugin in the wrong model.

Reads the two decoded models and nothing else, so it fetches no package and no pod.
"""

load(":overlap.bzl", "find_overlaps")
load(":split.bzl", "check_split", "pinned_flutter_versions")

visibility(["//flutter/...", "//tests/swiftpm_model/..."])

def mixed_model_errors(swiftpm_model, apple_model, swiftpm_file, apple_file):
    """Every problem of using the two models in one app.

    A plugin is in `swiftpm_model.json` when its `plugins` names it (the pin tool selects the plugins that
    have a `Package.swift`), and in `apple_model.json` when a pod of its name was installed: `pub_packages`
    lists every plugin with an iOS side, also those CocoaPods skips because they have a `Package.swift`.
    A plugin in both therefore has a `Package.swift` and belongs in SwiftPM, on every checked Flutter line
    (`split.bzl`). A plugin whose pod has another name than the plugin is not found by this; no error is
    raised for it.

    Args:
        swiftpm_model: The decoded `swiftpm_model.json`.
        apple_model: The decoded `apple_model.json`.
        swiftpm_file: The first file's label, for messages.
        apple_file: The second file's label, for messages.

    Returns:
        A list of messages, empty when the two models fit together.
    """
    in_swiftpm = swiftpm_model.get("plugins", {})
    pods = apple_model.get("pods", {})
    in_pods = {name: pub for name, pub in apple_model.get("pub_packages", {}).items() if name in pods}
    plugins = {}
    for name in list(in_swiftpm.keys()) + list(in_pods.keys()):
        plugins[name] = struct(package_swift = name in in_swiftpm, podspec = name in in_pods)
    errors = list(find_overlaps(swiftpm_model, apple_model, swiftpm_file, apple_file).errors)
    errors.extend(check_split(pinned_flutter_versions()[0], plugins, swiftpm_model, {"pub_packages": in_pods}, swiftpm_file, apple_file))
    return errors
