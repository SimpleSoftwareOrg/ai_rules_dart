"""Checks apple_executable_name.bzl against the whole of Unicode. The file is also valid Python."""

import os
import unicodedata
import unittest

SOURCE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../private/apple_executable_name.bzl")


class Starlark(str):
    """A string as Bazel holds it: one character for each byte."""

    def __new__(cls, text):
        return str.__new__(cls, text.encode("utf-8").decode("latin-1"))

    def elems(self):
        return list(self)


def load():
    names = {"visibility": lambda *_: None, "hash": ord}
    with open(SOURCE, encoding="utf-8") as text:
        exec(compile(text.read(), SOURCE, "exec"), names)
    return names


NAMES = load()


def breaks(name):
    return NAMES["breaks_apple_signature"](Starlark(name))


def apple(name):
    """The name as macOS writes it, seen on macOS 26.7: Unicode's split form, but for these characters."""
    out = ""
    for char in name:
        point = ord(char)
        kept = 0x2000 <= point < 0x3000 or 0xF900 <= point < 0xFB00 or 0x2F800 <= point < 0x2FB00 or point in (0x105C9, 0x105E4)
        out += char if kept else unicodedata.normalize("NFD", char)
    # Only the order of marks is left to change.
    marks = []
    done = ""
    for char in out:
        if unicodedata.combining(char):
            marks.append(char)
            continue
        done += "".join(sorted(marks, key=unicodedata.combining)) + char
        marks = []
    return done + "".join(sorted(marks, key=unicodedata.combining))


CHARS = [chr(p) for p in range(0x20, 0x110000) if not 0xD800 <= p < 0xE000 and unicodedata.category(chr(p)) != "Cn"]


class AppleExecutableNameTest(unittest.TestCase):
    def test_every_character(self):
        wrong = [f"{ord(c):x}" for c in CHARS if breaks("a" + c) != (apple("a" + c) != "a" + c)]
        self.assertEqual(wrong, [])

    def test_the_class_of_every_mark(self):
        def order(point):
            return next((k for first, last, k in NAMES["_MARK_RANGES"] if first <= point <= last), 0)

        wrong = [f"{ord(c):x}" for c in CHARS if order(ord(c)) != unicodedata.combining(c)]
        self.assertEqual(wrong, [])

    def test_names(self):
        for name in ("Café", "한글", "ガイド", "Мой", "Ёлка", "Ελλάς", "Tiếng Việt", "Ünï", "App é", "e\u0301\u0323"):
            self.assertTrue(breaks(name), name)
            self.assertFalse(breaks(apple(name)), name)
        for name in ("", "My App", "Straße", "中文", "日本", "Привет", "Søren", "Łódź"[:1], "a≠b", "😀", "e\u0323\u0301"):
            self.assertFalse(breaks(name), name)


if __name__ == "__main__":
    unittest.main()
