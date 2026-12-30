#!/usr/bin/env bash
set -euo pipefail

TMP=$(mktemp -d)
cleanup() {
  for d in "$TMP/ws" "$TMP/ext"; do
    if [ -d "$d" ]; then
      (cd "$d" && bazel shutdown >/dev/null 2>&1 || true)
    fi
  done
  rm -rf "$TMP"
}
trap cleanup EXIT

escape_query() {
  python3 -c '
import sys
def esc(t):
    return "".join(c if (c.isalnum() or c in "_-") else "." for c in t)
repo, pkg, name = sys.argv[1], sys.argv[2], sys.argv[3]
target = esc(pkg + ":" + name)
if repo:
    print(f"^@@?{esc(repo)}//{target}$")
else:
    print(f"^(@@)?//{target}$")
' "$1" "$2" "$3"
}

mkdir -p "$TMP/ext/sub" "$TMP/ws/modes" "$TMP/ws/a/b" "$TMP/ws/a" "$TMP/ws/sp" "$TMP/ws/sel" "$TMP/ws/_test_vm"

# External module (tests bzlmod canonical repo name with '+' and apparent repo_name alias)
cat >"$TMP/ext/MODULE.bazel" <<'EOF'
module(name = "other_ext", version = "1.0.0")
EOF
cat >"$TMP/ext/BUILD.bazel" <<'EOF'
filegroup(name = "flutter", srcs = [], visibility = ["//visibility:public"])
EOF
cat >"$TMP/ext/sub/BUILD.bazel" <<'EOF'
filegroup(name = "lib", srcs = [], visibility = ["//visibility:public"])
EOF

# Extension-generated repo (canonical name contains ++ and +)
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

def _dbg_impl(_settings, _attr):
    return {"//command_line_option:compilation_mode": "dbg"}
_dbg = transition(implementation = _dbg_impl, inputs = [], outputs = ["//command_line_option:compilation_mode"])

def _wrap_impl(ctx):
    return [DefaultInfo()]

opt_wrap = rule(
    implementation = _wrap_impl,
    attrs = {"lib": attr.label(mandatory = True)},
    cfg = _opt,
)
dbg_wrap = rule(
    implementation = _wrap_impl,
    attrs = {"lib": attr.label(mandatory = True)},
    cfg = _dbg,
)

def _fail_app_impl(ctx):
    fail("%s: simulated _refuse_two_builds failure" % ctx.label)

fail_app = rule(
    implementation = _fail_app_impl,
    attrs = {"deps": attr.label_list()},
)

def _ok_app_impl(ctx):
    return [DefaultInfo()]

ok_app = rule(
    implementation = _ok_app_impl,
    attrs = {"deps": attr.label_list(), "_implicit": attr.label_list(default = [])},
)

def _label_probe_impl(ctx):
    for d in ctx.attr.deps:
        print("LABEL_PROBE repo_name=%r pkg=%r name=%r str=%r" % (d.label.repo_name, d.label.package, d.label.name, str(d.label)))
    return [DefaultInfo()]

label_probe = rule(
    implementation = _label_probe_impl,
    attrs = {"deps": attr.label_list()},
)
EOF

cat >"$TMP/ws/BUILD.bazel" <<'EOF'
load(":defs.bzl", "fail_app", "label_probe", "opt_wrap")
filegroup(name = "root_lib", srcs = [])
opt_wrap(name = "root_lib_opt", lib = ":root_lib")
fail_app(name = "root_app", deps = [":root_lib", ":root_lib_opt"])
label_probe(
    name = "probe_labels",
    deps = [
        "@deps__flutter//:flutter",
        "@my_other//:flutter",
        "@my_other//sub:lib",
        "//modes:greeting",
        "//:root_lib",
    ],
)
EOF

cat >"$TMP/ws/modes/BUILD.bazel" <<'EOF'
load("//:defs.bzl", "fail_app", "opt_wrap")
filegroup(name = "greeting", srcs = [])
opt_wrap(name = "greeting_opt", lib = ":greeting")
fail_app(name = "app_of_two_modes", deps = [":greeting", ":greeting_opt"])

opt_wrap(name = "ext_flutter_opt", lib = "@deps__flutter//:flutter")
fail_app(name = "app_ext_flutter", deps = ["@deps__flutter//:flutter", ":ext_flutter_opt"])

opt_wrap(name = "other_opt", lib = "@my_other//sub:lib")
fail_app(name = "app_other", deps = ["@my_other//sub:lib", ":other_opt"])

config_setting(name = "is_opt", values = {"compilation_mode": "opt"})
filegroup(name = "dead", srcs = [])
opt_wrap(name = "dead_opt", lib = ":greeting")
fail_app(
    name = "app_select",
    deps = [":greeting"] + select({
        ":is_opt": [":dead_opt"],
        "//conditions:default": [":dead"],
    }),
)
EOF

cat >"$TMP/ws/a/b/BUILD.bazel" <<'EOF'
filegroup(name = "c", srcs = [])
EOF
cat >"$TMP/ws/a/BUILD.bazel" <<'EOF'
load("//:defs.bzl", "fail_app", "opt_wrap")
filegroup(name = "b/c", srcs = [])
opt_wrap(name = "opt_bc", lib = "//a/b:c")
fail_app(name = "collide", deps = ["//a/b:c", ":opt_bc", ":b/c"])
EOF

cat >"$TMP/ws/sp/BUILD.bazel" <<'EOF'
load("//:defs.bzl", "fail_app", "opt_wrap")
EOF

cat >"$TMP/ws/BUILD_special_template" <<'EOF'
EOF

cd "$TMP/ws"
echo "=== Bazel version ==="
bazel --version

echo "=== Label probe (canonical vs apparent repo_name) ==="
bazel build --nobuild //:probe_labels 2>&1 || true

echo "=== Test cquery vs query when app fails analysis ==="
echo "--- cquery (no keep_going) ---"
bazel cquery --noimplicit_deps "allpaths(//modes:app_of_two_modes, filter('^(@@)?//modes.greeting$', deps(//modes:app_of_two_modes)))" 2>&1 || echo "EXIT=$?"
echo "--- cquery (--keep_going) ---"
bazel cquery --keep_going --noimplicit_deps "allpaths(//modes:app_of_two_modes, filter('^(@@)?//modes.greeting$', deps(//modes:app_of_two_modes)))" 2>&1 || echo "EXIT=$?"
echo "--- cquery (--keep_going) on deps ---"
bazel cquery --keep_going --noimplicit_deps "filter('^(@@)?//modes.greeting$', deps(//modes:app_of_two_modes))" 2>&1 || echo "EXIT=$?"
echo "--- query ---"
bazel query --noimplicit_deps "allpaths(//modes:app_of_two_modes, filter('^(@@)?//modes.greeting$', deps(//modes:app_of_two_modes)))" 2>&1 || echo "EXIT=$?"

echo "=== Test bazel query output format for external repos ==="
bazel query --noimplicit_deps "deps(//modes:app_ext_flutter)" 2>&1 || true
bazel query --noimplicit_deps "deps(//modes:app_other)" 2>&1 || true

echo "=== Test _query_pattern on external repos (canonical repo_name from Starlark) ==="
python3 - <<'PY'
import re, subprocess

def esc(t):
    return "".join(c if (c.isalnum() or c in "_-") else "." for c in t)

r = subprocess.run(["bazel", "build", "--nobuild", "//:probe_labels"], capture_output=True, text=True)
lines = [l for l in (r.stdout + "\n" + r.stderr).splitlines() if "LABEL_PROBE" in l]
for l in lines:
    print(l)
parsed = {}
for l in lines:
    m = re.search(r"repo_name='([^']*)' pkg='([^']*)' name='([^']*)' str='([^']*)'", l)
    if m:
        parsed[(m.group(2), m.group(3), m.group(1))] = m.group(4)

for (pkg, name, repo), full in sorted(parsed.items()):
    if not repo:
        continue
    app = "//modes:app_ext_flutter" if name == "flutter" and "deps__flutter" in repo else ("//modes:app_other" if pkg == "sub" else None)
    if not app:
        continue
    target = esc(pkg + ":" + name)
    pat = f"^@@?{esc(repo)}//{target}$"
    cmd = f"bazel query --noimplicit_deps \"allpaths({app}, filter('{pat}', deps({app})))\""
    res = subprocess.run(["bash", "-c", cmd], capture_output=True, text=True)
    print(f"[EXT {full}] cmd={cmd}")
    print(f"  rc={res.returncode} out={res.stdout.strip()!r} err_tail={(res.stderr.strip().splitlines()[-1] if res.stderr.strip() else '')!r}")

    # Also test when the app itself is in an external repo (canonical name with +)
    ext_app = full
    cmd2 = f"bazel query --noimplicit_deps \"allpaths({ext_app}, filter('{pat}', deps({ext_app})))\""
    res2 = subprocess.run(["bash", "-c", cmd2], capture_output=True, text=True)
    print(f"[EXT_APP {full}] rc={res2.returncode} out={res2.stdout.strip()!r} err_tail={(res2.stderr.strip().splitlines()[-1] if res2.stderr.strip() else '')!r}")
PY

echo "=== Test _query_pattern on package/name collision (//a/b:c vs //a:b/c) ==="
pat=$(escape_query "" "a/b" "c")
echo "PATTERN=$pat"
bazel query --noimplicit_deps "allpaths(//a:collide, filter('$pat', deps(//a:collide)))" 2>&1 || echo "EXIT=$?"

echo "=== Test select() dead branch in bazel query ==="
pat=$(escape_query "" "modes" "greeting")
bazel query --noimplicit_deps "allpaths(//modes:app_select, filter('$pat', deps(//modes:app_select)))" 2>&1 || echo "EXIT=$?"

echo "=== Test special characters in target names ==="
python3 - <<'PY'
import os, subprocess, sys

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
    ("bs", "a\\b"),
]

for key, lib_name in cases:
    pkg = f"sp_{key}"
    os.makedirs(pkg, exist_ok=True)
    lit = repr(lib_name)
    # Build lib + app with normal app name first
    with open(f"{pkg}/BUILD.bazel", "w") as f:
        f.write(f'load("//:defs.bzl", "fail_app", "opt_wrap")\n')
        f.write(f'filegroup(name = {lit}, srcs = [])\n')
        f.write(f'opt_wrap(name = "opt", lib = {repr(":" + lib_name)})\n')
        f.write(f'fail_app(name = "app", deps = [{repr(":" + lib_name)}, ":opt"])\n')
        # Also app with special name
        # Skip targets whose name contains ':' or '\\' if bazel fails to load them in the shared BUILD file
        f.write(f'fail_app(name = {lit}, deps = [{repr(":" + lib_name)}, ":opt"])\n')
    pat = f"^(@@)?//{esc(pkg + ':' + lib_name)}$"
    cmd_norm_app = f"bazel query --noimplicit_deps \"allpaths(//{pkg}:app, filter('{pat}', deps(//{pkg}:app)))\""
    r1 = subprocess.run(["bash", "-c", cmd_norm_app], capture_output=True, text=True)
    print(f"[LIB {key} ({lib_name!r})] rc={r1.returncode} out={r1.stdout.strip()!r} err_tail={(r1.stderr.strip().splitlines()[-1] if r1.stderr.strip() else '')!r}")
    app_label = f"//{pkg}:{lib_name}"
    cmd_spec_app = f"bazel query --noimplicit_deps \"allpaths({app_label}, filter('{pat}', deps({app_label})))\""
    r2 = subprocess.run(["bash", "-c", cmd_spec_app], capture_output=True, text=True)
    print(f"[APP {key} ({lib_name!r})] rc={r2.returncode} out={r2.stdout.strip()!r} err_tail={(r2.stderr.strip().splitlines()[-1] if r2.stderr.strip() else '')!r}")
    # Also test a valid label when lib_name is invalid so we separate valid-label bugs from invalid-label errors
PY

echo "=== Test root package target pattern ==="
pat=$(escape_query "" "" "root_lib")
echo "ROOT_PATTERN=$pat"
bazel query --noimplicit_deps "allpaths(//:root_app, filter('$pat', deps(//:root_app)))" 2>&1 || echo "EXIT=$?"
