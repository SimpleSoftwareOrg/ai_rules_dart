"""Tests of mac_tool.py in the image, on files made here: nothing of Apple is needed. Run by image_test.py."""
import glob
import os
import plistlib
import re
import struct
import subprocess
import tempfile
import unittest
import zipfile
import zlib

APP = ["-target", "arm64-apple-ios15.0-simulator"]
XCODE = {
    "version.plist": {"CFBundleShortVersionString": "27.3", "ProductBuildVersion": "27C47"},
    "Developer/Platforms/iPhoneSimulator.platform/Info.plist": {"DefaultProperties": {"DEFAULT_COMPILER": "a.b"}},
    "Developer/Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk/System/Library/CoreServices/SystemVersion.plist": {
        "ProductVersion": "27.3", "ProductBuildVersion": "24C60"},
    "Developer/Platforms/MacOSX.platform/Info.plist": {"DefaultProperties": {"DEFAULT_COMPILER": "a.b"}},
    "Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk/System/Library/CoreServices/SystemVersion.plist": {
        "ProductVersion": "27.3", "ProductBuildVersion": "26E1"},
}
# Enough of libSystem to link: the name that every program needs. Written for this test.
TBD = """--- !tapi-tbd
tbd-version: 4
targets: [ arm64-ios-simulator ]
install-name: '/usr/lib/libSystem.B.dylib'
exports:
  - targets: [ arm64-ios-simulator ]
    symbols: [ dyld_stub_binder ]
...
"""


def png(size):
    row = b"\0" + b"\xff\x00\x00\xff" * size
    chunk = lambda k, d: struct.pack(">I", len(d)) + k + d + struct.pack(">I", zlib.crc32(k + d))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)) +
            chunk(b"IDAT", zlib.compress(row * size)) + chunk(b"IEND", b""))


class MacToolTest(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.dir = d.name
        os.chdir(self.dir)
        for path, content in XCODE.items():
            self.write("Xcode/" + path, plistlib.dumps(content, fmt=plistlib.FMT_BINARY))
        self.env = dict(os.environ, DEVELOPER_DIR=self.dir + "/Xcode/Developer", MAC_OS_BUILD="26E1", FLUTTER_CONTAINER_PROJECT=self.dir)

    def write(self, path, data):
        os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
        with open(path, "wb") as f:
            f.write(data if isinstance(data, bytes) else data.encode())
        return path

    def read(self, path):
        with open(path, "rb") as f:
            return f.read()

    def run_tool(self, *args, refused=None):
        p = subprocess.run(args, env=self.env, capture_output=True, text=True)
        if refused:
            self.assertNotEqual(p.returncode, 0, args)
            self.assertIn(refused, p.stderr)
        else:
            self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        return p.stdout

    def dylib(self):
        """A small library for the simulator, linked with the flags that rules_apple passes."""
        self.write("sdk/usr/lib/libSystem.tbd", TBD)
        self.write("a.c", "int answer(void) { return 42; }\n")
        self.run_tool("/usr/bin/xcrun", "clang", "-c", "-g", *APP, "-isysroot", "sdk", "-Werror=incompatible-sysroot",
                      "-fobjc-legacy-dispatch", "-fobjc-abi-version=2", "-MD", "-MF", "a.d", "a.c", "-o", "a.o")
        self.write("b.c", "int other(void) { return 1; }\n")
        self.run_tool("/usr/bin/xcrun", "clang", "-c", *APP, "b.c", "-o", "b.o")
        self.run_tool("/usr/bin/xcrun", "libtool", "-D", "-no_warning_for_no_symbols", "-static", "-o", "libb.a", "b.o")
        self.write("objects", "a.o\n")
        self.run_tool(
            "/usr/bin/xcrun", "clang", "-filelist", "objects", "-force_load", "libb.a", "-o", "a.dylib", "-ObjC",
            "-Xlinker", "-object_path_lto", "-Xlinker", "a.lto.o", "-isysroot", "sdk", "-headerpad_max_install_names",
            "-Wl,-rpath,@executable_path/Frameworks", "-dynamiclib", "-Wl,-install_name,@rpath/a.framework/a", "-nostdlib", "-lSystem",
            "-no-canonical-prefixes", *APP, "-fobjc-link-runtime", "-Xlinker", "-no_deduplicate", "-Wl,-oso_prefix,/x/",
            "-Wl,-no_warn_duplicate_libraries", "-Wl,-reproducible")
        return "a.dylib"

    def test_storyboard(self):
        self.env["FLUTTER_CONTAINER_PROJECT"] = self.dir + "/project"
        flags = ["--minimum-deployment-target", "15.0", "--target-device", "iphone", "--target-device", "ipad", "--module", "app"]
        compile = ["/usr/bin/xcrun", "ibtool", "--compilation-directory", "out", "--errors", *flags]
        self.write("A.storyboard", "<document/>")
        os.mkdir("out")
        self.run_tool(*compile, "A.storyboard", refused="flutter-container storyboards")
        (key,) = os.listdir("project/build/flutter_container/.state/storyboards")
        wanted = "project/build/flutter_container/.state/storyboards/" + key
        self.assertEqual(self.read(wanted + "/A.storyboard"), b"<document/>")
        self.assertEqual(self.read(wanted + "/flags").decode().split("\n")[:2], ["--minimum-deployment-target", "15.0"])
        # What the Mac makes of it is used, and for this content and these flags only.
        self.write("project/.flutter_container/storyboards/%s/A.storyboardc/Info.plist" % key, "made")
        self.run_tool(*compile, "A.storyboard")
        self.assertEqual(self.read("out/A.storyboardc/Info.plist"), b"made")
        self.run_tool("/usr/bin/xcrun", "ibtool", "--link", "linked", *flags, "out/A.storyboardc")
        self.assertEqual(self.read("linked/A.storyboardc/Info.plist"), b"made")
        self.write("A.storyboard", "<document />")
        self.run_tool(*compile, "A.storyboard", refused="flutter-container storyboards")

    def test_library_for_the_simulator(self):
        lib = self.dylib()
        self.assertEqual(self.read(lib)[:4], b"\xcf\xfa\xed\xfe")
        load = self.run_tool("/usr/bin/otool", "-lV", "-arch", "all", lib)
        self.assertRegex(load, r"LC_BUILD_VERSION[\s\S]*platform iossimulator[\s\S]*minos 15\.0")
        self.assertIn("LC_CODE_SIGNATURE", load)
        info = self.run_tool("/usr/bin/xcrun", "lipo", "-info", lib)
        self.assertEqual(info.split(":")[2].split(), ["arm64"])
        self.run_tool("/usr/bin/strip", "-S", lib)
        self.run_tool("/usr/bin/xcrun", "bitcode_strip", lib, "-r", "-o", lib)

    def test_framework_is_signed_and_packed(self):
        lib = self.dylib()
        self.write("a.framework/a", self.read(lib))
        self.write("a.framework/Info.plist", plistlib.dumps({"CFBundleExecutable": "a", "CFBundleIdentifier": "x.a"}))
        self.run_tool("/usr/bin/codesign", "-v", "--sign", "-", "--force", "--timestamp=none", "a.framework")
        self.assertTrue(os.path.exists("a.framework/_CodeSignature/CodeResources"))
        self.run_tool("/usr/bin/codesign", "--sign", "ABCDEF", "a.framework", refused="ad hoc")
        self.run_tool("/usr/bin/ditto", "-c", "-k", "--keepParent", "--norsrc", "--noextattr", "a.framework", "a.zip")
        self.assertIn("a.framework/a", zipfile.ZipFile("a.zip").namelist())

    def test_a_tool_of_the_rules_runs_here(self):
        self.write("t.cc", '#include <iostream>\nint main() { std::cout << "ran"; }\n')
        mac = ["-target", "arm64-apple-macosx11.0", "-isysroot", "none"]
        self.run_tool("/usr/bin/xcrun", "clang++", "-std=c++17", "-c", *mac, "-Wall", "-MD", "-MF", "t.d", "t.cc", "-o", "t.o")
        self.assertEqual(self.read("t.d"), b"t.o:\n")
        self.run_tool("/usr/bin/xcrun", "libtool", "-D", "-static", "-o", "t.a", "t.o")
        self.run_tool("/usr/bin/xcrun", "clang", "-o", "t", "t.a", *mac, "-lc++", "-framework", "Foundation", "-Wl,-reproducible")
        self.run_tool("/usr/bin/strip", "-S", "t")
        self.assertEqual(self.run_tool("./t"), "ran")

    def test_only_the_simulator(self):
        self.write("a.c", "")
        self.run_tool("/usr/bin/xcrun", "clang", "-c", "-target", "arm64-apple-ios15.0", "a.c", refused="only the iOS simulator")
        self.run_tool("/opt/mac_tools/bin/swiftc", "-target", "arm64-apple-ios15.0", "a.swift", refused="only the iOS simulator")
        self.run_tool("/usr/bin/xcrun", "--sdk", "iphoneos", "--show-sdk-path", refused="only the iOS simulator")
        self.run_tool("/usr/bin/xcrun", "ibtool", "x/Main.storyboard", refused="Main.storyboard")
        self.run_tool("/usr/bin/xcrun", "coremlc", "x", refused="coremlc is not answered")

    def test_catalog(self):
        self.write("A.xcassets/Contents.json", '{"info":{"author":"x","version":1}}')
        self.write("A.xcassets/Dot.imageset/dot.png", png(8))
        self.write("A.xcassets/Dot.imageset/Contents.json",
                   '{"images":[{"idiom":"universal","filename":"dot.png","scale":"1x"}],"info":{"author":"x","version":1}}')
        os.mkdir("out")
        self.run_tool("/usr/bin/xcrun", "actool", "--compile", "out", "--errors", "--warnings", "--notices", "--output-format",
                      "human-readable-text", "--platform", "iphonesimulator", "--minimum-deployment-target", "15.0", "--compress-pngs",
                      "--target-device", "iphone", "--target-device", "ipad", "--output-partial-info-plist", "p.plist", "A.xcassets")
        self.assertGreater(os.path.getsize("out/Assets.car"), 0)
        plistlib.loads(self.read("p.plist"))

    def test_catalog_for_macos(self):
        for size in (16, 32, 1024):
            self.write("A.xcassets/AppIcon.appiconset/%d.png" % size, png(size))
        self.write("A.xcassets/AppIcon.appiconset/Contents.json",
                   '{"images": [%s]}' % ", ".join('{"filename": "%d.png"}' % n for n in (16, 32, 1024)))
        os.makedirs("out")
        self.run_tool("/usr/bin/xcrun", "actool", "--compile", "out", "--platform", "macosx", "--minimum-deployment-target", "12.0",
                      "--app-icon", "AppIcon", "--output-partial-info-plist", "p.plist", "A.xcassets")
        icns = self.read("out/AppIcon.icns")
        self.assertEqual((icns[:4], struct.unpack(">I", icns[4:8])[0]), (b"icns", len(icns)))
        parts, at = {}, 8
        while at < len(icns):
            kind, size = struct.unpack_from(">4sI", icns, at)
            parts[kind], at = icns[at + 8:at + size], at + size
        self.assertEqual(parts, {b"ic10": png(1024), b"ic11": png(32), b"icp4": png(16), b"icp5": png(32)})
        self.assertEqual(plistlib.loads(self.read("p.plist")), {"CFBundleIconFile": "AppIcon", "CFBundleIconName": "AppIcon"})

    def test_menu_of_macos(self):
        menus = glob.glob("/opt/mac_tools/menus/*/MainMenu.xib")
        self.assertEqual(len(menus), 2)
        command = ["/usr/bin/xcrun", "ibtool", "--minimum-deployment-target", "12.0", "--compile", "out.nib", "MainMenu.xib"]
        for path in menus:
            xib = self.read(path)
            self.write("MainMenu.xib", xib)
            self.run_tool(*command)
            self.assertEqual(self.read("out.nib"), self.read(path.replace(".xib", ".nib")))
            # A name so long that its length takes two bytes.
            name = "Tea & " + "x" * 150
            self.write("MainMenu.xib", xib.replace(b"APP_NAME", name.replace("&", "&amp;").encode()).replace(b'"Runner"', b'"tea"'))
            self.run_tool(*command)
            made = self.read("out.nib")
            self.assertIn(b"About " + name.encode(), made)
            self.assertNotIn(b"APP_NAME", made)
            self.assertNotIn(b"Runner", made)
            self.write("MainMenu.xib", xib.replace(b"</document>", b"<!-- --></document>"))
            self.run_tool(*command, refused="MainMenu.xib")

    def test_entitlements(self):
        self.write("e.plist", plistlib.dumps({"get-task-allow": True}))
        self.run_tool("/usr/bin/derq", "query", "-f", "xml", "-i", "e.plist", "-o", "e.der", "--raw")
        self.assertIn(b"get-task-allow", self.read("e.der"))

    def test_plutil(self):
        self.write("a.plist", plistlib.dumps({"a": [1, True, "ä"]}))
        self.run_tool("/usr/bin/plutil", "-convert", "binary1", "a.plist")
        self.assertEqual(self.read("a.plist")[:6], b"bplist")
        self.assertIn("<string>ä</string>", self.run_tool("/usr/bin/plutil", "-convert", "xml1", "-o", "-", "--", "a.plist"))
        text = '/* c */ "a \\"b\\"" = "x\\ny = ;"; // d\nkey.b = "\\U00e4";\n"alone";'
        for encoding in ("utf-8", "utf-16"):
            self.write("a.strings", text.encode(encoding))
            self.run_tool("/usr/bin/plutil", "-convert", "binary1", "-o", "b.strings", "a.strings")
            self.assertEqual(plistlib.loads(self.read("b.strings")), {'a "b"': "x\ny = ;", "key.b": "ä", "alone": "alone"})
        self.write("bad.strings", '"a" "b";')
        self.run_tool("/usr/bin/plutil", "-convert", "binary1", "bad.strings", refused="entry 1")

    def test_versions(self):
        root = self.run_tool("/usr/bin/xcrun", "--sdk", "iphonesimulator27.3", "--show-sdk-platform-path").strip()
        self.assertEqual(self.run_tool("/usr/libexec/PlistBuddy", "-c", "Print :DefaultProperties:DEFAULT_COMPILER", root + "/Info.plist"), "a.b\n")
        self.assertEqual(self.run_tool("/usr/bin/xcrun", "xcodebuild", "-version"), "Xcode 27.3\nBuild version 27C47\n")
        sdk = self.run_tool("/usr/bin/xcrun", "xcodebuild", "-version", "-sdk", "iphonesimulator27.3")
        self.assertEqual(re.findall(r": (\S+)", sdk), ["27.3", "24C60"])
        self.assertEqual(self.run_tool("/usr/bin/sw_vers", "-buildVersion"), "26E1\n")
        self.run_tool("/usr/libexec/PlistBuddy", "-c", "Add :A string x y", "-c", "Add :B string ", "n.plist")
        self.assertEqual(plistlib.loads(self.read("n.plist")), {"A": "x y", "B": ""})


if __name__ == "__main__":
    unittest.main(verbosity=2)
