"""drop_gsi.py WS: google_sign_in out of an e2e/ios_pods copy (pubspec, BUILD deps, lib/main.dart)."""
import re, sys

ws = sys.argv[1]


def sub(rel, pat, rep="", flags=0):
    p = ws + "/" + rel
    t = open(p).read()
    t2 = re.sub(pat, rep, t, flags=flags)
    assert t2 != t, (rel, pat)
    open(p, "w").write(t2)


sub("pubspec.yaml", r"\n  google_sign_in: [^\n]*")
sub("BUILD.bazel", r'\n        "@deps//:google_sign_in",')
sub("lib/main.dart", r"\nimport 'package:google_sign_in/google_sign_in.dart';")
sub("lib/main.dart", r"  await _probe\('google_sign_in'.*?\n  \}\);\n", flags=re.S)
