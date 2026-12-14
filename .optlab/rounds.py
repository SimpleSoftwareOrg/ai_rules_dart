"""rounds.py LABEL KIND ROUNDS 'SIDE WORKSPACE FLAGS...' ... -- TARGET-AND-FLAGS: the same edit in every workspace, then a build by every side (own output base), the order rotating. The first side is the base."""
import math, os, pathlib, random, re, shlex, statistics as st, subprocess, sys, time
i = sys.argv.index("--"); label, kind, n = sys.argv[1], sys.argv[2], int(sys.argv[3]); target = sys.argv[i + 1:]
sides = {}
for s in sys.argv[4:i]: name, ws, *fl = shlex.split(s); sides[name] = (ws, fl)
T, OUT = os.environ["RUNNER_TEMP"], os.environ["OUT"]
EDIT = {"dart": ("lib/common_widgets.dart", "      text,\n", "      '$text %d',\n"), "asset": ("assets/stage_clean.txt", None, "%d\n"), "none": None,
        "swift": ("ios/Runner/AppDelegate.swift", None, "\nfunc optlab%d() -> Int { return 1 }\n"), "swift_macos": ("macos/Runner/AppDelegate.swift", None, "\nfunc optlab%d() -> Int { return 1 }\n")}
def edit(v):
    if not EDIT[kind]: return
    f, a, b = EDIT[kind]
    for ws in {w for w, _ in sides.values()}:
        p = pathlib.Path(ws, f); o = pathlib.Path(ws, f + ".orig~")
        if not o.exists(): o.write_text(p.read_text())
        t = o.read_text(); assert a is None or a in t; p.write_text(t.replace(a, b % v, 1) if a else t + b % v)
def build(side, *more):
    ws, fl = sides[side]; t = time.time()
    r = subprocess.run(["bazel", f"--output_base={T}/ob-{side}", "build", f"--repository_cache={T}/rc", *shlex.split(os.environ["FAST"]), f"--symlink_prefix={T}/bz-{side}-", "--color=no", "--curses=no", *fl, *target, *more], cwd=ws, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if r.returncode: sys.exit(f"{side} failed:\n" + r.stdout[-9000:])
    return time.time() - t, (re.findall(r"\d+ process.*", r.stdout) or ["?"])[-1]
D, P = {s: [] for s in sides}, {}
for k in range(n + 1):
    edit(random.randrange(10**8, 10**9)); names = list(sides); names = names[k % len(names):] + names[:k % len(names)]
    for s in names:
        d, p = build(s, *([f"--profile={OUT}/{label}-{s}.json.gz"] if k == n else []))
        if k: D[s].append(d); P[s] = p
base = next(iter(sides)); print(f"### {label}: {n} rounds, seconds")
for s, v in D.items():
    d = [y - x for x, y in zip(D[base], v)]; less = sum(x < 0 for x in d); m = max(less, n - less)
    pv = min(1, 2 * sum(math.comb(n, j) for j in range(m, n + 1)) / 2**n)
    print(f"{s:6s} median {st.median(v):6.2f} ({min(v):.2f}-{max(v):.2f})" + ("" if s == base else f"  difference {st.median(d):+.2f}, faster in {less} of {n}, p = {pv:.3f}") + f"  [{P[s]}]")
