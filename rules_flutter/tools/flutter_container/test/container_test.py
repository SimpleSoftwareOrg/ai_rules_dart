"""Tests of `container build` with a stand-in for Bazel. Run by image_test.py in the image."""
import os
import subprocess
import tempfile
import unittest

BAZEL = r'''#!/bin/bash
case "$1" in
  query) echo "rdf_site rule ${@: -1}" ;;
  info) pwd ;;
  cquery) echo made ;;
esac
'''


class ContainerTest(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        os.chdir(d.name)
        self.env = dict(os.environ, FLUTTER_CONTAINER_PROJECT=d.name, PATH=d.name + "/bin:" + os.environ["PATH"])
        os.makedirs("made")
        self.write("made/index.html", "1")
        os.makedirs("bin")
        os.chmod(self.write("bin/bazel", BAZEL), 0o755)

    def write(self, path, text):
        with open(path, "w") as f:
            f.write(text)
        return path

    def container(self, *args):
        return subprocess.run(["container", *args], env=self.env, check=True, capture_output=True, text=True).stdout

    def test_a_target_has_any_name(self):
        for name in ("app", "site", "new", "storyboards", ".state", "app"):
            self.container("build", "//:" + name)
            self.assertEqual(self.container("app"), "web\n%s\n" % name.lstrip("."))
            self.assertTrue(os.path.isfile("build/flutter_container/%s/index.html" % name.lstrip(".")), name)

    def test_what_an_older_version_left(self):
        os.makedirs("build/flutter_container")
        self.write("build/flutter_container/app", "web\napp\n")
        self.container("build", "//:app")
        self.assertTrue(os.path.isfile("build/flutter_container/app/index.html"))


if __name__ == "__main__":
    unittest.main()
