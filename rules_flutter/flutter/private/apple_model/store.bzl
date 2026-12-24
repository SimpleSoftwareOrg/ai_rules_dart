"""What CocoaPods generates into the Pods directory for one pod, laid out for the pod's targets.

The header stores (`Headers/Public/<pod>`, `Headers/Private/<pod>`), the module map and umbrella header
of a pod without Swift beside its public headers, its prefix header, and the `Info.plist` of its
framework and of each of its resource bundles. A pod of a fetched source gets these as files of its
repository (`pod_source.bzl`); a pod of the workspace (a plugin taken by `path:`) as outputs of its
package (`path_pod.bzl`), so that an edit of one of its headers is seen. Both take the layout from here.
"""

visibility(["//flutter/private/apple_model/..."])

APPLE_MODEL_SCRIPTS_DOC_URL = "https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/ios-pods-from-model.md#pods-with-scripts"

# The Info.plist CocoaPods generates for a pod's framework and for each of its resource bundles
# (Target Support Files/<pod>/<pod>-Info.plist, ResourceBundle-<bundle>-<pod>-Info.plist): a fixed
# text with the pod's version in it. rules_apple adds the identifier, the name and the executable;
# Xcode's variables are written out. CocoaPods' text also has an empty `NSPrincipalClass`, which
# Xcode leaves out of the plist it builds (a stock bundle has no such key), so it is not here.
_INFO_PLIST = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundlePackageType</key>
  <string>%s</string>
  <key>CFBundleShortVersionString</key>
  <string>%s</string>
  <key>CFBundleSignature</key>
  <string>????</string>
  <key>CFBundleVersion</key>
  <string>1</string>%s
</dict>
</plist>
"""

_FRAMEWORK_KEYS = """
  <key>CFBundleName</key>
  <string>$(PRODUCT_NAME)</string>"""

_BUNDLE_KEYS = """
  <key>CFBundleIdentifier</key>
  <string>$(PRODUCT_BUNDLE_IDENTIFIER)</string>
  <key>CFBundleName</key>
  <string>%s</string>"""

def without_framework(module_map):
    """A module map with `framework` taken off its module declarations, as CocoaPods does.

    CocoaPods copies a pod's own module map into the pod's framework as it is, and takes the word
    off (`^(\\s*)framework\\s+(module[^{}]+){`) when it builds the pod as a library instead.

    Args:
        module_map: The module map's text.

    Returns:
        The text without the word, and whether it had it.
    """
    lines = []
    changed = False
    for line in module_map.split("\n"):
        stripped = line.lstrip(" \t")
        rest = stripped.removeprefix("framework")
        if rest != stripped and rest[:1] in (" ", "\t") and rest.lstrip(" \t").startswith("module"):
            line = line[:len(line) - len(stripped)] + rest.lstrip(" \t")
            changed = True
        lines.append(line)
    return "\n".join(lines), changed

def module_map_headers(module_map):
    """The headers a module map names that a framework holds in `Headers`.

    Args:
        module_map: The module map's text.

    Returns:
        The names of its `header` and `umbrella header` declarations, without the private and
        excluded ones (`PrivateHeaders`, or not part of the module).
    """
    names = []
    for line in module_map.split("\n"):
        rest = line
        for _ in range(len(line)):
            at = rest.find('header "')
            if at < 0:
                break
            before = [w for w in rest[:at].replace("{", " ").replace("}", " ").replace("\t", " ").split(" ") if w]
            end = rest.find('"', at + len('header "'))
            if end < 0:
                break
            name = rest[at + len('header "'):end]
            if "private" not in before and "exclude" not in before:
                names.append(name)
            rest = rest[end + 1:]
    return names

def _own_module_map(name, pod, framework_headers, served, model):
    """The pod's own module map, where clang finds what a `framework module` names.

    Xcode builds the pod as a framework: the module map, copied as it is, is in `Modules` and what
    it names is in `Headers`, beside the public headers (file_picker's `file_picker-umbrella.h`).
    Here it goes beside the same headers without the word `framework`, as CocoaPods writes it for a
    library: clang looks for a framework module's headers in a `Headers` directory beside the map,
    which the pod's own directory does not have. A module map without the word is left where it is.
    """
    if not pod.get("generated_module_map"):
        return {}
    module_map, framework = without_framework(pod["generated_module_map"])
    if not framework:
        return {}
    missing = [h for h in module_map_headers(module_map) if h not in served]
    if missing:
        fail(("apple_model: pod %s (%s): its module map %s names %s, which %s none of the pod's public " +
              "headers. Xcode builds the pod as a framework and looks for what the module map names in " +
              "the framework's Headers directory, which holds only the public headers. Make %s public " +
              "(`public_header_files` of the podspec), or take the pod out of the Podfile, then pin " +
              "again.") % (
            name,
            model,
            pod["module_map"],
            ", ".join(missing),
            "is" if len(missing) == 1 else "are",
            ", ".join(missing),
        ))
    return {framework_headers + "/module.modulemap": module_map}

def _module_files(name, pod, framework_headers, model):
    """The module other pods import (`@import FirebaseCore;`), for a pod without Swift.

    Xcode finds it as a framework: the module map and the umbrella header CocoaPods generated,
    beside the public headers. Here the same two files go beside the same headers, and the
    directory above is on the include path of every dependent, where clang looks for
    `<Module>/module.modulemap`. Only the word `framework` goes: the directory is not laid out as
    one. A pod with Swift gets its module map from rules_swift (it has to name the generated
    header); a pod with a module map of its own gets that (`_own_module_map`).
    """
    files = {}
    module = pod["build"]["module_name"]
    umbrella = "%s-umbrella.h" % name
    if pod.get("generated_umbrella_header") and pod["headers"]["public"]:
        files["hdr/%s/umbrella/%s" % (name, umbrella)] = pod["generated_umbrella_header"]
    module_map = pod.get("generated_module_map")
    has_swift = len([s for s in pod["sources"] if s.endswith(".swift")]) > 0
    if not module_map or not pod.get("generated_umbrella_header") or has_swift or pod.get("module_map"):
        return files

    # Without `use_frameworks!` in the Podfile the pod is a library, whose map has no `framework`.
    if not module_map.removeprefix("framework ").startswith("module %s {" % module) or ('umbrella header "%s"' % umbrella) not in module_map:
        fail("apple_model: the module map CocoaPods generated for pod %s (%s) is not the one these rules know. It is:\n%s" % (name, model, module_map))
    files[framework_headers + "/module.modulemap"] = module_map.removeprefix("framework ")
    files[framework_headers + "/" + umbrella] = pod["generated_umbrella_header"]
    return files

def pod_store(name, pod, model):
    """The generated files of one pod, as paths relative to where its targets are declared.

    `hdr/<pod>/public/<Module>` is what `<Module>.framework/Headers` holds when Xcode builds the pod:
    every public header by its name, or by its path under `header_mappings_dir`.

    Args:
        name: The pod target's name in the model.
        pod: The pod's entry of the model.
        model: The pin file's label, for messages.

    Returns:
        A struct: `links` (a path to the path of a file of the pod, relative to the pod's root: the
        header stores) and `files` (a path to its text: module map, umbrella and prefix headers,
        `Info.plist` files). No path is in both.
    """
    links = {}
    for mapped, path in pod["headers"]["mapped"].items():
        links["hdr/%s/private/%s" % (name, mapped)] = path
    framework_headers = "hdr/%s/public/%s" % (name, pod["build"]["module_name"])
    header_dir = (pod.get("header_dir") or "").strip("./")
    for mapped, path in pod["headers"]["public"].items():
        links["hdr/%s/public/%s" % (name, mapped)] = path
        served = mapped.removeprefix(name + "/")
        if header_dir:
            served = served.removeprefix(header_dir + "/")
        if not pod.get("header_mappings_dir"):
            served = served.rsplit("/", 1)[-1]
        links.setdefault(framework_headers + "/" + served, path)

    has_swift = len([s for s in pod["sources"] if s.endswith(".swift")]) > 0
    if pod.get("module_map") and not has_swift:
        served = {path.removeprefix(framework_headers + "/"): True for path in links if path.startswith(framework_headers + "/")}
        files = _own_module_map(name, pod, framework_headers, served, model)
    else:
        files = _module_files(name, pod, framework_headers, model)
    if pod.get("generated_prefix_header"):
        files["gen/%s-prefix.h" % name] = pod["generated_prefix_header"]
    files["gen/%s-Info.plist" % name] = _INFO_PLIST % ("FMWK", pod["version"], _FRAMEWORK_KEYS)
    for bundle in pod["resource_bundles"]:
        files["gen/%s.%s-Info.plist" % (name, bundle)] = _INFO_PLIST % ("BNDL", pod["version"], _BUNDLE_KEYS % bundle)
    return struct(
        links = {path: target for path, target in links.items() if path not in files},
        files = files,
    )
