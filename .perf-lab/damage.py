"""damage.py SHAPE NEW.aot OLD.aot: a store of the whole package, damaged file by file; a new worker must find the same as a fresh one."""
import glob, os, random, re, shutil, sys
import wl
shape, new, old = sys.argv[1:]; b = wl.Bed(shape); R = random.Random(5); store = f'{b.root}/../store-damage'
def ask(aot):
    w = wl.Worker(b.runtime, f'{wl.WORK}/{aot}', wl.WFLAGS + [f'--analysis-cache-dir={store}'], b.x, inside=False); r = b.ask(w, b.lint); w.proc.stdin.close(); w.proc.wait(); return r
def files(): return [p for p in glob.glob(f'{store}/*/*') if not p.endswith('.tmp')]
def show(what, r, want):
    t = ' '.join(re.findall(r'\b(?:hits|misses|puts)=\d+', r['err'])); print(f"{what:34} {r['gi']:8.1f} G code {r['code']} {'same' if wl.findings(r) == want else 'DIFFERENT'} {t} files {len(files())}", flush=True)
shutil.rmtree(store, ignore_errors=True); r = ask(new); want = wl.findings(r); show('cold', r, want); r = ask(new); show('sound store', r, want)
def hurt(kind):
    for p in files():
        s = bytearray(open(p, 'rb').read()); n = len(s)
        if not n: continue  # cut before, and not asked for since
        if kind == 'one bit': s[R.randrange(n)] ^= 1 << R.randrange(8)
        elif kind == 'cut': s = s[:R.randrange(n)]
        elif kind == 'zeroed block': at = R.randrange(0, n, 4096); s[at:at + 4096] = bytes(len(s[at:at + 4096]))
        open(p, 'wb').write(s)
    if kind == 'exchanged':
        fs = files(); data = [open(p, 'rb').read() for p in fs]
        for p, s in zip(fs, data[1:] + data[:1]): open(p, 'wb').write(s)
for kind in ('one bit', 'cut', 'zeroed block', 'exchanged'):
    hurt(kind); r = ask(new); show(kind, r, want); r = ask(new); show('  and once more', r, want)
shutil.rmtree(store); r = ask(old); show('written by the version before', r, want); r = ask(new); show('  read by the new one', r, want); r = ask(old); show('  read by the old one again', r, want); shutil.rmtree(store)
