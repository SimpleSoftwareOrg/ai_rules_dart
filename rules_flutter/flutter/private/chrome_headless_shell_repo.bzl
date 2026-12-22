"""`@flutter_chrome_headless_shell`: rules_dart's pinned `chrome-headless-shell` under its rules_flutter name.

Users list the repository in `use_repo` of the `flutter` extension; it holds only
aliases, so declaring it downloads nothing. The browser, its version and its
hashes are rules_dart's (`@rules_dart//dart/web:chrome_headless_shell`).
"""

visibility(["//flutter/..."])

# Target of the generated repository to the rules_dart label behind it.
CHROME_HEADLESS_SHELL_ALIASES = {
    "all_files": str(Label("@rules_dart//dart/internal:chrome_headless_shell_all_files")),
    "browser/chrome-headless-shell": str(Label("@rules_dart//dart/web:chrome_headless_shell")),
    "chrome_headless_shell": str(Label("@rules_dart//dart/web:chrome_headless_shell")),
    "fonts/fonts.conf": str(Label("@rules_dart//dart/internal:chrome_headless_shell_fonts_conf")),
}

def chrome_headless_shell_alias_repo_impl(repository_ctx):
    """Generates the aliases.

    Args:
      repository_ctx: The repository context.

    Returns:
      Reproducible repository metadata.
    """
    repository_ctx.file("BUILD.bazel", "".join([
        '''alias(
    name = %r,
    actual = %r,
    visibility = ["//visibility:public"],
)
''' % (name, actual)
        for name, actual in CHROME_HEADLESS_SHELL_ALIASES.items()
    ]))
    return repository_ctx.repo_metadata(reproducible = True)

chrome_headless_shell_alias_repo = repository_rule(
    implementation = chrome_headless_shell_alias_repo_impl,
    doc = "Aliases rules_dart's pinned `chrome-headless-shell` repository.",
)
