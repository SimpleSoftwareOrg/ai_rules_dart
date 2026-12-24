"""Tests of what the store writes for a pod's module (#1022): file_picker's own `framework module`."""

load("@bazel_skylib//lib:partial.bzl", "partial")
load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private/apple_model:store.bzl", "module_map_headers", "pod_store", "without_framework")

visibility(["//flutter/private/apple_model/..."])

# The module map of file_picker 11.0.3 (ios/file_picker/Sources/file_picker/include), as the pin
# records it: CocoaPods copies a pod's own module map into Target Support Files unchanged.
_FILE_PICKER_MAP = "framework module file_picker {\n  umbrella header \"file_picker-umbrella.h\"\n\n  export *\n  module * { export * }\n}\n"
_INCLUDE = "file_picker/Sources/file_picker/include"

def _file_picker(sources = ["file_picker/Sources/file_picker/FilePickerPlugin.m"], module_map = _FILE_PICKER_MAP):
    public = {
        "file_picker/FilePickerPlugin.h": _INCLUDE + "/file_picker/FilePickerPlugin.h",
        "file_picker/file_picker-umbrella.h": _INCLUDE + "/file_picker-umbrella.h",
    }
    return {
        "build": {"module_name": "file_picker"},
        "generated_module_map": module_map,
        "generated_prefix_header": None,
        "generated_umbrella_header": None,
        "headers": {"mapped": dict(public), "public": public},
        "module_map": _INCLUDE + "/file_picker.modulemap",
        "resource_bundles": {},
        "sources": sources,
        "version": "0.0.1",
    }

def _without_framework_test_impl(ctx):
    env = unittest.begin(ctx)
    text, changed = without_framework(_FILE_PICKER_MAP)
    asserts.true(env, changed)
    asserts.equals(env, _FILE_PICKER_MAP.removeprefix("framework "), text)

    # CocoaPods' pattern: any indentation, any space after the word, the brace on a later line.
    text, changed = without_framework("  framework\tmodule A\n{\n}\nframework module B {}\n")
    asserts.true(env, changed)
    asserts.equals(env, "  module A\n{\n}\nmodule B {}\n", text)

    # A library module, and the word elsewhere, are left as they are.
    for unchanged in ["module A {\n  header \"framework.h\"\n}\n", "frameworkmodule A {}", "explicit module framework {}"]:
        asserts.equals(env, (unchanged, False), without_framework(unchanged))
    return unittest.end(env)

_without_framework_test = unittest.make(_without_framework_test_impl)

def _module_map_headers_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, ["file_picker-umbrella.h"], module_map_headers(_FILE_PICKER_MAP))
    text = "\n".join([
        "module A {",
        "  umbrella header \"A.h\"",
        "  header \"B.h\" textual header \"C.h\"",
        "  private header \"D.h\"",
        "  exclude header \"E.h\"",
        "  explicit module F { header \"F.h\" }",
        "  umbrella \"Sub\"",
        "}",
    ])
    asserts.equals(env, ["A.h", "B.h", "C.h", "F.h"], module_map_headers(text))
    return unittest.end(env)

_module_map_headers_test = unittest.make(_module_map_headers_test_impl)

def _own_framework_module_test_impl(ctx):
    """file_picker: its map goes beside its public headers, without `framework`."""
    env = unittest.begin(ctx)
    store = pod_store("file_picker", _file_picker(), "//:apple_model.json")
    module_dir = "hdr/file_picker/public/file_picker"
    asserts.equals(env, _FILE_PICKER_MAP.removeprefix("framework "), store.files.get(module_dir + "/module.modulemap"))

    # The umbrella header it names is the pod's own, served beside it as the framework's Headers
    # holds it; CocoaPods generates none for a pod with its own module map.
    asserts.equals(env, _INCLUDE + "/file_picker-umbrella.h", store.links.get(module_dir + "/file_picker-umbrella.h"))
    asserts.equals(env, [], [p for p in store.files if "umbrella" in p])
    return unittest.end(env)

_own_framework_module_test = unittest.make(_own_framework_module_test_impl)

def _own_map_left_test_impl(ctx):
    """A library module map, and the map of a pod with Swift, stay where the pod has them."""
    env = unittest.begin(ctx)
    library = pod_store("file_picker", _file_picker(module_map = _FILE_PICKER_MAP.removeprefix("framework ")), "//:m")
    asserts.equals(env, [], [p for p in library.files if p.endswith(".modulemap")])
    swift = pod_store("file_picker", _file_picker(sources = ["file_picker/Sources/file_picker/Plugin.swift"]), "//:m")
    asserts.equals(env, [], [p for p in swift.files if p.endswith(".modulemap")])
    return unittest.end(env)

_own_map_left_test = unittest.make(_own_map_left_test_impl)

def _library_module_test_impl(ctx):
    """The generated module of a pod is the same with `use_frameworks!` in the Podfile and without it."""
    env = unittest.begin(ctx)
    umbrella = "#import \"FilePickerPlugin.h\"\n"
    own = {"generated_umbrella_header": umbrella, "module_map": None}
    module_dir = "hdr/file_picker/public/file_picker"
    library_map = _FILE_PICKER_MAP.removeprefix("framework ")
    for generated in (_FILE_PICKER_MAP, library_map):
        store = pod_store("file_picker", _file_picker(module_map = generated) | own, "//:m")
        asserts.equals(env, library_map, store.files.get(module_dir + "/module.modulemap"))
        asserts.equals(env, umbrella, store.files.get(module_dir + "/file_picker-umbrella.h"))
    return unittest.end(env)

_library_module_test = unittest.make(_library_module_test_impl)

def store_test_suite(name):
    """Declares the suite: one `small` test target per test.

    Args:
        name: The suite's name.
    """
    unittest.suite(
        name,
        *[partial.make(test, size = "small") for test in [
            _without_framework_test,
            _module_map_headers_test,
            _own_framework_module_test,
            _own_map_left_test,
            _library_module_test,
        ]]
    )
