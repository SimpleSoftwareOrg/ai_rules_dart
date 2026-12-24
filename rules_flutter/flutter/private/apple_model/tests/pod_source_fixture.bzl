"""The repository of a small FFI plugin's source, laid out by the `pod_source` rule itself.

`pod_source_fixture.tar.gz` holds the plugin (`tar xzf` shows it): `ios/Classes/x.c` includes `../../src/x.c`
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
    archive = mctx.path(Label("//flutter/private/apple_model/tests:pod_source_fixture.tar.gz"))
    pod_source(
        name = "pod_source_fixture",
        fetch = json.encode({"kind": "archive", "sha256": _SHA256, "type": "tar.gz", "url": "file://" + str(archive)}),
        model = "//:apple_model.json",
        spec = json.encode({
            "deps": {"ffi_fixture": {"label": ":ffi_fixture", "root": "r/ios"}},
            "pods": {"ffi_fixture": _POD},
        }),
    )

    # The archive's path is this checkout's: nothing of it belongs in MODULE.bazel.lock.
    return mctx.extension_metadata(reproducible = True)

pod_source_fixture = module_extension(
    doc = "Declares `@pod_source_fixture` for `pod_source_test`.",
    implementation = _pod_source_fixture_impl,
)
