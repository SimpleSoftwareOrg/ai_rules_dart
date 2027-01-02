#!/usr/bin/env python3
"""The container's own commands: `container setup` at its start, `container build LABEL [FLAGS...]`, and `container
storyboards`, which lists what the last builds left for the Mac to compile."""
import glob
import os
import plistlib
import re
import shutil
import subprocess
import sys
import zipfile

HOME = "/home/builder/flutter_container"
DEVELOPER = "/opt/Xcode.app/Contents/Developer"
SDK = DEVELOPER + "/Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk"

XCODE_BUILD = """load("@@apple_support+//xcode:xcode_config.bzl", "xcode_config")
load("@@apple_support+//xcode:xcode_version.bzl", "xcode_version")

xcode_version(
    name = "mounted",
    default_ios_sdk_version = "{sdk}",
    default_macos_sdk_version = "{sdk}",
    default_tvos_sdk_version = "{sdk}",
    default_visionos_sdk_version = "{sdk}",
    default_watchos_sdk_version = "{sdk}",
    version = "{xcode}",
)

xcode_config(
    name = "xcodes",
    default = ":mounted",
    versions = [":mounted"],
    visibility = ["//visibility:public"],
)
"""


def fail(message):
    sys.exit("flutter-container: " + message)


def plist(path):
    with open(path, "rb") as f:
        return plistlib.load(f)


def version(text):
    if not re.fullmatch(r"[0-9]+(\.[0-9]+)*", text):
        fail("%r is not a version" % text)
    return text


def on_apple_chip():
    with open("/proc/cpuinfo") as f:
        return re.search(r"^CPU implementer\s*:\s*0x61\s*$", f.read(), re.M) is not None


def setup(test=False):
    """Writes the Bazel repository that describes the mounted Xcode."""
    if not test and not on_apple_chip():
        fail("this is not an Apple chip: Apple allows Xcode on Apple computers only")
    try:
        xcode = plist("/opt/Xcode.app/Contents/version.plist")
        sdk = plist(SDK + "/System/Library/CoreServices/SystemVersion.plist")
    except OSError as e:
        fail("no Xcode with the iOS simulator's SDK at /opt/Xcode.app (%s). The container's virtual machine must see the "
             "folder of Xcode on the Mac: see \"Xcode is not found\" in the guide of flutter-container" % e)
    shutil.rmtree(HOME, ignore_errors=True)
    shutil.copytree("/opt/flutter_container/bazel", HOME)
    with open(HOME + "/REPO.bazel", "w"):
        pass
    os.mkdir(HOME + "/xcode")
    with open(HOME + "/xcode/BUILD.bazel", "w") as f:
        f.write(XCODE_BUILD.format(xcode=version(xcode["CFBundleShortVersionString"]), sdk=version(sdk["ProductVersion"])))
    # Another build of Xcode, and another image, have the same paths: their names make the steps run again.
    marks = {"XCODE_BUILD": xcode["ProductBuildVersion"] + "_" + sdk["ProductBuildVersion"]}
    with open("/opt/flutter_container/fingerprint") as f:
        marks["MAC_TOOLS"] = f.read().strip()
    with open(HOME + "/xcode.bazelrc", "w") as f:
        for name, text in marks.items():
            for flag in ("action_env", "host_action_env"):
                f.write("common:ios_container --%s=%s=%s\n" % (flag, name, re.sub(r"[^\w.]", "", text)))
        # Where mac_tool.py looks for the storyboards that the Mac compiled.
        f.write('common:ios_container "--action_env=FLUTTER_CONTAINER_PROJECT=%s"\n' % os.environ.get("FLUTTER_CONTAINER_PROJECT", os.getcwd()))
    return 0


def output(*command):
    done = subprocess.run(command, stdout=subprocess.PIPE, text=True)
    if done.returncode:
        sys.exit(done.returncode)
    return done.stdout.split("\n")


def build(args):
    """Builds one app and unpacks it to build/flutter_container in the project, where the Mac finds it."""
    code = subprocess.run(["bazel", "build", "--config=ios_container", *args]).returncode
    if code:
        return code
    files = output("bazel", "cquery", "--config=ios_container", "--ui_event_filters=-info", "--noshow_progress", "--output=files", *args)
    archives = [f for f in files if f.endswith((".ipa", ".zip"))]
    if len(archives) != 1:
        fail("%s builds %d app archives, and one is expected: name one iOS app" % (" ".join(args), len(archives)))
    root = output("bazel", "info", "--config=ios_container", "--ui_event_filters=-info", "--noshow_progress", "execution_root")[0]
    out = os.path.join(os.environ["FLUTTER_CONTAINER_PROJECT"], "build/flutter_container")
    new = out + "/new"
    shutil.rmtree(new, ignore_errors=True)
    os.makedirs(new)
    with zipfile.ZipFile(os.path.join(root, archives[0])) as z:
        for entry in z.infolist():
            path, mode = z.extract(entry, new), entry.external_attr >> 16
            if mode & 0o170000 == 0o120000:
                os.remove(path)
                os.symlink(z.read(entry).decode(), path)
            elif mode & 0o777:
                os.chmod(path, mode & 0o777 | 0o200)
    apps = glob.glob(new + "/**/*.app", recursive=True)
    if not apps:
        fail("%s holds no app" % archives[0])
    app = min(apps, key=len)  # the app itself, not a watch app or extension inside it
    final = os.path.join(out, os.path.basename(app))
    shutil.rmtree(final, ignore_errors=True)
    os.rename(app, final)
    shutil.rmtree(new)
    with open(out + "/.gitignore", "w") as f:
        f.write("*\n")
    with open(out + "/app", "w") as f:
        f.write(os.path.basename(app) + "\n")
    print("flutter-container: built build/flutter_container/" + os.path.basename(app))
    return 0


def storyboards():
    """One line for each storyboard that a build asked for: its key and its name."""
    for path in sorted(glob.glob("build/flutter_container/storyboards/*/*")):
        if path.endswith((".storyboard", ".xib")):
            print("/".join(path.split("/")[-2:]))
    return 0


def main():
    command, args = (sys.argv[1:] or [""])[0], sys.argv[2:]
    if command == "setup":
        return setup(test=args == ["--test"])
    if command == "build" and args:
        return build(args)
    if command == "storyboards":
        return storyboards()
    fail("usage: container setup | container build LABEL [FLAGS...] | container storyboards")


if __name__ == "__main__":
    sys.exit(main())
