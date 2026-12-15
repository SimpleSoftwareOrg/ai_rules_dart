import os, re, sys, json
ROOT = sys.argv[1]  # repo root with rules_dart and rules_flutter
MODS = {"rules_flutter": "rules_flutter", "rules_dart": "rules_dart", "ai_rules_dart": "rules_dart", "ai_rules_flutter": "rules_flutter"}
LOAD = re.compile(r'^load\(\s*"([^"]+)"', re.M)
def resolve(label, cur_mod, cur_pkg):
    if label.startswith("@"):
        repo, rest = label[1:].split("//", 1)
        if repo not in MODS: return None, label
        mod = MODS[repo]
    elif label.startswith("//"):
        mod, rest = cur_mod, label[2:]
    elif label.startswith(":"):
        return (cur_mod, os.path.join(cur_pkg, label[1:])), None
    else:
        raise ValueError(label)
    pkg, name = rest.split(":") if ":" in rest else (rest, None)
    return (mod, os.path.join(pkg, name)), None
cache = {}
def loads(f):
    if f in cache: return cache[f]
    mod, rel = f
    p = os.path.join(ROOT, mod, rel)
    txt = open(p).read()
    # multi-line load( "..."
    txt = re.sub(r'"""[\s\S]*?"""', '', txt); txt = re.sub(r"'''[\s\S]*?'''", '', txt)
    labs = LOAD.findall(txt)
    out, ext = [], []
    for l in labs:
        r, e = resolve(l, mod, os.path.dirname(rel))
        if r: out.append(r)
        else: ext.append(e)
    cache[f] = (out, ext)
    return cache[f]
def closure(f):
    seen, ext, st = set(), set(), [f]
    while st:
        x = st.pop()
        if x in seen: continue
        seen.add(x)
        o, e = loads(x); ext.update(e); st.extend(o)
    return seen, ext
if __name__ == "__main__":
    for a in sys.argv[2:]:
        mod, rel = a.split("/", 1)
        s, e = closure((mod, rel))
        print(f"{a}: {len(s)} files ({sum(1 for m,_ in s if m=='rules_flutter')} flutter, {sum(1 for m,_ in s if m=='rules_dart')} dart), external {sorted(e)}")
