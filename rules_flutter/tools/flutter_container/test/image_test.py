"""Tests of the image, on any Linux or macOS with a container engine for arm64: nothing of Apple is needed.

Run: python3 -I rules_flutter/tools/flutter_container/test/image_test.py IMAGE ANDROID_SDK

Without Xcode an app cannot be built to its end. So a folder with its version files stands in for it, and the build must
fail at one thing only: compilers that miss Apple's headers and Swift library. Every other step has to pass.
"""
import os
import plistlib
import re
import subprocess
import sys
import tempfile

TEST = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(TEST, "../../../.."))
sys.path.insert(0, TEST)
import mac_tool_test  # noqa: E402

COMPILE = re.compile(r"(ObjcCompile|CppCompile|SwiftCompile) command \(from (objc|cc|swift)_library")
MISSING = re.compile(
    r"^ERROR|'[\w/+]+\.h' file not found|could not build module|unable to load standard library|emit-module command failed")


def container(image, project, *command, xcode=None, sdk=None):
    mounts = (["-v", xcode + ":/opt/Xcode.app:ro"] if xcode else []) + (["-v", sdk + ":/opt/android-sdk:ro"] if sdk else [])
    return subprocess.run(
        ["docker", "run", "--rm", "--init", "--platform=linux/arm64", "--user=%d:%d" % (os.getuid(), os.getgid()), "--cap-drop=ALL",
         "--security-opt=no-new-privileges", "-v", REPO + ":" + REPO, "-v", "flutter-container-test-cache:/cache", *mounts,
         "-e", "FLUTTER_CONTAINER_PROJECT=" + project, "-w", project, image, *command],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)


def check(name, good, text):
    if not good:
        print(text[-6000:])
        sys.exit("image_test: FAILED: " + name)
    print("image_test: ok: " + name, flush=True)


def app(image, xcode, system, folder, *labels, sdk=None):
    """An app gets as far as Apple's files allow, with the toolchains, storyboards and tools of the image."""
    project = os.path.join(REPO, folder)
    script = 'container setup --test && exec bazel build --config=%s_container --keep_going "$@"' % system
    done = container(image, project, "bash", "-c", script, "-", *labels, xcode=xcode, sdk=sdk)
    failed = re.findall(r"^ERROR: .*failed: .*$", done.stdout, re.M)
    others = [line for line in failed if not COMPILE.search(line)]
    errors = [line for line in done.stdout.split("\n") if re.search(r"(^|[^A-Za-z])error: |mac_tool: ", line) and not MISSING.search(line)]
    check("%s %s stops only at Apple's missing files (%d compiles)" % (folder, " ".join(labels), len(failed)),
          done.returncode == 1 and failed and not others and not errors, "\n".join(others + errors) + done.stdout)


def built(image, sdk, folder, label, *expected):
    """An app that needs nothing of Apple is built to its end and put where the Mac finds it."""
    project = os.path.join(REPO, folder)
    done = container(image, project, "bash", "-c", 'container setup && container build "$1" && container app', "-", label, sdk=sdk)
    check("%s %s" % (folder, label), done.returncode == 0 and all(e in done.stdout for e in expected), done.stdout)
    name = label.split(":")[-1]
    return os.path.join(project, "build/flutter_container", name)


def main():
    image, sdk = sys.argv[1:]
    done = container(image, TEST, "python3", "-B", "mac_tool_test.py")
    check("the stand-ins for the commands of macOS", done.returncode == 0, done.stdout)
    done = container(image, TEST, "python3", "-B", "container_test.py")
    check("`container build` with any name of a target", done.returncode == 0, done.stdout)
    done = container(image, TEST, "container", "setup", "--test")
    check("a container without Xcode and Android SDK starts", done.returncode == 0, done.stdout)
    example = os.path.join(REPO, "examples/flutter_app")
    done = container(image, example, "container", "build", "//:app_ios")
    check("an iOS app without Xcode says so", done.returncode == 1 and "no Xcode" in done.stdout, done.stdout)
    done = container(image, example, "container", "build", "//:app_android")
    check("an Android app without the SDK says so", done.returncode == 1 and "no Android SDK" in done.stdout, done.stdout)
    site = built(image, sdk, "examples/flutter_app", "//:app_web", "web\napp_web\n")
    check("the web app is complete", os.path.isfile(site + "/index.html") and os.path.isfile(site + "/flutter_bootstrap.js"), str(os.listdir(site)))
    apks = built(image, sdk, "rules_flutter/e2e/hello_world", "//:hello_world_android", "android\nhello_world_android\ncom.")
    check("the Android app has its APKs", any(f.endswith("_base.apk") for f in os.listdir(apks)), str(os.listdir(apks)))
    done = container(image, TEST, "sh", "-c", "find / -xdev ( -name '*.sdk' -o -name '*.tbd' -o -name 'Xcode*.app' ) 2>/dev/null".replace("(", "\\(").replace(")", "\\)"))
    check("no Apple SDK in the image", not done.stdout.strip(), done.stdout)
    # Below the repository, which a container engine on a Mac can surely mount.
    with tempfile.TemporaryDirectory(dir=TEST) as xcode:
        for path, content in mac_tool_test.XCODE.items():
            path = os.path.join(xcode, "Contents", path)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "wb") as f:
                plistlib.dump(content, f)
        # These rules, and a project of a user with their last release.
        app(image, xcode, "ios", "rules_flutter/e2e/ios_pods", "//container:plain", "//container:pods")
        app(image, xcode, "ios", "examples/flutter_app", "//:app_ios")
        # This project has rules that want the NDK for every app.
        app(image, xcode, "macos", "rules_flutter/e2e/hello_world", "//:hello_world_macos", sdk=sdk)
        # Rules that do not know this Linux would refuse the iOS app too, if they saw the Android SDK.
        done = container(image, example, "bash", "-c", "container setup --test && container build //:app_android", xcode=xcode, sdk=sdk)
        check("an Android app with older rules says so", done.returncode == 1 and "or later here" in done.stdout, done.stdout)
    done = container(image, example, "bazel", "test", "//...")
    check("the tests of examples/flutter_app", done.returncode == 0, done.stdout)
    done = container(image, os.path.join(REPO, "rules_flutter/e2e/integration_web"), "bazel", "test", "//:app_test")
    check("an integration test in headless Chrome", done.returncode == 0, done.stdout)


if __name__ == "__main__":
    main()
