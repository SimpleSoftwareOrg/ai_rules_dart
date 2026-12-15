"""The Apple build backend flag and the message for the removed `xtool` backend.

`rules_apple` is the only backend: iOS and macOS apps build on a Mac with
Xcode. The `xtool` backend, which built them on Linux, was removed in
rules_flutter 1.0.0. The flag and the `backend` attribute keep the value only
to fail with `XTOOL_REMOVED`.
"""

visibility(["//flutter/..."])

APPLE_BACKEND_VALUES = [
    "rules_apple",
    "xtool",
]

UPGRADING_URL = "https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/upgrading.md"

XTOOL_REMOVED = (
    "the xtool backend was removed in rules_flutter 1.0.0: build iOS and macOS apps on a Mac " +
    "with the default backend, rules_apple; see " + UPGRADING_URL
)
