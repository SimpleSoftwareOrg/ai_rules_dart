"""io.py MODE SHAPE ROUNDS ARM...: what the store costs. MODE bytes: 20 edits, bytes written after each; first: the first body edits, each after the worker is quiet; duel, turns: two workers with other states of the package and one store; swap: new workers, the state changes each time."""
import os, re, sys, time
import wl
mode, shape, rounds, *arms = sys.argv[1:]; b = wl.Bed(shape); out = open(f"{wl.WORK}/{os.environ.get('OUT', 'io')}.log", 'a')
edited = f"{b.ws}/big/lib/t0/" + ('widgets/message_list.dart' if shape == 'zulip' else 'front_end/src/base/ticker.dart'); orig = wl.read(edited).replace(wl.MARK, ''); seen = {}
def wrote(w): return int(re.search(r'wchar: (\d+)', open(f'/proc/{w.proc.pid}/io').read())[1])
def quiet(w):
    last, still = w.counter.read(), 0
    while still < 4:
        time.sleep(.5); now = w.counter.read(); still = still + 1 if now - last < 5e6 else 0; last = now
    return last
def text(name, body): return orig + wl.MARK.replace('return 100', f'return {body}').replace('hmName100', f'hmName{name}')
def step(tag, w, i, st, key):
    b0 = wrote(w); x = b.ask(w, b.lint); i0 = w.counter.read(); after = (quiet(w) - i0) / 1e9; k = wl.findings(x); same = seen.setdefault(key, k) == k; t = x['err']
    f = ' '.join(re.findall(r'\b(?:session|hits|misses|puts|rss|reason)=\S+', t)); print(f"{tag:14} {i:2} {st:6} answer {x['gi']:8.2f} G  after {after:6.2f} G  written {(wrote(w) - b0) / 1e6:7.1f} MB  peak {x['hwm']} MB  code {x['code']} {k[0]} {'same' if same else 'DIFFERENT'} | {f}", file=out, flush=True)
def store(name): d = f'{b.root}/../store-{name}'; s = [os.path.getsize(f'{r}/{n}') for r, _, ns in os.walk(d) for n in ns]; return f'{sum(s) / 1e6:.1f} MB in {len(s)} files'
STEPS = {'bytes': ['decl', 'body'] * 8 + ['depF', 'body', 'depT', 'body'], 'first': ['body'] * 3}
try:
    for r in range(int(rounds)):
        for arm in arms if r % 2 == 0 else arms[::-1]:
            name = arm.split('=')[0]; low = dict(f=0, m=0, t=0); b.set_low(wl.low_text())
            if mode == 'duel':
                import subprocess, shutil
                # state 0 and state 1 differ in a declaration at every step; the second worker gets the store of the first
                wl.write(edited, text(1000, 1)); w0 = b.worker(arm); step(f'r{r} {name} A', w0, 0, 'cold', 'A0'); aot, *flags = arm.split('=', 1)[1].split(',')
                w1 = wl.Worker(b.runtime, os.path.join(wl.WORK, aot), wl.WFLAGS + [f'--analysis-cache-dir={b.root}/../store-{name}', *flags], b.x, inside=False)
                wl.write(edited, text(2000, 1)); step(f'r{r} {name} B', w1, 0, 'cold', 'B0')
                for i in range(1, 6):
                    for tag, w, n in (('A', w0, 1000), ('B', w1, 2000)): wl.write(edited, text(n, 100 * i)); step(f'r{r} {name} {tag}', w, i, 'body', tag + '0')
                print(f'r{r} {name} store', store(name), file=out, flush=True); w0.close(); w1.close(); continue
            if mode in ('turns', 'swap'):
                aot, *flags = arm.split('=', 1)[1].split(','); flags = wl.WFLAGS + [f'--analysis-cache-dir={b.root}/../store-{name}', *flags]
                new = lambda: wl.Worker(b.runtime, os.path.join(wl.WORK, aot), flags, b.x, inside=False)
                wl.write(edited, text(1000, 1)); w0 = b.worker(arm); step(f'r{r} {name} A', w0, 0, 'cold', 'cold')
                if mode == 'turns':  # both kept; each changes its declaration, then two bodies, one step each in turn
                    wl.write(edited, text(2000, 1)); w1 = new(); step(f'r{r} {name} B', w1, 0, 'cold', 'cold'); nm = [1000, 2000]
                    for i, st in enumerate(['decl', 'body', 'body', 'decl', 'body', 'body'], 1):
                        for x, w in enumerate((w0, w1)): nm[x] += st == 'decl'; wl.write(edited, text(nm[x], 100 * i)); step(f'r{r} {name} {"AB"[x]}', w, i, st, 'edited')
                    w1.close()
                else:  # a branch and back: each time a new worker, the store stays
                    for i in range(1, 7): w0.close(); wl.write(edited, text(2000 if i % 2 else 1000, 1)); w0 = new(); step(f'r{r} {name} {"AB"[i % 2]}', w0, i, 'fresh', 'edited')
                print(f'r{r} {name} store', store(name), file=out, flush=True); w0.close(); continue
            wl.write(edited, text(1, 1)); w = b.worker(arm); step(f'r{r} {name}', w, 0, 'cold', 0); nm = bd = 1; total = 0
            for i, st in enumerate(STEPS[mode], 1):
                if st == 'decl': nm = 100 + i
                elif st == 'body': bd = 100 + i
                else: low[st[3].lower()] = i; b.set_low(wl.low_text(**low))
                wl.write(edited, text(nm, bd)); step(f'r{r} {name}', w, i, st, i)
            print(f'r{r} {name} store', store(name), file=out, flush=True); w.close()
finally: wl.write(edited, orig); b.set_low(wl.low_text()); b.lowworker.close()
