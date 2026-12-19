"""The tools pin: what a Flutter release the tables do not list needs to build apps.

A Flutter release that `versions.bzl` does not list (`flutter.version`), or a
local SDK of such a release (`flutter.toolchain(local_path = ...)`), has no row
in the two tables its tools are built from: the asset tool's
(`FLUTTER_ASSETS_TOOL_SOURCES`, `flutter_assets_tool_versions.bzl`) and, when
it brings a Dart version rules_dart does not list, the module compiler's
(`MODULE_COMPILER_SOURCES` of rules_dart). The root module gives both rows in
one JSON file, `tools_pin`:

```json
{
  "asset_tool": {
    "api": "api_3_47",
    "flutter_tools_language_version": "3.11",
    "source_packages": {},
    "packages": {
      "archive": {"version": "3.6.1", "sha256": "<64 hex>", "language_version": "3.0"}
    }
  },
  "module_compiler": {
    "dart_version": "3.13.4",
    "revision": "<40 hex>",
    "sha256": "<64 hex>",
    "language_versions": {"_fe_analyzer_shared": "3.11", "...": "..."}
  }
}
```

`asset_tool` is a row of `FLUTTER_ASSETS_TOOL_SOURCES` plus `api`, the
directory of `//flutter/private/assets_tool` whose calls the release's
`flutter_tools` takes; it must be the one its line takes
(`sdk_lines.bzl`). `module_compiler` is a row of `MODULE_COMPILER_SOURCES`
plus its version, and may name `url` and `strip_prefix` of the Dart SDK's
source archive (default: the tag's archive on GitHub); rules_dart's own row
for that Dart version wins over it, and the part may be left out when
rules_dart lists the release's Dart. docs/flutter-sdk-versions.md, "Tools pin",
says how to write one by hand.
"""

load("//flutter/private:flutter_assets_tool_versions.bzl", "FLUTTER_ASSETS_TOOL_SOURCES")
load("//flutter/private:sdk_lines.bzl", "FLUTTER_SDK_LINES")

visibility(["//flutter/..."])

# Where the docs say how to write the file; every message about a missing or
# wrong pin names it.
TOOLS_PIN_DOCS = "docs/flutter-sdk-versions.md (\"Tools pin\")"

_TOP_KEYS = ["asset_tool", "module_compiler"]
_ASSET_TOOL_KEYS = ["api", "flutter_tools_language_version", "source_packages", "packages"]
_PACKAGE_KEYS = ["version", "sha256", "language_version"]
_MODULE_COMPILER_KEYS = ["dart_version", "revision", "sha256", "language_versions", "url", "strip_prefix"]

def _is_hex(text, length):
    if len(text) != length:
        return False
    for c in text.elems():
        if c not in "0123456789abcdef":
            return False
    return True

def _unknown_keys(value, allowed):
    return sorted([k for k in value if k not in allowed])

def _string(value):
    return type(value) == "string" and value != ""

def _string_dict(value):
    if type(value) != "dict":
        return False
    for k, v in value.items():
        if not _string(k) or not _string(v):
            return False
    return True

def _asset_tool_problem(asset_tool):
    """The first thing wrong with the `asset_tool` part, or ""."""
    if type(asset_tool) != "dict":
        return "\"asset_tool\" must be an object"
    unknown = _unknown_keys(asset_tool, _ASSET_TOOL_KEYS)
    if unknown:
        return "\"asset_tool\" has unknown keys %s (it takes %s)" % (unknown, _ASSET_TOOL_KEYS)
    apis = sorted({line.assets_tool_api: True for line in FLUTTER_SDK_LINES.values()}.keys())
    if asset_tool.get("api") not in apis:
        return "\"asset_tool.api\" must be one of %s, not %r" % (apis, asset_tool.get("api"))
    if not _string(asset_tool.get("flutter_tools_language_version")):
        return "\"asset_tool.flutter_tools_language_version\" must be the language version of packages/flutter_tools/pubspec.yaml"
    if not _string_dict(asset_tool.get("source_packages", {})):
        return "\"asset_tool.source_packages\" must map each path package of packages/flutter_tools/packages/ to its language version"
    packages = asset_tool.get("packages")
    if type(packages) != "dict" or not packages:
        return "\"asset_tool.packages\" must map each hosted package of the tool's import closure to its pin"
    for name in sorted(packages):
        package = packages[name]
        if type(package) != "dict":
            return "\"asset_tool.packages.%s\" must be an object" % name
        unknown = _unknown_keys(package, _PACKAGE_KEYS)
        if unknown:
            return "\"asset_tool.packages.%s\" has unknown keys %s (it takes %s)" % (name, unknown, _PACKAGE_KEYS)
        if not _string(package.get("version")) or not _string(package.get("language_version")):
            return "\"asset_tool.packages.%s\" needs \"version\" and \"language_version\"" % name
        if not _string(package.get("sha256")) or not _is_hex(package["sha256"], 64):
            return "\"asset_tool.packages.%s.sha256\" must be the 64 hex digits of the package's archive" % name
    return ""

def _module_compiler_problem(module_compiler):
    """The first thing wrong with the `module_compiler` part, or ""."""
    if type(module_compiler) != "dict":
        return "\"module_compiler\" must be an object"
    unknown = _unknown_keys(module_compiler, _MODULE_COMPILER_KEYS)
    if unknown:
        return "\"module_compiler\" has unknown keys %s (it takes %s)" % (unknown, _MODULE_COMPILER_KEYS)
    if not _string(module_compiler.get("dart_version")):
        return "\"module_compiler.dart_version\" must be the release's Dart version (bin/cache/dart-sdk/version)"
    if not _string(module_compiler.get("revision")) or not _is_hex(module_compiler["revision"], 40):
        return "\"module_compiler.revision\" must be the 40 hex digits of the Dart SDK's commit (its `revision` file)"
    if not _string(module_compiler.get("sha256")) or not _is_hex(module_compiler["sha256"], 64):
        return "\"module_compiler.sha256\" must be the 64 hex digits of the Dart SDK's source archive"
    language_versions = module_compiler.get("language_versions")
    if not _string_dict(language_versions) or not language_versions:
        return "\"module_compiler.language_versions\" must map each SDK package the module compiler imports to its language version"
    for key in ("url", "strip_prefix"):
        if type(module_compiler.get(key, "")) != "string":
            return "\"module_compiler.%s\" must be a string" % key
    return ""

def tools_pin_problem(data):
    """What is wrong with a decoded tools pin, or "" when nothing is.

    Args:
      data: The decoded JSON of the file.

    Returns:
      The first problem found, as a phrase, or "".
    """
    if type(data) != "dict":
        return "the file must hold one JSON object"
    unknown = _unknown_keys(data, _TOP_KEYS)
    if unknown:
        return "unknown keys %s (it takes %s)" % (unknown, _TOP_KEYS)
    if "asset_tool" not in data:
        return "\"asset_tool\" is missing"
    problem = _asset_tool_problem(data["asset_tool"])
    if problem:
        return problem
    if "module_compiler" in data:
        return _module_compiler_problem(data["module_compiler"])
    return ""

def parse_tools_pin(content, where):
    """Reads a tools pin, failing on any problem.

    Args:
      content: The file's text.
      where: What names the file in a message, such as
        `flutter.version(version = "3.47.5") tools_pin //:pin.json`.

    Returns:
      `struct(asset_tool, module_compiler)`. `asset_tool` is
      `struct(api, flutter_tools_language_version, source_packages, packages)`,
      shaped like a row of `FLUTTER_ASSETS_TOOL_SOURCES` (each package a
      `struct(version, sha256, language_version)`); `module_compiler` is
      `struct(dart_version, revision, sha256, language_versions, url,
      strip_prefix)`, or None when the file has no such part.
    """
    data = json.decode(content, default = None)
    problem = "the file is not JSON" if data == None else tools_pin_problem(data)
    if problem:
        fail("%s: %s. %s shows how to write the file." % (where, problem, TOOLS_PIN_DOCS))
    asset_tool = data["asset_tool"]
    module_compiler = data.get("module_compiler")
    return struct(
        asset_tool = struct(
            api = asset_tool["api"],
            flutter_tools_language_version = asset_tool["flutter_tools_language_version"],
            source_packages = dict(asset_tool.get("source_packages", {})),
            packages = {
                name: struct(
                    version = package["version"],
                    sha256 = package["sha256"],
                    language_version = package["language_version"],
                )
                for name, package in asset_tool["packages"].items()
            },
        ),
        module_compiler = None if module_compiler == None else struct(
            dart_version = module_compiler["dart_version"],
            revision = module_compiler["revision"],
            sha256 = module_compiler["sha256"],
            language_versions = dict(module_compiler["language_versions"]),
            url = module_compiler.get("url", ""),
            strip_prefix = module_compiler.get("strip_prefix", ""),
        ),
    )

def _line_key(version):
    """`(major, minor)` and the line's name of a version, or None."""
    parts = version.split("-")[0].split("+")[0].split(".")
    if len(parts) < 2 or not parts[0].isdigit() or not parts[1].isdigit():
        return None
    return ((int(parts[0]), int(parts[1])), "%s.%s" % (int(parts[0]), int(parts[1])))

def tools_pin_version_problem(version, api):
    """What stops a tools pin from serving a Flutter version, or "".

    A listed version is never replaced by a pin. The pin's asset tool API
    must be the one the version's line takes, and the line must be one
    `FLUTTER_SDK_LINES` knows: a line newer than those has calls this
    release of the rules does not know.

    Args:
      version: The Flutter version the pin is for.
      api: The pin's `asset_tool.api`.

    Returns:
      The problem as a sentence, or "".
    """
    if version in FLUTTER_ASSETS_TOOL_SOURCES:
        return "Flutter %s is listed: its tools are pinned by rules_flutter, and a tools pin cannot replace them. Remove tools_pin." % version
    key = _line_key(version)
    if key == None:
        return "Flutter version %r has no line (<major>.<minor>)." % version
    minor, line = key
    if line not in FLUTTER_SDK_LINES:
        known = sorted([_line_key(k) for k in FLUTTER_SDK_LINES.keys()])
        if minor > known[-1][0]:
            return "Flutter line %s is new: this version of rules_flutter does not support it" % line
        return "Flutter line %s is not one this version of rules_flutter supports (%s)." % (line, ", ".join([k[1] for k in known]))
    want = FLUTTER_SDK_LINES[line].assets_tool_api
    if api != want:
        return "the pin's asset_tool.api is %s, but Flutter line %s takes %s." % (api, line, want)
    return ""

def tools_pin_dart_problem(pin_dart_version, dart_version):
    """What is wrong when a pin's module compiler is for another Dart, or "".

    Args:
      pin_dart_version: `module_compiler.dart_version` of the pin.
      dart_version: The Dart version of the SDK the toolchain has.

    Returns:
      The problem as a sentence, or "".
    """
    if pin_dart_version == dart_version:
        return ""
    return "the tools pin's module_compiler is for Dart %s, but this Flutter SDK has Dart %s." % (pin_dart_version, dart_version)

def tools_pin_revision_problem(pin_revision, revision):
    """What is wrong when a pin's module compiler is from another Dart commit, or "".

    The version alone does not tell two builds of one Dart version apart; the
    SDK's `revision` file does, and the pin's archive is that commit's.

    Args:
      pin_revision: `module_compiler.revision` of the pin.
      revision: The content of the SDK's `dart-sdk/revision` file, or None
        when the SDK has none.

    Returns:
      The problem as a sentence, or "".
    """
    if revision == None:
        return "the tools pin's module_compiler is for Dart revision %s, but this Flutter SDK's Dart SDK has no `revision` file to check it against." % pin_revision
    if pin_revision == revision:
        return ""
    return "the tools pin's module_compiler is for Dart revision %s, but this Flutter SDK's Dart SDK is revision %s." % (pin_revision, revision)

def tools_pin_label_problem(repo_name, is_root):
    """What is wrong with where a `tools_pin` label is set and points, or "".

    Args:
      repo_name: `Label.repo_name` of the pin file: "" for the main repository.
      is_root: Whether the tag that names it is the root module's.

    Returns:
      The problem as a sentence, or "".
    """
    if not is_root:
        return "only the root module can set tools_pin; a dependency cannot pin tools for the workspace that uses it."
    if repo_name:
        return "the tools pin must be a file of the root module's own repository, not of @%s." % repo_name
    return ""

def asset_tool_pin_json(asset_tool):
    """The `asset_tool` part as JSON, for a repository rule's attribute.

    Args:
      asset_tool: `parse_tools_pin(...).asset_tool`.

    Returns:
      A JSON string `asset_tool_pin_from_json` reads back.
    """
    return json.encode({
        "api": asset_tool.api,
        "flutter_tools_language_version": asset_tool.flutter_tools_language_version,
        "source_packages": asset_tool.source_packages,
        "packages": {
            name: {"version": p.version, "sha256": p.sha256, "language_version": p.language_version}
            for name, p in asset_tool.packages.items()
        },
    })

def asset_tool_pin_from_json(text):
    """Reads back `asset_tool_pin_json`.

    Args:
      text: Its output.

    Returns:
      The `asset_tool` struct.
    """
    return parse_tools_pin(json.encode({"asset_tool": json.decode(text)}), "the asset tool pin").asset_tool
