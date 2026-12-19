"""Unit tests for the Linux runner's GTK3 link inputs.

Regression coverage for the two-sysroot link failure: the Chromium sysroot's
`usr/lib/<triple>/` holds GNU ld scripts for the C runtime (`libm.so`,
`libc.so`, `libtermcap.so`) whose absolute `GROUP(/lib/...)` paths lld rewrites
only for scripts found under `--sysroot`. Putting that directory on the `-l`
search path lets it answer the cc toolchain's own `-lm`, and the link dies with
`cannot open /lib/x86_64-linux-gnu/libm.so.6` for a file that exists.
"""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:flutter_linux_application.bzl", "gtk3_sysroot_link_inputs", "linux_sysroot_flags")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_LIB_DIR = "external/sysroot/usr/lib/x86_64-linux-gnu"

def _fake_file(dirname, basename):
    return struct(dirname = dirname, basename = basename, path = dirname + "/" + basename)

def _sysroot_files():
    """A stand-in for the sysroot filegroup: GTK3 plus the C runtime ld scripts."""
    names = [
        "libgtk-3.so",
        "libgdk-3.so",
        "libpangocairo-1.0.so",
        "libpango-1.0.so",
        "libharfbuzz.so",
        "libatk-1.0.so",
        "libcairo-gobject.so",
        "libcairo.so",
        "libgdk_pixbuf-2.0.so",
        "libgio-2.0.so",
        "libgobject-2.0.so",
        "libglib-2.0.so",
        # The landmines.
        "libc.so",
        "libm.so",
        "libtermcap.so",
        # Versioned sonames, present in the same directory.
        "libgtk-3.so.0",
        "libm.so.6",
    ]
    return [_fake_file(_LIB_DIR, n) for n in names] + [
        _fake_file("external/sysroot/usr/include/gtk-3.0/gtk", "gtk.h"),
    ]

def _selects_only_gtk3_libraries_test_impl(ctx):
    env = unittest.begin(ctx)
    result = gtk3_sysroot_link_inputs(_sysroot_files(), _LIB_DIR)
    selected = [f.basename for f in result.libs]
    asserts.equals(env, 12, len(selected))
    for landmine in ["libc.so", "libm.so", "libtermcap.so", "libm.so.6"]:
        asserts.false(
            env,
            landmine in selected,
            "the C runtime entry {} must never be linked by rules_flutter".format(landmine),
        )
    asserts.true(env, "libgtk-3.so" in selected)
    return unittest.end(env)

def _never_adds_a_library_search_path_test_impl(ctx):
    env = unittest.begin(ctx)
    result = gtk3_sysroot_link_inputs(_sysroot_files(), _LIB_DIR)
    for flag in result.link_flags:
        asserts.false(
            env,
            flag.startswith("-L") or flag.startswith("-Wl,-L"),
            "the sysroot must never join the -l search path, got: " + flag,
        )
        asserts.false(
            env,
            flag.startswith("-l"),
            "GTK3 is linked as files, not with -l, got: " + flag,
        )
    asserts.equals(env, ["-Wl,-rpath-link," + _LIB_DIR], result.link_flags)
    return unittest.end(env)

def _ignores_matching_names_outside_the_lib_dir_test_impl(ctx):
    env = unittest.begin(ctx)
    files = _sysroot_files() + [_fake_file("external/sysroot/usr/lib", "libgtk-3.so")]
    result = gtk3_sysroot_link_inputs(files, _LIB_DIR)
    for f in result.libs:
        asserts.equals(env, _LIB_DIR, f.dirname)
    return unittest.end(env)

def _fake_sysroot_target(arch, x11_first = False):
    triple = "aarch64-linux-gnu" if arch == "arm64" else "x86_64-linux-gnu"
    lib_dir = "external/sysroot/usr/lib/" + triple
    names = [
        "libgtk-3.so",
        "libgdk-3.so",
        "libpangocairo-1.0.so",
        "libpango-1.0.so",
        "libharfbuzz.so",
        "libatk-1.0.so",
        "libcairo-gobject.so",
        "libcairo.so",
        "libgdk_pixbuf-2.0.so",
        "libgio-2.0.so",
        "libgobject-2.0.so",
        "libglib-2.0.so",
    ]
    lib_files = [_fake_file(lib_dir, n) for n in names] + [
        _fake_file(lib_dir, "libX11.so.6"),
        _fake_file(lib_dir, "libc.so"),
    ]
    x11_files = [
        _fake_file("external/sysroot/x11_include/X11", "Xlib.h"),
        _fake_file("external/sysroot/usr/include/X11/Xtrans", "Xtrans.c"),
    ]
    gtk_files = [
        _fake_file("external/sysroot/usr/include/gtk-3.0/gtk", "gtk.h"),
        _fake_file(lib_dir + "/glib-2.0/include", "glibconfig.h"),
        _fake_file(lib_dir + "/dbus-1.0/include/dbus", "dbus-arch-deps.h"),
    ]
    all_files = (x11_files + gtk_files + lib_files) if x11_first else (gtk_files + lib_files + x11_files)
    return {
        DefaultInfo: struct(files = depset(all_files)),
    }

def _sysroot_flags_x11_isolated_for_both_arches_test_impl(ctx):
    env = unittest.begin(ctx)
    for arch, x11_first, triple in [
        ("x64", False, "x86_64-linux-gnu"),
        ("arm64", True, "aarch64-linux-gnu"),
    ]:
        flags = linux_sysroot_flags(_fake_sysroot_target(arch, x11_first = x11_first), arch)
        asserts.true(
            env,
            "external/sysroot/x11_include" in flags.system_include_dirs,
            "expected isolated x11_include for {}: {}".format(arch, flags.system_include_dirs),
        )
        asserts.false(
            env,
            "external/sysroot/usr/include" in flags.system_include_dirs,
            "bare usr/include must never be on include path for {}: {}".format(arch, flags.system_include_dirs),
        )
        asserts.true(
            env,
            ("external/sysroot/usr/lib/" + triple + "/glib-2.0/include") in flags.system_include_dirs,
            "expected multiarch glib include for {}".format(arch),
        )
    return unittest.end(env)

def _sysroot_flags_splits_compile_and_link_inputs_test_impl(ctx):
    env = unittest.begin(ctx)
    for arch in ("x64", "arm64"):
        flags = linux_sysroot_flags(_fake_sysroot_target(arch), arch)
        compile_paths = [f.path for f in flags.compile_headers]
        link_paths = [f.path for f in flags.link_libs]
        asserts.true(
            env,
            any([p.endswith("/x11_include/X11/Xlib.h") for p in compile_paths]),
            "compile_headers must include x11_include/X11/Xlib.h for {}".format(arch),
        )
        asserts.true(
            env,
            any([p.endswith("/glib-2.0/include/glibconfig.h") for p in compile_paths]),
            "compile_headers must include glibconfig.h for {}".format(arch),
        )
        asserts.true(
            env,
            any([p.endswith("/dbus-1.0/include/dbus/dbus-arch-deps.h") for p in compile_paths]),
            "compile_headers must include dbus-arch-deps.h for {}".format(arch),
        )
        asserts.true(
            env,
            any([p.endswith("/X11/Xtrans/Xtrans.c") for p in compile_paths]),
            "compile_headers must include included Xtrans.c for {}".format(arch),
        )
        asserts.false(
            env,
            any([p.endswith(".so") or ".so." in p for p in compile_paths]),
            "compile_headers must not include .so files for {}: {}".format(arch, compile_paths),
        )
        asserts.true(
            env,
            any([p.endswith("/libgtk-3.so") for p in link_paths]) and any([p.endswith("/libX11.so.6") for p in link_paths]) and any([p.endswith("/libc.so") for p in link_paths]),
            "link_libs must include .so, .so.*, and linker scripts for {}".format(arch),
        )
        asserts.false(
            env,
            any([p.endswith(".h") or "/include/" in p or "/x11_include/" in p for p in link_paths]),
            "link_libs must not include headers or include dirs for {}: {}".format(arch, link_paths),
        )
    return unittest.end(env)

_selects_only_gtk3_libraries_test = unittest.make(_selects_only_gtk3_libraries_test_impl)
_never_adds_a_library_search_path_test = unittest.make(_never_adds_a_library_search_path_test_impl)
_ignores_matching_names_outside_the_lib_dir_test = unittest.make(_ignores_matching_names_outside_the_lib_dir_test_impl)
_sysroot_flags_x11_isolated_for_both_arches_test = unittest.make(_sysroot_flags_x11_isolated_for_both_arches_test_impl)
_sysroot_flags_splits_compile_and_link_inputs_test = unittest.make(_sysroot_flags_splits_compile_and_link_inputs_test_impl)

def linux_sysroot_link_test_suite(name):
    small_unittest_suite(
        name,
        _selects_only_gtk3_libraries_test,
        _never_adds_a_library_search_path_test,
        _ignores_matching_names_outside_the_lib_dir_test,
        _sysroot_flags_x11_isolated_for_both_arches_test,
        _sysroot_flags_splits_compile_and_link_inputs_test,
    )
