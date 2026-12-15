#!/usr/bin/env python3
"""aa_ws.py PROJECT REPO: e2e/android_template (Flutter 3.50.1) in place, with the asset features that need no change of the
lock (no new package): resolution variants (1.5x/2.0x/3.0x, a variant without a main file, an undeclared nested folder), a text
asset with a 2.0x variant, names with a space and a non-ASCII letter, a hidden file, a nested folder declared on its own, one
file entry, platform-conditioned entries (android/linux/web), fonts with weights and styles, two shaders (one with an include
of its own), and `pubspec_srcs` on //:app."""
import os, struct, sys, zlib
out, repo = sys.argv[1:3]

def w(rel, data):
    p = f"{out}/{rel}"; os.makedirs(os.path.dirname(p), exist_ok=True)
    open(p, "wb" if isinstance(data, bytes) else "w").write(data)

def png(r, g, b):
    def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(bytes([0, r, g, b]))) + chunk(b"IEND", b"")

def edit(rel, f):
    p = f"{out}/{rel}"; s = open(p).read(); t = f(s); assert t != s, rel; open(p, "w").write(t)

for i, d in enumerate(["", "1.5x/", "2.0x/", "3.0x/"]): w(f"images/{d}logo.png", png(10 * i, 20, 30))
w("images/2.0x/ghost.png", png(1, 2, 3)); w("images/icon.png", png(4, 5, 6)); w("images/3.0x/icon.png", png(7, 8, 9))
w("images/sub/deep.png", png(9, 9, 9))
w("assets/a.txt", "asset a\n"); w("assets/2.0x/a.txt", "asset a at 2x\n"); w("assets/nested/n.txt", "nested, not declared\n")
w("assets/hello world.txt", "a name with a space\n"); w("assets/ünicode-é.txt", "a non-ASCII name\n")
w("data/a.json", '{"a": 1}\n'); w("data/.hidden.txt", "hidden\n"); w("data/nested/b.json", '{"b": 2}\n'); w("data/nested/deeper/c.json", '{"c": 3}\n')
w("misc/single.txt", "one file entry\n")
for p in ("linux", "web", "android"): w(f"cond/platform_{p}.txt", f"only on {p}\n")
font = open(f"{repo}/rules_flutter/e2e/hello_world/fonts/HelloSans-Regular.ttf", "rb").read()
for k in ("Regular", "Bold", "Italic"): w(f"fonts/LabFont-{k}.ttf", font + k.encode())
w("shaders/wave.frag", "#include <flutter/runtime_effect.glsl>\nuniform vec2 uSize;\nout vec4 fragColor;\nvoid main() {\n  vec2 uv = FlutterFragCoord().xy / uSize;\n  fragColor = vec4(uv, 0.50, 1.0);\n}\n")
w("shaders/common.glsl", "vec4 labTint(float t) { return vec4(t, 0.25, 0.75, 1.0); }\n")
w("shaders/tint.frag", "#include <flutter/runtime_effect.glsl>\n#include \"common.glsl\"\nuniform float uT;\nout vec4 fragColor;\nvoid main() {\n  fragColor = labTint(uT);\n}\n")

edit("pubspec.yaml", lambda s: s.replace("  uses-material-design: true\n", """  uses-material-design: true
  assets:
    - assets/
    - images/
    - data/
    - data/nested/deeper/
    - misc/single.txt
    - path: cond/platform_linux.txt
      platforms: [linux]
    - path: cond/platform_web.txt
      platforms: [web]
    - path: cond/platform_android.txt
      platforms: [android]
  shaders:
    - shaders/wave.frag
    - shaders/tint.frag
  fonts:
    - family: LabFont
      fonts:
        - asset: fonts/LabFont-Regular.ttf
        - asset: fonts/LabFont-Bold.ttf
          weight: 700
        - asset: fonts/LabFont-Italic.ttf
          style: italic
""", 1))
edit("BUILD.bazel", lambda s: s.replace('    name = "app",\n    package_name = "android_template",\n    main = "lib/main.dart",\n',
     '    name = "app",\n    package_name = "android_template",\n    main = "lib/main.dart",\n    pubspec_srcs = glob(["assets/**", "images/**", "data/**", "misc/**", "cond/**", "fonts/**", "shaders/**"]),\n', 1))
compile(open(f"{out}/BUILD.bazel").read(), "BUILD.bazel", "exec")
