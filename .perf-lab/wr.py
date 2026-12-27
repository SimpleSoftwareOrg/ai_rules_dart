"""wr.py SHAPE ROUNDS ARM...: a clean lint (empty store) and declaration edits; instructions up to the answer, and after it until the worker is quiet; bytes written to the store."""
import os, re, sys, time
import wl
shape, rounds, *arms = sys.argv[1:]; b = wl.Bed(shape); out = open(f"{wl.WORK}/{os.environ.get('OUT', 'wr')}.log", 'a')
edited = f"{b.ws}/big/lib/t0/" + ('widgets/message_list.dart' if shape == 'zulip' else 'front_end/src/base/ticker.dart'); orig = wl.read(edited).replace(wl.MARK, ''); seen = {}
def size(d): return {f'{r}/{n}': os.path.getsize(f'{r}/{n}') for r, _, ns in os.walk(d) for n in ns if not n.endswith('.tmp')}
def quiet(w):
    last, still = w.counter.read(), 0
    while still < 4:
        time.sleep(.5); now = w.counter.read(); still = still + 1 if now - last < 5e6 else 0; last = now
    return last
try:
    for r in range(int(rounds)):
        for arm in arms if r % 2 == 0 else arms[::-1]:
            name = arm.split('=')[0]; wl.write(edited, orig + wl.MARK); b.set_low(wl.low_text()); w = b.worker(arm); had = {}
            for i, st in enumerate(['clean', 'decl', 'decl', 'body']):
                if st == 'decl': wl.write(edited, re.sub(r'int hmName\d+', f'int hmName{200 + i}', wl.read(edited)))
                if st == 'body': wl.write(edited, re.sub(r'return \d+ /\*HM\*/', f'return {200 + i} /*HM*/', wl.read(edited)))
                x = b.ask(w, b.lint); i0 = w.counter.read(); after = (quiet(w) - i0) / 1e9; now = size(f'{b.root}/../store-{name}'); new = sum(v for p, v in now.items() if p not in had); had = now; k = wl.findings(x); same = seen.setdefault(i, k) == k
                g = [int(m[1]) * 60 + float(m[2]) for m in re.finditer(r'name: writeCacheEntry, count: \d+, elapsed: 0:(\d+):([\d.]+)', x['err'])]
                print(f"r{r} {name:6} {i} {st:6} answer {x['gi']:8.2f} G  after {after:7.2f} G  sum {x['gi'] + after:8.2f}  peak {x['hwm']} MB  written {new / 1e6:.1f} MB in {len(now)} files  writeCacheEntry {sum(g):.2f} G  code {x['code']} {k[0]} {'same' if same else 'DIFFERENT'}", file=out, flush=True)
            w.close()
finally: wl.write(edited, orig); b.set_low(wl.low_text()); b.lowworker.close()
