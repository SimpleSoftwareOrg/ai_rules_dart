#!/usr/bin/env python3
"""devprobe.py OUT NAME MODE ... : what an app prints (lines with `rdf-`) at each moment of a dev loop, against the Bazel build.
  exe BIN               runs the Bazel-built desktop binary for 25 s on $DISPLAY (the truth of the Bazel build).
  static DIR            serves a built web bundle, opens it in headless Chromium, collects console lines and index.html's
                        <meta name="rdf-web">.
  desk CWD [EDIT] -- CMD  a desktop dev loop (`flutter run -d linux` / `flutter_dev run -d linux`).
  web CWD [EDIT] -- CMD   a web-server dev loop, opened in headless Chromium.
EDIT is FILE:FROM:TO, an edit made after launch (and the restart flutter_dev does by itself), followed by `r` (hot reload);
then `R` (hot restart). The file is restored at the end. Phases: launch, reload, restart. JSON to OUT/NAME.json, lines to
stdout."""
import functools, http.server, json, os, re, signal, socket, subprocess, sys, threading, time, urllib.request
out, name, mode = sys.argv[1:4]; os.makedirs(out, exist_ok=True); logp = f"{out}/{name}.log"
r = {"name": name, "mode": mode, "phases": {}}
console = []
def rdf(lines): return [l.strip()[l.find("rdf-"):] for l in lines if "rdf-" in l]
def finish():
    json.dump(r, open(f"{out}/{name}.json", "w"), indent=1)
    print(f"## {name} ({mode})")
    for k, v in r.items():
        if k not in ("phases", "tail"): print(f"  {k}: {str(v)[:600]}")
    for ph, lines in r["phases"].items():
        print(f"  [{ph}]"); [print(f"    {l[:400]}") for l in dict.fromkeys(lines)]
    sys.exit(0)

if mode == "exe":
    p = subprocess.Popen([sys.argv[4]], stdout=open(logp, "w"), stderr=subprocess.STDOUT, start_new_session=True)
    time.sleep(25); r["alive_after_25s"] = p.poll() is None
    try: os.killpg(p.pid, signal.SIGKILL)
    except Exception: pass
    r["phases"]["launch"] = rdf(open(logp, errors="replace").read().splitlines())
    r["tail"] = open(logp, errors="replace").read()[-1500:]; finish()

def open_page(pw, base):
    br = pw.chromium.launch(args=["--enable-unsafe-swiftshader"]); page = br.new_context(viewport={"width": 800, "height": 600}).new_page()
    page.on("console", lambda m: console.append(m.text))
    page.on("pageerror", lambda e: console.append(f"pageerror: {e}"))
    page.goto(base, wait_until="load", timeout=120000)
    try:
        html = urllib.request.urlopen(base, timeout=30).read().decode("utf-8", "replace")
        m = re.search(r'<meta name="rdf-web" content="([^"]*)"', html); r["index_rdf_web"] = m.group(1) if m else None
    except Exception as e: r["index_rdf_web"] = f"error {e}"
    t = time.time()
    while time.time() - t < 120:
        if page.evaluate("() => !!document.querySelector('flutter-view, flt-glass-pane')"): r["booted_s"] = round(time.time() - t, 1); break
        page.wait_for_timeout(500)
    return br, page

if mode == "static":
    from playwright.sync_api import sync_playwright
    class H(http.server.SimpleHTTPRequestHandler):
        def end_headers(self):
            self.send_header("Cross-Origin-Opener-Policy", "same-origin"); self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
            self.send_header("Cache-Control", "no-store"); super().end_headers()
        def log_message(self, *a): pass
    H.extensions_map.update({".js": "text/javascript", ".mjs": "text/javascript", ".wasm": "application/wasm", ".json": "application/json"})
    s = socket.socket(); s.bind(("127.0.0.1", 0)); port = s.getsockname()[1]; s.close()
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", port), functools.partial(H, directory=sys.argv[4]))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    with sync_playwright() as pw:
        br, page = open_page(pw, f"http://127.0.0.1:{port}/"); page.wait_for_timeout(8000)
        r["phases"]["launch"] = rdf(console); r["console_other"] = [c[:200] for c in console if "rdf-" not in c][:8]; br.close()
    srv.shutdown(); finish()

cwd = sys.argv[4]; rest = sys.argv[5:sys.argv.index("--")]; cmd = sys.argv[sys.argv.index("--") + 1:]
edits = [e.split("|", 2) if "|" in e else e.split(":", 2) for e in rest]; edit = edits[0] if edits else None
proc = subprocess.Popen(cmd, cwd=cwd, stdin=subprocess.PIPE, stdout=open(logp, "w"), stderr=subprocess.STDOUT, start_new_session=True)
def log(): return open(logp, errors="replace").read()
def wait(rx, t, after=0):
    t0 = time.time()
    while time.time() - t0 < t and proc.poll() is None:
        if len(re.findall(rx, log())) > after: return True
        time.sleep(0.5)
    return False
def key(k):
    try: proc.stdin.write(k.encode()); proc.stdin.flush()
    except Exception as e: r.setdefault("errors", []).append(f"key {k}: {e}")
marks = {"log": 0, "console": 0}
def phase(ph):
    if mode == "desk" and os.environ.get("SHOT"):
        try:
            png = f"{out}/{name}-{ph}.png"; subprocess.run(["import", "-window", "root", png], check=False); r[f"red_{ph}"] = red_pixels(open(png, "rb").read())
        except Exception as e: r[f"red_{ph}"] = f"error {e}"
    lg = log(); r["phases"][ph] = rdf(lg[marks["log"]:].splitlines()) + [f"console {l}" for l in rdf(console[marks["console"]:])]
    marks["log"] = len(lg); marks["console"] = len(console)
if mode == "desk" and os.environ.get("SHOT"):
    _w = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "webdev.py")).read(); exec(_w[_w.index("def red_pixels"):_w.index('r = {"name": name')])
fdev = "flutter_dev" in " ".join(cmd); t0 = time.time(); br = None; orig = None
try:
    if mode == "web":
        from playwright.sync_api import sync_playwright
        pw = sync_playwright().start(); base = None
        while time.time() - t0 < 900 and proc.poll() is None:
            m = re.search(r"is being served at (http://\S+)", log())
            if m: base = m.group(1).rstrip("/") + "/"; break
            time.sleep(1)
        r["served_s"] = round(time.time() - t0)
        if not base: raise RuntimeError("not served")
        br, page = open_page(pw, base); page.wait_for_timeout(8000)
        def pump(s):
            t = time.time()
            while time.time() - t < s: page.wait_for_timeout(500)
        r["launched"] = True
    else:
        r["launched"] = wait(r"Flutter run key commands|To hot restart", 900); r["launch_s"] = round(time.time() - t0)
        if fdev: r["auto_restart"] = wait(r"Restarted application", 120)
        def pump(s): time.sleep(s)
        pump(8)
    phase("launch")
    if edit:
        nf = os.environ.get("NEWFILE")
        if nf:
            np_, content = nf.split("|", 1); os.makedirs(os.path.dirname(os.path.join(cwd, np_)), exist_ok=True)
            open(os.path.join(cwd, np_), "w").write(content.replace("\\n", "\n")); r["newfile"] = np_
        orig = {}
        for e in edits:
            f = os.path.join(cwd, e[0]); orig.setdefault(f, open(f).read()); t = open(f).read(); assert e[1] in t, e; open(f, "w").write(t.replace(e[1], e[2], 1))
        n = len(re.findall(r"Reloaded|reload", log())); key("r"); r["reload_seen"] = wait(r"Reloaded|reload", 120, after=n); pump(8)
        phase("reload")
    n = len(re.findall(r"Restarted application|Restarted app", log())); key("R"); r["restart_seen"] = wait(r"Restarted application|Restarted app", 120, after=n); pump(8)
    phase("restart")
except Exception as e:
    r["error"] = str(e)[:500]
finally:
    if orig:
        for f, t in orig.items(): open(f, "w").write(t)
    if br:
        try: br.close()
        except Exception: pass
    key("q")
    try: proc.wait(30)
    except Exception: os.killpg(proc.pid, signal.SIGKILL)
    r["rc"] = proc.returncode
    r["flutter_dev_lines"] = [l[:300] for l in log().splitlines() if l.startswith("flutter_dev:") or "rror" in l][:25]
    r["tail"] = log()[-2500:]
    finish()
