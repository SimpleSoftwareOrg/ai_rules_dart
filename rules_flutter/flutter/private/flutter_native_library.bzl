"""A native library declared as one: a `native_deps` entry, or a web bundle's `native_modules` entry.

A `native_deps` entry is ordinarily just a shared library, and wrapping it here
changes nothing for the app: the wrapper forwards the library's files whole. On
web the wrapper is what a bundle's `native_modules` takes: the bundle directory
also holds Flutter's own `main.dart.wasm`, so only the build can say which served
file is a native module.

`binding_contract` once named the files the library's bindings were generated
from, for the dev tool's reload check. Nothing uses them in 1.0.0 (#918): the
attribute is optional and deprecated, and is removed in 2.0.0 (#921).
"""

load("//flutter:providers.bzl", "FlutterNativeLibraryInfo")

visibility(["//flutter/..."])

# A wasm module belongs here for the same reason a dylib does: the page
# instantiates it once and a hot reload cannot replace the instance, so the
# bindings about to be injected have to be ones that instance can serve. What
# differs is only how it reaches the app — served by URL rather than bundled and
# `dlopen`ed — and that difference is the web rule's, not this one's.
_NATIVE_LIBRARY_EXTENSIONS = ("so", "dylib", "dll", "wasm")

def binding_contract_deprecation(label, binding_contract):
    """The one warning a target that sets the deprecated `binding_contract` prints, or None.

    A deprecation prints one message per target, naming the release that
    removes it (the API stability policy of #432). Nothing uses the files in
    1.0.0 (#918, #921), so there is no replacement to name.

    Args:
        label: The `flutter_native_library` target's label.
        binding_contract: The targets of its `binding_contract`.

    Returns:
        The message, or None when the attribute is unset or empty.
    """
    if not binding_contract:
        return None
    return (
        "WARNING: %s: `binding_contract` of flutter_native_library is deprecated: it is ignored since 1.0.0 " +
        "and will be removed in 2.0.0. Remove the attribute; nothing else changes."
    ) % label

def _flutter_native_library_impl(ctx):
    default = ctx.attr.library[DefaultInfo]
    libraries = [
        f
        # lint-allow: depset-flatten the wrapped library target's own output files
        for f in default.files.to_list()
        if f.extension in _NATIVE_LIBRARY_EXTENSIONS
    ]
    if not libraries:
        fail((
            "%s names `library = %s`, which produces no native library " +
            "(.so/.dylib/.dll/.wasm), so there would be nothing for this " +
            "wrapper to declare."
        ) % (ctx.label, ctx.attr.library.label))
    deprecation = binding_contract_deprecation(ctx.label, ctx.attr.binding_contract)
    if deprecation:
        # buildifier: disable=print
        print(deprecation)

    return [
        # Forwarded whole, so every consumer of a `native_deps` entry — the
        # bundlers, which read the files by extension — sees exactly what it
        # would see if the app had named the library directly.
        DefaultInfo(files = default.files, runfiles = default.default_runfiles),
        FlutterNativeLibraryInfo(
            libraries = depset(libraries),
            binding_contract = depset(ctx.files.binding_contract),
        ),
    ]

# rule_test_coverage: no-actions
flutter_native_library = rule(
    implementation = _flutter_native_library_impl,
    doc = """A native library declared as one: a `native_deps` entry, or a web bundle's `native_modules` entry.

Put the wrapper in `native_deps` where the library itself would have gone:

```starlark
flutter_native_library(
    name = "bridge",
    library = "@my_bridge//bridge:bridge_shared",
)

flutter_application(
    name = "app",
    native_deps = [":bridge"],
    # ...
)
```

The wrapper forwards the library's files whole, so every consumer sees what it
would see if the app had named the library directly. `binding_contract` is
deprecated and ignored (see the attribute).

The library must be visible to this rule: one in another package or module
needs that package's `visibility` to include it, like any other label.
""",
    attrs = {
        "library": attr.label(
            doc = """The native library target, as it would appear in `native_deps` (or in a web bundle's `native_modules`).

A shared library on a native platform; a `.wasm` module on web. Usually a rule's
output, and a checked-in prebuilt file works too.
""",
            allow_files = True,
            mandatory = True,
        ),
        "binding_contract": attr.label_list(
            doc = """Deprecated, removed in 2.0.0. Ignored: remove it, there is no replacement.

Once the files whose bytes decided what the generated bindings may call (a
binding generator's interface description, or the C header of a hand-written FFI
binding). Nothing uses them in 1.0.0. A target that sets it builds as before
and prints one deprecation warning.
""",
            allow_files = True,
        ),
    },
)
