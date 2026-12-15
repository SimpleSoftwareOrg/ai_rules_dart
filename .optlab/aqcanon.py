"""aqcanon.py A B: compares two `aquery --output=text` files as sets of actions (aquery's order varies).
Prints the actions only one side has and, for the same (mnemonic, target, configuration, outputs), the lines that differ."""
import difflib, re, sys

def blocks(path):
    out, cur = {}, []
    for line in open(path, errors="replace").read().split("\n"):
        if line.startswith("action ") and cur:
            add(out, cur); cur = []
        if line.strip(): cur.append(line)
    if cur: add(out, cur)
    return out

def add(out, b):
    get = lambda k: next((l.split(":", 1)[1].strip() for l in b if l.strip().startswith(k + ":")), "")
    key = (get("Mnemonic"), get("Target"), get("Configuration"), get("Outputs"))
    out.setdefault(key, []).append(b)

a, b = blocks(sys.argv[1]), blocks(sys.argv[2])
onlya = sorted(set(a) - set(b)); onlyb = sorted(set(b) - set(a))
diff = [k for k in sorted(set(a) & set(b)) if sorted(map(tuple, a[k])) != sorted(map(tuple, b[k]))]
print(f"actions: A {sum(map(len, a.values()))}, B {sum(map(len, b.values()))}; only A {len(onlya)}, only B {len(onlyb)}, differing {len(diff)}")
for k in onlya[:15]: print("  only A:", k[0], k[1], k[2], k[3][:160])
for k in onlyb[:15]: print("  only B:", k[0], k[1], k[2], k[3][:160])
for k in diff[:6]:
    print("  differs:", k[0], k[1], k[2])
    for l in difflib.unified_diff(a[k][0], b[k][0], lineterm="", n=0):
        if not l.startswith(("---", "+++", "@@")): print("     ", l[:400])
sys.exit(1 if (onlya or onlyb or diff) else 0)
