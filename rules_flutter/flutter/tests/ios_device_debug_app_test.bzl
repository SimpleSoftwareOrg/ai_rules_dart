"""Tests for `flutter_ios_device_debug_app`: its output, its tag, and that nothing ships it.

What it builds is a debug app for a real iPhone. It closes at once when it starts from the home screen, so each command
that ships an app must refuse it: `flutter_symbols_upload` and `flutter_ios_store_check_test` with a sentence of ours when
they run, `xcarchive` and `flutter_dist` with Bazel's own error, as it is no app bundle to them.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@rules_apple//apple:xcarchive.bzl", "xcarchive")
load("//flutter:defs.bzl", "flutter_dist")
load("//flutter:ios.bzl", "flutter_ios_device_debug_app", "flutter_ios_simulator_build", "flutter_ios_simulator_debug_app", "flutter_ios_store_check_test", "flutter_symbols_upload")

visibility(["//flutter/tests/..."])

def _fake_app_impl(ctx):
    outs = []
    for name in ctx.attr.outs:
        if name.endswith(".app"):
            out = ctx.actions.declare_directory(name)
            ctx.actions.run_shell(outputs = [out], command = "touch \"$1/Info.plist\"", arguments = [out.path], toolchain = None)
        else:
            out = ctx.actions.declare_file(name)
            ctx.actions.write(out, "")
        outs.append(out)
    return [DefaultInfo(files = depset(outs))]

_fake_app = rule(implementation = _fake_app_impl, attrs = {"outs": attr.string_list()})

def _output_test_impl(ctx):
    env = analysistest.begin(ctx)
    files = analysistest.target_under_test(env)[DefaultInfo].files.to_list()
    asserts.equals(env, [ctx.attr.output], [f.basename for f in files])
    asserts.equals(env, ctx.attr.actions, [a.mnemonic for a in analysistest.target_actions(env)])
    return analysistest.end(env)

_output_test = analysistest.make(_output_test_impl, attrs = {"actions": attr.string_list(), "output": attr.string()})

def _refusal_test_impl(ctx):
    env = analysistest.begin(ctx)
    written = [a.content for a in analysistest.target_actions(env) if a.mnemonic == "FileWrite"]
    asserts.equals(env, [ctx.attr.refusal], [json.decode(text)["refusal"] for text in written])
    return analysistest.end(env)

_refusal_test = analysistest.make(_refusal_test_impl, attrs = {"refusal": attr.string()})

def _fails_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.message)
    return analysistest.end(env)

_fails_test = analysistest.make(_fails_test_impl, expect_failure = True, attrs = {"message": attr.string()})

def _tags_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, ["manual"], ctx.attr.default_tags, "`bazel build //...` must not need a provisioning profile")
    asserts.equals(env, ["mine"], ctx.attr.own_tags)
    return unittest.end(env)

_tags_test = unittest.make(_tags_test_impl, attrs = {"default_tags": attr.string_list(), "own_tags": attr.string_list()})

def ios_device_debug_app_test_suite(name):
    """Creates the tests.

    Args:
        name: Name of the test suite.
    """
    apps = {"ipa": ["Some App.ipa"], "bundle": ["Some App.app"], "nothing": ["app.txt"], "two": ["a.ipa", "b.ipa"]}
    for app, outs in apps.items():
        _fake_app(name = "%s_%s_app" % (name, app), outs = ["%s_%s/%s" % (name, app, out) for out in outs], tags = ["manual"])
        flutter_ios_device_debug_app(name = "%s_%s" % (name, app), app = ":%s_%s_app" % (name, app))

    phone = ":%s_ipa" % name
    _output_test(name = name + "_ipa_test", actions = ["Symlink"], output = name + "_ipa.debug_ios_app.zip", target_under_test = phone)
    _output_test(name = name + "_bundle_test", output = "Some App.app", target_under_test = ":%s_bundle" % name)
    for app, builds in [("nothing", '["app.txt"]'), ("two", '["a.ipa", "b.ipa"]')]:
        _fails_test(
            name = "%s_%s_test" % (name, app),
            message = "//flutter/tests:{0}_{1}: `app` //flutter/tests:{0}_{1}_app must build one .ipa or .app, and builds {2}".format(name, app, builds),
            target_under_test = ":%s_%s" % (name, app),
        )
    tests = ["ipa", "bundle", "nothing", "two", "tags", "simulator"]

    # Its own transition is the inner one, so the app stays one for the simulator whatever is around it.
    flutter_ios_simulator_debug_app(name = name + "_simulator_app", app = ":%s_ipa_app" % name, tags = ["manual"])
    flutter_ios_device_debug_app(name = name + "_simulator", app = ":%s_simulator_app" % name)
    _fails_test(
        name = name + "_simulator_test",
        message = ("//flutter/tests:{0}_simulator: `app` //flutter/tests:{0}_simulator_app is an app for the simulator. " +
                   "Name the `flutter_ios_app` or `ios_application` that it builds.").format(name),
        target_under_test = ":%s_simulator" % name,
    )

    flutter_ios_device_debug_app(name = name + "_tagged", app = ":%s_ipa_app" % name, tags = ["mine"], testonly = True)
    _tags_test(
        name = name + "_tags_test",
        default_tags = native.existing_rule(phone[1:])["tags"],
        own_tags = native.existing_rule(name + "_tagged")["tags"],
    )

    # Targets in between do not hide the app, also not one whose `.app` has the name of a real one.
    native.filegroup(name = name + "_hidden", srcs = [phone], tags = ["manual"])
    native.filegroup(name = name + "_bundle_hidden_once", srcs = [":%s_bundle" % name], tags = ["manual"])
    native.filegroup(name = name + "_bundle_hidden", srcs = [":%s_bundle_hidden_once" % name], tags = ["manual"])
    flutter_ios_simulator_build(name = name + "_bundle_in_sim_build", targets = [":%s_bundle" % name], tags = ["manual"])
    named = ("//flutter/tests:{0}_ipa is always a debug build, for flutter_dev. Name its app, //flutter/tests:{0}_ipa_app, " +
             "and run this with `-c opt --ios_multi_cpus=arm64`.").format(name)

    # Copied to a folder, it is a file like any other, and its name still tells.
    native.genrule(
        name = name + "_file",
        outs = ["copied/%s_ipa.debug_ios_app.zip" % name],
        cmd = "touch $@",
        tags = ["manual"],
    )
    unnamed = ("{0}_ipa.debug_ios_app.zip is always a debug build, for flutter_dev. Name its app and run this with " +
               "`-c opt --ios_multi_cpus=arm64`.").format(name)
    flutter_symbols_upload(name = name + "_upload", app = phone, service = "sentry", tags = ["manual"], tool = "//flutter/private/tools:symbols_upload")
    flutter_ios_store_check_test(name = name + "_store", app = phone, tags = ["manual"])
    flutter_ios_store_check_test(name = name + "_store_bundle", app = ":%s_bundle" % name, tags = ["manual"])
    flutter_ios_store_check_test(name = name + "_store_hidden", app = ":%s_hidden" % name, tags = ["manual"])
    flutter_ios_store_check_test(name = name + "_store_bundle_hidden", app = ":%s_bundle_hidden" % name, tags = ["manual"])
    flutter_ios_store_check_test(name = name + "_store_bundle_targets", app = ":%s_bundle_in_sim_build" % name, tags = ["manual"])
    flutter_ios_store_check_test(name = name + "_store_file", app = ":%s_file" % name, tags = ["manual"])
    flutter_ios_store_check_test(name = name + "_store_own", app = ":%s_ipa_app" % name, tags = ["manual"])
    for subject, refusal in {
        "store": named,
        "store_bundle": named.replace("_ipa", "_bundle"),
        "store_bundle_hidden": named.replace("_ipa", "_bundle"),
        "store_bundle_targets": named.replace("_ipa", "_bundle"),
        "store_file": unnamed,
        "store_hidden": named,
        "store_own": "",
        "upload": named,
    }.items():
        _refusal_test(name = "%s_%s_test" % (name, subject), refusal = refusal, target_under_test = ":%s_%s" % (name, subject))
        tests.append(subject)

    xcarchive(name = name + "_archive", bundle = phone, tags = ["manual"])

    # Under the key `ios` a host other than a Mac skips it.
    flutter_dist(name = name + "_dist", outputs = {"any": phone}, tags = ["manual"])
    for subject in ["archive", "dist"]:
        _fails_test(name = "%s_%s_test" % (name, subject), message = "does not have mandatory providers", target_under_test = ":%s_%s" % (name, subject))
        tests.append(subject)

    native.test_suite(name = name, tests = [":%s_%s_test" % (name, test) for test in tests])
