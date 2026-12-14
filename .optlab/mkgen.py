"""mkgen.py DIR LOCK RULES NAME [MODELS OTHERS]: packages with json_serializable and freezed models over one lock."""
import os, shutil, sys
d, lock, rules, obs = sys.argv[1:5]; n = int(sys.argv[5]); others = int(sys.argv[6])
def w(p, t): os.makedirs(os.path.dirname(f"{d}/{p}") or d, exist_ok=True); open(f"{d}/{p}", "w").write(t)
BIG = ["analyzer", "built_value", "dio", "drift", "freezed_annotation", "injectable", "json_annotation", "retrofit", "riverpod", "shelf_static"]
def model(i): return f"""import 'package:json_annotation/json_annotation.dart';
{f"import 'm{i // 2}.dart';" if i else ''}

part 'm{i}.g.dart';

/// Model {i}.
@JsonSerializable(fieldRename: FieldRename.snake)
class Model{i} {{
  Model{i}({{required this.id, this.displayName, this.tags = const [], {f"this.parent, " if i else ''}required this.createdAt}});

  factory Model{i}.fromJson(Map<String, dynamic> json) => _$Model{i}FromJson(json);

  final int id;
  final String? displayName;
  final List<String> tags;
  {f"final Model{i // 2}? parent;" if i else ''}
  final DateTime createdAt;

  Map<String, dynamic> toJson() => _$Model{i}ToJson(this);

  bool get isNew => id == 0;
}}
"""
def pkg(name, count, deps):
    w(f"{name}/pubspec.yaml", f"name: {name}\npublish_to: none\nenvironment:\n  sdk: ^3.13.0\ndependencies:\n" + "".join(f"  {x}: any\n" for x in deps) + "dev_dependencies:\n  build_runner: any\n  json_serializable: any\n")
    for i in range(count): w(f"{name}/lib/src/m{i}.dart", model(i))
    w(f"{name}/lib/other.dart", "int other() => 1;\n")
    outs = "".join(f'    "lib/src/m{i}.g.dart",\n' for i in range(count)); dl = "".join(f'        "@h0//:{x}",\n' for x in deps)
    w(f"{name}/BUILD.bazel", f'load("@rules_dart//dart:defs.bzl", "dart_build_runner")\n\ndart_build_runner(\n    name = "gen",\n    outs = [\n{outs}    ],\n    runner = "@h0//build_runner",\n    deps = [\n{dl}    ],\n)\n')
pkg("small", n, ["json_annotation"]); pkg("big", n, BIG)
for k in range(others): pkg(f"p{k}", 25, BIG[: 3 + k % 8] + (["json_annotation"] if "json_annotation" not in BIG[: 3 + k % 8] else []))
shutil.copy(lock, f"{d}/pubspec.lock"); w("BUILD.bazel", 'exports_files(["pubspec.lock"])\n'); w(".bazelversion", "9.3.0\n")
w("MODULE.bazel", f'''module(name = "lab")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_dart", path = "{rules}")
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.from_lock(name = "h0", lock = "//:pubspec.lock")
use_repo(pub, "h0")
''')
w(".bazelrc", f"startup --output_base={d}.ob\ncommon --repository_cache={os.environ['RC']}\ncommon --noshow_progress\ncommon --disk_cache=\n")
