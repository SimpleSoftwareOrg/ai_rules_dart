# Internal to rules_flutter. No promise; may change in any release.

"""Internal strict-layering check helpers for rules_flutter."""

load(
    "//dart/private:build_settings.bzl",
    _REFUSED_DART_LIBRARIES_ATTR = "REFUSED_DART_LIBRARIES_ATTR",
)
load(
    "//dart/private:dart_import_check.bzl",
    _dart_import_check_aspect = "dart_import_check_aspect",
    _executable_import_check = "executable_import_check",
    _library_import_check = "library_import_check",
)
load("//dart/private:dart_kernel.bzl", _MODULAR_KERNEL_TOOLCHAINS = "MODULAR_KERNEL_TOOLCHAINS")

visibility("public")

EXECUTABLE_IMPORT_CHECK_ATTRS = {
    "_import_check": attr.label(
        doc = "The tool that checks the executable's imports against its direct `deps`.",
        default = Label("//dart:import_check"),
        executable = True,
        cfg = "exec",
    ),
} | _REFUSED_DART_LIBRARIES_ATTR

EXECUTABLE_IMPORT_CHECK_TOOLCHAINS = _MODULAR_KERNEL_TOOLCHAINS

dart_import_check_aspect = _dart_import_check_aspect

def library_import_check(target, ctx, refused = None, suffix = ".import_check"):
    """Checks one library's own sources from an aspect, as `dart_import_check_aspect` does.

    Args:
      target: The target the aspect is applied to.
      ctx: The aspect context, carrying `EXECUTABLE_IMPORT_CHECK_ATTRS` and
        `EXECUTABLE_IMPORT_CHECK_TOOLCHAINS`.
      refused: The `dart:` libraries to refuse, or `None` for the
        `//dart:refused_dart_libraries` entries.
      suffix: The suffix of the stamp's name. Use one of your own, so the
        stamp never collides with `dart_import_check_aspect`'s on a target
        both reach.

    Returns:
      The stamp `File`, or `None` when the target runs no check of its own.
    """
    return _library_import_check(target, ctx, refused, suffix)

def executable_import_check(ctx, own_record, linked = False):
    """Checks an executable's own sources and gathers the stamps below it.

    Args:
      ctx: The executable rule's context, carrying `EXECUTABLE_IMPORT_CHECK_ATTRS`,
        `main`, `srcs` and `deps`, and `EXECUTABLE_IMPORT_CHECK_TOOLCHAINS`.
      own_record: The executable's own `DartPackageInfo`, or `None` when it
        states no package.
      linked: Whether the executable linked per-library kernel modules. When
        True, transitive library stamps are omitted because each library module
        compile already ran `--check-imports`.

    Returns:
      A depset of the check stamps for the `_validation` output group.
    """
    return _executable_import_check(ctx, own_record, linked = linked)
