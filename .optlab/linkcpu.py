"""linkcpu.py AQUERY.json EXECROOT N: reruns each ObjcLink action of the aquery N times in the execution root under
/usr/bin/time -l and prints wall, user, sys and max RSS (the link of a built tree: the output is rewritten in place)."""
import json, os, re, statistics as st, subprocess, sys, time
q = json.load(open(sys.argv[1])); root = sys.argv[2]; n = int(sys.argv[3])
for a in [a for a in q.get("actions", []) if a.get("mnemonic") == "ObjcLink"]:
    env = {e["key"]: e["value"] for e in a.get("environmentVariables", [])}; env.setdefault("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")
    for k in ("DEVELOPER_DIR", "SDKROOT"): env.setdefault(k, os.environ[k])  # Bazel adds these per spawn (Xcode env), aquery does not list them
    args = a["arguments"]; outs = [x for x in args if "bazel-out" in x and x.endswith("_bin")]
    print(f"ObjcLink: {len(args)} args, output {outs[:1]}")
    rows = []
    for i in range(n):
        t = time.perf_counter(); r = subprocess.run(["/usr/bin/time", "-l"] + args, cwd=root, env=env, capture_output=True, text=True); w = time.perf_counter() - t
        if r.returncode: print(r.stdout[-3000:], r.stderr[-3000:]); sys.exit(1)
        m = re.search(r"([\d.]+) real\s+([\d.]+) user\s+([\d.]+) sys", r.stderr); rss = re.search(r"(\d+)\s+maximum resident set size", r.stderr)
        rows.append((w, float(m.group(2)), float(m.group(3)), int(rss.group(1)) / 2**20)); print(f"  run {i}: wall {w:.3f} s, user {rows[-1][1]:.2f} s, sys {rows[-1][2]:.2f} s, rss {rows[-1][3]:.0f} MB")
    print(f"  median: wall {st.median(r[0] for r in rows):.3f} s, cpu (user+sys) {st.median(r[1] + r[2] for r in rows):.3f} s")
