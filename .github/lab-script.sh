#!/bin/bash
set -euo pipefail

echo "PROF START $(date -u +%Y-%m-%dT%H:%M:%SZ)"
sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 kernel.perf_event_paranoid=1 || true
export RULES="$(git rev-parse --show-toplevel)"
export LAB="${RUNNER_TEMP:-/tmp}/lab"
mkdir -p "$LAB"
echo "PROF RULES=$RULES PWD=$PWD"
echo "PROF HOST $(uname -m) $(nproc)cpus"
df -h / | tail -1
free -g | head -2
command -v perf || echo "PROF NO_PERF"
command -v strace || echo "PROF NO_STRACE"
command -v gcc || echo "PROF NO_GCC"

cat > "$LAB/c_insn.c" <<'C'
#define _GNU_SOURCE
#include <errno.h>
#include <linux/perf_event.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

static int perf_open(int on_exec) {
  struct perf_event_attr attr;
  memset(&attr, 0, sizeof(attr));
  attr.type = PERF_TYPE_HARDWARE;
  attr.size = sizeof(attr);
  attr.config = PERF_COUNT_HW_INSTRUCTIONS;
  attr.read_format = PERF_FORMAT_TOTAL_TIME_ENABLED | PERF_FORMAT_TOTAL_TIME_RUNNING;
  attr.inherit = 1;
  attr.exclude_kernel = 1;
  attr.exclude_hv = 1;
  if (on_exec) {
    attr.disabled = 1;
    attr.enable_on_exec = 1;
  }
  return (int)syscall(SYS_perf_event_open, &attr, 0, -1, -1, 0);
}

int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: c_insn [-o file] cmd...\n");
    return 2;
  }
  const char *out_path = NULL;
  int i = 1;
  if (strcmp(argv[i], "-o") == 0 && i + 1 < argc) {
    out_path = argv[i + 1];
    i += 2;
  }
  int fd = perf_open(1);
  if (fd < 0) {
    perror("perf_event_open");
    return 97;
  }
  pid_t pid = fork();
  if (pid < 0) {
    perror("fork");
    return 98;
  }
  if (pid == 0) {
    execvp(argv[i], argv + i);
    perror("execvp");
    _exit(127);
  }
  int status = 0;
  while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
  struct { uint64_t val, en, run; } buf = {0, 0, 0};
  ssize_t n = read(fd, &buf, sizeof(buf));
  close(fd);
  if (n != (ssize_t)sizeof(buf)) {
    fprintf(stderr, "c_insn: short read %zd\n", n);
    return 99;
  }
  if (buf.en && buf.run < buf.en) {
    fprintf(stderr, "c_insn: counter multiplexed %llu/%llu\n",
            (unsigned long long)buf.run, (unsigned long long)buf.en);
  }
  FILE *out = out_path ? fopen(out_path, "w") : stderr;
  if (out) {
    fprintf(out, "%llu instructions\n", (unsigned long long)buf.val);
    if (out_path) fclose(out);
  }
  if (WIFEXITED(status)) return WEXITSTATUS(status);
  if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
  return 1;
}
C
gcc -O2 -o "$LAB/c_insn" "$LAB/c_insn.c"
echo "PROF c_insn_true $("$LAB/c_insn" /bin/true 2>&1)"
if ! "$LAB/c_insn" -o "$LAB/c_insn_chk.txt" python3 -c "print(sum(range(200000)))" >/dev/null 2>&1; then
  echo "PROF PMU_UNAVAILABLE"
  perf list 2>&1 | head -n 30 || true
  exit 97
fi
echo "PROF c_insn_py $(cat "$LAB/c_insn_chk.txt")"

PERF_OK=0
if command -v perf >/dev/null 2>&1 && perf stat -e instructions:u /bin/true >/dev/null 2>&1; then
  PERF_OK=1
fi
STRACE_OK=0
if command -v strace >/dev/null 2>&1; then
  STRACE_OK=1
fi
echo "PROF PERF_OK=$PERF_OK STRACE_OK=$STRACE_OK"
export PERF_OK STRACE_OK

python3 -u - <<'PY'
import glob, json, os, re, shutil, subprocess, sys, time

RULES = os.environ["RULES"]
LAB = os.environ["LAB"]
C_INSN = LAB + "/c_insn"
WS = LAB + "/devtools"
PKG = "packages/devtools_app"
FLUTTER = LAB + "/flutter"
G = 1e9
T0 = time.monotonic()

def ts(): return f"{time.monotonic() - T0:6.1f}s"
def say(*a): print("PROF", ts(), *a, flush=True)
def read(p): return open(p, encoding="utf-8", errors="replace").read()
def write(p, t):
    os.makedirs(os.path.dirname(p), exist_ok=True)
    open(p, "w", encoding="utf-8").write(t)

def sh(cmd, cwd=None, check=True, env=None, capture=False, timeout=300):
    try:
        if capture:
            return subprocess.run(cmd, cwd=cwd, check=check, env=env, timeout=timeout,
                                  stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        return subprocess.run(cmd, cwd=cwd, check=check, env=env, timeout=timeout,
                              stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        say("TIMEOUT", timeout, cmd[:6])
        class _R:
            returncode = 124
            stdout = ""
            stderr = "timeout"
        if check:
            raise
        return _R()

def count_cmd(cmd, cwd=None, env=None, timeout=120):
    out_f = LAB + "/last_insn.txt"
    if os.path.exists(out_f): os.remove(out_f)
    try:
        r = subprocess.run([C_INSN, "-o", out_f, *cmd], cwd=cwd, env=env, timeout=timeout,
                           stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        rc, out_s, err_s = r.returncode, r.stdout, r.stderr
    except subprocess.TimeoutExpired:
        return None, 124, "", "timeout"
    n = None
    if os.path.exists(out_f):
        m = re.search(r"(\d+) instructions", read(out_f))
        if m: n = int(m.group(1))
    return n, rc, out_s, err_s

def count_median(cmd, cwd=None, env=None, reps=3, timeout=120):
    vals = []
    rc = 0
    for _ in range(reps):
        n, rc, _, _ = count_cmd(cmd, cwd=cwd, env=env, timeout=timeout)
        if n is not None: vals.append(n)
    vals.sort()
    return vals[len(vals)//2] if vals else None, vals, rc

# 1. Prepare DevTools exactly as real_groups.py
spec = read(RULES + "/real_apps/devtools/app.yaml")
commit = re.search(r"^commit: (\w+)", spec, re.M)[1]
version = re.search(r"^flutter: ([\w.]+)", spec, re.M)[1]
say(f"PREP devtools={commit} flutter={version}")
sh(["git", "init", "-q", WS], timeout=60)
sh(["git", "fetch", "-q", "--depth", "1", "https://github.com/flutter/devtools.git", commit], WS, timeout=300)
sh(["git", "checkout", "-q", "FETCH_HEAD"], WS, timeout=60)
sh(["git", "clone", "-q", "--depth", "1", "--branch", version, "https://github.com/flutter/flutter.git", FLUTTER], timeout=300)
fbin, dbin = FLUTTER + "/bin/flutter", FLUTTER + "/bin/dart"
sh([fbin, "--suppress-analytics", "pub", "get"], WS + "/" + PKG, timeout=300)
for p in ("packages/devtools_test", PKG):
    sh([dbin, "run", "build_runner", "build", "--delete-conflicting-outputs"], f"{WS}/{p}", check=False, timeout=300)
sh(["git", "checkout", "-q", "pubspec.lock"], WS, timeout=30)
for d in (".dart_tool", "packages/devtools_test/.dart_tool", PKG + "/.dart_tool", PKG + "/build"):
    shutil.rmtree(f"{WS}/{d}", ignore_errors=True)
shutil.copytree(RULES + "/real_apps/devtools/overlay", WS, dirs_exist_ok=True)
with open(WS + "/MODULE.bazel", "a") as m:
    for x in ("dart", "flutter"):
        m.write(f'\nlocal_path_override(module_name = "ai_rules_{x}", path = "{RULES}/rules_{x}")\n')

root = f"{WS}/{PKG}"
write(root + "/test/_prof_empty_unit_test.dart",
      "import 'package:flutter_test/flutter_test.dart';\nvoid main() { test('empty', () {}); }\n")
write(root + "/test/_prof_empty_widget_test.dart",
      "import 'package:flutter_test/flutter_test.dart';\nvoid main() { testWidgets('empty', (t) async {}); }\n")
write(root + "/test/_prof_empty_pump_test.dart",
      "import 'package:flutter/widgets.dart';\nimport 'package:flutter_test/flutter_test.dart';\n"
      "void main() { testWidgets('empty', (t) async { await t.pumpWidget(const SizedBox()); }); }\n")

def sources(main):
    seen, todo = {main}, [main]
    while todo:
        f = todo.pop()
        for u in re.findall(r"^\s*(?:import|export|part)\s+'([^']+)'", read(f"{root}/{f}"), re.M):
            if ":" in u: continue
            q = os.path.normpath(os.path.join(os.path.dirname(f), u))
            if not os.path.exists(f"{root}/{q}"): return None
            if q not in seen: seen.add(q); todo.append(q)
    return sorted(seen - {main})

def quoted(xs): return "[" + ", ".join(json.dumps(x) for x in xs) + "]"

b = f"{root}/BUILD.bazel"
t = read(b)
t = t[:t.index("# Self-contained widget tests of devtools_app")]
t = t.replace('flutter_library(\n    name = "devtools_app",',
              'flutter_library(\n    name = "devtools_app",\n    visibility = ["//visibility:public"],')
deps = re.findall(r"@deps//:\w+", t)
write(f"{WS}/packages/devtools_test/BUILD.bazel",
      'load("@rules_flutter//flutter:defs.bzl", "flutter_library")\n\n'
      'flutter_library(\n    name = "devtools_test",\n    testonly = True,\n    package_name = "devtools_test",\n'
      '    srcs = glob(["lib/**/*.dart"]),\n    visibility = ["//visibility:public"],\n    deps = [\n'
      + "".join(f'        "{x}",\n' for x in ["//packages/devtools_app", "//packages/devtools_app_shared", "//packages/devtools_shared"]
                + sorted(set(deps) | {"@deps//:flutter_test", "@deps//:integration_test", "@deps//:mockito"}))
      + "    ],\n)\n")

full_deps = sorted(set(deps) | {"@deps//:" + x for x in ("fake_async", "flutter_test", "mockito", "stager", "stream_channel", "test", "web_socket_channel")})
full_deps = [":devtools_app", "//packages/devtools_app_shared", "//packages/devtools_extensions", "//packages/devtools_shared", "//packages/devtools_test"] + full_deps

chosen = {
    "least": "test/shared/offline/review_history_on_disconnect_test.dart",
    "least2": "test/shared/primitives/list_queue_value_notifier_test.dart",
    "median": "test/screens/network/network_hot_restart_test.dart",
    "median2": "test/framework/initializer_test.dart",
}
for k, path in chosen.items():
    lines = read(f"{root}/{path}").splitlines()
    imports = [l for l in lines if l.startswith(("import ", "export "))]
    has_tw = "testWidgets" in "\n".join(lines)
    say(f"FILE {k}|{path}|lines={len(lines)}|testWidgets={has_tw}|imports={len(imports)}|{imports[:8]}")

out = [
    t,
    "_DEPS = " + quoted(full_deps) + "\n",
    'flutter_test(name = "prof_empty_unit", size = "small", main = "test/_prof_empty_unit_test.dart", deps = ["@deps//:flutter", "@deps//:flutter_test"])\n',
    'flutter_test(name = "prof_empty_widget", size = "small", main = "test/_prof_empty_widget_test.dart", deps = ["@deps//:flutter", "@deps//:flutter_test"])\n',
    'flutter_test(name = "prof_empty_pump", size = "small", main = "test/_prof_empty_pump_test.dart", deps = ["@deps//:flutter", "@deps//:flutter_test"])\n',
    'flutter_test(name = "prof_empty_widget_dtdeps", size = "small", main = "test/_prof_empty_widget_test.dart", deps = _DEPS)\n',
]
for k, path in chosen.items():
    srcs = sources(path) or []
    out.append(f'flutter_test(name = "prof_{k}", size = "medium", main = "{path}", srcs = {quoted(srcs)}, deps = _DEPS)\n')
write(b, "\n".join(out))

# Check if flutter_test_config.dart exists anywhere in test/
cfgs = [os.path.relpath(os.path.join(d, fn), root) for d, _, fs in os.walk(root + "/test") for fn in fs if fn == "flutter_test_config.dart"]
say(f"TEST_CONFIGS|{cfgs}")

targets = ["prof_empty_unit", "prof_empty_widget", "prof_empty_pump", "prof_empty_widget_dtdeps",
           "prof_least", "prof_least2", "prof_median", "prof_median2"]
labels = [f"//{PKG}:{n}" for n in targets]
say("BAZEL_BUILD_START")
r = sh(["bazel", "test", "--jobs=4", "--local_test_jobs=4", "--test_output=errors", "--noshow_progress", *labels],
       cwd=WS, capture=True, check=False, timeout=900)
say(f"BAZEL_TEST_RC={r.returncode}")
if r.returncode != 0:
    print(r.stdout[-3000:], flush=True)
    print(r.stderr[-3000:], flush=True)

info = sh(["bazel", "info", "bazel-bin", "output_base", "execution_root"], cwd=WS, capture=True, timeout=60).stdout.splitlines()
bbin = info[0].split(": ", 1)[1].strip()
obase = info[1].split(": ", 1)[1].strip()
execroot = info[2].split(": ", 1)[1].strip()
say(f"BAZEL_INFO|bbin={bbin}|obase={obase}")

wrap_sh = LAB + "/wrap.sh"
write(wrap_sh, f'#!/bin/bash\nexec {C_INSN} "$@"\n')
os.chmod(wrap_sh, 0o755)
sh(["bazel", "test", "--jobs=4", "--local_test_jobs=1", "--nocache_test_results",
    f"--run_under={wrap_sh}", "--spawn_strategy=local", "--noshow_progress", *labels],
   cwd=WS, capture=True, check=False, timeout=300)
for n in targets:
    lp = f"{WS}/bazel-testlogs/{PKG}/{n}/test.log"
    m = re.findall(r"(\d+) instructions", read(lp)) if os.path.exists(lp) else []
    say(f"BAZEL_RUN_UNDER|{n}|{int(m[-1])/G:.3f} G" if m else f"BAZEL_RUN_UNDER|{n}|MISSING")

dump_sh = LAB + "/dump_env.sh"
write(dump_sh, f"""#!/bin/bash
t="${{TEST_TARGET##*:}}"
env | grep -E '^(FLUTTER_TEST_|TEST_|XML_|RUNFILES|JAVA_RUNFILES|PYTHON_RUNFILES)' | sort > "{LAB}/env_${{t}}.txt"
echo "PWD=$(pwd)" >> "{LAB}/env_${{t}}.txt"
echo "ARGS=$*" >> "{LAB}/env_${{t}}.txt"
exec "$@"
""")
os.chmod(dump_sh, 0o755)
sh(["bazel", "test", "--jobs=4", "--local_test_jobs=1", "--nocache_test_results",
    f"--run_under={dump_sh}", "--spawn_strategy=local", "--noshow_progress", *labels],
   cwd=WS, capture=True, check=False, timeout=300)

ts_cands = [execroot + "/external/bazel_tools/tools/test/test-setup.sh",
            obase + "/external/bazel_tools/tools/test/test-setup.sh"]
ts_path = next((p for p in ts_cands if os.path.exists(p)), None)
if not ts_path:
    out_f = sh(["find", obase, "-maxdepth", "6", "-name", "test-setup.sh"], capture=True, check=False, timeout=30).stdout.splitlines()
    ts_path = out_f[0] if out_f else None
say(f"TEST_SETUP_PATH={ts_path}")

def load_target_env(n):
    rf_dir = f"{bbin}/{PKG}/{n}.runfiles"
    env = dict(os.environ)
    txt = read(f"{LAB}/env_{n}.txt")
    for line in txt.splitlines():
        if line.startswith(("PWD=", "ARGS=")): continue
        if "=" in line:
            k, v = line.split("=", 1)
            env[k] = v
    ws_name = env.get("TEST_WORKSPACE", "_main")
    env["RUNFILES_DIR"] = rf_dir
    env["TEST_SRCDIR"] = rf_dir
    env["TEST_TMPDIR"] = LAB + f"/tmp_{n}"
    env["TEST_UNDECLARED_OUTPUTS_DIR"] = LAB + f"/uout_{n}"
    env["XML_OUTPUT_FILE"] = LAB + f"/xml_{n}.xml"
    os.makedirs(env["TEST_TMPDIR"], exist_ok=True)
    os.makedirs(env["TEST_UNDECLARED_OUTPUTS_DIR"], exist_ok=True)
    return f"{bbin}/{PKG}/{n}", rf_dir + "/" + ws_name, env, rf_dir, ws_name

def dir_size(p):
    if not p or not os.path.exists(p): return 0
    if os.path.isfile(p): return os.path.getsize(p)
    return sum(os.path.getsize(os.path.join(d, fn)) for d, _, fs in os.walk(p) for fn in fs if os.path.exists(os.path.join(d, fn)))

def resolve_rf(rf_dir, key):
    return os.path.realpath(os.path.join(rf_dir, key)) if key else None

for n in targets:
    if not os.path.exists(f"{LAB}/env_{n}.txt"): continue
    exe, cwd, env, rf_dir, _ = load_target_env(n)
    sizes = {}
    for k in ("FLUTTER_TEST_DILL", "FLUTTER_TEST_PART", "FLUTTER_TEST_BASE_DILL", "FLUTTER_TEST_SNAPSHOT", "FLUTTER_TEST_ASSETS", "FLUTTER_TEST_TESTER", "FLUTTER_TEST_ICU"):
        p = resolve_rf(rf_dir, env.get(k))
        sizes[k.removeprefix("FLUTTER_TEST_")] = round(dir_size(p) / (1024*1024), 3) if p else 0
    say(f"SIZES_MB|{n}|runner={round(dir_size(os.path.realpath(exe))/(1024*1024), 2)}|{json.dumps(sizes)}")
    if n == "prof_median":
        snap_p = resolve_rf(rf_dir, env.get("FLUTTER_TEST_SNAPSHOT"))
        if snap_p and os.path.isdir(snap_p):
            say("SNAP_FILES|" + json.dumps({fn: os.path.getsize(os.path.join(snap_p, fn)) for fn in sorted(os.listdir(snap_p))}))
        assets_p = resolve_rf(rf_dir, env.get("FLUTTER_TEST_ASSETS"))
        if assets_p and os.path.isdir(assets_p):
            af = {os.path.relpath(os.path.join(d, fn), assets_p): os.path.getsize(os.path.join(d, fn)) for d, _, fs in os.walk(assets_p) for fn in fs}
            say("ASSETS_FILES|" + json.dumps(af))
        say("MEDIAN_ENV|" + json.dumps({k: v for k, v in env.items() if k.startswith("FLUTTER_TEST_")}))

if ts_path:
    exe, cwd, env, rf_dir, _ = load_target_env("prof_empty_widget")
    ts_env = dict(env)
    ts_env["TEST_SRCDIR"] = rf_dir
    ts_env["TEST_TMPDIR"] = LAB + "/ts_tmp"
    os.makedirs(ts_env["TEST_TMPDIR"], exist_ok=True)
    n_ts, vals_ts, rc_ts = count_median([ts_path, "/bin/true"], cwd=cwd, env=ts_env, reps=3)
    say(f"TEST_SETUP_TRUE|rc={rc_ts}|med={n_ts/G:.4f} G" if n_ts else f"TEST_SETUP_TRUE|rc={rc_ts}|NONE")
    n_tse, vals_tse, rc_tse = count_median([ts_path, exe], cwd=cwd, env=ts_env, reps=3)
    say(f"TEST_SETUP_EMPTY|rc={rc_tse}|med={n_tse/G:.4f} G" if n_tse else f"TEST_SETUP_EMPTY|rc={rc_tse}|NONE")

def split_runner_tester(n, reps=3, no_xml=False, preconcat=False):
    exe, cwd, env, rf_dir, ws_name = load_target_env(n)
    real_tester = resolve_rf(rf_dir, env["FLUTTER_TEST_TESTER"])
    t_out = LAB + f"/tester_insn_{n}.txt"
    argv_out = LAB + f"/tester_argv_{n}.txt"
    shim = LAB + "/tester_shim.sh"
    write(shim, f'#!/bin/bash\nprintf "%s\\n" "$@" > {argv_out}\nexec {C_INSN} -o {t_out} {real_tester} "$@"\n')
    os.chmod(shim, 0o755)
    shim_key = ws_name + "/__prof_tester_shim.sh"
    shim_path = rf_dir + "/" + shim_key
    shutil.copy2(shim, shim_path)
    os.chmod(shim_path, 0o755)
    run_env = dict(env)
    run_env["FLUTTER_TEST_TESTER"] = shim_key
    if no_xml: run_env.pop("XML_OUTPUT_FILE", None)
    comb_path = None
    if preconcat:
        dill_p = resolve_rf(rf_dir, env["FLUTTER_TEST_DILL"])
        part_p = resolve_rf(rf_dir, env.get("FLUTTER_TEST_PART"))
        comb_key = ws_name + f"/__prof_comb_{n}.dill"
        comb_path = rf_dir + "/" + comb_key
        with open(comb_path, "wb") as out_f:
            out_f.write(open(dill_p, "rb").read())
            if part_p and os.path.exists(part_p) and os.path.getsize(part_p) > 0:
                out_f.write(open(part_p, "rb").read())
        run_env["FLUTTER_TEST_DILL"] = comb_key
        run_env.pop("FLUTTER_TEST_PART", None)
    tots, testers = [], []
    try:
        for _ in range(reps):
            if os.path.exists(t_out): os.remove(t_out)
            nt, rc, _, err_s = count_cmd([exe], cwd=cwd, env=run_env, timeout=120)
            tn = None
            if os.path.exists(t_out):
                m = re.search(r"(\d+) instructions", read(t_out))
                if m: tn = int(m.group(1))
            if nt is not None and tn is not None:
                tots.append(nt); testers.append(tn)
            else:
                say(f"SPLIT_MISS|{n}|rc={rc}|nt={nt}|tn={tn}|err={err_s[-200:]}")
    finally:
        if os.path.exists(shim_path): os.remove(shim_path)
        if comb_path and os.path.exists(comb_path): os.remove(comb_path)
    if not tots: return None, None, None
    tots.sort(); testers.sort()
    return tots[len(tots)//2], testers[len(testers)//2], tots[len(tots)//2] - testers[len(testers)//2]

shim_empty = LAB + "/shim_empty.sh"
write(shim_empty, f'#!/bin/bash\nexec {C_INSN} -o {LAB}/shim_empty_out.txt /bin/true "$@"\n')
os.chmod(shim_empty, 0o755)
n_shim, _, _ = count_median([shim_empty], reps=3)
say(f"SHIM_OVERHEAD|{n_shim/G:.4f} G" if n_shim else "SHIM_OVERHEAD|NONE")

exe_ew, cwd_ew, env_ew, _, _ = load_target_env("prof_empty_widget")
n_rb, _, rc_rb = count_median([exe_ew, "--bad-flag"], cwd=cwd_ew, env=env_ew, reps=3)
say(f"RUNNER_BOOT_ONLY|rc={rc_rb}|med={n_rb/G:.4f} G" if n_rb else f"RUNNER_BOOT_ONLY|rc={rc_rb}|NONE")

captured_tester_args = {}
for n in targets:
    if not os.path.exists(f"{LAB}/env_{n}.txt"): continue
    tot, tst, ro = split_runner_tester(n, reps=3)
    if tot is not None:
        say(f"SPLIT|{n}|total={tot/G:.3f} G|runner={ro/G:.3f} G|tester={tst/G:.3f} G")
        av = LAB + f"/tester_argv_{n}.txt"
        if os.path.exists(av):
            captured_tester_args[n] = read(av).splitlines()
            if n in ("prof_empty_widget", "prof_median"):
                say(f"TESTER_ARGV|{n}|{json.dumps(captured_tester_args[n])}")

for n in ("prof_empty_widget", "prof_median"):
    for kw, lbl in (({"no_xml": True}, "no_xml"), ({"preconcat": True}, "preconcat")):
        tot, tst, ro = split_runner_tester(n, reps=3, **kw)
        if tot is not None:
            say(f"ABL_RUNNER|{n}|{lbl}|total={tot/G:.3f} G|runner={ro/G:.3f} G|tester={tst/G:.3f} G")

if os.environ.get("STRACE_OK") == "1":
    exe, cwd, env, _, _ = load_target_env("prof_empty_widget")
    st_f = LAB + "/strace_empty.txt"
    sh(["strace", "-f", "-e", "trace=execve", "-o", st_f, exe], cwd=cwd, env=env, check=False, timeout=60)
    if os.path.exists(st_f):
        execs = [l.strip() for l in read(st_f).splitlines() if "execve(" in l]
        say(f"STRACE_EXECS|prof_empty_widget|count={len(execs)}")
        for l in execs[:15]: say("EXEC|" + l[:200])

# 5. Direct flutter_tester ablations (NO --incremental!)
dartaot = sh(["find", obase + "/external", "-maxdepth", "4", "-name", "dartaotruntime", "-type", "f"], capture=True, timeout=30).stdout.splitlines()
fe_snaps = sh(["find", obase + "/external", "-maxdepth", "8", "-name", "frontend_server*.snapshot", "-type", "f"], capture=True, timeout=30).stdout.splitlines()
plat_dills = sh(["find", obase + "/external", "-maxdepth", "6", "-name", "flutter_patched_sdk", "-type", "d"], capture=True, timeout=30).stdout.splitlines()
say(f"SDK_TOOLS|dartaot={len(dartaot)}|fe={len(fe_snaps)}|plat={len(plat_dills)}")

exe_m, cwd_m, env_m, rf_m, _ = load_target_env("prof_median")
real_tester = resolve_rf(rf_m, env_m["FLUTTER_TEST_TESTER"])
plat_dir = next((p for p in plat_dills if os.path.exists(p + "/platform_strong.dill")), None)
fe_snap = fe_snaps[0] if fe_snaps else None
dartaot_bin = next((da for da in dartaot if "flutter" in da), dartaot[0] if dartaot else None)
say(f"SELECTED|dartaot={dartaot_bin}|fe={fe_snap}|plat={plat_dir}")

exit0_src = LAB + "/exit0.dart"
exit0_dill = LAB + "/exit0.dill"
write(exit0_src, "import 'dart:io';\nvoid main() => exit(0);\n")
if dartaot_bin and fe_snap and plat_dir:
    r_fe = sh([dartaot_bin, fe_snap, "--sdk-root", plat_dir + "/", "--target=flutter",
               "--output-dill", exit0_dill, exit0_src], cwd=LAB, capture=True, check=False, timeout=90)
    say(f"FE_EXIT0_RC={r_fe.returncode}|size={os.path.getsize(exit0_dill) if os.path.exists(exit0_dill) else 0}")
    if r_fe.returncode != 0:
        say("FE_ERR|" + r_fe.stderr[-300:])

def tester_env_for(n):
    exe, cwd, env, rf_dir, _ = load_target_env(n)
    tenv = {"PATH": env.get("PATH", "/usr/bin:/bin"), "FLUTTER_TEST": "true",
            "APP_NAME": env.get("FLUTTER_TEST_APP_NAME", ""), "HOME": LAB + "/fake_home", "TMPDIR": LAB + "/fake_tmp"}
    os.makedirs(tenv["HOME"], exist_ok=True); os.makedirs(tenv["TMPDIR"], exist_ok=True)
    if env.get("FLUTTER_TEST_ASSETS"):
        tenv["UNIT_TEST_ASSETS"] = resolve_rf(rf_dir, env["FLUTTER_TEST_ASSETS"])
    return cwd, tenv, env, rf_dir

def run_tester_abl(label, cmd, cwd, env, reps=3):
    m, vals, rc = count_median(cmd, cwd=cwd, env=env, reps=reps, timeout=60)
    say(f"ABL_TESTER|{label}|rc={rc}|med={m/G:.3f} G|all={[round(x/G,3) for x in vals]}" if m is not None else f"ABL_TESTER|{label}|rc={rc}|NONE")

if os.path.exists(exit0_dill) and os.path.getsize(exit0_dill) > 0 and "prof_median" in captured_tester_args:
    flags_only = list(captured_tester_args["prof_median"][:-1])
    cwd_m, tenv_m, env_m, rf_m = tester_env_for("prof_median")
    dill_p = resolve_rf(rf_m, env_m["FLUTTER_TEST_DILL"])
    part_p = resolve_rf(rf_m, env_m.get("FLUTTER_TEST_PART"))

    run_tester_abl("engine_exit0_compiled_snap", [real_tester, *flags_only, exit0_dill], cwd_m, tenv_m)
    run_tester_abl("engine_exit0_no_assets", [real_tester, *[a for a in flags_only if not a.startswith("--flutter-assets-dir")], exit0_dill], cwd_m, tenv_m)
    run_tester_abl("engine_exit0_no_test_fonts", [real_tester, *[a for a in flags_only if a not in ("--use-test-fonts", "--disable-asset-fonts")], exit0_dill], cwd_m, tenv_m)
    run_tester_abl("engine_exit0_no_sw_render", [real_tester, *[a for a in flags_only if a not in ("--enable-software-rendering", "--skia-deterministic-rendering")], exit0_dill], cwd_m, tenv_m)
    flags_no_chk = [a for a in flags_only if a not in ("--enable-checked-mode", "--verify-entry-points")]
    run_tester_abl("engine_exit0_no_checked_verify", [real_tester, *flags_no_chk, exit0_dill], cwd_m, tenv_m)
    if part_p and os.path.exists(part_p) and os.path.getsize(part_p) > 0:
        ep = LAB + "/exit0_plus_part.dill"
        with open(ep, "wb") as f: f.write(open(exit0_dill, "rb").read()); f.write(open(part_p, "rb").read())
        run_tester_abl("load_exit0_plus_median_part", [real_tester, *flags_only, ep], cwd_m, tenv_m)
        run_tester_abl("load_exit0_plus_median_part_no_chk", [real_tester, *flags_no_chk, ep], cwd_m, tenv_m)
        edp = LAB + "/exit0_plus_dill_part.dill"
        with open(edp, "wb") as f: f.write(open(exit0_dill, "rb").read()); f.write(open(dill_p, "rb").read()); f.write(open(part_p, "rb").read())
        run_tester_abl("load_exit0_plus_median_dill_and_part", [real_tester, *flags_only, edp], cwd_m, tenv_m)

def run_real_with_flag_strip(label, n, strip_prefixes=(), strip_exact=()):
    exe, cwd, env, rf_dir, ws_name = load_target_env(n)
    real_t = resolve_rf(rf_dir, env["FLUTTER_TEST_TESTER"])
    t_out = LAB + f"/t_abl_{n}_{label}.txt"
    shim = LAB + f"/shim_{n}_{label}.py"
    write(shim, f"""#!/usr/bin/env python3
import os, sys
strip_p = {list(strip_prefixes)!r}
strip_e = {list(strip_exact)!r}
args = [a for a in sys.argv[1:] if a not in strip_e and not any(a.startswith(p) for p in strip_p)]
os.execv({C_INSN!r}, [{C_INSN!r}, "-o", {t_out!r}, {real_t!r}, *args])
""")
    os.chmod(shim, 0o755)
    shim_key = ws_name + f"/__abl_{n}_{label}.py"
    shim_path = rf_dir + "/" + shim_key
    shutil.copy2(shim, shim_path); os.chmod(shim_path, 0o755)
    renv = dict(env); renv["FLUTTER_TEST_TESTER"] = shim_key
    vals = []; rc = 0
    try:
        for _ in range(3):
            if os.path.exists(t_out): os.remove(t_out)
            _, rc, _, _ = count_cmd([exe], cwd=cwd, env=renv, timeout=120)
            if os.path.exists(t_out):
                m = re.search(r"(\d+) instructions", read(t_out))
                if m: vals.append(int(m.group(1)))
    finally:
        if os.path.exists(shim_path): os.remove(shim_path)
    vals.sort()
    say(f"ABL_FULL|{n}|{label}|rc={rc}|tester={vals[len(vals)//2]/G:.3f} G|all={[round(x/G,3) for x in vals]}" if vals else f"ABL_FULL|{n}|{label}|rc={rc}|NONE")

for tgt in ("prof_empty_widget", "prof_least", "prof_median"):
    run_real_with_flag_strip("baseline", tgt)
    run_real_with_flag_strip("no_checked_verify", tgt, strip_exact=("--enable-checked-mode", "--verify-entry-points"))
    run_real_with_flag_strip("no_assets_dir", tgt, strip_prefixes=("--flutter-assets-dir",))
    run_real_with_flag_strip("no_test_fonts", tgt, strip_exact=("--use-test-fonts", "--disable-asset-fonts"))
    run_real_with_flag_strip("no_sw_render", tgt, strip_exact=("--enable-software-rendering", "--skia-deterministic-rendering"))

if os.environ.get("PERF_OK") == "1":
    for tgt in ("prof_empty_widget", "prof_median"):
        exe, cwd, env, rf_dir, ws_name = load_target_env(tgt)
        real_t = resolve_rf(rf_dir, env["FLUTTER_TEST_TESTER"])
        pdata = LAB + f"/perf_{tgt}.data"
        pshim = LAB + f"/pshim_{tgt}.sh"
        write(pshim, f'#!/bin/bash\nexec perf record -e instructions:u -F 2000 -o {pdata} -- {real_t} "$@"\n')
        os.chmod(pshim, 0o755)
        pkey = ws_name + f"/__perf_{tgt}.sh"
        ppath = rf_dir + "/" + pkey
        shutil.copy2(pshim, ppath); os.chmod(ppath, 0o755)
        renv = dict(env); renv["FLUTTER_TEST_TESTER"] = pkey
        sh([exe], cwd=cwd, env=renv, check=False, capture=True, timeout=120)
        if os.path.exists(ppath): os.remove(ppath)
        if os.path.exists(pdata):
            rep = sh(["perf", "report", "-i", pdata, "--stdio", "--no-children", "--percent-limit", "0.8", "--sort", "dso,symbol"], capture=True, check=False, timeout=60).stdout
            say(f"PERF_BEGIN|{tgt}")
            for line in rep.splitlines()[:55]: print(line, flush=True)
            say(f"PERF_END|{tgt}")

# 6. Core snapshot & no-snapshot (modules stay cached!)
for cfg_name, flags in [
    ("core_snap", ["--@rules_flutter//flutter:test_snapshot_kind=core"]),
    ("no_snap", ["--@rules_flutter//flutter:test_snapshot=false"]),
]:
    say(f"BUILD_CFG|{cfg_name}")
    sh(["bazel", "test", "--jobs=4", "--local_test_jobs=1", "--nocache_test_results",
        f"--run_under={wrap_sh}", "--spawn_strategy=local", "--noshow_progress",
        *flags, f"//{PKG}:prof_empty_widget", f"//{PKG}:prof_least", f"//{PKG}:prof_median"],
       cwd=WS, capture=True, check=False, timeout=300)
    for n in ("prof_empty_widget", "prof_least", "prof_median"):
        lp = f"{WS}/bazel-testlogs/{PKG}/{n}/test.log"
        m = re.findall(r"(\d+) instructions", read(lp)) if os.path.exists(lp) else []
        say(f"CFG|{cfg_name}|{n}|{int(m[-1])/G:.3f} G" if m else f"CFG|{cfg_name}|{n}|MISSING")
    sh(["bazel", "test", "--jobs=4", "--local_test_jobs=1", "--nocache_test_results",
        f"--run_under={dump_sh}", "--spawn_strategy=local", "--noshow_progress",
        *flags, f"//{PKG}:prof_median"], cwd=WS, capture=True, check=False, timeout=180)
    if os.path.exists(f"{LAB}/env_prof_median.txt"):
        kv = dict(line.split("=", 1) for line in read(f"{LAB}/env_prof_median.txt").splitlines() if line.startswith("FLUTTER_TEST_"))
        rf_dir = f"{bbin}/{PKG}/prof_median.runfiles"
        sizes = {k.removeprefix("FLUTTER_TEST_"): round(dir_size(resolve_rf(rf_dir, v))/(1024*1024), 3)
                 for k, v in kv.items() if k in ("FLUTTER_TEST_DILL", "FLUTTER_TEST_PART", "FLUTTER_TEST_BASE_DILL", "FLUTTER_TEST_SNAPSHOT")}
        say(f"CFG_SIZES_MB|{cfg_name}|prof_median|{json.dumps(sizes)}")
        if "FLUTTER_TEST_SNAPSHOT" in kv:
            sp = resolve_rf(rf_dir, kv["FLUTTER_TEST_SNAPSHOT"])
            if sp and os.path.isdir(sp):
                say(f"CFG_SNAP_FILES|{cfg_name}|" + json.dumps({fn: os.path.getsize(os.path.join(sp, fn)) for fn in sorted(os.listdir(sp))}))

# 7. Stock `flutter test` comparison
say("STOCK_PUB_GET")
sh([fbin, "--suppress-analytics", "pub", "get"], WS + "/" + PKG, check=False, timeout=180)
stock_testers = glob.glob(FLUTTER + "/bin/cache/artifacts/engine/linux-*/flutter_tester")
say(f"STOCK_TESTERS={stock_testers}")
if stock_testers:
    st_bin = stock_testers[0]
    st_real = st_bin + ".real"
    shutil.move(st_bin, st_real)
    st_out = LAB + "/stock_tester_insn.txt"
    st_argv = LAB + "/stock_tester_argv.txt"
    st_env = LAB + "/stock_tester_env.txt"
    st_dsz = LAB + "/stock_tester_dill_bytes.txt"
    write(st_bin, f"""#!/bin/bash
printf "%s\\n" "$@" > {st_argv}
stat -c %s "${{@: -1}}" > {st_dsz} 2>/dev/null || echo 0 > {st_dsz}
env | grep -E '^(FLUTTER_TEST|UNIT_TEST_ASSETS|APP_NAME)' | sort > {st_env}
exec {C_INSN} -o {st_out} {st_real} "$@"
""")
    os.chmod(st_bin, 0o755)
    try:
        for label, rel in [
            ("empty_unit", "test/_prof_empty_unit_test.dart"),
            ("empty_widget", "test/_prof_empty_widget_test.dart"),
            ("empty_pump", "test/_prof_empty_pump_test.dart"),
            ("least", chosen["least"]),
            ("median", chosen["median"]),
            ("median2", chosen["median2"]),
        ]:
            vals_tot, vals_tst = [], []
            rc = 0
            for _ in range(2):
                if os.path.exists(st_out): os.remove(st_out)
                nt, rc, _, _ = count_cmd([fbin, "test", "--no-pub", rel], cwd=WS + "/" + PKG, timeout=180)
                tn = None
                if os.path.exists(st_out):
                    m = re.search(r"(\d+) instructions", read(st_out))
                    if m: tn = int(m.group(1))
                vals_tot.append(nt); vals_tst.append(tn)
            argv_l = read(st_argv).splitlines() if os.path.exists(st_argv) else []
            dill_sz = int(read(st_dsz).strip()) if os.path.exists(st_dsz) and read(st_dsz).strip().isdigit() else 0
            say(f"STOCK|{label}|rc={rc}|total={[round(x/G,3) if x else None for x in vals_tot]}|tester={[round(x/G,3) if x else None for x in vals_tst]}|dill_mb={round(dill_sz/(1024*1024),3)}")
            if label in ("empty_widget", "median"):
                say(f"STOCK_ARGV|{label}|{json.dumps(argv_l)}")
                if os.path.exists(st_env):
                    say(f"STOCK_ENV|{label}|{json.dumps(read(st_env).splitlines())}")
    finally:
        shutil.move(st_real, st_bin)

# 7b. Direct Dart micro-probes using stock SDK + .dart_tool/package_config.json
# Measures kernel-load + JIT (importing median without running), binding alone (no RemoteListener/WS), and pump!
pkg_cfg = WS + "/.dart_tool/package_config.json"
if not os.path.exists(pkg_cfg):
    pkg_cfg = WS + "/" + PKG + "/.dart_tool/package_config.json"
if os.path.exists(pkg_cfg) and dartaot_bin and fe_snap and plat_dir and "prof_median" in captured_tester_args:
    probes = {
        "direct_exit0": "import 'dart:io';\nvoid main() => exit(0);\n",
        "direct_binding": "import 'dart:io';\nimport 'package:flutter_test/flutter_test.dart';\nvoid main() { TestWidgetsFlutterBinding.ensureInitialized(); exit(0); }\n",
        "direct_median_import": f"import 'dart:io';\nimport '{WS}/{PKG}/{chosen['median']}' as t;\nvoid main() {{ if (identical(t.main, null)) stdout.writeln('x'); exit(0); }}\n",
        "direct_least_import": f"import 'dart:io';\nimport '{WS}/{PKG}/{chosen['least']}' as t;\nvoid main() {{ if (identical(t.main, null)) stdout.writeln('x'); exit(0); }}\n",
    }
    flags_only = list(captured_tester_args["prof_median"][:-1])
    cwd_m, tenv_m, _, _ = tester_env_for("prof_median")
    for pname, code in probes.items():
        psrc = LAB + f"/{pname}.dart"
        pdill = LAB + f"/{pname}.dill"
        write(psrc, code)
        r_p = sh([dartaot_bin, fe_snap, "--sdk-root", plat_dir + "/", "--target=flutter",
                  "--packages", pkg_cfg, "--output-dill", pdill, psrc],
                 cwd=WS + "/" + PKG, capture=True, check=False, timeout=120)
        if r_p.returncode == 0 and os.path.exists(pdill):
            sz = round(os.path.getsize(pdill) / (1024*1024), 3)
            m, vals, rc = count_median([real_tester, *flags_only, pdill], cwd=cwd_m, env=tenv_m, reps=3, timeout=60)
            say(f"PROBE|{pname}|dill_mb={sz}|rc={rc}|med={m/G:.3f} G|all={[round(x/G,3) for x in vals]}" if m is not None else f"PROBE|{pname}|dill_mb={sz}|rc={rc}|NONE")
        else:
            say(f"PROBE|{pname}|FE_RC={r_p.returncode}|err={r_p.stderr[-250:]}")

# 8. no_part last (may rebuild modules)
say("BUILD_CFG|no_part")
sh(["bazel", "test", "--jobs=4", "--local_test_jobs=1", "--nocache_test_results",
    f"--run_under={wrap_sh}", "--spawn_strategy=local", "--noshow_progress",
    "--@rules_flutter//flutter:flutter_test_part=false",
    f"//{PKG}:prof_empty_widget", f"//{PKG}:prof_least", f"//{PKG}:prof_median"],
   cwd=WS, capture=True, check=False, timeout=600)
for n in ("prof_empty_widget", "prof_least", "prof_median"):
    lp = f"{WS}/bazel-testlogs/{PKG}/{n}/test.log"
    m = re.findall(r"(\d+) instructions", read(lp)) if os.path.exists(lp) else []
    say(f"CFG|no_part|{n}|{int(m[-1])/G:.3f} G" if m else f"CFG|no_part|{n}|MISSING")

say("DONE")
PY
