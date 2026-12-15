#!/usr/bin/env python3
"""audit.py TRACE AQUERY_JSON OUT_PREFIX: declared inputs of each sandboxed action that no process of it touched.

TRACE: `strace -f -v -s 4096 -e trace=process,chdir,open,openat,stat,lstat,newfstatat,statx,access,faccessat,faccessat2,
readlink,readlinkat` of the Bazel server while it built (actions run in linux-sandbox, no workers). AQUERY_JSON: `bazel aquery
--output=jsonproto` of the same build. An action is matched to its linux-sandbox run by its argv. A declared input counts as
touched when a process of that run opened, stat'ed or read the link of it (or of a file below it, for a directory)."""
import collections, json, os, re, sys

trace, aq, out = sys.argv[1:4]

# --- aquery: argv -> (mnemonic, declared inputs)
actions = {}
for aqf in aq.split(","):
  d = json.load(open(aqf))
  frag = {f["id"]: f for f in d.get("pathFragments", [])}
  pcache = {}
  def path(fid):
      if fid in pcache: return pcache[fid]
      f = frag[fid]; p = f["label"] if "parentId" not in f else path(f["parentId"]) + "/" + f["label"]
      pcache[fid] = p; return p
  art = {a["id"]: path(a["pathFragmentId"]) for a in d.get("artifacts", [])}
  dsets = {s["id"]: s for s in d.get("depSetOfFiles", [])}
  dcache = {}
  def expand(i):
      if i in dcache: return dcache[i]
      s = dsets[i]; r = set(art[a] for a in s.get("directArtifactIds", []))
      for t in s.get("transitiveDepSetIds", []): r |= expand(t)
      dcache[i] = r; return r
  for a in d.get("actions", []):
      ins = set()
      for i in a.get("inputDepSetIds", []): ins |= expand(i)
      actions[tuple(a.get("arguments", []))] = (a["mnemonic"], ins, [art[o] for o in a.get("outputIds", [])])
print(f"aquery: {len(actions)} actions", flush=True)
# argv differs from aquery's when a params file is involved: fall back to an output path named in argv
by_out = {}
for k, v in actions.items():
    for o in v[2]: by_out.setdefault(o, v)

# --- trace
# A clone inside the sandbox's PID namespace returns the namespace pid; `strace --pidns-translation` appends the pid
# strace sees, which is the one its later lines carry.
RET = r"= (\d+)(?: /\* (\d+) in strace's PID NS \*/)?$"
def child(mm): return int(mm.group(mm.lastindex))  # the translated pid when given
line_re = re.compile(r"^(\d+)\s+(.*)$")  # strace pads pids to 5 columns
str_re = re.compile(r'"((?:[^"\\]|\\.)*)"')
parent = {}; cwd = {}; root = {}; argv_of = {}; sandbox_argv = {}
touched = collections.defaultdict(set)   # sandbox root -> normalized paths
kind_of = {}
SDK = re.compile(r"^.*?\+dart\+dart_[a-z0-9_-]+/(?=(?:bin/snapshots/|lib/_internal/[^/]*\.dill))")
sdk_touch = collections.defaultdict(collections.Counter)
def norm(p, base):
    if not p.startswith("/"): p = os.path.normpath(os.path.join(base or "/", p))
    for m in ("/execroot/_main/",):
        if m in p: return p.split(m, 1)[1]
    if "/external/" in p: return "external/" + p.split("/external/", 1)[1]
    return p
def unesc(s): return s.encode().decode("unicode_escape", errors="replace")
n = 0
with open(trace, errors="replace") as f:
    for line in f:
        m = line_re.match(line.rstrip("\n"))
        if not m: continue
        pid, rest = int(m.group(1)), m.group(2); n += 1
        if rest.startswith("<... "):
            mm = re.match(r"<\.\.\. (clone3?|vfork|fork) resumed>.*" + RET, rest)
            if mm:
                c = child(mm); parent[c] = pid; cwd[c] = cwd.get(pid); root[c] = root.get(pid)
            continue
        call = rest.split("(", 1)[0]
        if call in ("clone", "clone3", "vfork", "fork"):
            mm = re.search(RET, rest)
            if mm:
                c = child(mm); parent[c] = pid; cwd[c] = cwd.get(pid); root[c] = root.get(pid)
            continue
        if call == "execve":
            arr = rest[rest.find("["): rest.find("]", rest.find("[")) + 1] if "[" in rest else ""
            argv = [unesc(x) for x in str_re.findall(arr)]
            if argv and "= 0" in rest[-6:]:
                rest_args = [x for x in argv[1:] if not x.startswith("-")]
                kind_of[pid] = os.path.basename(argv[0]) + (" " + os.path.basename(rest_args[0]) if rest_args and os.path.basename(argv[0]) in ("dart", "dartaotruntime", "dartvm", "bash", "python3") else "")
            ex = str_re.search(rest)
            if ex and root.get(pid) is not None:
                touched[root[pid]].add(norm(unesc(ex.group(1)), cwd.get(pid) or "/"))
            if argv and os.path.basename(argv[0]) == "linux-sandbox":
                # the execroot of this run: -W if given, else the writable .../execroot/_main, else the cwd of the spawn.
                # Directories are reused between runs (--reuse_sandbox_directories), so a run is keyed by its pid.
                w = argv[argv.index("-W") + 1] if "-W" in argv else None
                if w is None:
                    ws = [argv[i + 1] for i, x in enumerate(argv[:-1]) if x == "-w" and argv[i + 1].endswith("/execroot/_main")]
                    w = ws[0] if ws else cwd.get(pid)
                root[pid] = pid; cwd[pid] = w
                sandbox_argv[pid] = argv[argv.index("--") + 1:] if "--" in argv else []
            continue
        if call == "chdir":
            s = str_re.search(rest)
            if s and "= 0" in rest: cwd[pid] = (unesc(s.group(1)) if s.group(1).startswith("/") else os.path.normpath(os.path.join(cwd.get(pid) or "/", unesc(s.group(1)))))
            continue
        s = str_re.search(rest)
        if not s: continue
        p = unesc(s.group(1))
        if SDK.search(p) and " = -1" not in rest[-40:]:
            sdk_touch[SDK.sub("SDK/", p.split("/external/")[-1] if "/external/" in p else p)][kind_of.get(pid, "?")] += 1
        r = root.get(pid)
        if r is None: continue
        if call in ("openat", "newfstatat", "faccessat", "faccessat2", "readlinkat", "statx") and not re.match(r'\w+\((AT_FDCWD|-100), "', rest):
            if not p.startswith("/"): continue  # relative to a directory fd: not resolvable here
        touched[r].add(norm(p, cwd.get(pid) or "/"))
print(f"trace: {n} lines, {len(sandbox_argv)} sandboxed runs", flush=True)

# --- compare
def pat(p):
    p = re.sub(r"^bazel-out/[^/]+/", "bazel-out/CFG/", p)
    p = re.sub(r"\bl\d+/p\d+_\d+\b", "lN/pN", p); p = re.sub(r"\bp\d+_\d+\b", "pN", p); p = re.sub(r"\bt\d+_test\b", "tN_test", p)
    return p
by = collections.defaultdict(lambda: {"runs": 0, "declared": 0, "touched": 0, "unread": collections.Counter(), "unread_n": 0})
unmatched = collections.Counter()
for w, argv in sandbox_argv.items():
    a = actions.get(tuple(argv))
    if a is None:
        for t in argv[2:]:  # not the tool itself, which is some other action's output
            v = t.split("=", 1)[-1].lstrip("@")
            for u in (t, v, re.sub(r"-\d+\.params$", "", v)):  # Bazel names a params file after the first output
                if u in by_out: a = by_out[u]; break
            if a is not None: break
    if a is None:
        unmatched[os.path.basename(argv[0]) if argv else "?"] += 1
        if sum(unmatched.values()) <= 5: open(out + ".unmatched.txt", "a").write(" ".join(argv)[:3000] + "\n")
        continue
    mn, ins, outs = a; t = touched.get(w, set())
    tdirs = set()
    for p in t:
        q = p
        while "/" in q:
            q = q.rsplit("/", 1)[0]; tdirs.add(q)
    un = [i for i in ins if i not in t and i not in tdirs]
    b = by[mn]; b["runs"] += 1; b["declared"] += len(ins); b["touched"] += len(ins) - len(un); b["unread_n"] += len(un)
    for i in un: b["unread"][pat(i)] += 1
res = {}
lines = ["| mnemonic | runs | declared inputs / run | unread / run | most common unread (runs) |", "|---|---|---|---|---|"]
for mn, b in sorted(by.items(), key=lambda kv: -kv[1]["unread_n"]):
    r = b["runs"]
    top = "; ".join(f"`{p}` ({c})" for p, c in b["unread"].most_common(8))
    lines.append(f"| {mn} | {r} | {b['declared']/r:.0f} | {b['unread_n']/r:.1f} | {top} |")
    res[mn] = {"runs": r, "declared": b["declared"], "unread": b["unread_n"], "top": b["unread"].most_common(60)}
lines.append(f"\nsandboxed runs not matched to an aquery action: {dict(unmatched)}")
lines.append("\n| SDK snapshot or platform dill | touched by (process kind: calls) |\n|---|---|")
for p, c in sorted(sdk_touch.items()):
    lines.append(f"| `{p}` | " + "; ".join(f"{k}: {v}" for k, v in c.most_common(8)) + " |")
open(out + ".md", "w").write("\n".join(lines) + "\n")
json.dump(res, open(out + ".json", "w"), indent=1)
print("\n".join(lines))
