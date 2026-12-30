#!/usr/bin/env bash
set -euo pipefail

TMP=$(mktemp -d)
cleanup() {
  for d in "$TMP/ws"; do
    if [ -d "$d" ]; then
      (cd "$d" && bazel shutdown >/dev/null 2>&1 || true)
    fi
  done
  rm -rf "$TMP"
}
trap cleanup EXIT

mkdir -p "$TMP/trans" "$TMP/ext/sub" "$TMP/ws/modes" "$TMP/ws/ab/c" "$TMP/ws/ab_c"

# Transitive module (NOT directly in root MODULE.bazel -> tests canonical @@ repo name in bazel query)
cat >"$TMP/trans/MODULE.bazel" <<'EOF'
module(name = "trans_mod", version = "1.0.0")
EOF
cat >"$TMP/trans/BUILD.bazel" <<'EOF'
filegroup(name = "tlib", srcs = [], visibility = ["//visibility:public"])
EOF

# Direct external module (in root MODULE.bazel with repo_name alias "my_other")
cat >"$TMP/ext/MODULE.bazel" <<EOF
module(name = "other_ext", version = "1.0.0")
bazel_dep(name = "trans_mod", version = "1.0.0")
local_path_override(module_name = "trans_mod", path = "$TMP/trans")
EOF
cat >"$TMP/ext/BUILD.bazel" <<'EOF'
filegroup(name = "flutter", srcs = [], visibility = ["//visibility:public"])
EOF
cat >"$TMP/ext/sub/BUILD.bazel" <<'EOF'
filegroup(name = "lib", srcs = [], visibility = ["//visibility:public"])
filegroup(name = "uses_trans", srcs = ["@trans_mod//:tlib"], visibility = ["//visibility:public"])
EOF

# Extension-generated repo
cat >"$TMP/ws/my_ext.bzl" <<'EOF'
def _repo_impl(rctx):
    rctx.file("BUILD.bazel", 'filegroup(name = "flutter", srcs = [], visibility = ["//visibility:public"])\n')
_repo = repository_rule(implementation = _repo_impl)
def _ext_impl(mctx):
    _repo(name = "deps__flutter")
my_ext = module_extension(implementation = _ext_impl)
EOF

cat >"$TMP/ws/MODULE.bazel" <<EOF
module(name = "probe_ws")
bazel_dep(name = "other_ext", version = "1.0.0", repo_name = "my_other")
local_path_override(module_name = "other_ext", path = "$TMP/ext")
local_path_override(module_name = "trans_mod", path = "$TMP/trans")
my_ext = use_extension("//:my_ext.bzl", "my_ext")
use_repo(my_ext, "deps__flutter")
EOF

cat >"$TMP/ws/.bazelversion" <<'EOF'
9.3.0
EOF

cat >"$TMP/ws/.bazelrc" <<'EOF'
startup --host_jvm_args=-Xmx1000m
common --curses=no --color=no --lockfile_mode=off
build --jobs=3 --local_resources=memory=3500
EOF

cat >"$TMP/ws/defs.bzl" <<'EOF'
def _opt_impl(_settings, _attr):
    return {"//command_line_option:compilation_mode": "opt"}
_opt = transition(implementation = _opt_impl, inputs = [], outputs = ["//command_line_option:compilation_mode"])

def _wrap_impl(ctx):
    return [DefaultInfo()]

opt_wrap = rule(
    implementation = _wrap_impl,
    attrs = {"lib": attr.label(mandatory = True)},
    cfg = _opt,
)

def _fail_app_impl(ctx):
    fail("%s: simulated _refuse_two_builds failure" % ctx.label)

fail_app = rule(
    implementation = _fail_app_impl,
    attrs = {"deps": attr.label_list()},
)

def _label_probe_impl(ctx):
    for d in ctx.attr.deps:
        print("LABEL_PROBE repo_name=%r pkg=%r name=%r str=%r" % (d.label.repo_name, d.label.package, d.label.name, str(d.label)))
    return [DefaultInfo()]

label_probe = rule(
    implementation = _label_probe_impl,
    attrs = {"deps": attr.label_list()},
)

def _trans_probe_impl(ctx):
    for f in ctx.attr.dep[DefaultInfo].files.to_list():
        print("TRANS_OWNER=%r" % str(f.owner))
    # Also read directly from deps label
    print("TRANS_DIRECT repo_name=%r pkg=%r name=%r str=%r" % (ctx.attr.dep.label.repo_name, ctx.attr.dep.label.package, ctx.attr.dep.label.name, str(ctx.attr.dep.label)))
    return [DefaultInfo()]

trans_probe = rule(
    implementation = _trans_probe_impl,
    attrs = {"dep": attr.label(mandatory = True)},
)
EOF

cat >"$TMP/ws/BUILD.bazel" <<'EOF'
load(":defs.bzl", "label_probe")
package(default_visibility = ["//visibility:public"])
filegroup(name = "root_lib", srcs = [])
label_probe(
    name = "probe_labels",
    deps = [
        "@deps__flutter//:flutter",
        "@my_other//:flutter",
        "@my_other//sub:lib",
        "@my_other//sub:uses_trans",
        "//modes:greeting",
        "//:root_lib",
    ],
)
EOF

cat >"$TMP/ws/modes/BUILD.bazel" <<'EOF'
load("//:defs.bzl", "fail_app", "opt_wrap")
package(default_visibility = ["//visibility:public"])
filegroup(name = "greeting", srcs = [])
opt_wrap(name = "ext_flutter_opt", lib = "@deps__flutter//:flutter")
fail_app(name = "app_ext_flutter", deps = ["@deps__flutter//:flutter", ":ext_flutter_opt"])

opt_wrap(name = "other_opt", lib = "@my_other//sub:lib")
fail_app(name = "app_other", deps = ["@my_other//sub:lib", ":other_opt"])

opt_wrap(name = "trans_opt", lib = "@my_other//sub:uses_trans")
fail_app(name = "app_trans", deps = ["@my_other//sub:uses_trans", ":trans_opt"])
EOF

cat >"$TMP/ws/ab/c/BUILD.bazel" <<'EOF'
filegroup(name = "x", srcs = [], visibility = ["//visibility:public"])
EOF
cat >"$TMP/ws/ab_c/BUILD.bazel" <<'EOF'
load("//:defs.bzl", "fail_app", "opt_wrap")
filegroup(name = "x", srcs = [], visibility = ["//visibility:public"])
opt_wrap(name = "opt_abc", lib = "//ab/c:x")
fail_app(name = "collide", deps = ["//ab/c:x", ":opt_abc", ":x"])
EOF

cd "$TMP/ws"
echo "=== Bazel version ==="
bazel --version

echo "=== External repo label & query tests ==="
python3 - <<'PY'
import re, subprocess

def esc(t):
    return "".join(c if (c.isalnum() or c in "_-") else "." for c in t)

r = subprocess.run(["bazel", "build", "--nobuild", "//:probe_labels"], capture_output=True, text=True)
out = r.stdout + "\n" + r.stderr
for l in out.splitlines():
    if "LABEL_PROBE" in l:
        print(l)

print("--- raw bazel query deps outputs ---")
for app in ["//modes:app_ext_flutter", "//modes:app_other", "//modes:app_trans"]:
    q = subprocess.run(["bazel", "query", "--noimplicit_deps", f"deps({app})"], capture_output=True, text=True)
    print(f"deps({app}) rc={q.returncode}:\n{q.stdout.strip()}")

print("--- testing exact _query_pattern from PR ---")
cases = []
for l in out.splitlines():
    m = re.search(r"LABEL_PROBE repo_name='([^']*)' pkg='([^']*)' name='([^']*)' str='([^']*)'", l)
    if m:
        repo, pkg, name, full = m.groups()
        if repo and name == "flutter" and "deps__flutter" in repo:
            cases.append((repo, pkg, name, full, "//modes:app_ext_flutter"))
        elif repo and pkg == "sub" and name == "lib":
            cases.append((repo, pkg, name, full, "//modes:app_other"))

# Also test canonical transitive repo name from deps(//modes:app_trans)
q_trans = subprocess.run(["bazel", "query", "--noimplicit_deps", "deps(//modes:app_trans)"], capture_output=True, text=True)
for line in q_trans.stdout.splitlines():
    if "tlib" in line:
        print(f"TRANS_IN_QUERY={line!r}")
        if line.startswith("@@"):
            repo_part, rest = line[2:].split("//", 1)
            pkg, name = rest.split(":", 1)
            cases.append((repo_part, pkg, name, line, "//modes:app_trans"))
        elif line.startswith("@"):
            # Even if query shows apparent, test canonical trans_mod+
            cases.append(("trans_mod+", "", "tlib", "@@trans_mod+//:tlib", "//modes:app_trans"))

for repo, pkg, name, full, app in cases:
    target = esc(pkg + ":" + name)
    pat = f"^@@?{esc(repo)}//{target}$"
    cmd = f"bazel query --noimplicit_deps \"allpaths({app}, filter('{pat}', deps({app})))\""
    res = subprocess.run(["bash", "-c", cmd], capture_output=True, text=True)
    print(f"[PR PATTERN] label={full} repo_name={repo!r} app={app}")
    print(f"  cmd={cmd}")
    print(f"  rc={res.returncode} out={res.stdout.strip()!r}")
    if res.returncode != 0 or not res.stdout.strip():
        print(f"  stderr={res.stderr.strip()}")
    # Also check with --keep_going and also check bazel cquery --keep_going
    q_dep_repo = subprocess.run(["bazel", "query", "--noimplicit_deps", "--output=label_kind", f"deps({app})"], capture_output=True, text=True)
    print(f"  label_kind={q_dep_repo.stdout.strip()!r}")
PY

echo "=== Test package/underscore collision (//ab/c:x vs //ab_c:x) ==="
bazel query --noimplicit_deps "allpaths(//ab_c:collide, filter('^(@@)?//ab.c.x$', deps(//ab_c:collide)))" 2>&1 || true

echo "=== Test special characters in target names (separated LIB vs APP) ==="
python3 - <<'PY'
import os, subprocess

def esc(t):
    return "".join(c if (c.isalnum() or c in "_-") else "." for c in t)

cases = [
    ("slash", "sub/lib"),
    ("dot", "a.b"),
    ("plus", "a+b"),
    ("squote", "a'b"),
    ("dquote", 'a"b'),
    ("dollar", "a$b"),
    ("lparen", "a(b)"),
    ("comma", "a,b"),
    ("eq", "a=b"),
    ("space", "a b"),
    ("at", "a@b"),
    ("tilde", "a~b"),
    ("bang", "a!b"),
    ("backtick", "a`b"),
    ("caret", "a^b"),
    ("star", "a*b"),
]

for key, lib_name in cases:
    pkg = f"sp_{key}"
    os.makedirs(pkg, exist_ok=True)
    lit = repr(lib_name)
    with open(f"{pkg}/BUILD.bazel", "w") as f:
        f.write(f'load("//:defs.bzl", "fail_app", "opt_wrap")\n')
        f.write(f'filegroup(name = {lit}, srcs = [])\n')
        f.write(f'opt_wrap(name = "opt", lib = {repr(":" + lib_name)})\n')
        f.write(f'fail_app(name = "app", deps = [{repr(":" + lib_name)}, ":opt"])\n')
    pat = f"^(@@)?//{esc(pkg + ':' + lib_name)}$"
    cmd_norm_app = f"bazel query --noimplicit_deps \"allpaths(//{pkg}:app, filter('{pat}', deps(//{pkg}:app)))\""
    r1 = subprocess.run(["bash", "-c", cmd_norm_app], capture_output=True, text=True)
    print(f"[LIB {key} ({lib_name!r})] rc={r1.returncode} out={r1.stdout.strip()!r}")
    if r1.returncode != 0 or not r1.stdout.strip():
        print(f"  stderr: {r1.stderr.strip()}")
PY

echo "=== Test canonical @@// and external repo app label ==="
python3 - <<'PY'
import subprocess
for app in ["@@probe_ws//modes:app_other", "@my_other//sub:lib", "@@other_ext+//sub:lib"]:
    cmd = f"bazel query --noimplicit_deps \"allpaths({app}, filter('^@@?other_ext.//sub.lib$', deps({app})))\""
    r = subprocess.run(["bash", "-c", cmd], capture_output=True, text=True)
    print(f"[APP={app}] rc={r.returncode} out={r.stdout.strip()!r} err={r.stderr.strip().splitlines()[-1] if r.stderr.strip() else ''!r}")
PY
