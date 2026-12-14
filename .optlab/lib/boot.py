"""Emulator boot of an Android flutter_integration_test: cold (as the launcher does it, A) against a saved snapshot (B).
boot.py RUNTIME_REPO ROUNDS [APK PACKAGE]: each round runs both sides in turn; prints every step's seconds."""
import os, re, shutil, signal, statistics as st, subprocess as sp, sys, time
repo, rounds = os.path.realpath(sys.argv[1]), int(sys.argv[2]); apk, pkg = (sys.argv[3:5] + [None, None])[:2]
sdk = repo + "/sdk"; work = os.environ["RUNNER_TEMP"] + "/emu"; src = os.environ["BASE"] + "/rules_flutter/flutter/private/tools/flutter_integration_test_android.dart"
text = open(src).read(); n = [0]
cfg = text[text.index("String buildAndroidAvdConfigContent"):]; cfg = cfg[cfg.index("}) =>") + 5:cfg.index(";\n")]
cfg = "".join(re.findall(r"'(.*?)\\n'", cfg)) and "\n".join(re.findall(r"'(.*?)\\n'", cfg)) + "\n"
cfg = cfg.replace("$avdName", "test").replace("$apiLevel", "35")
def env(d, server):
    s = repo + "/sysroot"
    return {"PATH": f"{sdk}/platform-tools:{sdk}/emulator", "LD_LIBRARY_PATH": f"{sdk}/emulator/lib64:{sdk}/emulator/lib64/gles_swiftshader:{s}/usr/lib/x86_64-linux-gnu:{s}/lib/x86_64-linux-gnu",
            "HOME": d, "TMPDIR": d, "USER": "android", "LOGNAME": "android", "ANDROID_SDK_ROOT": sdk, "ANDROID_HOME": sdk, "ANDROID_AVD_HOME": d + "/.android/avd", "ANDROID_EMULATOR_HOME": d + "/.android",
            "ANDROID_USER_HOME": d + "/.android", "ANDROID_ADB_SERVER_PORT": str(server), "ADB_VENDOR_KEYS": d + "/.android", "XDG_CONFIG_HOME": d + "/.config", "XDG_CACHE_HOME": d + "/.cache", "XDG_RUNTIME_DIR": d + "/xdg-runtime", "TZ": "UTC"}
def ini(d):
    open(d + "/.android/avd/test.ini", "w").write(f"avd.ini.encoding=UTF-8\npath={d}/.android/avd/test.avd\npath.rel=avd/test.avd\ntarget=android-35\n")
def fresh(d, config):
    for x in ("/.android/avd/test.avd", "/.config", "/.cache", "/xdg-runtime"): os.makedirs(d + x)
    open(d + "/.android/avd/test.avd/config.ini", "w").write(config); ini(d)
class Emu:
    def __init__(self, d, extra):
        n[0] += 1; self.port = 5554 + 2 * (n[0] % 60); self.d, self.env, self.t = d, env(d, 42000 + n[0]), {}
        self.t0 = self.last = time.perf_counter(); self.run("start-server", serial=False); self.lap("adb server")
        args = [sdk + "/emulator/emulator", "-avd", "test", "-no-window", "-no-audio", "-no-boot-anim", "-cores", "2", "-gpu", "swiftshader_indirect", "-accel", "on", "-ports", f"{self.port},{self.port+1}", "-no-metrics"] + extra
        self.log = open(d + "/emu.log", "w"); self.p = sp.Popen(args, cwd=d, env=self.env, stdout=self.log, stderr=sp.STDOUT, start_new_session=True)
    def lap(self, k): now = time.perf_counter(); self.t[k] = now - self.last; self.last = now
    def run(self, *a, serial=True, timeout=90):
        try: return sp.run([sdk + "/platform-tools/adb"] + (["-s", f"emulator-{self.port}"] if serial else []) + list(a), env=self.env, capture_output=True, text=True, timeout=timeout)
        except sp.TimeoutExpired: return sp.CompletedProcess(a, -1, "", "timeout")
    def boot(self, limit=240):
        end = time.time() + limit; seen = False
        while time.time() < end:
            if self.p.poll() is not None: break
            if not seen: seen = self.run("wait-for-device", timeout=5).returncode == 0; continue
            if self.run("shell", "getprop", "sys.boot_completed", timeout=20).stdout.strip() == "1": self.lap("boot"); return
            time.sleep(0.1)
        print("boot failed, exit", self.p.poll()); print(open(self.d + "/emu.log").read()[-6000:]); self.kill(); raise RuntimeError("boot")
    def app(self):
        if not apk: return
        for r in (43210, 38427): self.run("reverse", f"tcp:{r}", "tcp:43210")
        self.lap("reverse"); i = self.run("install", "-r", apk); self.lap("install")
        self.run("shell", "settings", "put", "global", "time_zone", "UTC"); self.run("shell", "setprop", "persist.sys.timezone", "UTC"); self.lap("timezone")
        self.run("logcat", "-b", "all", "-c"); self.lap("logcat -c")
        c = self.run("shell", "cmd", "package", "resolve-activity", "--brief", "-c", "android.intent.category.LAUNCHER", pkg).stdout.split("\n"); c = [x.strip() for x in c if "/" in x and " " not in x.strip()][-1:]; self.lap("resolve")
        s = self.run("shell", "am", "start", "-W", "-n", *(c or ["none/none"])); self.lap("am start -W")
        self.ok = i.returncode == 0 and s.returncode == 0 and "Status: ok" in s.stdout and "Error" not in s.stdout + s.stderr
        if not self.ok: print("app did not start:", i.stdout, i.stderr, s.stdout, s.stderr)
    def rss(self):
        r = 0
        for l in sp.run(["ps", "-eo", "pgid,rss"], capture_output=True, text=True).stdout.splitlines()[1:]:
            g, k = l.split(); r += int(k) if int(g) == self.p.pid else 0
        return r // 1024
    def kill(self):
        try: os.killpg(self.p.pid, signal.SIGKILL)
        except ProcessLookupError: pass
        self.p.wait(); self.run("kill-server", serial=False, timeout=5)
def size(d): return sp.run(["du", "-sm", "--apparent-size", d], capture_output=True, text=True).stdout.split()[0], sp.run(["du", "-sm", d], capture_output=True, text=True).stdout.split()[0]
shutil.rmtree(work, ignore_errors=True); os.makedirs(work); cold = ["-no-snapshot", "-no-snapshot-save", "-no-snapshot-load", "-wipe-data"]
warmcfg = cfg.replace("fastboot.forceColdBoot=yes", "fastboot.forceColdBoot=no")
# Untimed: one cold boot of each configuration; the second one is saved.
d = work + "/w"; fresh(d, cfg); e = Emu(d, cold); e.boot(); print("untimed cold boot", {k: round(v, 1) for k, v in e.t.items()}); e.kill(); shutil.rmtree(d)
seed = work + "/seed"; haveB = False; fresh(seed, warmcfg)
try:
    t = time.perf_counter(); e = Emu(seed, ["-no-snapshot-load", "-no-snapshot-save"]); e.boot(); time.sleep(10)
    s = time.perf_counter(); r = e.run("emu", "avd", "snapshot", "save", "rdf", timeout=180); print("snapshot save:", r.returncode, r.stdout.strip(), r.stderr.strip(), f"{time.perf_counter()-s:.1f} s; made in {time.perf_counter()-t:.1f} s")
    e.run("emu", "kill"); time.sleep(3); e.kill(); print("AVD with snapshot, MB (apparent, on disk):", size(seed)); sp.run(f"cd {seed}/.android/avd/test.avd && ls -las . snapshots/rdf", shell=True)
    for f in ("multiinstance.lock", "hardware-qemu.ini.lock"): shutil.rmtree(f"{seed}/.android/avd/test.avd/{f}", ignore_errors=True) if os.path.isdir(f"{seed}/.android/avd/test.avd/{f}") else os.path.exists(f"{seed}/.android/avd/test.avd/{f}") and os.remove(f"{seed}/.android/avd/test.avd/{f}")
    haveB = True
except RuntimeError: print("no snapshot side")
res = {"A": [], "B": []}
def side(s):
    d = f"{work}/{s}{n[0]}"; t = time.perf_counter()
    if s == "A": fresh(d, cfg)
    else:
        sp.run(["cp", "-a", "--sparse=always", "--reflink=auto", seed, d], check=True); ini(d)
        for root, _, fs in os.walk(d + "/.android/avd/test.avd"):
            for f in fs:
                if f.endswith(".ini"):
                    p = root + "/" + f; x = open(p, errors="surrogateescape").read()
                    if seed in x: open(p, "w", errors="surrogateescape").write(x.replace(seed, d))
    prep = time.perf_counter() - t; e = Emu(d, cold if s == "A" else ["-snapshot", "rdf", "-no-snapshot-save"])
    try: e.boot(); e.app(); e.t["prepare"] = prep; e.t["total"] = time.perf_counter() - e.t0 + prep; e.t["rss MB"] = e.rss(); up = e.run("shell", "cat", "/proc/uptime").stdout.split()[:1]; e.kill()
    except RuntimeError: e.t = None
    log = open(d + "/emu.log").read(); print(s, {k: round(v, 2) for k, v in e.t.items()} if e.t else "FAILED", "guest uptime", up if e.t else "", "| snapshot lines:", [l for l in log.splitlines() if "snapshot" in l.lower()][:4]); sys.stdout.flush(); shutil.rmtree(d); return e.t
if haveB and side("B") is None: haveB = False; print("the snapshot does not load: cold side only")
for i in range(rounds):
    for s in (("A", "B") if i % 2 == 0 else ("B", "A")):
        if s == "B" and not haveB: continue
        r = side(s); r and res[s].append(r)
keys = list(dict.fromkeys(k for s in res for r in res[s] for k in r)); out = ["| step | A cold: median (min..max) | B snapshot: median (min..max) |", "|---|---|---|"]
f = lambda s, k: (lambda v: f"{st.median(v):.2f} ({min(v):.2f}..{max(v):.2f})" if v else "-")([r[k] for r in res[s] if k in r])
out += [f"| {k} | {f('A', k)} | {f('B', k)} |" for k in keys]; p = list(zip(res["A"], res["B"])); out.append(f"\nB faster in {sum(b['total'] < a['total'] for a, b in p)}/{len(p)} pairs (total)")
open(os.environ["GITHUB_STEP_SUMMARY"], "a").write("\n".join(out) + "\n"); print("\n".join(out))
if not haveB: sys.exit(1)
