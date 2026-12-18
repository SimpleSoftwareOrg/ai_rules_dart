"""Which versions of a lock's `build_runner` and `analyzer` the runner knows."""

visibility(["//dart/..."])

# The versions `runner/shared_analysis.dart` is known to work with: it compiles
# with them, and these analyzers key what they store by content. A list and not a
# range, so a new version is not taken on trust. How to check and add one:
# docs/CHORES.md, "build_runner and analyzer Versions".
_SHARED_BUILD_RUNNER = ["2.16.1", "2.16.2", "2.17.1"]
_SHARED_ANALYZER = ["14.1.0", "14.3.0", "14.4.0", "14.5.0", "14.6.0", "14.7.0"]

def parse_build_runner_version(version):
    """Parses `version` as `(major, minor, patch, release_flag)`.

    A pre-release (`-dev.1`, `-rc.1`) gets `release_flag = 0` so it sorts below
    its release (`release_flag = 1`). Build metadata (`+...`) is ignored.

    Args:
      version: A semver version string, e.g. `"2.15.1"` or `"2.16.1-dev.1"`.

    Returns:
      A 4-tuple `(major, minor, patch, release_flag)`, or `None` if `version`
      does not start with three dot-separated decimal integers.
    """
    core = version.split("+")[0]
    pre = "-" in core
    core = core.split("-")[0]
    parts = core.split(".")
    nums = []
    for part in parts[:3]:
        if not part.isdigit():
            return None
        nums.append(int(part))
    if len(nums) != 3:
        return None
    return (nums[0], nums[1], nums[2], 0 if pre else 1)

def compat_for_build_runner(build_runner):
    """Which runner compat shim key fits the locked `build_runner` version.

    Args:
      build_runner: The locked `build_runner` version string.

    Returns:
      `"compat_2_15_1"` for `2.15.1`–`2.15.2`, `"compat_2_15_3"` for
      `2.15.3`–`2.16.0`, or `"compat"` for `2.16.1` and later.
    """
    parsed = parse_build_runner_version(build_runner)
    if parsed == None or parsed >= (2, 16, 1, 1):
        return "compat"
    if parsed >= (2, 15, 3, 1):
        return "compat_2_15_3"
    return "compat_2_15_1"

def shares_analysis(build_runner, analyzer):
    """Whether the targets a worker builds may share what the analyzer computed.

    Args:
      build_runner: The locked `build_runner` version.
      analyzer: The locked `analyzer` version.

    Returns:
      True for versions known to work. The targets of any other lock analyze
      their packages each for itself, with the same output.
    """
    return build_runner in _SHARED_BUILD_RUNNER and analyzer in _SHARED_ANALYZER
