#!/usr/bin/env python3
"""dl.py NAME=DIR [NAME=DIR ...]: each web bundle in headless Chromium (Playwright), served with COOP/COEP, service workers
blocked. The app prints `rdf-mark start`, then `rdf-load` 3 s later just before `loadLibrary()`, then `rdf-deferred ...`.
Records the time of every program request (main.dart.*, *.part.js, *.wasm, *.mjs) and of those console lines, and says per
bundle whether each part file came AFTER `rdf-load` (lazy) or before (eager). Markdown table to stdout."""
import functools, http.server, json, re, socket, sys, threading, time
from playwright.sync_api import sync_playwright

class H(http.server.SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Cross-Origin-Opener-Policy", "same-origin"); self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
        self.send_header("Cache-Control", "no-store"); super().end_headers()
    def log_message(self, *a): pass
H.extensions_map.update({".js": "text/javascript", ".mjs": "text/javascript", ".wasm": "application/wasm", ".json": "application/json"})
PROG = re.compile(r"(main\.dart\.[a-z.]+|\.part\.js|\.wasm|\.mjs)$")
rows = ["| bundle | boots | t start | t load | t deferred | program requests (s) | parts | verdict |", "|---|---|---|---|---|---|---|---|"]
with sync_playwright() as pw:
    browser = pw.chromium.launch(args=["--enable-unsafe-swiftshader"])
    for name, d in (a.split("=", 1) for a in sys.argv[1:]):
        s = socket.socket(); s.bind(("127.0.0.1", 0)); port = s.getsockname()[1]; s.close()
        srv = http.server.ThreadingHTTPServer(("127.0.0.1", port), functools.partial(H, directory=d))
        threading.Thread(target=srv.serve_forever, daemon=True).start(); base = f"http://127.0.0.1:{port}/"
        ctx = browser.new_context(service_workers="block"); page = ctx.new_page()
        reqs, marks, errs = [], {}, []
        t0 = time.perf_counter()
        def on_req(req):
            u = req.url.split("?")[0]
            if u.startswith(base) and PROG.search(u): reqs.append((round(time.perf_counter() - t0, 2), u[len(base):]))
        def on_console(m):
            for k in ("rdf-mark start", "rdf-load", "rdf-deferred"):
                if m.text.startswith(k) and k not in marks: marks[k] = (round(time.perf_counter() - t0, 2), m.text[:160])
            if m.type == "error" and len(errs) < 5: errs.append(m.text[:200])
        page.on("request", on_req); page.on("console", on_console)
        try:
            page.goto(base, wait_until="load", timeout=40000)
            while "rdf-deferred" not in marks and time.perf_counter() - t0 < 40: page.wait_for_timeout(200)
            page.wait_for_timeout(1000)
        except Exception as e:
            errs.append(f"harness: {str(e)[:200]}")
        ctx.close(); srv.shutdown()
        tl = marks.get("rdf-load", (None,))[0]
        parts = [(t, u) for t, u in reqs if u.endswith(".part.js") or re.search(r"_\d+\.(wasm|mjs)$", u)]
        if not parts: verdict = "no part files fetched"
        elif tl is None: verdict = "parts fetched, no rdf-load seen"
        else: verdict = "LAZY" if all(t >= tl for t, _ in parts) else "EAGER: " + ", ".join(u for t, u in parts if t < tl)
        print(json.dumps({"bundle": name, "marks": marks, "requests": reqs, "errors": errs}), flush=True)
        rows.append(f"| {name} | {'rdf-deferred' in marks} | {marks.get('rdf-mark start', ('-',))[0]} | {tl} | {marks.get('rdf-deferred', ('-',))[0]} | "
                    f"{' '.join(f'{u}@{t}' for t, u in reqs)} | {len(parts)} | {verdict} |")
    browser.close()
print("\n".join(rows))
