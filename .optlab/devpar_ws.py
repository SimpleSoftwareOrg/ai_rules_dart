#!/usr/bin/env python3
"""devpar_ws.py W: turns the loop_ws.py + webdbg_ws.py workspace into the dev-parity fixture. `app_flutter` (and so `app_linux`)
gets what flutter_dev must hand to the stock tool: `main = "lib/main_dev.dart"` (a second entry point; lib/main.dart stays),
`flavor = "dev"`, `defines` (one value with a comma) and a `defines_files` JSON file; the pubspec gets an asset directory for the
`dev` flavor only. `web_js` gets the same main and defines plus `web_defines` for an `{{RDF_WEB}}` placeholder in web/index.html.
On every build the app prints `rdf-mark ... diag=entry=<dev|main> def=.. file=.. comma=.. appFlavor=.. envFlavor=.. buildName=..
asset=<text of the flavor-only asset|missing>`."""
import json, re, sys
w = sys.argv[1]
def edit(path, f):
    p = f"{w}/{path}"; s = open(p).read(); n = f(s); assert n != s, path; open(p, "w").write(n)
open(f"{w}/lib/diag.dart", "w").write("""import 'package:flutter/services.dart';

/// Which entry point ran: lib/main_dev.dart sets it.
String entry = 'main';
String flavorAsset = '?';
String assetA = '?';
const String _def = String.fromEnvironment('RDF_DEF', defaultValue: '-');
const String _file = String.fromEnvironment('RDF_FILE', defaultValue: '-');
const String _comma = String.fromEnvironment('RDF_COMMA', defaultValue: '-');
const String _envFlavor = String.fromEnvironment('FLUTTER_APP_FLAVOR', defaultValue: '-');
const String _buildName = String.fromEnvironment('FLUTTER_BUILD_NAME', defaultValue: '-');

String diag() => 'entry=$entry def=$_def file=$_file comma=$_comma appFlavor=$appFlavor envFlavor=$_envFlavor '
    'buildName=$_buildName asset=$flavorAsset a=$assetA';

Future<void> loadDiagAssets() async {
  try {
    flavorAsset = (await rootBundle.loadString('assets/dev/only.txt')).trim();
  } on Object {
    flavorAsset = 'missing';
  }
  try {
    assetA = (await rootBundle.loadString('assets/a.txt', cache: false)).trim();
  } on Object {
    assetA = 'missing';
  }
}
""")
open(f"{w}/lib/main_dev.dart", "w").write("""import 'diag.dart';
import 'main.dart' as app;

void main() {
  entry = 'dev';
  app.main();
}
""")
edit("lib/main.dart", lambda s: s.replace("void main() {\n  runApp(const MyApp());\n}",
    "void main() {\n  WidgetsFlutterBinding.ensureInitialized();\n  loadDiagAssets().whenComplete(() => runApp(const MyApp()));\n}", 1)
    .replace("import 'l10n/app_localizations.dart';", "import 'diag.dart';\nimport 'l10n/app_localizations.dart';", 1)
    .replace("registered=${CounterPlugin.registered} native=$_native',", "registered=${CounterPlugin.registered} native=$_native diag=${diag()}',", 1))
edit("pubspec.yaml", lambda s: s.replace("  assets:\n    - assets/\n", "  assets:\n    - assets/\n    - path: assets/dev/\n      flavors:\n        - dev\n", 1))
import os; os.makedirs(f"{w}/assets/dev", exist_ok=True); open(f"{w}/assets/dev/only.txt", "w").write("devasset\n")
open(f"{w}/defs.json", "w").write(json.dumps({"RDF_FILE": "file"}) + "\n")
def build(s):
    a = s.index('    name = "app_flutter",'); b = s.index("\n)\n", a)
    blk = s[a:b].replace('    main = "lib/main.dart",\n', '    main = "lib/main_dev.dart",\n    flavor = "dev",\n'
        '    defines = ["RDF_DEF=attr", "RDF_COMMA=a,b"],\n    defines_files = ["defs.json"],\n', 1)
    assert "main_dev" in blk, "app_flutter main"; s = s[:a] + blk + s[b:]
    a = s.index('    name = "web_js",'); b = s.index("\n)\n", a)
    blk = s[a:b].replace('    package_name = "counter",\n', '    package_name = "counter",\n    main = "lib/main_dev.dart",\n'
        '    defines = ["RDF_DEF=attr", "RDF_COMMA=a,b", "RDF_FILE=file"],\n    web_defines = {"RDF_WEB": "webval"},\n', 1)
    assert "web_defines" in blk, "web_js"; return s[:a] + blk + s[b:]
edit("BUILD.bazel", build)
edit("web/index.html", lambda s: s.replace('  <meta charset="UTF-8">\n', '  <meta charset="UTF-8">\n  <meta name="rdf-web" content="{{RDF_WEB}}">\n', 1))
compile(open(f"{w}/BUILD.bazel").read(), "BUILD.bazel", "exec")
s = open(f"{w}/BUILD.bazel").read(); print(s[s.index('name = "app_flutter"') - 20:s.index('name = "app_flutter"') + 700])
