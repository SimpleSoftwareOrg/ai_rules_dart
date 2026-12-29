"""Whether the build has an Xcode, as a value `config_setting(flag_values = ...)` reads."""

visibility(["//flutter/private/settings/..."])

def _xcode_installed_impl(ctx):
    version = ctx.attr._xcode_config[apple_common.XcodeVersionConfig].xcode_version()
    return [config_common.FeatureFlagInfo(value = "true" if version else "false")]

# rule_test_coverage: no-actions
xcode_installed = rule(
    implementation = _xcode_installed_impl,
    attrs = {
        "_xcode_config": attr.label(
            default = configuration_field(fragment = "apple", name = "xcode_config_label"),
            doc = "The Xcode Bazel found on the host, or the one `--xcode_version_config` declares.",
        ),
    },
    doc = "`true` when Bazel knows an Xcode version, else `false`.",
    fragments = ["apple"],
)
