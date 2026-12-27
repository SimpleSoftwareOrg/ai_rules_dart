"""oneamb.py SHAPE ROUNDS: what #1738 costs where it matters, in instructions of the worker, at the flags users have.

upd   the store of the old tool, then a worker of the new one: the links are made once more
amb   one constant of the package calls an ambiguous name, in its largest import ring: new workers, and edits
"""
import os, posixpath, re, shutil, sys
import wl
from wl import read, write
shape, rounds = sys.argv[1], int(sys.argv[2]); b = wl.Bed(shape)
FLAGS = [f for f in wl.WFLAGS if 'fine' not in f]
own = [f for f in b.lint['inputs'] if f.endswith('.dart') and f.startswith('big/lib/')]; have = set(own)
real = {f: f"{b.ws}/{f}" for f in own}
assert all(os.path.exists(p) for p in real.values()), own[:3]
text = {f: read(p) for f, p in real.items()}
def uses(f):
    out = []
    for u in re.findall(r'''^(?:import|export|part)\s+['"]([^'"]+)['"]''', text[f], re.M):
        t = 'big/lib/' + u[len('package:big/'):] if u.startswith('package:big/') else None if ':' in u else posixpath.normpath(posixpath.join(posixpath.dirname(f), u))
        if t in have: out.append(t)
    return out
graph = {f: uses(f) for f in own}
def rings():
    index, low, on, stack, out, n = {}, {}, set(), [], [], 0
    for root in graph:
        if root in index: continue
        todo = [(root, iter(graph[root]))]; index[root] = low[root] = n; n += 1; stack.append(root); on.add(root)
        while todo:
            v, it = todo[-1]
            for w in it:
                if w not in index:
                    index[w] = low[w] = n; n += 1; stack.append(w); on.add(w); todo.append((w, iter(graph[w]))); break
                if w in on: low[v] = min(low[v], index[w])
            else:
                todo.pop()
                if todo: low[todo[-1][0]] = min(low[todo[-1][0]], low[v])
                if low[v] == index[v]:
                    c = []
                    while True:
                        w = stack.pop(); on.discard(w); c.append(w)
                        if w == v: break
                    out.append(c)
    return sorted(out, key=len, reverse=True)
all_rings = rings(); ring = set(all_rings[0]); part = lambda f: re.search(r'^part of\b', text[f], re.M)
plain = lambda f: not part(f) and not re.search(r'^(library|part|@)', text[f], re.M) and re.search(r"^import '", text[f], re.M)
home = next(f for f in sorted(ring) if plain(f)); ends = [f for f in sorted(own) if f not in ring and not part(f) and not graph[f]][:2]; assert len(ends) == 2
out = open(f'{wl.WORK}/out-one.log', 'a'); say = lambda *a: print(*a, file=out, flush=True)
say(f'ONE {shape} files {len(own)} largest rings {[len(r) for r in all_rings[:4]]} characters in the largest {sum(len(text[f]) for f in ring)} of {sum(map(len, text.values()))}')
def rel(f): return posixpath.relpath(f, posixpath.dirname(home))
def put(on):
    for f in ends: write(real[f], text[f] + ('\nclass HmTwice {\n  const HmTwice();\n}\n' if on else ''))
    s = text[home]
    if on: s = re.sub(r"^import '", f"import '{rel(ends[0])}' show HmTwice;\nimport '{rel(ends[1])}' show HmTwice;\nimport '", s, count=1, flags=re.M) + '\nconst Object hmTwice = HmTwice();\n\nint hmBody() {\n  return 1;\n}\n'
    write(real[home], s)
seen = {}
def ask(w, what, state):
    x = b.ask(w, b.lint); k = wl.findings(x); same = seen.setdefault(state, k) == k
    facts = ' '.join(re.findall(r'\b(?:again|session|hits|misses|puts)=\S+', x['err']))
    say(f"ONE {shape} {what:34} {x['gi']:9.3f} G peak {x['hwm']:5} MB code {x['code']} findings {k[0]} {'same' if same else 'DIFFERENT'} {facts}")
    if x['code'] not in (0, 1): say('LOOK', x['out'][-1200:], x['err'][-1200:])
def worker(aot, store): return wl.Worker(b.runtime, f'{wl.WORK}/{aot}', FLAGS + [f'--analysis-cache-dir={store}'], b.x, inside=False)
def once(aot, store, what, state):
    w = worker(aot, store); ask(w, what, state); w.close()
try:
    for r in range(rounds):
        put(False); store = f'{wl.WORK}/store-upd'; shutil.rmtree(store, ignore_errors=True)
        once('base.aot', store, f'r{r} upd old tool, empty store', 'plain')
        once('base.aot', store, f'r{r} upd old tool, new worker', 'plain')
        once('new.aot', store, f'r{r} upd new tool, old store', 'plain')
        once('new.aot', store, f'r{r} upd new tool, second worker', 'plain')
        for aot in ('base.aot', 'new.aot') if r % 2 == 0 else ('new.aot', 'base.aot'):
            put(True); n = aot[:-4]; store = f'{wl.WORK}/store-amb'; shutil.rmtree(store, ignore_errors=True)
            once(aot, store, f'r{r} amb {n} empty store', 'amb')
            once(aot, store, f'r{r} amb {n} new worker', 'amb')
            w = worker(aot, store); ask(w, f'r{r} amb {n} third worker', 'amb')
            for i in (2, 3):
                write(real[home], re.sub(r'(int hmBody\(\) \{\n  return )\d+', rf'\g<1>{i}', read(real[home]))); ask(w, f'r{r} amb {n} body edit in the ring', 'amb')
            w.close(); once(aot, store, f'r{r} amb {n} new worker after edits', 'amb')
finally:
    put(False)
