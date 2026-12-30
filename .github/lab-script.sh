#!/usr/bin/env bash
set -euo pipefail

TMP=$(mktemp -d)
cleanup() {
  if [ -d "$TMP/ws" ]; then
    (cd "$TMP/ws" && bazel shutdown >/dev/null 2>&1 || true)
  fi
  rm -rf "$TMP"
}
trap cleanup EXIT

mkdir -p "$TMP/ext/sub" "$TMP/noalias/sub" "$TMP/trans" "$TMP/ws/modes"

cat >"$TMP/trans/MODULE.bazel" <<'EOF'
module(name = "trans_mod", version = "1.0.0")
EOF
cat >"$TMP/trans/BUILD.bazel" <<'EOF'
filegroup(name = "tlib", srcs = [], visibility = ["//visibility:public"])
EOF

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

cat >"$TMP/noalias/MODULE.bazel" <<'EOF'
module(name = "no_alias_ext", version = "1.0.0")
EOF
cat >"$TMP/noalias/sub/BUILD.bazel" <<'EOF'
filegroup(name = "lib", srcs = [], visibility = ["//visibility:public"])
EOF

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
bazel_dep(name = "no_alias_ext", version = "1.0.0")
local_path_override(module_name = "other_ext", path = "$TMP/ext")
local_path_override(module_name = "no_alias_ext", path = "$TMP/noalias")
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

def _ok_app_impl(ctx):
    return [DefaultInfo()]

ok_app = rule(
    implementation = _ok_app_impl,
    attrs = {"deps": attr.label_list()},
)

def _label_probe_impl(ctx):
    for d in ctx.attr.deps:
        print("LABEL_PROBE repo_name=%s|pkg=%s|name=%s|str=%s" % (d.label.repo_name, d.label.package, d.label.name, str(d.label)))
    return [DefaultInfo()]

label_probe = rule(
    implementation = _label_probe_impl,
    attrs = {"deps": attr.label_list()},
)
EOF

cat >"$TMP/ws/BUILD.bazel" <<'EOF'
load(":defs.bzl", "label_probe")
label_probe(
    name = "probe_labels",
    deps = [
        "@deps__flutter//:flutter",
        "@my_other//sub:lib",
        "@no_alias_ext//sub:lib",
        "@my_other//sub:uses_trans",
    ],
)
EOF

cat >"$TMP/ws/modes/BUILD.bazel" <<'EOF'
load("//:defs.bzl", "ok_app", "opt_wrap")
opt_wrap(name = "ext_flutter_opt", lib = "@deps__flutter//:flutter")
ok_app(name = "app_ext_flutter", deps = ["@deps__flutter//:flutter", ":ext_flutter_opt"])

opt_wrap(name = "other_opt", lib = "@my_other//sub:lib")
ok_app(name = "app_other", deps = ["@my_other//sub:lib", ":other_opt"])

opt_wrap(name = "noalias_opt", lib = "@no_alias_ext//sub:lib")
ok_app(name = "app_noalias", deps = ["@no_alias_ext//sub:lib", ":noalias_opt"])

opt_wrap(name = "trans_opt", lib = "@my_other//sub:uses_trans")
ok_app(name = "app_trans", deps = ["@my_other//sub:uses_trans", ":trans_opt"])
EOF

cd "$TMP/ws"
python3 - <<'PY'
import re, subprocess

def esc(t):
    return "".join(c if (c.isalnum() or c in "_-") else "." for c in t)

r = subprocess.run(["bazel", "build", "--nobuild", "//:probe_labels"], capture_output=True, text=True)
out = r.stdout + "\n" + r.stderr
labels = []
for l in out.splitlines():
    m = re.search(r"LABEL_PROBE repo_name=([^|]*)\|pkg=([^|]*)\|name=([^|]*)\|str=(.*)", l)
    if m:
        labels.append(m.groups())
        print("PROBE:", m.groups())

app_for = {
    "flutter": "//modes:app_ext_flutter",
    "lib": None,
}
for repo, pkg, name, full in labels:
    if name == "flutter":
        app = "//modes:app_ext_flutter"
    elif "other_ext" in repo and name == "lib":
        app = "//modes:app_other"
    elif "no_alias_ext" in repo and name == "lib":
        app = "//modes:app_noalias"
    else:
        continue
    target = esc(pkg + ":" + name)
    pat = f"^@@?{esc(repo)}//{target}$"
    q_cmd = f"bazel query --noimplicit_deps \"allpaths({app}, filter('{pat}', deps({app})))\""
    qr = subprocess.run(["bash", "-c", q_cmd], capture_output=True, text=True)
    qd = subprocess.run(["bazel", "query", "--noimplicit_deps", f"deps({app})"], capture_output=True, text=True)
    print(f"\n[QUERY] label={full} repo_name={repo!r} app={app}")
    print(f"  cmd: {q_cmd}")
    print(f"  rc={qr.returncode} out={qr.stdout.strip()!r}")
    print(f"  stderr_info={[x for x in qr.stderr.splitlines() if 'Empty' in x or 'ERROR' in x or 'WARNING' in x]}")
    print(f"  actual deps(): {qd.stdout.strip().splitlines()}")
    cq_cmd = f"bazel cquery --noimplicit_deps \"allpaths({app}, filter('{pat}', deps({app})))\""
    cr = subprocess.run(["bash", "-c", cq_cmd], capture_output=True, text=True)
    print(f"  cquery(ok_app) rc={cr.returncode} out={cr.stdout.strip()!r}")
    # Also test without repo prefix (like rules_dart kernel_link.dart does)
    rd_pat = f"//:?{esc((pkg + '/' if pkg else '') + name)}$"
    rd_cmd = f"bazel query --noimplicit_deps \"allpaths({app}, filter('{rd_pat}', deps({app})))\""
    rr = subprocess.run(["bash", "-c", rd_cmd], capture_output=True, text=True)
    print(f"  query(no-repo pattern {rd_pat!r}) rc={rr.returncode} out={rr.stdout.strip()!r}")
    # Also test bazel query --output=label_kind with canonical? No, check bazel query --help for canonical
print("\n[CHECK query flags for canonical labels]")
hr = subprocess.run(["bazel", "help", "query"], capture_output=True, text=True)
for line in hr.stdout.splitlines():
    if "canonical" in line.lower() or "apparent" in line.lower() or "repo" in line.lower():
        print(" ", line)
PY
