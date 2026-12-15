#!/usr/bin/env python3
"""ap_ws.py OUT N: on top of loop_ws.py's OUT (e2e/stock_dev_loop, Linux + web), an app whose pubspec uses every asset feature:
resolution variants (1.5x/2.0x/3.0x, a variant without a main file, a nested folder that is not declared), names with a space
and a non-ASCII letter, a hidden file, nested folders declared on their own, one file entry, platform- and flavor-conditioned
entries, N files through an asset transformer (path package lab_tx) and one file through two transformers in a row, fonts with
weights and styles (own and a package's), a path package (lab_assets, from the hub) with assets + variants, fonts and a shader,
and its lib/ files named from the app (`packages/lab_assets/...`). l10n: more locales (pt, pt_BR, zh_Hant_TW, es with missing
messages), plural/select/placeholders/escaping and options (header, nullable-getter, use-escaping, untranslated file,
preferred-supported-locales, synthetic-package: false), formatter options in analysis_options.yaml.
Targets added: app_flutter_alpha / app_linux_alpha (flavor alpha)."""
import os, re, struct, sys, zlib
out, n = sys.argv[1], int(sys.argv[2])

def w(rel, data):
    p = f"{out}/{rel}"; os.makedirs(os.path.dirname(p), exist_ok=True)
    open(p, "wb" if isinstance(data, bytes) else "w").write(data)

def png(r, g, b):
    def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(bytes([0, r, g, b]))) + chunk(b"IEND", b"")

def edit(rel, f):
    p = f"{out}/{rel}"; s = open(p).read(); t = f(s); assert t != s, rel; open(p, "w").write(t)

# --- the app's own files
for i, d in enumerate(["", "1.5x/", "2.0x/", "3.0x/"]): w(f"images/{d}logo.png", png(10 * i, 20, 30))
w("images/2.0x/ghost.png", png(1, 2, 3))                    # variant without a main file
w("images/icon.png", png(4, 5, 6)); w("images/3.0x/icon.png", png(7, 8, 9))
w("images/sub/deep.png", png(9, 9, 9))                      # nested, not declared: stock leaves it out
w("assets/2.0x/a.txt", "asset a at 2x\n")                    # a variant of a text asset
w("assets/nested/n.txt", "nested, not declared\n")
w("assets/hello world.txt", "a name with a space\n"); w("assets/ünicode-é.txt", "a non-ASCII name\n")
w("data/a.json", '{"a": 1}\n'); w("data/.hidden.txt", "hidden\n")
w("data/nested/b.json", '{"b": 2}\n'); w("data/nested/deeper/c.json", '{"c": 3}\n')
w("misc/single.txt", "one file entry\n"); w("misc/chain.txt", "chain\n")
for p in ("linux", "web", "android"): w(f"cond/platform_{p}.txt", f"only on {p}\n")
w("cond/flavor_alpha/f.txt", "flavor alpha\n"); w("cond/flavor_beta.txt", "flavor beta\n")
for i in range(n): w(f"tx/t{i:03d}.txt", f"transformed asset {i}\n" * 20)
font = open(f"{out}/fonts/Hello.ttf", "rb").read()
for k in ("Regular", "Bold", "Italic"): w(f"fonts/LabFont-{k}.ttf", font + k.encode())

# --- package lab_assets (path, from the hub: no BUILD file)
w("packages/lab_assets/pubspec.yaml", """name: lab_assets
publish_to: none
version: 0.0.1
environment:
  sdk: ^3.13.5
dependencies:
  flutter:
    sdk: flutter
flutter:
  assets:
    - assets/pkg/
  fonts:
    - family: PkgFont
      fonts:
        - asset: fonts/pkg_regular.ttf
        - asset: fonts/pkg_bold.ttf
          weight: 700
  shaders:
    - shaders/pkg.frag
""")
w("packages/lab_assets/lib/lab_assets.dart", "/// A package with assets.\nconst String labAssets = 'lab_assets';\n")
w("packages/lab_assets/lib/bundled/x.txt", "a file under lib/, named from the app\n")
w("packages/lab_assets/lib/fonts/pkgvia.ttf", font + b"via")
w("packages/lab_assets/assets/pkg/p.png", png(50, 60, 70)); w("packages/lab_assets/assets/pkg/2.0x/p.png", png(51, 61, 71))
w("packages/lab_assets/assets/pkg/q.txt", "package asset q\n")
w("packages/lab_assets/fonts/pkg_regular.ttf", font + b"pr"); w("packages/lab_assets/fonts/pkg_bold.ttf", font + b"pb")
w("packages/lab_assets/shaders/pkg.frag", "#include <flutter/runtime_effect.glsl>\nuniform float uT;\nout vec4 fragColor;\nvoid main() {\n  fragColor = vec4(uT, 0.25, 0.75, 1.0);\n}\n")

# --- package lab_tx: the transformer (`dart run lab_tx` for stock, //packages/lab_tx for the rules)
w("packages/lab_tx/pubspec.yaml", "name: lab_tx\npublish_to: none\nversion: 0.0.1\nenvironment:\n  sdk: ^3.13.5\n")
w("packages/lab_tx/bin/lab_tx.dart", r"""import 'dart:io';

/// Upper-cases the input and appends a line with its tag and the build mode, as an asset transformer.
void main(List<String> args) {
  String? input, output;
  var tag = '';
  for (final String a in args) {
    if (a.startsWith('--input=')) input = a.substring(8);
    if (a.startsWith('--output=')) output = a.substring(9);
    if (a.startsWith('--tag=')) tag = a.substring(6);
  }
  final String text = File(input!).readAsStringSync();
  final String mode = Platform.environment['FLUTTER_BUILD_MODE'] ?? 'none';
  File(output!).writeAsStringSync('${text.toUpperCase()}# lab_tx tag=$tag mode=$mode\n');
}
""")
w("packages/lab_tx/BUILD.bazel", 'load("@rules_dart//dart:defs.bzl", "dart_binary")\n\ndart_binary(\n    name = "lab_tx",\n    main = "bin/lab_tx.dart",\n    visibility = ["//visibility:public"],\n)\n')

# --- pubspec
def pubspec(s):
    s = s.replace("  counter_plugin:\n    path: packages/counter_plugin\n", "  counter_plugin:\n    path: packages/counter_plugin\n  lab_assets:\n    path: packages/lab_assets\n", 1)
    s = s.replace("dev_dependencies:\n", "dev_dependencies:\n  lab_tx:\n    path: packages/lab_tx\n", 1)
    s = s.replace("  assets:\n    - assets/\n", """  assets:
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
    - path: cond/flavor_alpha/
      flavors: [alpha]
    - path: cond/flavor_beta.txt
      flavors: [beta]
    - path: tx/
      transformers:
        - package: lab_tx
          args: ['--tag=one']
    - path: misc/chain.txt
      transformers:
        - package: lab_tx
          args: ['--tag=A']
        - package: lab_tx
          args: ['--tag=B']
    - packages/lab_assets/bundled/
""", 1)
    s = s.replace("  fonts:\n    - family: Hello\n      fonts:\n        - asset: fonts/Hello.ttf\n", """  fonts:
    - family: Hello
      fonts:
        - asset: fonts/Hello.ttf
    - family: LabFont
      fonts:
        - asset: fonts/LabFont-Regular.ttf
        - asset: fonts/LabFont-Bold.ttf
          weight: 700
        - asset: fonts/LabFont-Italic.ttf
          style: italic
    - family: PkgViaApp
      fonts:
        - asset: packages/lab_assets/fonts/pkgvia.ttf
""", 1)
    return s
edit("pubspec.yaml", pubspec)

def lock(s):
    add = {"lab_assets": ('"direct main"', "packages/lab_assets"), "lab_tx": ('"direct dev"', "packages/lab_tx")}
    lines = s.split("\n"); res = []; inpk = False
    for l in lines:
        m = re.match(r"^  ([a-z0-9_]+):$", l)
        if l == "packages:": inpk = True
        elif l and not l.startswith(" "): inpk = False
        if inpk and m:
            for k in sorted(list(add)):
                if k < m.group(1):
                    d, p = add.pop(k)
                    res += [f"  {k}:", f"    dependency: {d}", "    description:", f'      path: "{p}"', "      relative: true", "    source: path", '    version: "0.0.1"']
        res.append(l)
    assert not add, add
    return "\n".join(res)
edit("pubspec.lock", lock)

# --- l10n
edit("l10n.yaml", lambda s: s + """untranslated-messages-file: untranslated.json
nullable-getter: false
header: "// lab: a header line from l10n.yaml"
use-escaping: true
preferred-supported-locales: [de]
synthetic-package: false
""")
en = """{
  "@@locale": "en",
  "appTitle": "Counter",
  "@appTitle": {"description": "The title of the app"},
  "genMark": "gen0",
  "@genMark": {"description": "The marker a hot reload of the generated source changes"},
  "itemCount": "{count, plural, =0{no items} =1{one item} other{{count} items}}",
  "@itemCount": {"placeholders": {"count": {"type": "int", "format": "compact"}}},
  "pronoun": "{gender, select, male{he} female{she} other{they}}",
  "@pronoun": {"placeholders": {"gender": {"type": "String"}}},
  "dated": "Today is {date} and you owe {amount}",
  "@dated": {"placeholders": {"date": {"type": "DateTime", "format": "yMMMd"}, "amount": {"type": "double", "format": "currency", "optionalParameters": {"decimalDigits": 2, "name": "EUR"}}}},
  "escaped": "Braces '{' and '}' and a quote ''",
  "untranslatedOnly": "only in English"
}
"""
w("lib/l10n/app_en.arb", en)
w("lib/l10n/app_de.arb", '{\n  "@@locale": "de",\n  "appTitle": "Zähler",\n  "genMark": "gen0-de",\n  "itemCount": "{count, plural, =0{keine} =1{ein Eintrag} other{{count} Einträge}}",\n  "pronoun": "{gender, select, male{er} female{sie} other{sie}}",\n  "dated": "Heute ist {date}, Sie schulden {amount}",\n  "escaped": "Klammern \'{\' und \'}\'",\n  "untranslatedOnly": "nur Englisch?"\n}\n')
w("lib/l10n/app_pt.arb", '{\n  "@@locale": "pt",\n  "appTitle": "Contador",\n  "genMark": "gen0-pt"\n}\n')
w("lib/l10n/app_pt_BR.arb", '{\n  "appTitle": "Contador (BR)",\n  "genMark": "gen0-pt-BR"\n}\n')
w("lib/l10n/app_zh.arb", '{\n  "@@locale": "zh",\n  "appTitle": "\u8ba1\u6570\u5668",\n  "genMark": "gen0-zh-base"\n}\n')  # the fallback zh_Hant_TW needs
w("lib/l10n/app_zh_Hant_TW.arb", '{\n  "appTitle": "計數器",\n  "genMark": "gen0-zh"\n}\n')
w("lib/l10n/app_es.arb", '{\n  "@@locale": "es",\n  "appTitle": "Contador",\n  "genMark": "gen0-es"\n}\n')
edit("lib/main.dart", lambda s: s.replace("AppLocalizations.of(context)!", "AppLocalizations.of(context)"))  # nullable-getter: false
edit("analysis_options.yaml",lambda s: s + "\nformatter:\n  page_width: 100\n  trailing_commas: preserve\n")

# --- BUILD
def build(s):
    s = s.replace('glob(["assets/**", "fonts/**", "shaders/**"])', 'glob(["assets/**", "fonts/**", "shaders/**", "images/**", "data/**", "misc/**", "cond/**", "tx/**"])')
    s = s.replace('        "//packages/counter_plugin",\n', '        "//packages/counter_plugin",\n        "@deps//:lab_assets",\n')
    tx = '    asset_transformers = {"//packages/lab_tx": "lab_tx"},\n'
    s = re.sub(r'(\n    name = "(app_flutter|web|web_js|project_files_test)",\n)', lambda m: m.group(1) + tx, s)
    app = re.search(r'flutter_application\(\n    name = "app_flutter",\n.*?\n\)\n', s, re.S).group(0)
    alpha = app.replace('name = "app_flutter",', 'name = "app_flutter_alpha",\n    flavor = "alpha",')
    t = re.search(r'flutter_test\(\n    name = "project_files_test",\n.*?\n\)\n', s, re.S).group(0)
    full = t.replace('name = "project_files_test",', 'name = "tester_full_test",').replace('        "@deps//:flutter",\n', '        "//packages/counter_lib",\n        "@deps//:lab_assets",\n        "@deps//:flutter",\n', 1)
    assert full != t and "lab_assets" in full
    s += "\n# lab: project_files_test with the app's packages in deps.\n" + full
    return s + "\n# lab: the same app with `--flavor alpha`.\n" + alpha + """
flutter_linux_bundle(
    name = "app_linux_alpha",
    application = ":app_flutter_alpha",
    runner = ":linux_runner",
    target_compatible_with = ["@platforms//os:linux"],
)
"""
edit("BUILD.bazel", build)
compile(open(f"{out}/BUILD.bazel").read(), "BUILD.bazel", "exec")
for t in ("app_flutter", "web", "web_js", "app_flutter_alpha"):
    assert re.search(rf'name = "{t}",\n(    flavor = "alpha",\n)?    asset_transformers', open(f"{out}/BUILD.bazel").read()), t
