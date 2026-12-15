#!/usr/bin/env python3
"""webdev.py OUT NAME static DIR | OUT NAME cmd CWD -- COMMAND...: opens a web app in headless Chromium (Playwright) and records
what a user would see and debug. `static`: serves DIR (COOP/COEP, no-store). `cmd`: starts COMMAND in CWD (a `flutter run -d
web-server` or `flutter_dev run -d web-server`), waits up to 900 s for its "is being served at <url>" line, then opens the
url; at the end sends `q` and stops it. Records every request (status, type, bytes), console errors, whether a <flutter-view>
appeared, index.html and flutter_bootstrap.js, the service worker script's status, and every source map the fetched scripts
name: its status, `sources` count, the sources of the app's own code (lib/, package:counter) and whether each of those
resolves (HTTP 200 from the same server) or carries sourcesContent. JSON to OUT/NAME.json, a summary to stdout."""
import functools, hashlib, http.server, json, os, re, signal, socket, subprocess, sys, threading, time, urllib.parse
from playwright.sync_api import sync_playwright

out, name, mode = sys.argv[1:4]; os.makedirs(out, exist_ok=True)
proc = None; base = None; srv = None
if mode == "static":
    class H(http.server.SimpleHTTPRequestHandler):
        def end_headers(self):
            self.send_header("Cross-Origin-Opener-Policy", "same-origin"); self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
            self.send_header("Cache-Control", "no-store"); super().end_headers()
        def log_message(self, *a): pass
    H.extensions_map.update({".js": "text/javascript", ".mjs": "text/javascript", ".wasm": "application/wasm", ".json": "application/json", ".map": "application/json"})
    s = socket.socket(); s.bind(("127.0.0.1", 0)); port = s.getsockname()[1]; s.close()
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", port), functools.partial(H, directory=sys.argv[4]))
    threading.Thread(target=srv.serve_forever, daemon=True).start(); base = f"http://127.0.0.1:{port}/"
else:
    cwd = sys.argv[4]; cmd = sys.argv[sys.argv.index("--") + 1:]
    log = open(f"{out}/{name}.log", "w")
    proc = subprocess.Popen(cmd, cwd=cwd, stdin=subprocess.PIPE, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
    t0 = time.time()
    while time.time() - t0 < 900 and proc.poll() is None:
        m = re.search(r"is being served at (http://\S+)", open(f"{out}/{name}.log", errors="replace").read())
        if m: base = m.group(1).rstrip("/") + "/"; break
        time.sleep(1)
    print(f"{name}: served at {base} after {time.time() - t0:.0f} s (process {'running' if proc.poll() is None else 'ended %s' % proc.returncode})", flush=True)
    if not base:
        print(open(f"{out}/{name}.log", errors="replace").read()[-4000:]); sys.exit(1)

def red_pixels(png):
    """Pixels with r > 200, g < 80, b < 80 in an 8-bit RGB(A) non-interlaced PNG (Playwright's screenshots)."""
    import struct, zlib
    i, idat, w = 8, b"", 0
    while i < len(png):
        n, t = struct.unpack(">I4s", png[i:i + 8]); d = png[i + 8:i + 8 + n]; i += 12 + n
        if t == b"IHDR": w, h, depth, ctype = struct.unpack(">IIBB", d[:10]); bpp = {2: 3, 6: 4}[ctype]
        elif t == b"IDAT": idat += d
    raw = zlib.decompress(idat); stride = w * bpp; prev = bytearray(stride); count = 0; pos = 0
    for _ in range(h):
        f = raw[pos]; line = bytearray(raw[pos + 1:pos + 1 + stride]); pos += 1 + stride
        for x in range(stride):
            a = line[x - bpp] if x >= bpp else 0; b = prev[x]; c = prev[x - bpp] if x >= bpp else 0
            if f == 1: line[x] = (line[x] + a) & 255
            elif f == 2: line[x] = (line[x] + b) & 255
            elif f == 3: line[x] = (line[x] + (a + b) // 2) & 255
            elif f == 4:
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                line[x] = (line[x] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        count += sum(1 for x in range(0, stride, bpp) if line[x] > 200 and line[x + 1] < 80 and line[x + 2] < 80); prev = line
    return count

r = {"name": name, "base": base, "requests": [], "errors": [], "booted": False}
APP = re.compile(r"(^|/)(lib/|packages/counter/|package:counter/|counter/)|main\.dart")
with sync_playwright() as pw:
    browser = pw.chromium.launch(args=["--enable-unsafe-swiftshader"])
    ctx = browser.new_context(viewport={"width": 800, "height": 600}); page = ctx.new_page()
    bodies = {}
    def on_resp(resp):
        try:
            u = resp.url; b = b""
            if resp.request.resource_type in ("script", "fetch", "xhr", "document", "other") and resp.status == 200:
                try: b = resp.body()
                except Exception: b = b""
            if u.split("?")[0].endswith((".js", ".mjs", ".html")) and b: bodies[u.split("?")[0]] = b[-400:].decode("utf-8", "replace")
            r["requests"].append({"url": u[len(base):] if u.startswith(base) else u, "status": resp.status, "type": resp.request.resource_type, "bytes": len(b)})
        except Exception as e: r["errors"].append(f"harness response: {e}")
    page.on("response", on_resp)
    page.on("console", lambda m: m.type in ("error", "warning") and len(r["errors"]) < 30 and r["errors"].append(f"{m.type}: {m.text[:300]}"))
    page.on("pageerror", lambda e: len(r["errors"]) < 30 and r["errors"].append(f"pageerror: {str(e)[:300]}"))
    t1 = time.perf_counter()
    try:
        page.goto(base, wait_until="load", timeout=120000)
        while time.perf_counter() - t1 < 120:
            if page.evaluate("() => !!document.querySelector('flutter-view, flt-glass-pane')"): r["booted"] = True; break
            page.wait_for_timeout(500)
        r["boot_s"] = round(time.perf_counter() - t1, 1); page.wait_for_timeout(5000)
        png = page.screenshot(path=f"{out}/{name}.png"); r["red_pixels"] = red_pixels(png)
    except Exception as e: r["errors"].append(f"harness: {str(e)[:300]}")
    def get(path):
        try:
            resp = ctx.request.get(urllib.parse.urljoin(base, path), timeout=30000); return resp.status, resp.body()
        except Exception as e: return f"error {e}"[:120], b""
    for f in ("index.html", "flutter_bootstrap.js", "flutter_service_worker.js", "flutter.js", "manifest.json", "version.json",
              "assets/AssetManifest.bin.json", "assets/FontManifest.json", "assets/fonts/MaterialIcons-Regular.otf", "assets/assets/a.txt",
              "assets/fonts/Hello.ttf", "assets/NOTICES"):
        st, b = get(f); r.setdefault("files", {})[f] = {"status": st, "bytes": len(b), "sha": hashlib.sha256(b).hexdigest()[:12]}
        if f in ("index.html", "flutter_bootstrap.js", "assets/FontManifest.json") and st == 200:
            open(f"{out}/{name}.{f.replace('/', '_')}", "wb").write(b)
    maps = {}
    for u, tail in bodies.items():
        m = re.search(r"//[#@] sourceMappingURL=(\S+)\s*$", tail)
        if m: maps[u] = urllib.parse.urljoin(u, m.group(1))
    r["scripts_with_map"] = len(maps); r["maps"] = []
    for js, mu in list(maps.items())[:400]:
        e = {"script": js[len(base):] if js.startswith(base) else js, "map": mu[len(base):] if mu.startswith(base) else mu}
        st, b = get(mu); e["status"] = st
        if st == 200:
            try:
                sm = json.loads(b); srcs = sm.get("sources", []); root = sm.get("sourceRoot", "") or ""
                e.update(n_sources=len(srcs), sourceRoot=root, has_content=bool(sm.get("sourcesContent")),
                         schemes=sorted({(s.split(":", 1)[0] + ":") if re.match(r"^[a-z-]+:", s) else ("abs" if s.startswith("/") else "rel") for s in srcs}))
                app = [s for s in srcs if APP.search(s)]
                e["app_sources"] = []
                for s in app[:15]:
                    su = urllib.parse.urljoin(mu, root + s) if not re.match(r"^[a-z-]+:", s) or s.startswith("http") else s
                    ss = get(su)[0] if su.startswith("http") else "not fetchable"
                    e["app_sources"].append({"source": s, "resolved": su[len(base):] if su.startswith(base) else su, "status": ss})
                e["sample"] = srcs[:3]
            except Exception as ex: e["error"] = str(ex)[:200]
        r["maps"].append(e)
    browser.close()
if proc:
    try: proc.stdin.write(b"q\n"); proc.stdin.flush()
    except Exception: pass
    try: proc.wait(30)
    except Exception: os.killpg(proc.pid, signal.SIGKILL)
if srv: srv.shutdown()
json.dump(r, open(f"{out}/{name}.json", "w"), indent=1)
bad = [q for q in r["requests"] if isinstance(q["status"], int) and q["status"] >= 400]
print(f"## {name}: red pixels of the CupertinoIcons glyph {r.get('red_pixels')}; booted {r['booted']} in {r.get('boot_s')} s, {len(r['requests'])} requests, {len(bad)} failed: {[q['url'] for q in bad][:10]}")
print("files:", json.dumps(r.get("files")))
try: print("FontManifest.json:", open(f"{out}/{name}.assets_FontManifest.json").read()[:1500])
except Exception as e: print("FontManifest.json:", e)
print("font requests:", [q["url"] for q in r["requests"] if q["url"].endswith((".ttf", ".otf"))])
print(f"scripts naming a source map: {r['scripts_with_map']}; maps fetched 200: {sum(1 for m in r['maps'] if m.get('status') == 200)}")
for m in r["maps"]:
    if m.get("app_sources") or m.get("status") != 200:
        print(" map", json.dumps({k: m.get(k) for k in ("script", "map", "status", "n_sources", "sourceRoot", "has_content", "schemes", "app_sources", "sample")})[:1500])
print("errors:", json.dumps(r["errors"][:12])[:3000])
