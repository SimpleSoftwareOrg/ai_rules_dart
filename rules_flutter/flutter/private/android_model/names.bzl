"""Names derived from keys of the Android model."""

load("//flutter/private:sdk_lines.bzl", "FLUTTER_SDK_LINES")

# The schema of the pin file these rules read (written by tools/model.init.gradle).
SCHEMA = 4

def _numbers(version):
    out = []
    for part in version.split("-")[0].split("."):
        out.append(int(part) if part.isdigit() else 0)
    return out

def _tested_ranges():
    by_major = {}
    for line in FLUTTER_SDK_LINES.values():
        for version in line.android_gradle_plugin:
            major = _numbers(version)[0]
            by_major[major] = sorted(by_major.get(major, []) + [version], key = _numbers)
    return [(by_major[m][0], by_major[m][-1]) for m in sorted(by_major.keys())]

# The Android Gradle plugin versions the build tools are built and tested with (e2e workspaces), as
# one range per major version, oldest first: from the oldest to the newest version of that major that
# the supported Flutter lines name (`android_gradle_plugin` in `sdk_lines.bzl`: the oldest an e2e app
# of the line uses, and the version its `flutter create` template names). Per major, so that plugin 8
# is tested only where an e2e app is (8.11.1), not up to the first 9. The tools are compiled against
# the libraries of the AGP the pin names: R8, D8, L8 and trace references through the API R8
# publishes, which holds from one version to the next; the resource compiler, the manifest merger, the
# R class writer and the baseline profile compiler through AGP's own classes, which need not.
AGP_TESTED = _tested_ranges()

def agp_at_least(version, major, minor = 0):
    """Whether an Android Gradle plugin version is at or above `major.minor`.

    Args:
      version: the version a pin records (`tools.agp`), for example `9.3.1` or `9.4.0-alpha02`.
      major: minimum major version.
      minor: minimum minor version.

    Returns:
      True when `version` is numerically at or above `(major, minor)`.
    """
    return _numbers(version) >= [major, minor]

def agp_tested(version):
    """Whether an Android Gradle plugin version is within a range the tools are tested with.

    Args:
      version: the version a pin records (`tools.agp`), for example `9.3.1` or `9.4.0-alpha02`.

    Returns:
      True when it is at or above the first and at or below the last of one range of `AGP_TESTED`.
    """
    v = _numbers(version)
    return len([r for r in AGP_TESTED if _numbers(r[0]) <= v and v <= _numbers(r[1])]) > 0

def agp_tested_text():
    """`AGP_TESTED` for a message, for example `8.11.1 and 9.0.1 to 9.3.1`."""
    return " and ".join([lo if lo == hi else "%s to %s" % (lo, hi) for lo, hi in AGP_TESTED])

def _san(s):
    out = []
    for c in s.elems():
        out.append(c if (c.isalnum() and c < "{") or c in "_.-" else "_")
    return "".join(out)

def artifact_repo(path):
    """Repository name of a Maven artifact, from its repository-relative path."""
    return "am_" + _san(path.rsplit(".", 1)[0])

def artifact_target(path):
    """Target name stem of a Maven artifact in the hub."""
    return "m_" + _san(path.rsplit(".", 1)[0])

def project_target(project_path, variant):
    """Target name stem of one variant of a Gradle project."""
    return "p_" + _san(project_path.lstrip(":")).replace(".", "_").replace("-", "_") + "__" + _san(variant)
