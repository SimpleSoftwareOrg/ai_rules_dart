"""Fetches a git-sourced pub package at its locked commit.

`flutter.pub` and `android_model` serve git entries at their locked commit:
`fetch_git` performs the phase-1 bare transport fetch once per `(url, commit)`
and refuses repositories with git submodules, and `materialize_git` runs
phase-2 verification and tree extraction as often as needed (for one package's
`path` or for the whole checkout).
"""

# buildifier: disable=bzl-visibility
load(
    "@rules_dart//dart/pub/internal:pinned_sources.bzl",
    "git_materialize",
    "git_transport_fetch",
    "pinned_source_error",
)

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/pub/internal:pub_scan.bzl", "check_package_symlinks", "run_pub_archive_scan")

visibility(["//flutter/..."])

def git_package_subdir(path):
    """The lock entry's `path` inside the repository; `.` for its root."""
    path = path.strip() if path else "."
    return path or "."

def _scrubbed_git_env(ctx, empty, empty_dir, bare_abs):
    """Host-isolated git environment for inspecting the fetched bare repository."""
    env = {
        "HOME": empty_dir,
        "XDG_CONFIG_HOME": empty_dir,
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_CONFIG_GLOBAL": empty,
        "GIT_CONFIG_SYSTEM": empty,
        "GIT_CONFIG_COUNT": None,
        "GIT_CONFIG_PARAMETERS": None,
        "GIT_NO_REPLACE_OBJECTS": "1",
        "GIT_TEMPLATE_DIR": empty_dir,
        "GIT_OBJECT_DIRECTORY": bare_abs + "/objects",
        "GIT_COMMON_DIR": bare_abs,
        "GIT_ALTERNATE_OBJECT_DIRECTORIES": None,
        "GIT_DIR": None,
        "GIT_WORK_TREE": None,
        "GIT_INDEX_FILE": None,
        "GIT_NAMESPACE": None,
        "GIT_REPLACE_REF_BASE": None,
        "GIT_CEILING_DIRECTORIES": None,
        "GIT_PREFIX": None,
        "GIT_DISCOVERY_ACROSS_FILESYSTEM": None,
    }
    for var in ctx.os.environ:
        if var not in env and var.startswith("GIT_"):
            env[var] = None
    return env

def find_submodule_entry(ls_tree_stdout):
    """Finds the first git submodule indicator in `git ls-tree -r -z` output.

    Args:
      ls_tree_stdout: NUL-separated stdout from `git ls-tree -r -z`.

    Returns:
      The first submodule (`.gitmodules` or `160000` gitlink) path, or None.
    """
    for entry in ls_tree_stdout.split("\0"):
        if not entry:
            continue
        meta, sep, path = entry.partition("\t")
        if not sep:
            continue
        if meta.startswith("160000 ") or path == ".gitmodules" or path.endswith("/.gitmodules"):
            return path
    return None

def _refuse_submodules(ctx, bare, resolved_ref, url, what):
    """Fails clearly when `resolved_ref` in `bare` declares or contains git submodules."""
    empty_dir = str(ctx.path("_git_empty"))
    empty = str(ctx.path("_git_empty_config"))
    bare_abs = str(ctx.path(bare))
    res = ctx.execute(
        [
            "git",
            "--no-replace-objects",
            "--git-dir=" + bare_abs,
            "-c",
            "core.hooksPath=" + empty_dir,
            "-c",
            "core.fsmonitor=false",
            "-c",
            "core.untrackedCache=false",
            "ls-tree",
            "-r",
            "-z",
            str(resolved_ref),
        ],
        environment = _scrubbed_git_env(ctx, empty, empty_dir, bare_abs),
    )
    if res.return_code != 0:
        return
    submodule = find_submodule_entry(res.stdout)
    if submodule != None:
        fail("%s: git repository %s at %s uses git submodules (%s), which are not supported. Vendor the submodule sources or use a repository without submodules." % (what, url, resolved_ref, submodule))

def fetch_git(ctx, url, resolved_ref, what, bare = "_git_bare", package_name = "", version = "", rule = "pub package"):
    """Fetches a pinned commit once into `bare` and refuses repositories with submodules.

    Args:
        ctx: The repository context.
        url: The git remote (or `file://` URL).
        resolved_ref: The locked 40-hex commit.
        what: Human-readable label for diagnostics.
        bare: Repository-relative directory for the temporary bare clone.
        package_name: Optional package name for `pinned_source_error`.
        version: Optional version for `pinned_source_error`.
        rule: Rule name for `pinned_source_error`.
    """
    err = pinned_source_error("git", package_name or what, version or str(resolved_ref), resolved_ref = resolved_ref, rule = rule)
    if err:
        fail(err)
    git_transport_fetch(ctx, url, bare, resolved_ref, what)
    _refuse_submodules(ctx, bare, resolved_ref, url, what)

def materialize_git(ctx, bare, resolved_ref, path, package_name, what, output = "", archive_name = None):
    """Materializes `path` (or `.` for the whole tree) from `bare` into `output`.

    Args:
        ctx: The repository context.
        bare: The bare repository populated by `fetch_git`.
        resolved_ref: The locked 40-hex commit.
        path: Subdirectory inside the repository (`"."` for the whole checkout).
        package_name: Package name for archive scan and symlink diagnostics.
        what: Human-readable label for diagnostics.
        output: Directory to extract into, relative to the repository.
        archive_name: Optional temporary tar path relative to the repository.
    """
    subdir = git_package_subdir(path)
    archive = ctx.path(archive_name or ("_git_%s.tar" % package_name))
    spec = resolved_ref if subdir == "." else resolved_ref + ":" + subdir
    git_materialize(ctx, bare, resolved_ref, archive, spec, what)

    # `git archive` output is a plain tar: refuse hostile entries from its
    # headers before the extractor trusts them, as for a hosted archive.
    run_pub_archive_scan(ctx, archive, package_name)
    ctx.extract(archive, output = output)
    ctx.delete(archive)
    check_package_symlinks(ctx, package_name, root = output)

def fetch_git_package(ctx, package_name, version, url, resolved_ref, path, rule, output = ""):
    """Fetches one git package's tree into `output` (the repository root by default).

    Args:
        ctx: The repository context.
        package_name: The pub package name, for messages and the scan.
        version: The locked version, for messages.
        url: The git remote.
        resolved_ref: The locked 40-hex commit.
        path: The package's directory inside the git repository.
        rule: The repository rule's name, for messages.
        output: The directory to extract into, relative to the repository.
    """
    what = '%s "%s"' % (rule, package_name)
    bare = "_git_bare_" + package_name
    fetch_git(ctx, url, resolved_ref, what, bare = bare, package_name = package_name, version = version, rule = rule)
    materialize_git(ctx, bare, resolved_ref, path, package_name, what, output = output)
    ctx.delete(ctx.path(bare))
