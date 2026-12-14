"""Where the time of one action goes, outside Bazel: its command line from aquery, run in the execution root under strace, three times.
life_actions.py WORKSPACE TARGET MNEMONIC..."""
import json, os, re, subprocess, sys
ws, target, mn = sys.argv[1], sys.argv[2], sys.argv[3:]
run = lambda *a, **k: subprocess.run(a, cwd=ws, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True, **k).stdout
root = run("bazel", "info", "execution_root").decode().strip()
acts = json.loads(run("bazel", "aquery", "--output=jsonproto", "--include_param_files", target))
frag = {f["id"]: f for f in acts.get("pathFragments", [])}; arts = {a["id"]: a for a in acts.get("artifacts", [])}
def path(i):
    f = frag[i]; return (path(f["parentId"]) + "/" if "parentId" in f else "") + f["label"]
for a in acts["actions"]:
    if a["mnemonic"] not in mn: continue
    argv = a["arguments"]; env = {e["key"]: e.get("value", "") for e in a.get("environmentVariables", [])}
    for o in a.get("outputIds", []):
        p = f"{root}/{path(arts[o]['pathFragmentId'])}"
        if os.path.exists(p): os.chmod(p, 0o755)
        os.chmod(os.path.dirname(p), 0o755)
    print(f"\n## {target} {a['mnemonic']}: {argv[0].rsplit('/', 1)[-1]} {argv[1].rsplit('/', 1)[-1]} ({len(argv)} arguments)")
    for r in range(3):
        log = "/tmp/st.txt"
        p = subprocess.run(["strace", "-f", "-ttt", "-e", "trace=execve,exit_group", "-s", "120", "-o", log, *argv], cwd=root, env={**env, "PATH": "/usr/bin:/bin"}, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if p.returncode: print("exit", p.returncode, p.stdout.decode(errors="replace")[-1500:]); break
        t0 = None; out = []
        for line in open(log, errors="replace"):
            m = re.match(r"(\d+) +(\d+\.\d+) (execve|exit_group)\((.*)", line)
            if not m: continue
            t = float(m[2]); t0 = t0 or t
            if m[3] == "execve" and "= -1" in line: continue
            words = [w.rsplit("/", 1)[-1] for w in re.findall(r'"([^"]*)"', m[4])]
            out.append(f"{1000*(t-t0):.0f} ms {'+' if m[3]=='execve' else '-'}{m[1][-3:]} {' '.join(words[1:4])}")
        print(f"run {r+1}: " + " | ".join(out))
