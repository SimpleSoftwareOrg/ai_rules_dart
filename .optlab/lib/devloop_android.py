"""devloop_android.py (devloop2.py for an Android emulator): the app's output comes as app.log events; LAB_SEED_HOOK runs after the
first (untimed) start of the first side; RELAUNCHES: per side that many starts in a row (the same APK installed: no install).
devloop2.py (devloop.py with checks): the dev loop on Linux desktop through the stock tool's --machine protocol, for several sides in turn.
devloop.py OUT.json STARTS EDITED_STARTS RELOADS RESTARTS NAME=DIR=ARGV(JSON list) ...
Per side: one untimed start (builds), then STARTS timed starts (process start to app.started; a new session each),
EDITED_STARTS starts each after a body edit of lib/main.dart, then one session with RELOADS hot reloads after an edit
(request to response) and RESTARTS hot restarts. Starts alternate between the sides (A B B A ...). Marks of a start: the
times of stderr lines `flutter_dev: <flutter ...>` (hand-over) and the tool's app.start / app.debugPort events."""
import collections, json, os, re, statistics as st, subprocess as sp, sys, threading, time

out, starts, edited, reloads, restarts = sys.argv[1], *map(int, sys.argv[2:6])
DART = os.environ["LAB_DART"]; BP = os.environ["LAB_BP"]; TIMED = os.environ.get("LAB_TIMED", "").split()
sides = []
for a in sys.argv[6:]:
    n, d, argv = a.split("=", 2); sides.append((n, d, json.loads(argv)))
edit_no = [0]
ANCHOR = "  Widget build(BuildContext context) {\n"


def edit(d):
    edit_no[0] += 1; p = d + "/lib/main.dart"; s = open(p).read()
    s = re.sub(r"    debugPrint\('lab-edit \d+'\);\n", "", s)
    assert ANCHOR in s; open(p, "w").write(s.replace(ANCHOR, ANCHOR + f"    debugPrint('lab-edit {edit_no[0]}');\n", 1))


class Session:
    rid = 1000
    def __init__(self, d, argv, log):
        self.t0 = time.perf_counter(); self.marks = {}; self.events = []; self.responses = {}; self.cv = threading.Condition(); self.app = None; self.ws = None; self.raw = []
        self.log = open(log, "a", buffering=1); self.log.write(f"\n=== {argv}\n")
        self.p = sp.Popen(argv, cwd=d, stdin=sp.PIPE, stdout=sp.PIPE, stderr=sp.PIPE, text=True, bufsize=1, start_new_session=True)
        threading.Thread(target=self._out, daemon=True).start(); threading.Thread(target=self._err, daemon=True).start()

    def now(self): return time.perf_counter() - self.t0

    def _out(self):
        for l in self.p.stdout:
            self.log.write(f"{self.now():8.3f} > {l}"); t = l.strip()
            if not (t.startswith("[{") and t.endswith("}]")):
                with self.cv: self.raw.append((self.now(), t)); self.cv.notify_all()
                continue
            try: msgs = json.loads(t)
            except ValueError: continue
            with self.cv:
                for m in msgs:
                    if "event" in m:
                        self.events.append((self.now(), m["event"], m.get("params")))
                        self.marks.setdefault(m["event"], self.now())
                        if m["event"] == "app.start": self.app = m["params"]["appId"]
                        if m["event"] == "app.debugPort": self.ws = m["params"].get("wsUri")
                        if m["event"] == "app.log": self.raw.append((self.now(), str((m.get("params") or {}).get("log", ""))))
                    if "id" in m and ("result" in m or "error" in m): self.responses[m["id"]] = (self.now(), m)
                self.cv.notify_all()
        with self.cv: self.cv.notify_all()

    def _err(self):
        for l in self.p.stderr:
            self.log.write(f"{self.now():8.3f} ! {l}")
            if l.startswith("flutter_dev: ") and "--machine" in l: self.marks.setdefault("handover", self.now())
            m = re.search(r"hot restart after launch took (\d+) ms", l)
            if m: self.marks["auto restart ms"] = int(m.group(1)) / 1000

    def wait(self, pred, timeout):
        end = time.time() + timeout
        with self.cv:
            while not pred():
                if self.p.poll() is not None or time.time() > end: raise RuntimeError("timeout or exit, code %s" % self.p.poll())
                self.cv.wait(1)

    def started(self, timeout=600):
        self.wait(lambda: "app.started" in self.marks, timeout); return self.marks["app.started"]

    def request(self, method, params, timeout=120):
        Session.rid += 1; rid = Session.rid
        t = self.now(); self.p.stdin.write(json.dumps([{"id": rid, "method": method, "params": params}]) + "\n"); self.p.stdin.flush()
        self.wait(lambda: rid in self.responses, timeout); r = self.responses[rid]
        res = r[1].get("result"); ok = "error" not in r[1] and (not isinstance(res, dict) or res.get("code", 0) == 0)
        return r[0] - t, ok, r[1]

    def stop(self):
        try:
            if self.app: self.request("app.stop", {"appId": self.app}, timeout=30)
        except Exception as e: self.log.write(f"stop: {e}\n")
        try: self.p.wait(30)
        except sp.TimeoutExpired: pass
        try: os.killpg(self.p.pid, 9)
        except ProcessLookupError: pass
        self.p.wait(); time.sleep(0.5)


R = {n: {"start": [], "edited start": [], "relaunch": [], "warm-up (installs)": [], "reload": [], "restart": [], "marks": []} for n, _, _ in sides}
logdir = os.path.dirname(out)


def one_start(n, d, argv, key, tries=3):
    for k in range(tries):
        s = Session(d, argv, f"{logdir}/devloop-{n}.log")
        try:
            t = s.started(); R[n][key].append(t); R[n]["marks"].append({k: round(v, 3) for k, v in s.marks.items()} | {"key": key})
            print(f"{n} {key}: {t:.2f} s {dict((k, round(v, 2)) for k, v in s.marks.items())}", flush=True); return
        except RuntimeError as e:
            print(f"{n} {key}: start FAILED ({e}); last lines: {[l for _, l in s.raw[-3:]]}; retry", flush=True)
        finally: s.stop(); time.sleep(2)


def logged(s, text, timeout=15):
    try: s.wait(lambda: any(text in l for _, l in s.raw), timeout); return True
    except RuntimeError: return False


LIBS = {}
def bp(s, d, n, what):
    lines = open(d + "/lib/main.dart").read().split("\n"); line = next(i + 1 for i, l in enumerate(lines) if "_counter++" in l)
    lib = os.path.realpath(d) + "/packages/counter_lib/lib/counter_lib.dart"; lline = next(i + 1 for i, l in enumerate(open(lib).read().split("\n")) if "final String mark" in l)
    dump = f"{logdir}/libs-{n}-{what.replace(' ', '_')}.txt"
    r = sp.run([DART, BP, s.ws, dump, "file://" + os.path.realpath(d) + f"/lib/main.dart:{line}", f"file://{lib}:{lline}"], capture_output=True, text=True, timeout=180)
    out = (r.stdout + r.stderr).strip().replace("\n", " || ")[:1200]; print(f"  breakpoints {what}: {out}", flush=True)
    if os.path.exists(dump): LIBS[(n, what)] = set(open(dump).read().split())


def reload(s, k, label):
    t, ok, r = s.request("app.restart", {"appId": s.app, "fullRestart": False, "pause": False, "reason": "lab"})
    msg = (r.get("result") or {}).get("message") if isinstance(r.get("result"), dict) else r.get("error")
    print(f"  {label}: {t:.3f} s ok={ok} ({str(msg)[:300]}); the edit ran: {logged(s, f'lab-edit {k}')}", flush=True)


def checks(n, d, argv, risky=None):
    print(f"== checks of {n}", flush=True)
    s, _ = started_session(n, d, argv, 600)
    time.sleep(1.0)
    try:
        print(f"  started; the app printed rdf-mark {sum(1 for _, l in s.raw if 'rdf-mark' in l)} time(s)", flush=True)
        bp(s, d, n, "after start")
        edit(d); k = edit_no[0]; time.sleep(0.3); reload(s, k, "reload 1")
        bp(s, d, n, "after reload")
        if risky:
            p = d + "/lib/main.dart"; src = open(p).read()
            open(p, "w").write(f"// ignore: unused_import\nimport '{risky}' as labx;\n" + src); edit(d); k = edit_no[0]; time.sleep(0.3)
            reload(s, k, f"reload importing {risky} (a library of the stock program only)")
            src = open(p).read(); open(p, "w").write(src.replace(f"// ignore: unused_import\nimport '{risky}' as labx;\n", ""))
        edit(d); k = edit_no[0]; time.sleep(0.3)
        t, ok, r = s.request("app.restart", {"appId": s.app, "fullRestart": True, "pause": False, "reason": "lab"})
        print(f"  restart: {t:.3f} s ok={ok}; the edit ran: {logged(s, f'lab-edit {k}')}", flush=True)
        bp(s, d, n, "after restart")
        edit(d); k = edit_no[0]; time.sleep(0.3); reload(s, k, "reload 2")
    except Exception as e: print(f"  checks of {n} FAILED: {e!r}", flush=True)
    finally: s.stop()


def started_session(n, d, argv, timeout, tries=3):
    """A session whose app started; a start the emulator drops ("Service has disappeared") is retried."""
    for k in range(tries):
        s = Session(d, argv, f"{logdir}/devloop-{n}.log")
        try:
            t = s.started(timeout); return s, t
        except RuntimeError as e:
            print(f"{n}: start FAILED ({e}); retry", flush=True); s.stop(); time.sleep(2)
    raise RuntimeError(f"{n}: {tries} starts failed")


for k, (n, d, argv) in enumerate(sides):  # untimed: builds what the first start needs
    s, t = started_session(n, d, argv, 900)
    try: print(f"{n} first start (untimed): {t:.1f} s", flush=True)
    finally: s.stop()
    if k == 0 and os.environ.get("LAB_SEED_HOOK"):
        r = sp.run(["bash", "-c", os.environ["LAB_SEED_HOOK"]], capture_output=True, text=True); print(r.stdout + r.stderr, flush=True)
        if r.returncode: sys.exit("seed hook failed")
ALL = sides
sides = [x for x in sides if x[0] in TIMED]
order = lambda i: sides if i % 2 == 0 else sides[::-1]
for i in range(starts):
    for n, d, argv in order(i): one_start(n, d, argv, "start")
for i in range(edited):
    for n, d, argv in order(i): edit(d); one_start(n, d, argv, "edited start")
RELAUNCHES = int(os.environ.get("RELAUNCHES", "0"))
for n, d, argv in (sides + sides[::-1] if RELAUNCHES else []):
    one_start(n, d, argv, "warm-up (installs)")
    for i in range(RELAUNCHES): one_start(n, d, argv, "relaunch")
for n, d, argv in sides:
    s, _ = started_session(n, d, argv, 600)
    try:
        for i in range(reloads):
            edit(d); time.sleep(0.3); t, ok, r = s.request("app.restart", {"appId": s.app, "fullRestart": False, "pause": False, "reason": "lab"})
            R[n]["reload"].append(t); print(f"{n} reload {i}: {t:.3f} s ok={ok}", flush=True)
        for i in range(restarts):
            t, ok, r = s.request("app.restart", {"appId": s.app, "fullRestart": True, "pause": False, "reason": "lab"})
            R[n]["restart"].append(t); print(f"{n} restart {i}: {t:.3f} s ok={ok}", flush=True)
    finally: s.stop()
byname = {n: (n, d, argv) for n, d, argv in ALL}
for n in ("fd_seed", "fd_norestart", "fd_main"):  # the seed APK first, before an edit changes the sources
    if n in byname: checks(*byname[n])
bazel_prog, stock_prog = LIBS.get(("fd_norestart", "after start"), set()), LIBS.get(("fd_main", "after start"), set())
print(f"\nlibraries: Bazel's program {len(bazel_prog)}, the stock program {len(stock_prog)}, the seed's {len(LIBS.get(('fd_seed', 'after start'), set()))}")
json.dump(R, open(out, "w"), indent=1)
f = lambda v: f"{st.median(v):.2f} ({min(v):.2f}..{max(v):.2f}, n={len(v)})" if v else "-"
print("\n| step | " + " | ".join(n for n, _, _ in sides) + " |\n|---|" + "---|" * len(sides))
for k in ("start", "edited start", "warm-up (installs)", "relaunch", "reload", "restart"): print(f"| {k} | " + " | ".join(f(R[n][k]) for n, _, _ in sides) + " |")
for n, _, _ in sides:
    for k in ("handover", "app.start", "app.debugPort", "auto restart ms"):
        for key in ("start", "relaunch"):
            v = [m[k] for m in R[n]["marks"] if k in m and m["key"] == key]
            if v: print(f"- {n} {key}, mark {k}: median {st.median(v):.2f} s")
if len(sides) >= 2:
    import math
    a, b = R[sides[0][0]]["start"], R[sides[1][0]]["start"]; d = [y - x for x, y in zip(a, b)]
    if d:
        w = sum(x < 0 for x in d); m = len(d); e = max(w, m - w); p = min(1.0, 2 * sum(math.comb(m, j) for j in range(e, m + 1)) / 2 ** m)
        print(f"\nstart, {sides[1][0]} - {sides[0][0]}: median of pairs {st.median(d):+.2f} s, faster in {w}/{m}, sign test p {p:.3f}")
