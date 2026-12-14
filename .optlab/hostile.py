"""hostile.py DIR FILES: Dart files whose directives spell existing, missing and escaping targets in every odd way, from a fixed seed."""
import os, random, sys
d, n = sys.argv[1], int(sys.argv[2]); rnd = random.Random(4)
dirs = ["", "lib", "lib/src", "lib/src/deep", "p/lib", "p/lib/lib/x", "test", "bin/a b"]
for x in dirs: os.makedirs(os.path.join(d, x), exist_ok=True)
for x in dirs:
    for f in ("b.dart", "x.dart"): open(os.path.join(d, x, f), "w").write("// target\n")
seg = ["..", "..", ".", "", "", "lib", "src", "deep", "p", "x", "a b", "a%20b", "%2e%2e", "%2E", "%2F", "%5C", "..%2F..", "etc", "x.dart", "b.dart", "gone.dart", "%", "%zz", "\u00e9"]
pre = [""] * 12 + ["/", "//", "///", "\\", "\\\\", "package:", "package:p/", "package:p//", "package:./p/", "package:/", "dart:", "file:", "file://", "file:///", "FILE:///", "org-dartlang-root:///", "http://h/", "data:,", "C:/", "c:\\", os.path.abspath(d) + "/"]
suf = [""] * 10 + ["?q", "#f", "?", "#", "?a//b", "#a//b", "/", "//", " "]
end = ["b.dart", "x.dart", "gone.dart", ""]
def uri():
    u = rnd.choice(pre) + "".join(rnd.choice(seg) + rnd.choice(["/", "/", "/", "/", "//", "\\"]) for _ in range(rnd.randrange(0, 6))) + rnd.choice(end) + rnd.choice(suf)
    return u.replace("'", "").replace("$", "")
for i in range(n):
    lines = []
    for _ in range(25):
        u = uri().replace("\\", "\\\\"); k = rnd.random()
        lines.append(f"import '{u}';" if k < .6 else f"export '{u}';" if k < .8 else f"import 'b.dart' if (dart.library.io) '{u}';" if k < .9 else f"part '{u}';")
    lines.sort(key=lambda s: s.startswith("part")); open(os.path.join(d, rnd.choice(dirs), f"h{i}.dart"), "w").write("\n".join(lines) + "\n")
