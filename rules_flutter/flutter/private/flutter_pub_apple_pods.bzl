"""Finds the CocoaPods pods a macOS plugin's sources import and nothing provides.

Every other provider of a native dependency is known by the time a macOS app
links the plugin, so the pods of a podspec are missing only when the plugin
has no `Package.swift` and no `flutter.pub(apple_plugin_deps = ...)` entry.
A pod that no source imports is not reported: the plugin compiles without it,
and the app may link or bundle the library itself (a pod that Dart opens with
`dart:ffi`). A source line counts only where the scan is sure that macOS
compiles it, so a conditional import the scan cannot judge is left to the
compiler.
"""

visibility(["//flutter/..."])

# What the plugin's macOS library takes (`_APPLE_SRC_EXTENSIONS` of flutter_pub_apple.bzl).
_CODE_EXTENSIONS = (".swift", ".h", ".m", ".mm")

_IMPORT_KINDS = ("class", "enum", "func", "let", "protocol", "struct", "typealias", "var")

_IMPORT_ACCESS = ("fileprivate", "internal", "package", "private", "public")

# Conditions with one answer on macOS, without spaces.
_MACOS_CONDITIONS = {
    "TARGET_OS_IOS": False,
    "TARGET_OS_IPHONE": False,
    "TARGET_OS_MAC": True,
    "TARGET_OS_OSX": True,
    "canImport(AppKit)": True,
    "canImport(Cocoa)": True,
    "canImport(Flutter)": False,
    "canImport(FlutterMacOS)": True,
    "canImport(UIKit)": False,
    "os(OSX)": True,
    "os(iOS)": False,
    "os(macOS)": True,
}

# Pods whose module the macOS SDK has too.
_SDK_PODS = ("libxml2", "sqlite3", "zlib")

def _normalized(name):
    """`name` without case and punctuation: a pod `onnxruntime-objc` has the module `onnxruntime_objc`."""
    return "".join([c for c in name.lower().elems() if c.isalnum()])

def _imported_name(line):
    """The module or header path a source line imports, or `""`."""
    if line.startswith("#"):
        directive = line[1:].strip()
        for keyword in ("import", "include"):
            if directive.startswith(keyword):
                rest = directive[len(keyword):].strip()
                if rest.startswith("<"):
                    return rest[1:].partition(">")[0]
                if rest.startswith('"'):
                    return rest[1:].partition('"')[0]
        return ""
    if "import" not in line:
        return ""
    words = line.replace(";", " ").replace("\t", " ").split(" ")
    words = [w for w in words if w]
    for i, word in enumerate(words):
        if word in ("import", "@import"):
            rest = words[i + 1:]
            if len(rest) > 1 and rest[0] in _IMPORT_KINDS:
                rest = rest[1:]
            return rest[0].partition(".")[0] if rest else ""
        if not (word.startswith("@") or word in _IMPORT_ACCESS):
            return ""
    return ""

def _macos_condition(condition, modules):
    """Whether a preprocessor condition holds in a macOS compile without the pods; None when unsure."""
    condition = condition.replace(" ", "").replace("\t", "")
    if condition.startswith("!"):
        held = _macos_condition_term(condition[1:], modules)
        return None if held == None else not held
    return _macos_condition_term(condition, modules)

def _macos_condition_term(term, modules):
    if term in _MACOS_CONDITIONS:
        return _MACOS_CONDITIONS[term]
    for prefix in ("canImport(", "__has_include(<", '__has_include("'):
        if term.startswith(prefix):
            name = term[len(prefix):].rstrip('>")')
            if _normalized(name.partition("/")[0].partition(".")[0]) in modules:
                return False
    return None

def _string_end(text):
    """The index after the string literal that `text` starts with, or -1 when it does not end there."""
    escaped = False
    for i in range(1, len(text)):
        if escaped:
            escaped = False
        elif text[i] == "\\":
            escaped = True
        elif text[i] == '"':
            return i + 1
    return -1

def _code_lines(text, swift):
    """The lines of `text` without its comments and multi-line strings.

    They end where the scan loses track (a raw string, a quote that does not close on its line): what
    follows may be text, and only a line that is code for certain can stop a build.
    """
    text = text.replace("\r\n", "\n")
    if not swift:
        text = text.replace("\\\n", " ")
    lines = []

    # Swift's comments nest, those of C do not.
    comments = 0
    in_string = False
    for rest in text.split("\n"):
        code = ""
        for _ in range(len(rest) + 1):
            if not rest:
                break
            if comments:
                close = rest.find("*/")
                nested = rest.find("/*") if swift else -1
                if nested >= 0 and (close < 0 or nested < close):
                    comments += 1
                    rest = rest[nested + 2:]
                elif close >= 0:
                    comments -= 1
                    rest = rest[close + 2:]
                else:
                    rest = ""
                continue
            if in_string:
                inside, end, rest = rest.partition('"""')
                in_string = not end or inside.endswith("\\")
                continue
            starts = [i for i in [rest.find(token) for token in ("//", "/*", '"')] if i >= 0]
            if not starts:
                code += rest
                break
            code += rest[:min(starts)]
            rest = rest[min(starts):]
            if rest.startswith("//"):
                break
            if rest.startswith("/*"):
                comments = 1
                rest = rest[2:]
            elif not swift and code.endswith(("'", "'\\")):
                # The character '"'.
                code += rest[0]
                rest = rest[1:]
            elif swift and code.endswith("#"):
                return lines
            elif swift and rest.startswith('"""'):
                in_string = True
                rest = rest[3:]
            else:
                end = _string_end(rest)
                if end < 0:
                    return lines
                code += rest[:end]
                rest = rest[end:]
        lines.append(code)
    return lines

def _macos_imports(text, modules, swift):
    """The names `text` imports on lines that a macOS compile without the pods is sure to reach."""
    if "import" not in text and "include" not in text:
        return []
    imports = []

    # One entry per open `#if`: whether this branch is compiled, and whether an earlier one was.
    branches = []
    for code in _code_lines(text, swift):
        line = code.strip()
        if line.startswith("#"):
            directive = line[1:].strip()
            if directive.startswith("if"):
                held = _macos_condition(directive[2:], modules) if not directive.startswith(("ifdef", "ifndef")) else None
                branches.append((held, held))
                continue
            if branches and directive.startswith(("elif", "else")):
                taken = branches.pop()[1]
                held = True
                if directive.startswith(("elif", "elseif")):
                    held = _macos_condition(directive[4 if directive.startswith("elif") else 6:], modules)
                if taken:
                    held = False
                elif taken == None and held != False:
                    held = None
                branches.append((held, True if True in (taken, held) else (None if None in (taken, held) else False)))
                continue
            if branches and directive.startswith("endif"):
                branches.pop()
                continue
        if [held for held, _ in branches if held != True]:
            continue
        name = _imported_name(line)
        if name:
            imports.append(name)
    return imports

def macos_imported_pods(plugin, pods, sources):
    """The pods the macOS sources of a plugin import.

    Args:
        plugin: The pub plugin name, which is the plugin's own module.
        pods: The pods the podspec depends on, a subspec as `Pod/Subspec`.
        sources: Dict of source path to its text.

    Returns:
        The pods of `pods` that a source certainly imports, in their order.
    """
    modules = {}
    for pod in pods:
        for name in (pod.partition("/")[0], pod):
            modules[_normalized(name)] = True
    imported = {}
    for path in sources:
        for name in _macos_imports(sources[path], modules, path.endswith(".swift")):
            head, slash, _ = name.partition("/")
            if head == plugin:
                # Its own generated header, `<hotkey/hotkey-Swift.h>`.
                continue
            if slash and [p for p in sources if p.endswith("/" + name)]:
                # The plugin ships the header itself.
                continue
            if slash or "." not in head:
                imported[_normalized(head)] = True
    return [
        pod
        for pod in pods
        if pod.partition("/")[0].lower() not in _SDK_PODS and
           (_normalized(pod) in imported or _normalized(pod.partition("/")[0]) in imported)
    ]

def _macos_sources(ctx, srcs_dirs):
    """The code of `srcs_dirs` by path, without the `test` and `example` directories the BUILD file leaves out."""
    sources = {}
    pending = [(d, True) for d in srcs_dirs]
    for _ in range(100000):
        if not pending:
            return sources
        current, top = pending.pop()
        for child in ctx.path(current).readdir():
            path = current + "/" + child.basename
            if child.is_dir:
                if not (top and child.basename in ("example", "test")):
                    pending.append((path, False))
            elif path.endswith(_CODE_EXTENSIONS):
                sources[path] = ctx.read(path)

    # Too large to judge: the compiler reports a missing pod.
    return {}

def missing_macos_pods(ctx, plugin, apple):
    """The pods a macOS build of `plugin` needs and nothing provides.

    Args:
        ctx: The spoke's repository context.
        plugin: The pub plugin name.
        apple: The `detect_apple_plugin_sources` struct, with its podspecs read.

    Returns:
        Every pod the macOS podspec depends on when the sources import at
        least one of them, otherwise an empty list. A pod named like a
        package of the plugin's own pubspec is another plugin, not a pod.
    """
    podspec = getattr(apple, "macos_podspec", None)
    pods = getattr(podspec, "dependencies", []) if podspec else []
    if not pods or not apple.macos_srcs or getattr(ctx.attr, "plugin_native_deps", None):
        return []
    for directory in ("macos/", "darwin/"):
        if ctx.path(directory + plugin + "/Package.swift").exists:
            return []
    pubspec = ctx.read("pubspec.yaml") if ctx.path("pubspec.yaml").exists else ""
    pods = [pod for pod in pods if "\n  %s:" % pod not in pubspec]
    if not macos_imported_pods(plugin, pods, _macos_sources(ctx, apple.macos_srcs)):
        return []
    return pods
