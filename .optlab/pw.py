#!/usr/bin/env python3
"""pw.py OUTDIR NAME=DIR [NAME=DIR ...]: opens each web bundle in headless Chromium, Firefox and WebKit (Playwright), served
with COOP/COEP as the stock tool's server sends them, service workers blocked (the program choice is the loader's, not the
cache's). Config `default` is the bundle as built; config `allow` patches its flutter_bootstrap.js to pass
`config: {wasmAllowList: {blink, gecko, webkit: true}, verboseBuildSelection: true}` to `_flutter.loader.load` (only for
bundles with a wasm build). Waits up to 40 s for the app's `rdf-mark` console line, then 2 s more for late requests.
Records: booted, seconds, program files fetched (main.dart.*, canvaskit/*, skwasm*), the mark, the loader's
`_flutter.supportsDart2Wasm`, console errors, a screenshot. Prints JSON lines and a Markdown table (also to the step summary),
then the fetched program files of each rules bundle against the stock bundle of the same kind."""
import functools, http.server, json, os, re, shutil, socket, sys, tempfile, threading, time
from playwright.sync_api import sync_playwright

class H(http.server.SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Cross-Origin-Opener-Policy", "same-origin"); self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
        self.send_header("Cache-Control", "no-store"); super().end_headers()
    def log_message(self, *a): pass
H.extensions_map.update({".js": "text/javascript", ".mjs": "text/javascript", ".wasm": "application/wasm", ".json": "application/json"})

out = sys.argv[1]; os.makedirs(out, exist_ok=True)
bundles = [a.split("=", 1) for a in sys.argv[2:]]
ALLOW = "config: {wasmAllowList: {blink: true, gecko: true, webkit: true}, verboseBuildSelection: true}, "
tmp = tempfile.mkdtemp()
def variant(name, d, cfg):
    if cfg == "default": return d
    v = os.path.join(tmp, f"{name}-{cfg}")
    if os.path.isdir(v): return v
    shutil.copytree(d, v)
    p = os.path.join(v, "flutter_bootstrap.js"); s = open(p).read(); i = s.rfind("_flutter.loader.load({")
    assert i >= 0, "no _flutter.loader.load({ in " + p
    i += len("_flutter.loader.load({"); open(p, "w").write(s[:i] + ALLOW + s[i:]); return v
def has_wasm(d):
    return '"compileTarget":"dart2wasm"' in open(os.path.join(d, "flutter_bootstrap.js")).read().replace(" ", "")

def serve(d):
    s = socket.socket(); s.bind(("127.0.0.1", 0)); port = s.getsockname()[1]; s.close()
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", port), functools.partial(H, directory=d))
    threading.Thread(target=srv.serve_forever, daemon=True).start(); return srv, port

PROG = re.compile(r"(^|/)(main\.dart\.[a-z.]+|[a-z_]*\.part\.js|canvaskit/.*|skwasm[^/]*|chromium/.*)$")
rows, results = [], []
with sync_playwright() as pw:
    for bname in ("chromium", "firefox", "webkit"):
        browser = getattr(pw, bname).launch(args=["--enable-unsafe-swiftshader"] if bname == "chromium" else [])
        for name, d in bundles:
            for cfg in (("default", "allow") if has_wasm(d) else ("default",)):
                vd = variant(name, d, cfg); srv, port = serve(vd); base = f"http://127.0.0.1:{port}/"
                ctx = browser.new_context(service_workers="block", viewport={"width": 800, "height": 600}); page = ctx.new_page()
                r = {"browser": bname, "bundle": name, "config": cfg, "booted": False, "seconds": None, "mark": "", "program": [],
                     "errors": [], "console": [], "requests": 0}
                def on_req(req, r=r):
                    r["requests"] += 1; u = req.url.split("?")[0]
                    if u.startswith(base):
                        rel = u[len(base):]
                        if PROG.search(rel) and rel not in r["program"]: r["program"].append(rel)
                def on_console(m, r=r):
                    t = m.text
                    if "rdf-mark" in t and not r["booted"]: r.update(booted=True, seconds=round(time.perf_counter() - t0, 2), mark=t[:400])
                    elif m.type in ("error", "warning") and len(r["errors"]) < 8: r["errors"].append(f"{m.type}: {t[:300]}")
                    elif len(r["console"]) < 12: r["console"].append(t[:300])
                page.on("request", on_req); page.on("console", on_console)
                page.on("pageerror", lambda e, r=r: len(r["errors"]) < 8 and r["errors"].append(f"pageerror: {str(e)[:300]}"))
                t0 = time.perf_counter()
                try:
                    page.goto(base, wait_until="load", timeout=40000)
                    while not r["booted"] and time.perf_counter() - t0 < 40: page.wait_for_timeout(250)
                    page.wait_for_timeout(2000)
                    r["env"] = page.evaluate("""() => ({ua: navigator.userAgent, coi: self.crossOriginIsolated,
                        line: (window._flutter || {}).supportsDart2Wasm, webgl: !!document.createElement('canvas').getContext('webgl2')})""")
                    page.screenshot(path=os.path.join(out, f"{bname}-{name}-{cfg}.png"))
                except Exception as e:
                    r["errors"].append(f"harness: {str(e)[:300]}")
                ctx.close(); srv.shutdown()
                print(json.dumps(r), flush=True); results.append(r)
        browser.close()

def pm(r): return " ".join(w for w in r["mark"].split() if w.split("=")[0] in ("wasm", "ck", "skwasm"))
def prog(r): return " ".join(sorted(r["program"])) or "none"
rows = ["| browser | bundle | config | boots | s | program files fetched | mark (program part) | loader line | first errors |", "|---|---|---|---|---|---|---|---|---|"]
for r in results:
    mk = pm(r)
    rows.append(f"| {r['browser']} | {r['bundle']} | {r['config']} | {'yes' if r['booted'] else '**no**'} | {r['seconds'] or '-'} | {prog(r)} | {mk} | "
                f"{r.get('env', {}).get('line')} | {'; '.join(r['errors'][:2]).replace('|', '/')[:300]} |")
rows += ["", "Marks (chromium, default):", *[f"- {r['bundle']}: `{r['mark']}`" for r in results if r['browser'] == 'chromium' and r['config'] == 'default']]
rows += ["", "| browser | rules bundle | config | same program files as stock | same mark as stock |", "|---|---|---|---|---|"]
key = {(r["browser"], r["bundle"], r["config"]): r for r in results}
for r in results:
    if r["bundle"].startswith("stock"): continue
    kind = r["bundle"].split("-")[1]; s = key.get((r["browser"], "stock-" + kind, r["config"]))
    if s: rows.append(f"| {r['browser']} | {r['bundle']} | {r['config']} | {'yes' if prog(r) == prog(s) else '**no**: stock ' + prog(s)} | "
                      f"{'yes' if pm(r) == pm(s) else '**no**'} |")
uas = sorted({(r['browser'], r.get('env', {}).get('ua', '?')) for r in results})
rows += ["", *[f"- {b}: {ua}" for b, ua in uas]]
print("\n".join(rows)); open(os.environ.get("GITHUB_STEP_SUMMARY", "/dev/null"), "a").write("\n".join(rows) + "\n\n")
