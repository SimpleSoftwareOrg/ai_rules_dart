"""Refuses the removed `xtool` backend of the Apple macros and rules.

`rules_apple` is the only Apple backend. A macro whose `backend` is `"xtool"`,
or which gets one of the signing attributes only that backend read, declares
`apple_backend_error` in place of its target, so the build fails at analysis
with `XTOOL_REMOVED`. A rule reads the `apple_backend` flag with
`apple_backend_flag_error`.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//flutter/private/settings:apple_backend.bzl", "XTOOL_REMOVED")

visibility(["//flutter/..."])

# The signing attributes only the removed `xtool` backend read.
XTOOL_SIGNING_ATTRIBUTES = (
    "certificate",
    "certificate_password",
    "certificate_password_env",
    "certificate_password_file",
    "zsign",
)

APPLE_BACKEND_FLAG = Label("//flutter/settings:apple_backend")

def apple_backend_message(macro, name, backend, kwargs = {}):
    """Returns the analysis error for the removed backend or its attributes.

    Args:
        macro: The macro's name, for the message.
        name: The target's name, for the message.
        backend: The macro's `backend` argument.
        kwargs: The macro's pass-through attributes, read for the signing
            attributes of the removed backend.

    Returns:
        The message, or None for `backend = "rules_apple"` without them.
    """
    if backend not in ("rules_apple", "xtool"):
        fail("%s: backend must be 'rules_apple', got %r" % (macro, backend))
    if backend == "xtool":
        return "%s: %s: backend = \"xtool\": %s" % (macro, name, XTOOL_REMOVED)
    removed = [key for key in XTOOL_SIGNING_ATTRIBUTES if key in kwargs]
    if removed:
        return "%s: %s: %s: %s" % (macro, name, ", ".join(["'%s'" % key for key in removed]), XTOOL_REMOVED)
    return None

def apple_backend_flag_error(ctx):
    """Fails analysis when the build sets the `apple_backend` flag to `xtool`.

    The rule needs the `_apple_backend` attribute, `apple_backend_flag_attr()`.

    Args:
        ctx: The rule context.
    """
    if ctx.attr._apple_backend[BuildSettingInfo].value == "xtool":
        fail("%s: --@rules_flutter//flutter/settings:apple_backend=xtool: %s" % (ctx.label, XTOOL_REMOVED))

def apple_backend_flag_attr():
    """The `_apple_backend` attribute `apple_backend_flag_error` reads."""
    return attr.label(
        default = APPLE_BACKEND_FLAG,
        providers = [BuildSettingInfo],
        doc = "The `apple_backend` flag, so that the removed `xtool` value fails analysis.",
    )

def _apple_backend_error_impl(ctx):
    fail(ctx.attr.message)

apple_backend_error = rule(
    implementation = _apple_backend_error_impl,
    attrs = {
        "message": attr.string(
            mandatory = True,
            doc = "The analysis error, naming the macro and the target.",
        ),
    },
    doc = "Stands in for the target of a macro that asked for the removed `xtool` backend, failing analysis.",
)
