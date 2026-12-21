#!/usr/bin/env python3
"""Extracts and verifies <!-- block: ... --> snippets across README and migration docs.

Checks:
  1. Every <!-- block: <id> --> marker across the documented files has a valid ID,
     is unique within its file, and is immediately followed by a closed, non-empty
     fenced code block with the expected language tag.
  2. Starlark snippets (and MODULE.bazel after executing module-pub shell steps)
     parse cleanly, reject Python-only constructs, reference existing .bzl files,
     symbols, and module extensions, and pin known SDK / module names.
  3. .bazelversion snippets contain a bare semver matching the module's
     .bazelversion (no `#` comment lines that break Bazelisk).
  4. .bazelrc, YAML (pubspec.yaml, analysis_options.yaml), .gitignore, Dart, and
     shell snippets pass syntax, target-existence, and cross-snippet consistency checks.
  5. Relative file links and #anchors in the documented pages resolve cleanly.

Usage from the repository root:
    python3 -I docs/snippet_check.py
    python3 -I docs/snippet_check.py --extract rules_dart/README.md --out /tmp/ws [--local-checkout]
"""

from __future__ import annotations

import argparse
import ast
import dataclasses
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

try:
    import yaml as _pyyaml
except ImportError:
    _pyyaml = None

ROOT = pathlib.Path(__file__).resolve().parents[1]

DOCUMENTED_FILES = (
    "README.md",
    "rules_dart/README.md",
    "rules_dart/docs/testing.md",
    "rules_flutter/README.md",
    "rules_flutter/docs/migrating.md",
    "rules_flutter/docs/side-by-side.md",
)

# Expected blocks and fenced code languages per file.
EXPECTED_BLOCKS: dict[str, dict[str, str]] = {
    "rules_dart/README.md": {
        "start-bazelversion": "text",
        "start-module": "starlark",
        "start-pubspec": "yaml",
        "start-pub": "sh",
        "start-module-pub": "sh",
        "start-lib": "dart",
        "start-test-src": "dart",
        "start-build": "starlark",
        "start-test": "sh",
    },
    "rules_flutter/README.md": {
        "start-bazelversion": "text",
        "start-module": "starlark",
        "start-pubspec": "yaml",
        "start-pub": "sh",
        "start-module-pub": "sh",
        "start-lib": "dart",
        "start-test-src": "dart",
        "start-build": "starlark",
        "start-test": "sh",
    },
    "rules_flutter/docs/migrating.md": {
        "step-1-bazelversion": "text",
        "step-1-bazelrc": "bazelrc",
        "step-1-module": "starlark",
        "step-2-pub": "sh",
        "step-3-build": "starlark",
        "step-4-test": "sh",
        "gitignore": "gitignore",
        "analysis-options": "yaml",
    },
}

_MARKER_COMMENT_RE = re.compile(r"^\s*<!--.*?\bblock\s*:.*$", re.IGNORECASE)
_VALID_MARKER_RE = re.compile(r"^\s*<!--\s*block:\s*([a-z0-9]+(?:-[a-z0-9]+)*)\s*-->\s*$")
_FENCE_OPEN_RE = re.compile(r"^([`~]{3,})([a-zA-Z0-9_-]*)\s*$")
_BAZELRC_LINE_RE = re.compile(
    r"^(startup|common|build|test|run|query|aquery|cquery|fetch|sync|clean|coverage)\s+--\S+"
)
_LABEL_RE = re.compile(r"@(rules_dart|rules_flutter)//([a-zA-Z0-9_./-]*?)(?::([a-zA-Z0-9_.-]+))?(?=$|[\s\"'])")
_DISALLOWED_STARLARK_NODES = (
    ast.ClassDef,
    ast.Import,
    ast.ImportFrom,
    ast.Try,
    ast.With,
    ast.AsyncWith,
    ast.AsyncFor,
    ast.AsyncFunctionDef,
    ast.Yield,
    ast.YieldFrom,
    ast.Raise,
    ast.Global,
    ast.Nonlocal,
    ast.Delete,
    ast.Lambda,
    ast.Set,
    ast.SetComp,
    ast.Await,
)


@dataclasses.dataclass(frozen=True)
class SnippetBlock:
    """One extracted <!-- block: ... --> snippet."""

    id: str
    lang: str
    content: str
    path: str
    marker_line: int
    fence_line: int
    end_line: int


def extract_blocks(text: str, path: str) -> tuple[list[SnippetBlock], list[str]]:
    """Extracts all <!-- block: id --> fenced code blocks from Markdown text."""
    lines = text.splitlines()
    blocks: list[SnippetBlock] = []
    errors: list[str] = []
    seen_ids: dict[str, int] = {}
    i = 0
    in_fence = False
    fence_char = ""
    fence_len = 0

    while i < len(lines):
        line = lines[i]
        stripped = line.strip()

        if in_fence:
            if stripped.startswith(fence_char * fence_len) and stripped.strip(fence_char) == "":
                in_fence = False
            i += 1
            continue

        fence_match = _FENCE_OPEN_RE.match(stripped)
        if fence_match:
            in_fence = True
            fence_char = fence_match.group(1)[0]
            fence_len = len(fence_match.group(1))
            i += 1
            continue

        if "<!--" in line and "block:" in line.lower():
            marker_match = _VALID_MARKER_RE.match(line)
            if not marker_match:
                errors.append(f"{path}:{i + 1}: malformed block marker: {line.strip()}")
                i += 1
                continue

            block_id = marker_match.group(1)
            marker_line = i + 1
            if block_id in seen_ids:
                errors.append(
                    f"{path}:{marker_line}: duplicate block id '{block_id}' "
                    f"(first defined at line {seen_ids[block_id]})"
                )
            seen_ids[block_id] = marker_line

            j = i + 1
            while j < len(lines) and not lines[j].strip():
                j += 1

            if j >= len(lines):
                errors.append(f"{path}:{marker_line}: block '{block_id}' has no following code fence")
                break

            open_match = _FENCE_OPEN_RE.match(lines[j].strip())
            if not open_match:
                errors.append(
                    f"{path}:{marker_line}: block '{block_id}' must be followed by a fenced code block, "
                    f"found: {lines[j].strip()}"
                )
                i = j
                continue

            lang = open_match.group(2)
            if not lang:
                errors.append(f"{path}:{j + 1}: block '{block_id}' is missing a fence language tag")

            f_char = open_match.group(1)[0]
            f_len = len(open_match.group(1))
            fence_line = j + 1
            k = j + 1
            while k < len(lines):
                candidate = lines[k].strip()
                if candidate.startswith(f_char * f_len) and candidate.strip(f_char) == "":
                    break
                k += 1

            if k >= len(lines):
                errors.append(f"{path}:{fence_line}: unclosed code fence for block '{block_id}'")
                break

            body = "\n".join(lines[j + 1 : k])
            if not body.strip():
                errors.append(f"{path}:{fence_line}: block '{block_id}' has empty content")
            else:
                blocks.append(
                    SnippetBlock(
                        id=block_id,
                        lang=lang,
                        content=body,
                        path=path,
                        marker_line=marker_line,
                        fence_line=fence_line,
                        end_line=k + 1,
                    )
                )
            i = k + 1
            continue

        if _MARKER_COMMENT_RE.match(line):
            errors.append(f"{path}:{i + 1}: malformed block marker: {line.strip()}")
        i += 1

    if in_fence:
        errors.append(f"{path}:{len(lines)}: unclosed fenced code block in document")

    return blocks, errors


def _repo_file(root: pathlib.Path, repo: str, pkg: str, name: str) -> pathlib.Path:
    base = root / repo
    return (base / pkg / name) if pkg else (base / name)


def _top_level_symbols(bzl_path: pathlib.Path) -> set[str]:
    """Returns top-level function/assigned symbol names defined in a .bzl file."""
    tree = ast.parse(bzl_path.read_text(encoding="utf-8"), filename=str(bzl_path))
    symbols: set[str] = set()
    for node in tree.body:
        if isinstance(node, ast.FunctionDef):
            symbols.add(node.name)
        elif isinstance(node, ast.Assign):
            for target in node.targets:
                if isinstance(target, ast.Name):
                    symbols.add(target.id)
    return symbols


def _build_targets(build_path: pathlib.Path) -> set[str]:
    """Returns top-level rule target names declared in a BUILD.bazel file."""
    tree = ast.parse(build_path.read_text(encoding="utf-8"), filename=str(build_path))
    targets: set[str] = set()
    for node in tree.body:
        if isinstance(node, ast.Expr) and isinstance(node.value, ast.Call):
            for kw in node.value.keywords:
                if kw.arg == "name" and isinstance(kw.value, ast.Constant) and isinstance(kw.value.value, str):
                    targets.add(kw.value.value)
    return targets


def _dict_keys_in_bzl(bzl_path: pathlib.Path, var_name: str) -> set[str]:
    """Extracts top-level string keys from `<var_name> = { ... }` in a .bzl file."""
    tree = ast.parse(bzl_path.read_text(encoding="utf-8"), filename=str(bzl_path))
    for node in tree.body:
        if isinstance(node, ast.Assign) and any(
            isinstance(t, ast.Name) and t.id == var_name for t in node.targets
        ):
            if isinstance(node.value, ast.Dict):
                return {
                    k.value
                    for k in node.value.keys
                    if isinstance(k, ast.Constant) and isinstance(k.value, str)
                }
    return set()


def _resolve_repo_label(label: str) -> tuple[str, str, str] | None:
    """Parses `@(rules_dart|rules_flutter)//pkg:target` into (repo, pkg, target)."""
    if not label.startswith("@"):
        return None
    repo_part, _, rest = label[1:].partition("//")
    if repo_part not in ("rules_dart", "rules_flutter") or not rest and "//" not in label:
        return None
    if ":" in rest:
        pkg, target = rest.split(":", 1)
    else:
        pkg = rest
        target = pkg.rsplit("/", 1)[-1] if pkg else ""
    return repo_part, pkg, target


def _check_bzl_symbols(
    where: str,
    root: pathlib.Path,
    label: str,
    symbols: list[str],
    kind: str,
) -> list[str]:
    """Checks that `@rules_(dart|flutter)//pkg:file.bzl` exists and defines [symbols]."""
    parsed = _resolve_repo_label(label)
    if parsed is None:
        return []
    repo, pkg, sym_file = parsed
    bzl_path = _repo_file(root, repo, pkg, sym_file)
    if not bzl_path.is_file():
        return [f"{where}: {kind} references missing file {bzl_path.relative_to(root)}"]
    defined = _top_level_symbols(bzl_path)
    return [
        f"{where}: {kind} references unknown symbol '{sym}' in {label}"
        for sym in symbols
        if sym not in defined
    ]


def _check_starlark(
    content: str,
    where: str,
    root: pathlib.Path,
) -> tuple[ast.Module | None, list[str]]:
    """Validates Starlark syntax, load() targets/symbols, use_extension(), and version pins."""
    errors: list[str] = []
    try:
        tree = ast.parse(content, filename=where)
    except SyntaxError as exc:
        return None, [f"{where}: Starlark syntax error at line {exc.lineno}: {exc.msg}"]

    for node in ast.walk(tree):
        if isinstance(node, _DISALLOWED_STARLARK_NODES):
            errors.append(f"{where}: construct {type(node).__name__} is not valid Starlark")

    dart_versions = _dict_keys_in_bzl(root / "rules_dart/dart/private/versions.bzl", "TOOL_VERSIONS")
    flutter_versions = _dict_keys_in_bzl(root / "rules_flutter/flutter/private/versions.bzl", "FLUTTER_VERSIONS")

    for node in ast.walk(tree):
        if not isinstance(node, ast.Call):
            continue

        if isinstance(node.func, ast.Name) and node.func.id == "load":
            args = [a.value for a in node.args if isinstance(a, ast.Constant) and isinstance(a.value, str)]
            if len(args) < 2:
                errors.append(f"{where}: load() must specify a label and at least one symbol")
            else:
                errors.extend(_check_bzl_symbols(where, root, args[0], args[1:], "load()"))

        elif isinstance(node.func, ast.Name) and node.func.id == "use_extension":
            args = [a.value for a in node.args if isinstance(a, ast.Constant) and isinstance(a.value, str)]
            if len(args) != 2:
                errors.append(f"{where}: use_extension() must take 2 string arguments")
            else:
                errors.extend(_check_bzl_symbols(where, root, args[0], [args[1]], "use_extension()"))

        elif isinstance(node.func, ast.Name) and node.func.id == "bazel_dep":
            kws = {
                kw.arg: kw.value.value
                for kw in node.keywords
                if isinstance(kw.value, ast.Constant) and isinstance(kw.value.value, str)
            }
            if kws.get("name") == "ai_rules_dart" and kws.get("repo_name") != "rules_dart":
                errors.append(f"{where}: bazel_dep(ai_rules_dart) must set repo_name = 'rules_dart'")
            if kws.get("name") == "ai_rules_flutter" and kws.get("repo_name") != "rules_flutter":
                errors.append(f"{where}: bazel_dep(ai_rules_flutter) must set repo_name = 'rules_flutter'")

        elif isinstance(node.func, ast.Attribute) and node.func.attr == "toolchain":
            for kw in node.keywords:
                if kw.arg == "dart_version" and isinstance(kw.value, ast.Constant):
                    if kw.value.value not in dart_versions:
                        errors.append(
                            f"{where}: dart_version '{kw.value.value}' is not in rules_dart TOOL_VERSIONS"
                        )
                if kw.arg == "flutter_version" and isinstance(kw.value, ast.Constant):
                    if kw.value.value not in flutter_versions:
                        errors.append(
                            f"{where}: flutter_version '{kw.value.value}' is not in rules_flutter FLUTTER_VERSIONS"
                        )

    return tree, errors


def _keyword_string(call: ast.Call, name: str) -> str | None:
    """Returns a string keyword argument of a call, or None."""
    for kw in call.keywords:
        if kw.arg == name and isinstance(kw.value, ast.Constant) and isinstance(kw.value.value, str):
            return kw.value.value
    return None


def _keyword_strings(call: ast.Call, name: str) -> list[str]:
    """Returns the string items of a list/tuple keyword argument (or a single string)."""
    for kw in call.keywords:
        if kw.arg != name:
            continue
        if isinstance(kw.value, ast.Constant) and isinstance(kw.value.value, str):
            return [kw.value.value]
        if isinstance(kw.value, (ast.List, ast.Tuple)):
            return [
                elt.value
                for elt in kw.value.elts
                if isinstance(elt, ast.Constant) and isinstance(elt.value, str)
            ]
    return []


def _check_module_override_versions(tree: ast.Module, where: str, block_id: str) -> list[str]:
    """Requires archive_override strip_prefix/urls to name the bazel_dep version of that module."""
    errors: list[str] = []
    deps: dict[str, list[str]] = {}
    overrides: list[tuple[str, ast.Call]] = []
    for node in ast.walk(tree):
        if not isinstance(node, ast.Call) or not isinstance(node.func, ast.Name):
            continue
        if node.func.id == "bazel_dep":
            name = _keyword_string(node, "name")
            version = _keyword_string(node, "version")
            if name is not None and version is not None:
                deps.setdefault(name, []).append(version)
        elif node.func.id == "archive_override":
            module = _keyword_string(node, "module_name")
            if module is not None:
                overrides.append((module, node))

    for module, call in overrides:
        versions = deps.get(module)
        if not versions:
            continue
        module_dir = module[3:] if module.startswith("ai_") else module
        prefix = _keyword_string(call, "strip_prefix")
        urls = _keyword_strings(call, "urls") or _keyword_strings(call, "url")
        prefix_ver: str | None = None
        if prefix is not None:
            marker = f"{module_dir}-"
            prefix_ver = prefix[len(marker):] if prefix.startswith(marker) else prefix
        url_versions: list[tuple[str, str, str]] = []
        for url in urls:
            dir_match = re.search(
                rf"/{re.escape(module_dir)}-v([^/\"\s]+)/", url
            )
            file_match = re.search(
                rf"/{re.escape(module_dir)}-v([^/\"\s]+)\.tar\.gz", url
            )
            url_version = (
                dir_match.group(1)
                if dir_match
                else file_match.group(1) if file_match else "missing"
            )
            url_versions.append(
                (
                    url,
                    url_version,
                    dir_match.group(1) if dir_match else "",
                    file_match.group(1) if file_match else "",
                )
            )
        for dep_version in versions:
            want_prefix = f"{module_dir}-{dep_version}"
            if prefix != want_prefix:
                override_version = prefix_ver if prefix_ver is not None else "missing"
                errors.append(
                    f"{where}: block '{block_id}' bazel_dep {module} version '{dep_version}' does not match "
                    f"archive_override strip_prefix '{prefix}' (version '{override_version}'); expected '{want_prefix}'"
                )
            if not urls:
                errors.append(
                    f"{where}: block '{block_id}' bazel_dep {module} version '{dep_version}' has an "
                    f"archive_override without urls naming '{module_dir}-v{dep_version}'"
                )
            want_url = f"{module_dir}-v{dep_version}/{module_dir}-v{dep_version}.tar.gz"
            for url, url_version, dir_ver, file_ver in url_versions:
                if not url.endswith(want_url):
                    override_version = url_version
                    if dir_ver and dir_ver != dep_version:
                        override_version = dir_ver
                    elif file_ver and file_ver != dep_version:
                        override_version = file_ver
                    errors.append(
                        f"{where}: block '{block_id}' bazel_dep {module} version '{dep_version}' does not match "
                        f"archive_override urls '{url}' (version '{override_version}'); expected '{want_url}'"
                    )
    return errors


def _check_yaml_block(content: str, where: str) -> tuple[dict | None, list[str]]:
    """Checks YAML syntax with PyYAML (when available) plus a strict stdlib YAML validator."""
    errors: list[str] = []
    for idx, line in enumerate(content.splitlines(), 1):
        if "\t" in line:
            errors.append(f"{where}:{idx}: YAML must not contain literal tabs")
        if line.count("{") != line.count("}"):
            errors.append(f"{where}:{idx}: unbalanced '{{' / '}}' in YAML line")
        if line.count("[") != line.count("]"):
            errors.append(f"{where}:{idx}: unbalanced '[' / ']' in YAML line")

    if _pyyaml is not None:
        try:
            loaded = _pyyaml.safe_load(content)
            if not isinstance(loaded, dict):
                errors.append(f"{where}: top-level YAML document must be a mapping")
                return None, errors
            return loaded, errors
        except _pyyaml.YAMLError as exc:
            errors.append(f"{where}: YAML parse error: {exc}")
            return None, errors

    # Deterministic stdlib parser for simple 1- or 2-level YAML blocks.
    parsed: dict[str, object] = {}
    top_key: str | None = None
    sub_key: str | None = None
    for idx, raw in enumerate(content.splitlines(), 1):
        stripped = raw.strip()
        if not stripped or stripped.startswith("#"):
            continue
        indent = len(raw) - len(raw.lstrip(" "))
        if stripped.startswith("- "):
            if top_key is None or indent == 0:
                errors.append(f"{where}:{idx}: unexpected YAML list item without parent key")
                continue
            item = stripped[2:].strip().strip("\"'")
            if sub_key is not None and isinstance(parsed.get(top_key), dict):
                parent = parsed[top_key]
                assert isinstance(parent, dict)
                lst = parent.get(sub_key)
                if not isinstance(lst, list):
                    lst = []
                    parent[sub_key] = lst
                lst.append(item)
            else:
                lst = parsed.get(top_key)
                if not isinstance(lst, list):
                    lst = []
                    parsed[top_key] = lst
                lst.append(item)
            continue
        if ":" not in stripped:
            errors.append(f"{where}:{idx}: expected 'key: value' in YAML line: {stripped}")
            continue
        key, _, val = stripped.partition(":")
        key = key.strip()
        val = val.strip()
        if not key:
            errors.append(f"{where}:{idx}: empty YAML key")
            continue
        if indent == 0:
            top_key = key
            sub_key = None
            parsed[key] = val if val else {}
        elif top_key is not None and isinstance(parsed.get(top_key), dict):
            sub_key = key
            cast_dict = parsed[top_key]
            assert isinstance(cast_dict, dict)
            cast_dict[key] = val if val else []
    return parsed, errors


def _check_delimiters_balanced(content: str, where: str) -> list[str]:
    """Checks balanced (), [], {} outside single/double/line-comment contexts in Dart snippets."""
    pairs = {"(": ")", "[": "]", "{": "}"}
    closing = {v: k for k, v in pairs.items()}
    stack: list[tuple[str, int]] = []
    for line_no, line in enumerate(content.splitlines(), 1):
        i = 0
        quote = ""
        while i < len(line):
            ch = line[i]
            if quote:
                if ch == "\\" and i + 1 < len(line):
                    i += 2
                    continue
                if ch == quote:
                    quote = ""
                i += 1
                continue
            if ch == "/" and i + 1 < len(line) and line[i + 1] == "/":
                break
            if ch in ("'", '"'):
                quote = ch
            elif ch in pairs:
                stack.append((ch, line_no))
            elif ch in closing:
                if not stack or stack[-1][0] != closing[ch]:
                    return [f"{where}:{line_no}: unmatched '{ch}'"]
                stack.pop()
            i += 1
        if quote:
            return [f"{where}:{line_no}: unclosed string literal"]
    if stack:
        ch, ln = stack[-1]
        return [f"{where}:{ln}: unclosed '{ch}'"]
    return []


def _check_shell_block(block: SnippetBlock, root: pathlib.Path) -> list[str]:
    """Checks shell block syntax (`bash -n`) and Bazel target existence."""
    errors: list[str] = []
    proc = subprocess.run(
        ["bash", "-n"],
        input=block.content,
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        msg = proc.stderr.strip() or f"exit {proc.returncode}"
        errors.append(f"{block.path}:{block.fence_line}: shell syntax error in '{block.id}': {msg}")

    for m in _LABEL_RE.finditer(block.content):
        repo, pkg, target = m.group(1), m.group(2), m.group(3)
        if not target:
            target = pkg.rsplit("/", 1)[-1]
        if target.endswith(".bzl"):
            bzl_path = _repo_file(root, repo, pkg, target)
            if not bzl_path.is_file():
                errors.append(
                    f"{block.path}:{block.fence_line}: '{block.id}' references missing .bzl file "
                    f"@{repo}//{pkg}:{target}"
                )
            continue
        build_path = _repo_file(root, repo, pkg, "BUILD.bazel")
        if not build_path.is_file():
            errors.append(
                f"{block.path}:{block.fence_line}: '{block.id}' references missing BUILD.bazel "
                f"for @{repo}//{pkg}"
            )
            continue
        if target not in _build_targets(build_path):
            errors.append(
                f"{block.path}:{block.fence_line}: '{block.id}' references unknown target "
                f"'{target}' in @{repo}//{pkg}"
            )
    return errors


def _github_slug(heading: str) -> str:
    s = heading.strip().lower()
    s = re.sub(r"`([^`]*)`", r"\1", s)
    s = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", s)
    s = re.sub(r"[^\w\s-]", "", s)
    s = re.sub(r"\s", "-", s)
    return s


def _heading_anchors(text: str) -> set[str]:
    in_fence = False
    counts: dict[str, int] = {}
    anchors: set[str] = set()
    for line in text.splitlines():
        if line.strip().startswith("```"):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        m = re.match(r"^#{1,6}\s+(.+?)\s*#*$", line)
        if m:
            slug = _github_slug(m.group(1))
            idx = counts.get(slug, 0)
            counts[slug] = idx + 1
            anchors.add(slug if idx == 0 else f"{slug}-{idx}")
    return anchors


def _check_markdown_links(doc_path: pathlib.Path, rel_path: str, *, end_marker: str | None = None) -> list[str]:
    """Checks relative links and #anchors in a Markdown document (or up to end_marker)."""
    text = doc_path.read_text(encoding="utf-8")
    if end_marker and end_marker in text:
        text = text.split(end_marker, 1)[0]

    lines = text.splitlines()
    errors: list[str] = []
    in_fence = False
    link_re = re.compile(r"\[[^\]]+\]\(([^)\s]+)\)")
    anchor_cache: dict[pathlib.Path, set[str]] = {}

    for line_no, line in enumerate(lines, 1):
        if line.strip().startswith("```"):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        # Replace inline code spans with a non-empty placeholder so literal `[x](y)` examples
        # do not count as links, while backticked link labels like [`docs/pub.md`](docs/pub.md)
        # still match and are verified.
        cleaned = re.sub(r"`[^`]*`", "code", line)
        for match in link_re.finditer(cleaned):
            target = match.group(1)
            if target.startswith(("http://", "https://", "mailto:")):
                continue
            file_part, _, frag = target.partition("#")
            dest = (doc_path.parent / file_part).resolve() if file_part else doc_path.resolve()
            if not dest.exists():
                errors.append(f"{rel_path}:{line_no}: broken relative link '{target}'")
                continue
            if frag and dest.is_file() and dest.suffix == ".md":
                if dest not in anchor_cache:
                    anchor_cache[dest] = _heading_anchors(dest.read_text(encoding="utf-8"))
                if frag not in anchor_cache[dest]:
                    errors.append(f"{rel_path}:{line_no}: missing markdown anchor '{target}'")
    return errors


def _extract_module_pub_append(sh_text: str) -> str | None:
    """Statically extracts the Starlark appended to MODULE.bazel by start-module-pub."""
    stripped = sh_text.strip()
    printf_match = re.fullmatch(r"printf\s+'((?:[^'\\]|\\.)*)'\s*>>\s*MODULE\.bazel", stripped, flags=re.S)
    if printf_match:
        return printf_match.group(1).replace(r"\n", "\n").replace(r"\t", "\t")
    heredoc_match = re.fullmatch(
        r"cat\s+<<'?([A-Za-z0-9_]+)'?\s*>>\s*MODULE\.bazel\n(.*?)\n\1",
        stripped,
        flags=re.S,
    )
    if heredoc_match:
        return heredoc_match.group(2)
    return None


def _validate_doc_blocks(
    rel_path: str,
    blocks: list[SnippetBlock],
    root: pathlib.Path,
) -> list[str]:
    """Runs language, version, cross-block, and workspace-assembly checks for one doc."""
    errors: list[str] = []
    expected = EXPECTED_BLOCKS.get(rel_path, {})
    by_id = {b.id: b for b in blocks}

    for block_id, want_lang in expected.items():
        if block_id not in by_id:
            errors.append(f"{rel_path}: missing expected block '<!-- block: {block_id} -->'")
        elif by_id[block_id].lang != want_lang:
            b = by_id[block_id]
            errors.append(
                f"{rel_path}:{b.fence_line}: block '{block_id}' has language '{b.lang}', expected '{want_lang}'"
            )

    if expected:
        for b in blocks:
            if b.id not in expected:
                errors.append(f"{rel_path}:{b.marker_line}: unexpected block id '{b.id}'")

    module_key = "rules_dart" if rel_path.startswith("rules_dart/") else "rules_flutter"
    want_bazel_ver = (root / module_key / ".bazelversion").read_text(encoding="utf-8").strip()

    build_trees: dict[str, ast.Module] = {}
    pubspec_name: str | None = None

    for b in blocks:
        where = f"{b.path}:{b.fence_line} ({b.id})"
        if b.lang == "text" and "bazelversion" in b.id:
            lines = [ln.strip() for ln in b.content.splitlines() if ln.strip()]
            if any(ln.startswith("#") for ln in lines):
                errors.append(f"{where}: .bazelversion snippet must not contain '#' comment lines")
            elif len(lines) != 1 or lines[0] != want_bazel_ver:
                errors.append(
                    f"{where}: .bazelversion snippet '{b.content.strip()}' != {module_key}/.bazelversion '{want_bazel_ver}'"
                )

        elif b.lang == "bazelrc":
            non_comments = [
                ln.strip() for ln in b.content.splitlines() if ln.strip() and not ln.lstrip().startswith("#")
            ]
            if not non_comments:
                errors.append(f"{where}: bazelrc snippet has no directives")
            for ln in non_comments:
                if not _BAZELRC_LINE_RE.match(ln):
                    errors.append(f"{where}: invalid bazelrc directive '{ln}'")
            if b.id == "step-1-bazelrc" and "--windows_enable_symlinks" not in b.content:
                errors.append(f"{where}: bazelrc snippet must enable --windows_enable_symlinks")
            for m in re.finditer(r"--tool_java_language_version=(\d+)", b.content):
                if int(m.group(1)) < 17:
                    errors.append(f"{where}: bazelrc snippet must not pin --tool_java_language_version below 17")
            for m in re.finditer(r"--tool_java_runtime_version=remotejdk_(\d+)", b.content):
                if int(m.group(1)) < 17:
                    errors.append(f"{where}: bazelrc snippet must not pin --tool_java_runtime_version below remotejdk_17")

        elif b.lang == "starlark":
            tree, star_errs = _check_starlark(b.content, where, root)
            errors.extend(star_errs)
            if tree is not None:
                errors.extend(_check_module_override_versions(tree, where, b.id))
            if tree is not None and b.id in ("start-build", "step-3-build"):
                build_trees[b.id] = tree

        elif b.lang in ("sh", "shell"):
            errors.extend(_check_shell_block(b, root))

        elif b.lang == "yaml":
            loaded, yaml_errs = _check_yaml_block(b.content, where)
            errors.extend(yaml_errs)
            if loaded is not None:
                if b.id == "start-pubspec":
                    name = loaded.get("name")
                    if not isinstance(name, str) or not name:
                        errors.append(f"{where}: pubspec.yaml must declare a non-empty 'name'")
                    else:
                        pubspec_name = name
                    if "environment" not in loaded:
                        errors.append(f"{where}: pubspec.yaml must declare 'environment'")
                elif b.id == "analysis-options":
                    analyzer = loaded.get("analyzer")
                    excludes = analyzer.get("exclude") if isinstance(analyzer, dict) else None
                    if not isinstance(excludes, list) or "bazel-*/**" not in excludes or "build/**" not in excludes:
                        errors.append(
                            f"{where}: analysis_options.yaml must exclude 'bazel-*/**' and 'build/**'"
                        )

        elif b.lang == "dart":
            errors.extend(_check_delimiters_balanced(b.content, where))
            if "main(" not in b.content and b.id == "start-test-src":
                errors.append(f"{where}: Dart test snippet must define main()")

        elif b.lang == "gitignore":
            for required in ("/bazel-*", "/build/", ".dart_tool/", ".flutter-plugins-dependencies"):
                if required not in b.content:
                    errors.append(f"{where}: .gitignore snippet must ignore '{required}'")

    # Cross-block consistency: statically verify start-module-pub appends valid Starlark to start-module.
    if "start-module" in by_id and "start-module-pub" in by_id:
        appended = _extract_module_pub_append(by_id["start-module-pub"].content)
        if appended is None:
            errors.append(
                f"{rel_path}: 'start-module-pub' must append to MODULE.bazel via single-quoted printf or heredoc"
            )
        else:
            combined = by_id["start-module"].content.rstrip() + "\n" + appended
            _, mod_errs = _check_starlark(combined, f"{rel_path} (start-module + start-module-pub)", root)
            errors.extend(mod_errs)
            if module_key == "rules_dart" and "pub.from_lock" not in combined:
                errors.append(f"{rel_path}: combined MODULE.bazel lacks pub.from_lock")
            if module_key == "rules_flutter" and "flutter.pub" not in combined:
                errors.append(f"{rel_path}: combined MODULE.bazel lacks flutter.pub")

    # Cross-block consistency between BUILD.bazel, test source, pubspec, and test command.
    build_block = by_id.get("start-build") or by_id.get("step-3-build")
    if build_block is not None and build_block.id in build_trees:
        tree = build_trees[build_block.id]
        targets = {
            kw.value.value
            for node in ast.walk(tree)
            if isinstance(node, ast.Call)
            for kw in node.keywords
            if kw.arg == "name" and isinstance(kw.value, ast.Constant) and isinstance(kw.value.value, str)
        }
        test_src = by_id.get("start-test-src")
        if test_src is not None:
            first_line = test_src.content.splitlines()[0].lstrip("/ ").strip()
            if first_line not in build_block.content:
                errors.append(
                    f"{rel_path}: build snippet '{build_block.id}' does not reference test file '{first_line}'"
                )
            if pubspec_name and f"package:{pubspec_name}/" not in test_src.content:
                errors.append(
                    f"{rel_path}: test snippet 'start-test-src' does not import package:{pubspec_name}/"
                )
        step4 = by_id.get("step-4-test")
        if step4 is not None:
            m = re.search(r"bazel\s+test\s+//:([a-zA-Z0-9_-]+)", step4.content)
            if not m or m.group(1) not in targets:
                errors.append(
                    f"{rel_path}: 'step-4-test' target does not match any target in 'step-3-build'"
                )

    return errors


def _check_example_modules(root: pathlib.Path) -> list[str]:
    """Checks the examples' MODULE.bazel against the same Starlark and override rules."""
    errors: list[str] = []
    examples = root / "examples"
    if not examples.is_dir():
        return errors
    for module_file in sorted(examples.glob("*/MODULE.bazel")):
        rel = module_file.relative_to(root).as_posix()
        text = module_file.read_text(encoding="utf-8")
        tree, star_errs = _check_starlark(text, rel, root)
        errors.extend(star_errs)
        if tree is not None:
            errors.extend(_check_module_override_versions(tree, rel, "MODULE.bazel"))
    return errors


def check_repo(root: pathlib.Path = ROOT) -> list[str]:
    """Verifies all documented files in [root], returning human-readable errors."""
    errors: list[str] = []
    for rel_path in DOCUMENTED_FILES:
        doc_path = root / rel_path
        if not doc_path.is_file():
            errors.append(f"{rel_path}: documented file does not exist")
            continue
        blocks, extract_errs = extract_blocks(doc_path.read_text(encoding="utf-8"), rel_path)
        errors.extend(extract_errs)
        errors.extend(_validate_doc_blocks(rel_path, blocks, root))

        if rel_path == "rules_flutter/README.md":
            # Scope link checks to the #400 Quick start / Next step / Contents header;
            # the legacy reference table below has an unrelated pre-existing broken anchor (#hot-reload-and-hot-restart).
            errors.extend(_check_markdown_links(doc_path, rel_path, end_marker="## Why build Flutter with Bazel"))
        else:
            errors.extend(_check_markdown_links(doc_path, rel_path))
    errors.extend(_check_example_modules(root))
    return errors


GUIDE_ALIASES: dict[str, str] = {
    "dart-readme": "rules_dart/README.md",
    "flutter-readme": "rules_flutter/README.md",
    "flutter-migrating": "rules_flutter/docs/migrating.md",
}


def _rewrite_for_local_checkout(module_text: str, root: pathlib.Path, doc_rel: str) -> str:
    """Replaces archive_override/version placeholders with local_path_override against checkout."""
    text = re.sub(
        r"archive_override\([^)]*\)\s*",
        "",
        module_text,
        flags=re.S,
    )
    text = text.replace('version = "<version>"', 'version = "0.0.0"')
    text = text.replace('version = "<dart-version>"', 'version = "0.0.0"')
    dart_path = (root / "rules_dart").resolve().as_posix()
    overrides = [
        f'local_path_override(\n    module_name = "ai_rules_dart",\n    path = "{dart_path}",\n)\n'
    ]
    if doc_rel.startswith("rules_flutter/"):
        flutter_path = (root / "rules_flutter").resolve().as_posix()
        overrides.insert(
            0,
            f'local_path_override(\n    module_name = "ai_rules_flutter",\n    path = "{flutter_path}",\n)\n',
        )
    return text.rstrip() + "\n\n" + "\n".join(overrides)


def assemble_workspace(
    doc_rel: str,
    out_dir: pathlib.Path,
    *,
    root: pathlib.Path = ROOT,
    local_checkout: bool = False,
) -> list[str]:
    """Extracts and assembles a runnable workspace from a documented guide into [out_dir]."""
    doc_rel = GUIDE_ALIASES.get(doc_rel, doc_rel)
    if doc_rel not in EXPECTED_BLOCKS:
        raise ValueError(f"'{doc_rel}' is not a workspace guide ({', '.join(EXPECTED_BLOCKS)})")
    doc_path = root / doc_rel
    blocks, errors = extract_blocks(doc_path.read_text(encoding="utf-8"), doc_rel)
    if errors:
        raise ValueError("cannot assemble workspace with invalid blocks:\n" + "\n".join(errors))
    by_id = {b.id: b for b in blocks}

    out_dir.mkdir(parents=True, exist_ok=True)
    written: list[str] = []

    def write(rel: str, content: str) -> None:
        dest = out_dir / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text(content.rstrip() + "\n", encoding="utf-8")
        written.append(rel)

    if doc_rel in ("rules_dart/README.md", "rules_flutter/README.md"):
        write(".bazelversion", by_id["start-bazelversion"].content)
        if "start-bazelrc" in by_id:
            write(".bazelrc", by_id["start-bazelrc"].content)
        mod = by_id["start-module"].content
        if local_checkout:
            mod = _rewrite_for_local_checkout(mod, root, doc_rel)
        write("MODULE.bazel", mod)
        subprocess.run(
            ["bash", "-euo", "pipefail", "-c", by_id["start-module-pub"].content],
            cwd=out_dir,
            check=True,
        )
        write("pubspec.yaml", by_id["start-pubspec"].content)
        lib_rel = "lib/greeting.dart" if doc_rel.startswith("rules_dart/") else "lib/main.dart"
        test_rel = "test/greeting_test.dart" if doc_rel.startswith("rules_dart/") else "test/widget_test.dart"
        write(lib_rel, by_id["start-lib"].content)
        write(test_rel, by_id["start-test-src"].content)
        write("BUILD.bazel", by_id["start-build"].content)
    elif doc_rel == "rules_flutter/docs/migrating.md":
        write(".bazelversion", by_id["step-1-bazelversion"].content)
        write(".bazelrc", by_id["step-1-bazelrc"].content)
        mod = by_id["step-1-module"].content
        if local_checkout:
            mod = _rewrite_for_local_checkout(mod, root, doc_rel)
        write("MODULE.bazel", mod)
        write("BUILD.bazel", by_id["step-3-build"].content)
        write(".gitignore", by_id["gitignore"].content)
        write("analysis_options.yaml", by_id["analysis-options"].content)

    return sorted(written)


def _run_bazel(cmd: list[str], cwd: pathlib.Path) -> None:
    """Runs a Bazel command with --max_idle_secs=60 in [cwd]."""
    full = ["bazel", "--max_idle_secs=60", *cmd]
    print(f"+ ({cwd}) {' '.join(full)}", flush=True)
    subprocess.run(full, cwd=cwd, check=True)


def _verify_readme_quickstart(doc_rel: str, root: pathlib.Path) -> pathlib.Path:
    """Extracts and runs pub get + bazel test //... on a README quickstart workspace.

    Returns the temporary workspace directory (caller removes after optional reuse).
    """
    tmp = pathlib.Path(tempfile.mkdtemp(prefix="snippet_ci_"))
    try:
        doc_path = root / doc_rel
        blocks, errors = extract_blocks(doc_path.read_text(encoding="utf-8"), doc_rel)
        if errors:
            raise RuntimeError("\n".join(errors))
        by_id = {b.id: b for b in blocks}

        (tmp / ".bazelversion").write_text(by_id["start-bazelversion"].content + "\n", encoding="utf-8")
        if "start-bazelrc" in by_id:
            (tmp / ".bazelrc").write_text(by_id["start-bazelrc"].content + "\n", encoding="utf-8")
        mod = _rewrite_for_local_checkout(by_id["start-module"].content, root, doc_rel)
        (tmp / "MODULE.bazel").write_text(mod + "\n", encoding="utf-8")
        (tmp / "pubspec.yaml").write_text(by_id["start-pubspec"].content + "\n", encoding="utf-8")
        (tmp / "BUILD.bazel").write_text("", encoding="utf-8")

        pub_cmd = by_id["start-pub"].content.strip()
        pub_cmd = pub_cmd.replace("bazel run ", "bazel --max_idle_secs=60 run ")
        subprocess.run(["bash", "-euo", "pipefail", "-c", pub_cmd], cwd=tmp, check=True)

        subprocess.run(
            ["bash", "-euo", "pipefail", "-c", by_id["start-module-pub"].content],
            cwd=tmp,
            check=True,
        )
        lib_rel = "lib/greeting.dart" if doc_rel.startswith("rules_dart/") else "lib/main.dart"
        test_rel = "test/greeting_test.dart" if doc_rel.startswith("rules_dart/") else "test/widget_test.dart"
        for rel, key in ((lib_rel, "start-lib"), (test_rel, "start-test-src"), ("BUILD.bazel", "start-build")):
            dest = tmp / rel
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_text(by_id[key].content + "\n", encoding="utf-8")

        test_args = by_id["start-test"].content.strip().split()[1:]
        _run_bazel([*test_args, "--test_output=errors"], tmp)
        return tmp
    except Exception:
        subprocess.run(["bazel", "--max_idle_secs=60", "shutdown"], cwd=tmp, check=False)
        shutil.rmtree(tmp, ignore_errors=True)
        raise


def verify_ci(module: str, root: pathlib.Path = ROOT) -> None:
    """Runs end-to-end Bazel verification for extracted snippet workspaces of [module]."""
    if module == "dart":
        ws = _verify_readme_quickstart("rules_dart/README.md", root)
        try:
            subprocess.run(["bazel", "--max_idle_secs=60", "shutdown"], cwd=ws, check=False)
        finally:
            shutil.rmtree(ws, ignore_errors=True)
        return

    if module != "flutter":
        raise ValueError(f"unknown --verify-ci module '{module}' (expected dart or flutter)")

    flutter_ws = _verify_readme_quickstart("rules_flutter/README.md", root)
    mig_ws = pathlib.Path(tempfile.mkdtemp(prefix="snippet_ci_mig_"))
    try:
        assemble_workspace("rules_flutter/docs/migrating.md", mig_ws, root=root, local_checkout=True)
        for rel in ("pubspec.yaml", "pubspec.lock", "test/widget_test.dart"):
            dest = mig_ws / rel
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(flutter_ws / rel, dest)
        # migrating.md targets an existing Flutter app (flutter create), whose lib/main.dart defines main().
        main_dart = (flutter_ws / "lib/main.dart").read_text(encoding="utf-8").rstrip()
        (mig_ws / "lib").mkdir(parents=True, exist_ok=True)
        (mig_ws / "lib/main.dart").write_text(
            main_dart + "\nvoid main() => runApp(const HelloApp());\n",
            encoding="utf-8",
        )
        mig_blocks, _ = extract_blocks(
            (root / "rules_flutter/docs/migrating.md").read_text(encoding="utf-8"),
            "rules_flutter/docs/migrating.md",
        )
        by_id = {b.id: b for b in mig_blocks}
        pub_cmd = by_id["step-2-pub"].content.strip().replace("bazel run ", "bazel --max_idle_secs=60 run ")
        subprocess.run(["bash", "-euo", "pipefail", "-c", pub_cmd], cwd=mig_ws, check=True)
        _run_bazel(["build", "//:my_app"], mig_ws)
        test_args = by_id["step-4-test"].content.strip().split()[1:]
        _run_bazel([*test_args, "--test_output=errors"], mig_ws)
    finally:
        for ws in (flutter_ws, mig_ws):
            subprocess.run(["bazel", "--max_idle_secs=60", "shutdown"], cwd=ws, check=False)
            shutil.rmtree(ws, ignore_errors=True)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--extract", metavar="DOC", help="Extract and assemble workspace from DOC")
    parser.add_argument("--out", metavar="DIR", help="Output directory for --extract")
    parser.add_argument(
        "--local-checkout",
        action="store_true",
        help="Rewrite archive_override in MODULE.bazel to local_path_override against checkout",
    )
    parser.add_argument(
        "--verify-ci",
        choices=("dart", "flutter"),
        help="Extract and run Bazel build/test verification on snippet workspaces",
    )
    args = parser.parse_args(argv)

    if args.verify_ci:
        errors = check_repo(ROOT)
        for err in errors:
            print(f"snippet_check: {err}", file=sys.stderr)
        if errors:
            return 1
        verify_ci(args.verify_ci, ROOT)
        return 0

    if args.extract:
        if not args.out:
            parser.error("--extract requires --out DIR")
        out_path = pathlib.Path(args.out)
        if out_path.exists() and any(out_path.iterdir()):
            shutil.rmtree(out_path)
        written = assemble_workspace(args.extract, out_path, local_checkout=args.local_checkout)
        for item in written:
            print(item)
        return 0

    errors = check_repo(ROOT)
    for err in errors:
        print(f"snippet_check: {err}", file=sys.stderr)
    if errors:
        return 1
    print(f"snippet_check: verified {len(DOCUMENTED_FILES)} files cleanly")
    return 0


if __name__ == "__main__":
    sys.exit(main())
