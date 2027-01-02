"""Unit tests for the pinned chrome-headless-shell repository."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load(
    "//dart/private:chrome_headless_shell_repo.bzl",
    "CHROME_HEADLESS_SHELL_COMPATIBLE",
    "CHROME_HEADLESS_SHELL_SHA256",
    "CHROME_HEADLESS_SHELL_SHA256S",
    "CHROME_HEADLESS_SHELL_VERSION",
    "CHROME_RUNTIME_DEB_PACKAGES",
    "CHROME_RUNTIME_DEB_PACKAGES_ARM64",
    "chrome_headless_shell_select",
    "chrome_headless_shell_url",
    "validate_chrome_headless_shell_downloads",
)
load(":small_suite.bzl", "small_unittest_suite")

visibility(["//dart/..."])

def _pins_and_platforms_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "155.0.8059.84", CHROME_HEADLESS_SHELL_VERSION)
    asserts.equals(
        env,
        "a5d71b91aa996fef00517cd212b2dfb816b43055edefbe727e6fd562d4ae1f9c",
        CHROME_HEADLESS_SHELL_SHA256,
    )
    asserts.equals(env, ["linux-arm64", "linux64", "mac-arm64", "mac-x64"], sorted(CHROME_HEADLESS_SHELL_SHA256S.keys()))
    asserts.equals(env, CHROME_HEADLESS_SHELL_SHA256, CHROME_HEADLESS_SHELL_SHA256S["linux64"])
    asserts.true(env, CHROME_HEADLESS_SHELL_VERSION in chrome_headless_shell_url(CHROME_HEADLESS_SHELL_VERSION))
    asserts.true(env, len(CHROME_RUNTIME_DEB_PACKAGES) >= 40)

    validated = validate_chrome_headless_shell_downloads(
        CHROME_HEADLESS_SHELL_VERSION,
        CHROME_HEADLESS_SHELL_SHA256,
    )
    asserts.equals(env, CHROME_HEADLESS_SHELL_SHA256, validated.browser_sha256)
    asserts.equals(env, len(CHROME_RUNTIME_DEB_PACKAGES), len(validated.runtime_debs))
    asserts.equals(env, "chrome-headless-shell-linux64", validated.strip_prefix)
    for entry in validated.runtime_debs:
        asserts.equals(env, 64, len(entry.sha256))

    arm = validate_chrome_headless_shell_downloads(
        CHROME_HEADLESS_SHELL_VERSION,
        CHROME_HEADLESS_SHELL_SHA256S["linux-arm64"],
        platform = "linux-arm64",
    )
    asserts.true(env, arm.browser_url.endswith("/linux-arm64/chrome-headless-shell-linux-arm64.zip"))
    asserts.equals(env, [p[0] for p in CHROME_RUNTIME_DEB_PACKAGES], [p[0] for p in CHROME_RUNTIME_DEB_PACKAGES_ARM64])
    asserts.equals(env, len(CHROME_RUNTIME_DEB_PACKAGES_ARM64), len(arm.runtime_debs))
    for entry in arm.runtime_debs:
        asserts.true(env, entry.url.endswith("_arm64.deb"), entry.url)

    mac = validate_chrome_headless_shell_downloads(
        CHROME_HEADLESS_SHELL_VERSION,
        CHROME_HEADLESS_SHELL_SHA256S["mac-arm64"],
        platform = "mac-arm64",
    )
    asserts.true(env, mac.browser_url.endswith("/mac-arm64/chrome-headless-shell-mac-arm64.zip"))
    asserts.equals(env, "chrome-headless-shell-mac-arm64", mac.strip_prefix)
    asserts.equals(env, [], mac.runtime_debs)
    return unittest.end(env)

_SelectedRepoInfo = provider(
    doc = "The repository `chrome_headless_shell_select` picked.",
    fields = ["repo"],
)

# A string, not a label, so that no browser is fetched.
_selected_repo_probe = rule(
    implementation = lambda ctx: [_SelectedRepoInfo(repo = ctx.attr.repo)],
    attrs = {"repo": attr.string()},
)

def _selected_repo_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(env, ctx.attr.expected, analysistest.target_under_test(env)[_SelectedRepoInfo].repo)
    return analysistest.end(env)

_ConstraintsInfo = provider(
    doc = "What `CHROME_HEADLESS_SHELL_COMPATIBLE` resolved to.",
    fields = ["names"],
)

# The constraints as plain dependencies: a target that is itself skipped takes
# its analysis test with it.
_constraints_probe = rule(
    implementation = lambda ctx: [_ConstraintsInfo(names = [c.label.name for c in ctx.attr.constraints])],
    attrs = {"constraints": attr.label_list()},
)

def _constraints_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(env, ctx.attr.expected, analysistest.target_under_test(env)[_ConstraintsInfo].names)
    return analysistest.end(env)

def _platform(os, cpu):
    return {"//command_line_option:platforms": [str(Label("//dart/tests:chrome_platform_%s_%s" % (os, cpu)))]}

_linux_x86_64_test = analysistest.make(_selected_repo_test_impl, attrs = {"expected": attr.string()}, config_settings = _platform("linux", "x86_64"))
_macos_arm64_test = analysistest.make(_selected_repo_test_impl, attrs = {"expected": attr.string()}, config_settings = _platform("macos", "arm64"))
_macos_x86_64_test = analysistest.make(_selected_repo_test_impl, attrs = {"expected": attr.string()}, config_settings = _platform("macos", "x86_64"))
_linux_arm64_test = analysistest.make(_selected_repo_test_impl, attrs = {"expected": attr.string()}, config_settings = _platform("linux", "arm64"))
_unsupported_constraints_test = analysistest.make(_constraints_test_impl, attrs = {"expected": attr.string_list()}, config_settings = _platform("windows", "x86_64"))
_supported_constraints_test = analysistest.make(_constraints_test_impl, attrs = {"expected": attr.string_list()}, config_settings = _platform("linux", "x86_64"))

_pins_and_platforms_test = unittest.make(_pins_and_platforms_test_impl)

def chrome_headless_shell_test_suite(name):
    """Unit tests of the pins, and analysis tests of the platform `select`.

    Args:
        name: The test suite name.
    """
    small_unittest_suite(name + "_pins", _pins_and_platforms_test)

    for os, cpu in (("linux", "x86_64"), ("linux", "arm64"), ("macos", "arm64"), ("macos", "x86_64"), ("windows", "x86_64")):
        native.platform(
            name = "chrome_platform_%s_%s" % (os, cpu),
            constraint_values = ["@platforms//os:" + os, "@platforms//cpu:" + cpu],
        )
    _selected_repo_probe(
        name = "_%s_probe" % name,
        repo = chrome_headless_shell_select("%s"),
        tags = ["manual"],
    )
    tests = []
    for test, platform, expected in (
        (_linux_x86_64_test, "linux_x86_64", "dart_chrome_headless_shell_linux64"),
        (_linux_arm64_test, "linux_arm64", "dart_chrome_headless_shell_linux_arm64"),
        (_macos_arm64_test, "macos_arm64", "dart_chrome_headless_shell_mac_arm64"),
        (_macos_x86_64_test, "macos_x86_64", "dart_chrome_headless_shell_mac_x64"),
    ):
        test(name = "%s_%s" % (name, platform), size = "small", target_under_test = ":_%s_probe" % name, expected = expected)
        tests.append(":%s_%s" % (name, platform))
    _constraints_probe(
        name = "_%s_constraints" % name,
        constraints = CHROME_HEADLESS_SHELL_COMPATIBLE,
        tags = ["manual"],
    )
    _unsupported_constraints_test(
        name = name + "_unsupported",
        size = "small",
        target_under_test = ":_%s_constraints" % name,
        expected = ["chrome_headless_shell_requires_linux_or_macos"],
    )
    _supported_constraints_test(
        name = name + "_supported",
        size = "small",
        target_under_test = ":_%s_constraints" % name,
        expected = [],
    )

    native.test_suite(
        name = name,
        tests = tests + [":%s_%s" % (name, test) for test in ("pins", "unsupported", "supported")],
    )
