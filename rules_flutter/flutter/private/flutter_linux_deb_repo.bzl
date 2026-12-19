"""Repository rule for pinned Debian Bullseye `.deb` libraries for Linux plugins.

Downloads pinned Debian 11 (bullseye) `.deb` packages from
`https://snapshot.debian.org` for `amd64` (`x64`) or `arm64`, matching the
glibc baseline of Chromium's Bullseye sysroot. Each `.deb` is unpacked into
`data.tar.xz` via Bazel's built-in JVM archive extractors (`ar` + `tar.xz`)
without requiring host `dpkg-deb` or `ar` binaries.

Only isolated header directories (`*_include/<subdir>`) and dereferenced
shared libraries (`libs/lib*.so`) are retained in the generated repository; the
unpacked `usr/include` and `usr/lib` trees are deleted so `-L` or bare
`usr/include` can never shadow the C++ toolchain's own C runtime.
"""

load(":artifact_urls.bzl", "require_sha256")
load(":download.bzl", "pinned_download_and_extract")
load(":engine_helpers.bzl", "linux_multiarch_triple")

visibility(["//flutter/..."])

_SNAPSHOT_DEBIAN_BASE_URL = "https://snapshot.debian.org/archive/debian/20250101T000000Z/"

_ARCH_TO_DEB = {
    "x64": "amd64",
    "arm64": "arm64",
}

# Pinned Debian Bullseye `.deb` descriptors per library bundle and Debian arch.
# Each bundle entry defines:
#   debs: arch -> tuple of (package_name, pool_path, sha256)
#   libraries: tuple of library descriptors to expose as `cc_library` targets
LINUX_DEB_BUNDLES = {
    "libsecret": struct(
        debs = {
            "amd64": (
                ("libsecret-1-0", "pool/main/libs/libsecret/libsecret-1-0_0.20.4-2_amd64.deb", "b34b1471fdf786cc28912b7130d4db00b54807ffe9133fed03673b54651a62d2"),
                ("libsecret-1-dev", "pool/main/libs/libsecret/libsecret-1-dev_0.20.4-2_amd64.deb", "8b3c260998f236751456f73250280f8ddfc1dc5ae719e21ab147345a3b393e9c"),
            ),
            "arm64": (
                ("libsecret-1-0", "pool/main/libs/libsecret/libsecret-1-0_0.20.4-2_arm64.deb", "ba53dfdf0d149d03b06ee54388259a074218e8061aa51e80cbe9f5a21e224a84"),
                ("libsecret-1-dev", "pool/main/libs/libsecret/libsecret-1-dev_0.20.4-2_arm64.deb", "4b0b3bfa2628eb2ecef14b55becb58ce24d6667dfb4d60715c38cd10f5e6bc48"),
            ),
        },
        libraries = (
            struct(
                name = "libsecret-1",
                include_src = "usr/include/libsecret-1/libsecret",
                include_dir = "libsecret_1_include",
                include_subdir = "libsecret",
                so_name = "libsecret-1.so",
                defines = (),
                deps = (),
            ),
        ),
    ),
    "appindicator": struct(
        debs = {
            "amd64": (
                ("libayatana-appindicator3-1", "pool/main/liba/libayatana-appindicator/libayatana-appindicator3-1_0.5.5-2+deb11u2_amd64.deb", "9b20900f22719bdc6141756c4b13c7eb2d7c621410e466584e0ac6331ceeb243"),
                ("libayatana-appindicator3-dev", "pool/main/liba/libayatana-appindicator/libayatana-appindicator3-dev_0.5.5-2+deb11u2_amd64.deb", "6b27180c6896fbac25feaa078ff29b58feb26852b0a033a5232e729674028220"),
                ("libayatana-indicator3-7", "pool/main/liba/libayatana-indicator/libayatana-indicator3-7_0.8.4-1+deb11u2_amd64.deb", "5060f593d0a7b82674ce57c9801175923b01ef80926eb1a30f0412ccfab547b7"),
                ("libayatana-indicator3-dev", "pool/main/liba/libayatana-indicator/libayatana-indicator3-dev_0.8.4-1+deb11u2_amd64.deb", "0d5f5b0da8ae0abfea8febac935211560752eb90de0cfbf6ba6d6426dbb39b45"),
                ("libdbusmenu-glib4", "pool/main/libd/libdbusmenu/libdbusmenu-glib4_18.10.20180917~bzr492+repack1-2_amd64.deb", "3007965cbb62f1a39467f3fefaa9fadc1456cfef55689769f09b6bf5c3ca9e8b"),
                ("libdbusmenu-glib-dev", "pool/main/libd/libdbusmenu/libdbusmenu-glib-dev_18.10.20180917~bzr492+repack1-2_amd64.deb", "e0e39f392b27096667a1be1472d10ebd65d87e5533a3d7925836f60594695d6f"),
            ),
            "arm64": (
                ("libayatana-appindicator3-1", "pool/main/liba/libayatana-appindicator/libayatana-appindicator3-1_0.5.5-2+deb11u2_arm64.deb", "570ed200e4951dd22fc92ad09b05bd5d252ac1249b58a35a6efe0d57535be2f6"),
                ("libayatana-appindicator3-dev", "pool/main/liba/libayatana-appindicator/libayatana-appindicator3-dev_0.5.5-2+deb11u2_arm64.deb", "b3bada5124e6859d72a61efdd5bbae54a1c73150787986d111c43575466afa89"),
                ("libayatana-indicator3-7", "pool/main/liba/libayatana-indicator/libayatana-indicator3-7_0.8.4-1+deb11u2_arm64.deb", "5c54d825644821580fecb3ad2c26373df4832efd5fea4396420ccbe8eb25fb8f"),
                ("libayatana-indicator3-dev", "pool/main/liba/libayatana-indicator/libayatana-indicator3-dev_0.8.4-1+deb11u2_arm64.deb", "bb3520d575f364a5629cc2d215fe9731a540b904cab02f7dc2d9829afeead695"),
                ("libdbusmenu-glib4", "pool/main/libd/libdbusmenu/libdbusmenu-glib4_18.10.20180917~bzr492+repack1-2_arm64.deb", "a2dba57f752aec52b83d3a9047c301174b41d047ddfb156b19ef4f5e2cbd4b0e"),
                ("libdbusmenu-glib-dev", "pool/main/libd/libdbusmenu/libdbusmenu-glib-dev_18.10.20180917~bzr492+repack1-2_arm64.deb", "829eeccf6cbbaa143957d5406abfb576f5693d13a66724859c29605ff5ed088d"),
            ),
        },
        libraries = (
            struct(
                name = "dbusmenu-glib-0.4",
                include_src = "usr/include/libdbusmenu-glib-0.4/libdbusmenu-glib",
                include_dir = "dbusmenu_glib_include",
                include_subdir = "libdbusmenu-glib",
                so_name = "libdbusmenu-glib.so",
                defines = (),
                deps = (),
            ),
            struct(
                name = "ayatana-indicator3-0.4",
                include_src = "usr/include/libayatana-indicator3-0.4/libayatana-indicator",
                include_dir = "ayatana_indicator3_include",
                include_subdir = "libayatana-indicator",
                so_name = "libayatana-indicator3.so",
                defines = (),
                deps = (),
            ),
            struct(
                name = "ayatana-appindicator3-0.1",
                include_src = "usr/include/libayatana-appindicator3-0.1/libayatana-appindicator",
                include_dir = "ayatana_appindicator3_include",
                include_subdir = "libayatana-appindicator",
                so_name = "libayatana-appindicator3.so",
                # Plugins like `tray_manager` and `system_tray` probe
                # `ayatana-appindicator3-0.1` first in CMake and set
                # `HAVE_AYATANA` so `#include <libayatana-appindicator/app-indicator.h>`
                # is selected instead of the legacy `<libappindicator/app-indicator.h>`.
                defines = ("HAVE_AYATANA",),
                deps = (":dbusmenu-glib-0.4", ":ayatana-indicator3-0.4"),
            ),
        ),
    ),
}

def validate_linux_deb_downloads(bundle, target_arch, bundles = LINUX_DEB_BUNDLES):
    """Validates and returns pinned Debian `.deb` download descriptors.

    Args:
        bundle: Bundle key in `bundles` (`"libsecret"` or `"appindicator"`).
        target_arch: Target architecture (`"x64"` or `"arm64"`).
        bundles: Bundle table to resolve from (overridable in unit tests).

    Returns:
        A `struct(deb_arch, triple, debs, libraries)` with validated URLs and
        64-char SHA-256 checksums.
    """
    if bundle not in bundles:
        fail("Unsupported Linux deb bundle: {}".format(bundle))
    deb_arch = _ARCH_TO_DEB.get(target_arch)
    if not deb_arch:
        fail("Unsupported Linux deb architecture: {}".format(target_arch))
    spec = bundles[bundle]
    if deb_arch not in spec.debs:
        fail("Linux deb bundle {} has no packages for architecture {}.".format(bundle, deb_arch))

    verified_debs = []
    for pkg_name, pool_path, deb_sha256 in spec.debs[deb_arch]:
        if not pkg_name:
            fail("Linux deb package name is required.")
        if not pool_path:
            fail("Linux deb pool_path is required for package {}.".format(pkg_name))
        deb_url = _SNAPSHOT_DEBIAN_BASE_URL + pool_path
        verified_debs.append(struct(
            name = pkg_name,
            url = deb_url,
            sha256 = require_sha256(deb_sha256, deb_url),
        ))

    return struct(
        deb_arch = deb_arch,
        triple = linux_multiarch_triple(target_arch),
        debs = verified_debs,
        libraries = spec.libraries,
    )

def _copy_dir(repository_ctx, src_rel, dst_rel):
    """Copies an extracted include directory into an isolated staging directory."""
    src = repository_ctx.path(src_rel)
    if not src.exists:
        fail("Extracted Debian package is missing {}.".format(src_rel))
    dst_parent = dst_rel.rpartition("/")[0]
    if "windows" in repository_ctx.os.name.lower():
        result = repository_ctx.execute([
            "powershell",
            "-NoProfile",
            "-Command",
            "New-Item -ItemType Directory -Force -Path '{}' | Out-Null; Copy-Item -Recurse -Force '{}' '{}'".format(dst_parent, src_rel, dst_rel),
        ])
    else:
        mkdir_res = repository_ctx.execute(["mkdir", "-p", dst_parent])
        if mkdir_res.return_code != 0:
            fail("Failed to create {} directory: {}".format(dst_parent, mkdir_res.stderr))
        result = repository_ctx.execute(["cp", "-RL", src_rel, dst_rel])
    if result.return_code != 0:
        fail("Failed to copy {} to {}: {}".format(src_rel, dst_rel, result.stderr))

def _copy_lib(repository_ctx, src_rel, dst_rel):
    """Copies a dereferenced `.so` target into `libs/` without symlinks."""
    src = repository_ctx.path(src_rel)
    if not src.exists:
        fail("Extracted Debian package is missing {}.".format(src_rel))
    resolved = str(src.realpath)
    dst_parent = dst_rel.rpartition("/")[0]
    if "windows" in repository_ctx.os.name.lower():
        result = repository_ctx.execute([
            "powershell",
            "-NoProfile",
            "-Command",
            "New-Item -ItemType Directory -Force -Path '{}' | Out-Null; Copy-Item -Force '{}' '{}'".format(dst_parent, resolved, dst_rel),
        ])
    else:
        mkdir_res = repository_ctx.execute(["mkdir", "-p", dst_parent])
        if mkdir_res.return_code != 0:
            fail("Failed to create {} directory: {}".format(dst_parent, mkdir_res.stderr))
        result = repository_ctx.execute(["cp", resolved, dst_rel])
    if result.return_code != 0:
        fail("Failed to copy {} to {}: {}".format(src_rel, dst_rel, result.stderr))

def _render_cc_library(lib):
    """Renders one `cc_library` block with isolated headers and explicit `.so` input."""
    extra_lines = []
    if lib.defines:
        extra_lines.append("    defines = {},".format(repr(list(lib.defines))))
    if lib.deps:
        extra_lines.append("    deps = {},".format(repr(list(lib.deps))))
    extra = ("\n" + "\n".join(extra_lines)) if extra_lines else ""
    return """cc_library(
    name = "{name}",
    hdrs = glob(["{include_dir}/**/*.h"]),
    additional_linker_inputs = ["libs/{so_name}"],
    includes = ["{include_dir}"],
    linkopts = ["$(execpath libs/{so_name})"],
    target_compatible_with = ["@platforms//os:linux"],
    visibility = ["//visibility:public"],{extra}
)""".format(
        name = lib.name,
        include_dir = lib.include_dir,
        so_name = lib.so_name,
        extra = extra,
    )

def _flutter_linux_deb_repo_impl(repository_ctx):
    spec = validate_linux_deb_downloads(
        bundle = repository_ctx.attr.bundle,
        target_arch = repository_ctx.attr.target_arch,
    )

    for deb in spec.debs:
        tmp_dir = "_deb_" + deb.name
        pinned_download_and_extract(
            repository_ctx,
            url = deb.url,
            sha256 = deb.sha256,
            output = tmp_dir,
        )
        repository_ctx.extract(
            archive = tmp_dir + "/data.tar.xz",
            output = "_sysroot",
        )
        repository_ctx.delete(tmp_dir)

    for lib in spec.libraries:
        _copy_dir(
            repository_ctx,
            "_sysroot/" + lib.include_src,
            lib.include_dir + "/" + lib.include_subdir,
        )
        _copy_lib(
            repository_ctx,
            "_sysroot/usr/lib/{}/{}".format(spec.triple, lib.so_name),
            "libs/" + lib.so_name,
        )

    repository_ctx.delete("_sysroot")

    rules = [_render_cc_library(lib) for lib in spec.libraries]
    build_content = """# Generated by flutter_linux_deb_repo.bzl
load("@rules_cc//cc:cc_library.bzl", "cc_library")

{rules}
""".format(rules = "\n\n".join(rules))
    repository_ctx.file("BUILD.bazel", build_content)
    return repository_ctx.repo_metadata(reproducible = True)

flutter_linux_deb_repo = repository_rule(
    _flutter_linux_deb_repo_impl,
    doc = "Downloads pinned Debian Bullseye `.deb` libraries for hermetic Linux plugin builds.",
    attrs = {
        "bundle": attr.string(
            mandatory = True,
            doc = "Library bundle name: libsecret or appindicator.",
            values = ["libsecret", "appindicator"],
        ),
        "target_arch": attr.string(
            mandatory = True,
            doc = "Target architecture: x64 or arm64.",
            values = ["x64", "arm64"],
        ),
    },
)
