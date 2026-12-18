"""XML property-list variable substitution (`$(VAR)` / `${VAR}`).

Replaces Xcode-style `$(VAR)`, `${VAR}`, and `$(VAR:default=x)` placeholders
in XML Info.plist and entitlements files before `rules_apple` processes them.
File-backed values (`value_files` / `info_plist_value_files`) are read inside the
tool action so their contents never appear on the action's command line.
"""

visibility(["//flutter/..."])

_TOOL = Label("//flutter/private/tools:plist_values")

_STANDALONE_PRESERVE_VARS = [
    "DEVELOPMENT_LANGUAGE",
    "FLUTTER_BUILD_NAME",
    "FLUTTER_BUILD_NUMBER",
]

_VAR_NAME_FIRST = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_"
_VAR_NAME_REST = _VAR_NAME_FIRST + "0123456789"

def _validate_var_name(label, attr_name, key):
    if not key or key[0] not in _VAR_NAME_FIRST:
        fail("%s: invalid plist variable name %r in %s; names must match [A-Za-z_][A-Za-z0-9_]*" % (
            label,
            key,
            attr_name,
        ))
    for ch in key.elems():
        if ch not in _VAR_NAME_REST:
            fail("%s: invalid plist variable name %r in %s; names must match [A-Za-z_][A-Za-z0-9_]*" % (
                label,
                key,
                attr_name,
            ))

def _flutter_apple_plist_values_impl(ctx):
    overlap = [k for k in ctx.attr.values if k in ctx.attr.value_files]
    if overlap:
        fail("%s: variable(s) %s appear in both values and value_files" % (
            ctx.label,
            ", ".join(sorted(overlap)),
        ))

    default_values = dict(getattr(ctx.attr, "default_values", {}))
    if hasattr(ctx.attr, "development_language"):
        if not ctx.attr.development_language:
            fail("%s: development_language must not be empty" % ctx.label)
        default_values["DEVELOPMENT_LANGUAGE"] = ctx.attr.development_language

    for attr_name, mapping in (
        ("default_values", default_values),
        ("values", ctx.attr.values),
        ("value_files", ctx.attr.value_files),
    ):
        for key in sorted(mapping.keys()):
            _validate_var_name(ctx.label, attr_name, key)

    output = ctx.actions.declare_file("%s/%s" % (ctx.label.name, ctx.file.src.basename))
    arguments = [
        "--input",
        ctx.file.src.path,
        "--output",
        output.path,
        "--source-name",
        ctx.file.src.short_path,
        "--hint",
        getattr(ctx.attr, "hint", "values (or value_files)"),
    ]

    for var in getattr(ctx.attr, "preserve_vars", _STANDALONE_PRESERVE_VARS):
        arguments += ["--preserve", var]

    for key, value in sorted(default_values.items()):
        arguments += ["--default-var", "%s=%s" % (key, value)]

    for key, value in sorted(ctx.attr.values.items()):
        arguments += ["--var", "%s=%s" % (key, value)]

    inputs = [ctx.file.src]
    for key, target in sorted(ctx.attr.value_files.items()):
        # lint-allow: depset-flatten each value_files entry names a single file, not a transitive closure
        files = target[DefaultInfo].files.to_list()
        if len(files) != 1:
            fail("%s: value_files[%r] must resolve to a single file, got %d" % (
                ctx.label,
                key,
                len(files),
            ))
        inputs.append(files[0])
        arguments += ["--var-file", "%s=%s" % (key, files[0].path)]

    ctx.actions.run(
        executable = ctx.executable._tool,
        arguments = arguments,
        inputs = depset(direct = inputs),
        outputs = [output],
        mnemonic = "FlutterApplePlistValues",
        progress_message = "Substituting plist variables for %s" % ctx.label,
        toolchain = None,
    )

    return [DefaultInfo(files = depset([output]))]

_COMMON_ATTRS = {
    "src": attr.label(
        doc = "The XML `Info.plist` or `.entitlements` file to substitute.",
        mandatory = True,
        allow_single_file = True,
    ),
    "values": attr.string_dict(
        doc = "Mapping from placeholder variable name (`$(VAR)` or `${VAR}`) to its XML-escaped replacement string. Values cannot contain other `$(...)` or `${...}` references.",
        default = {},
    ),
    "value_files": attr.string_keyed_label_dict(
        doc = "Mapping from placeholder variable name to a single-file target whose contents provide the replacement string. Trailing newlines are stripped, and contents are read inside the build action without appearing on the command line.",
        allow_files = True,
        default = {},
    ),
    "_tool": attr.label(
        default = _TOOL,
        executable = True,
        cfg = "exec",
        doc = "The `plist_values` host tool performing variable substitution.",
    ),
}

flutter_apple_plist_values = rule(
    implementation = _flutter_apple_plist_values_impl,
    attrs = _COMMON_ATTRS,
    doc = "Substitutes `$(VAR)`, `${VAR}`, and `$(VAR:default=x)` placeholders in an Apple `Info.plist` or `.entitlements` file for standalone `rules_apple` targets such as app extensions.",
)

flutter_apple_plist_values_internal = rule(
    implementation = _flutter_apple_plist_values_impl,
    attrs = _COMMON_ATTRS | {
        "development_language": attr.string(
            doc = "Replacement for `$(DEVELOPMENT_LANGUAGE)`.",
            default = "en",
        ),
        "default_values": attr.string_dict(
            doc = "Default variable values applied when not set in `values` or `value_files`.",
            default = {},
        ),
        "preserve_vars": attr.string_list(
            doc = "Additional variable names preserved for downstream rules.",
            default = [],
        ),
        "hint": attr.string(
            doc = "Attribute hint printed in unknown-variable error messages.",
            default = "info_plist_values (or info_plist_value_files)",
        ),
    },
    doc = "Internal plist-variable substitution rule used by `flutter_ios_app` and `flutter_macos_app`.",
)
