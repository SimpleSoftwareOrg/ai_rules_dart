"""The narrowed check of one fetched package's `pubspec.yaml` during cycle planning."""

load("//dart/pub/private:pub_symlink.bzl", "pub_symlink_error", "realpath_escapes_root")

visibility(["//dart/..."])

def scratch_pubspec_error(check):
    """Decides one scope-scratch `pubspec.yaml` read without touching the tree.

    The extension reads exactly one file per fetched package, so its scratch
    check covers exactly that: the package root itself and the `pubspec.yaml`
    entry. Anything else in the archive may pass here; the spokes re-fetch
    the same bytes and still run the full walk.

    Args:
      check: A struct with `package_name`, `root_expected_str` (the package
        root's path through its resolved parent), `root_real_str` (the root's
        canonical target), `pubspec_rel` (the pubspec path relative to the
        root, for diagnostics), `exists` (whether the pubspec entry
        resolves), `listed` (whether its name appears in the root listing,
        telling a dangling symlink apart from a missing file), and `real_str`
        (the pubspec's canonical target when it resolves).

    Returns:
      A `pub_symlink_error` diagnostic naming the package when the root does
      not resolve to itself, the pubspec is a dangling symlink or link loop,
      or its target lies outside the root; None when the read may proceed
      (a missing pubspec reads as "").
    """
    if check.root_real_str != check.root_expected_str:
        return pub_symlink_error(check.package_name, ".", check.root_real_str)
    if not check.exists:
        if check.listed:
            return pub_symlink_error(check.package_name, check.pubspec_rel, "(broken symlink)")
        return None
    if realpath_escapes_root(check.root_real_str, check.real_str):
        return pub_symlink_error(check.package_name, check.pubspec_rel, check.real_str)
    return None

def scope_pubspec_path(ctx, package_name, out):
    """Checks one fetched scope package's `pubspec.yaml` and returns its path.

    Args:
      ctx: The module extension context.
      package_name: The pub package being planned, for diagnostics.
      out: The scratch directory the package was extracted into.

    Returns:
      The `pubspec.yaml` path relative to the extension's working directory,
      or None when the package ships none. A link that resolves inside the
      package is fine. Fails with today's `pub_symlink_error` diagnostic when
      the root does not resolve to itself, the pubspec dangles or loops, or
      its target escapes the root. Uses only Bazel's path and repository
      APIs, never host tools.
    """
    root = ctx.path(out)
    if not root.exists or not root.is_dir:
        return None
    parent, _, base = out.rpartition("/")
    if parent == "":
        parent = "."
    pubspec = out + "/pubspec.yaml"
    entry = ctx.path(pubspec)
    found = entry.exists
    real_str = str(entry.realpath) if found else ""
    listed = False
    if not found:
        for child in root.readdir():
            if child.basename == "pubspec.yaml":
                listed = True
    err = scratch_pubspec_error(struct(
        package_name = package_name,
        root_expected_str = str(ctx.path(parent).realpath) + "/" + base,
        root_real_str = str(root.realpath),
        pubspec_rel = "pubspec.yaml",
        exists = found,
        listed = listed,
        real_str = real_str,
    ))
    if err:
        fail(err)
    if not found:
        return None
    return pubspec
