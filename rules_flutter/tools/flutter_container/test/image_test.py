"""Tests of the image, on any Linux or macOS with a container engine for arm64: nothing of Apple is needed.

Run: python3 -I rules_flutter/tools/flutter_container/test/image_test.py IMAGE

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


def container(image, project, *command, xcode=None):
    xcode_mount = ["-v", xcode + ":/opt/Xcode.app:ro"] if xcode else []
    return subprocess.run(
        ["docker", "run", "--rm", "--init", "--platform=linux/arm64", "--user=%d:%d" % (os.getuid(), os.getgid()), "--cap-drop=ALL",
         "--security-opt=no-new-privileges", "-v", REPO + ":" + REPO, "-v", "flutter-container-test-cache:/cache", *xcode_mount,
         "-e", "FLUTTER_CONTAINER_PROJECT=" + project, "-w", project, image, *command],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)


def check(name, good, text):
    if not good:
        print(text[-6000:])
        sys.exit("image_test: FAILED: " + name)
    print("image_test: ok: " + name, flush=True)


def app(image, xcode, folder, *labels):
    """An app gets as far as Apple's files allow, with the toolchains, storyboards and tools of the image."""
    project = os.path.join(REPO, folder)
    script = 'container setup --test && exec bazel build --config=ios_container --keep_going "$@"'
    done = container(image, project, "bash", "-c", script, "-", *labels, xcode=xcode)
    failed = re.findall(r"^ERROR: .*failed: .*$", done.stdout, re.M)
    others = [line for line in failed if not COMPILE.search(line)]
    errors = [line for line in done.stdout.split("\n") if re.search(r"(^|[^A-Za-z])error: |mac_tool: ", line) and not MISSING.search(line)]
    check("%s %s stops only at Apple's missing files (%d compiles)" % (folder, " ".join(labels), len(failed)),
          done.returncode == 1 and failed and not others and not errors, "\n".join(others + errors) + done.stdout)


def main():
    image = sys.argv[1]
    done = container(image, TEST, "python3", "-B", "mac_tool_test.py")
    check("the stand-ins for the commands of macOS", done.returncode == 0, done.stdout)
    done = container(image, TEST, "container", "setup", "--test")
    check("a container without Xcode says so", done.returncode == 1 and "no Xcode" in done.stdout, done.stdout)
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
        app(image, xcode, "rules_flutter/e2e/ios_pods", "//container:plain", "//container:pods")
        app(image, xcode, "examples/flutter_app", "//:app_ios")
    done = container(image, os.path.join(REPO, "examples/flutter_app"), "bazel", "test", "//...")
    check("the tests of examples/flutter_app", done.returncode == 0, done.stdout)


if __name__ == "__main__":
    main()
