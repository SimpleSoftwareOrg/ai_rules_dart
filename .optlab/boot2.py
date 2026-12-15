#!/usr/bin/env python3
"""boot.py NAME DIR [NAME DIR ...]: serves each web bundle (with COOP/COEP, as the stock tool's server sends them), opens it in
headless Chrome through the DevTools protocol and waits up to 90 s for the app's `rdf-mark` console line (printed on every build).
Prints the time to the first mark, the mark, and the console errors and exceptions; a table to $GITHUB_STEP_SUMMARY."""
import base64, functools, http.server, json, os, shutil, socket, struct, subprocess, sys, tempfile, threading, time, urllib.request

class H(http.server.SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Cross-Origin-Opener-Policy", "same-origin"); self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
        self.send_header("Cache-Control", "no-store"); super().end_headers()
    def log_message(self, *a): pass
H.extensions_map.update({".js": "text/javascript", ".mjs": "text/javascript", ".wasm": "application/wasm", ".json": "application/json"})

def free_port():
    s = socket.socket(); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close(); return p

class WS:
    def __init__(self, url):
        hp, path = url[len("ws://"):].split("/", 1); host, port = hp.split(":")
        self.s = socket.create_connection((host, int(port))); key = base64.b64encode(os.urandom(16)).decode()
        self.s.sendall(f"GET /{path} HTTP/1.1\r\nHost: {hp}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n".encode())
        buf = b""
        while b"\r\n\r\n" not in buf: buf += self.s.recv(4096)
        self.buf = buf.split(b"\r\n\r\n", 1)[1]; self.n = 0
    def send(self, method, params=None):
        self.n += 1; data = json.dumps({"id": self.n, "method": method, "params": params or {}}).encode(); n = len(data); mask = os.urandom(4)
        hdr = bytes([0x81]) + (bytes([0x80 | n]) if n < 126 else bytes([0x80 | 126]) + struct.pack(">H", n) if n < 65536 else bytes([0x80 | 127]) + struct.pack(">Q", n))
        self.s.sendall(hdr + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))
    def _read(self, k):
        while len(self.buf) < k:
            c = self.s.recv(65536)
            if not c: raise EOFError
            self.buf += c
        r, self.buf = self.buf[:k], self.buf[k:]; return r
    def recv(self):
        msg = b""
        while True:
            b0, b1 = self._read(2); n = b1 & 0x7F
            if n == 126: n = struct.unpack(">H", self._read(2))[0]
            elif n == 127: n = struct.unpack(">Q", self._read(8))[0]
            if b1 & 0x80: self._read(4)
            msg += self._read(n)
            if b0 & 0x80: return json.loads(msg) if (b0 & 0x0F) in (0, 1) else None

def chrome():
    for c in ("google-chrome", "google-chrome-stable", "chromium", "chromium-browser", "chrome"):
        if shutil.which(c): return shutil.which(c)
    sys.exit("no Chrome on this runner")

def boot(name, d, limit=20):
    port = free_port(); srv = http.server.ThreadingHTTPServer(("127.0.0.1", port), functools.partial(H, directory=d))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    dbg = free_port(); udd = tempfile.mkdtemp()
    p = subprocess.Popen([chrome(), "--headless=new", "--no-sandbox", "--disable-dev-shm-usage", "--no-first-run", "--enable-unsafe-swiftshader",
                          "--window-size=800,600", f"--user-data-dir={udd}", f"--remote-debugging-port={dbg}", "about:blank"],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    res = {"name": name, "booted": False, "seconds": None, "mark": "", "errors": [], "requests": 0}
    try:
        for _ in range(100):
            try: tabs = json.load(urllib.request.urlopen(f"http://127.0.0.1:{dbg}/json/list")); break
            except Exception: time.sleep(0.2)
        ws = WS([t for t in tabs if t.get("type") == "page"][0]["webSocketDebuggerUrl"])
        for m in ("Runtime.enable", "Log.enable", "Network.enable", "Page.enable"): ws.send(m)
        ws.s.settimeout(limit); t0 = time.perf_counter(); ws.send("Page.navigate", {"url": f"http://127.0.0.1:{port}/"})
        while time.perf_counter() - t0 < limit:
            m = ws.recv()
            if not m: continue
            meth = m.get("method")
            if meth == "Network.requestWillBeSent":
                res["requests"] += 1; u = m["params"]["request"]["url"].split("/")[-1]
                if u.startswith("main.dart") or u.startswith("skwasm") or u.startswith("canvaskit"): res.setdefault("program", []).append(u)
            elif meth == "Runtime.consoleAPICalled":
                text = " ".join(str(a.get("value", a.get("description", ""))) for a in m["params"]["args"])
                if m["params"]["type"] in ("error", "warning") and len(res["errors"]) < 8: res["errors"].append(text[:300])
                if "rdf-mark" in text and not os.environ.get("BOOT_WINDOW"):
                    res.update(booted=True, seconds=round(time.perf_counter() - t0, 2), mark=text[:200]); break
            elif meth == "Runtime.exceptionThrown" and len(res["errors"]) < 8:
                e = m["params"]["exceptionDetails"]; res["errors"].append(("exception: " + e.get("text", "") + " " + str(e.get("exception", {}).get("description", "")))[:300])
            elif meth == "Log.entryAdded" and m["params"]["entry"]["level"] == "error" and len(res["errors"]) < 8:
                res["errors"].append(("log: " + m["params"]["entry"]["text"] + " " + m["params"]["entry"].get("url", ""))[:300])
    except Exception as e:
        res["errors"].append(f"harness: {e!r}")
    finally:
        p.kill(); p.wait(); srv.shutdown(); shutil.rmtree(udd, ignore_errors=True)
    print(json.dumps(res, indent=1), flush=True); return res

rows = ["| bundle | program | boots (rdf-mark) | seconds to first mark | requests | first errors |", "|---|---|---|---|---|---|"]
bad = 0; a = sys.argv[1:]  # BOOT_WINDOW=1: watch the whole window, rdf-mark or not
for name, d in zip(a[::2], a[1::2]):
    if not os.path.isdir(d): rows.append(f"| {name} | missing | | | |"); bad = 1; continue
    r = boot(name, d); bad |= not r["booted"] and not os.environ.get("BOOT_WINDOW")
    rows.append(f"| {name} | program files fetched: {' '.join(r.get('program', [])) or 'none'} | {'yes' if r['booted'] else '**no**'} | {r['seconds'] or '-'} | {r['requests']} | {'; '.join(r['errors'][:3]).replace('|', '/')[:400]} |")
print("\n".join(rows)); open(os.environ.get("GITHUB_STEP_SUMMARY", "/dev/null"), "a").write("\n".join(rows) + "\n\n")
sys.exit(bad)
