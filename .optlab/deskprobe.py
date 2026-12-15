#!/usr/bin/env python3
"""deskprobe.py OUT NAME CWD -- COMMAND...: a Linux desktop dev loop (`flutter run -d linux` or `flutter_dev run -d linux`)
on the X display $DISPLAY. Waits up to 900 s for the stock tool's key-command banner, waits for flutter_dev's own hot restart
(or asks for one with `R` when the command is stock), then screenshots the screen (ImageMagick `import`) at three moments:
after launch, after the restart, and after a second `R`, counting the red pixels of the app's CupertinoIcons glyph each time.
The log, the screenshots and a JSON line go to OUT."""
import json, os, re, signal, subprocess, sys, time
out, name, cwd = sys.argv[1:4]; cmd = sys.argv[sys.argv.index("--") + 1:]
os.makedirs(out, exist_ok=True); logp = f"{out}/{name}.log"
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "webdev.py")).read()
exec(src[src.index("def red_pixels"):src.index('r = {"name": name')])
proc = subprocess.Popen(cmd, cwd=cwd, stdin=subprocess.PIPE, stdout=open(logp, "w"), stderr=subprocess.STDOUT, start_new_session=True)
def log(): return open(logp, errors="replace").read()
def wait(rx, t, after=0):
    t0 = time.time()
    while time.time() - t0 < t and proc.poll() is None:
        m = list(re.finditer(rx, log()))
        if len(m) > after: return True
        time.sleep(0.5)
    return False
def shot(tag):
    p = f"{out}/{name}-{tag}.png"
    subprocess.run(["import", "-window", "root", p], check=False)
    try: return red_pixels(open(p, "rb").read())
    except Exception as e: return f"error {e}"
r = {"name": name}
r["launched"] = wait(r"Flutter run key commands|To hot restart", 900)
time.sleep(6); r["red_after_launch"] = shot("launch")
n0 = len(re.findall(r"Restarted application", log()))
if "flutter_dev" not in " ".join(cmd):
    proc.stdin.write(b"R"); proc.stdin.flush()
r["restart_seen"] = wait(r"Restarted application", 120, after=0 if "flutter_dev" in " ".join(cmd) else n0)
time.sleep(6); r["red_after_restart"] = shot("restart")
n1 = len(re.findall(r"Restarted application", log()))
proc.stdin.write(b"R"); proc.stdin.flush(); r["second_restart_seen"] = wait(r"Restarted application", 120, after=n1)
time.sleep(6); r["red_after_second_restart"] = shot("restart2")
try: proc.stdin.write(b"q"); proc.stdin.flush(); proc.wait(30)
except Exception: os.killpg(proc.pid, signal.SIGKILL)
print(json.dumps(r)); open(f"{out}/{name}.json", "w").write(json.dumps(r))
print("".join(log().splitlines(True)[-25:]))
