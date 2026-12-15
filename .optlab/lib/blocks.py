"""Warm rounds of one command in each $VARIANTS (NAME=DIR ...), one variant in memory at a time: both sides' Bazel servers and tool JVMs do not fit a 16 GB runner.
blocks.py NAME ROUNDS WARMUP PREP CMD: order A B B A; each block restarts the server, runs WARMUP untimed and ROUNDS/2 timed rounds, then `bazel shutdown`."""
import json, math, os, re, statistics as st, subprocess, sys, time
name, rounds, warm, prep, cmd = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4], sys.argv[5]
V = [v.split("=", 1) for v in os.environ["VARIANTS"].split()]; n = (rounds + 1) // 2; S = {k: [] for k, _ in V}; P = {k: 0 for k, _ in V}
def sh(c, d):
    r = subprocess.run(["bash", "-euo", "pipefail", "-c", c], cwd=d, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if r.returncode: sys.stdout.write(r.stdout.decode(errors="replace")[-8000:]); sys.exit(f"blocks: failed with {r.returncode} in {d}: {c}")
def rss():
    k = 0
    for l in subprocess.run(["ps", "-eo", "rss,comm"], capture_output=True, text=True).stdout.splitlines()[1:]:
        a, b = l.split(None, 1); k += int(a) if b.strip() in ("java", "bazel", "bazel(head)", "dartaotruntime", "dart") or b.startswith("bazel") else 0
    return k // 1024
for block in (V, V[::-1]):
    for k, d in block:
        for i in range(warm + n):
            if prep: sh(prep, d)
            t = time.perf_counter(); sh(cmd, d); t = time.perf_counter() - t
            if i >= warm: S[k].append(t)
        P[k] = max(P[k], rss()); sh("bazel shutdown", d)
a0 = V[0][0]; out = [f"### {name} ({2*n} rounds each, in blocks A B B A of {n} after {warm} untimed ones; one server at a time)", "", "| variant | median | min..max | against A, median of pairs | faster in | sign test p | RSS of Bazel and its tools |", "|---|---|---|---|---|---|---|"]
for k, _ in V:
    x = S[k]; row = f"| {k} | {st.median(x):.3f} s | {min(x):.3f}..{max(x):.3f} |"
    if k == a0: row += " | | |"
    else:
        d = [q - p for p, q in zip(S[a0], x)]; w = sum(v < 0 for v in d); m = len(d); e = max(w, m - w); pv = min(1.0, 2 * sum(math.comb(m, j) for j in range(e, m + 1)) / 2 ** m)
        row += f" {st.median(d):+.3f} s ({100*st.median(d)/st.median(S[a0]):+.1f} %) | {w}/{m} | {pv:.4f} |"
    out.append(row + f" {P[k]} MB |")
txt = "\n".join(out); print(txt); open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(txt + "\n")
json.dump(S, open(os.environ["GITHUB_WORKSPACE"] + "/optlab-out/blocks-" + re.sub(r"[^A-Za-z0-9]+", "_", name) + ".json", "w"))
