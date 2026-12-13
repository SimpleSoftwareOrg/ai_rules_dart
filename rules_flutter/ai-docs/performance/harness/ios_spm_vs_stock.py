#!/usr/bin/env python3
"""Rules-built iOS app against stock `flutter build ios`, one command (slice 11 of the SwiftPM model).

    python3 ai-docs/performance/harness/ios_spm_vs_stock.py [--runs 5] [--cases a,b,...] [--bench DIR]
                                                            [--no-publish] [--profile]

Both sides build the same app: the two-plugin app of `e2e/ios_spm_model` (firebase_core 5.1.0 and
firebase_messaging 17.0.1) on Flutter 3.47.7, debug, simulator, arm64.
  stock : `flutter build ios --simulator --debug` on a copy of the app without its Bazel files.
  rules : `bazel build //:app -c dbg --ios_multi_cpus=sim_arm64` in `e2e/ios_spm_model`.
Needs a Mac with Xcode, `bazel`, `git` and network access for the first run (it clones Flutter 3.47.7).

Cases (what each deletes beforehand is in CASES below and in docs/swiftpm-model-perf.md):
  clean_downloads      stock: build/ and DerivedData gone, SwiftPM's global clone cache kept
                       rules: output base gone, repository cache kept, no disk cache
  clean_warm_cache     stock: the same deletion (stock has no disk cache to warm)
                       rules: output base gone, repository cache kept, disk cache filled by an earlier build
  nothing_changed      the build run again with nothing touched
  dart_edit            one string literal of lib/main.dart changed
  swift_edit           one line appended to firebase_core's Swift plugin source (stock only: see UNMEASURED)
  plugin_added         url_launcher_ios added to pubspec.yaml (stock only: see UNMEASURED)

Every run records `uptime` before and after. A sampler looks every 3 s for a process outside the
build's own tree that uses more than 50% of a CPU; a run it saw one in is repeated (at most 2 more
tries) and the tries are kept in the result file but left out of the median and range.

Output: <bench>/runs/*.log, and with --publish (the default) results/ios_spm_vs_stock.{json,tsv} under
ai-docs/performance/. The TSV is what `ai-docs/performance:ios_spm_vs_stock_test` reads.
"""
import argparse, json, os, re, shutil, statistics, subprocess, sys, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
PERF = os.path.dirname(HERE)
RULES_FLUTTER = os.path.dirname(os.path.dirname(PERF))
APP_SRC = os.path.join(RULES_FLUTTER, "e2e", "ios_spm_model")
FLUTTER_VERSION = "3.47.7"
BUILD_FLAGS = ["-c", "dbg", "--ios_multi_cpus=sim_arm64"]
HEAVY_PCPU = 50.0

CASES = {
    "clean_downloads": ("stock: build/ (derived data and SwiftPM checkouts) and Xcode's DerivedData deleted; "
                        "SwiftPM's global clone cache, the pub cache and Flutter's artifacts kept. "
                        "rules: output base deleted, repository cache kept, --disk_cache empty."),
    "clean_warm_cache": ("stock: the same deletion as clean_downloads (stock has no build cache to warm). "
                         "rules: output base deleted, repository cache kept, --disk_cache filled by an earlier build "
                         "of the same sources."),
    "nothing_changed": "nothing deleted; the build is run again straight after a build.",
    "dart_edit": "nothing deleted; one string literal of lib/main.dart changed (a new value each run).",
    "swift_edit": "nothing deleted; one comment line appended to firebase_core's FLTFirebaseCorePlugin.swift.",
    "plugin_added": "nothing deleted; url_launcher_ios added to pubspec.yaml, `flutter pub get` not timed.",
}
# What cannot be measured on the rules side with this app, and why (written into the results).
UNMEASURED = {
    "swift_edit": "the rules' plugin sources are an external repository (a download pinned by hash); an edit "
                  "inside it is not a state a user reaches. A plugin from a `path:` dependency would be, and "
                  "that app is another one.",
    "plugin_added": "the rules need the plugin pinned (`bazel run //:swiftpm_pin`), its lock entry and "
                    "`use_repo` lines in MODULE.bazel: steps by hand, not one build.",
}
ORDER = list(CASES)


def sh(cmd, cwd=None, env=None, log=None, check=True):
    with open(log, "ab") if log else open(os.devnull, "wb") as out:
        out.write(("\n$ %s\n" % " ".join(cmd)).encode())
        p = subprocess.run(cmd, cwd=cwd, env=env, stdout=out, stderr=subprocess.STDOUT)
    if check and p.returncode:
        sys.exit("failed (%d): %s%s" % (p.returncode, " ".join(cmd), "; see " + log if log else ""))
    return p.returncode


def force_rmtree(path):
    """Bazel's outputs are read-only: make them writable first, and fail when something is left."""
    if os.path.exists(path):
        subprocess.run(["chmod", "-R", "u+w", path], check=False)
        shutil.rmtree(path)


def uptime():
    return subprocess.run(["uptime"], capture_output=True, text=True).stdout.strip()


def process_table():
    rows = {}
    out = subprocess.run(["ps", "-Ao", "pid=,ppid=,pcpu=,comm="], capture_output=True, text=True).stdout
    for line in out.splitlines():
        parts = line.split(None, 3)
        if len(parts) == 4:
            rows[int(parts[0])] = (int(parts[1]), float(parts[2]), parts[3])
    return rows


def tree(rows, roots):
    seen = set(r for r in roots if r)
    grew = True
    while grew:
        grew = False
        for pid, (ppid, _, _) in rows.items():
            if ppid in seen and pid not in seen:
                seen.add(pid)
                grew = True
    return seen


class Sampler(threading.Thread):
    """Looks for a heavy process that is not part of the build."""

    def __init__(self, roots):
        super().__init__(daemon=True)
        self.roots, self.stop, self.seen = roots, threading.Event(), []

    def run(self):
        me = os.getpid()
        while not self.stop.wait(3):
            rows = process_table()
            ours = tree(rows, list(self.roots()) + [me])
            for pid, (ppid, cpu, comm) in rows.items():
                if cpu > HEAVY_PCPU and pid not in ours and os.path.basename(comm) not in ("ps", "fseventsd"):
                    self.seen.append("%s %.0f%%" % (os.path.basename(comm), cpu))


class Bench:
    def __init__(self, root, profile):
        self.root, self.profile = root, profile
        self.flutter_dir = os.path.join(root, "flutter")
        self.stock = os.path.join(root, "stock", "app")
        self.pub_cache = os.path.join(root, "pub-cache")
        self.ob = os.path.join(root, "ob", "rules")
        self.disk = os.path.join(root, "disk-cache")
        self.runs_dir = os.path.join(root, "runs")
        self.main_dart = os.path.join(APP_SRC, "lib", "main.dart")
        self.saved = {}
        self.counter = 0
        os.makedirs(self.runs_dir, exist_ok=True)
        self.env = dict(os.environ, PUB_CACHE=self.pub_cache, FLUTTER_SUPPRESS_ANALYTICS="true", CI="true",
                        PATH=os.path.join(self.flutter_dir, "bin") + os.pathsep + os.environ["PATH"])
        repo_cache = subprocess.run(["bazel", "info", "repository_cache"], cwd=APP_SRC,
                                    capture_output=True, text=True).stdout.strip()
        self.repo_cache = repo_cache
        self.server_pid = None

    # ---- setup
    def setup(self):
        log = os.path.join(self.runs_dir, "setup.log")
        if not os.path.isdir(self.flutter_dir):
            sh(["git", "clone", "--quiet", "--depth", "1", "--branch", FLUTTER_VERSION,
                "https://github.com/flutter/flutter.git", self.flutter_dir], log=log)
        if not os.path.isdir(self.stock):
            os.makedirs(os.path.dirname(self.stock), exist_ok=True)
            shutil.copytree(APP_SRC, self.stock, ignore=shutil.ignore_patterns(
                "BUILD.bazel", "MODULE.bazel*", "swiftpm_model.json", "check_app.sh", "e2e.yaml",
                "actions_budget.txt", "build", ".dart_tool", ".bazelrc*", "bazel-*"))
        sh(["flutter", "precache", "--ios"], env=self.env, log=log)
        sh(["flutter", "pub", "get"], cwd=self.stock, env=self.env, log=log)
        v = subprocess.run(["flutter", "--version"], env=self.env, capture_output=True, text=True).stdout
        if FLUTTER_VERSION not in v:
            sys.exit("flutter is not %s: %s" % (FLUTTER_VERSION, v))

    def versions(self):
        def out(c, cwd=None):
            return subprocess.run(c, capture_output=True, text=True, env=self.env, cwd=cwd).stdout.strip()
        return {
            "flutter": FLUTTER_VERSION,
            "xcode": out(["xcodebuild", "-version"]).replace("\n", ", "),
            "bazel": out(["bazel", "--version"], APP_SRC),
            "macos": out(["sw_vers", "-productVersion"]),
            "machine": out(["sysctl", "-n", "machdep.cpu.brand_string"]) + ", %s CPUs, %d GB" % (
                out(["sysctl", "-n", "hw.ncpu"]), int(out(["sysctl", "-n", "hw.memsize"])) // 2**30),
            "sha": out(["git", "rev-parse", "HEAD"], RULES_FLUTTER),
        }

    # ---- sides
    def stock_cmd(self):
        return ["flutter", "build", "ios", "--simulator", "--debug"], self.stock

    def rules_cmd(self, disk, tag):
        flags = ["--disk_cache=" + (self.disk if disk else ""), "--repository_cache=" + self.repo_cache]
        if self.profile:
            flags += ["--profile=" + os.path.join(self.runs_dir, tag + ".profile.gz"), "--noslim_profile"]
        return ["bazel", "--output_base=" + self.ob, "build", "//:app"] + BUILD_FLAGS + flags, APP_SRC

    def clean(self, side, disk=False):
        if side == "stock":
            shutil.rmtree(os.path.join(self.stock, "build"), ignore_errors=True)
            dd = os.path.expanduser("~/Library/Developer/Xcode/DerivedData")
            if os.path.isdir(dd):
                for d in os.listdir(dd):
                    if d.startswith("Runner-"):
                        shutil.rmtree(os.path.join(dd, d), ignore_errors=True)
        else:
            subprocess.run(["bazel", "--output_base=" + self.ob, "shutdown"], cwd=APP_SRC, capture_output=True)
            force_rmtree(self.ob)
            if not disk:
                shutil.rmtree(self.disk, ignore_errors=True)

    def server_pid_of(self):
        f = os.path.join(self.ob, "server", "server.pid.txt")
        try:
            return int(open(f).read().strip())
        except (OSError, ValueError):
            return None

    # ---- one timed run, repeated when a foreign heavy process was beside it
    def timed(self, side, case, i, disk=False, prepare=None):
        for attempt in range(1, 4):
            self.counter += 1
            if prepare:
                prepare()
            tag = "%s_%s_%d_try%d" % (case, side, i, attempt)
            log = os.path.join(self.runs_dir, tag + ".log")
            self.wait_quiet()
            cmd, cwd = self.stock_cmd() if side == "stock" else self.rules_cmd(disk, tag)
            before = uptime()
            child = []
            sampler = Sampler(lambda: child + [self.server_pid_of()])
            sampler.start()
            t0 = time.monotonic()
            with open(log, "wb") as out:
                p = subprocess.Popen(cmd, cwd=cwd, env=self.env, stdout=out, stderr=subprocess.STDOUT)
                child.append(p.pid)
                rc = p.wait()
            secs = time.monotonic() - t0
            sampler.stop.set()
            sampler.join()
            after = uptime()
            if rc:
                sys.exit("%s build failed (%d), see %s" % (side, rc, log))
            rec = {"seconds": round(secs, 1), "uptime_before": before, "uptime_after": after,
                   "foreign_heavy": sorted(set(sampler.seen)), "attempt": attempt}
            if side == "rules":
                txt = open(log, errors="replace").read()
                m = re.search(r"Elapsed time: ([\d.]+)s, Critical Path: ([\d.]+)s", txt)
                a = re.search(r"(\d+) total actions?", txt)
                if m:
                    rec["bazel_elapsed_s"], rec["critical_path_s"] = float(m.group(1)), float(m.group(2))
                if a:
                    rec["actions"] = int(a.group(1))
            rec["log"] = os.path.relpath(log, self.root)
            yield rec
            if not rec["foreign_heavy"]:
                return

    def wait_quiet(self):
        for _ in range(24):
            rows = process_table()
            ours = tree(rows, [os.getpid(), self.server_pid_of()])
            busy = [r for pid, r in rows.items() if r[1] > HEAVY_PCPU and pid not in ours]
            if not busy:
                return
            time.sleep(5)

    # ---- edits (always restored)
    def edit_dart(self, n):
        for path in (self.main_dart, os.path.join(self.stock, "lib", "main.dart")):
            self.saved.setdefault(path, open(path).read())
            open(path, "w").write(self.saved[path].replace("'ios_spm_model'", "'ios_spm_model edit %d'" % n))

    def swift_plugin(self):
        hosted = os.path.join(self.pub_cache, "hosted", "pub.dev", "firebase_core-5.1.0", "ios", "firebase_core",
                              "Sources", "firebase_core", "FLTFirebaseCorePlugin.swift")
        return hosted

    def edit_swift(self, n):
        path = self.swift_plugin()
        self.saved.setdefault(path, open(path).read())
        open(path, "w").write(self.saved[path] + "\n// edit %d\n" % n)

    def add_plugin(self):
        for name in ("pubspec.yaml", "pubspec.lock"):
            path = os.path.join(self.stock, name)
            self.saved.setdefault(path, open(path).read())
        p = os.path.join(self.stock, "pubspec.yaml")
        open(p, "w").write(self.saved[p].replace("  firebase_core: 5.1.0\n", "  firebase_core: 5.1.0\n  url_launcher_ios: 6.4.2\n"))
        sh(["flutter", "pub", "get"], cwd=self.stock, env=self.env, log=os.path.join(self.runs_dir, "setup.log"))

    def restore(self):
        for path, text in self.saved.items():
            open(path, "w").write(text)
        self.saved.clear()
        subprocess.run(["flutter", "pub", "get"], cwd=self.stock, env=self.env, capture_output=True)

    def build_untimed(self, side, disk=False):
        for _ in self.timed(side, "prep", 0, disk):
            pass

    # ---- cases
    def preparer(self, case, side, i, disk):
        def prepare():
            if case in ("clean_downloads", "clean_warm_cache"):
                self.clean(side, disk=disk)
            elif case == "dart_edit":
                self.edit_dart(self.counter)
            elif case == "swift_edit":
                self.edit_swift(self.counter)
            elif case == "plugin_added":
                self.restore()
                self.build_untimed("stock")  # the app without the plugin, built
                self.add_plugin()
            # nothing_changed: nothing to do
        return prepare

    def run_case(self, case, runs):
        res = {"stock": [], "rules": []}
        sides = ["stock", "rules"]
        if case in UNMEASURED:
            sides = ["stock"]
        for side in sides:
            disk = case == "clean_warm_cache"
            if case == "clean_warm_cache" and side == "rules":
                self.clean("rules")
                self.build_untimed("rules", disk=True)  # fills the disk cache
            if case in ("nothing_changed", "dart_edit", "swift_edit"):
                self.build_untimed(side)
            if case == "plugin_added" and side == "stock":
                self.clean("stock")
        for i in range(1, runs + 1):
            for side in sides:
                disk = case == "clean_warm_cache"
                prepare = self.preparer(case, side, i, disk)
                tries = list(self.timed(side, case, i, disk, prepare))
                res[side].append({"run": i, "tries": tries, "seconds": tries[-1]["seconds"],
                                  "noisy": bool(tries[-1]["foreign_heavy"])})
        self.restore()
        return res


def stats(runs):
    good = [r["seconds"] for r in runs if not r["noisy"]]
    if not good:
        return None
    return {"median": round(statistics.median(good), 1), "min": min(good), "max": max(good), "n": len(good)}


def publish(result):
    res_dir = os.path.join(PERF, "results")
    open(os.path.join(res_dir, "ios_spm_vs_stock.json"), "w").write(json.dumps(result, indent=2) + "\n")
    rows = ["case\tside\tmedian_s\tmin_s\tmax_s\truns"]
    for case, e in result["cases"].items():
        for side in ("stock", "rules"):
            s = e[side]
            if "median" in s:
                rows.append("%s\t%s\t%s\t%s\t%s\t%d" % (case, side, s["median"], s["min"], s["max"], s["n"]))
            else:
                rows.append("%s\t%s\tunmeasured\t-\t-\t0" % (case, side))
    open(os.path.join(res_dir, "ios_spm_vs_stock.tsv"), "w").write("\n".join(rows) + "\n")
    print("wrote", res_dir)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--runs", type=int, default=5)
    ap.add_argument("--cases", default=",".join(ORDER))
    ap.add_argument("--bench", default=os.environ.get("IOS_SPM_BENCH_DIR", os.path.expanduser("~/ios_spm_bench")))
    ap.add_argument("--no-publish", action="store_true")
    ap.add_argument("--publish-from", help="write results/ from a result JSON of an earlier run, measure nothing")
    ap.add_argument("--profile", action="store_true", help="write a --profile trace of every rules run")
    a = ap.parse_args()
    if a.publish_from:
        return publish(json.load(open(a.publish_from)))
    if sys.platform != "darwin":
        sys.exit("needs a Mac with Xcode")
    cases = a.cases.split(",")
    for c in cases:
        if c not in CASES:
            sys.exit("unknown case %s; known: %s" % (c, ", ".join(ORDER)))
    b = Bench(os.path.abspath(a.bench), a.profile)
    b.setup()
    result = {"versions": b.versions(), "runs": a.runs, "cases": {}}
    try:
        for case in cases:
            print("== %s" % case, flush=True)
            raw = b.run_case(case, a.runs)
            entry = {"deleted_before": CASES[case], "stock": {"runs": raw["stock"], **(stats(raw["stock"]) or {})}}
            if case in UNMEASURED:
                entry["rules"] = {"unmeasured": UNMEASURED[case]}
            else:
                entry["rules"] = {"runs": raw["rules"], **(stats(raw["rules"]) or {})}
            result["cases"][case] = entry
            print(json.dumps({k: {x: y for x, y in v.items() if x != "runs"} for k, v in entry.items()
                              if isinstance(v, dict)}), flush=True)
    finally:
        b.restore()
    out = json.dumps(result, indent=2) + "\n"
    open(os.path.join(b.root, "ios_spm_vs_stock.json"), "w").write(out)
    if not a.no_publish:
        publish(result)

if __name__ == "__main__":
    main()
