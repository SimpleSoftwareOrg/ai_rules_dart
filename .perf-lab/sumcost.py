"""sumcost.py SHAPE ROUNDS ARM...: every package summary of the bed made by one new worker per arm; instructions, and whether the files are the same."""
import hashlib, json, os, sys
import wl
shape, rounds, *arms = sys.argv[1:]; b = wl.Bed(shape); g = json.load(open(f'{b.root}/aqall.json'))
frag = {f['id']: f for f in g['pathFragments']}
def path(i): f = frag[i]; return (path(f['parentId']) + '/' if f.get('parentId') else '') + f['label']
art = {a['id']: path(a['pathFragmentId']) for a in g['artifacts']}; deps = {d['id']: d for d in g['depSetOfFiles']}
def files(ids):
    seen, out, todo = set(), [], list(ids)
    while todo:
        i = todo.pop()
        if i in seen: continue
        seen.add(i); out += deps[i].get('directArtifactIds', []); todo += deps[i].get('transitiveDepSetIds', [])
    return sorted({art[a] for a in out})
acts = []
for a in g['actions']:
    k = next(i for i, x in enumerate(a['arguments']) if x.endswith('.aot'))
    for pf in a.get('paramFiles', []):
        q = f"{b.x}/{pf['execPath']}"
        if not os.path.exists(q): wl.write(q, '\n'.join(pf.get('arguments', [])) + '\n')
    acts.append(dict(args=a['arguments'][k + 1:], inputs=files(a['inputDepSetIds']), outs=[art[o] for o in a['outputIds']], params=[p['execPath'] for p in a.get('paramFiles', [])]))
made = {o for a in acts for o in a['outs']}; done, order, left = set(), [], acts
while left:
    ready = [a for a in left if all(i in done or i not in made for i in a['inputs'])]; assert ready
    for a in ready: order.append(a); done |= set(a['outs'])
    left = [a for a in left if a not in ready]
out = open(f'{wl.WORK}/out-sum.log', 'a'); first = {}
for r in range(int(rounds)):
    for arm in arms if r % 2 == 0 else arms[::-1]:
        name, aot = arm.split('='); w = wl.Worker(b.runtime, f'{wl.WORK}/{aot}', ['--persistent_worker', '--worker-timing'], b.x, inside=False); total = 0; differ = []; big = (0, ''); peak = 0
        for a in order:
            x = b.ask(w, a)
            assert x['code'] == 0, (x['out'][-2000:], x['err'][-1500:])
            total += x['gi']; peak = max(peak, x['hwm']); big = max(big, (x['gi'], a['outs'][0].split('/')[-1]))
            for o in a['outs']:
                if os.path.isdir(f'{b.x}/{o}'): continue
                h = hashlib.sha256(open(f'{b.x}/{o}', 'rb').read()).hexdigest()
                if first.setdefault(o, h) != h: differ.append(o)
        w.close(); print(f'SUM {shape} r{r} {name} actions {len(order)} total {total:.3f} G largest {big} peak {peak} MB files that differ {len(differ)} {differ[:3]}', file=out, flush=True)
