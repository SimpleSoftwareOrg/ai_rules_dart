#!/usr/bin/env python3
"""replay.py LOG MNEMONIC OUTDIR NAME: from `bazel build -s` output in LOG, write OUTDIR/NAME.sh, which runs the first
action of MNEMONIC again outside Bazel, with its output in OUTDIR/NAME.out and any extra option lines of its arguments
appended to a copy of the params file."""
import re, sys, os
log, mn, outdir, name = sys.argv[1:5]
t = open(log).read(); i = t.index(f"mnemonic: {mn}]"); j = t.index("(cd ", i); k = re.compile(r"\)\n(?=# |SUB|INFO|\[|$)").search(t, j).start()
cmd = t[j:k]
if "--verbatim" in sys.argv:
    r = re.search(r"cd (\S+)", cmd).group(1).strip("'")
    f = re.search(r"--output-dill[ =']+(\S+?)'?[ \\\n]", cmd)
    open(f"{outdir}/{name}.sh", "w").write(f"#!/usr/bin/env bash\nchmod u+w {r}/{f.group(1)}; rm -f {r}/{f.group(1)}\n{cmd})\n"); print(name, r, f.group(1)); sys.exit()
m = re.search(r"cd (\S+)", cmd); root = m.group(1).strip("'"); p = re.search(r"'?@(\S+?\.params)'?", cmd)
src = os.path.join(root, p.group(1)); lines = open(src).read().split("\n")
lines[lines.index("--out") + 1] = f"{outdir}/{name}.out"
open(f"{outdir}/{name}.params", "w").write("\n".join(lines))
body = cmd.replace(p.group(0), f"@{outdir}/$P")
open(f"{outdir}/{name}.sh", "w").write(f'#!/usr/bin/env bash\nP={name}.params; if [ $# -gt 0 ]; then P={name}.x.params; {{ cat {outdir}/{name}.params; printf "%s\\n" "$@"; }} > {outdir}/$P; fi\nrm -rf {outdir}/{name}.out\n' + body + ")\n")
os.chmod(f"{outdir}/{name}.sh", 0o755); print(f"{name}: {len(lines)} argument lines, root {root}")
