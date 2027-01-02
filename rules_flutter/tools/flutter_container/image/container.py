#!/usr/bin/env python3
"""The container's own commands: `container setup` at its start, `container build LABEL [FLAGS...]`, and what the launcher
asks for: `app` names the app of the last build, `serve` starts the web server, `storyboards` lists what is left for the
Mac to compile."""
import glob
import http.server
import os
import plistlib
import re
import shutil
import socket
import struct
import subprocess
import sys
import time
import zipfile

HOME = "/home/builder/flutter_container"
OUT = "build/flutter_container"
STATE = OUT + "/.state"  # this program's own files: no app has that name
ANDROID = "/opt/android-sdk"  # the Mac's
ANDROID_HERE = "/home/builder/android-sdk"  # the same with programs for this Linux
ANDROID_RC = "/home/builder/android.bazelrc"
ANDROID_SINCE = "1.20.0"  # the first rules_flutter whose Android rules accept this Linux
CMAKES = ("3.10.2", "3.18.1", "3.22.1", "3.30.3", "3.30.4", "3.30.5", "3.31.0", "3.31.1", "3.31.4", "3.31.5", "3.31.6")
CLANG = "21"
WEB_PORT = 7357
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


UNSEEN = "The container's virtual machine must see its folder on the Mac: see \"is empty here\" in the guide of flutter-container"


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
    """Writes the Bazel repository that describes the mounted Xcode. Without one, Android and the web are left."""
    android()
    if not os.path.isfile("/opt/Xcode.app/Contents/version.plist"):
        return 0  # Android, the web and the tests need none; `build` says what is missing
    if not test and not on_apple_chip():
        fail("this is not an Apple chip: Apple allows Xcode on Apple computers only")
    try:
        xcode = plist("/opt/Xcode.app/Contents/version.plist")
        sdk = plist(SDK + "/System/Library/CoreServices/SystemVersion.plist")
    except OSError as e:
        fail("no iOS simulator's SDK in the Xcode of the Mac (%s): install it in Xcode (Settings, Components)" % e)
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
                f.write("common:apple_container --%s=%s=%s\n" % (flag, name, re.sub(r"[^\w.]", "", text)))
        # Where mac_tool.py looks for the storyboards that the Mac compiled.
        f.write('common:apple_container "--action_env=FLUTTER_CONTAINER_PROJECT=%s"\n' % os.environ.get("FLUTTER_CONTAINER_PROJECT", os.getcwd()))
    return 0


def output(*command):
    done = subprocess.run(command, stdout=subprocess.PIPE, text=True)
    if done.returncode:
        sys.exit(done.returncode)
    return done.stdout.split("\n")


def put(path, text):
    """Writes a file, unless it says so already: Bazel reads some of them again when they change."""
    if not os.path.exists(path) or open(path).read() != text:
        with open(path, "w") as f:
            f.write(text)


def android():
    """Makes the Mac's Android SDK usable for Bazel, and returns what is missing for that, if anything."""
    missing = None
    if not os.path.isdir(ANDROID):
        missing = "no Android SDK on the Mac: install it with Android Studio, or set ANDROID_HOME. Then `flutter-container stop`"
    elif not os.path.isdir(ANDROID + "/platforms"):
        missing = "the Android SDK of the Mac is empty here. " + UNSEEN
    elif subprocess.run(["sh", "-c", "/lib64/ld-linux-x86-64.so.2 --version"], capture_output=True).returncode:
        missing = "Android's aapt2 is a program for x86-64, which this container engine does not emulate: see the guide"
    else:
        # Older rules refuse every target of a project, the iOS app too, when they find an Android SDK here.
        try:
            module = open("MODULE.bazel").read()
        except OSError:
            module = ""
        used = re.search(r'bazel_dep\(\s*name\s*=\s*"ai_rules_flutter",\s*version\s*=\s*"([0-9.]+)"', module)
        overridden = re.search(r'(?:local_path|git)_override\(\s*module_name\s*=\s*"ai_rules_flutter"', module)
        if used and not overridden and [int(n) for n in used[1].split(".")] < [int(n) for n in ANDROID_SINCE.split(".")]:
            missing = "Android apps need rules_flutter %s or later here, and MODULE.bazel names %s" % (ANDROID_SINCE, used[1])
    if not os.path.isdir(ANDROID + "/platforms"):
        put(ANDROID_RC, "")
        return missing
    for name in ("platforms", "build-tools"):
        link(os.path.join(ANDROID, name), os.path.join(ANDROID_HERE, name))
    for name in CMAKES:  # one CMake that is as good as each
        for program in ("cmake", "ninja"):
            link("/opt/cmake/bin/" + program, os.path.join(ANDROID_HERE, "cmake", name, "bin", program))
    ndks = sorted(glob.glob(ANDROID + "/ndk/*"), key=lambda p: [int(n) for n in re.findall("[0-9]+", os.path.basename(p))])
    for folder in ndks:
        ndk(folder, os.path.join(ANDROID_HERE, "ndk", os.path.basename(folder)))
    rc = "" if missing else "common --repo_env=ANDROID_HOME=%s\n" % ANDROID_HERE
    if ndks:
        # The version that the app names, else the newest: rules_android_ndk takes one, and a project that has these rules needs
        # it for every app, also one for iOS.
        try:
            named = re.search(r'"ndk_version": "([0-9.]+)"', open("android_model.json").read())
        except OSError:
            named = None
        names = [os.path.basename(folder) for folder in ndks]
        name = named[1] if named and named[1] in names else names[-1]
        rc += "common --repo_env=ANDROID_NDK_HOME=%s/ndk/%s\n" % (ANDROID_HERE, name)
    put(ANDROID_RC, rc)
    return missing


def link(source, path):
    if not os.path.lexists(path):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        os.symlink(source, path)


def ndk(mac, here):
    """The Mac's NDK with this image's LLVM: Google has compilers for x86-64 Linux only, and the rest is for every host."""
    for name in os.listdir(mac):
        if name != "toolchains":
            link(os.path.join(mac, name), os.path.join(here, name))
    llvm = (glob.glob(mac + "/toolchains/llvm/prebuilt/*") or [mac])[0]  # darwin-x86_64 on any Mac
    here = os.path.join(here, "toolchains/llvm/prebuilt/linux-x86_64")
    for name in ("sysroot", "include", "share"):
        link(os.path.join(llvm, name), os.path.join(here, name))
    # Clang's own headers belong to the compiler, and its libraries for Android to the NDK.
    for runtime in glob.glob(llvm + "/lib/clang/*/lib"):
        link(runtime, here + "/lib/clang/%s/lib" % CLANG)
    link("/usr/lib/clang/%s/include" % CLANG, here + "/lib/clang/%s/include" % CLANG)
    for program in glob.glob("/opt/ndk/*"):
        link(program, os.path.join(here, "bin", os.path.basename(program)))
    # The NDK's scripts for each target and API level, such as aarch64-linux-android24-clang.
    for script in glob.glob(llvm + "/bin/*-linux-android*-clang*"):
        link(script, os.path.join(here, "bin", os.path.basename(script)))


QUIET = ["--ui_event_filters=-info", "--noshow_progress"]


def kind(label):
    """The rule of a target, such as `ios_application`; an alias counts as what it names."""
    for _ in range(9):
        lines = [line for line in output("bazel", "query", *QUIET, "--output=label_kind", label) if line]
        if len(lines) != 1:
            fail("%s names %d targets, and one app is expected" % (label, len(lines)))
        if not lines[0].startswith("alias rule "):
            break
        label = 'labels("actual", %s)' % label
    return lines[0].split(" ")[0]


def build(args):
    """Builds one app and puts it into build/flutter_container in the project, where the Mac finds it."""
    label = args[0]
    if label.startswith("-"):
        fail("name the app first, then the flags")
    no_android = android()
    rule = kind(label)
    apple = next((name for name in ("ios", "macos") if rule.startswith(name + "_")), None)
    if apple and os.path.isdir("/opt/Xcode.app") and not os.path.isdir(DEVELOPER):
        fail("the Xcode of the Mac is empty here. " + UNSEEN)
    if apple and not os.path.isdir(DEVELOPER):
        fail("no Xcode in the container: iOS and macOS apps need the Mac's. Install it, then `flutter-container stop`")
    if rule == "rdf_unsupported" and no_android:
        fail(no_android)
    config = ["--config=%s_container" % apple] if apple else []
    code = subprocess.run(["bazel", "build", *config, *args]).returncode
    if code:
        return code
    root = output("bazel", "info", *config, *QUIET, *args[1:], "execution_root")[0]
    files = [os.path.join(root, f) for f in output("bazel", "cquery", *config, *QUIET, "--output=files", *args) if f]
    name = re.sub(r"[^\w.-]", "_", re.split("[:/]", label)[-1]).lstrip(".-") or "app"
    out = os.path.join(os.environ["FLUTTER_CONTAINER_PROJECT"], OUT)
    state = os.path.join(os.environ["FLUTTER_CONTAINER_PROJECT"], STATE)
    new = state + "/new"
    shutil.rmtree(new, ignore_errors=True)
    os.makedirs(new)
    put(out + "/.gitignore", "*\n")
    archives = [f for f in files if f.endswith((".ipa", ".zip"))]
    apks = [f for f in files if f.endswith(".apk")]
    sites = [f for f in files if os.path.isfile(f + "/index.html")]
    if config and len(archives) == 1:
        app = unpack(archives[0], new)
        name, about = os.path.basename(app), [apple]
    elif apks:
        app = new
        for f in apks:
            shutil.copyfile(f, os.path.join(new, os.path.basename(f)))
        about = ["android", application_id(apks[0]), *map(os.path.basename, apks)]
    elif len(sites) == 1:
        app, about = new, ["web"]
        shutil.copytree(sites[0], new, copy_function=shutil.copyfile, dirs_exist_ok=True)
        for folder, _, _ in os.walk(new):
            os.chmod(folder, 0o755)
    else:
        shutil.rmtree(new)
        fail("%s is no app for iOS, Android, macOS or the web: `flutter-container bazel build` builds anything" % label)
    final = os.path.join(out, name)
    if os.path.isdir(final) and not os.path.islink(final):
        shutil.rmtree(final)
    elif os.path.lexists(final):
        os.remove(final)
    os.rename(app, final)
    shutil.rmtree(new, ignore_errors=True)
    if about[0] == "web":
        put(state + "/site", name + "\n")
    put(state + "/app", "\n".join([about[0], name, *about[1:]]) + "\n")
    print("flutter-container: built %s/%s" % (OUT, name))
    return 0


def unpack(archive, new):
    with zipfile.ZipFile(archive) as z:
        for entry in z.infolist():
            path, mode = z.extract(entry, new), entry.external_attr >> 16
            if mode & 0o170000 == 0o120000:
                os.remove(path)
                os.symlink(z.read(entry).decode(), path)
            elif mode & 0o777:
                os.chmod(path, mode & 0o777 | 0o200)
    apps = glob.glob(new + "/**/*.app", recursive=True)
    if not apps:
        fail("%s holds no app" % archive)
    return min(apps, key=len)  # the app itself, not a watch app or extension inside it


def application_id(apk):
    """The `package` of an APK's manifest, which is in Android's binary XML: a pool of strings, then the elements."""
    with zipfile.ZipFile(apk) as z:
        xml = z.read("AndroidManifest.xml")
    strings, at = [], 8
    while at < len(xml):
        chunk, header, size = struct.unpack_from("<HHI", xml, at)
        if chunk == 0x0001:
            count, _, flags, start = struct.unpack_from("<IIII", xml, at + 8)
            for offset in struct.unpack_from("<%dI" % count, xml, at + header):
                p = at + start + offset
                if flags & 0x100:  # UTF-8: the length in characters, then in bytes, each in one byte or two
                    p += 2 if xml[p] & 0x80 else 1
                    n, p = (((xml[p] & 0x7F) << 8) + xml[p + 1], p + 2) if xml[p] & 0x80 else (xml[p], p + 1)
                    strings.append(xml[p:p + n].decode("utf-8", "replace"))
                else:
                    (n,) = struct.unpack_from("<H", xml, p)
                    strings.append(xml[p + 2:p + 2 + 2 * n].decode("utf-16-le", "replace"))
        elif chunk == 0x0102:  # the first element is the manifest
            first, width, count = struct.unpack_from("<HHH", xml, at + header + 8)
            for i in range(count):
                _, key, value = struct.unpack_from("<III", xml, at + header + first + i * width)
                if strings[key] == "package":
                    return strings[value]
            break
        at += size
    fail("%s names no package" % apk)


def app():
    """What the last build made: the system, the name, and for Android the application id and the APKs."""
    try:
        with open(STATE + "/app") as f:
            print(f.read(), end="")
    except OSError:
        fail("no app is built yet")
    return 0


class Site(http.server.SimpleHTTPRequestHandler):
    """Serves the web app that was built last, whichever it is now."""

    def translate_path(self, path):
        try:
            with open(STATE + "/site") as f:
                name = f.read().strip()
        except OSError:
            name = "none"
        self.directory = os.path.join(os.getcwd(), OUT, name)
        found = super().translate_path(path)
        # An address of a page inside the app.
        if not os.path.exists(found) and "." not in os.path.basename(found):
            return self.directory + "/index.html"
        return found

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()


def answers():
    with socket.socket() as s:
        return s.connect_ex(("127.0.0.1", WEB_PORT)) == 0


def serve():
    """Starts the web server, unless it runs, and returns when it answers."""
    if answers():
        return 0
    quiet = {"stdin": subprocess.DEVNULL, "stdout": subprocess.DEVNULL, "stderr": subprocess.DEVNULL}
    subprocess.Popen([sys.executable, os.path.realpath(__file__), "server"], start_new_session=True, **quiet)
    for _ in range(100):
        if answers():
            return 0
        time.sleep(0.1)
    fail("the web server does not start")


def storyboards():
    """One line for each storyboard that a build asked for: its key and its name."""
    for path in sorted(glob.glob(STATE + "/storyboards/*/*")):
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
    if command == "app":
        return app()
    if command == "serve":
        return serve()
    if command == "server":
        http.server.ThreadingHTTPServer(("", WEB_PORT), Site).serve_forever()
    fail("usage: container setup | build LABEL [FLAGS...] | app | serve | storyboards")


if __name__ == "__main__":
    sys.exit(main())
