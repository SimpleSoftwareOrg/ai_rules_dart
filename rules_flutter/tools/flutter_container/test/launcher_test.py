"""Tests of `flutter-container` with stand-ins for the engine and the commands of macOS. Run: python3 -I launcher_test.py"""
import os
import shutil
import subprocess
import tarfile
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
LAUNCHER = os.path.join(HERE, "../flutter-container")
KEY = "0123456789abcdef0123456789abcdef"
FLAGS = "--minimum-deployment-target\n15.0\n--module\napp\n"
COMMANDS = {
    "uname": 'case "$1" in -s) echo Darwin ;; -m) echo arm64 ;; esac',
    "xcode-select": 'echo "$TEST/Xcode.app/Contents/Developer"',
    # Property lists are lines of "key=value" here.
    "plutil": r'''case "$1 $2" in
  *app-sandbox) grep -q app-sandbox && echo true ;;
  "-extract CFBundle"*) sed -n "s/^$2=//p" "$4" ;;
  "-convert "*) sed -n 's|^\(CF[^=]*\)=.*|<key>\1</key>|p' "$5" ;;
  "-replace "*) sed "s/^$2=.*/$2=$4/" "$5" > "$5.new"; mv "$5.new" "$5" ;;
  *) [ -e "$5" ] || [ -e "$4" ] && echo 27C47 ;;
esac''',
    "codesign": r'''case "$*" in *--verify*) ;; *-dv*) sed -n 's/^CFBundleIdentifier=/Identifier=/p' "${2%/Contents/MacOS/*}/Contents/Info.plist" ;; *"-d "*) cat "$TEST/entitlements" ;; *) printf '%s\n' "$*" >> "$TEST/signed" ;; esac''',
    "xattr": '[ "$1" = -w ] && shift 3 && printf "%s\\n" "$@" >> "$TEST/marks"',
    "bsdtar": 'while [ "${1#--no-}" != "$1" ]; do shift; done; tar "$@"',
    "nc": '[ -e "$TEST/adb runs" ]',
    "pkill": "exit 1",
    "open": 'printf "%s\\n" "$*" >> "$TEST/opened"',
    "sw_vers": "echo 26E1",
    "shasum": "sha256sum",
    # `docker exec` runs the command here, in the folder that it names; every call is logged.
    "docker": r'''printf '%s\n' "$*" >> "$TEST/calls"
case "$1" in
  exec)
    while [ "$1" != fake ]; do if [ "$1" = -w ]; then cd "$2"; shift; fi; shift; done
    shift
    if [ "$1" = tar ] && [ -e "$TEST/stream" ]; then cat "$TEST/stream"; elif [ "$1" = container ] && [ "$2" = storyboards ]; then cat "$TEST/list"; elif [ "$1" = container ] && [ "$2" = app ]; then cat "$TEST/app"; elif [ "$1" = container ] || [ "$1" = bazel ]; then :; else exec "$@"; fi ;;
  container) exit 1 ;;
  port) echo 127.0.0.1:32768 ;;
esac''',
    "xcrun": r'''printf '%s\n' "$*" >> "$TEST/xcrun"
while [ "$#" -gt 0 ]; do if [ "$1" = --compilation-directory ]; then mkdir "$2/A.storyboardc"; echo made > "$2/A.storyboardc/Info.plist"; fi; shift; done''',
}


class LauncherTest(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.dir = os.path.realpath(d.name)
        self.project = self.dir + "/my project"
        for folder in ("bin", "my project/lib", "Xcode.app/Contents/Developer"):
            os.makedirs(os.path.join(self.dir, folder))
        self.write("my project/MODULE.bazel", "")
        self.write("Xcode.app/Contents/version.plist", "")
        for name, body in COMMANDS.items():
            # The container's name is a hash: one word for it makes the stand-in simple.
            body = body.replace('"$1" != fake', '"${1#flutter-container-}" = "$1"')
            os.chmod(self.write("bin/" + name, "#!/bin/bash\n" + body + "\n"), 0o755)

    def write(self, path, text):
        path = os.path.join(self.dir, path)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write(text)
        return path

    def read(self, path):
        with open(os.path.join(self.dir, path)) as f:
            return f.read()

    def launch(self, *args, cwd=None, refused=None, **env):
        given = set(env)
        env = dict(os.environ, TEST=self.dir, PATH=self.dir + "/bin:" + os.environ["PATH"], HOME=self.dir + "/home", **env)
        for name in {"ANDROID_HOME", "ANDROID_SDK_ROOT", "ANDROID_SERIAL", "XCODE_APP"} & set(env) - given:
            del env[name]
        os.makedirs(env["HOME"], exist_ok=True)
        done = subprocess.run(["/bin/bash", LAUNCHER, *args], cwd=cwd or self.project, env=env, capture_output=True, text=True, stdin=subprocess.DEVNULL)
        if refused:
            self.assertNotEqual(done.returncode, 0, done.stdout)
            self.assertIn(refused, done.stderr)
        else:
            self.assertEqual(done.returncode, 0, done.stderr)
        return done

    def request(self, flags=FLAGS, line=KEY + "/A.storyboard\n"):
        self.write("my project/build/flutter_container/.state/storyboards/%s/A.storyboard" % KEY, "<document/>")
        self.write("my project/build/flutter_container/.state/storyboards/%s/flags" % KEY, flags)
        self.write("list", line)

    def test_the_container_sees_the_project_and_xcode_only(self):
        self.launch("test", "//...")
        (run,) = [c for c in self.read("calls").split("\n") if c.startswith("run ")]
        mounts = [a.split(" -")[0] for a in run.split(" -v ")[1:]]
        name = run.split("--name ")[1].split(" ")[0]
        self.assertEqual(mounts, ["%s/Xcode.app:/opt/Xcode.app:ro" % self.dir, "%s:%s" % (self.project, self.project), name + ":/cache"])
        self.assertIn("--cap-drop=ALL --security-opt=no-new-privileges", run)
        self.assertIn("-w %s %s bazel test //..." % (self.project, name), self.read("calls"))

    def sdk(self):
        os.makedirs(self.dir + "/sdk/platforms")
        adb = self.write("sdk/platform-tools/adb", '''#!/bin/bash
printf '%s\\n' "$*" >> "$TEST/adb"
case "$1" in devices) printf 'List\\nemulator-5554\\t'; if [ -e "$TEST/adb runs" ] || [ "$(grep -c devices "$TEST/adb")" -gt 2 ]; then echo device; else echo offline; fi ;; install*) shift 2; cat "$@" >> "$TEST/installed" ;; esac
''')
        os.chmod(adb, 0o755)
        return self.dir + "/sdk"

    def test_android(self):
        for name in ("a_base.apk", "a_split_dart.apk"):
            self.write("my project/build/flutter_container/a/" + name, name + "\n")
        self.write("app", "android\na\ncom.example.a\na_base.apk\na_split_dart.apk\n")
        self.launch("run", "//:a", ANDROID_HOME=self.sdk())
        self.assertIn("/sdk:/opt/android-sdk:ro", self.read("calls"))
        self.assertEqual(self.read("installed"), "a_base.apk\na_split_dart.apk\n")
        self.assertIn("monkey -p com.example.a ", self.read("adb"))
        self.assertNotIn(self.project, self.read("adb"), "adb was given a path that the container can change")

    def test_strange_apps_are_refused(self):
        sdk = self.sdk()
        for about, word in (("android\n../a\ncom.a.b\nx.apk\n", "app"), ("android\na\ncom.a; id\nx.apk\n", "application"),
                            ("android\na\ncom.a.b\n../x.apk\n", "APK"), ("android\na\ncom.a.b\n-x.apk\n", "APK"), ("sh\na\n", "system")):
            self.write("app", about)
            self.launch("run", "//:a", refused="strange " + word, ANDROID_HOME=sdk)
        self.assertFalse(os.path.exists(self.dir + "/adb"))

    def test_web(self):
        self.write("app", "web\na\n")
        self.launch("run", "//:a")
        self.assertEqual(self.read("opened"), "http://127.0.0.1:32768/\n")
        self.assertIn(" -p 127.0.0.1::7357 ", self.read("calls"))

    def bundle(self, path, id, program="a"):
        self.write(path + "/Contents/Info.plist", "CFBundleIdentifier=%s\nCFBundleExecutable=%s\n" % (id, program))
        os.makedirs(os.path.join(self.dir, path, "Contents/MacOS"), exist_ok=True)
        with open(os.path.join(self.dir, path, "Contents/MacOS/a"), "wb") as f:
            f.write(b"\xcf\xfa\xed\xfe...")
        return path + "/Contents/"

    def mac_app(self, id="com.example.a"):
        app = self.bundle("my project/build/flutter_container/a.app", id)
        self.bundle(app + "PlugIns/b.appex", id + ".b")
        self.bundle(app + "Frameworks/c.framework/XPCServices/d.XPC", id + ".d")
        for name in ("Resources/run.command", "Frameworks/c.framework/c", "Resources/plain.bundle/x"):
            os.chmod(self.write(app + name, "#!/bin/sh\n"), 0o755)
        with open(os.path.join(self.dir, app, "Frameworks/e.dylib"), "wb") as f:
            f.write(b"\xcf\xfa\xed\xfe...")
        self.write("app", "macos\na.app\n")
        self.write("entitlements", "app-sandbox")
        return app

    def test_macos(self):
        self.mac_app()
        self.launch("run", "//:a")
        (copy,) = self.read("opened").split()
        self.assertTrue(copy.startswith(self.dir + "/home/Library/Caches/flutter-container/"), copy)
        signed = [line.split(" ") for line in self.read("signed").strip().split("\n")]
        self.assertEqual({(os.path.basename(s[-1]), "--entitlements" in s) for s in signed},
                         {("a.app", True), ("c.framework", False), ("d.XPC", False), ("b.appex", False), ("e.dylib", False)})
        order = [os.path.basename(s[-1]) for s in signed]
        self.assertEqual(order[-1], "a.app")
        self.assertLess(order.index("d.XPC"), order.index("c.framework"))
        self.assertNotIn(self.project, self.read("signed"), "the container can change what is signed")
        self.assertIn("=flutter-container.com.example.a\n", self.read(copy + "/Contents/Info.plist"))
        # Nothing but the app's own program can be started, and all but the app's own folder is marked as a download.
        inside = [os.path.join(d, f) for d, folders, names in os.walk(copy) for f in folders + names]
        self.assertEqual([f for f in inside if os.path.isfile(f) and os.access(f, os.X_OK)], [copy + "/Contents/MacOS/a"])
        self.assertEqual(set(self.read("marks").strip().split("\n")), set(inside))

    def refuse_mac_app(self, refused, change, **about):
        app = os.path.join(self.dir, self.mac_app(**about))
        change(app)
        self.launch("run", "//:a", refused=refused)
        self.assertFalse(os.path.exists(self.dir + "/opened"))
        shutil.rmtree(app)

    def test_strange_macos_apps_are_refused(self):
        self.refuse_mac_app("strange bundle identifier", lambda app: None, id="a; id")
        self.refuse_mac_app("leads out of it", lambda app: os.symlink("../../../../secret", app + "MacOS/link"))
        self.refuse_mac_app("Contents/Library", lambda app: os.makedirs(app + "library/LaunchAgents"))
        self.refuse_mac_app("Contents/Library", lambda app: os.makedirs(app + "PlugIns/b.appex/Contents/Library"))
        self.refuse_mac_app("no program of macOS", lambda app: self.write(app + "MacOS/a", "#!/bin/sh\n"))
        self.refuse_mac_app("no program of macOS", lambda app: self.bundle(app[:-10], "a.f", "b"))
        for program in ("../a", ".a", ""):
            self.refuse_mac_app("strange program", lambda app: self.bundle(app[:-10], "a.f", program))
        for key in ("CFBundleExecutable-macos", "CFBundleIdentifier-macos"):
            self.refuse_mac_app("strange Info.plist", lambda app: self.write(
                app + "Info.plist", "CFBundleIdentifier=a.b\nCFBundleExecutable=a\n%s=c.d\n" % key))
        self.refuse_mac_app("one file under two names", lambda app: os.link(app + "MacOS/a", app + "Resources/tool"))
        self.refuse_mac_app("is not in the sandbox", lambda app: self.write("entitlements", ""))

    def test_a_folder_that_cannot_be_read_hides_nothing(self):
        app = self.mac_app()
        os.makedirs(os.path.join(self.dir, app, "PlugIns/b.appex/Contents/Library/LaunchAgents"))

        def unreadable(entry):
            if entry.name.endswith("b.appex/Contents"):
                entry.mode = 0o311
            return entry
        with tarfile.open(self.dir + "/stream", "w") as tar:
            tar.add(os.path.join(self.dir, app, ".."), "./a.app", filter=unreadable)
        for _ in range(2):  # what is left of the first does not stop the second
            self.launch("run", "//:a", refused="Contents/Library")
        self.assertFalse(os.path.exists(self.dir + "/opened"))

    def test_the_container_cannot_change_the_mac_s_tools(self):
        sdk = self.sdk()
        self.launch("test", "//...", refused="move it out", ANDROID_HOME=sdk, FLUTTER_CONTAINER_ROOT=self.dir)
        if os.path.exists(self.dir.upper()):  # the disk does not tell the two apart
            self.launch("test", "//...", refused="move it out", ANDROID_HOME=sdk.upper(), FLUTTER_CONTAINER_ROOT=self.dir)
        os.rename(self.dir + "/Xcode.app", self.project + "/Xcode.app")
        self.launch("test", "//...", refused="move it out", XCODE_APP=self.project + "/Xcode.app")
        self.assertNotIn("run -d", self.read("calls"))

    def test_the_server_of_adb_goes_as_it_came(self):
        self.write("my project/build/flutter_container/a/a.apk", "a")
        self.write("app", "android\na\ncom.example.a\na.apk\n")
        sdk = self.sdk()
        self.write("adb runs", "")
        self.launch("run", "//:a", ANDROID_HOME=sdk)
        self.assertNotIn("kill-server", self.read("adb"))
        os.remove(self.dir + "/adb runs")
        self.launch("run", "//:a", ANDROID_HOME=sdk)
        self.assertEqual(self.read("adb").strip().split("\n")[-1], "kill-server")

    def test_without_xcode(self):
        os.remove(self.dir + "/Xcode.app/Contents/version.plist")
        self.launch("test", "//...")
        self.assertNotIn("/opt/Xcode.app", self.read("calls"))
        self.launch("storyboards", refused="no Xcode")

    def test_storyboards(self):
        self.request()
        self.launch("storyboards")
        self.assertEqual(self.read("my project/.flutter_container/storyboards/%s/A.storyboardc/Info.plist" % KEY), "made\n")
        self.assertFalse(os.path.exists(self.project + "/build/flutter_container/.state/storyboards/" + KEY))
        self.assertNotIn(self.project, self.read("xcrun"), "Xcode was given a path that the container can change")

    def test_storyboards_without_flags(self):
        self.request(flags="")
        self.launch("storyboards")

    def test_strange_requests_are_refused(self):
        for line in ("a b/A.storyboard", "../%s/A.storyboard" % KEY, KEY + "/../A.storyboard", KEY + "/--x.storyboard", KEY + "/A.sh"):
            self.request(line=line + "\n")
            self.launch("storyboards", refused="strange storyboard")
        for flags in ("--compile\n/tmp/x\n", "--module\n--compile\n", "--module\n/tmp/x\n"):
            self.request(flags=flags)
            self.launch("storyboards", refused="strange flag")
        self.assertFalse(os.path.exists(self.dir + "/xcrun"))

    def test_nothing_to_compile(self):
        self.write("list", "")
        self.launch("storyboards", refused="build the app first")

    def test_the_container_does_not_choose_the_project(self):
        # Its MODULE.bazel deleted below another module, and a folder replaced by a link to one.
        self.write("outer/MODULE.bazel", "")
        os.makedirs(self.dir + "/outer/inner")
        self.launch("test", "//...", cwd=self.dir + "/outer/inner", refused="no MODULE.bazel in")
        os.symlink(self.dir + "/outer", self.project + "/link")
        self.launch("test", "//...", cwd=self.project + "/link", refused="through a link", PWD=self.project + "/link")
        self.assertNotIn("run ", self.read("calls") if os.path.exists(self.dir + "/calls") else "")

    def test_the_home_folder_is_not_mounted(self):
        self.write("home/MODULE.bazel", "")
        self.launch("test", "//...", cwd=self.dir + "/home", refused="too much")


if __name__ == "__main__":
    unittest.main()
