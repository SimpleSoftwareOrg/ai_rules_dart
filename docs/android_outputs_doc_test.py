#!/usr/bin/env python3
"""Keeps rules_flutter/docs/android-model.md and rules_flutter/README.md aligned
with the Android model rules and CI host coverage.

Run from the repository root: `python3 -I docs/android_outputs_doc_test.py`.
Standard library only.
"""

import os
import re
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def _read(relpath):
    with open(os.path.join(ROOT, relpath), encoding="utf-8") as fh:
        return fh.read()


def _section(markdown, heading):
    lines = markdown.splitlines()
    start = next(
        (i for i, line in enumerate(lines) if line.strip() == heading),
        None,
    )
    if start is None:
        raise AssertionError("Heading not found: %s" % heading)
    level = len(heading.split(" ", 1)[0])
    out = []
    for line in lines[start + 1 :]:
        m = re.match(r"^(#{1,6})\s+", line)
        if m and len(m.group(1)) <= level:
            break
        out.append(line)
    return "\n".join(out)


def _parse_table(section):
    rows = []
    in_table = False
    for raw in section.splitlines():
        line = raw.strip()
        if not line.startswith("|"):
            if in_table:
                break
            continue
        in_table = True
        cells = [c.strip() for c in line.split("|")[1:-1]]
        if cells and not cells[0].startswith("---"):
            rows.append(cells)
    return rows


class AndroidOutputsDocTest(unittest.TestCase):
    def test_readme_links_to_output_files(self):
        readme = _read("rules_flutter/README.md")
        self.assertIn("docs/android-model.md#output-files", readme)

    def test_output_files_table_and_fastlane_recipe(self):
        doc = _read("rules_flutter/docs/android-model.md")
        rules_src = _read("rules_flutter/flutter/private/android_model/rules.bzl")
        targets_src = _read("rules_flutter/flutter/private/android_model/targets.bzl")
        sign_src = _read("rules_flutter/flutter/private/android_model/tools/Sign.java")

        section = _section(doc, "### Output files")
        rows = _parse_table(section)
        self.assertGreaterEqual(len(rows), 10)
        self.assertEqual(
            rows[0],
            ["Stock command", "Stock file", "Our target", "Our file"],
        )

        table_text = "\n".join(" | ".join(r) for r in rows[1:])
        for target in (
            "//:app_install",
            "//:app",
            "//:app_apk",
            "//:app_release_apk",
            "//:app_release_apk_arm64_v8a",
            "//:app_release_bundle",
            "//:app_release_mapping",
            "//:app_release_symbols",
            "//:app_release_sign",
            "//:app_release_bundle_sign",
        ):
            self.assertIn(target, table_text)

        self.assertIn('"-unsigned.apk"', rules_src)
        self.assertIn('"-unsigned.aab"', rules_src)
        self.assertIn('"/mapping.txt"', rules_src)
        self.assertIn('name + "_r8_mapping"', targets_src)
        self.assertIn('name + "_desugared_lib_dex"', targets_src)
        self.assertIn('resolve("flutter-apk")', sign_src)
        self.assertIn('resolve("bundle")', sign_src)

        for path in (
            "bazel-bin/app_apk.apk",
            "bazel-bin/app_release_apk-unsigned.apk",
            "bazel-bin/app_release_bundle-unsigned.aab",
            "bazel-bin/app_release_r8/mapping.txt",
            "bazel-bin/app_release_desugared_lib_dex/mapping.txt",
            "build/app/outputs/flutter-apk/app-release.apk",
            "build/app/outputs/bundle/release/app-release.aab",
        ):
            self.assertIn(path, table_text)

        self.assertIn(
            "fastlane supply --aab build/app/outputs/bundle/release/app-release.aab",
            section,
        )
        self.assertIn("--mapping bazel-bin/app_release_r8/mapping.txt", section)

    def test_hosts_section_matches_code_and_ci(self):
        doc = _read("rules_flutter/docs/android-model.md")
        ext_src = _read("rules_flutter/flutter/private/android_model/extension.bzl")
        hw_build = _read("rules_flutter/e2e/hello_world/BUILD.bazel")

        section = _section(doc, "## Hosts")
        for expected in (
            "Linux `x86_64`",
            "macOS `arm64`",
            "Windows `x86_64`",
            "Linux `arm64`",
            "e2e-linux-android",
            "e2e-windows",
            "hello_world android",
            "no-windows-ci",
            "flutter-full.yaml",
            "android_apk_test",
            "verify_android_platform_assets_test",
            "android_model: the Android SDK has no build tools for Linux on",
        ):
            self.assertIn(expected, section)

        self.assertIn(
            "android_model: the Android SDK has no build tools for Linux on",
            ext_src,
        )
        self.assertIn("android_apk_test", hw_build)
        self.assertIn("verify_android_platform_assets_test", hw_build)


if __name__ == "__main__":
    unittest.main()
