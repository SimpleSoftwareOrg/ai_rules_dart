#!/usr/bin/env python3
"""wtime.py NAME LOG...: median and summed ms per phase of the kernel workers' --worker-timing lines (module_compiler: timing ...)."""
import collections, re, statistics as st, sys
ph = collections.defaultdict(list); n = 0; facts = collections.Counter()
for f in sys.argv[2:]:
    for l in open(f, encoding="utf-8", errors="replace"):
        if ": timing " not in l: continue
        n += 1
        for k, v in re.findall(r" ([A-Za-z_\-]+)=(\d+)ms", l): ph[k].append(int(v))
        for k, v in re.findall(r" ([A-Za-z_\-]+)=([^ m][^ ]*)(?= |$)", l.split(" reason=")[0]):
            if not v.endswith("ms"): facts[f"{k}={v}"] += 1
print(f"#### {sys.argv[1]}: {n} worker timing lines\n\n| phase | median ms | sum s | lines |\n|---|---|---|---|")
for k, v in sorted(ph.items(), key=lambda kv: -sum(kv[1])): print(f"| {k} | {st.median(v):.0f} | {sum(v) / 1000:.2f} | {len(v)} |")
print("\nfacts (most common): " + ", ".join(f"{k} x{c}" for k, c in facts.most_common(12)))
