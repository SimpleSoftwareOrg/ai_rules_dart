#!/usr/bin/env python3
"""Keeps docs/SUPPORT.md equal to the code it describes.

The page's tables name the Flutter lines and releases, the Dart versions, the
defaults, the lowest Bazel, the Android Gradle plugin range of each Flutter line
and the lowest Apple targets. This test reads the same facts from the files that
decide them and fails, naming both values, when one differs:

- rules_flutter/flutter/private/versions.bzl (`FLUTTER_VERSIONS`)
- rules_flutter/flutter/private/sdk_lines.bzl (`FLUTTER_SDK_LINES`)
- rules_flutter/flutter/private/constants.bzl (the lowest iOS and macOS)
- rules_dart/dart/private/versions.bzl (`TOOL_VERSIONS`)
- rules_dart/dart/private/dart_analyzer_summary.bzl (`ANALYZER_MIN_LANGUAGE_VERSION`, `ANALYZER_MAX_LANGUAGE_VERSION`)
- `bazel_compatibility` and the default toolchain in both MODULE.bazel files

The Android Gradle plugin pair of each line in sdk_lines.bzl must also be what
CI builds: the oldest and the newest `tools.agp` of the `android_model.json`
pins in the e2e workspaces of rules_flutter that build on that line (the
default line, or the line their `flutter.toolchain` names). Workspaces named
`*_red` hold refusal fixtures, builds meant to fail, and are left out, as is
`android_agp812`, which builds the experimental, unsupported plugin 8 on 3.50.

It also checks that every row of a table with a `State` column has one of the
three states, and that the READMEs link the page.

Run from the repository root: `python3 -I docs/support_test.py` (the
`support-page-test` hook of .pre-commit-config.yaml). Standard library only.
"""

import json
import os
import re
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

PAGE = "docs/SUPPORT.md"
FLUTTER_VERSIONS = "rules_flutter/flutter/private/versions.bzl"
SDK_LINES = "rules_flutter/flutter/private/sdk_lines.bzl"
CONSTANTS = "rules_flutter/flutter/private/constants.bzl"
DART_VERSIONS = "rules_dart/dart/private/versions.bzl"
ANALYZER_SUMMARY = "rules_dart/dart/private/dart_analyzer_summary.bzl"
DART_MODULE = "rules_dart/MODULE.bazel"
FLUTTER_MODULE = "rules_flutter/MODULE.bazel"
READMES = ("README.md", "rules_dart/README.md", "rules_flutter/README.md")
INPUTS = (PAGE, FLUTTER_VERSIONS, SDK_LINES, CONSTANTS, DART_VERSIONS, ANALYZER_SUMMARY, DART_MODULE, FLUTTER_MODULE) + READMES
FLUTTER_E2E = "rules_flutter/e2e"
EXPERIMENTAL_E2E = ("android_agp812",)

STATES = ("tested", "listed, not tested", "not supported")
VERSION = r"\d+\.\d+\.\d+"
PINNED_ENGINE = "pinned analyzer worker"
FALLBACK_ENGINE = "stock SDK dart analyze fallback"


def read_inputs(root=ROOT):
    """Every file the check reads, by its path from the repository root."""
    paths = list(INPUTS)
    e2e = os.path.join(root, FLUTTER_E2E)
    for name in sorted(os.listdir(e2e)):
        ws = os.path.join(e2e, name)
        if name.endswith("_red") or name in EXPERIMENTAL_E2E or not all(os.path.isfile(os.path.join(ws, f)) for f in ("MODULE.bazel", "e2e.yaml")):
            continue
        paths.append("%s/%s/MODULE.bazel" % (FLUTTER_E2E, name))
        # os.walk does not follow links, so the bazel-* output links are not entered.
        for dirpath, dirnames, filenames in os.walk(ws):
            dirnames[:] = sorted(d for d in dirnames if not os.path.isfile(os.path.join(dirpath, d, "MODULE.bazel")))
            if "android_model.json" in filenames:
                paths.append(os.path.relpath(os.path.join(dirpath, "android_model.json"), root).replace(os.sep, "/"))
    files = {}
    for path in paths:
        with open(os.path.join(root, path), encoding="utf-8") as f:
            files[path] = f.read()
    return files


def _numbers(version):
    return tuple(int(p) for p in re.findall(r"\d+", version.split("-")[0]))


def e2e_agp(files, default_flutter):
    """{line: (oldest, newest)} of the AGP the e2e pins name, by the line their workspace builds on."""
    found = {}
    for path, text in files.items():
        if not (path.startswith(FLUTTER_E2E + "/") and path.endswith("/android_model.json")):
            continue
        agp = ((json.loads(text).get("tools") or {}).get("agp")) or ""
        if not agp:
            continue
        module = "/".join(path.split("/")[:3]) + "/MODULE.bazel"
        lines = [l for l in files[module].splitlines() if not l.lstrip().startswith("#")]
        pins = re.findall(r'^flutter\.toolchain\(flutter_version = "([^"]+)"\)', "\n".join(lines), re.M)
        version = pins[0] if pins else default_flutter
        found.setdefault(".".join(version.split(".")[:2]), []).append(agp)
    return {line: (min(v, key=_numbers), max(v, key=_numbers)) for line, v in found.items()}


# --- the code ---------------------------------------------------------------


def _dict_block(text, name, path):
    """The lines of the top-level `name = {` ... `}` of a .bzl file."""
    m = re.search(r"^%s = \{\n(.*?)^\}" % re.escape(name), text, re.M | re.S)
    if not m:
        raise ValueError("%s: no top-level %s = {...}" % (path, name))
    return m.group(1)


def _keys(block):
    """The keys of a dict block, at four spaces of indentation, in order."""
    return re.findall(r'^    "([^"]+)":', block, re.M)


def _module_value(text, pattern, path, what):
    """The one non-comment match of `pattern` in a MODULE.bazel."""
    lines = [l for l in text.splitlines() if not l.lstrip().startswith("#")]
    found = re.findall(pattern, "\n".join(lines), re.M)
    if len(found) != 1:
        raise ValueError("%s: expected one %s, found %r" % (path, what, found))
    return found[0]


def code_facts(files):
    """What the code says, as one dict."""
    lines_block = _dict_block(files[SDK_LINES], "FLUTTER_SDK_LINES", SDK_LINES)
    agp = {}
    for line, body in re.findall(r'^    "([^"]+)": struct\((.*?)^    \),', lines_block, re.M | re.S):
        m = re.search(r'android_gradle_plugin = \("([^"]+)", "([^"]+)"\)', body)
        if not m:
            raise ValueError("%s: line %s has no android_gradle_plugin pair" % (SDK_LINES, line))
        agp[line] = (m.group(1), m.group(2))
    floors = {}
    for path in (DART_MODULE, FLUTTER_MODULE):
        floors[path] = _module_value(files[path], r'bazel_compatibility = \[">=(%s)"\]' % VERSION, path, "bazel_compatibility")
    minimum_os = {}
    for os_name in ("IOS", "MACOS"):
        m = re.search(r'^%s_MINIMUM_OS_VERSION = "([^"]+)"' % os_name, files[CONSTANTS], re.M)
        if not m:
            raise ValueError("%s: no %s_MINIMUM_OS_VERSION" % (CONSTANTS, os_name))
        minimum_os[os_name.lower()] = m.group(1)
    analyzer_range = {}
    for bound in ("MIN", "MAX"):
        m = re.search(r'^ANALYZER_%s_LANGUAGE_VERSION = "([^"]+)"' % bound, files[ANALYZER_SUMMARY], re.M)
        if not m:
            raise ValueError("%s: no ANALYZER_%s_LANGUAGE_VERSION" % (ANALYZER_SUMMARY, bound))
        analyzer_range[bound.lower()] = m.group(1)
    return {
        "flutter_versions": _keys(_dict_block(files[FLUTTER_VERSIONS], "FLUTTER_VERSIONS", FLUTTER_VERSIONS)),
        "flutter_lines": list(agp),
        "agp": agp,
        "dart_versions": _keys(_dict_block(files[DART_VERSIONS], "TOOL_VERSIONS", DART_VERSIONS)),
        "analyzer_range": (analyzer_range["min"], analyzer_range["max"]),
        "flutter_default": _module_value(
            files[FLUTTER_MODULE], r'^flutter\.toolchain\(flutter_version = "([^"]+)"\)', FLUTTER_MODULE, "default flutter.toolchain"),
        "dart_default": _module_value(
            files[DART_MODULE], r'^dart\.toolchain\(dart_version = "([^"]+)"\)', DART_MODULE, "default dart.toolchain"),
        "bazel_floors": floors,
        "minimum_os": minimum_os,
    }


# --- the page ---------------------------------------------------------------


def _cells(row):
    return [c.strip() for c in row.strip().strip("|").split("|")]


def page_tables(text):
    """Each Markdown table of the page: (heading above it, header cells, rows of cells)."""
    tables = []
    heading = ""
    lines = text.splitlines()
    i = 0
    while i < len(lines):
        line = lines[i]
        if line.startswith("#"):
            heading = line.lstrip("#").strip()
        if line.startswith("|") and i + 1 < len(lines) and re.match(r"^\|[\s:|-]+\|$", lines[i + 1].strip()):
            header = _cells(line)
            rows = []
            i += 2
            while i < len(lines) and lines[i].startswith("|"):
                rows.append(_cells(lines[i]))
                i += 1
            tables.append((heading, header, rows))
            continue
        i += 1
    return tables


def _table(tables, heading):
    found = [t for t in tables if t[0] == heading]
    if len(found) != 1:
        raise ValueError("%s: expected one table under the heading %r, found %d" % (PAGE, heading, len(found)))
    return found[0]


def _column(header, name, heading):
    if name not in header:
        raise ValueError("%s: the table under %r has no %r column (it has %r)" % (PAGE, heading, name, header))
    return header.index(name)


def _strip(cell):
    """A cell without Markdown emphasis and code marks."""
    return cell.replace("**", "").replace("`", "").strip()


def page_facts(text):
    """What the page says, as one dict shaped like `code_facts`."""
    tables = page_tables(text)

    heading, header, rows = _table(tables, "Flutter")
    line_col = _column(header, "Line", heading)
    release_col = _column(header, "Release", heading)
    dart_col = _column(header, "Its Dart", heading)
    flutter_engine_col = _column(header, "Analyzer engine", heading)
    note_col = _column(header, "Note", heading)
    flutter_rows = [r for r in rows if re.fullmatch(r"\d+\.\d+", _strip(r[line_col]))]
    flutter_defaults = [_strip(r[release_col]) for r in flutter_rows if "the default" in r[note_col]]

    heading, header, rows = _table(tables, "Dart")
    version_col = _column(header, "Version", heading)
    dart_engine_col = _column(header, "Analyzer engine", heading)
    dart_note_col = _column(header, "Note", heading)
    dart_rows = [r for r in rows if re.fullmatch(VERSION, _strip(r[version_col]))]
    dart_defaults = [_strip(r[version_col]) for r in dart_rows if "the default" in r[dart_note_col]]
    range_matches = re.findall(r"Pinned analyzer worker \(`(\d+\.\d+)`–`(\d+\.\d+)`\)", text)
    analyzer_range = range_matches[0] if len(range_matches) == 1 else None

    heading, header, rows = _table(tables, "Bazel")
    floors = re.findall(r"(%s) and newer" % VERSION, " ".join(" ".join(r) for r in rows))

    heading, header, rows = _table(tables, "Android")
    agp_line_col = _column(header, "Flutter line", heading)
    agp_col = _column(header, "Android Gradle plugin", heading)
    agp = {}
    for r in rows:
        line = _strip(r[agp_line_col])
        if not re.fullmatch(r"\d+\.\d+", line):
            continue
        versions = re.findall(VERSION, r[agp_col])
        agp[line] = (versions[0], versions[-1]) if versions else None

    heading, header, rows = _table(tables, "Apple")
    minimum_os = {}
    for os_name, label in (("ios", "Lowest iOS"), ("macos", "Lowest macOS")):
        found = [re.findall(r"\d+\.\d+", r[0]) for r in rows if r[0].startswith(label)]
        minimum_os[os_name] = found[0][0] if len(found) == 1 and found[0] else None

    return {
        "flutter_versions": [_strip(r[release_col]) for r in flutter_rows],
        "flutter_lines": [_strip(r[line_col]) for r in flutter_rows],
        "flutter_dart": {_strip(r[release_col]): _strip(r[dart_col]) for r in flutter_rows},
        "flutter_engines": {_strip(r[release_col]): _strip(r[flutter_engine_col]) for r in flutter_rows},
        "flutter_defaults": flutter_defaults,
        "dart_versions": [_strip(r[version_col]) for r in dart_rows],
        "dart_engines": {_strip(r[version_col]): _strip(r[dart_engine_col]) for r in dart_rows},
        "dart_defaults": dart_defaults,
        "analyzer_range": analyzer_range,
        "bazel_floors": floors,
        "agp": agp,
        "minimum_os": minimum_os,
        "tables": tables,
    }


def _expected_engine(dart_version, analyzer_range):
    mm = _numbers(dart_version)[:2]
    min_mm = _numbers(analyzer_range[0])[:2]
    max_mm = _numbers(analyzer_range[1])[:2]
    return PINNED_ENGINE if min_mm <= mm <= max_mm else FALLBACK_ENGINE


# --- the comparison ---------------------------------------------------------


def problems(files):
    """Every difference between the page and the code, as readable lines; empty when equal."""
    code = code_facts(files)
    page = page_facts(files[PAGE])
    out = []

    def differ(what, on_page, in_code, where):
        if on_page != in_code:
            out.append("%s: %s are %r on the page, but %s says %r" % (PAGE, what, on_page, where, in_code))

    differ("the Flutter releases", sorted(page["flutter_versions"]), sorted(code["flutter_versions"]), FLUTTER_VERSIONS)
    differ("the Flutter lines", sorted(set(page["flutter_lines"])), sorted(code["flutter_lines"]), SDK_LINES)
    for release, dart in sorted(page["flutter_dart"].items()):
        line = ".".join(release.split(".")[:2])
        if line not in page["flutter_lines"]:
            continue
        if dart not in code["dart_versions"]:
            out.append("%s: Flutter %s carries Dart %s, which %s does not list: every listed Flutter needs its Dart's rows"
                       % (PAGE, release, dart, DART_VERSIONS))
    for row_release, row_line in zip(page["flutter_versions"], page["flutter_lines"]):
        if not row_release.startswith(row_line + "."):
            out.append("%s: Flutter %s is in the row of line %s" % (PAGE, row_release, row_line))
    differ("the default Flutter", page["flutter_defaults"], [code["flutter_default"]], FLUTTER_MODULE)
    differ("the Dart versions", sorted(page["dart_versions"]), sorted(code["dart_versions"]), DART_VERSIONS)
    differ("the default Dart", page["dart_defaults"], [code["dart_default"]], DART_MODULE)
    differ("the analyzer worker language-version range", page["analyzer_range"], code["analyzer_range"], ANALYZER_SUMMARY)
    expected_dart_engines = {v: _expected_engine(v, code["analyzer_range"]) for v in page["dart_versions"]}
    differ("the analyzer engine of each Dart version", page["dart_engines"], expected_dart_engines, ANALYZER_SUMMARY)
    expected_flutter_engines = {
        rel: _expected_engine(dart, code["analyzer_range"]) for rel, dart in page["flutter_dart"].items()
    }
    differ("the analyzer engine of each Flutter release", page["flutter_engines"], expected_flutter_engines, ANALYZER_SUMMARY)
    for path, floor in sorted(code["bazel_floors"].items()):
        differ("the lowest Bazel", page["bazel_floors"], [floor], path + " (bazel_compatibility)")
    differ("the Android Gradle plugin of each line", page["agp"], code["agp"], SDK_LINES)
    built = e2e_agp(files, code["flutter_default"])
    for line, pair in sorted(code["agp"].items()):
        if built.get(line) != pair:
            out.append("%s: android_gradle_plugin of line %s is %r, but the e2e pins of that line build with %r (oldest, newest)"
                       % (SDK_LINES, line, pair, built.get(line)))
    differ("the lowest Apple targets", page["minimum_os"], code["minimum_os"], CONSTANTS)

    for heading, header, rows in page["tables"]:
        if "State" not in header:
            continue
        col = header.index("State")
        for r in rows:
            state = _strip(r[col]) if col < len(r) else ""
            if state not in STATES:
                out.append("%s: the row %r under %r has the state %r, not one of %r" % (PAGE, r[0], heading, state, STATES))

    for readme in READMES:
        if "docs/SUPPORT.md" not in files[readme]:
            out.append("%s does not link docs/SUPPORT.md" % readme)
    return out


# --- the tests --------------------------------------------------------------


class SupportPageTest(unittest.TestCase):
    def setUp(self):
        self.files = read_inputs()

    def assertCaught(self, files, needle):
        found = problems(files)
        self.assertTrue(any(needle in p for p in found), "expected a problem naming %r, got %r" % (needle, found))

    def test_page_equals_code(self):
        self.assertEqual(problems(self.files), [])

    def test_a_flutter_line_the_code_drops(self):
        line = code_facts(self.files)["flutter_lines"][-1]
        files = dict(self.files)
        block = re.search(r'^    "%s": struct\(.*?^    \),\n' % re.escape(line), files[SDK_LINES], re.M | re.S)
        files[SDK_LINES] = files[SDK_LINES].replace(block.group(0), "")
        self.assertCaught(files, "the Flutter lines")

    def test_a_flutter_line_the_page_drops(self):
        line = code_facts(self.files)["flutter_lines"][0]
        files = dict(self.files)
        files[PAGE] = "\n".join(l for l in files[PAGE].splitlines() if not l.startswith("| %s |" % line))
        self.assertCaught(files, "the Flutter lines")

    def test_a_new_flutter_release(self):
        files = dict(self.files)
        files[FLUTTER_VERSIONS] = files[FLUTTER_VERSIONS].replace(
            "FLUTTER_VERSIONS = {\n", 'FLUTTER_VERSIONS = {\n    "3.99.0": struct(\n    ),\n', 1)
        self.assertCaught(files, "the Flutter releases")

    def test_a_new_dart_version(self):
        files = dict(self.files)
        files[DART_VERSIONS] = files[DART_VERSIONS].replace("TOOL_VERSIONS = {\n", 'TOOL_VERSIONS = {\n    "3.99.0": {\n    },\n', 1)
        self.assertCaught(files, "the Dart versions")

    def test_a_dropped_dart_version(self):
        dart = code_facts(self.files)["dart_versions"][1]
        files = dict(self.files)
        block = re.search(r'^    "%s": \{.*?^    \},\n' % re.escape(dart), files[DART_VERSIONS], re.M | re.S)
        files[DART_VERSIONS] = files[DART_VERSIONS].replace(block.group(0), "", 1)
        self.assertCaught(files, "the Dart versions")

    def test_another_lowest_bazel(self):
        for path in (DART_MODULE, FLUTTER_MODULE):
            files = dict(self.files)
            files[path] = re.sub(r'bazel_compatibility = \[">=[^"]+"\]', 'bazel_compatibility = [">=9.1.0"]', files[path])
            self.assertCaught(files, path)

    def test_another_default(self):
        files = dict(self.files)
        files[DART_MODULE] = re.sub(r'^dart\.toolchain\(dart_version = "[^"]+"\)', 'dart.toolchain(dart_version = "3.99.0")',
                                    files[DART_MODULE], flags=re.M)
        self.assertCaught(files, "the default Dart")
        files = dict(self.files)
        files[FLUTTER_MODULE] = re.sub(r'^flutter\.toolchain\(flutter_version = "[^"]+"\)',
                                       'flutter.toolchain(flutter_version = "3.99.0")', files[FLUTTER_MODULE], flags=re.M)
        self.assertCaught(files, "the default Flutter")

    def test_another_android_gradle_plugin(self):
        files = dict(self.files)
        files[SDK_LINES] = re.sub(r'android_gradle_plugin = \("[^"]+", "[^"]+"\)', 'android_gradle_plugin = ("9.9.0", "9.9.9")',
                                  files[SDK_LINES], count=1)
        self.assertCaught(files, "the Android Gradle plugin")

    def test_an_android_gradle_plugin_no_e2e_app_builds(self):
        # The 3.47 pair named stock's template, 9.1.0, which only the refusal fixtures pinned.
        line = code_facts(self.files)["flutter_lines"][0]
        files = dict(self.files)
        block = re.search(r'^    "%s": struct\(.*?^    \),' % re.escape(line), files[SDK_LINES], re.M | re.S).group(0)
        files[SDK_LINES] = files[SDK_LINES].replace(
            block, re.sub(r'android_gradle_plugin = \("[^"]+", "[^"]+"\)', 'android_gradle_plugin = ("9.1.0", "9.1.0")', block))
        self.assertCaught(files, "the e2e pins of that line build with")

    def test_another_lowest_ios(self):
        files = dict(self.files)
        files[CONSTANTS] = re.sub(r'^IOS_MINIMUM_OS_VERSION = "[^"]+"', 'IOS_MINIMUM_OS_VERSION = "99.0"', files[CONSTANTS], flags=re.M)
        self.assertCaught(files, "the lowest Apple targets")

    def test_a_row_without_a_state(self):
        files = dict(self.files)
        files[PAGE] = files[PAGE].replace("| listed, not tested |", "| maybe |", 1)
        self.assertCaught(files, "'maybe'")

    def test_a_readme_without_the_link(self):
        files = dict(self.files)
        files["rules_dart/README.md"] = files["rules_dart/README.md"].replace("docs/SUPPORT.md", "docs/OTHER.md")
        self.assertCaught(files, "rules_dart/README.md does not link")

    def test_another_analyzer_engine_range(self):
        files = dict(self.files)
        files[ANALYZER_SUMMARY] = re.sub(
            r'^ANALYZER_MIN_LANGUAGE_VERSION = "[^"]+"',
            'ANALYZER_MIN_LANGUAGE_VERSION = "3.14"',
            files[ANALYZER_SUMMARY],
            flags=re.M,
        )
        self.assertCaught(files, "the analyzer worker language-version range")
        self.assertCaught(files, "the analyzer engine of each Dart version")
        self.assertCaught(files, "the analyzer engine of each Flutter release")

    def test_a_wrong_analyzer_engine_cell(self):
        files = dict(self.files)
        files[PAGE] = files[PAGE].replace("\n| 3.12.2 | %s |" % FALLBACK_ENGINE, "\n| 3.12.2 | %s |" % PINNED_ENGINE, 1)
        self.assertCaught(files, "the analyzer engine of each Dart version")
        files = dict(self.files)
        files[PAGE] = files[PAGE].replace("| 3.44 | 3.44.8 | 3.12.2 | %s |" % FALLBACK_ENGINE, "| 3.44 | 3.44.8 | 3.12.2 | %s |" % PINNED_ENGINE, 1)
        self.assertCaught(files, "the analyzer engine of each Flutter release")


if __name__ == "__main__":
    sys.exit(0 if unittest.main(argv=[sys.argv[0], "-v"], exit=False).result.wasSuccessful() else 1)
