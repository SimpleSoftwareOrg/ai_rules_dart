#!/usr/bin/env python3
"""hooks_ws.py OUT REPO: REPO's e2e/build_hooks without its Android half (code assets from build hooks: sqlite3 from pub,
native_add and native_link as pub `path:` packages of the hub). The app prints on every build
`rdf-hook mark=<naMark()> add=<add(2, 3)> times=<Factor(6).times(7)>`, so a hot reload of an edit of the path package
native_add (lib/native_add.dart, `naMark`) and the code assets after a restart show in the log."""
import re, shutil, sys
out, repo = sys.argv[1:3]; src = f"{repo}/rules_flutter/e2e/build_hooks"
shutil.rmtree(out, ignore_errors=True)
shutil.copytree(src, out, ignore=shutil.ignore_patterns("android", "android_model.json", "MODULE.bazel.lock", "bazel-*"))
def edit(path, f):
    p = f"{out}/{path}"; s = open(p).read(); n = f(s); assert n != s, path; open(p, "w").write(n)
def module(s):
    s = s.replace('path = "../.."', f'path = "{repo}/rules_flutter"').replace('path = "../../../rules_dart"', f'path = "{repo}/rules_dart"')
    s = re.sub(r'bazel_dep\(name = "(rules_android_ndk|rules_kotlin|rules_java)".*\n', "", s)
    s = re.sub(r'archive_override\(\n    module_name = "rules_android_ndk",.*?\n\)\n', "", s, flags=re.S)
    s = s[:s.index("android_ndk_repository_extension = ")]
    return s
edit("MODULE.bazel", module)
def build(s):
    s = re.sub(r'load\("@android_model.*\n|load\("@rules_flutter//flutter:android.bzl.*\n', "", s)
    s = re.sub(r'# The app\'s Android side.*?\n\)\n', "", s, flags=re.S)
    s = re.sub(r'# The debug app for an x86_64 emulator.*?flutter_android_apk_test\(.*?\n\)\n', "", s, flags=re.S)
    assert "android" not in s.replace("Android", ""), s
    return s
edit("BUILD.bazel", build)
edit(".bazelrc", lambda s: s + "\ncommon --lockfile_mode=off\nbuild --disk_cache=\n")
edit("native_add/lib/native_add.dart", lambda s: s + "\n/// The marker a hot reload of this path package changes.\nString naMark() => 'na0';\n")
open(f"{out}/lib/main.dart", "w").write("""import 'package:flutter/material.dart';
import 'package:native_add/native_add.dart';
import 'package:native_link/native_link.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  runApp(const MaterialApp(home: Hooks()));
}

class Hooks extends StatelessWidget {
  const Hooks({super.key});

  @override
  Widget build(BuildContext context) {
    String line;
    try {
      line = 'mark=${naMark()} add=${add(2, 3)} times=${const Factor(6).times(7)} sqlite=${sqlite3.version.libVersion}';
    } on Object catch (e) {
      line = 'mark=${naMark()} error=${'$e'.replaceAll('\\n', ' ')}';
    }
    // ignore: avoid_print
    print('rdf-hook $line');
    return Scaffold(body: Center(child: Text(line)));
  }
}
""")
compile(open(f"{out}/BUILD.bazel").read(), "BUILD.bazel", "exec")
print(open(f"{out}/MODULE.bazel").read()[-600:])
