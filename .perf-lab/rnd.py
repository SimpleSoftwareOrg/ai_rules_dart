"""rnd.py SHAPE TILES STEPS SEED AOT [FLAGS...]: random edits; the kept worker's findings against those of a fresh one without a store.

Env TWO=1: a second kept worker on the same store, with edits of its own; they take turns.
Env EVERY: compare each EVERY-th step (1); VERIFY=1: no fresh worker, --verify-analysis-cache instead.
"""
import os, random, re, shutil, sys
import wl
from wl import read, write
shape, tiles, steps, seed, aot, *flags = sys.argv[1:]; tiles, steps, seed = int(tiles), int(steps), int(seed); R = random.Random(seed); every = int(os.environ.get('EVERY', 1)); verify = os.environ.get('VERIFY')
b = wl.Bed(shape); a = b.lint; ed = f'{b.ws}/big/lib'; keep = re.compile(r'big/lib/t(\d+)/'); own = lambda p: (m := keep.match(p)) and int(m[1]) < tiles
allsrc = [x[4:] for x in a['args'] if x.startswith('src/big/lib/')]; files = {p for p in allsrc if own(p)}; orig = {p: read(f'{b.ws}/{p}') for p in files}
LAY = a['params'][0]; lay0 = read(f'{b.x}/{LAY}'); lines = [l for l in lay0.splitlines() if not re.match(r'(file|own)\tbig/lib/', l)]; at = next(i for i, l in enumerate(lay0.splitlines()) if re.match(r'(file|own)\tbig/lib/', l))
i0 = a['args'].index('--source'); i1 = len(a['args']) - 1 - a['args'][::-1].index('--source'); head, tail = a['args'][:i0], a['args'][i1 + 2:]; rest = [x for x in a['inputs'] if not x.startswith('big/lib/')]
def act():
    fs = sorted(files); write(f'{b.x}/{LAY}', '\n'.join(lines[:at] + [f'file\t{p}\t{p}\t\t0' for p in fs] + [f'own\t{p}\t{p}' for p in fs] + lines[at:]) + '\n')
    return dict(a, args=head + [y for p in fs for y in ('--source', 'src/' + p)] + tail, inputs=rest + fs)
order = [l.split('\t')[0] for l in lay0.splitlines() if re.match(r'(file|own)\tbig/lib/', l)]; print('layout order', order[0], order[-1], len(files), 'files', flush=True)
LOWS = dict(f=0, m=0, t=0, h=0); H = ['class Header extends Low {\n  const Header() : super(1);\n}', 'class Header {\n  const Header();\n}', 'class Header<T> implements Low {\n  const Header();\n  int get a => 1;\n  int get b => 1;\n  noSuchMethod(i) => null;\n}']
def low(): return wl.low_text(LOWS['f'], LOWS['m'], LOWS['t']) + f"\n{H[LOWS['h']]}\nabstract class One {{\n  Header w();\n}}\nabstract class Two {{\n  Low w();\n}}\nabstract class Winner implements Two, One {{}}\nextension type Et(Header it) {{}}\ntypedef Al = {['Header', 'Low'][LOWS['f'] % 2]};\n"
USER = "import 'package:low/low.dart';\nimport '%s';\n\nabstract class User%d extends Winner {\n  Header w();\n}\nint user%d(Winner w, Al a, Et e) => w.w().b + e.it.b + lowOf(w.w()) + a.b;\nabstract class Again%d extends User%d {}\n"
def put(p, s): write(f'{b.ws}/{p}', s); files.add(p)
gone = {}; n = 0
state = [dict(files=set(files), gone={}, lows=dict(LOWS)) for _ in range(2)]; now = 0
def snap(): return {p: read(f'{b.ws}/{p}') for p in files}
def turn(to):
    global files, gone, now
    if to == now: return
    state[now] = dict(files=files, gone=gone, lows=dict(LOWS), text=snap()); new = state[to]; now = to
    for p in files - new['files']: os.remove(f'{b.ws}/{p}')
    for p in new['files']:
        t = new['text'][p] if 'text' in new else orig[p]
        if p not in files or state[1 - to]['text'][p] != t: write(f'{b.ws}/{p}', t)
    files, gone = new['files'], new['gone']; LOWS.update(new['lows']); b.set_low(low())
def edit():
    global n
    n += 1; k = R.choice(['body', 'decl', 'member', 'header', 'dep', 'dep', 'depT', 'depH', 'add', 'remove', 'back']); p = R.choice(sorted(files)); s = read(f'{b.ws}/{p}')
    if k == 'body':
        t = re.sub(r'\breturn ([^;{}]+);', lambda m: f'return ({m[1]});' if R.random() < .5 else m[0], s, count=3); put(p, t if t != s else s + f'\n// {n}\n')
    elif k == 'decl': put(p, s + f'\nint hmF{n}(int a) => a + {n};\n' if 'part of' not in s else s + f'\nint hmF{n}() => {n};\n')
    elif k == 'member': put(p, re.sub(r'^((?:abstract |final |sealed |base )*class \w+[^{;]*\{)', lambda m: f'{m[1]}\n  int hmM{n}() => {n};', s, count=1, flags=re.M))
    elif k == 'header':
        t = re.sub(r'^((?:abstract )?class \w+(?:<[^{]*?>)?) extends \w+(?:<[^{]*?>)?( |\{)', r'\1\2', s, count=1, flags=re.M); put(p, t)
    elif k.startswith('dep'):
        w = {'depT': 't', 'depH': 'h'}.get(k) or R.choice('fm'); LOWS[w] = R.randrange(3) if w == 'h' else n; b.set_low(low()); k += w
    elif k == 'add': q = f'big/lib/t0/hm_new{n}.dart'; put(q, USER % (os.path.relpath(p, 'big/lib/t0'), n, n, n, n)); p = q
    elif k == 'remove': gone[p] = s; files.discard(p); os.remove(f'{b.ws}/{p}')
    elif gone: p = R.choice(sorted(gone)); put(p, gone.pop(p))
    return k, p
bad = crash = 0
extra = ['--analysis-session-min-files=1', '--analysis-store-min-inputs=0', *flags] + (['--verify-analysis-cache'] if verify else [])
try:
    b.set_low(low())
    for i in range(3): put(f'big/lib/t0/hm_new_{i}.dart', USER % (os.path.relpath(R.choice(sorted(orig)), 'big/lib/t0'), i, i, i, i))
    w = b.worker(','.join([f'rnd{seed}={aot}', *extra])); r = b.ask(w, act()); print('first', wl.findings(r), r['gi'], flush=True); ws = [w]
    if os.environ.get('TWO'): ws.append(wl.Worker(b.runtime, os.path.join(wl.WORK, aot), wl.WFLAGS + [f'--analysis-cache-dir={b.root}/../store-rnd{seed}', *extra], b.x, inside=False))
    for i in range(1, steps + 1):
        turn(i % len(ws)); w = ws[i % len(ws)]; e = edit(); r = b.ask(w, act()); k = wl.findings(r); t = r['err']; f = ' '.join(re.findall(r'\b(?:session|changed|checked|loaded|affected|changed_libs|built_manifests|why)=\S+', t)); res = '-'
        if verify: res = 'ok' if r['code'] in (0, 1) and 'the cached run differs' not in r['out'] and 'verify=same' in t else 'BAD'
        elif i % every == 0:
            for _ in range(3):
                v = wl.Worker(b.runtime, f'{wl.WORK}/plain.aot', ['--persistent_worker', '--worker-timing'], b.x, inside=False); q = b.ask(v, act()); v.close()
                if q['code'] in (0, 1) and '#0 ' not in q['out']: break
                crash += 1; print('CRASH OF THE FRESH WORKER', q['out'][:600], flush=True)
            res = 'ok' if wl.findings(q) == k and q['code'] == r['code'] else 'BAD'
            if res == 'BAD':
                x, y = (set(l for l in z['out'].splitlines() if '.dart:' in l) for z in (r, q)); print('ONLY KEPT', sorted(x - y)[:8], 'ONLY FRESH', sorted(y - x)[:8], flush=True)
        if res == 'BAD': bad += 1; print(r['out'][-800:], flush=True)
        print(i, *e, 'code', r['code'], k, res, r['gi'], f, flush=True)
    [w.close() for w in ws]; print('DONE steps', steps, 'bad', bad, 'crashes of the fresh worker', crash, flush=True)
finally:
    for q in state: files |= q['files']
    for p in allsrc:
        if p in orig: write(f'{b.ws}/{p}', orig[p])
    for p in files - set(allsrc): os.path.exists(f'{b.ws}/{p}') and os.remove(f'{b.ws}/{p}')
    write(f'{b.x}/{LAY}', lay0); b.set_low(wl.low_text()); b.lowworker.close()
