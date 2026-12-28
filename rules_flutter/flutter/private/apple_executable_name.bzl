"""The file name of the program inside an iOS or macOS app.

rules_apple names it after the app. Apple keeps a name such as `Café` on disk in two forms: `é` as
one character, or as an `e` and a mark. `codesign` looks for the program in the second form. When it
is stored in the first, `codesign` takes it for an ordinary file of the app, writes its hash down and
then changes it by signing it, so the signature is broken from the start (#1817).
"""

visibility("//flutter/...")

# The characters that Apple writes in another form in a file name, as hexadecimal code points:
# those with a canonical decomposition in Unicode, but for the blocks that Apple leaves alone
# (U+2000-U+2FFF, U+F900-U+FAFF, U+2F800-U+2FAFF).
_DECOMPOSED = [
    "c0-c5 c7-cf d1-d6 d9-dd e0-e5 e7-ef f1-f6 f9-fd ff-10f 112-125 128-130 134-137 139-13e 143-148",
    "14c-151 154-165 168-17e 1a0-1a1 1af-1b0 1cd-1dc 1de-1e3 1e6-1f0 1f4-1f5 1f8-21b 21e-21f 226-233",
    "340-341 343-344 374 37e 385-38a 38c 38e-390 3aa-3b0 3ca-3ce 3d3-3d4 400-401 403 407 40c-40e 419 439",
    "450-451 453 457 45c-45e 476-477 4c1-4c2 4d0-4d3 4d6-4d7 4da-4df 4e2-4e7 4ea-4f5 4f8-4f9 622-626 6c0",
    "6c2 6d3 929 931 934 958-95f 9cb-9cc 9dc-9dd 9df a33 a36 a59-a5b a5e b48 b4b-b4c b5c-b5d b94 bca-bcc",
    "c48 cc0 cc7-cc8 cca-ccb d4a-d4c dda ddc-dde f43 f4d f52 f57 f5c f69 f73 f75-f76 f78 f81 f93 f9d fa2",
    "fa7 fac fb9 1026 1b06 1b08 1b0a 1b0c 1b0e 1b12 1b3b 1b3d 1b40-1b41 1b43 1e00-1e99 1e9b 1ea0-1ef9",
    "1f00-1f15 1f18-1f1d 1f20-1f45 1f48-1f4d 1f50-1f57 1f59 1f5b 1f5d 1f5f-1f7d 1f80-1fb4 1fb6-1fbc 1fbe",
    "1fc1-1fc4 1fc6-1fd3 1fd6-1fdb 1fdd-1fef 1ff2-1ff4 1ff6-1ffd 304c 304e 3050 3052 3054 3056 3058 305a",
    "305c 305e 3060 3062 3065 3067 3069 3070-3071 3073-3074 3076-3077 3079-307a 307c-307d 3094 309e 30ac",
    "30ae 30b0 30b2 30b4 30b6 30b8 30ba 30bc 30be 30c0 30c2 30c5 30c7 30c9 30d0-30d1 30d3-30d4 30d6-30d7",
    "30d9-30da 30dc-30dd 30f4 30f7-30fa 30fe ac00-d7a3 fb1d fb1f fb2a-fb36 fb38-fb3c fb3e fb40-fb41",
    "fb43-fb44 fb46-fb4e 1109a 1109c 110ab 1112e-1112f 1134b-1134c 11383 11385 1138e 11391 113c5",
    "113c7-113c8 114bb-114bc 114be 115ba-115bb 11938 16121-16128 16d68-16d6a 1d15e-1d164 1d1bb-1d1c0",
]

# The marks that follow a letter, by their canonical combining class in Unicode 17, which macOS 26.7
# has. Apple sorts the marks of one letter by this number.
_MARKS = {
    1: ["334-338 1cd4 1ce2-1ce8 20d2-20d3 20d8-20da 20e5-20e6 20ea-20eb 10a39 16af0-16af4 1bc9e 1d167-1d169"],
    6: ["16ff0-16ff1"],
    7: [
        "93c 9bc a3c abc b3c c3c cbc 1037 1b34 1be6 1c37 a9b3 110ba 11173 111ca 11236 112e9 1133b-1133c 11446",
        "114c3 115c0 116b7 1183a 11943 11d42 1e94a",
    ],
    8: ["3099-309a"],
    9: [
        "94d 9cd a4d acd b4d bcd c4d ccd d3b-d3c d4d dca e3a eba f84 1039-103a 1714-1715 1734 17d2 1a60 1b44",
        "1baa-1bab 1bf2-1bf3 2d7f a806 a82c a8c4 a953 a9c0 aaf6 abed 10a3f 11046 11070 1107f 110b9 11133-11134",
        "111c0 11235 112ea 1134d 113ce-113d0 11442 114c2 115bf 1163f 116b6 1172b 11839 1193d-1193e 119e0 11a34",
        "11a47 11a99 11c3f 11d44-11d45 11d97 11f41-11f42 1612f",
    ],
    10: ["5b0"],
    11: ["5b1"],
    12: ["5b2"],
    13: ["5b3"],
    14: ["5b4"],
    15: ["5b5"],
    16: ["5b6"],
    17: ["5b7"],
    18: ["5b8 5c7"],
    19: ["5b9-5ba"],
    20: ["5bb"],
    21: ["5bc"],
    22: ["5bd"],
    23: ["5bf"],
    24: ["5c1"],
    25: ["5c2"],
    26: ["fb1e"],
    27: ["64b 8f0"],
    28: ["64c 8f1"],
    29: ["64d 8f2"],
    30: ["618 64e"],
    31: ["619 64f"],
    32: ["61a 650"],
    33: ["651"],
    34: ["652"],
    35: ["670"],
    36: ["711"],
    84: ["c55"],
    91: ["c56"],
    103: ["e38-e39"],
    107: ["e48-e4b"],
    118: ["eb8-eb9"],
    122: ["ec8-ecb"],
    129: ["f71"],
    130: ["f72 f7a-f7d f80"],
    132: ["f74"],
    202: ["321-322 327-328 1dd0"],
    214: ["1dce"],
    216: ["31b f39 1d165-1d166 1d16e-1d172"],
    218: ["1dfa 302a"],
    220: [
        "316-319 31c-320 323-326 329-333 339-33c 347-349 34d-34e 353-356 359-35a 591 596 59b 5a2-5a7 5aa 5c5",
        "655-656 65c 65f 6e3 6ea 6ed 731 734 737-739 73b-73c 73e 742 744 746 748 7f2 7fd 859-85b 899-89b",
        "8cf-8d3 8e3 8e6 8e9 8ed-8ef 8f6 8f9-8fa 952 f18-f19 f35 f37 fc6 108d 193b 1a18 1a7f 1ab5-1aba 1abd",
        "1abf-1ac0 1ac3-1ac4 1aca 1add 1ae6 1b6c 1cd5-1cd9 1cdc-1cdf 1ced 1dc2 1dca 1dcf 1df9 1dfd 1dff 20e8",
        "20ec-20ef a92b-a92d aab4 fe27-fe2d 101fd 102e0 10a0d 10a3a 10ae6 10efa-10efb 10efd-10eff 10f46-10f47",
        "10f4b 10f4d-10f50 10f83 10f85 1d17b-1d182 1d18a-1d18b 1e4ee 1e5ef 1e8d0-1e8d6",
    ],
    222: ["59a 5ad 1939 302d"],
    224: ["302e-302f"],
    226: ["1d16d"],
    228: ["5ae 18a9 1df7-1df8 302b"],
    230: [
        "300-314 33d-344 346 34a-34c 350-352 357 35b 363-36f 483-487 592-595 597-599 59c-5a1 5a8-5a9 5ab-5ac",
        "5af 5c4 610-617 653-654 657-65b 65d-65e 6d6-6dc 6df-6e2 6e4 6e7-6e8 6eb-6ec 730 732-733 735-736 73a",
        "73d 73f-741 743 745 747 749-74a 7eb-7f1 7f3 816-819 81b-823 825-827 829-82d 897-898 89c-89f 8ca-8ce",
        "8d4-8e1 8e4-8e5 8e7-8e8 8ea-8ec 8f3-8f5 8f7-8f8 8fb-8ff 951 953-954 9fe f82-f83 f86-f87 135d-135f",
        "17dd 193a 1a17 1a75-1a7c 1ab0-1ab4 1abb-1abc 1ac1-1ac2 1ac5-1ac9 1acb-1adc 1ae0-1ae5 1ae7-1aea 1b6b",
        "1b6d-1b73 1cd0-1cd2 1cda-1cdb 1ce0 1cf4 1cf8-1cf9 1dc0-1dc1 1dc3-1dc9 1dcb-1dcc 1dd1-1df5 1dfb 1dfe",
        "20d0-20d1 20d4-20d7 20db-20dc 20e1 20e7 20e9 20f0 2cef-2cf1 2de0-2dff a66f a674-a67d a69e-a69f",
        "a6f0-a6f1 a8e0-a8f1 aab0 aab2-aab3 aab7-aab8 aabe-aabf aac1 fe20-fe26 fe2e-fe2f 10376-1037a 10a0f",
        "10a38 10ae5 10d24-10d27 10d69-10d6d 10eab-10eac 10f48-10f4a 10f4c 10f82 10f84 11100-11102 11366-1136c",
        "11370-11374 1145e 16b30-16b36 1d185-1d189 1d1aa-1d1ad 1d242-1d244 1e000-1e006 1e008-1e018 1e01b-1e021",
        "1e023-1e024 1e026-1e02a 1e08f 1e130-1e136 1e2ae 1e2ec-1e2ef 1e4ef 1e5ee 1e6e3 1e6e6 1e6ee-1e6ef 1e6f5",
        "1e944-1e949",
    ],
    232: ["315 31a 358 1df6 302c 1e4ec-1e4ed"],
    233: ["35c 35f 362 1dfc"],
    234: ["35d-35e 360-361 1aeb 1dcd"],
    240: ["345"],
}

def _ranges(lines):
    """Returns the ranges in `lines` (`c0-c5 6c0`) as pairs of numbers."""
    pairs = []
    for item in " ".join(lines).split(" "):
        first, _, last = item.partition("-")
        pairs.append((int(first, 16), int(last or first, 16)))
    return pairs

_DECOMPOSED_RANGES = _ranges(_DECOMPOSED)
_MARK_RANGES = [(first, last, order) for order, lines in _MARKS.items() for first, last in _ranges(lines)]

def _code_points(text):
    """Returns the characters of `text` as numbers. Bazel holds a string as its UTF-8 bytes."""
    points = []
    for char in text.elems():
        # The hash of one character is its number.
        byte = hash(char)
        if byte < 0x80:
            points.append(byte)
        elif byte < 0xC0:
            points[-1] = points[-1] * 64 + byte - 0x80
        else:
            points.append(byte - (0xC0 if byte < 0xE0 else 0xE0 if byte < 0xF0 else 0xF0))
    return points

def breaks_apple_signature(file_name):
    """Tells whether `codesign` misses the program of an app when it has this file name.

    Args:
        file_name: The name, as somebody wrote it.

    Returns:
        True when Apple writes the name in another form.
    """
    if hash(max(file_name.elems() + [" "])) < 0x80:
        return False
    before = 0
    for point in _code_points(file_name):
        order = 0
        if point >= 0x80:
            for first, last in _DECOMPOSED_RANGES:
                if first <= point and point <= last:
                    return True
            for first, last, number in _MARK_RANGES:
                if first <= point and point <= last:
                    order = number
                    break
        if order and order < before:
            return True
        before = order
    return False

def apple_executable_name(macro, name, app_name, kwargs):
    """Gives the program of an app a file name that `codesign` finds.

    Args:
        macro: The macro's name, for the error.
        name: The target's name, for the error.
        app_name: The app's name, which rules_apple gives the program too. A `select()` is not checked.
        kwargs: The macro's pass-through attributes. `executable_name` is added when the app's name
            would break the signature.

    Returns:
        The analysis error for an `executable_name` that breaks the signature, or None.
    """
    chosen = kwargs.get("executable_name")
    if not chosen:
        if type(app_name) == "string" and breaks_apple_signature(app_name):
            # The program of every app that `flutter create` makes for iOS has this name.
            kwargs["executable_name"] = "Runner"
        return None
    if type(chosen) == "string" and breaks_apple_signature(chosen):
        return (
            "%s: %s: `executable_name = \"%s\"` does not work: Apple's codesign does not find a program with " +
            "an accent in its name, so every signed build of the app (all but those for a simulator) has a " +
            "broken signature. Write it without, for example \"Runner\", or leave it out. The name that " +
            "people see does not come from it."
        ) % (macro, name, chosen)
    return None
