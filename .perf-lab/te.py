#!/usr/bin/env python3
"""Edits in turn between packages: the module compiler driven as a Bazel worker, without Bazel.

te.py turn PAIR ROUNDS ARM...   edits in turn and in a row
te.py clean SHAPE ROUNDS ARM... a clean build of three huge packages and 40 small ones
te.py bytes PAIR COUNT ARM      random edits over two packages against a fresh worker
An ARM is TREE[:flag,flag...]; TREE is a folder of tools beside this file (arms/TREE).
Needs HM (work folder); DART_SDK, FE_SRC and FLUTTER_* are found or fetched.
"""
import collections, hashlib, json, os, random, re, shutil, statistics, subprocess, sys, tarfile, threading, time, urllib.request
HERE = os.path.dirname(os.path.abspath(__file__)); W = os.environ["HM"]
for d in ("tmp", "raw", "ws", "aot"): os.makedirs(f"{W}/{d}", exist_ok=True)
CH = "https://storage.googleapis.com/"

def fetch(url, out):
    urllib.request.urlretrieve(url, out); return out

if "FE_SRC" not in os.environ:
    with tarfile.open(HERE + "/src.tar.xz") as t: t.extractall(W, members=[m for m in t.getmembers() if m.name.startswith("fe")], filter="data")
    os.environ["FE_SRC"] = W + "/fe"
if "DART_SDK" not in os.environ:
    subprocess.run(["unzip", "-q", fetch(CH + "dart-archive/channels/stable/release/3.14.4/sdk/dartsdk-linux-" + {"x86_64": "x64", "aarch64": "arm64"}[os.uname().machine] + "-release.zip", W + "/sdk.zip"), "-d", W], check=True)
    os.environ["DART_SDK"] = W + "/dart-sdk"
sys.path.insert(0, HERE)
import hm
from hm import read, write, dart_files, sha
WS = W + "/ws"; SDK = os.environ["DART_SDK"]
ORDINARY = ["--evict-others-above-mb=1024", "--max-rss-mb=1536", "--keep-module-min-sources=0"]
BODY = "\nint hmBody() {\n  return 0 /*HM*/;\n}\n"

def note(**row):
    print(json.dumps(row), flush=True); open(W + "/raw/rows.jsonl", "a").write(json.dumps(row) + "\n")

# --- packages -----------------------------------------------------------------------------------------------------------
P = {}   # name -> dict(dir, set, edits, target)
SETS = {}  # set -> dict(direct, dirs{name: (dir, lv)}, target, platform, outline)

def ext_set(name, dirs, target="vm", platform=None, direct=None):
    SETS[name] = dict(dirs=dirs, target=target, platform=platform or SDK + "/lib/_internal/vm_platform_strong.dill", direct=direct or list(dirs), outline=None)

def vm_set():
    if "vm" in SETS: return
    lv = {p["name"]: p["languageVersion"] for p in json.load(open(HERE + "/pc.json"))["packages"]}
    for p in hm.EXTERNAL: shutil.copytree(f"{hm.FE}/pub/{p}", f"{WS}/vmext/{p}", dirs_exist_ok=True)
    ext_set("vm", {p: (f"vmext/{p}", lv[p]) for p in hm.EXTERNAL})

def add(name, d, where, edits, lv):
    for e in edits:
        s = read(f"{WS}/{d}/lib/{e}")
        if "/*HM*/" not in s: write(f"{WS}/{d}/lib/{e}", s + BODY)
    fs = dart_files(f"{WS}/{d}/lib"); P[name] = dict(name=name, dir=d, set=where, edits=edits, lv=lv, files=len(fs), mb=round(sum(map(os.path.getsize, fs)) / 1e6, 1))
    print("package", P[name], flush=True)

def rename(lib, old, new):
    for f in dart_files(lib):
        s = read(f)
        if f"package:{old}/" in s: write(f, s.replace(f"package:{old}/", f"package:{new}/"))

def candidates(lib, n):
    """Libraries to edit, spread over the package: no parts, no part-of, with a class."""
    good = [f for f in dart_files(lib) if not re.search(r"^part\b", (t := read(f)), re.M) and re.search(r"^class ", t, re.M) and "hmBody" not in t]
    return [os.path.relpath(good[len(good) * (2 * i + 1) // (2 * n)], lib) for i in range(n)]

AWS_DEPS = {}
def aws(name, part=None):
    """aws_client whole, or `part` (i, n): every n-th service with what it imports."""
    src = W + "/aws"
    if not os.path.exists(src):
        tgz = os.environ.get("AWS_TGZ") or fetch("https://github.com/agilord/aws_client/archive/refs/heads/master.tar.gz", W + "/aws.tgz")
        with tarfile.open(tgz) as t:
            ms = [m for m in t.getmembers() if m.isfile() and ("/aws_client/lib/" in m.name or m.name.endswith("/aws_client/pubspec.yaml"))]
            t.extractall(W + "/awsx", members=ms, filter="data")
        root = next(os.path.dirname(f"{d}/x") for d, _, fs in os.walk(W + "/awsx") if "pubspec.yaml" in fs and re.search(r"^name:\s*aws_client\s*$", read(d + "/pubspec.yaml"), re.M))
        shutil.move(root, src)
        spec = read(src + "/pubspec.yaml"); m = re.search(r"^dependencies:\n((?:[ \t#].*\n|\n)+)", spec, re.M)
        AWS_DEPS["direct"] = re.findall(r"^  (\w+):", m[1], re.M)
    if "awsx" not in SETS:
        d = W + "/awsdeps"; write(d + "/pubspec.yaml", "name: dep\nenvironment:\n  sdk: ^3.13.0\ndependencies:\n" + "".join(f"  {x}: any\n" for x in AWS_DEPS["direct"]))
        subprocess.run([SDK + "/bin/dart", "pub", "get"], cwd=d, check=True, env={**os.environ, "PUB_CACHE": W + "/pub-cache"}, stdout=subprocess.DEVNULL)
        dirs = {}
        for x in json.load(open(d + "/.dart_tool/package_config.json"))["packages"]:
            if x["name"] == "dep": continue
            shutil.copytree(x["rootUri"].removeprefix("file://") + "/lib", f"{WS}/awsext/{x['name']}/lib", dirs_exist_ok=True)
            dirs[x["name"]] = (f"awsext/{x['name']}", x["languageVersion"])
        ext_set("awsx", dirs, direct=AWS_DEPS["direct"])
    lib = f"{WS}/{name}/lib"; shutil.rmtree(lib, ignore_errors=True)
    if not part: shutil.copytree(src + "/lib", lib)
    else:
        i, n = part; tops = [f for f in dart_files(src + "/lib") if os.path.dirname(f) == src + "/lib"]
        todo, seen = [f for k, f in enumerate(tops) if k % n == i], set()
        while todo:
            f = todo.pop()
            if f in seen or not os.path.exists(f): continue
            seen.add(f); s = read(f)
            for u in re.findall(r"""^\s*(?:import|export|part)\s+['"]([^'"]+)['"]""", s, re.M) + re.findall(r"""if\s*\([^)]*\)\s*['"]([^'"]+)['"]""", s):
                if u.startswith("package:aws_client/"): todo.append(f"{src}/lib/{u[19:]}")
                elif ":" not in u: todo.append(os.path.normpath(os.path.join(os.path.dirname(f), u)))
        for f in seen: write(lib + f[len(src) + 4:], read(f))
    rename(lib, "aws_client", name); add(name, name, "awsx", candidates(lib, 5), "3.5")

def tiles(name, n, mb=0):
    """n copies of the SDK's compiler packages in a ring of imports; with mb filled up with functions of common shape."""
    vm_set(); tmp = W + "/tmp/tiles"; hm.dart_shape(tmp, n); lib = f"{WS}/{name}/lib"; shutil.rmtree(lib, ignore_errors=True); os.makedirs(os.path.dirname(lib), exist_ok=True); shutil.move(tmp + "/big/lib", lib); shutil.rmtree(tmp)
    rename(lib, "big", name); have = sum(map(os.path.getsize, dart_files(lib)))
    if have < mb * 1e6:
        big = sorted((f for f in dart_files(lib) if not re.search(r"^part\b", read(f), re.M)), key=os.path.getsize)[-300:]; each = int((mb * 1e6 - have) / len(big)) + 1
        for k, f in enumerate(big):
            out, size, i = [], 0, 0
            while size < each:
                out.append(f"\n/// Sums what the entries of [names] weigh, up to [limit].\nint hmSum{k}x{i}(List<String> names, int limit) {{\n  var total = {i};\n  for (final name in names.where((name) => name.length > {i % 7})) {{\n    final parts = name.split(' ').map((part) => part.trim()).toList();\n    total += parts.fold<int>(0, (sum, part) => sum + part.length);\n    if (total > limit) {{\n      throw StateError('too many names: $total of ${{names.length}}');\n    }}\n  }}\n  return total;\n}}\n"); size += len(out[-1]); i += 1
            write(f, read(f) + "".join(out))
    add(name, name, "vm", [f"t0/front_end/src/base/ticker.dart", *candidates(lib, 4)], "3.13")

def d55(name):
    """dart_55_small of the lab of #1707: three tiles, filled up to 55 MiB with one-line functions in the 200 largest files."""
    vm_set(); tmp = W + "/tmp/tiles"; hm.dart_shape(tmp, 3); lib = f"{WS}/{name}/lib"; shutil.rmtree(lib, ignore_errors=True); os.makedirs(os.path.dirname(lib), exist_ok=True); shutil.move(tmp + "/big/lib", lib); shutil.rmtree(tmp)
    rename(lib, "big", name); need = (55 << 20) + (200 << 10) - sum(map(os.path.getsize, dart_files(lib)))
    big = sorted((f for f in dart_files(lib) if not read(f).lstrip().startswith("part of ")), key=lambda f: len(read(f)), reverse=True)[:200]; each = need // 200 + 200
    for k, f in enumerate(big):
        out, size, i = [f"\n// --- hm padding for {os.path.basename(f)} ---"], 40, 0
        while size < each: out.append(f"int _hmPad_{k}_{i}(int x) => x + {i};"); size += len(out[-1]) + 1; i += 1
        write(f, read(f) + "\n".join(out) + "\n")
    # The first edited file is outside the cycle, as in that lab; the last one is in it.
    add(name, name, "vm", ["t0/vm/hm_base.dart", "t1/vm/hm_base.dart", "t2/vm/hm_base.dart", "t0/a_hm/leaf.dart", "t0/front_end/src/base/ticker.dart"], "3.13")

def syn(name, files, classes, seed, flutter=False):
    """A package of `files` files, half of them in cycles of up to 20 files."""
    rng = random.Random(seed); lib = f"{WS}/{name}/lib"; shutil.rmtree(lib, ignore_errors=True)
    if flutter: flutter_set()
    else: vm_set()
    for i in range(files):
        uses = {rng.randrange(max(0, i - 80), i) for _ in range(3)} if i else set()
        g = i // 40 * 40
        if i % 40 < 20 and g + 20 <= files: uses.add(g + (i - g + 1) % 20)
        uses = sorted(uses - {i}); out = "import 'package:flutter/material.dart';\n" if flutter else ""
        out += "".join(f"import 'package:{name}/f{u // 100}/s{u}.dart';\n" for u in uses)
        for c in range(classes):
            u = uses[c % len(uses)] if uses else None
            call = f"S{u}C{c}Model.count(value - 1, names)" if u is not None else "names.length"
            out += f"""
/// The model {c} of page {i}.
class S{i}C{c}Model {{
  const S{i}C{c}Model({{this.width = {c + 1}, this.label = 'label {i} {c}', this.items = const <int>[1, 2, {i}]}});
  final int width;
  final String label;
  final List<int> items;
  static int count(int value, List<String> names) {{
    if (value <= 0) return {c};
    var total = 0;
    for (final name in names.where((name) => name.startsWith('p{c}'))) {{
      final parts = name.split(' ').map((part) => part.trim()).toList();
      total += parts.fold<int>(0, (sum, part) => sum + part.length);
      if (total > {1000 + c}) {{
        throw StateError('too many names in page {i}: $total of ${{names.length}}');
      }}
    }}
    return total + {call};
  }}
  S{i}C{c}Model copyWith({{int? width, String? label, List<int>? items}}) => S{i}C{c}Model(width: width ?? this.width, label: label ?? this.label, items: items ?? this.items);
  Map<String, Object?> toJson() => <String, Object?>{{'width': width, 'label': label, 'items': items}};
}}
"""
            if flutter:
                child = f"S{u}C{c}View(model: S{u}C{c}Model(label: model.label))" if u is not None and i % 40 >= 20 else "const SizedBox(height: 4)"
                out += f"""
class S{i}C{c}View extends StatelessWidget {{
  const S{i}C{c}View({{super.key, required this.model}});
  final S{i}C{c}Model model;
  @override
  Widget build(BuildContext context) {{
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.all(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Icon(Icons.widgets, color: theme.colorScheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(model.label, style: theme.textTheme.titleMedium),
                  const SizedBox(height: 4),
                  {child},
                  Text('Item {i}.{c}: ${{model.width}}', style: theme.textTheme.bodySmall),
                ],
              ),
            ),
            TextButton(onPressed: () => debugPrint('tap {i}.{c}'), child: const Text('Open')),
          ],
        ),
      ),
    );
  }}
}}
"""
        write(f"{lib}/f{i // 100}/s{i}.dart", out)
    e = [files * k // 5 + 7 for k in range(5)]
    add(name, name, "fl" if flutter else "vm", [f"f{i // 100}/s{i}.dart" for i in e], "3.10")

def flutter_set():
    if "fl" in SETS: return
    lv = {}; names = ["characters", "collection", "material_color_utilities", "meta", "vector_math", "flutter"]
    if "FLUTTER_EXT" in os.environ:   # a folder of an existing Bazel output base
        x = os.environ["FLUTTER_EXT"]; platform = f"{x}/ai_rules_flutter++flutter+flutter_linux-x64/patched-sdk/flutter_patched_sdk/platform_strong.dill"
        libs = {n: f"{x}/ai_rules_flutter++flutter+deps__{n}/lib" for n in names}
    else:
        subprocess.run(f"curl -sSf {CH}flutter_infra_release/releases/stable/linux/flutter_linux_3.50.4-stable.tar.xz | tar xJ -C {W}", shell=True, check=True)
        f = W + "/flutter"; os.uname().machine == "aarch64" and shutil.rmtree(f + "/bin/cache")   # the archive holds x64 tools
        subprocess.run(["git", "config", "--global", "--add", "safe.directory", f]); subprocess.run([f + "/bin/flutter", "--version"], check=True); subprocess.run([f + "/bin/flutter", "precache", "--universal"], check=True)
        platform = subprocess.run(["find", f + "/bin/cache/artifacts/engine", "-path", "*flutter_patched_sdk/platform_strong.dill"], capture_output=True, text=True, check=True).stdout.split("\n")[0]
        d = W + "/fldeps"; write(d + "/pubspec.yaml", "name: dep\nenvironment:\n  sdk: ^3.13.0\ndependencies:\n  flutter:\n    sdk: flutter\n")
        subprocess.run([f + "/bin/flutter", "pub", "get"], cwd=d, check=True)
        got = json.load(open(d + "/.dart_tool/package_config.json"))["packages"]; lv = {x["name"]: x["languageVersion"] for x in got}
        libs = {x["name"]: (x["rootUri"].removeprefix("file://") if x["rootUri"].startswith("file:") else os.path.normpath(d + "/.dart_tool/" + x["rootUri"])) + "/lib" for x in got}
        names = [n for n in libs if n not in ("dep", "sky_engine")]
    for n in names: shutil.copytree(libs[n], f"{WS}/flext/{n}/lib", dirs_exist_ok=True, copy_function=shutil.copyfile)
    ext_set("fl", {n: (f"flext/{n}", lv.get(n, "3.13")) for n in names}, target="flutter", platform=platform)

def shape(name):
    if name in P: return
    k = name.rstrip("abc"); i = "abc".find(name[-1]) if name != k else 0
    if k == "aws": aws(name)
    elif k == "aws100": aws(name)
    elif k == "awshalf": aws(name, (i, 2))
    elif k == "d55": d55(name)
    elif k == "tiles": tiles(name, 3, 57.8)
    elif k == "mid": syn(name, 1500, 9, 11 + i)
    elif k == "ctl": syn(name, 400, 9, 41 + i)
    elif k == "flmid": syn(name, 1200, 5, 21 + i, flutter=True)
    elif k == "flhuge": syn(name, 1800, 14, 31 + i, flutter=True)
    else: raise SystemExit("no shape " + name)

# --- requests -----------------------------------------------------------------------------------------------------------
DIG = {}
def digest(path):
    st = os.stat(path); k = (path, st.st_mtime_ns, st.st_size)
    if k not in DIG: DIG[k] = sha(path)
    return DIG[k]

def request(name, out, small=None):
    """The arguments and inputs of one compile; paths are relative to WS. small: a package of 20 files on `leaf`."""
    assert not (name in SETS and name in P), name
    if name in SETS and not small:   # the outline of a set of dependencies
        s = SETS[name]; own = {n: d for n, d in s["dirs"].items()}; deps, direct, lvs = [], [], {}
    else:
        q = P[name]; s = SETS[q["set"]]; own = {name: (q["dir"], q["lv"])}; deps, direct = [s["outline"], *q.get("deps", [])], s["direct"] + q.get("direct", [])
    pj = f"packages/{name}.json"
    if not os.path.exists(f"{WS}/{pj}"):
        every = {**s["dirs"], **own, **({"leaf": ("leaf", "3.4")} if direct and "leaf" in direct else {})}
        write(f"{WS}/{pj}", json.dumps({"configVersion": 2, "packages": [dict(name=n, rootUri=f"multi-root:///{d}", packageUri="lib/", languageVersion=v) for n, (d, v) in every.items()]}))
    a = ["--target", s["target"], "--dart-sdk-summary", s["platform"], "--packages-file", pj, "--multi-root", ".", "--multi-root-scheme", "multi-root"]
    if s["target"] == "flutter": a += ["--track-widget-creation"]
    inputs = {s["platform"]: digest(s["platform"]), pj: digest(f"{WS}/{pj}")}
    for d in deps:
        a += ["--input-kmod", d]
        for f in ("outline.dill", "index.json"): inputs[f"{d}/{f}"] = digest(f"{WS}/{d}/{f}")
    n = 0
    for pkg, (d, _) in own.items():
        for f in dart_files(f"{WS}/{d}/lib"):
            rel = os.path.relpath(f, f"{WS}/{d}/lib"); path = f"{d}/lib/{rel}"; n += 1
            a += ["--source", f"package:{pkg}/{rel}", "--input-source", path, "--own-source-file", path, "--library-digest", f"{pkg}/{rel}"]; inputs[path] = digest(f)
    shards = 1
    if n >= 16:
        shards = 16
        while shards < n and shards < 4096: shards *= 2
    os.makedirs(f"{WS}/{out}", exist_ok=True)
    a += ["--output", f"{out}/{name}.kmod", "--output-outline", f"{out}/{name}.koutline", "--excluded-output", f"{out}/{name}.excluded.txt", "--unused-inputs-list", f"{out}/{name}.unused",
          "--output-library-digests", f"{out}/{name}.klib", "--name-shards", str(shards), "--target-label", "//" + name, "--check-imports"]
    for p in own: a += ["--own-package", p]
    for p in direct: a += ["--direct-package", p]
    return a, inputs

AOT = {}
def arm(spec):
    """(snapshot, flags) of TREE[:flag,flag]"""
    tree, _, flags = spec.partition(":")
    if tree not in AOT:
        AOT[tree] = f"{W}/aot/{tree}.aot"
        if not os.path.exists(AOT[tree]) or os.environ.get("REBUILD"): t = time.time(); hm.build(f"{HERE}/arms/{tree}", AOT[tree], "0" * 10); print("built", tree, round(time.time() - t, 1), flush=True)
    return AOT[tree], [f for f in flags.split(",") if f]

class Worker(hm.Worker):
    def __init__(self, spec, flags=ORDINARY):
        aot, more = arm(spec); super().__init__(aot, ["--worker-timing", *flags, *more], cwd=WS); self.seen = 0
    def cpu(self):
        s = open(f"/proc/{self.p.pid}/stat").read(); f = s[s.rfind(")") + 2:].split(); return (int(f[11]) + int(f[12])) / 100
    def ask(self, name, out, **more):
        a, inp = request(name, out); c = self.counter.read(); r = self.request(a, inp); c = self.counter.read() - c
        if r["code"] != 0: print(r["out"][:3000], "\n".join(self.lines()[-5:])); raise SystemExit(f"{name}: exit {r['code']}")
        for _ in range(100):
            new = [l for l in self.lines()[self.seen:] if " timing " in l]
            if new: break
            time.sleep(0.01)
        if name in P and P[name]["edits"]:
            q = P[name]; sent = sum(1 for x in inp if x.startswith(q["dir"] + "/lib/")); left = os.path.getsize(f"{WS}/{out}/{name}.excluded.txt") and len(read(f"{WS}/{out}/{name}.excluded.txt").splitlines())
            assert abs(sent - q["files"]) < 20 and left < 20, (name, sent, q["files"], "left out", left)
        self.seen = len(self.lines()); line = new[-1]; get = lambda k: (re.search(rf"\b{k}=(\S+)", line) or [0, ""])[1]
        return dict(p=name, gi=round(c / 1e9, 3), peak=r["peak"], rss=r["rss"], state=get("state"), reused=get("reused"), changed=get("changed"), dropped=get("dropped"), modules=get("modules"), groups=get("groups"), trim=get("trim"), reason=(re.search(r"reason=(.*)$", line) or [0, ""])[1][:150], **more)

def outlines():
    """The outlines of the dependency sets, by the first tree."""
    for n, s in SETS.items():
        if s["outline"]: continue
        w = Worker(FIRST, ORDINARY); w.ask(n, "dep"); w.close(); s["outline"] = f"dep/{n}.koutline"

def wipe(out): shutil.rmtree(f"{WS}/{out}", ignore_errors=True)
N = [0]
def edit(name, k):
    N[0] += 1; q = P[name]; f = f"{WS}/{q['dir']}/lib/{q['edits'][k % len(q['edits'])]}"
    s, n = re.subn(r"return \d+ /\*HM\*/;", f"return {N[0]} /*HM*/;", read(f), count=1); assert n == 1, f; write(f, s)

def brief(rows): return " ".join(f"{r['p'][-6:]}:{r['gi']}Gi/{r['state'].replace('module-', 'm-')}{'!' + r['dropped'] if r['dropped'] else ''}/{r['peak']}^{r['rss']}" for r in rows)

def turned(arms, r): k = (r + int(os.environ.get("ROT", 0))) % len(arms); return arms[k:] + arms[:k]

def turn(names, rounds, arms, edits=8):
    """Clean compile of each package, then edits in turn; and the same number of edits of each package in a row."""
    for n in names: shape(n)
    outlines(); modes = os.environ.get("MODES", "turn,row").split(",")
    for r in range(rounds):
        order = turned(arms, r)
        for a in order:
            for mode in modes:
                w = Worker(a); out = f"o{r}"
                rows = [w.ask(n, out, step="clean") for n in names]
                seq = [names[i % len(names)] for i in range(edits)] if mode == "turn" else [n for n in names for _ in range(edits // len(names))]
                count = collections.Counter()
                for n in seq:
                    edit(n, count[n]); count[n] += 1; rows.append(w.ask(n, out, step=f"edit{count[n]}"))
                rest = rows[-1]["rss"]; time.sleep(33 if not os.environ.get("NOIDLE") else 0); idle = round(w.status("VmRSS"))
                edit(names[0], 0); rows.append(w.ask(names[0], out, step="after-idle"))
                peak = max(x["peak"] for x in rows); w.close(); wipe(out)
                note(what="turn", mode=mode, arm=a, round=r, names=names, peak=peak, rest=rest, idle=idle, rows=rows)
                print(f"## {a} {mode} r{r} peak={peak} rest={rest} idle={idle} | {brief(rows)}", flush=True)

def mix(names, rounds, arms):
    """Two packages edited in turn with an edit of a small package between, then a burst of 40 small packages built anew."""
    for n in names: shape(n)
    outlines(); small = small_packages(P[names[0]]["set"]); w = Worker(FIRST); w.ask("leaf", "dep"); w.close()
    for r in range(rounds):
        for a in turned(arms, r):
            w = Worker(a); rows = [w.ask(n, "m", step="clean") for n in [*names, "s0"]]; count = collections.Counter()
            for i in range(8):
                for n in (names[i % 2], "s0"): edit(n, count[n]); count[n] += 1; rows.append(w.ask(n, "m", step=f"edit{count[n]}"))
            burst = [w.ask(n, "m", step="burst") for n in small[1:]]; peak = max(x["peak"] for x in burst)
            edit(names[0], 1); rows.append(w.ask(names[0], "m", step="after-burst")); w.close(); wipe("m")
            note(what="turn", mode="mix", arm=a, round=r, names=names, peak=max(x["peak"] for x in rows), rest=burst[0]["rss"], idle=peak, burst=round(sum(x["gi"] for x in burst), 2), rows=rows)
            print(f"## {a} mix r{r} burst={round(sum(x['gi'] for x in burst), 2)}Gi/{peak}MB | {brief(rows)}", flush=True)

def small_packages(where):
    write(WS + "/leaf/lib/leaf.dart", "int leafVal(int x) => x + 1;\n")
    s = SETS[where]; fl = where == "fl"
    P["leaf"] = dict(name="leaf", dir="leaf", set=where, edits=[], lv="3.4"); names = []
    for k in range(40):
        n = f"s{k}"; names.append(n)
        for i in range(20):
            imp = ("import 'package:flutter/material.dart';\n" if fl else "") + (f"import 'f{i - 1}.dart';\n" if i else "import 'package:leaf/leaf.dart';\n"); call = f"f{i - 1}(x)" if i else "leafVal(x)"
            body = f"class S{k}x{i} extends StatelessWidget {{\n  const S{k}x{i}({{super.key}});\n  @override\n  Widget build(BuildContext context) => const Text('{i}');\n}}\n" if fl else f"class S{k}x{i} {{\n  const S{k}x{i}();\n  int run(int x) => {call} + {i};\n}}\n"
            write(f"{WS}/{n}/lib/f{i}.dart", f"{imp}{body}int f{i}(int x) => {call} + {i};\n")
        write(f"{WS}/{n}/lib/f0.dart", read(f"{WS}/{n}/lib/f0.dart") + BODY)
        P[n] = dict(name=n, dir=n, set=where, edits=["f0.dart"], files=20, lv="3.10" if fl else "3.4", deps=["dep/leaf.koutline"], direct=["leaf"])
    return names

def clean(names, rounds, arms):
    """Three huge packages among 40 small ones, on 1 and on 2 workers."""
    for n in names: shape(n)
    outlines(); small = small_packages(P[names[0]]["set"]); w = Worker(FIRST); w.ask("leaf", "dep"); w.close()
    jobs = [*small[:10], names[0], *small[10:20], names[1], *small[20:30], names[2], *small[30:]]
    for r in range(rounds):
        for nw in (1, 2):
            for a in (arms if r % 2 == 0 else arms[::-1]):
                ws = [Worker(a) for _ in range(nw)]; todo = list(jobs); lock = threading.Lock(); states = collections.Counter(); over = [0, False]; bad = []
                def watch():
                    while not over[1]: over[0] = max(over[0], sum(x.status("VmRSS") for x in ws)); time.sleep(0.02)
                def loop(x):
                    while True:
                        with lock:
                            if not todo or bad: return
                            n = todo.pop(0)
                        try: row = x.ask(n, "c")
                        except SystemExit as e: bad.append(str(e)); return
                        with lock: states[row["state"] + ("!" + row["dropped"] if row["dropped"] else "")] += 1
                t0 = threading.Thread(target=watch); t0.start(); c0 = sum(x.counter.read() for x in ws)
                th = [threading.Thread(target=loop, args=(x,)) for x in ws]; [x.start() for x in th]; [x.join() for x in th]
                gi = (sum(x.counter.read() for x in ws) - c0) / 1e9; over[1] = True; t0.join(); [x.close() for x in ws]; wipe("c")
                if bad: raise SystemExit(bad)
                note(what="clean", arm=a, round=r, workers=nw, names=names, gi=round(gi, 3), peak=round(over[0]), states=states)

def tree(out): return {f"{d}/{f}"[len(f"{WS}/{out}"):]: sha(f"{d}/{f}") for d, _, fs in os.walk(f"{WS}/{out}") for f in fs}
def bytes_(names, count, a, seed=5):
    """Random edits over the packages on one worker; after each, a fresh worker compiles the same request."""
    for n in names: shape(n)
    outlines(); rng = random.Random(seed + int(os.environ.get("SEED", 0))); w = Worker(a); fresh_dir = "fresh"
    for n in names: w.ask(n, "k_" + n)
    differ, states, kinds, extra = 0, collections.Counter(), collections.Counter(), {n: 0 for n in names}
    for i in range(count):
        n = rng.choice(names); q = P[n]; lib = f"{WS}/{q['dir']}/lib"; kind = rng.choices(["body", "body2", "decl", "arrow", "new", "gone"], [8, 3, 2, 1, 1, 1])[0]; f = f"{lib}/{rng.choice(q['edits'])}"
        if kind == "gone" and not extra[n]: kind = "new"
        if kind.startswith("body"):
            for _ in range(1 if kind == "body" else 3): edit(n, rng.randrange(5))
        elif kind == "decl": hm.decl_edit(f, i)
        elif kind == "arrow": s = read(f); s = re.sub(r"\nint hmArrow\(\) => \d+;\n", "", s); write(f, s + f"\nint hmArrow() => {i};\n")
        elif kind == "new": extra[n] += 1; write(f"{lib}/hm_new{extra[n]}.dart", f"import 'package:{n}/{q['edits'][0]}';\nint hmNew{i}() {{\n  return hmBody() + {i};\n}}\n")
        else: os.remove(f"{lib}/hm_new{extra[n]}.dart"); extra[n] -= 1
        row = w.ask(n, "k_" + n); wipe(fresh_dir); x = Worker(FIRST); fr = x.ask(n, fresh_dir); x.close()
        one, two = tree("k_" + n), tree(fresh_dir); bad = [p for p in one.keys() | two.keys() if one.get(p) != two.get(p)]
        # The list of outputs names the folder in no file; a difference is a difference.
        states[row["state"]] += 1; kinds[kind] += 1; differ += bool(bad)
        if bad or i % 10 == 0: print(i, n, kind, row["state"], row["gi"], row["peak"], "fresh", fr["gi"], "files", len(one), "differ", len(bad), bad[:6], flush=True)
    note(what="bytes", arm=a, names=names, count=count, differ=differ, states=states, kinds=kinds); w.close()
    if differ: raise SystemExit("bytes differ")

if __name__ == "__main__":
    what, names, count, arms = sys.argv[1], sys.argv[2].split("+"), int(sys.argv[3]), sys.argv[4:]
    FIRST = arms[0].split(":")[0]; [arm(a) for a in arms]
    print("machine", os.cpu_count(), open("/proc/meminfo").readline().strip(), (re.search(r"model name\s*:\s*(.*)", open("/proc/cpuinfo").read()) or [0, os.uname().machine])[1], flush=True)
    if what == "turn": turn(names, count, arms, int(os.environ.get("EDITS", 8)))
    elif what == "mix": mix(names, count, arms)
    elif what == "both": turn(names, count, arms, int(os.environ.get("EDITS", 8))); mix(names, 1, arms)
    elif what == "clean": clean(names, count, arms)
    elif what == "bytes": bytes_(names, count, arms[-1])
