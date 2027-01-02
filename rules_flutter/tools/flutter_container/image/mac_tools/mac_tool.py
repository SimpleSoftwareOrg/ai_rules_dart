#!/usr/bin/env python3
"""The commands of macOS and Xcode that rules_apple, rules_swift and apple_support call, answered by open tools.

One program, installed under each command's name (Dockerfile). `xcrun TOOL ...` and a direct call are the same. It
answers the shapes of calls that a debug build for the iOS simulator or macOS makes, and stops with a message at any other:
a device build or a certificate must not look built. Xcode's files are only read, from DEVELOPER_DIR.
"""
import glob
import hashlib
import html
import json
import os
import plistlib
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile

HERE = os.path.dirname(os.path.realpath(__file__))
LLVM = os.environ.get("MAC_TOOL_LLVM", "/opt/llvm-darwin/bin")
XTOOL = os.environ.get("MAC_TOOL_XTOOL", "/usr/local/bin/xtool")
MACROS = os.environ.get("MAC_TOOL_MACROS", "/opt/xtool-darwin")
DEVELOPER = os.environ.get("DEVELOPER_DIR") or "/opt/Xcode.app/Contents/Developer"
TOOLCHAIN = os.path.join(DEVELOPER, "Toolchains/XcodeDefault.xctoolchain")


def fail(message):
    sys.exit("mac_tool: " + message)


def run(*command):
    return subprocess.run([str(c) for c in command]).returncode


def value(args, flag, default=None):
    return args[args.index(flag) + 1] if flag in args else default


def magic(path):
    try:
        with open(path, "rb") as f:
            return f.read(4)
    except (OSError, TypeError):
        return b""


def expand(args):
    """The arguments with response files read in, as clang and libtool do."""
    out = []
    for a in args:
        if a.startswith("@") and os.path.isfile(a[1:]):
            with open(a[1:]) as f:
                for line in f.read().splitlines():
                    line = line.strip()
                    if len(line) > 1 and line[0] == line[-1] and line[0] in "\"'":
                        line = line[1:-1]
                    if line:
                        out.append(re.sub(r"\\(.)", r"\1", line))
        else:
            out.append(a)
    return out


# --- Xcode -----------------------------------------------------------------------------------------------------------


def read_plist(path):
    try:
        with open(path, "rb") as f:
            return plistlib.load(f)
    except OSError as e:
        fail("cannot read %s: is Xcode mounted? (%s)" % (path, e.strerror))


PLATFORMS = {"iphonesimulator": "iPhoneSimulator", "macosx": "MacOSX"}


def platform_dir(sdk):
    name = re.sub(r"[\d.]+$", "", os.path.basename(sdk or "iphonesimulator").replace(".sdk", "")).lower()
    if name not in PLATFORMS:
        fail("SDK %s asked for: only the iOS simulator and macOS are built for in the container" % sdk)
    return os.path.join(DEVELOPER, "Platforms/%s.platform" % PLATFORMS[name])


def sdk_dir(sdk):
    platform = platform_dir(sdk)
    return os.path.join(platform, "Developer/SDKs", os.path.basename(platform).replace(".platform", ".sdk"))


def sdk_version(sdk):
    path = os.path.join(sdk_dir(sdk), "System/Library/CoreServices/SystemVersion.plist")
    v = read_plist(path)
    return v["ProductVersion"], v["ProductBuildVersion"]


def xcodebuild(args):
    if "-version" not in args:
        fail("xcodebuild %s is not answered" % " ".join(args))
    if "-sdk" in args:
        print("PlatformVersion: %s\nProductBuildVersion: %s" % sdk_version(value(args, "-sdk")))
        return 0
    v = read_plist(os.path.join(DEVELOPER, "../version.plist"))
    print("Xcode %s\nBuild version %s" % (v["CFBundleShortVersionString"], v["ProductBuildVersion"]))
    return 0


def xcrun(args):
    sdk = None
    while args and args[0].startswith("-"):
        flag = args.pop(0)
        if flag in ("--sdk", "-sdk"):
            sdk = args.pop(0)
        elif flag in ("--find", "-f"):
            print("/usr/bin/" + args[0])
            return 0
        elif flag == "--show-sdk-path":
            print(sdk_dir(sdk))
            return 0
        elif flag == "--show-sdk-platform-path":
            print(platform_dir(sdk))
            return 0
        elif flag in ("--show-sdk-version", "--show-sdk-build-version"):
            print(sdk_version(sdk)[flag.endswith("build-version")])
            return 0
        else:
            fail("xcrun %s is not answered" % flag)
    return dispatch(args[0], args[1:])


# --- compilers -------------------------------------------------------------------------------------------------------

# Dropped from the build of a tool that runs in the container: with a value, and alone.
APPLE_WITH_VALUE = {"-target", "--target", "--sdk", "-arch", "-isysroot", "-iframework", "-Xclang", "-Xlinker", "-framework"}
APPLE_ALONE = re.compile(
    r"-(fmodules|fmodule-map-file=|fmodule-name=|fmodules-|fobjc-|ivfsoverlay|fasm-blocks|fautolink|fno-autolink|"
    r"fapplication-extension|dead_strip|headerpad_|ObjC|stdlib=|lobjc|lc\+\+|mmacosx-|W|F.)")


def clang(args, driver="clang"):
    args = expand(args)
    target = value(args, "-target") or value(args, "--target") or ""
    # A program of the build itself is asked for as one for macOS too; those steps have no SDK (bazel.bazelrc).
    if "-ios" not in target and ("-macos" not in target or os.environ.get("SDKROOT", "/") == "/"):
        return container_tool(args)
    runtime = runtime_library(target)
    args = [a for a in args if a != "-Wl,-no_warn_duplicate_libraries"]
    if not {"-c", "-S", "-E", "-fsyntax-only"} & set(args):
        # Without the version of a new linker clang uses options that ld64.lld does not have.
        args += ["-fuse-ld=lld", "--ld-path=%s/ld64.lld" % LLVM, "-mlinker-version=1000"]
        args += sorted(glob.glob(TOOLCHAIN + "/usr/lib/clang/*/lib/darwin/" + runtime))[-1:]
    return run("/usr/bin/" + driver, *args)


def runtime_library(target):
    if target.endswith("-simulator"):
        return "libclang_rt.iossim.a"
    if "-macos" in target:
        return "libclang_rt.osx.a"
    fail("target %s: only the iOS simulator and macOS are built for in the container" % target)


def container_tool(args):
    """Builds a program that the rules run during the build (wrapped_clang, the Swift worker) for this Linux."""
    out, skip = [], False
    for a in args:
        if skip:
            skip = False
        elif a in APPLE_WITH_VALUE:
            skip = True
        elif not APPLE_ALONE.match(a):
            out.append(a)
    if "-c" in out:
        extra = ["-Dbasename=__apple_basename", "-include", HERE + "/host_compat.h"]
    elif any(a.endswith((".cc", ".cpp", ".c")) for a in out):
        extra = ["-Dbasename=__apple_basename", "-include", HERE + "/host_compat.h", "-pthread"]
    else:
        extra = ["-pthread", "-ldl", "-lm"]
    code = run("/usr/bin/clang++", *out, *extra)
    if code == 0 and "-MF" in out:
        # The system's headers are part of the image; Bazel would refuse their absolute paths as undeclared.
        with open(value(out, "-MF"), "w") as f:
            f.write("%s:\n" % value(out, "-o"))
    return code


PLACEHOLDERS = {
    "__BAZEL_XCODE_SDKROOT__": os.environ.get("SDKROOT", ""),
    "__BAZEL_XCODE_DEVELOPER_DIR__": DEVELOPER,
    "__BAZEL_SWIFT_TOOLCHAIN_PATH__": TOOLCHAIN,
}


def placeholders(arg):
    """Fills in what the worker of rules_swift 3 fills in on a Mac only; that of rules_swift 4 has done it."""
    for name, path in PLACEHOLDERS.items():
        arg = arg.replace(name, path)
    return arg


def swiftc(args):
    args = [placeholders(a) for a in expand(args)]
    runtime_library(value(args, "-target", ""))  # refuses other targets
    kept, skip = [], False
    for i, a in enumerate(args):
        if skip:
            skip = False
        elif a == "-plugin-path" and args[i + 1].startswith(DEVELOPER):
            skip = True  # Xcode's macro plugins are programs for macOS
        else:
            kept.append(a)
    kept += [
        "-resource-dir", TOOLCHAIN + "/usr/lib/swift",
        "-external-plugin-path", "%s/plugins#%s/bin/OpenAppleMacrosServer" % (MACROS, MACROS),
    ]
    os.execv(os.path.realpath("/usr/bin/swiftc"), ["/usr/bin/swiftc"] + kept)


# --- object files ----------------------------------------------------------------------------------------------------


def libtool(args):
    args = expand(args)
    out = value(args, "-o")
    objects, skip = [], False
    for a in args:
        if skip:
            skip = False
        elif a in ("-o", "-filelist", "-arch_only"):
            skip = True
        elif not a.startswith("-"):
            objects.append(a)
    if "-filelist" in args:
        with open(value(args, "-filelist").split(",")[0]) as f:
            objects += f.read().split("\n")[:-1]
    if objects and magic(objects[0]) == b"\x7fELF":
        if os.path.exists(out):
            os.remove(out)
        return run("/usr/bin/ar", "rcsD", out, *objects)
    return run(LLVM + "/llvm", "libtool-darwin", *args)


def strip(args):
    out = value(args, "-o")
    path = [a for a in args if not a.startswith("-") and a != out][0]
    if magic(path) == b"\x7fELF":
        return run("/usr/bin/%s-linux-gnu-strip" % os.uname().machine, *args)
    return run(LLVM + "/llvm-objcopy", "--strip-debug" if "-S" in args else "--strip-unneeded", path, out or path)


def lipo(args):
    return run(LLVM + "/lipo", *args)


def otool(args):
    if not {"-l", "-lV", "-L"} & set(args):
        fail("otool %s is not answered" % " ".join(args))
    kind = "--dylibs-used" if "-L" in args else "--private-headers"
    return run("/usr/bin/llvm-objdump", "--macho", "--arch=" + value(args, "-arch", "all"), kind, args[-1])


def bitcode_strip(args):
    # Bitcode ended with Xcode 14; Flutter's engine has none.
    source, out = args[0], value(args, "-o")
    if os.path.abspath(source) != os.path.abspath(out):
        shutil.copyfile(source, out)
    return 0


def codesign(args):
    if value(args, "--sign", value(args, "-s")) != "-":
        fail("codesign: only the ad hoc signature of a debug app (--sign -) is made in the container")
    if os.path.isdir(args[-1] + "/Contents") or os.path.isdir(args[-1] + "/Versions"):
        # xtool seals bundles in the form of iOS. `flutter-container run` signs a macOS app on the Mac; until then its
        # program has the signature of the linker, which macOS accepts.
        return 0
    entitlements = ["--entitlements", value(args, "--entitlements")] if "--entitlements" in args else []
    return run(XTOOL, "_emulate", "codesign", "--force", "--sign=-", *entitlements, args[-1])


def swift_stdlib_tool(args):
    # From iOS 15 on, our lowest version, the simulator brings Swift's libraries.
    os.makedirs(value(args, "--destination"), exist_ok=True)
    return 0


# --- resources -------------------------------------------------------------------------------------------------------


STORYBOARD_FLAGS = ("--minimum-deployment-target", "--target-device", "--module")


def ibtool(args):
    """Takes what Apple's ibtool made on the Mac: no open tool compiles a storyboard.

    Flutter's own two storyboards come with the image. Any other is left in build/flutter_container/.state/storyboards, where
    `flutter-container storyboards` compiles it with Xcode, and is then found in .flutter_container/storyboards by the hash of
    its content and its flags: a changed storyboard is never built from an old result.
    """
    if "--link" in args:
        # Linking only gathers the compiled storyboards, as Apple's does.
        for path in args:
            if path.endswith(".storyboardc"):
                shutil.copytree(path, os.path.join(value(args, "--link"), os.path.basename(path)))
        return 0
    source = args[-1]
    name = os.path.basename(source)
    with open(source, "rb") as f:
        content = f.read()
    if "--compilation-directory" in args:
        out = os.path.join(value(args, "--compilation-directory"), os.path.splitext(name)[0] + ".storyboardc")
    else:
        out = value(args, "--compile")
    stock = os.path.join(HERE, "storyboards", hashlib.sha256(content).hexdigest())
    if os.path.isdir(stock):
        shutil.copytree(stock, out, dirs_exist_ok=True)
        return 0
    nib = menu(content)
    if nib:
        with open(out, "wb") as f:
            f.write(nib)
        return 0
    flags = [(f, args[i + 1]) for i, f in enumerate(args) if f in STORYBOARD_FLAGS]
    key = hashlib.sha256(json.dumps([name, hashlib.sha256(content).hexdigest(), sorted(flags)]).encode()).hexdigest()[:32]
    project = os.environ.get("FLUTTER_CONTAINER_PROJECT", "")
    made = os.path.join(project, ".flutter_container/storyboards", key, os.path.basename(out))
    if os.path.isdir(made):
        shutil.copytree(made, out, dirs_exist_ok=True)
        return 0
    if os.path.isfile(made):
        shutil.copyfile(made, out)
        return 0
    wanted = os.path.join(project, "build/flutter_container/.state/storyboards", key)
    os.makedirs(wanted, exist_ok=True)
    with open(os.path.join(wanted, name), "wb") as f:
        f.write(content)
    with open(os.path.join(wanted, "flags"), "w") as f:
        f.writelines("%s\n%s\n" % flag for flag in sorted(flags))
    fail("%s needs Xcode's own compiler. On the Mac run `flutter-container storyboards`, commit .flutter_container/storyboards "
         "and build again." % name)


def menu(xib):
    """The compiled MainMenu.xib of a macOS app, if it is one that Flutter or the rules write.

    Only the app's name and its Swift module differ between apps, so those are filled into what ibtool made of the
    template for macOS 12, the lowest version of the rules.
    """
    text = xib.decode("utf-8", "replace")
    name = re.search(r'<menuItem title="About ([^"]*)"', text)
    if not name:
        return None
    module = (re.findall(r'customModule="([^"]*)"', text) + ["Runner"])[0]
    for path in glob.glob(HERE + "/menus/*/MainMenu.xib"):
        with open(path, encoding="utf-8") as f:
            if f.read().replace("APP_NAME", name[1]).replace('customModule="Runner"', 'customModule="%s"' % module) != text:
                continue
        with open(path.replace(".xib", ".nib"), "rb") as f:
            return fill_nib(f.read(), module.encode(), {
                b"APP_NAME": html.unescape(name[1]).encode(),
                b"_TtC6Runner": b"_TtC%d%s" % (len(module.encode()), module.encode()),
            })
    return None


def fill_nib(nib, module, texts):
    """Replaces text in a compiled nib: a header of counts and offsets, then objects, keys, values and classes."""
    head = list(struct.unpack_from("<10I", nib, 10))
    count, start, classes = head[6], head[7], head[9]
    out, at = [], start

    def number(at):  # seven bits in a byte, the lowest first; the top bit marks the last
        n = shift = 0
        while True:
            n |= (nib[at] & 0x7F) << shift
            shift += 7
            at += 1
            if nib[at - 1] & 0x80:
                return n, at

    def packed(n):
        parts = []
        while n > 0x7F:
            parts.append(n & 0x7F)
            n >>= 7
        return bytes(parts + [n | 0x80])

    sizes = {0: 1, 1: 2, 2: 4, 3: 8, 4: 0, 5: 0, 6: 4, 7: 8, 9: 0, 10: 4}
    for _ in range(count):
        begin = at
        _, at = number(at)
        kind = nib[at]
        at += 1
        if kind != 8:
            at += sizes[kind]
            out.append(nib[begin:at])
            continue
        prefix = nib[begin:at]
        length, at = number(at)
        data = nib[at:at + length]
        at += length
        for old, new in texts.items():
            data = data.replace(old, new)
        data = module if data == b"Runner" else data
        out.append(prefix + packed(len(data)) + data)
    values = b"".join(out)
    head[9] = start + len(values)
    return nib[:10] + struct.pack("<10I", *head) + nib[50:start] + values + nib[classes:]


def actool(args):
    if value(args, "--platform") == "macosx":
        return actool_macos(args)
    # How it reports and for which devices: xtool's actool has no such options and always packs for all devices.
    kept, skip = [], False
    for a in args:
        if skip:
            skip = False
        elif a == "--target-device":
            skip = True
        elif a not in ("--errors", "--warnings", "--notices", "--compress-pngs"):
            kept.append(a)
    return run(XTOOL, "_emulate", "actool", *kept)


# The parts of an .icns file that hold a PNG, by its size in pixels.
ICNS = {16: [b"icp4"], 32: [b"icp5", b"ic11"], 64: [b"ic12"], 128: [b"ic07"], 256: [b"ic08", b"ic13"], 512: [b"ic09", b"ic14"], 1024: [b"ic10"]}


def actool_macos(args):
    """xtool's actool is for iOS. A Mac takes the app's icon as an .icns file, and the other images in the same form."""
    out, icon, plist = value(args, "--compile"), value(args, "--app-icon"), value(args, "--output-partial-info-plist")
    about, rest = {}, False
    with tempfile.TemporaryDirectory() as work:
        catalogs = []
        for i, catalog in enumerate(a for a in args if a.endswith(".xcassets")):
            # Without its icons, which are of a kind that iOS does not have.
            copy = os.path.join(work, str(i), os.path.basename(catalog))
            shutil.copytree(catalog, copy, ignore=lambda _, names: [n for n in names if n.endswith(".appiconset")])
            catalogs.append(copy)
            rest = rest or any(d.endswith("set") for _, dirs, _ in os.walk(copy) for d in dirs)
            for folder in glob.glob(glob.escape(catalog) + "/**/%s.appiconset" % icon, recursive=True) if icon else []:
                icns(folder, os.path.join(out, icon + ".icns"))
                about = {"CFBundleIconFile": icon, "CFBundleIconName": icon}
        if rest:
            kept = ["--compile", out, "--platform", "iphoneos", "--minimum-deployment-target", "15.0"]
            kept += ["--output-partial-info-plist", work + "/rest.plist"]
            for flag in ("--accent-color", "--output-format"):
                if flag in args:
                    kept += [flag, value(args, flag)]
            code = run(XTOOL, "_emulate", "actool", *kept, *catalogs)
            if code:
                return code
            about.update(read_plist(work + "/rest.plist"))
    if plist:
        with open(plist, "wb") as f:
            plistlib.dump(about, f)
    return 0


def icns(folder, out):
    with open(folder + "/Contents.json") as f:
        names = {image["filename"] for image in json.load(f)["images"] if image.get("filename")}
    parts = {}
    for name in sorted(names):
        with open(os.path.join(folder, name), "rb") as f:
            png = f.read()
        if png[:8] != b"\x89PNG\r\n\x1a\n":
            fail("%s/%s is not a PNG" % (folder, name))
        for kind in ICNS.get(struct.unpack(">I", png[16:20])[0], []):
            parts[kind] = kind + struct.pack(">I", len(png) + 8) + png
    body = b"".join(parts[kind] for kind in sorted(parts))
    with open(out, "wb") as f:
        f.write(b"icns" + struct.pack(">I", len(body) + 8) + body)


def pngcrush(args):
    shutil.copyfile(args[-2], args[-1])  # Xcode only recompresses it
    return 0


def plutil(args):
    if "-convert" not in args:
        fail("plutil %s is not answered" % " ".join(args))
    fmt = {"binary1": plistlib.FMT_BINARY, "xml1": plistlib.FMT_XML}.get(value(args, "-convert"))
    out, path = value(args, "-o"), args[-1]
    if fmt is None:
        fail("plutil -convert %s is not answered" % value(args, "-convert"))
    if path == "-":
        data = sys.stdin.buffer.read()
    else:
        with open(path, "rb") as f:
            data = f.read()
    try:
        content = plistlib.loads(data)
    except plistlib.InvalidFileException:
        content = strings(data, path)
    result = plistlib.dumps(content, fmt=fmt)
    if out == "-" or (out is None and path == "-"):
        sys.stdout.buffer.write(result)
    else:
        with open(out or path, "wb") as f:
            f.write(result)
    return 0


TOKEN = re.compile(r'\s*(?:/\*.*?\*/\s*|//[^\n]*\s*)*(?:"((?:[^"\\]|\\.)*)"|([\w./$-]+)|([=;])|(\Z))', re.S)
ESCAPE = {"n": "\n", "t": "\t", "r": "\r"}


def strings(data, path):
    """A .strings file in its old text form: "key" = "value";"""
    text = data.decode("utf-16" if data[:2] in (b"\xff\xfe", b"\xfe\xff") else "utf-8-sig")
    tokens, at = [], 0
    while True:
        m = TOKEN.match(text, at)
        if not m:
            fail("%s:%d: neither a property list nor a .strings file" % (path, text.count("\n", 0, at) + 1))
        if m.group(4) is not None:
            break
        at = m.end()
        if m.group(1) is not None:
            unescaped = re.sub(r"\\(?:U([0-9a-fA-F]{4})|(.))", lambda e: chr(int(e[1], 16)) if e[1] else ESCAPE.get(e[2], e[2]), m[1], flags=re.S)
            tokens.append(("s", unescaped))
        else:
            tokens.append(("s", m[2]) if m[2] else (m[3], None))
    out, i = {}, 0
    while i < len(tokens):
        kinds = [t[0] for t in tokens[i:i + 4]]
        if kinds == ["s", "=", "s", ";"]:
            out[tokens[i][1]] = tokens[i + 2][1]
            i += 4
        elif kinds[:2] == ["s", ";"]:
            out[tokens[i][1]] = tokens[i][1]
            i += 2
        else:
            fail("%s: entry %d is not \"key\" = \"value\";" % (path, len(out) + 1))
    return out


def plist_buddy(args):
    path, commands = args[-1], [args[i + 1] for i, a in enumerate(args) if a == "-c"]
    content = read_plist(path) if os.path.exists(path) else {}
    for c in commands:
        verb, _, rest = c.partition(" ")
        if verb == "Print":
            at = content
            for key in rest.strip(":").split(":"):
                at = at[key]
            print(at)
        elif verb == "Add":
            key, kind, text = (rest.split(" ", 2) + [""])[:3]
            if kind != "string" or key.count(":") != 1:
                fail("PlistBuddy %s is not answered" % c)
            content[key[1:]] = text
        else:
            fail("PlistBuddy %s is not answered" % c)
    if any(not c.startswith("Print") for c in commands):
        with open(path, "wb") as f:
            plistlib.dump(content, f)
    return 0


def ditto(args):
    if not {"-c", "-k", "--keepParent"} <= set(args):
        fail("ditto %s is not answered" % " ".join(args))
    source, out = [a for a in args if not a.startswith("-")]
    top = os.path.dirname(os.path.abspath(source))
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for base, dirs, files in os.walk(source):
            dirs.sort()
            for name in sorted(files + [d for d in dirs if os.path.islink(os.path.join(base, d))]):
                path = os.path.join(base, name)
                inside = os.path.relpath(os.path.abspath(path), top)
                if os.path.islink(path):
                    info = zipfile.ZipInfo(inside)
                    info.create_system, info.external_attr = 3, 0o120777 << 16
                    z.writestr(info, os.readlink(path))
                else:
                    z.write(path, inside)
    return 0


def sw_vers(args):
    if args != ["-buildVersion"]:
        fail("sw_vers %s is not answered" % " ".join(args))
    print(os.environ.get("MAC_OS_BUILD", "unknown"))  # the launcher asks the Mac
    return 0


def xcode_select(args):
    print(DEVELOPER)
    return 0


def emulated(name):
    return lambda args: run(XTOOL, "_emulate", name, *args)


TOOLS = {
    "PlistBuddy": plist_buddy,
    "actool": actool,
    "bitcode_strip": bitcode_strip,
    "clang": clang,
    "clang++": lambda args: clang(args, "clang++"),
    "codesign": codesign,
    "derq": emulated("derq"),
    "ditto": ditto,
    "ibtool": ibtool,
    "libtool": libtool,
    "lipo": lipo,
    "otool": otool,
    "plutil": plutil,
    "pngcrush": pngcrush,
    "strip": strip,
    "sw_vers": sw_vers,
    "swift-stdlib-tool": swift_stdlib_tool,
    "swiftc": swiftc,
    "xcode-select": xcode_select,
    "xcodebuild": xcodebuild,
    "xcrun": xcrun,
    "xcstringstool": emulated("xcstringstool"),
}


def dispatch(name, args):
    if name not in TOOLS:
        fail("%s is not answered in the container" % name)
    return TOOLS[name](args)


def main():
    name, args = os.path.basename(sys.argv[0]), sys.argv[1:]
    log = os.environ.get("MAC_TOOL_LOG")
    if log:
        with open(log, "a") as f:
            f.write(json.dumps([name] + args) + "\n")
    sys.exit(dispatch(name, list(args)))


if __name__ == "__main__":
    main()
