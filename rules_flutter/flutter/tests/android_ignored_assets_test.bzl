"""Which asset files stay out of an Android app: the answers of the Android plugin's own `PatternBasedFileFilter`."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private/android_model:ignored_assets.bzl", "DEFAULT_IGNORED_ASSETS", "asset_ignored")

_DEFAULT = {
    ".DS_Store": True,
    ".env": True,
    ".git/config": True,
    ".well-known/a.json": True,
    "CVS": True,
    "Thumbs.db": True,
    "_drafts/a.txt": True,
    "_file.txt": False,
    "a.env": False,
    "a/.gitkeep": True,
    "a/_b/c.txt": True,
    "a_/b.txt": False,
    "cvs/Root": True,
    "env": False,
    "kept.txt": False,
    "notes.txt~": True,
    "picasa.ini": True,
    "x.SCC": True,
    "~a": False,
}

_OWN = {
    ("!*~", ".env"): False,
    ("!*~", "a.txt~"): True,
    ("*", "a.txt"): True,
    ("*.psd:raw*", "a/RAW"): True,
    ("*.psd:raw*", "draw.txt"): False,
    ("*.psd:raw*", "raw_a/b.txt"): True,
    ("*.psd:raw*", "x.PSD"): True,
    ("<dir>old", "old"): False,
    ("<dir>old", "old/a.txt"): True,
    ("<file>_*", "_a/b.txt"): False,
    ("<file>_*", "a/_b.txt"): True,
    ("old", "a/old"): True,
}

def _ignored_assets_impl(ctx):
    env = unittest.begin(ctx)
    for path, ignored in _DEFAULT.items():
        asserts.equals(env, ignored, asset_ignored(path, DEFAULT_IGNORED_ASSETS), path)
    for (patterns, path), ignored in _OWN.items():
        asserts.equals(env, ignored, asset_ignored(path, patterns.split(":")), "%s with %s" % (path, patterns))
    return unittest.end(env)

_ignored_assets_test = unittest.make(_ignored_assets_impl)

def android_ignored_assets_test_suite(name):
    unittest.suite(name, _ignored_assets_test)
