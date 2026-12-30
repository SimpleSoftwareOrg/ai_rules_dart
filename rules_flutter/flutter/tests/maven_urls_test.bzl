"""Unit tests for the addresses a Maven artifact of the Android pin is fetched from."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private/android_model:maven.bzl", "maven_urls", "unavailable", "workspace_urls")
load("//flutter/private/android_model:netrc.bzl", "login_urls", "netrc_auth_with_note", "netrc_logins")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_CENTRAL = "https://repo.maven.apache.org/maven2/"
_MIRROR = "https://maven-central.storage-download.googleapis.com/maven2/"
_JAR = "org/jspecify/jspecify/1.0.0/jspecify-1.0.0.jar"

def _central_then_mirror_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, [_CENTRAL + _JAR, _MIRROR + _JAR], maven_urls([_CENTRAL + _JAR]))
    asserts.equals(
        env,
        ["https://repo1.maven.org/maven2/" + _JAR, _MIRROR + _JAR],
        maven_urls(["https://repo1.maven.org/maven2/" + _JAR]),
    )
    return unittest.end(env)

def _other_repositories_are_kept_test_impl(ctx):
    env = unittest.begin(ctx)
    google = "https://dl.google.com/dl/android/maven2/androidx/core/core/1.13.1/core-1.13.1.aar"
    engine = "https://storage.googleapis.com/download.flutter.io/io/flutter/flutter_embedding_debug/1.0.0/a.jar"
    plugin = "https://example.com/m2/" + _JAR
    asserts.equals(env, [google, engine, plugin], maven_urls([google, engine, plugin]))
    asserts.equals(env, [], maven_urls([]))
    return unittest.end(env)

def _each_name_of_a_file_has_its_mirror_beside_it_test_impl(ctx):
    # A refusal of the first name by Central must not make every other name wait for it: Bazel goes
    # down the list in order, so each Central address is followed by its mirror.
    env = unittest.begin(ctx)
    other = "org/jspecify/jspecify/1.0.0/jspecify.jar"
    asserts.equals(
        env,
        [_CENTRAL + _JAR, _MIRROR + _JAR, _CENTRAL + other, _MIRROR + other],
        maven_urls([_CENTRAL + _JAR, _CENTRAL + other]),
    )
    return unittest.end(env)

def _a_mirror_the_pin_already_names_is_not_repeated_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, [_MIRROR + _JAR], maven_urls([_MIRROR + _JAR]))
    asserts.equals(
        env,
        [_CENTRAL + _JAR, _MIRROR + _JAR],
        maven_urls([_CENTRAL + _JAR, _MIRROR + _JAR]),
    )
    return unittest.end(env)

def _the_error_names_the_artifact_the_addresses_and_what_to_do_test_impl(ctx):
    env = unittest.begin(ctx)
    message = unavailable(
        "org.jspecify:jspecify:1.0.0",
        "jspecify-1.0.0.jar",
        "a" * 64,
        [_CENTRAL + _JAR, _MIRROR + _JAR],
    )
    for expected in [
        "org.jspecify:jspecify:1.0.0",
        "jspecify-1.0.0.jar",
        "a" * 64,
        "  " + _CENTRAL + _JAR + "\n  " + _MIRROR + _JAR,
        "--downloader_config",
        "--distdir",
        "401, 403",
        "~/.netrc",
        "credential helper",
        "docs/android-model.md#private-repositories",
    ]:
        asserts.true(env, expected in message, "%s is not in the error:\n%s" % (expected, message))
    with_note = unavailable(
        "org.jspecify:jspecify:1.0.0",
        "jspecify-1.0.0.jar",
        "a" * 64,
        [_CENTRAL + _JAR],
        netrc_note = "/tmp/{bar}/x could not be read",
    )
    asserts.true(env, "/tmp/{bar}/x could not be read" in with_note, with_note)
    return unittest.end(env)

_t0_test = unittest.make(_central_then_mirror_test_impl)
_t1_test = unittest.make(_other_repositories_are_kept_test_impl)
_t2_test = unittest.make(_each_name_of_a_file_has_its_mirror_beside_it_test_impl)
_t3_test = unittest.make(_a_mirror_the_pin_already_names_is_not_repeated_test_impl)
_t4_test = unittest.make(_the_error_names_the_artifact_the_addresses_and_what_to_do_test_impl)

def _workspace_addresses_become_file_addresses_test_impl(ctx):
    env = unittest.begin(ctx)
    jar = "libs/repo/fixture/ok/1.0/ok-1.0.jar"
    asserts.equals(
        env,
        ["file:///home/u/ws/" + jar, _CENTRAL + _JAR],
        workspace_urls(["ws:" + jar, _CENTRAL + _JAR], "/home/u/ws"),
    )
    asserts.equals(env, ["file:///home/u/ws/" + jar], workspace_urls(["ws:" + jar], "/home/u/ws/"))
    asserts.equals(env, ["file:///C:/ws/" + jar], workspace_urls(["ws:" + jar], "C:\\ws"))
    asserts.equals(env, ["file:///src/a%20b/ws/50%25%23.jar"], workspace_urls(["ws:50%#.jar"], "/src/a b/ws"))
    asserts.equals(env, ["file:///tmp/x%3F%5B1%5D%22%7B%7D%3C%3E%5E%60%7C/a.jar"], workspace_urls(["ws:a.jar"], "/tmp/x?[1]\"{}<>^`|"))
    asserts.equals(env, ["file:///tmp/rdf_%C3%A4_ws/repo_%C3%A9/a.jar"], workspace_urls(["ws:repo_é/a.jar"], "/tmp/rdf_ä_ws"))
    asserts.equals(env, ["file:///tmp/%F0%9F%9A%80/a.jar"], workspace_urls(["ws:a.jar"], "/tmp/🚀"))
    asserts.equals(env, ["file:///other/m2/a.jar"], workspace_urls(["file:///other/m2/a.jar"], "/home/u/ws"))
    return unittest.end(env)

_t5_test = unittest.make(_workspace_addresses_become_file_addresses_test_impl)

def _logins_of_a_netrc_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, {}, netrc_logins(""))
    asserts.equals(
        env,
        {
            "a.example.com": {"login": "ann", "password": "one"},
            "b.example.com": {"login": "bob", "password": "two"},
            "c.example.com": {"password": "token"},
        },
        netrc_logins("""# password zero
machine a.example.com login ann password one
machine b.example.com
\tlogin bob
\tpassword two
macdef init
machine x.example.com login no password no

machine c.example.com password token
default login anonymous password everyone
"""),
    )

    # A comment behind the password (starting with # after whitespace) is ignored; a password
    # starting with # stays intact; an indented comment or `# see macdef` is skipped; a strange
    # extra token outside a value refuses that entry instead of guessing.
    asserts.equals(
        env,
        {"a.example.com": {"login": "ann", "password": "one"}},
        netrc_logins("machine a.example.com login ann password one # three"),
    )
    asserts.equals(
        env,
        {"a.example.com": {"login": "ann", "password": "#secret"}},
        netrc_logins("machine a.example.com login ann password #secret"),
    )
    asserts.equals(
        env,
        {
            "inline.example.com": {"login": "in-user"},
            "aftermac.example.com": {"login": "u", "password": "p"},
        },
        netrc_logins("""  # machine indented.example.com login ind-user password ind-secret
# see macdef
machine aftermac.example.com login u password p
machine inline.example.com login in-user # note password in-secret
"""),
    )
    asserts.equals(
        env,
        {},
        netrc_logins("machine a.example.com login ann password one two # three"),
    )
    asserts.equals(
        env,
        {"a.example.com": {"login": "ann", "password": "one"}},
        netrc_logins("machine A.Example.COM login ann password one"),
    )
    asserts.equals(env, {"a.example.com": {}}, netrc_logins("machine a.example.com login"))
    return unittest.end(env)

_t6_test = unittest.make(_logins_of_a_netrc_test_impl)

def _a_login_goes_over_https_only_test_impl(ctx):
    env = unittest.begin(ctx)
    allowed = [
        "https://m.example.com/a.jar",
        "https://M.Example.COM:8443/a.jar",
        "HTTPS://m.example.com/a.jar",
        "https://[::1]:8443/a.jar",
        "http://localhost:8081/a.jar",
        "http://127.0.0.1/a.jar",
    ]
    refused = [
        "http://m.example.com/a.jar",
        "http://localhost.example.com/a.jar",
        "http://127.0.0.1.example.com/a.jar",
        "http://localhost@m.example.com/a.jar",
        "http://localhost:x@evil.example.com/a.jar",
        "http://127.0.0.1:x@evil.example.com/a.jar",
        "https://m.example.com@evil.example.com/a.jar",
        "https://m.example.com\\evil.example.com/a.jar",
        "https://m.example.com:x@evil.example.com/a.jar",
        "https://user:pass@m.example.com/a.jar",
        "http://localhost\\@evil.example.com/a.jar",
        "https://m%2eexample.com/a.jar",
        "https://m.example.com:/a.jar",
        "https://m.example.com:abc/a.jar",
        "https://[fe80::1%25eth0]/a.jar",
        "https://[a1]/a.jar",
        "https://[::1]extra/a.jar",
        "https://[::1]:/a.jar",
        "https://[::1]:abc/a.jar",
        "http://[::1]:8081/a.jar",
        "file:///localhost/a.jar",
    ]
    asserts.equals(env, allowed, login_urls(allowed + refused))
    return unittest.end(env)

_t7_test = unittest.make(_a_login_goes_over_https_only_test_impl)

def _netrc_auth_public_unreadable_and_case_test_impl(ctx):
    env = unittest.begin(ctx)
    calls = []

    def make_rctx(exists = True, is_dir = False, readable = True, content = ""):
        return struct(
            os = struct(environ = {"NETRC": "/tmp/fake-netrc"}, name = "linux"),
            path = lambda p: calls.append(("path", p)) or struct(exists = exists, is_dir = is_dir),
            execute = lambda cmd: calls.append(("exec", cmd)) or struct(return_code = 0 if readable else 1),
            read = lambda p, watch = "": calls.append(("read", p, watch)) or content,
        )

    # Public repos and malformed URLs never touch .netrc.
    public_rctx = make_rctx(is_dir = True)
    for url in [
        _CENTRAL + _JAR,
        _MIRROR + _JAR,
        "https://dl.google.com/dl/android/maven2/a.aar",
        "https://storage.googleapis.com/download.flutter.io/a.jar",
        "http://localhost:x@evil.example.com/a.jar",
        "https://m.example.com:x@evil.example.com/a.jar",
        "file:///tmp/a.jar",
    ]:
        auth, note = netrc_auth_with_note(public_rctx, [url])
        asserts.equals(env, {}, auth, url)
        asserts.equals(env, "", note, url)
    asserts.equals(env, [], calls, "public and malformed URLs must not touch .netrc")

    # Directory and unreadable .netrc do not crash and report a note for private URLs.
    dir_auth, dir_note = netrc_auth_with_note(make_rctx(is_dir = True), ["https://private.example.com/a.jar"])
    asserts.equals(env, {}, dir_auth)
    asserts.true(env, "directory" in dir_note, dir_note)

    unr_auth, unr_note = netrc_auth_with_note(make_rctx(readable = False), ["https://private.example.com/a.jar"])
    asserts.equals(env, {}, unr_auth)
    asserts.true(env, "could not be read" in unr_note, unr_note)

    # Case-insensitive whole-host match (and watch = "no").
    calls.clear()
    url = "https://M.Example.COM:8443/a.jar"
    ok_auth, ok_note = netrc_auth_with_note(
        make_rctx(content = "machine m.example.com login ann password secret\n"),
        [url],
    )
    asserts.equals(env, "", ok_note)
    asserts.true(env, url in ok_auth, ok_auth)
    asserts.true(env, ("read", "/tmp/fake-netrc", "no") in calls, calls)
    return unittest.end(env)

_t8_test = unittest.make(_netrc_auth_public_unreadable_and_case_test_impl)

def maven_urls_test_suite(name):
    small_unittest_suite(name, _t0_test, _t1_test, _t2_test, _t3_test, _t4_test, _t5_test, _t6_test, _t7_test, _t8_test)
