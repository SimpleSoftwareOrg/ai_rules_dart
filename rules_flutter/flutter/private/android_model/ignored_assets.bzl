"""Which files of an Android assets folder stay out of the app, as the Android Gradle plugin decides."""

# The plugin's own list (`PatternBasedFileFilter`), for a variant that sets no `ignoreAssetsPattern`.
DEFAULT_IGNORED_ASSETS = ["!.svn", "!.git", "!.ds_store", "!*.scc", ".*", "<dir>_*", "!CVS", "!thumbs.db", "!picasa.ini", "!*~"]

def _name_ignored(name, is_dir, patterns):
    for pattern in patterns:
        pattern = pattern.removeprefix("!")
        if pattern.startswith("<dir>"):
            if not is_dir:
                continue
            pattern = pattern.removeprefix("<dir>")
        if pattern.startswith("<file>"):
            if is_dir:
                continue
            pattern = pattern.removeprefix("<file>")
        pattern = pattern.lower()
        if pattern.startswith("*"):
            hit = name.endswith(pattern[1:])
        elif len(pattern) > 1 and pattern.endswith("*"):
            hit = name.startswith(pattern[:-1])
        else:
            hit = name == pattern
        if hit:
            return True
    return False

def asset_ignored(path, patterns):
    """Whether a file stays out, by its own name or that of a folder it is in.

    Args:
      path: the file's path below the assets folder.
      patterns: aapt's ignore patterns, as `ignoreAssetsPattern` splits them.

    Returns:
      True or False.
    """
    names = path.lower().split("/")
    for i, name in enumerate(names):
        if _name_ignored(name, i < len(names) - 1, patterns):
            return True
    return False
