#!/usr/bin/env python3
"""replay.py EXEC.json EXECROOT TARGET OUTDIR LABEL [--drop FLAG]... [EXTRA...]: runs a target's FlutterDart2JS spawn of an
execution log again by hand, in EXECROOT, without the web_guard wrapper, writing to OUTDIR and with EXTRA flags (e.g.
--verbose, --cfe-only). Prints the wall time and the dart2js lines that report time, sizes of what it wrote."""
import json, os, subprocess, sys, time
log, root, target, outdir, label = sys.argv[1:6]; rest = sys.argv[6:]
OPT = ("--drop", "--main")
drop = [rest[i + 1] for i in range(len(rest)) if rest[i] == "--drop"]
newmain = [rest[i + 1] for i in range(len(rest)) if rest[i] == "--main"]
direct = "--direct" in rest
extra = [x for i, x in enumerate(rest) if x not in OPT and x != "--direct" and (i == 0 or rest[i - 1] not in OPT)]
dec = json.JSONDecoder(); buf = open(log).read(); i = 0; spawn = None
while True:
    while i < len(buf) and buf[i].isspace(): i += 1
    if i >= len(buf): break
    o, i = dec.raw_decode(buf, i)
    if o.get("mnemonic") == "FlutterDart2JS" and o.get("targetLabel", "").endswith(target): spawn = o
if spawn is None: sys.exit(f"no FlutterDart2JS spawn of {target} in {log}")
argv = spawn["commandArgs"]; argv = argv[argv.index("--") + 1:] if "--" in argv else argv
os.makedirs(outdir, exist_ok=True); out = []; skip = False
for k, a in enumerate(argv):
    if skip: skip = False; continue
    if a == "-o": out += ["-o", os.path.join(outdir, os.path.basename(argv[k + 1]) if "--cfe-only" not in extra else "app.dill")]; skip = True; continue
    if any(a == d or a.startswith(d + "=") for d in drop): continue
    out.append(a)
main = out.pop(); out += extra + [newmain[0] if newmain else main]
if direct:  # without the web_template wrapper: the dart binary, then `compile js ...` with nothing of the wrapper's
    out = [out[0]] + [a for a in out[out.index("compile"):] if not a.startswith(("--multi-root=", "--declared-inputs="))]
env = {e["name"]: e["value"] for e in spawn.get("environmentVariables", [])}; env["PATH"] = os.environ["PATH"]
home = os.path.join(outdir, "home"); os.makedirs(home, exist_ok=True); env["HOME"] = home
t = time.perf_counter(); r = subprocess.run(out, cwd=root, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT); w = time.perf_counter() - t
text = r.stdout.decode(errors="replace").splitlines()
if r.returncode:
    print("\n".join(text[-100:])); print("argv:", " ".join(out)); sys.exit(f"replay {label}: exit {r.returncode}")
size = sum(os.path.getsize(os.path.join(d, f)) for d, _, fs in os.walk(outdir) if not d.startswith(home) for f in fs)
print("argv:", " ".join(x if len(x) < 120 else x[:117] + "..." for x in out)[:1500]) if os.environ.get("REPLAY_ARGV") else None
print(f"{label}: {w:.2f} s wall, {size} bytes written; dart2js said:")
print("\n".join(l for l in text if "ms" in l or "Timing" in l or "time" in l.lower() or "Compiled" in l)[-6000:])
