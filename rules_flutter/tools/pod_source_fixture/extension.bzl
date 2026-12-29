"""The repository of a small FFI plugin's source, laid out by the `pod_source` rule itself.

`fixture.tar.gz` holds the plugin (`tar xzf` shows it): `ios/Classes/x.c` includes `../../src/x.c`
and, for Windows, a file the archive does not have. By the podspec's search path it includes `inc/api/a.h`, which
includes a file of `third_party/w`. `src/x.c` includes a file of `third_party/y`, one that is
missing beside it, and by a search path a header that includes one of `third_party/z`. Nothing reaches the
test in `src/vendored`, which names `elsewhere`. The pod's `prepare_command` makes one file unreadable.
"""

load("//flutter/private/apple_model:pod_source.bzl", "pod_source")

visibility("public")

_SHA256 = "f5c0bf9d80168fe9453704167c926debee67607197100fc52ffe5ef409864055"

_POD = {
    "build": {"module_name": "ffi_fixture"},
    "features": {"prepare_command": "chmod 000 Classes/unreadable.c"},
    "flags": {"pod": {"HEADER_SEARCH_PATHS": ["${PODS_TARGET_SRCROOT}/../inc"]}},
    "headers": {"all": [], "mapped": {}, "public": {}},
    "resource_bundles": {},
    "sources": ["Classes/unreadable.c", "Classes/x.c"],
    "version": "1.0.0",
}

def _pod_source_fixture_impl(mctx):
    archive = str(mctx.path(Label("//tools/pod_source_fixture:fixture.tar.gz")))
    url = "file://" + ("" if archive.startswith("/") else "/") + archive  # A path of Windows starts with its drive.
    pod_source(
        name = "pod_source_fixture",
        fetch = json.encode({"kind": "archive", "sha256": _SHA256, "type": "tar.gz", "url": url}),
        model = "//:apple_model.json",
        spec = json.encode({
            "deps": {"ffi_fixture": {"label": ":ffi_fixture", "root": "r/ios"}},
            # The packages below //tools load on Windows too, which has neither bash nor chmod.
            "pods": {"ffi_fixture": _POD | {"features": {}} if mctx.os.name.startswith("windows") else _POD},
        }),
    )

    # The archive's path is this checkout's: nothing of it belongs in MODULE.bazel.lock.
    return mctx.extension_metadata(reproducible = True)

pod_source_fixture = module_extension(
    doc = "Declares `@pod_source_fixture` for `:pod_source_fixture_test`.",
    implementation = _pod_source_fixture_impl,
)
