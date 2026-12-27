"""wide.py ROUNDS ARM...: the header of one Flutter class after another gets a new supertype; the Zulip shape is linted after each.

Counts what a type of Flutter costs that few, many or nearly all dependency libraries use. env TYPES=file:Class,...  OUT
"""
import json, os, re, sys
import wl
from wl import read, write
TYPES = os.environ.get('TYPES', 'physics/tolerance:Tolerance,animation/curves:Curve,painting/text_style:TextStyle,painting/edge_insets:EdgeInsetsGeometry,rendering/object:RenderObject,widgets/framework:BuildContext,widgets/framework:Widget,foundation/key:Key,foundation/diagnostics:Diagnosticable').split(',')
rounds, *arms = sys.argv[1:]; b = wl.Bed('zulip'); g = json.load(open(f'{b.root}/aqall.json'))
full = wl.Bed.__new__(wl.Bed)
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
a = next(a for a in g['actions'] if any(x.endswith('/flutter.dart_analyzer_summary.sum') for x in a['arguments']) and 'flutter\t../ai_rules_flutter++flutter+deps__flutter\t3.13' in a['arguments'] and a['arguments'][a['arguments'].index('--package-record') + 1].startswith('flutter\t'))
for pf in a.get('paramFiles', []):
    q = f"{b.x}/{pf['execPath']}"
    if not os.path.exists(q): write(q, '\n'.join(pf.get('arguments', [])) + '\n')
outs = [art[o] for o in a['outputIds']]; k = next(i for i, x in enumerate(a['arguments']) if x.endswith('.aot'))
FL = dict(args=a['arguments'][k + 1:], inputs=files(a['inputDepSetIds']), outs=outs, params=[p['execPath'] for p in a.get('paramFiles', [])])
root = next(os.path.dirname(x) + '/' for x in FL['inputs'] if x.endswith('/lib/widgets.dart'))
src = {t: b.x + '/' + root + 'src/' + t.split(':')[0] + '.dart' for t in TYPES}; orig = {f: read(f) for f in src.values()}
sw = wl.Worker(b.runtime, f'{wl.WORK}/plain.aot', ['--persistent_worker', '--worker-timing'], b.x, inside=False)
def summary():
    r = b.ask(sw, FL); assert r['code'] == 0, (r['out'][-3000:], r['err'][-1500:])
def mark(t, n):
    f = src[t]; c = t.split(':')[1]; s = read(f)
    m = re.search(r'^((?:abstract |sealed |final |base |interface )*(?:mixin|class|mixin class) %s\b[^{;]*?)\s*\{' % c, s, re.M); assert m, t
    h = m[1]; h = h + f', HmMark{n}' if re.search(r'\bimplements\b', h) else h + f' implements HmMark{n}'
    write(f, s[:m.start()] + h + ' {' + s[m.end():] + f'\n/// Lab.\nabstract interface class HmMark{n} {{}}\n')
out = open(f"{wl.WORK}/{os.environ.get('OUT', 'wide')}.log", 'a'); seen = {}
try:
    for r in range(int(rounds)):
        for arm in arms if r % 2 == 0 else arms[::-1]:
            for f, s in orig.items(): write(f, s)
            summary(); name = arm.split('=')[0]; w = b.worker(arm); n = 0
            for t in ['cold', *TYPES]:
                n += 1
                if t != 'cold': mark(t, n); summary()
                x = b.ask(w, b.lint); k = wl.findings(x); same = seen.setdefault(t, k) == k
                if os.environ.get('RAW'): open(f"{wl.WORK}/raw-{t.split(':')[-1]}.txt", 'w').write(x['err'])
                q = ' '.join(l.split('total=')[-1] for l in x['err'].splitlines() if 'timing' in l)
                print(f"r{r} {name:6} {t.split(':')[-1]:15} {x['gi']:9.3f} Gi  peak {x['hwm']:5} MB code {x['code']} findings {k[0]} {'same' if same else 'DIFFERENT'} | {q}", file=out, flush=True)
                if x['code'] not in (0, 1) or not k[0]: print('LOOK', x['out'][-1500:], x['err'][-1500:], file=out, flush=True)
            w.close()
finally:
    for f, s in orig.items(): write(f, s)
    summary(); sw.close()
