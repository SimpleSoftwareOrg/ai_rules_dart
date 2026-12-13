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
  swift_edit_comment   a comment line appended to the Swift file of a `path:` plugin (both sides)
  swift_edit_signature the public signature in that file changed (both sides)
  plugin_added         url_launcher_ios added to pubspec.yaml: stock `flutter build ios`; rules `swiftpm_pin` + build
  tools_cached_all     rules: clean output base, the disk cache holds only the tool-configuration actions (every tool)
  tools_cached_dart    rules: the same, only the Dart-side tools (module compiler, its snapshot, the assets tool)
  tools_cached_swift   rules: the same, only the other tools (rules_swift's worker, abseil, the crosstool wrappers)
  no_plugins           the same app without its two plugins, clean, downloads present (both sides)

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
    "swift_edit_comment": ("nothing deleted; one comment line appended to the one Swift file of bench_swift, a "
                           "`path:` plugin of the app (a new line each run)."),
    "swift_edit_signature": ("nothing deleted; the public signature of the one function of that file changed "
                             "(a new name each run)."),
    "plugin_added": ("nothing deleted; url_launcher_ios added to pubspec.yaml, `flutter pub get` not timed. "
                     "stock: `flutter build ios`. rules: `bazel run //:swiftpm_pin` then the build, both timed; "
                     "the line added to BUILD.bazel by hand is applied by the harness, not timed."),
    "tools_cached_all": ("stock: the same deletion as clean_downloads (stock's tools are already built, so this side is "
                         "the clean_downloads measurement taken again). rules: output base deleted, repository cache "
                         "kept, --disk_cache a fresh copy of a cache that holds every tool-configuration action "
                         "([for tool]) of the app and no other action."),
    "tools_cached_dart": ("stock: as tools_cached_all. rules: as tools_cached_all, but the cache holds only the "
                          "tool-configuration actions of ai_rules_dart and ai_rules_flutter (the Dart module compiler "
                          "and its snapshot, the assets tool, the compile wrapper): what a released version "
                          "downloads prebuilt, so the stand-in for a released user."),
    "tools_cached_swift": ("stock: as tools_cached_all. rules: as tools_cached_all, but the cache holds only the "
                           "other tool-configuration actions (rules_swift's worker with abseil, the apple_support "
                           "wrappers)."),
    "no_plugins": ("a copy of the app without firebase_core and firebase_messaging (no plugin, no SwiftPM package, "
                   "no swiftpm_model.json), built clean on both sides: stock as clean_downloads; rules: output base "
                   "deleted, repository cache kept, --disk_cache empty."),
}
TOOL_CASES = {"tools_cached_all": "all", "tools_cached_dart": "dart", "tools_cached_swift": "swift"}
ORDER = list(CASES)
PLUGIN_NAME = "bench_swift"
PLUGIN_FILES = {
    "pubspec.yaml": """name: bench_swift
description: A one-file Swift plugin for the iOS SwiftPM benchmark.
version: 0.0.1
publish_to: none
environment:
  sdk: ^3.13.5
  flutter: ">=3.3.0"
dependencies:
  flutter:
    sdk: flutter
flutter:
  plugin:
    platforms:
      ios:
        pluginClass: BenchSwiftPlugin
""",
    "lib/bench_swift.dart": "library bench_swift;\n",
    "ios/bench_swift/Package.swift": """// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "bench_swift",
    platforms: [.iOS("13.0")],
    products: [.library(name: "bench-swift", targets: ["bench_swift"])],
    dependencies: [.package(name: "FlutterFramework", path: "../FlutterFramework")],
    targets: [
        .target(
            name: "bench_swift",
            dependencies: [.product(name: "FlutterFramework", package: "FlutterFramework")]
        )
    ]
)
""",
    "ios/bench_swift/Sources/bench_swift/BenchSwiftPlugin.swift": """import Flutter

public class BenchSwiftPlugin: NSObject, FlutterPlugin {
    public static func register(with registrar: FlutterPluginRegistrar) {}
    public static func answer() -> Int { return 42 }
}
""",
}
PLUGIN_SWIFT = "packages/bench_swift/ios/bench_swift/Sources/bench_swift/BenchSwiftPlugin.swift"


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
        self.rules_dir = APP_SRC          # the rules' app: the committed one, or a copy in the bench directory
        self.default_stock, self.default_ob = self.stock, self.ob
        self.rules_pin_steps = False      # plugin_added: the rules' run is `swiftpm_pin` then the build
        self.saved = {}
        self.rules_saved = {}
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

    # ---- tool caches (tools_cached_*)
    def seed_tools(self, kind):
        """The disk cache that holds only the tool-configuration actions of the app: `all`, `dart` (those of
        ai_rules_dart and ai_rules_flutter) or `swift` (the others). One build of the app in an output base of its
        own fills a full cache and writes its execution log; the action cache entries (`ac/`) of the actions
        whose outputs are in an exec configuration (`-exec` in the output path, what `aquery` marks `[for tool]`)
        are copied with the whole content store (`cas/`: blobs nothing refers to unless an entry does)."""
        out = os.path.join(self.root, "tool-cache-" + kind)
        if os.path.isdir(out):
            return out
        full, log = os.path.join(self.root, "tool-cache-full"), os.path.join(self.runs_dir, "seed.log")
        spawns = os.path.join(self.root, "seed-exec-log.json")
        if not os.path.isfile(spawns):
            ob = os.path.join(self.root, "ob", "seed")
            shutil.rmtree(full, ignore_errors=True)
            sh(["bazel", "--output_base=" + ob, "build", "//:app"] + BUILD_FLAGS +
               ["--disk_cache=" + full, "--repository_cache=" + self.repo_cache, "--execution_log_json_file=" + spawns],
               cwd=APP_SRC, env=self.env, log=log)
            subprocess.run(["bazel", "--output_base=" + ob, "shutdown"], cwd=APP_SRC, capture_output=True)
            force_rmtree(ob)
        text, dec, i, keep = open(spawns).read(), json.JSONDecoder(), 0, {"all": [], "dart": [], "swift": []}
        while True:
            while i < len(text) and text[i].isspace():
                i += 1
            if i >= len(text):
                break
            spawn, i = dec.raw_decode(text, i)
            if not any("-exec" in str(o) for o in spawn.get("listedOutputs", [])):
                continue
            label = spawn.get("targetLabel", "")
            side = "dart" if label.startswith(("@@ai_rules_dart+", "@@ai_rules_flutter+")) else "swift"
            keep["all"].append(spawn["digest"]["hash"])
            keep[side].append(spawn["digest"]["hash"])
        for k, hashes in keep.items():
            dst = os.path.join(self.root, "tool-cache-" + k)
            shutil.rmtree(dst, ignore_errors=True)
            os.makedirs(os.path.join(dst, "ac"))
            subprocess.run(["cp", "-cR", os.path.join(full, "cas"), os.path.join(dst, "cas")], check=True)
            for h in hashes:
                os.makedirs(os.path.join(dst, "ac", h[:2]), exist_ok=True)
                shutil.copy(os.path.join(full, "ac", h[:2], h), os.path.join(dst, "ac", h[:2], h))
            print("tool cache %s: %d action entries" % (k, len(set(hashes))), flush=True)
        return out

    def fresh_tool_cache(self, kind):
        """A new copy of the tool cache in place of --disk_cache, so a run never sees what an earlier one stored."""
        src = self.seed_tools(kind)
        shutil.rmtree(self.disk, ignore_errors=True)
        subprocess.run(["cp", "-cR", src, self.disk], check=True)

    def make_noplugin_apps(self):
        """The app without its two plugins: stock's copy and the rules' copy (own output base)."""
        log = os.path.join(self.runs_dir, "setup.log")
        pub_old = open(os.path.join(APP_SRC, "pubspec.yaml")).read()
        pub = pub_old.replace("  firebase_core: 5.1.0\n  firebase_messaging: 17.0.1\n", "")
        assert pub != pub_old
        main = ("import 'package:flutter/widgets.dart';\n\nvoid main() {\n  runApp(\n    const Directionality(\n"
                "      textDirection: TextDirection.ltr,\n      child: Text('ios_spm_model'),\n    ),\n  );\n}\n")
        self.stock = os.path.join(self.root, "stock", "noplugins_app")
        force_rmtree(self.stock)
        shutil.copytree(APP_SRC, self.stock, ignore=shutil.ignore_patterns(
            "BUILD.bazel", "MODULE.bazel*", "swiftpm_model.json", "check_app.sh", "e2e.yaml",
            "actions_budget.txt", "build", ".dart_tool", ".bazelrc*", "bazel-*", "pubspec.lock"))
        dst = os.path.join(self.root, "rulesapp", "noplugins")
        self.rules_dir, self.ob = dst, os.path.join(self.root, "ob", "noplugins")
        subprocess.run(["bazel", "--output_base=" + self.ob, "shutdown"], cwd=APP_SRC, capture_output=True)
        force_rmtree(self.ob)
        force_rmtree(dst)
        shutil.copytree(APP_SRC, dst, ignore=shutil.ignore_patterns(
            "build", ".dart_tool", "bazel-*", ".bazelrc.user", "pubspec.lock", "swiftpm_model.json", "MODULE.bazel.lock"))
        for app in (self.stock, dst):
            open(os.path.join(app, "pubspec.yaml"), "w").write(pub)
            open(os.path.join(app, "lib", "main.dart"), "w").write(main)
            sh(["flutter", "pub", "get"], cwd=app, env=self.env, log=log)
        mod = os.path.join(dst, "MODULE.bazel")
        t = open(mod).read()
        t = t.replace('path = "../../../rules_dart"', 'path = "%s"' % os.path.join(os.path.dirname(RULES_FLUTTER), "rules_dart"))
        t = t.replace('path = "../.."', 'path = "%s"' % RULES_FLUTTER)
        # the hub no longer reads a model, and only the repositories that still exist are used
        t = re.sub(r'    # The `cSettings`.*?\n    lock =', '    lock =', t, flags=re.S)
        t = re.sub(r'    # The hub reads the model.*?\n    swiftpm_model = "//:swiftpm_model.json",\n', '', t, flags=re.S)
        t = re.sub(r'    "deps__firebase_core",\n    "deps__firebase_messaging",\n', '', t)
        t = re.sub(r'    "swift_[^"]*",\n', '', t)
        open(mod, "w").write(t)
        b = os.path.join(dst, "BUILD.bazel")
        self.edit_file(b, '        "@deps//:firebase_core",\n        "@deps//:firebase_messaging",\n', "")
        self.edit_file(b, 'flutter_swiftpm_pin(name = "swiftpm_pin")\n', "")
        self.edit_file(b, '"swiftpm_model.json",\n', "")

    # ---- sides
    def stock_cmd(self):
        return ["flutter", "build", "ios", "--simulator", "--debug"], self.stock

    def rules_cmd(self, disk, tag):
        flags = ["--disk_cache=" + (self.disk if disk else ""), "--repository_cache=" + self.repo_cache]
        if self.profile:
            flags += ["--profile=" + os.path.join(self.runs_dir, tag + ".profile.gz"), "--noslim_profile"]
        return ["bazel", "--output_base=" + self.ob, "build", "//:app"] + BUILD_FLAGS + flags, self.rules_dir

    def pin_cmd(self):
        return ["bazel", "--output_base=" + self.ob, "run", "//:swiftpm_pin",
                "--repository_cache=" + self.repo_cache, "--disk_cache="], self.rules_dir

    def bz(self, *args, log=None):
        sh(["bazel", "--output_base=" + self.ob] + list(args) + ["--repository_cache=" + self.repo_cache],
           cwd=self.rules_dir, env=self.env, log=log)

    def clean(self, side, disk=False):
        if side == "stock":
            shutil.rmtree(os.path.join(self.stock, "build"), ignore_errors=True)
            dd = os.path.expanduser("~/Library/Developer/Xcode/DerivedData")
            if os.path.isdir(dd):
                for d in os.listdir(dd):
                    if d.startswith("Runner-"):
                        shutil.rmtree(os.path.join(dd, d), ignore_errors=True)
        else:
            subprocess.run(["bazel", "--output_base=" + self.ob, "shutdown"], cwd=self.rules_dir, capture_output=True)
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
            if side == "stock":
                steps = [("build", *self.stock_cmd())]
            elif self.rules_pin_steps:
                steps = [("pin", *self.pin_cmd()), ("build", *self.rules_cmd(disk, tag))]
            else:
                steps = [("build", *self.rules_cmd(disk, tag))]
            before = uptime()
            child = []
            sampler = Sampler(lambda: child + [self.server_pid_of()])
            sampler.start()
            t0 = time.monotonic()
            step_s = {}
            rc = 0
            with open(log, "wb") as out:
                for label, cmd, cwd in steps:
                    out.write(("\n$ %s\n" % " ".join(cmd)).encode())
                    out.flush()
                    t1 = time.monotonic()
                    p = subprocess.Popen(cmd, cwd=cwd, env=self.env, stdout=out, stderr=subprocess.STDOUT)
                    child.append(p.pid)
                    rc = p.wait()
                    step_s[label] = round(time.monotonic() - t1, 1)
                    if rc:
                        break
            secs = time.monotonic() - t0
            if len(steps) > 1:
                secs = sum(step_s.values())  # what the person waits for: the steps, not the gap between them
            sampler.stop.set()
            sampler.join()
            after = uptime()
            if rc:
                sys.exit("%s build failed (%d), see %s" % (side, rc, log))
            rec = {"seconds": round(secs, 1), "uptime_before": before, "uptime_after": after,
                   "foreign_heavy": sorted(set(sampler.seen)), "attempt": attempt}
            if len(steps) > 1:
                rec["steps_s"] = step_s
            if side == "rules":
                txt = open(log, errors="replace").read()
                txt = txt.split("\n$ ")[-1] if len(steps) > 1 else txt  # the build's own lines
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

    def edit_swift(self, side, kind, n):
        """The same edit of bench_swift's one Swift file, in the side's own copy of the app."""
        path = os.path.join(self.stock if side == "stock" else self.rules_dir, PLUGIN_SWIFT)
        text = open(path).read() if path not in self.saved else self.saved[path]
        self.saved.setdefault(path, text)
        if kind == "comment":
            open(path, "w").write(text + "\n// edit %d\n" % n)
        else:
            open(path, "w").write(text.replace("answer()", "answer%d()" % n))

    def add_path_plugin(self, app, log):
        """bench_swift as a `path:` dependency of the app copy in `app`: the plugin, pubspec.yaml, `pub get`."""
        for rel, text in PLUGIN_FILES.items():
            path = os.path.join(app, "packages", PLUGIN_NAME, rel)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            open(path, "w").write(text)
        pub = os.path.join(app, "pubspec.yaml")
        t = open(pub).read()
        open(pub, "w").write(t.replace("  firebase_messaging: 17.0.1\n", "  firebase_messaging: 17.0.1\n"
                                       "  %s:\n    path: packages/%s\n" % (PLUGIN_NAME, PLUGIN_NAME)))
        sh(["flutter", "pub", "get"], cwd=app, env=self.env, log=log)

    def make_rules_app(self, name, path_plugin):
        """A copy of the app in the bench directory (a `path:` dependency must lie inside the workspace), with
        its two local_path_override paths made absolute, its own output base, and bench_swift pinned if asked."""
        log = os.path.join(self.runs_dir, "setup.log")
        dst = os.path.join(self.root, "rulesapp", name)
        self.rules_dir, self.ob = dst, os.path.join(self.root, "ob", name)
        subprocess.run(["bazel", "--output_base=" + self.ob, "shutdown"], cwd=APP_SRC, capture_output=True)
        force_rmtree(self.ob)
        force_rmtree(dst)
        shutil.copytree(APP_SRC, dst, ignore=shutil.ignore_patterns("build", ".dart_tool", "bazel-*", ".bazelrc.user"))
        mod = os.path.join(dst, "MODULE.bazel")
        t = open(mod).read()
        t = t.replace('path = "../../../rules_dart"', 'path = "%s"' % os.path.join(os.path.dirname(RULES_FLUTTER), "rules_dart"))
        t = t.replace('path = "../.."', 'path = "%s"' % RULES_FLUTTER)
        open(mod, "w").write(t)
        if path_plugin:
            self.add_path_plugin(dst, log)
            self.edit_file(os.path.join(dst, "BUILD.bazel"), '        "@deps//:firebase_core",\n',
                           '        "@deps//:%s",\n        "@deps//:firebase_core",\n' % PLUGIN_NAME)
            self.bz("run", "//:swiftpm_pin", log=log)
        else:
            sh(["flutter", "pub", "get"], cwd=dst, env=self.env, log=log)

    def make_stock_path_app(self):
        """Stock's copy of the same app with the same bench_swift `path:` plugin."""
        log = os.path.join(self.runs_dir, "setup.log")
        self.stock = os.path.join(self.root, "stock", "path_app")
        force_rmtree(self.stock)
        shutil.copytree(APP_SRC, self.stock, ignore=shutil.ignore_patterns(
            "BUILD.bazel", "MODULE.bazel*", "swiftpm_model.json", "check_app.sh", "e2e.yaml",
            "actions_budget.txt", "build", ".dart_tool", ".bazelrc*", "bazel-*"))
        self.add_path_plugin(self.stock, log)

    @staticmethod
    def edit_file(path, old, new):
        t = open(path).read()
        assert old in t, (path, old)
        open(path, "w").write(t.replace(old, new, 1))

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
        pin_steps, self.rules_pin_steps = self.rules_pin_steps, False
        try:
            for _ in self.timed(side, "prep", 0, disk):
                pass
        finally:
            self.rules_pin_steps = pin_steps

    def rules_add_prepare(self):
        """plugin_added, rules side: the app as committed and built, then the plugin added, untimed:
        pubspec.yaml, `flutter pub get`, and the dependency line of BUILD.bazel (the one hand edit)."""
        app = self.rules_dir
        names = ("pubspec.yaml", "pubspec.lock", "BUILD.bazel", "swiftpm_model.json")
        if not self.rules_saved:
            self.rules_saved = {n: open(os.path.join(app, n)).read() for n in names}
        for n, text in self.rules_saved.items():
            open(os.path.join(app, n), "w").write(text)
        log = os.path.join(self.runs_dir, "setup.log")
        sh(["flutter", "pub", "get"], cwd=app, env=self.env, log=log)
        self.build_untimed("rules")
        self.edit_file(os.path.join(app, "pubspec.yaml"), "  firebase_core: 5.1.0\n",
                       "  firebase_core: 5.1.0\n  url_launcher_ios: 6.4.2\n")
        sh(["flutter", "pub", "get"], cwd=app, env=self.env, log=log)
        self.edit_file(os.path.join(app, "BUILD.bazel"), '        "@deps//:firebase_core",\n',
                       '        "@deps//:firebase_core",\n        "@deps//:url_launcher_ios",\n')

    # ---- cases
    def preparer(self, case, side, i, disk):
        def prepare():
            if case in TOOL_CASES and side == "rules":
                self.clean(side, disk=True)
                self.fresh_tool_cache(TOOL_CASES[case])
            elif case in ("clean_downloads", "clean_warm_cache", "no_plugins") or case in TOOL_CASES:
                self.clean(side, disk=disk)
            elif case == "dart_edit":
                self.edit_dart(self.counter)
            elif case.startswith("swift_edit"):
                self.edit_swift(side, case.split("_")[-1], self.counter)
            elif case == "plugin_added" and side == "rules":
                self.rules_add_prepare()
            elif case == "plugin_added":
                self.restore()
                self.build_untimed("stock")  # the app without the plugin, built
                self.add_plugin()
            # nothing_changed: nothing to do
        return prepare

    def run_case(self, case, runs):
        res = {"stock": [], "rules": []}
        sides = ["stock", "rules"]
        if case.startswith("swift_edit"):
            self.make_stock_path_app()
            self.make_rules_app("path", True)
        if case == "no_plugins":
            self.make_noplugin_apps()
        if case in TOOL_CASES:
            self.seed_tools(TOOL_CASES[case])
        if case == "plugin_added":
            self.make_rules_app("add", False)
            self.rules_pin_steps = True
        for side in sides:
            disk = case == "clean_warm_cache"
            if case == "clean_warm_cache" and side == "rules":
                self.clean("rules")
                self.build_untimed("rules", disk=True)  # fills the disk cache
            if case in ("nothing_changed", "dart_edit") or case.startswith("swift_edit"):
                self.build_untimed(side)
            if case == "plugin_added" and side == "stock":
                self.clean("stock")
        for i in range(1, runs + 1):
            for side in sides:
                disk = case == "clean_warm_cache" or (case in TOOL_CASES and side == "rules")
                prepare = self.preparer(case, side, i, disk)
                tries = list(self.timed(side, case, i, disk, prepare))
                res[side].append({"run": i, "tries": tries, "seconds": tries[-1]["seconds"],
                                  "steps_s": tries[-1].get("steps_s"), "noisy": bool(tries[-1]["foreign_heavy"])})
        self.restore()
        self.stock, self.ob, self.rules_dir = self.default_stock, self.default_ob, APP_SRC
        self.rules_pin_steps, self.rules_saved = False, {}
        return res


def stats(runs):
    good = [r["seconds"] for r in runs if not r["noisy"]]
    if not good:
        return None
    out = {"median": round(statistics.median(good), 1), "min": min(good), "max": max(good), "n": len(good)}
    steps = [r["steps_s"] for r in runs if not r["noisy"] and r.get("steps_s")]
    if steps and len(steps) == len(good):
        out["steps_median_s"] = {k: round(statistics.median(x[k] for x in steps), 1) for k in steps[0]}
    return out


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
            for step, m in s.get("steps_median_s", {}).items():
                rows.append("%s_%s\t%s\t%s\t-\t-\t%d" % (case, step, side, m, s["n"]))
    open(os.path.join(res_dir, "ios_spm_vs_stock.tsv"), "w").write("\n".join(rows) + "\n")
    print("wrote", res_dir)


def merged(result):
    """A run of some cases only (--cases) replaces those in the checked-in results and keeps the others, in
    ORDER; the versions of that run go to `versions_by_case` for the cases it measured."""
    path = os.path.join(PERF, "results", "ios_spm_vs_stock.json")
    if not os.path.exists(path):
        return result
    old = json.load(open(path))
    cases = {c: e for c, e in old["cases"].items() if c in CASES}
    if set(result["cases"]) == set(CASES):
        return result
    cases.update(result["cases"])
    by_case = old.get("versions_by_case", {})
    for c in result["cases"]:
        by_case[c] = result["versions"]
    return {"versions": old["versions"], "versions_by_case": by_case, "runs": old["runs"],
            "cases": {c: cases[c] for c in ORDER if c in cases}}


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
            entry["rules"] = {"runs": raw["rules"], **(stats(raw["rules"]) or {})}
            result["cases"][case] = entry
            print(json.dumps({k: {x: y for x, y in v.items() if x != "runs"} for k, v in entry.items()
                              if isinstance(v, dict)}), flush=True)
    finally:
        b.restore()
    out = json.dumps(result, indent=2) + "\n"
    open(os.path.join(b.root, "ios_spm_vs_stock.json"), "w").write(out)
    if not a.no_publish:
        publish(merged(result))

if __name__ == "__main__":
    main()
