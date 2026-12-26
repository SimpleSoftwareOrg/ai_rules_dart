"""Lab for huge modules: the module compiler run directly as a Bazel worker, without Bazel.

Shapes: `dart` tiles copies of the SDK's front_end, kernel, _fe_analyzer_shared and vm; `zulip` tiles copies of
Zulip's lib. Copies are joined in a ring of imports, so that one library cycle goes through all of them.
"""
import signal, insn
import hashlib, json, os, re, shutil, subprocess, sys, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
H = os.environ["HM"]
SDK = os.environ["DART_SDK"]
FE = os.environ["FE_SRC"]  # holds sdk/pkg and pub
VMFLAGS = ["--new_gen_semi_max_size=8", "--dontneed_on_sweep"]


def write(p, s):
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "wb" if isinstance(s, bytes) else "w") as f:
        f.write(s)


def read(p):
    with open(p, encoding="utf-8") as f:
        return f.read()


def dart_files(root):
    return sorted(os.path.join(d, f) for d, _, fs in os.walk(root) for f in fs if f.endswith(".dart"))


# --- worker protocol ---------------------------------------------------------------------------------------------------
def varint(n):
    out = bytearray()
    while True:
        b = n & 127
        n >>= 7
        out.append(b | (128 if n else 0))
        if not n:
            return bytes(out)


def field(num, data):
    return varint(num << 3 | 2) + varint(len(data)) + data


class Worker:
    """One module compiler process; `trace` holds (seconds, rss MB) from /proc."""

    def __init__(self, aot, flags=(), vmflags=VMFLAGS, log=None, runtime=None, env=None, cwd=None):
        self.log = log or f"{H}/tmp/worker-{os.getpid()}-{id(self)}.log"
        self.err = open(self.log, "wb")
        # Stopped before it becomes the worker, so that the counter sees its first instruction and all its threads.
        self.p = subprocess.Popen(["/bin/sh", "-c", 'kill -STOP $$; exec "$@"', "sh", runtime or SDK + "/bin/dartaotruntime", *vmflags, aot, "--persistent_worker", *flags], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.err, cwd=cwd, env={**os.environ, **(env or {})})
        os.waitpid(self.p.pid, os.WUNTRACED); self.counter = insn.Counter(self.p.pid, on_exec=True); os.kill(self.p.pid, signal.SIGCONT)
        self.trace, self.over = [], False
        self.t0 = time.time()
        threading.Thread(target=self._watch, daemon=True).start()

    def status(self, key):
        try:
            return int(re.search(key + r":\s+(\d+)", open(f"/proc/{self.p.pid}/status").read())[1]) / 1024
        except (OSError, TypeError):
            return 0

    def _watch(self):
        while not self.over and self.p.poll() is None:
            self.trace.append((round(time.time() - self.t0, 2), round(self.status("VmRSS"))))
            time.sleep(0.05)

    def reset_peak(self):
        try:
            open(f"/proc/{self.p.pid}/clear_refs", "w").write("5")
        except OSError as e:
            print("no reset of the peak:", e)

    def request(self, args, inputs=None):
        msg = b"".join(field(1, a.encode()) for a in args)
        for path, digest in (inputs or {}).items():
            msg += field(2, field(1, path.encode()) + field(2, digest))
        self.reset_peak()
        t = time.time()
        self.p.stdin.write(varint(len(msg)) + msg)
        self.p.stdin.flush()
        n = s = 0
        while True:
            c = self.p.stdout.read(1)
            if not c:
                return dict(code=-1, s=time.time() - t, out="the worker died: " + str(self.p.wait()) + open(self.log).read()[-3000:], peak=0, rss=0)
            n |= (c[0] & 127) << s
            s += 7
            if c[0] < 128:
                break
        data = self.p.stdout.read(n)
        wall = time.time() - t
        code, out, i = 0, "", 0
        while i < len(data):
            key, i = self._int(data, i)
            if key & 7 == 0:
                v, i = self._int(data, i)
                code = v if key >> 3 == 1 else code
            else:
                ln, i = self._int(data, i)
                out = data[i:i + ln].decode() if key >> 3 == 2 else out
                i += ln
        return dict(code=code, s=round(wall, 2), out=out, peak=round(self.status("VmHWM")), rss=round(self.status("VmRSS")))

    @staticmethod
    def _int(b, i):
        n = s = 0
        while True:
            c = b[i]
            i += 1
            n |= (c & 127) << s
            s += 7
            if c < 128:
                return n, i

    def lines(self):
        self.err.flush()
        return open(self.log, errors="replace").read().splitlines()

    def close(self):
        self.over = True
        self.p.stdin.close()
        try:
            self.p.wait(20)
        except subprocess.TimeoutExpired:
            self.p.kill()
        self.err.close()


# --- shapes --------------------------------------------------------------------------------------------------------------
TILE = ["front_end", "kernel", "_fe_analyzer_shared", "vm", "build_integration"]
EXTERNAL = ["collection", "meta", "package_config", "path", "source_span", "string_scanner", "term_glyph", "yaml"]
RING = "front_end/src/base/processed_options.dart"


def dart_shape(ws, tiles, version="3.13"):
    """`tiles` copies of the SDK's compiler packages in one package `big`, in a ring of imports."""
    shutil.rmtree(ws, ignore_errors=True)
    packs = re.compile(r"""(['"])package:(%s)/""" % "|".join(TILE))
    for i in range(tiles):
        for p in TILE:
            root = f"{FE}/sdk/pkg/{p}/lib"
            for f in dart_files(root):
                s = open(f, encoding="utf-8").read()
                write(f"{ws}/big/lib/t{i}/{p}/{os.path.relpath(f, root)}", packs.sub(lambda m: f"{m[1]}package:big/t{i}/{m[2]}/", s))
        ring(f"{ws}/big/lib/t{i}/{RING}", f"package:big/t{(i + 1) % tiles}/{RING}", "ProcessedOptions")
        # Classes whose supertypes, annotations and mixins are in files far from them, so in other portions.
        write(f"{ws}/big/lib/t{i}/vm/hm_base.dart", f"import 'package:meta/meta.dart';\n\nconst hmFlag = bool.fromEnvironment('dart.vm.product');\n\nclass HmNote {{\n  const HmNote(this.on);\n  final bool on;\n}}\n\n@immutable\n@HmNote(hmFlag)\nabstract class HmBase {{\n  const HmBase();\n  int get size => {i};\n}}\n")
        write(f"{ws}/big/lib/t{i}/a_hm/leaf.dart", f"import 'package:big/t{i}/vm/hm_base.dart';\nimport 'package:meta/meta.dart' as next;\n\n@next.immutable\nabstract class HmSeal {{}}\n\n@HmNote(true)\nclass HmLeaf extends HmBase implements HmSeal {{\n  const HmLeaf();\n  @override\n  int get size => super.size + 1;\n}}\n")
    drop_unresolved(f"{ws}/big/lib")
    for p in EXTERNAL:
        shutil.copytree(f"{FE}/pub/{p}", f"{ws}/ext/{p}")
    lv = {p["name"]: p["languageVersion"] for p in json.load(open(HERE + "/pc.json"))["packages"]}
    packages(ws, {**{p: (f"ext/{p}", lv[p]) for p in EXTERNAL}, "big": ("big", version)})


def drop_unresolved(lib):
    """Takes out the files that import a package the lab does not have, and whatever imports those."""
    uses = {}
    for f in dart_files(lib):
        found = set()
        for uri in re.findall(r"""^\s*(?:import|export|part)\s+['"]([^'"]+)['"]""", read(f), re.M):
            if uri.startswith("package:big/"):
                found.add(f"{lib}/{uri[12:]}")
            elif uri.startswith("package:"):
                if uri[8:].split("/")[0] not in EXTERNAL:
                    found.add("missing")
            elif not uri.startswith("dart:"):
                found.add(os.path.normpath(os.path.join(os.path.dirname(f), uri)))
        uses[f] = found
    gone = {"missing"}
    while True:
        more = {f for f, u in uses.items() if f not in gone and u & gone}
        if not more:
            break
        gone |= more
    for f in gone - {"missing"}:
        os.remove(f)


def ring(path, target, cls):
    s = read(path)
    at = [m.end() for m in re.finditer(r"^(import|export)\s[^;]*;", s, re.M)][-1]
    write(path, s[:at] + f"\nimport '{target}' as hm_ring;\n" + s[at:] + f"\nhm_ring.{cls}? hmRing(hm_ring.{cls}? x) => x;\n")


def packages(ws, where):
    write(f"{ws}/packages.json", json.dumps({"configVersion": 2, "packages": [dict(name=n, rootUri=f"{'multi-root' if 1 else 'file'}:///{d}", packageUri="lib/", languageVersion=v) for n, (d, v) in where.items()]}, indent=1))


def sources(ws, pkg_dirs):
    """--source / --input-source arguments of the packages {name: dir}."""
    out = []
    for name, d in pkg_dirs.items():
        for f in dart_files(f"{ws}/{d}/lib"):
            out.append((f"package:{name}/{os.path.relpath(f, f'{ws}/{d}/lib')}", os.path.relpath(f, ws)))
    return out


def sha(p):
    with open(p, "rb") as f:
        return hashlib.sha256(f.read()).digest()


def request(ws, srcs, out, deps=(), target="vm", platform=None, track=False, extra=(), digests=True, name="big"):
    """The arguments and inputs of one compile. Paths are relative to ws, the working directory of the worker."""
    platform = platform or SDK + "/lib/_internal/vm_platform_strong.dill"
    a = ["--target", target, "--dart-sdk-summary", platform, "--packages-file", "packages.json", "--multi-root", ".", "--multi-root-scheme", "multi-root"]
    if target == "vm":
        a += ["-Ddart.vm.product=false", "-Ddart.vm.asan=false", "-Ddart.vm.msan=false", "-Ddart.vm.tsan=false"]
    if track:
        a += ["--track-widget-creation"]
    inputs = {platform: PLATFORM.setdefault(platform, sha(platform)), "packages.json": sha(ws + "/packages.json")}
    for d in deps:
        a += ["--input-kmod", d]
        for f in ("outline.dill", "index.json"):
            inputs[f"{d}/{f}"] = sha(f"{ws}/{d}/{f}")
    for uri, path in srcs:
        a += ["--source", uri, "--input-source", path]
        inputs[path] = sha(f"{ws}/{path}")
    a += ["--output", f"{out}/{name}.kmod", "--output-outline", f"{out}/{name}.koutline", "--excluded-output", f"{out}/{name}.excluded.txt"]
    os.makedirs(f"{ws}/{out}", exist_ok=True)
    if digests:
        a += ["--unused-inputs-list", f"{out}/{name}.unused", "--output-library-digests", f"{out}/{name}.klib", "--name-shards", "256"]
        for _, path in srcs:
            a += ["--library-digest", path]
    return a + list(extra), inputs


PLATFORM = {}


def tree(root):
    return {os.path.relpath(f"{d}/{f}", root): sha(f"{d}/{f}") for d, _, fs in os.walk(root) for f in fs}


def mb(paths):
    return sum(os.path.getsize(p) for p in paths) / 1e6


def body_edit(path, n):
    s, k = re.subn(r"return \d+ /\*HM\*/;", f"return {n} /*HM*/;", read(path), count=1)
    write(path, s if k else s + f"\nint hmLeaf() {{\n  return {n} /*HM*/;\n}}\n")


def decl_edit(path, n):
    s, k = re.subn(r"int hmName\d+\(\)", f"int hmName{n}()", read(path), count=1)
    write(path, s if k else s + f"\nint hmName{n}() {{\n  return 1;\n}}\n")


def build(lane, out, sdk_rev, fe=None):
    """The module compiler of a tree as an AOT snapshot."""
    pc = json.load(open(HERE + "/pc.json"))
    for p in pc["packages"]:
        n = p["name"]
        if n == "front_end_compat":
            p["rootUri"] = f"file://{lane}/front_end_compat/current/"
        else:
            kind = "pub" if n in EXTERNAL else "sdk/pkg"
            p["rootUri"] = f"file://{fe or FE}/{kind}/{n}"
    write(f"{out}.pc.json", json.dumps(pc))
    subprocess.run([SDK + "/bin/dart", "compile", "aot-snapshot", f"--packages={out}.pc.json", f"-Dsdk_hash={sdk_rev[:10]}", "-o", out, f"{lane}/module_compiler.dart"], check=True)
