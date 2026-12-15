#!/usr/bin/env python3
"""rel_ws.py OUT: on top of loop_ws.py's workspace (e2e/stock_dev_loop + web apps): release options.
- lib/deferred_feature.dart, imported `deferred as feature` by main.dart, loaded 3 s after start (`rdf-load`, `rdf-deferred`);
- main prints `rdf-defines {json}` of the keys of lab.env / lab.json (stock passes them with --dart-define-from-file);
- dart_defines(:lab_defines) on app_flutter; app_flutter_sdi (split_debug_info), app_flutter_obf (obfuscate + split_debug_info),
  each with a Linux bundle app_linux_sdi / app_linux_obf on the same runner."""
import re, sys
out = sys.argv[1]
def edit(path, f):
    p = f"{out}/{path}"; s = open(p).read(); n = f(s); assert n != s, path; open(p, "w").write(n)

ENV = """# lab defines, .env form
E_PLAIN=hello
E_DQ="double quoted"
E_SQ='single quoted'
E_COMMENT=value # trailing comment
E_HASH="a#b"
E_PADDED=   padded
E_EQ=a=b=c
"""
JSON = '{"J_STR": "x y", "J_INT": 30, "J_FLOAT": 1.50, "J_EXP": 1e3, "J_BOOL": true, "J_NEG": -0.0}\n'
KEYS = re.findall(r"^([A-Z_]+)=", ENV, re.M) + re.findall(r'"([A-Z_]+)":', JSON)
open(f"{out}/lab.env", "w").write(ENV); open(f"{out}/lab.json", "w").write(JSON)

words = ",\n".join(f"  'deferred-word-{i:04d}-{(i * 7919) % 10007:05d}-lorem-ipsum-dolor-sit-amet'" for i in range(400))
open(f"{out}/lib/deferred_feature.dart", "w").write(f"""// A library the app loads only on demand (`deferred as`).
const List<String> _words = <String>[
{words},
];

String describe() {{
  var sum = 0;
  for (final String w in _words) {{
    sum += w.codeUnitAt(w.length ~/ 2);
  }}
  return 'words=${{_words.length}} sum=$sum pick=${{_words[DateTime.now().millisecond % _words.length]}}';
}}
""")

defines = ",\n".join(f"    '{k}': String.fromEnvironment('{k}', defaultValue: '<unset>')" for k in KEYS)
open(f"{out}/lib/lab_out.dart", "w").write("// ignore: avoid_print\nvoid labOut(String s) => print(s);\n")
open(f"{out}/lib/lab_out_io.dart", "w").write('''import 'dart:io';

/// Prints [s] and, when RDF_OUT names a file, appends it there (a release desktop app may print nowhere).
void labOut(String s) {
  // ignore: avoid_print
  print(s);
  final String? path = Platform.environment['RDF_OUT'];
  if (path != null) {
    File(path).writeAsStringSync('$s\\n', mode: FileMode.append, flush: true);
  }
}
''')
def main(s):
    s = "import 'dart:async';\nimport 'dart:convert';\n\n" + s
    s = s.replace("import 'marks.dart';\n", "import 'deferred_feature.dart' deferred as feature;\nimport 'lab_out.dart' if (dart.library.io) 'lab_out_io.dart';\nimport 'marks.dart';\n", 1)
    old = "void main() {\n  runApp(const MyApp());\n}\n"
    assert old in s
    return s.replace(old, f"""const Map<String, String> _labDefines = <String, String>{{
{defines},
}};

@pragma('vm:never-inline')
String labTraceProbe() => StackTrace.current.toString();

void main() {{
  labOut('rdf-defines ${{jsonEncode(_labDefines)}}');
  labOut('rdf-trace-begin\\n${{labTraceProbe()}}\\nrdf-trace-end');
  labOut('rdf-mark start');
  runApp(const MyApp());
  Timer(const Duration(seconds: 3), () async {{
    labOut('rdf-load');
    await feature.loadLibrary();
    labOut('rdf-deferred ${{feature.describe()}}');
  }});
}}
""", 1)
edit("lib/main.dart", main)

def build(s):
    s = s.replace('load("@rules_flutter//flutter:defs.bzl", "flutter_application", "flutter_test")',
                  'load("@rules_flutter//flutter:defs.bzl", "dart_defines", "flutter_application", "flutter_test")', 1)
    m = re.search(r'flutter_application\(\n    name = "app_flutter",\n.*?\n\)\n', s, re.S)
    app = m[0].replace('    main = "lib/main.dart",\n', '    main = "lib/main.dart",\n    dart_defines = ":lab_defines",\n', 1)
    assert app != m[0]
    s = s.replace(m[0], app, 1)
    sdi = app.replace('name = "app_flutter"', 'name = "app_flutter_sdi"', 1).replace("    dart_defines =", "    split_debug_info = True,\n    dart_defines =", 1)
    obf = app.replace('name = "app_flutter"', 'name = "app_flutter_obf"', 1).replace("    dart_defines =", "    obfuscate = True,\n    split_debug_info = True,\n    dart_defines =", 1)
    s += '\ndart_defines(\n    name = "lab_defines",\n    srcs = ["lab.env", "lab.json"],\n)\n\n' + sdi + "\n" + obf
    for v in ("sdi", "obf"):
        s += f'''
flutter_linux_bundle(
    name = "app_linux_{v}",
    application = ":app_flutter_{v}",
    runner = ":linux_runner",
    target_compatible_with = ["@platforms//os:linux"],
)
'''
    return s
edit("BUILD.bazel", build)
compile(open(f"{out}/BUILD.bazel").read(), "BUILD.bazel", "exec")
print("keys:", " ".join(KEYS))
