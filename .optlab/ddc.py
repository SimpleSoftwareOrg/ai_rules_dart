#!/usr/bin/env python3
"""ddc.py WORKSPACE OUT ROUNDS: the dev compiler (DDC) on the inputs of //:web's dart2wasm action, outside Bazel.

Three ways, each timed on the same edits as webab.py (app body, lib comment, lib API):
  whole     one DDC process per edit, whole program from source (what one Bazel action would do)
  modular   three DDC modules (ext = every non-workspace package, lib = counter_lib + counter_plugin, app = the rest),
            each with the summaries of the ones below; an edit recompiles its module, and the app only when a summary changed
  fes       the incremental frontend_server with --target=dartdevc, as `flutter run -d chrome` keeps it (one process, recompile)
Then writes three static bundles for boot.py: OUT/bundle_whole, OUT/bundle_modular, OUT/bundle_fes (copies of //:web_js's debug
bundle with the DDC files and a loader in place of main.dart.js)."""
import glob, hashlib, json, os, re, shutil, subprocess, sys, time
ws, out, rounds = sys.argv[1], os.path.abspath(sys.argv[2]), int(sys.argv[3])
os.makedirs(out, exist_ok=True); os.chdir(ws)
SUMMARY = os.environ.get("GITHUB_STEP_SUMMARY", "/dev/null")
def note(s): print(s, flush=True); open(SUMMARY, "a").write(s + "\n")
def q(cmd, **kw): return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, **kw)

execroot = subprocess.run(["bazel", "info", "-c", "dbg", "execution_root"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, check=True).stdout.strip()
aq = subprocess.run(["bazel", "aquery", "-c", "dbg", 'mnemonic("FlutterDart2Wasm", //:web)', "--output=jsonproto"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, check=True)
args = json.JSONDecoder().raw_decode(aq.stdout[aq.stdout.index("{"):])[0]["actions"][0]["arguments"]
print("dart2wasm action:", " ".join(args), flush=True)
dart = args[args.index("--") + 1]
sdk_bin = os.path.join(execroot, os.path.dirname(dart))
rt = sdk_bin + "/dartaotruntime"
roots = [os.path.normpath(os.path.join(execroot, a.split("=", 1)[1])) for a in args if a.startswith("--multi-root=")] or [execroot]
pkgs = os.path.join(execroot, [a for a in args if a.startswith("--packages=")][0].split("=", 1)[1])
plat = [a for a in args if a.startswith("--extra-compiler-option=--platform=")][0].split("=", 2)[2]
websdk = os.path.join(execroot, os.path.dirname(os.path.dirname(plat)))
outline = websdk + "/kernel/ddc_outline.dill"
main_rel = re.sub(r"^(\./)?bazel-out/[^/]+/(bin|genfiles)/", "", args[-1])
main_uri = "org-dartlang-app:///" + main_rel
defines = []
for a in args:
    if not a.startswith("-D"): continue
    a = {"-DFLUTTER_WEB_USE_SKIA=false": "-DFLUTTER_WEB_USE_SKIA=true", "-DFLUTTER_WEB_USE_SKWASM=true": "-DFLUTTER_WEB_USE_SKWASM=false"}.get(a, a)
    if a.startswith("-DFLUTTER_WEB_CANVASKIT_URL="): a = "-DFLUTTER_WEB_CANVASKIT_URL=canvaskit/"
    if a not in defines: defines.append(a)
dart_sdk_js = ([f for f in (websdk + "/kernel/ddc/canary/dart_sdk.js", websdk + "/kernel/ddcLibraryBundle-canvaskit/dart_sdk.js") if os.path.exists(f)] or [None])[0]
dart_sdk_dir = os.path.dirname(sdk_bin)
loader_js = dart_sdk_dir + "/lib/dev_compiler/ddc/ddc_module_loader.js"
mapper_js = dart_sdk_dir + "/lib/dev_compiler/web/dart_stack_trace_mapper.js"
print(f"sdk {dart_sdk_dir} ({open(dart_sdk_dir + '/version').read().strip()}), web sdk {websdk}, outline {os.path.getsize(outline)} B, dart_sdk.js {dart_sdk_js}\n"
      f"roots {roots}\npackages {pkgs}\nmain {main_uri}\ndefines {defines}", flush=True)
for f in (rt, outline, dart_sdk_js or "-", loader_js, mapper_js, sdk_bin + "/snapshots/dartdevc_aot.dart.snapshot", sdk_bin + "/snapshots/frontend_server_aot.dart.snapshot"):
    print(("ok      " if os.path.exists(f) else "MISSING ") + f)

LIB = "packages/counter_lib/lib/counter_lib.dart"
def sub(path, a, b):
    s = open(path).read(); t = re.sub(a, b, s, count=1); assert t != s, (path, a); open(path, "w").write(t)
def add(path, text): open(path, "a").write(text)
EDITS = [
    ("app body", lambda: sub("lib/marks.dart", r"'app\d+'", f"'app{time.time_ns()}'"), "package:counter/marks.dart"),
    ("lib comment", lambda: add(LIB, "// edited\n"), "package:counter_lib/counter_lib.dart"),
    ("lib API", lambda: add(LIB, f"\n/// New.\nint f{time.time_ns()}() => 1;\n"), "package:counter_lib/counter_lib.dart"),
]

DDC = [rt, sdk_bin + "/snapshots/dartdevc_aot.dart.snapshot", "--modules=ddc", "--canary", "--dart-sdk-summary=" + outline, "--packages=" + pkgs,
       "--multi-root-scheme=org-dartlang-app"] + ["--multi-root=" + r for r in roots] + ["--experimental-emit-debug-metadata"] + defines
def ddc(name, inputs, summaries, d):
    os.makedirs(d, exist_ok=True)
    cmd = DDC + [f"--summary={d}/{s}.dill={s}" for s in summaries] + ["-o", f"{d}/{name}.js"] + inputs
    t = time.perf_counter(); r = q(cmd); w = time.perf_counter() - t
    if r.returncode:
        print(r.stdout[-12000:]); print("FAILED: " + " ".join(cmd)); raise SystemExit(f"ddc {name} failed")
    if r.stdout.strip(): print(r.stdout[-2000:])
    return w
def digest(p): return hashlib.sha256(open(p, "rb").read()).hexdigest() if os.path.exists(p) else None
results = {}

# 1. whole program, one process per edit.
def whole():
    d = out + "/whole"; w0 = ddc("main", [main_uri], [], d)
    note(f"DDC whole program, cold: {w0:.2f} s, main.js {os.path.getsize(d + '/main.js') // 1024} KiB")
    S = []
    for i in range(rounds * len(EDITS)):
        n, f, _ = EDITS[i % len(EDITS)]; f(); w = ddc("main", [main_uri], [], d); S.append((n, w)); print(f"whole {n}: {w:.2f} s", flush=True)
    results["whole"] = {"cold": w0, "edits": S}

# 2. modular: ext / lib / app.
OWN = {"counter", "counter_lib", "counter_plugin"}
def scan_ext():
    files = glob.glob("lib/**/*.dart", recursive=True) + glob.glob("packages/*/lib/**/*.dart", recursive=True) + glob.glob("bazel-bin/*.dart") + glob.glob("bazel-bin/lib/**/*.dart", recursive=True)
    uris = set()
    for f in files:
        for m in re.finditer(r"""^\s*(?:import|export)\s+['"](package:([^/]+)/[^'"]+)['"]""", open(f).read(), re.M):
            if m[2] not in OWN: uris.add(m[1])
    return sorted(uris)
def lib_uris():
    u = []
    for p in ("counter_lib", "counter_plugin"):
        for f in sorted(glob.glob(f"packages/{p}/lib/**/*.dart", recursive=True)): u.append(f"package:{p}/" + os.path.relpath(f, f"packages/{p}/lib"))
    return u
def modular():
    d = out + "/modular"; ext = scan_ext(); print("ext inputs:", ext, flush=True)
    we = ddc("ext", ext, [], d); wl = ddc("lib", lib_uris(), ["ext"], d); wa = ddc("app", [main_uri], ["ext", "lib"], d)
    note(f"DDC modular, cold: ext {we:.2f} s ({os.path.getsize(d + '/ext.js') // 1024} KiB), lib {wl:.2f} s, app {wa:.2f} s ({os.path.getsize(d + '/app.js') // 1024} KiB)")
    S = []
    for i in range(rounds * len(EDITS)):
        n, f, _ = EDITS[i % len(EDITS)]; f(); w = 0.0; mods = []
        if n.startswith("lib"):
            before = digest(d + "/lib.dill"); w += ddc("lib", lib_uris(), ["ext"], d); mods.append("lib")
            if digest(d + "/lib.dill") != before: w += ddc("app", [main_uri], ["ext", "lib"], d); mods.append("app")
        else:
            w += ddc("app", [main_uri], ["ext", "lib"], d); mods.append("app")
        S.append((n, w, mods)); print(f"modular {n}: {w:.2f} s ({'+'.join(mods)})", flush=True)
    results["modular"] = {"cold": [we, wl, wa], "edits": S}

# 3. incremental frontend_server, as the stock tool keeps it.
def fes():
    d = out + "/fes"; os.makedirs(d, exist_ok=True)
    cmd = [rt, sdk_bin + "/snapshots/frontend_server_aot.dart.snapshot", "--sdk-root", websdk + "/", "--incremental", "--target=dartdevc",
           "--experimental-emit-debug-metadata"] + defines + ["--output-dill", d + "/app.dill", "--packages", pkgs, "--track-widget-creation",
           "--filesystem-scheme", "org-dartlang-app"]
    for r in roots: cmd += ["--filesystem-root", r]
    cmd += ["--platform", "file://" + outline, "--verbosity=error", "--dartdevc-canary", "--dartdevc-module-format=ddc"]
    p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1)
    def result():
        key = None; lines = []
        while True:
            line = p.stdout.readline()
            if not line: raise SystemExit("frontend_server ended:\n" + "".join(lines[-200:]))
            lines.append(line)
            if key is None and line.startswith("result "): key = line.split()[1]; continue
            if key and line.startswith(key + " "):
                parts = line.split(); errs = int(parts[-1])
                if errs: print("".join(lines[-200:]))
                return parts[1], errs
    t = time.perf_counter(); p.stdin.write(f"compile {main_uri}\n"); p.stdin.flush(); dill, errs = result(); w0 = time.perf_counter() - t
    p.stdin.write("accept\n"); p.stdin.flush()
    if errs: raise SystemExit("frontend_server: compile errors")
    shutil.copytree(d, out + "/fes_full", dirs_exist_ok=True)
    note(f"frontend_server (dartdevc) first compile: {w0:.2f} s, {os.path.getsize(dill + '.sources') // 1024} KiB of sources")
    S = []
    for i in range(rounds * len(EDITS)):
        n, f, uri = EDITS[i % len(EDITS)]; f(); k = f"k{i}"
        t = time.perf_counter(); p.stdin.write(f"recompile {main_uri} {k}\n{uri}\n{k}\n"); p.stdin.flush(); dill, errs = result(); w = time.perf_counter() - t
        p.stdin.write("accept\n"); p.stdin.flush()
        man = json.load(open(dill + ".json")); S.append((n, w, len(man))); print(f"fes {n}: {w:.3f} s, {len(man)} module(s) written: {sorted(man)[:4]}", flush=True)
        if errs: raise SystemExit("frontend_server: recompile errors")
    p.stdin.write("quit\n"); p.stdin.flush(); p.wait(timeout=60)
    results["fes"] = {"cold": w0, "edits": S}

# Static bundles for the boot check.
SIMPLE_LOADER = r'''
window.$dartCreateScript = (function() {
  const scripts = Array.from(document.getElementsByTagName("script"));
  let nonce;
  scripts.some(script => (nonce = script.nonce || script.getAttribute("nonce")));
  if (nonce) { return function() { const s = document.createElement("script"); s.nonce = nonce; return s; }; }
  return function() { return document.createElement("script"); };
})();
const forceLoadModule = function (relativeUrl, root) {
  const actualRoot = root ?? _currentDirectory;
  return new Promise(function(resolve, reject) {
    const script = self.$dartCreateScript();
    script.onload = resolve; script.onerror = reject;
    script.src = actualRoot + relativeUrl;
    document.head.appendChild(script);
  });
};
'''
BOOTSTRAP = r'''
const _currentDirectory = (function () {
  const _url = document.currentScript.src;
  const lastSlash = _url.lastIndexOf('/');
  if (lastSlash == -1) return _url;
  return _url.substring(0, lastSlash + 1);
})();
''' + SIMPLE_LOADER + r'''
(function() {
  let prerequisiteScripts = [
    {"src": "ddc_module_loader.js", "id": "ddc_module_loader \x00"},
    {"src": "dart_stack_trace_mapper.js", "id": "dart_stack_trace_mapper \x00"}
  ];
  let prerequisiteLoads = [];
  for (let i = 0; i < prerequisiteScripts.length; i++) prerequisiteLoads.push(forceLoadModule(prerequisiteScripts[i].src));
  Promise.all(prerequisiteLoads).then((_) => afterPrerequisiteLogic());
  const afterPrerequisiteLogic = function() {
    window.$dartLoader.rootDirectories.push(_currentDirectory);
    let scripts = [{"src": "dart_sdk.js", "id": "dart_sdk"}, {"src": "main_module.bootstrap.js", "id": "data-main"}];
    let loadConfig = new window.$dartLoader.LoadConfiguration();
    loadConfig.isWindows = false;
    loadConfig.bootstrapScript = scripts[scripts.length - 1];
    loadConfig.loadScriptFn = function(loader) { loader.addScriptsToQueue(scripts, null); loader.loadEnqueuedModules(); };
    loadConfig.ddcEventForLoadStart = 1; loadConfig.ddcEventForLoadedOk = 2; loadConfig.ddcEventForLoadedError = 3;
    let loader = new window.$dartLoader.DDCLoader(loadConfig);
    prerequisiteScripts.forEach(script => loader.registerScript(script));
    window.$dartLoader.loadConfig = loadConfig;
    window.$dartLoader.loader = loader;
    loader.nextAttempt();
  };
})();
'''
def main_module(entry, scripts):
    return r'''/* ENTRYPOINT_EXTENTION_MARKER */
(function() {
  const appName = "org-dartlang-app:///%s";
  dartDevEmbedder.debugger.registerDevtoolsFormatter();
  const onLoadEndSrc = 'on_load_end_bootstrap.js';
  window.$dartLoader.loadConfig.bootstrapScript = {src: onLoadEndSrc, id: onLoadEndSrc};
  window.$dartLoader.loadConfig.tryLoadBootstrapScript = true;
  window.$onLoadEndCallback = function() {
    const child = {};
    child.main = function() { dartDevEmbedder.runMain(appName, {nativeNonNullAsserts: true}); };
    /* MAIN_EXTENSION_MARKER */
    child.main();
  }
})();
var scripts = %s;
window.$dartLoader.loadConfig.loadScriptFn = function(loader) { loader.addScriptsToQueue(scripts, null); loader.loadEnqueuedModules(); };
window.$dartLoader.loader.nextAttempt();
''' % (entry, json.dumps(scripts, indent=1))
def bundle(name, files, scripts):
    dst = out + "/bundle_" + name; shutil.rmtree(dst, ignore_errors=True)
    shutil.copytree("bazel-bin/web_js_web", dst, symlinks=False)
    os.chmod(dst, 0o755)
    for root, dirs, fs in os.walk(dst):
        for x in dirs + fs: os.chmod(os.path.join(root, x), 0o755)
    shutil.copy("bazel-bin/web_js_dev_flutter_bootstrap.js", dst + "/flutter_bootstrap.js")
    for f in glob.glob(dst + "/main.dart.js*"): os.remove(f)
    open(dst + "/main.dart.js", "w").write(BOOTSTRAP)
    shutil.copy(loader_js, dst + "/ddc_module_loader.js"); shutil.copy(mapper_js, dst + "/dart_stack_trace_mapper.js"); shutil.copy(dart_sdk_js, dst + "/dart_sdk.js")
    open(dst + "/on_load_end_bootstrap.js", "w").write("window.$onLoadEndCallback();\n")
    open(dst + "/main_module.bootstrap.js", "w").write(main_module(main_rel, scripts))
    for rel, data in files:
        p = os.path.join(dst, rel); os.makedirs(os.path.dirname(p), exist_ok=True); open(p, "wb").write(data)
    n = sum(len(fs) for _, _, fs in os.walk(dst)); size = sum(os.path.getsize(os.path.join(r, f)) for r, _, fs in os.walk(dst) for f in fs)
    note(f"bundle {name}: {len(scripts)} module scripts, {n} files, {size / 1e6:.1f} MB")
def meta_scripts(meta_texts, fallback):
    s = []
    for t in meta_texts:
        try:
            m = json.loads(t); u = m["moduleUri"]; s.append({"src": u[1:] if u.startswith("/") else u, "id": m["name"]})
        except Exception as e: print("metadata not read:", e, t[:200])
    return s or fallback
def bundles():
    if "whole" in results:
        d = out + "/whole"; f = [("main.js", open(d + "/main.js", "rb").read())]
        mt = [open(d + "/main.js.metadata").read()] if os.path.exists(d + "/main.js.metadata") else []
        print("whole metadata:", mt[0][:300] if mt else "none")
        bundle("whole", f, [{"src": "main.js", "id": "main"}])
    if "modular" in results:
        d = out + "/modular"; f = [(m + ".js", open(f"{d}/{m}.js", "rb").read()) for m in ("ext", "lib", "app")]
        bundle("modular", f, [{"src": m + ".js", "id": m} for m in ("ext", "lib", "app")])
    if "fes" in results:
        d = out + "/fes_full"; code = open(d + "/app.dill.sources", "rb").read(); meta = open(d + "/app.dill.metadata", "rb").read()
        man = json.load(open(d + "/app.dill.json")); files = []; mts = []
        for path, o in man.items():
            rel = path[1:] if path.startswith("/") else path; files.append((rel, code[o["code"][0]:o["code"][1]])); mts.append(meta[o["metadata"][0]:o["metadata"][1]].decode())
        bundle("fes", files, meta_scripts(mts, [{"src": r, "id": r} for r, _ in files]))

failed = []
for name, fn in (("fes", fes), ("modular", modular), ("whole", whole)):
    try: fn()
    except SystemExit as e: print(f"{name} FAILED: {e}"); failed.append(name)
    except Exception as e: import traceback; traceback.print_exc(); failed.append(name)
import statistics as st
rows = ["", "| way | cold | app body | lib comment | lib API | all edits median |", "|---|---|---|---|---|---|"]
for k in ("fes", "modular", "whole"):
    if k not in results: rows.append(f"| {k} | failed | | | | |"); continue
    r = results[k]; per = lambda n: st.median([e[1] for e in r["edits"] if e[0] == n])
    cold = r["cold"] if not isinstance(r["cold"], list) else sum(r["cold"])
    rows.append(f"| {k} | {cold:.2f} s | {per('app body'):.2f} | {per('lib comment'):.2f} | {per('lib API'):.2f} | {st.median([e[1] for e in r['edits']]):.2f} s |")
note("\n".join(rows) + "\n")
json.dump(results, open(os.environ.get("GITHUB_WORKSPACE", out) + "/optlab-out/ddc.json", "w"))
try: bundles()
except Exception: import traceback; traceback.print_exc(); failed.append("bundles")
sys.exit(1 if failed else 0)
