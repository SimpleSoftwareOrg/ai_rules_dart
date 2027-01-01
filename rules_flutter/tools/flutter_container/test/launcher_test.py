"""Tests of `flutter-container` with stand-ins for the engine and the commands of macOS. Run: python3 -I launcher_test.py"""
import os
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
LAUNCHER = os.path.join(HERE, "../flutter-container")
KEY = "0123456789abcdef0123456789abcdef"
FLAGS = "--minimum-deployment-target\n15.0\n--module\napp\n"
COMMANDS = {
    "uname": 'case "$1" in -s) echo Darwin ;; -m) echo arm64 ;; esac',
    "xcode-select": 'echo "$TEST/Xcode.app/Contents/Developer"',
    "plutil": "echo 27C47",
    "sw_vers": "echo 26E1",
    "shasum": "sha256sum",
    # `docker exec` runs the command here, in the folder that it names; every call is logged.
    "docker": r'''printf '%s\n' "$*" >> "$TEST/calls"
case "$1" in
  exec)
    while [ "$1" != fake ]; do if [ "$1" = -w ]; then cd "$2"; shift; fi; shift; done
    shift
    if [ "$1" = container ] && [ "$2" = storyboards ]; then cat "$TEST/list"; elif [ "$1" = container ] || [ "$1" = bazel ]; then :; else exec "$@"; fi ;;
  container) exit 1 ;;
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
        env = dict(os.environ, TEST=self.dir, PATH=self.dir + "/bin:" + os.environ["PATH"], HOME=self.dir + "/home", **env)
        os.makedirs(env["HOME"], exist_ok=True)
        done = subprocess.run(["/bin/bash", LAUNCHER, *args], cwd=cwd or self.project, env=env, capture_output=True, text=True, stdin=subprocess.DEVNULL)
        if refused:
            self.assertNotEqual(done.returncode, 0, done.stdout)
            self.assertIn(refused, done.stderr)
        else:
            self.assertEqual(done.returncode, 0, done.stderr)
        return done

    def request(self, flags=FLAGS, line=KEY + "/A.storyboard\n"):
        self.write("my project/build/flutter_container/storyboards/%s/A.storyboard" % KEY, "<document/>")
        self.write("my project/build/flutter_container/storyboards/%s/flags" % KEY, flags)
        self.write("list", line)

    def test_the_container_sees_the_project_and_xcode_only(self):
        self.launch("test", "//...")
        (run,) = [c for c in self.read("calls").split("\n") if c.startswith("run ")]
        mounts = [a.split(" -")[0] for a in run.split(" -v ")[1:]]
        name = run.split("--name ")[1].split(" ")[0]
        self.assertEqual(mounts, ["%s/Xcode.app:/opt/Xcode.app:ro" % self.dir, "%s:%s" % (self.project, self.project), name + ":/cache"])
        self.assertIn("--cap-drop=ALL --security-opt=no-new-privileges", run)
        self.assertIn("-w %s %s bazel test //..." % (self.project, name), self.read("calls"))

    def test_storyboards(self):
        self.request()
        self.launch("storyboards")
        self.assertEqual(self.read("my project/.flutter_container/storyboards/%s/A.storyboardc/Info.plist" % KEY), "made\n")
        self.assertFalse(os.path.exists(self.project + "/build/flutter_container/storyboards/" + KEY))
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
