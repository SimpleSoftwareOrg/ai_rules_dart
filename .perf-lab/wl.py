"""Warm lint of a bed made by lp2.py, driven without Bazel; retired user instructions of the worker per request.

wl.py SHAPE ROUNDS ARM...    ARM: NAME=file.aot[,--flag...]; env STEPS=body,body,decl,...  OUT=json
"""
import base64, contextlib, glob, hashlib, json, os, random, re, shutil, signal, struct, subprocess, sys, threading, time
sys.path[:0] = [os.path.dirname(os.path.abspath(__file__))]
import insn
import proof_env as pe
LAB = os.path.dirname(os.path.abspath(__file__)); WORK = os.path.dirname(LAB)
WFLAGS = ['--persistent_worker', '--worker-timing', '--analysis-cache-mb=1024', '--analysis-session-files=40000', '--experimental-analysis-fine-dependencies']
if 'default' in sys.argv: sys.argv.remove('default'); WFLAGS.pop(); print('DEFAULT FLAGS', WFLAGS, flush=True)

class Worker(pe.WorkerClient):
    """Counted from its first instruction, by us and (LAB_INSN_FD) by itself."""
    def __init__(self, runtime, aot, flags, cwd, inside=True):
        self.cmd = cmd = [runtime, '--new_gen_semi_max_size=8', '--dontneed_on_sweep', aot, *flags]; self.cwd = cwd
        r, w = os.pipe(); os.set_inheritable(w, True)
        code = f"import sys,os;sys.path.insert(0,{LAB!r});import insn,ctypes\nif {inside}:\n c=insn.Counter(0,on_exec=True);os.set_inheritable(c.fd,True);os.environ['LAB_INSN_FD']=str(c.fd)\nos.kill(os.getpid(),19);os.execv(sys.argv[1],sys.argv[1:])"
        env = {k: v for k, v in os.environ.items() if not k.startswith('RULES_DART')}
        self.proc = subprocess.Popen([sys.executable, '-c', code, *cmd], cwd=cwd, stdin=-1, stdout=-1, stderr=-1, bufsize=0, env=env)
        os.close(r); os.close(w); self._stderr_lock = threading.Lock(); self._stderr_chunks = []; self._stderr_thread = threading.Thread(target=self._reader_loop, daemon=True)
        os.waitpid(self.proc.pid, os.WUNTRACED); self.counter = insn.Counter(self.proc.pid, on_exec=True); self._stderr_thread.start(); os.kill(self.proc.pid, signal.SIGCONT)
    def ask(self, args, inputs):
        pid = self.proc.pid
        with contextlib.suppress(OSError): open(f'/proc/{pid}/clear_refs', 'w').write('5')
        i0 = self.counter.read(); code, out, err, _, _ = self.send(args, inputs); i1 = self.counter.read()
        if 'PERF' in err:
            while 'ENDPERF' not in err: time.sleep(.01); err += self._drain_stderr()
        hwm = int(re.search(r'VmHWM:\s+(\d+)', open(f'/proc/{pid}/status').read())[1]) // 1024
        return dict(code=code, out=out, err=err, gi=round((i1 - i0) / 1e9, 3), hwm=hwm)

def write(p, s):
    os.makedirs(os.path.dirname(p), exist_ok=True)
    if os.path.exists(p) and not os.access(p, os.W_OK): os.remove(p)
    with open(p, 'w', encoding='utf-8') as f: f.write(s)
def read(p):
    with open(p, encoding='utf-8') as f: return f.read()

class Bed:
    def __init__(self, shape):
        self.root = f'{WORK}/bed-{shape}/hm'; self.ws = f'{self.root}/ws/b'; self.x = os.path.realpath(f'{self.root}/ob/execroot/_main'); self.shape = shape
        g = json.load(open(f'{self.root}/aq.json')); frag = {f['id']: f for f in g['pathFragments']}
        def path(i):
            f = frag[i]; return (path(f['parentId']) + '/' if f.get('parentId') else '') + f['label']
        art = {a['id']: path(a['pathFragmentId']) for a in g['artifacts']}; deps = {d['id']: d for d in g['depSetOfFiles']}
        def files(ids):
            seen, out, todo = set(), [], list(ids)
            while todo:
                i = todo.pop()
                if i in seen: continue
                seen.add(i); out += deps[i].get('directArtifactIds', []); todo += deps[i].get('transitiveDepSetIds', [])
            return sorted({art[a] for a in out})
        self.act = {}
        for a in g['actions']:
            args = a['arguments']; k = next(i for i, x in enumerate(args) if x.endswith('.aot')); outs = [art[o] for o in a['outputIds']]
            for pf in a.get('paramFiles', []):
                q = f"{self.x}/{pf['execPath']}"
                if not os.path.exists(q): write(q, '\n'.join(pf.get('arguments', [])) + '\n')
            self.act[a['mnemonic'], outs[0].split('/bin/')[1].split('/')[0]] = dict(args=args[k + 1:], runtime=args[0], inputs=files(a['inputDepSetIds']), outs=outs, params=[p['execPath'] for p in a.get('paramFiles', [])])
        self.lint = next(v for (m, n), v in self.act.items() if n == 'big' and m.startswith('DartAnalyze') and 'Summary' not in m)
        self.low = next(v for (m, n), v in self.act.items() if n == 'low' and 'Summary' in m)
        self.runtime = f"{self.x}/{self.lint['runtime']}"; self.dig = {}; self.lowworker = None
    def digest(self, p):
        st = os.stat(p); k = (st.st_mtime_ns, st.st_size, st.st_ino); old = self.dig.get(p)
        if old and old[0] == k: return old[1]
        d = hashlib.sha256(open(p, 'rb').read()).hexdigest().encode(); self.dig[p] = (k, d); return d
    def inputs(self, act):
        out = []
        for f in act['inputs'] + act['params']:
            q = f'{self.x}/{f}'
            if os.path.isdir(q): out += [(os.path.relpath(os.path.join(d, n), self.x), self.digest(os.path.join(d, n))) for d, _, ns in os.walk(q, followlinks=True) for n in sorted(ns)]
            else: out.append((f, self.digest(q)))
        return sorted(out)
    def ask(self, w, act):
        for o in act['outs']:
            q = f'{self.x}/{o}'
            if os.path.isdir(q) and not os.path.islink(q): subprocess.run(['chmod', '-R', 'u+w', q]); shutil.rmtree(q)
            elif os.path.lexists(q): os.remove(q)
            os.makedirs(os.path.dirname(q), exist_ok=True)
        return w.ask(act['args'], self.inputs(act))
    def set_low(self, text):
        """The library below the package gets [text]; its summary is made by a worker of its own."""
        write(f'{self.ws}/low/lib/low.dart', text)
        if not self.lowworker: self.lowworker = Worker(self.runtime, f'{WORK}/plain.aot', ['--persistent_worker', '--worker-timing'], self.x, inside=False)
        r = self.ask(self.lowworker, self.low); assert r['code'] == 0, r
    def worker(self, arm):
        name, spec = arm.split('=', 1); aot, *flags = spec.split(','); store = f'{self.root}/../store-{name}'; shutil.rmtree(store, ignore_errors=True); flags = [f'--analysis-cache-dir={store}', *flags]
        return Worker(self.runtime, os.path.join(WORK, aot), WFLAGS + flags, self.x, inside='count' in aot)

def findings(r):
    f = sorted(l for l in r['out'].splitlines() if re.search(r'\.dart:\d+:\d+', l)); return len(f), hashlib.sha256('\n'.join(f).encode()).hexdigest()[:12]

MARK = '\nint hmLeaf() {\n  return 100 /*HM*/;\n}\n\nint hmName100() {\n  return 1;\n}\n'
def low_text(f=0, m=0, t=0):
    """f changes a function, m a member of the class the package uses, t the name of a class."""
    return (f"/// Below the huge package.\nclass Low {{\n  const Low(this.a);\n  final int a;\n  int get b => a + 1;\n{f'  int member{m}() => {m};' if m else ''}\n}}\n\n"
            f"class LowOther{t} {{\n  int get c => {t};\n}}\n\nint lowOf(Low x{f', [int more = {f}]' if f else ''}) => x.a;\nint lowName{f}() => {f};\n")

def main():
    shape, rounds, *arms = sys.argv[1:]; b = Bed(shape); steps = os.environ.get('STEPS', 'body,body,decl,decl,depF,depF,depM,depM,depT,depT').split(',')
    edited = f"{b.ws}/big/lib/t0/" + ('widgets/message_list.dart' if shape == 'zulip' else 'front_end/src/base/ticker.dart'); orig = read(edited); orig = orig.replace(MARK, ''); rows = []; seen = {}
    out = open(f"{WORK}/{os.environ.get('OUT', 'wl')}.log", 'a')
    try:
        for r in range(int(rounds)):
            for arm in arms if r % 2 == 0 else arms[::-1]:
                name = arm.split('=')[0]; write(edited, orig + MARK); c = dict(f=0, m=0, t=0); b.set_low(low_text()); w = b.worker(arm); n = 100
                for i, st in enumerate(['cold', *steps]):
                    n += 1
                    if st == 'body': write(edited, re.sub(r'return \d+ /\*HM\*/', f'return {n} /*HM*/', read(edited)))
                    elif st == 'decl': write(edited, re.sub(r'int hmName\d+', f'int hmName{n}', read(edited)))
                    elif st.startswith('dep'): c[st[3].lower()] = n; b.set_low(low_text(**c))
                    a = b.ask(w, b.lint); k = findings(a); same = seen.setdefault((i, st), k) == k
                    t = ' '.join(l.split('total=')[-1] for l in a['err'].splitlines() if 'timing' in l)
                    print(f"r{r} {name:8} {i:2} {st:5} {a['gi']:9.3f} Gi  peak {a['hwm']:5} MB  code {a['code']} findings {k[0]} {'same' if same else 'DIFFERENT'} | {t}", file=out, flush=True)
                    if 'PERF' in a['err'] and r == 0: print(a['err'], file=open(f"{WORK}/{os.environ.get('OUT', 'wl')}-{name}-{i}-{st}.perf", 'w'))
                    if a['code'] not in (0, 1) or not k[0]: print('LOOK', a['out'][-2000:], a['err'][-2000:], file=out, flush=True)
                if os.environ.get('IDLE'):
                    rss = lambda: int(re.search(r'VmRSS:\s+(\d+)', open(f'/proc/{w.proc.pid}/status').read())[1]) // 1024
                    x = [rss()]
                    for _ in range(int(os.environ['IDLE']) // 30): time.sleep(30); x.append(rss())
                    print(f"idle r{r} {name} RSS MB every 30 s: {x}", file=out, flush=True)
                w.close()
    finally: write(edited, orig); b.set_low(low_text()); b.lowworker.close()
if __name__ == '__main__': main()
