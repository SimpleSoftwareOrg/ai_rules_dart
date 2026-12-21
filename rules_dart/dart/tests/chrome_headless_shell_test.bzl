"""Unit tests for the pinned chrome-headless-shell repository."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(
    "//dart/private:chrome_headless_shell_repo.bzl",
    "CHROME_HEADLESS_SHELL_SHA256",
    "CHROME_HEADLESS_SHELL_SHA256S",
    "CHROME_HEADLESS_SHELL_VERSION",
    "CHROME_RUNTIME_DEB_PACKAGES",
    "chrome_headless_shell_host_error",
    "chrome_headless_shell_platform",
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
    asserts.equals(env, ["linux64", "mac-arm64", "mac-x64"], sorted(CHROME_HEADLESS_SHELL_SHA256S.keys()))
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

    asserts.equals(env, "linux64", chrome_headless_shell_platform("linux", "amd64"))
    asserts.equals(env, "linux64", chrome_headless_shell_platform("linux", "x86_64"))
    asserts.equals(env, "mac-arm64", chrome_headless_shell_platform("mac os x", "aarch64"))
    asserts.equals(env, "mac-arm64", chrome_headless_shell_platform("mac os x", "arm64"))
    asserts.equals(env, "mac-x64", chrome_headless_shell_platform("mac os x", "x86_64"))
    asserts.equals(env, "mac-x64", chrome_headless_shell_platform("mac os x", "amd64"))

    mac = validate_chrome_headless_shell_downloads(
        CHROME_HEADLESS_SHELL_VERSION,
        CHROME_HEADLESS_SHELL_SHA256S["mac-arm64"],
        platform = "mac-arm64",
    )
    asserts.true(env, mac.browser_url.endswith("/mac-arm64/chrome-headless-shell-mac-arm64.zip"))
    asserts.equals(env, "chrome-headless-shell-mac-arm64", mac.strip_prefix)
    asserts.equals(env, [], mac.runtime_debs)
    return unittest.end(env)

def _unsupported_hosts_message_test_impl(ctx):
    env = unittest.begin(ctx)
    for os_name, os_arch in [
        ("linux", "aarch64"),
        ("linux", "arm64"),
        ("windows", "amd64"),
        ("windows", "x86_64"),
        ("freebsd", "amd64"),
    ]:
        err = chrome_headless_shell_host_error(os_name, os_arch)
        asserts.true(env, err != None, "expected an error for %s/%s" % (os_name, os_arch))
        for part in [
            "%s/%s" % (os_name, os_arch),
            "linux64",
            "mac-arm64",
            "mac-x64",
            "supported hosts",
        ]:
            asserts.true(env, part in err, "%r missing from %r" % (part, err))

    for os_name, os_arch in [
        ("linux", "amd64"),
        ("linux", "x86_64"),
        ("mac os x", "aarch64"),
        ("mac os x", "arm64"),
        ("mac os x", "x86_64"),
        ("mac os x", "amd64"),
    ]:
        asserts.equals(env, None, chrome_headless_shell_host_error(os_name, os_arch))
    return unittest.end(env)

_pins_and_platforms_test = unittest.make(_pins_and_platforms_test_impl)
_unsupported_hosts_message_test = unittest.make(_unsupported_hosts_message_test_impl)

def chrome_headless_shell_test_suite(name):
    small_unittest_suite(
        name,
        _pins_and_platforms_test,
        _unsupported_hosts_message_test,
    )
